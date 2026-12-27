#include "webdav_store.h"
#include "webdav_types.h"

#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QUuid>
#include <QDebug>

#include <sodium.h>

namespace {
constexpr int kNonceBytes = crypto_secretbox_NONCEBYTES;
constexpr int kKeyBytes = crypto_secretbox_KEYBYTES;

bool sodiumReady()
{
    static const bool ready = (sodium_init() >= 0);
    return ready;
}

void restrictFile(const QString &path)
{
    QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
}

void restrictDir(const QString &path)
{
    QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner
                                | QFileDevice::ExeOwner);
}
} // namespace

WebDavStore::WebDavStore(QObject *parent)
    : QObject(parent)
{
    sodiumReady();
    // 测试可通过 AETHERIS_WEBDAV_TEST_ROOT 指向临时目录；生产环境忽略该变量。
    m_root = qEnvironmentVariable("AETHERIS_WEBDAV_TEST_ROOT");
    if (m_root.isEmpty())
        m_root = QDir::homePath() + QStringLiteral("/.config/aetheris/webdav");
    m_dir = m_root + QStringLiteral("/shared");
    m_configPath = m_dir + QStringLiteral("/servers.json");
    m_keyPath = m_dir + QStringLiteral("/vault.key");
}

bool WebDavStore::setProfile(const QString &profileId, QString *error)
{
    QString sanitized = profileId.trimmed();
    if (sanitized.isEmpty())
        sanitized = QStringLiteral("shared");
    static const QRegularExpression allowed(QStringLiteral("^[A-Za-z0-9_-]{1,64}$"));
    if (!allowed.match(sanitized).hasMatch()) {
        if (error) *error = QStringLiteral("用户配置标识不合法");
        return false;
    }
    if (m_profile == sanitized && m_loaded)
        return true;

    m_profile = sanitized;
    m_dir = m_root + QLatin1Char('/') + sanitized;
    m_configPath = m_dir + QStringLiteral("/servers.json");
    m_keyPath = m_dir + QStringLiteral("/vault.key");
    m_key.clear();
    m_loaded = false;
    m_records.clear();
    return load(error);
}

bool WebDavStore::ensureKey(QString *error)
{
    if (!sodiumReady()) {
        if (error) *error = QStringLiteral("libsodium 初始化失败，无法安全保存凭据");
        return false;
    }
    if (!m_key.isEmpty())
        return true;

    QFile keyFile(m_keyPath);
    if (keyFile.exists()) {
        if (!keyFile.open(QIODevice::ReadOnly)) {
            if (error) *error = QStringLiteral("无法读取 WebDAV 凭据密钥");
            return false;
        }
        m_key = keyFile.readAll();
        keyFile.close();
        if (m_key.size() != kKeyBytes) {
            qWarning() << "[WebDAV] vault key size invalid; regenerating (existing passwords will need re-entry)";
            m_key.clear();
        }
    }

    if (m_key.isEmpty()) {
        if (!QDir().mkpath(m_dir)) {
            if (error) *error = QStringLiteral("无法创建 WebDAV 配置目录");
            return false;
        }
        restrictDir(m_dir);
        m_key.resize(kKeyBytes);
        randombytes_buf(m_key.data(), static_cast<size_t>(m_key.size()));

        QSaveFile file(m_keyPath);
        if (!file.open(QIODevice::WriteOnly)) {
            if (error) *error = QStringLiteral("无法创建 WebDAV 凭据密钥");
            m_key.clear();
            return false;
        }
        file.write(m_key);
        if (!file.commit()) {
            if (error) *error = QStringLiteral("无法写入 WebDAV 凭据密钥");
            m_key.clear();
            return false;
        }
        restrictFile(m_keyPath);
    }
    return true;
}

QString WebDavStore::encryptPassword(const QString &plain, QString *error) const
{
    if (plain.isEmpty())
        return QString();
    if (m_key.size() != kKeyBytes) {
        if (error) *error = QStringLiteral("凭据密钥不可用");
        return QString();
    }

    QByteArray nonce(kNonceBytes, Qt::Uninitialized);
    randombytes_buf(nonce.data(), static_cast<size_t>(nonce.size()));
    QByteArray cipher(plain.toUtf8().size() + crypto_secretbox_MACBYTES, Qt::Uninitialized);
    if (crypto_secretbox_easy(reinterpret_cast<unsigned char *>(cipher.data()),
                              reinterpret_cast<const unsigned char *>(plain.toUtf8().constData()),
                              static_cast<unsigned long long>(plain.toUtf8().size()),
                              reinterpret_cast<const unsigned char *>(nonce.constData()),
                              reinterpret_cast<const unsigned char *>(m_key.constData())) != 0) {
        if (error) *error = QStringLiteral("密码加密失败");
        return QString();
    }
    QByteArray packed = nonce + cipher;
    return QString::fromLatin1(packed.toBase64());
}

