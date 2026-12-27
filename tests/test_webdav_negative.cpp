#include <QCoreApplication>
#include <QFile>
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

    QTemporaryDir configRoot;
    QTemporaryDir workDir;
    qputenv("AETHERIS_WEBDAV_TEST_ROOT", configRoot.path().toUtf8());

    WebDavService service;
    service.setProfile(QStringLiteral("negative"));
    QSignalSpy failSpy(&service, &WebDavService::listingFailed);
    QSignalSpy entriesSpy(&service, &WebDavService::entriesChanged);
    QSignalSpy conflictSpy(&service, &WebDavService::transferConflict);
    QSignalSpy transferSpy(&service, &WebDavService::transferFinished);

    // ---- 1. 身份验证失败 ----
    QVariantMap badAuth;
    badAuth.insert(QStringLiteral("name"), QStringLiteral("bad-auth"));
    badAuth.insert(QStringLiteral("url"), url);
    badAuth.insert(QStringLiteral("username"), user);
    badAuth.insert(QStringLiteral("password"), QStringLiteral("definitely-wrong"));
    const QVariantMap badSaved = service.saveServer(badAuth);
    check(badSaved.value(QStringLiteral("ok")).toBool(), QStringLiteral("save bad-auth server"));
    failSpy.clear();
    service.connectServer(badSaved.value(QStringLiteral("id")).toString());
    const bool authFailed = failSpy.wait(20000);
    check(authFailed, QStringLiteral("auth failure reaches UI"));
    if (authFailed) {
        const QString message = failSpy.last().value(0).toString();
        check(message.contains(QStringLiteral("401")) || message.contains(QStringLiteral("身份验证")),
              QStringLiteral("auth failure message explicit [") + message + QStringLiteral("]"));
    }

    // ---- 2. 服务器不可达 ----
    QVariantMap unreachable;
    unreachable.insert(QStringLiteral("name"), QStringLiteral("unreachable"));
    unreachable.insert(QStringLiteral("url"), QStringLiteral("http://127.0.0.1:1/dav"));
    unreachable.insert(QStringLiteral("username"), user);
    unreachable.insert(QStringLiteral("password"), pass);
    const QVariantMap unreachableSaved = service.saveServer(unreachable);
    check(unreachableSaved.value(QStringLiteral("ok")).toBool(), QStringLiteral("save unreachable server"));
    failSpy.clear();
    service.connectServer(unreachableSaved.value(QStringLiteral("id")).toString());
    const bool unreachableFailed = failSpy.wait(20000);
    check(unreachableFailed, QStringLiteral("unreachable server fails fast"));
    if (unreachableFailed) {
        const QString message = failSpy.last().value(0).toString();
        check(message.contains(QStringLiteral("拒绝")) || message.contains(QStringLiteral("超时"))
              || message.contains(QStringLiteral("网络")),
              QStringLiteral("unreachable message explicit [") + message + QStringLiteral("]"));
    }

    // ---- 3. 覆盖冲突 ----
    QVariantMap good;
    good.insert(QStringLiteral("name"), QStringLiteral("good"));
    good.insert(QStringLiteral("url"), url);
    good.insert(QStringLiteral("username"), user);
    good.insert(QStringLiteral("password"), pass);
    const QVariantMap goodSaved = service.saveServer(good);
    entriesSpy.clear();
    service.connectServer(goodSaved.value(QStringLiteral("id")).toString());
    check(entriesSpy.wait(20000), QStringLiteral("good server connects"));

    const QString fileName = QStringLiteral("conflict-test.txt");
    const QString localPath = workDir.path() + QLatin1Char('/') + fileName;
    auto writeLocal = [&](const QByteArray &content) {
        QFile file(localPath);
        if (!file.open(QIODevice::WriteOnly))
            return false;
        file.write(content);
        file.close();
        return true;
    };
    check(writeLocal("first version"), QStringLiteral("write first local version"));
    transferSpy.clear();
    service.uploadLocal(localPath);
    check(transferSpy.wait(30000), QStringLiteral("first upload completes"));
    if (transferSpy.count() > 0)
        check(transferSpy.takeFirst().value(1).toBool(), QStringLiteral("first upload ok"));

    check(writeLocal("second version with different length"), QStringLiteral("write second local version"));
    conflictSpy.clear();
    transferSpy.clear();
    service.uploadLocal(localPath);
    const bool conflict = conflictSpy.wait(20000);
    check(conflict, QStringLiteral("second upload raises overwrite conflict"));
    if (conflict) {
        const QString transferId = conflictSpy.last().value(0).toString();
        transferSpy.clear();
        service.resolveConflict(transferId, true);
        const bool overwritten = transferSpy.wait(30000);
        check(overwritten, QStringLiteral("overwrite transfer completes"));
        if (overwritten) {
            const QList<QVariant> args = transferSpy.takeFirst();
            check(args.value(1).toBool(), QStringLiteral("overwrite ok [") + args.value(2).toString() + QStringLiteral("]"));
        }
        entriesSpy.clear();
        service.refresh();
        entriesSpy.wait(15000);
        const int index = findEntry(service.entries(), fileName);
        check(index >= 0, QStringLiteral("conflict file present after overwrite"));
        if (index >= 0) {
            const qint64 size = service.entries()[index].toMap().value(QStringLiteral("size")).toLongLong();
            check(size == QByteArray("second version with different length").size(),
                  QStringLiteral("overwritten size matches new content"));
        }
    }

    // 清理远程测试文件
    const int cleanupIndex = findEntry(service.entries(), fileName);
    if (cleanupIndex >= 0) {
        service.deleteEntry(cleanupIndex);
        QSignalSpy opSpy(&service, &WebDavService::operationFinished);
        opSpy.wait(20000);
    }

    // ---- 4. 配置持久化（新实例读取同一保险库） ----
    {
        WebDavService reloaded;
        reloaded.setProfile(QStringLiteral("negative"));
        check(reloaded.servers().size() >= 3, QStringLiteral("servers persist across service instances"));
        bool foundGood = false;
        for (const QVariant &value : reloaded.servers()) {
            if (value.toMap().value(QStringLiteral("name")).toString() == QStringLiteral("good"))
                foundGood = true;
        }
        check(foundGood, QStringLiteral("persisted server retains identity"));
    }

    qInfo().noquote() << (g_failures == 0 ? "ALL WEBDAV NEGATIVE TESTS PASSED"
                                          : "WEBDAV NEGATIVE TESTS FAILED");
    return g_failures == 0 ? 0 : 1;
}
