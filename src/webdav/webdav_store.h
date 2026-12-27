#pragma once

#include <QObject>
#include <QVariantList>
#include <QVariantMap>
#include <QByteArray>

// =============================================================================
// Aetheris 观澜 · Loran - WebDAV 服务器配置与凭据保险库
// =============================================================================
// 落盘位置：~/.config/aetheris/webdav/<profile>/
//   servers.json  服务器列表（密码为密文）
//   vault.key     32 字节随机主密钥，权限 0600
//
// 威胁模型（如实记录，不夸大）：
//   - 防止配置文件被误备份、误同步或普通用户直接读取时泄露明文密码；
//   - 同一 Linux 用户/同一 home 下的恶意进程仍可同时读取 key 与密文，
//     因此这不等同于 TPM/Keyring 级别的硬件隔离；
//   - 本轮不引入 gnome-keyring/kwallet 常驻依赖，避免增加低配设备负担。
// =============================================================================

class WebDavStore : public QObject
{
    Q_OBJECT

public:
    explicit WebDavStore(QObject *parent = nullptr);

    // profile 只允许 [A-Za-z0-9_-]，用于隔离不同配置目录。
    bool setProfile(const QString &profileId, QString *error = nullptr);
    QString profileId() const { return m_profile; }

    bool load(QString *error = nullptr);
    bool save(QString *error = nullptr);

    // 返回给 QML 的安全视图：绝不含明文密码，只含 hasPassword / needsPassword。
    QVariantList servers() const;
    QVariantMap server(const QString &id) const;
    QString passwordFor(const QString &id) const;

    // password 字段为空且已有记录时，保留原密文。
    bool upsert(const QVariantMap &server, QString *error = nullptr);
    bool remove(const QString &id, QString *error = nullptr);

    QString configPath() const { return m_configPath; }

private:
    bool ensureKey(QString *error = nullptr);
    QString encryptPassword(const QString &plain, QString *error = nullptr) const;
    QString decryptPassword(const QString &encoded, bool *ok = nullptr) const;
    QVariantMap publicRecord(const QVariantMap &record) const;
    int indexOf(const QString &id) const;

    QString m_profile = QStringLiteral("shared");
    QString m_root;
    QString m_dir;
    QString m_configPath;
    QString m_keyPath;
    QByteArray m_key;
    QVariantList m_records;   // 内部记录：含 passwordEnc，绝不含明文
    bool m_loaded = false;
};
