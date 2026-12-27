#include "license_registry.h"

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QDebug>

LicenseRegistry::LicenseRegistry(QObject *parent)
    : QObject(parent)
{
    load();
}

QString LicenseRegistry::resourcePath(const QString &relative)
{
    const QStringList prefixes = {
        QStringLiteral(":/qt/qml/Aetheris/licenses/"),
        QStringLiteral(":/Aetheris/licenses/"),
        QStringLiteral(":/licenses/")
    };
    for (const QString &prefix : prefixes) {
        const QString path = prefix + relative;
        if (QFile::exists(path))
            return path;
    }
    return QString();
}

void LicenseRegistry::load()
{
    const QString path = resourcePath(QStringLiteral("notices.json"));
    if (path.isEmpty()) {
        qWarning() << "[Licenses] notices.json resource missing";
        return;
    }
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        qWarning() << "[Licenses] cannot open" << path;
        return;
    }
    QJsonParseError error;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !doc.isObject()) {
        qWarning() << "[Licenses] invalid notices.json:" << error.errorString();
        return;
    }

    const QJsonObject root = doc.object();
    m_generatedAt = root.value(QStringLiteral("generatedAt")).toString();
    const QJsonArray array = root.value(QStringLiteral("components")).toArray();
    m_components.clear();
    for (const QJsonValue &value : array) {
        if (!value.isObject())
            continue;
        QVariantMap component = value.toObject().toVariantMap();
        const QString licenseId = component.value(QStringLiteral("licenseId")).toString();
        component.insert(QStringLiteral("hasText"),
                         !resourcePath(QStringLiteral("texts/") + licenseId + QStringLiteral(".txt")).isEmpty());
        m_components.append(component);
    }

    const QJsonArray fontArray = root.value(QStringLiteral("fontNotices")).toArray();
    m_fontNotices.clear();
    for (const QJsonValue &value : fontArray) {
        if (!value.isObject())
            continue;
        QVariantMap fontNotice = value.toObject().toVariantMap();
        const QString licenseId = fontNotice.value(QStringLiteral("licenseId")).toString();
        fontNotice.insert(QStringLiteral("hasText"),
                          !resourcePath(QStringLiteral("texts/") + licenseId + QStringLiteral(".txt")).isEmpty());
        m_fontNotices.append(fontNotice);
    }

    m_available = !m_components.isEmpty() || !m_fontNotices.isEmpty();
    emit ready();
    qInfo() << "[Licenses] loaded" << m_components.size() << "open-source components and"
            << m_fontNotices.size() << "font notices";
}

QString LicenseRegistry::licenseText(const QString &licenseId)
{
    if (licenseId.isEmpty())
        return QString();
    if (m_textCache.contains(licenseId))
        return m_textCache.value(licenseId);

    const QString path = resourcePath(QStringLiteral("texts/") + licenseId + QStringLiteral(".txt"));
    if (path.isEmpty()) {
        return QStringLiteral("许可证正文缺失：%1").arg(licenseId);
    }
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        return QStringLiteral("无法读取许可证正文：%1").arg(licenseId);
    }
    const QString text = QString::fromUtf8(file.readAll());
    m_textCache.insert(licenseId, text);
    return text;
}

QString LicenseRegistry::categoryLabel(const QString &category) const
{
    if (category == QStringLiteral("aetheris")) return QStringLiteral("Aetheris 自身代码");
    if (category == QStringLiteral("distributed")) return QStringLiteral("随产品分发的第三方开源组件");
    if (category == QStringLiteral("rust")) return QStringLiteral("Rust 直接依赖");
    if (category == QStringLiteral("runtime")) return QStringLiteral("系统运行时依赖（发行版提供）");
    if (category == QStringLiteral("font")) return QStringLiteral("字体授权（免费商用，非开源）");
    if (category == QStringLiteral("build")) return QStringLiteral("仅构建/开发使用");
    if (category == QStringLiteral("test")) return QStringLiteral("仅测试/验收使用");
    return category;
}
