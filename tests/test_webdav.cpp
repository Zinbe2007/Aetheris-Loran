#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QVariantMap>
#include <QDebug>

#include "src/webdav/webdav_types.h"
#include "src/webdav/webdav_store.h"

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

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    // ---- URL / 路径纯函数 ----
    bool ok = false;
    QString error;
    const QString url1 = WebDav::normalizeServerUrl(QStringLiteral("nas.local/dav/"), &ok, &error);
    check(ok && url1 == QStringLiteral("http://nas.local/dav"), QStringLiteral("normalize adds http and trims slash"));

    const QString url2 = WebDav::normalizeServerUrl(QStringLiteral("https://example.com/dav///"), &ok, &error);
    check(ok && url2 == QStringLiteral("https://example.com/dav"), QStringLiteral("normalize keeps https base path"));

    WebDav::normalizeServerUrl(QStringLiteral("ftp://example.com"), &ok, &error);
    check(!ok, QStringLiteral("reject non-http scheme"));

    WebDav::normalizeServerUrl(QStringLiteral("   "), &ok, &error);
    check(!ok, QStringLiteral("reject empty url"));

    const QUrl built = WebDav::buildUrl(QStringLiteral("https://example.com/dav"), QStringLiteral("/电影/片子 1.mp4"));
    check(built.path() == QStringLiteral("/dav/%E7%94%B5%E5%BD%B1/%E7%89%87%E5%AD%90%201.mp4"),
          QStringLiteral("buildUrl percent-encodes segments"));

    check(WebDav::hrefToPath(QStringLiteral("https://example.com/dav"),
                             QStringLiteral("/dav/folder/file.txt")) == QStringLiteral("/folder/file.txt"),
          QStringLiteral("hrefToPath strips base"));
    check(WebDav::hrefToPath(QStringLiteral("https://example.com/dav"),
                             QStringLiteral("https://example.com/dav/a%20b/")) == QStringLiteral("/a b"),
          QStringLiteral("hrefToPath decodes and trims"));

    check(WebDav::isValidRemotePath(QStringLiteral("/a/b"), &error), QStringLiteral("valid remote path"));
    check(!WebDav::isValidRemotePath(QStringLiteral("/a/../b"), &error), QStringLiteral("reject parent traversal"));
    check(!WebDav::isValidRemotePath(QStringLiteral("a/b"), &error), QStringLiteral("reject relative path"));

    check(WebDav::isValidName(QStringLiteral("云端照片"), &error), QStringLiteral("valid unicode name"));
    check(!WebDav::isValidName(QStringLiteral("a/b"), &error), QStringLiteral("reject slash in name"));
    check(!WebDav::isValidName(QStringLiteral(".."), &error), QStringLiteral("reject dotdot name"));

    // ---- 加密存储 ----
    QTemporaryDir temp;
    check(temp.isValid(), QStringLiteral("temp dir created"));
    qputenv("AETHERIS_WEBDAV_TEST_ROOT", temp.path().toUtf8());

    {
        WebDavStore store;
        check(store.setProfile(QStringLiteral("user_admin"), &error), QStringLiteral("store setProfile"));
        QVariantMap server;
        server.insert(QStringLiteral("name"), QStringLiteral("NAS 存储"));
        server.insert(QStringLiteral("url"), QStringLiteral("https://nas.local/dav"));
        server.insert(QStringLiteral("username"), QStringLiteral("aetheris"));
        server.insert(QStringLiteral("password"), QStringLiteral("s3cret-Pass!"));
        server.insert(QStringLiteral("allowSelfSigned"), true);
        check(store.upsert(server, &error), QStringLiteral("store upsert"));

        const QVariantList servers = store.servers();
        check(servers.size() == 1, QStringLiteral("one server stored"));
        const QVariantMap publicMap = servers.value(0).toMap();
        check(publicMap.value(QStringLiteral("hasPassword")).toBool(), QStringLiteral("public map flags password"));
        check(!publicMap.contains(QStringLiteral("password")), QStringLiteral("public map hides password"));
        check(publicMap.value(QStringLiteral("needsPassword")).toBool() == false,
              QStringLiteral("public map decrypts password health"));

        const QString id = publicMap.value(QStringLiteral("id")).toString();
        check(store.passwordFor(id) == QStringLiteral("s3cret-Pass!"), QStringLiteral("password decrypts"));

        QFile config(store.configPath());
        check(config.open(QIODevice::ReadOnly), QStringLiteral("config readable"));
        const QByteArray raw = config.readAll();
        check(!raw.contains("s3cret-Pass!"), QStringLiteral("config contains no plaintext password"));
        check(raw.contains("passwordEnc"), QStringLiteral("config contains ciphertext field"));

        const QString keyPath = QFileInfo(store.configPath()).absolutePath() + QStringLiteral("/vault.key");
        const QFile::Permissions keyPerm = QFile::permissions(keyPath);
        check(keyPerm.testFlag(QFileDevice::ReadOwner) && keyPerm.testFlag(QFileDevice::WriteOwner),
              QStringLiteral("vault key owner rw"));
        check(!keyPerm.testFlag(QFileDevice::ReadGroup) && !keyPerm.testFlag(QFileDevice::ReadOther),
              QStringLiteral("vault key not group/world readable"));

        // 重新构造，验证可解密与更新时保留旧密码
        WebDavStore reloaded;
        check(reloaded.setProfile(QStringLiteral("user_admin"), &error), QStringLiteral("store reload"));
        check(reloaded.servers().size() == 1, QStringLiteral("reload keeps one server"));
        QVariantMap update = reloaded.servers().value(0).toMap();
        update.insert(QStringLiteral("name"), QStringLiteral("客厅 NAS"));
        update.insert(QStringLiteral("password"), QString());
        check(reloaded.upsert(update, &error), QStringLiteral("update without password"));
        check(reloaded.passwordFor(id) == QStringLiteral("s3cret-Pass!"), QStringLiteral("update preserves password"));

        check(reloaded.remove(id, &error), QStringLiteral("remove server"));
        check(reloaded.servers().isEmpty(), QStringLiteral("server removed"));
    }

    qInfo().noquote() << (g_failures == 0 ? "ALL WEBDAV TESTS PASSED" : "WEBDAV TESTS FAILED");
    return g_failures == 0 ? 0 : 1;
}
