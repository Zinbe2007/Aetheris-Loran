#include <QCoreApplication>
#include <QVariantMap>
#include <QDebug>

#include "src/webdav/webdav_store.h"

// 测试夹具：通过产品相同的 WebDavStore 写入一个真实服务器配置。
// 仅用于 VM 验收，不作为产品功能；参数为 profile / url / user / pass。
int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    const QString profile = argc > 1 ? QString::fromUtf8(argv[1]) : QStringLiteral("default");
    const QString url = argc > 2 ? QString::fromUtf8(argv[2]) : QStringLiteral("http://127.0.0.1:8099");
    const QString user = argc > 3 ? QString::fromUtf8(argv[3]) : QStringLiteral("tester");
    const QString pass = argc > 4 ? QString::fromUtf8(argv[4]) : QStringLiteral("aetheris-secret");

    WebDavStore store;
    QString error;
    if (!store.setProfile(profile, &error)) {
        qCritical() << "setProfile failed:" << error;
        return 1;
    }

    QVariantMap server;
    server.insert(QStringLiteral("name"), QStringLiteral("NAS (rclone)"));
    server.insert(QStringLiteral("url"), url);
    server.insert(QStringLiteral("username"), user);
    server.insert(QStringLiteral("password"), pass);
    server.insert(QStringLiteral("allowSelfSigned"), false);

    if (!store.upsert(server, &error)) {
        qCritical() << "upsert failed:" << error;
        return 1;
    }
    qInfo() << "seeded" << store.servers().size() << "server(s) into" << store.configPath();
    return 0;
}
