#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QProcess>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTimer>
#include <QVariantMap>
#include <QDebug>

#include "src/webdav/webdav_service.h"

static int g_failures = 0;

static void check(bool condition, const QString &label)
{
    if (condition) {
        qInfo().noquote() << "PASS:" << label;
    } else {
        ++g_failures;
        qWarning().noquote() << "FAIL:" << label;
    }
}

static QStringList rcloneArgs(const QString &extra = QString())
{
    QStringList args;
    // 全局限速参数必须位于子命令之前，否则 serve 不会应用。
    if (!extra.isEmpty())
        args << extra.split(QLatin1Char(' '), Qt::SkipEmptyParts);
    args << QStringLiteral("serve") << QStringLiteral("webdav") << QStringLiteral("/srv/aetheris-webdav")
         << QStringLiteral("--addr") << QStringLiteral("127.0.0.1:8099")
         << QStringLiteral("--user") << QStringLiteral("tester")
         << QStringLiteral("--pass") << QStringLiteral("aetheris-secret");
    return args;
}

static int findEntry(const QVariantList &entries, const QString &name)
{
    for (int i = 0; i < entries.size(); ++i) {
        if (entries[i].toMap().value(QStringLiteral("name")).toString() == name)
            return i;
    }
    return -1;
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    const QString fileName = QStringLiteral("recovery-large.bin");
    const QByteArray content(48 * 1024 * 1024, 'A');
    const QString serverFile = QStringLiteral("/srv/aetheris-webdav/") + fileName;

    // 准备一个 8 MiB 文件；服务器限速 1 MiB/s，保证有时机中断。
    {
        QFile file(serverFile);
        if (!file.open(QIODevice::WriteOnly)) {
            qCritical() << "cannot create" << serverFile;
            return 1;
        }
        file.write(content);
        file.close();
    }

    QProcess::execute(QStringLiteral("pkill"), {QStringLiteral("-x"), QStringLiteral("rclone")});
    QProcess::startDetached(QStringLiteral("/usr/local/bin/rclone"), rcloneArgs(QStringLiteral("--bwlimit 1M")));
    QThread::msleep(1200);

    QTemporaryDir configRoot;
    QTemporaryDir workDir;
    qputenv("AETHERIS_WEBDAV_TEST_ROOT", configRoot.path().toUtf8());

    WebDavService service;
    service.setProfile(QStringLiteral("recovery"));
    QVariantMap server;
    server.insert(QStringLiteral("name"), QStringLiteral("recovery"));
    server.insert(QStringLiteral("url"), QStringLiteral("http://127.0.0.1:8099"));
    server.insert(QStringLiteral("username"), QStringLiteral("tester"));
    server.insert(QStringLiteral("password"), QStringLiteral("aetheris-secret"));
    const QVariantMap saved = service.saveServer(server);

    QSignalSpy entriesSpy(&service, &WebDavService::entriesChanged);
    QSignalSpy transferSpy(&service, &WebDavService::transferFinished);
    service.connectServer(saved.value(QStringLiteral("id")).toString());
    check(entriesSpy.wait(20000), QStringLiteral("connect to rate-limited server"));

    const int index = findEntry(service.entries(), fileName);
    check(index >= 0, QStringLiteral("large file visible"));
    if (index < 0)
        return 1;

    // ---- 取消传输 ----
    const QString cancelPath = service.downloadRoot() + QLatin1Char('/') + fileName;
    QFile::remove(cancelPath);
    transferSpy.clear();
    service.downloadEntry(index);
    QTimer::singleShot(900, [&service]() {
        const QVariantList transfers = service.transfers();
        if (!transfers.isEmpty())
            service.cancelTransfer(transfers.last().toMap().value(QStringLiteral("id")).toString());
    });
    const bool cancelSignaled = transferSpy.wait(15000);
    check(cancelSignaled, QStringLiteral("cancel returns a terminal signal"));
    bool cancelOk = true;
    if (cancelSignaled)
        cancelOk = transferSpy.takeFirst().value(1).toBool();
    check(!cancelOk, QStringLiteral("cancel is reported as not successful"));
    bool canceledStatus = false;
    for (const QVariant &value : service.transfers()) {
        const QVariantMap map = value.toMap();
        if (map.value(QStringLiteral("id")).toString() == QStringLiteral(""))
            continue;
        if (map.value(QStringLiteral("status")).toString() == QStringLiteral("canceled"))
            canceledStatus = true;
    }
    check(canceledStatus, QStringLiteral("transfer status is canceled"));
    check(!QFile::exists(cancelPath), QStringLiteral("partial download removed after cancel"));

    // 开始下载，2 秒后杀掉服务器，制造真实网络中断。
    QString transferId;
    transferSpy.clear();
    QFile::remove(service.downloadRoot() + QLatin1Char('/') + fileName);
    service.downloadEntry(index);
    QTimer::singleShot(350, []() {
        QProcess::execute(QStringLiteral("pkill"), {QStringLiteral("-x"), QStringLiteral("rclone")});
    });

    const bool interrupted = transferSpy.wait(30000);
    check(interrupted, QStringLiteral("interrupted transfer finishes with error"));
    bool interruptedOk = true;
    if (interrupted) {
        const QList<QVariant> args = transferSpy.takeFirst();
        transferId = args.value(0).toString();
        interruptedOk = args.value(1).toBool();
    }
    check(!interruptedOk, QStringLiteral("interrupted transfer is reported as failed [ok=")
          + (interruptedOk ? QStringLiteral("true") : QStringLiteral("false")) + QStringLiteral("]"));
    check(service.transfers().size() > 0, QStringLiteral("transfer retained for retry"));
    if (service.transfers().isEmpty())
        return 1;
    transferId = service.transfers().last().toMap().value(QStringLiteral("id")).toString();

    // 重启服务器（不限速），重试同一个传输。
    QProcess::execute(QStringLiteral("pkill"), {QStringLiteral("-x"), QStringLiteral("rclone")});
    QThread::msleep(1200);
    QProcess::startDetached(QStringLiteral("/usr/local/bin/rclone"), rcloneArgs());
    QThread::msleep(2000);
    transferSpy.clear();
    service.retryTransfer(transferId);
    const bool retried = transferSpy.wait(40000);
    check(retried, QStringLiteral("retry after reconnect completes"));
    if (retried) {
        const QList<QVariant> args = transferSpy.takeFirst();
        check(args.value(1).toBool(),
              QStringLiteral("retry ok [") + args.value(2).toString() + QStringLiteral("]"));
    }

    const QString downloaded = service.downloadRoot() + QLatin1Char('/') + fileName;
    QFile file(downloaded);
    check(file.open(QIODevice::ReadOnly), QStringLiteral("downloaded recovery file exists"));
    if (file.isOpen()) {
        const QByteArray got = file.readAll();
        check(got.size() == content.size(), QStringLiteral("recovery file size matches"));
        check(got == content, QStringLiteral("recovery file content matches"));
    }

    QFile::remove(serverFile);
    QFile::remove(downloaded);
    qInfo().noquote() << (g_failures == 0 ? "ALL WEBDAV RECOVERY TESTS PASSED"
                                          : "WEBDAV RECOVERY TESTS FAILED");
    return g_failures == 0 ? 0 : 1;
}