QString WebDavStore::decryptPassword(const QString &encoded, bool *ok) const
{
    if (ok) *ok = false;
    if (encoded.isEmpty())
        return QString();
    if (m_key.size() != kKeyBytes)
        return QString();

    const QByteArray packed = QByteArray::fromBase64(encoded.toLatin1());
    if (packed.size() < kNonceBytes + crypto_secretbox_MACBYTES)
        return QString();

    const QByteArray nonce = packed.left(kNonceBytes);
    const QByteArray cipher = packed.mid(kNonceBytes);
    QByteArray plain(cipher.size() - crypto_secretbox_MACBYTES, Qt::Uninitialized);
    if (crypto_secretbox_open_easy(reinterpret_cast<unsigned char *>(plain.data()),
                                   reinterpret_cast<const unsigned char *>(cipher.constData()),
                                   static_cast<unsigned long long>(cipher.size()),
                                   reinterpret_cast<const unsigned char *>(nonce.constData()),
                                   reinterpret_cast<const unsigned char *>(m_key.constData())) != 0) {
        return QString();
    }
    if (ok) *ok = true;
    return QString::fromUtf8(plain);
}

bool WebDavStore::load(QString *error)
{
    m_loaded = true;
    m_records.clear();

    if (!ensureKey(error))
        return false;

    QFile file(m_configPath);
    if (!file.exists())
        return true;
    if (!file.open(QIODevice::ReadOnly)) {
        if (error) *error = QStringLiteral("无法读取 WebDAV 配置");
        return false;
    }
    const QByteArray data = file.readAll();
    file.close();

    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(data, &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
        if (error) *error = QStringLiteral("WebDAV 配置损坏，无法解析");
        return false;
    }

    const QJsonArray array = doc.object().value(QStringLiteral("servers")).toArray();
    for (const QJsonValue &value : array) {
        if (!value.isObject())
            continue;
        const QJsonObject obj = value.toObject();
        QVariantMap record;
        record.insert(QStringLiteral("id"), obj.value(QStringLiteral("id")).toString());
        record.insert(QStringLiteral("name"), obj.value(QStringLiteral("name")).toString());
        record.insert(QStringLiteral("url"), obj.value(QStringLiteral("url")).toString());
        record.insert(QStringLiteral("username"), obj.value(QStringLiteral("username")).toString());
        record.insert(QStringLiteral("passwordEnc"), obj.value(QStringLiteral("passwordEnc")).toString());
        record.insert(QStringLiteral("allowSelfSigned"), obj.value(QStringLiteral("allowSelfSigned")).toBool());
        if (record.value(QStringLiteral("id")).toString().isEmpty())
            continue;
        m_records.append(record);
    }
    return true;
}

bool WebDavStore::save(QString *error)
{
    if (!ensureKey(error))
        return false;

    QJsonArray array;
    for (const QVariant &value : m_records) {
        const QVariantMap record = value.toMap();
        QJsonObject obj;
        obj.insert(QStringLiteral("id"), record.value(QStringLiteral("id")).toString());
        obj.insert(QStringLiteral("name"), record.value(QStringLiteral("name")).toString());
        obj.insert(QStringLiteral("url"), record.value(QStringLiteral("url")).toString());
        obj.insert(QStringLiteral("username"), record.value(QStringLiteral("username")).toString());
        obj.insert(QStringLiteral("passwordEnc"), record.value(QStringLiteral("passwordEnc")).toString());
        obj.insert(QStringLiteral("allowSelfSigned"), record.value(QStringLiteral("allowSelfSigned")).toBool());
        array.append(obj);
    }

    QJsonObject root;
    root.insert(QStringLiteral("version"), 1);
    root.insert(QStringLiteral("servers"), array);

    if (!QDir().mkpath(m_dir)) {
        if (error) *error = QStringLiteral("无法创建 WebDAV 配置目录");
        return false;
    }
    restrictDir(m_dir);

    QSaveFile file(m_configPath);
    if (!file.open(QIODevice::WriteOnly)) {
        if (error) *error = QStringLiteral("无法写入 WebDAV 配置");
        return false;
    }
    file.write(QJsonDocument(root).toJson(QJsonDocument::Indented));
    if (!file.commit()) {
        if (error) *error = QStringLiteral("保存 WebDAV 配置失败");
        return false;
    }
    restrictFile(m_configPath);
    return true;
}

