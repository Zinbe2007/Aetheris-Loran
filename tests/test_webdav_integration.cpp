#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSignalSpy>
#include <QTemporaryDir>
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

    const QString url = qEnvironmentVariable("WEBDAV_URL", QStringLiteral("http://127.0.0.1:8099"));
    const QString user = qEnvironmentVariable("WEBDAV_USER", QStringLiteral("tester"));
    const QString pass = qEnvironmentVariable("WEBDAV_PASS", QStringLiteral("aetheris-secret"));
    const QString folderName = QStringLiteral("aetheris-refinement-test");
    const QString fileName = QStringLiteral("hello-aetheris.txt");
    const QByteArray content = QByteArrayLiteral("Aetheris WebDAV integration test\n");

    QTemporaryDir configRoot;
    QTemporaryDir workDir;
    check(configRoot.isValid() && workDir.isValid(), QStringLiteral("temp dirs"));
    qputenv("AETHERIS_WEBDAV_TEST_ROOT", configRoot.path().toUtf8());

    const QString localPath = workDir.path() + QLatin1Char('/') + fileName;
    {
        QFile file(localPath);
        check(file.open(QIODevice::WriteOnly), QStringLiteral("write local test file"));
        file.write(content);
        file.close();
    }

    WebDavService service;
    service.setProfile(QStringLiteral("integration"));

    QSignalSpy entriesSpy(&service, &WebDavService::entriesChanged);
    QSignalSpy opSpy(&service, &WebDavService::operationFinished);
    QSignalSpy transferSpy(&service, &WebDavService::transferFinished);
    QSignalSpy failSpy(&service, &WebDavService::listingFailed);

    QVariantMap server;
    server.insert(QStringLiteral("name"), QStringLiteral("rclone-test"));
    server.insert(QStringLiteral("url"), url);
    server.insert(QStringLiteral("username"), user);
    server.insert(QStringLiteral("password"), pass);
    server.insert(QStringLiteral("allowSelfSigned"), false);
    const QVariantMap saved = service.saveServer(server);
    check(saved.value(QStringLiteral("ok")).toBool(),
          QStringLiteral("save server config [") + saved.value(QStringLiteral("message")).toString() + QStringLiteral("]"));
    const QString serverId = saved.value(QStringLiteral("id")).toString();
    check(!serverId.isEmpty(), QStringLiteral("server id assigned"));

    // 1. 连接 + 列目录
    entriesSpy.clear();
    service.connectServer(serverId);
    bool listed = entriesSpy.wait(20000);
    check(listed, QStringLiteral("connect and list root"));
    if (!listed && failSpy.count() > 0)
        check(false, QStringLiteral("listing error: ")
              + failSpy.last().value(0).toString());

    // 2. 新建目录
    opSpy.clear();
    entriesSpy.clear();
    service.createFolder(folderName);
    bool created = opSpy.wait(20000);
    check(created, QStringLiteral("create folder operation returned"));
    entriesSpy.wait(15000);
    check(findEntry(service.entries(), folderName) >= 0, QStringLiteral("created folder appears in listing"));

    // 3. 进入目录并上传
    const int folderIndex = findEntry(service.entries(), folderName);
    if (folderIndex >= 0) {
        entriesSpy.clear();
        service.list(service.entries()[folderIndex].toMap().value(QStringLiteral("path")).toString());
        entriesSpy.wait(20000);
        check(service.currentPath().endsWith(folderName), QStringLiteral("entered test folder"));

        transferSpy.clear();
        service.uploadLocal(localPath);
        bool uploadFinished = transferSpy.wait(30000);
        bool uploadOk = false;
        QString uploadMessage;
        if (uploadFinished) {
            const QList<QVariant> args = transferSpy.takeFirst();
            uploadOk = args.value(1).toBool();
            uploadMessage = args.value(2).toString();
        }
        check(uploadFinished && uploadOk,
              QStringLiteral("upload real file") + QStringLiteral(" [") + uploadMessage + QStringLiteral("]"));
        entriesSpy.wait(15000);

        // 4. 下载并比对内容
        const int fileIndex = findEntry(service.entries(), fileName);
        check(fileIndex >= 0, QStringLiteral("uploaded file appears in listing"));
        if (fileIndex >= 0) {
            const qint64 remoteSize = service.entries()[fileIndex].toMap()
                                          .value(QStringLiteral("size")).toLongLong();
            check(remoteSize == content.size(), QStringLiteral("remote size matches"));

            transferSpy.clear();
            service.downloadEntry(fileIndex);
            bool downloadFinished = transferSpy.wait(30000);
            bool downloadOk = false;
            QString downloadMessage;
            if (downloadFinished) {
                const QList<QVariant> args = transferSpy.takeFirst();
                downloadOk = args.value(1).toBool();
                downloadMessage = args.value(2).toString();
            }
            const QString downloaded = service.downloadRoot() + QLatin1Char('/') + fileName;
            QFile file(downloaded);
            bool same = false;
            if (file.open(QIODevice::ReadOnly))
                same = (file.readAll() == content);
            check(downloadFinished && downloadOk && same,
                  QStringLiteral("download and content compare") + QStringLiteral(" [") + downloadMessage + QStringLiteral("]"));
        }

        // 5. 删除文件
        const int deleteIndex = findEntry(service.entries(), fileName);
        if (deleteIndex >= 0) {
            opSpy.clear();
            entriesSpy.clear();
            service.deleteEntry(deleteIndex);
            const bool deleted = opSpy.wait(20000);
            check(deleted, QStringLiteral("delete remote file"));
            entriesSpy.wait(15000);
            check(findEntry(service.entries(), fileName) < 0, QStringLiteral("file removed from listing"));
        }

        // 6. 返回根目录并删除测试目录
        entriesSpy.clear();
        service.goUp();
        entriesSpy.wait(15000);
        const int dirIndex = findEntry(service.entries(), folderName);
        if (dirIndex >= 0) {
            opSpy.clear();
            entriesSpy.clear();
            service.deleteEntry(dirIndex);
            opSpy.wait(20000);
            entriesSpy.wait(15000);
            check(findEntry(service.entries(), folderName) < 0, QStringLiteral("test folder cleaned up"));
        } else {
            check(false, QStringLiteral("test folder found for cleanup"));
        }
    }

    qInfo().noquote() << (g_failures == 0 ? "ALL WEBDAV INTEGRATION TESTS PASSED"
                                          : "WEBDAV INTEGRATION TESTS FAILED");
    return g_failures == 0 ? 0 : 1;
}