QVariantMap WebDavStore::publicRecord(const QVariantMap &record) const
{
    QVariantMap map;
    map.insert(QStringLiteral("id"), record.value(QStringLiteral("id")));
    map.insert(QStringLiteral("name"), record.value(QStringLiteral("name")));
    map.insert(QStringLiteral("url"), record.value(QStringLiteral("url")));
    map.insert(QStringLiteral("username"), record.value(QStringLiteral("username")));
    map.insert(QStringLiteral("allowSelfSigned"), record.value(QStringLiteral("allowSelfSigned")));
    const QString encrypted = record.value(QStringLiteral("passwordEnc")).toString();
    map.insert(QStringLiteral("hasPassword"), !encrypted.isEmpty());
    bool ok = false;
    if (!encrypted.isEmpty()) {
        const QString plain = decryptPassword(encrypted, &ok);
        map.insert(QStringLiteral("needsPassword"), !ok && plain.isEmpty());
    } else {
        map.insert(QStringLiteral("needsPassword"), false);
    }
    return map;
}

QVariantList WebDavStore::servers() const
{
    QVariantList result;
    for (const QVariant &value : m_records)
        result.append(publicRecord(value.toMap()));
    return result;
}

int WebDavStore::indexOf(const QString &id) const
{
    for (int i = 0; i < m_records.size(); ++i) {
        if (m_records[i].toMap().value(QStringLiteral("id")).toString() == id)
            return i;
    }
    return -1;
}

QVariantMap WebDavStore::server(const QString &id) const
{
    const int index = indexOf(id);
    if (index < 0)
        return {};
    return publicRecord(m_records[index].toMap());
}

QString WebDavStore::passwordFor(const QString &id) const
{
    const int index = indexOf(id);
    if (index < 0)
        return QString();
    bool ok = false;
    return decryptPassword(m_records[index].toMap().value(QStringLiteral("passwordEnc")).toString(), &ok);
}

bool WebDavStore::upsert(const QVariantMap &server, QString *error)
{
    if (!ensureKey(error))
        return false;

    bool urlOk = false;
    QString urlError;
    const QString url = WebDav::normalizeServerUrl(server.value(QStringLiteral("url")).toString(), &urlOk, &urlError);
    if (!urlOk) {
        if (error) *error = urlError;
        return false;
    }

    QString name = server.value(QStringLiteral("name")).toString().trimmed();
    if (name.isEmpty())
        name = QUrl(url).host();

    QString id = server.value(QStringLiteral("id")).toString().trimmed();
    const int existingIndex = id.isEmpty() ? -1 : indexOf(id);
    if (id.isEmpty())
        id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    // 允许调用方预生成 id（QML 保存后需要立即拿到 id）；此时按新增处理。

    QVariantMap record;
    record.insert(QStringLiteral("id"), id);
    record.insert(QStringLiteral("name"), name);
    record.insert(QStringLiteral("url"), url);
    record.insert(QStringLiteral("username"), server.value(QStringLiteral("username")).toString());
    record.insert(QStringLiteral("allowSelfSigned"), server.value(QStringLiteral("allowSelfSigned")).toBool());

    const QString plainPassword = server.value(QStringLiteral("password")).toString();
    if (!plainPassword.isEmpty()) {
        const QString encrypted = encryptPassword(plainPassword, error);
        if (encrypted.isEmpty()) {
            if (error) *error = QStringLiteral("密码加密失败");
            return false;
        }
        record.insert(QStringLiteral("passwordEnc"), encrypted);
    } else if (existingIndex >= 0) {
        record.insert(QStringLiteral("passwordEnc"),
                      m_records[existingIndex].toMap().value(QStringLiteral("passwordEnc")).toString());
    } else {
        record.insert(QStringLiteral("passwordEnc"), QString());
    }

    if (existingIndex >= 0)
        m_records[existingIndex] = record;
    else
        m_records.append(record);

    if (!save(error)) {
        // 回滚内存状态，避免 UI 显示未落盘的配置。
        load(nullptr);
        return false;
    }
    return true;
}

bool WebDavStore::remove(const QString &id, QString *error)
{
    const int index = indexOf(id);
    if (index < 0) {
        if (error) *error = QStringLiteral("服务器不存在");
        return false;
    }
    m_records.removeAt(index);
    if (!save(error)) {
        load(nullptr);
        return false;
    }
    return true;
}
