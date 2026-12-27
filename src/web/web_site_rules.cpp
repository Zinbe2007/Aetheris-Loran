#include "web_site_rules.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QVariantList>

WebSiteRules::WebSiteRules(QObject *parent)
    : QObject(parent)
{
    reload();
}

QString WebSiteRules::configPath() const
{
    // 固定目录，避免受 QCoreApplication 名称影响：~/.config/aetheris/web_rules.json
    const QString base = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation);
    return QDir(base).filePath(QStringLiteral("aetheris/web_rules.json"));
}

QVariantMap WebSiteRules::defaultRule()
{
    QVariantMap rule;
    rule.insert(QStringLiteral("script"), true);            // 注入受控适配脚本
    rule.insert(QStringLiteral("navigation"), QStringLiteral("managed"));
    rule.insert(QStringLiteral("scroll"), true);
    rule.insert(QStringLiteral("mediaKeys"), true);
    rule.insert(QStringLiteral("textInput"), true);
    return rule;
}

QVariantMap WebSiteRules::sanitizeRule(const QVariantMap &raw, const QVariantMap &fallback)
{
    QVariantMap result = fallback;

    if (raw.contains(QStringLiteral("script")))
        result.insert(QStringLiteral("script"), raw.value(QStringLiteral("script")).toBool());

    const QString mode = raw.value(QStringLiteral("navigation")).toString().toLower();
    if (mode == QLatin1String("managed") || mode == QLatin1String("native")
            || mode == QLatin1String("off")) {
        result.insert(QStringLiteral("navigation"), mode);
    }

    for (const QString &key : { QStringLiteral("scroll"), QStringLiteral("mediaKeys"),
                                QStringLiteral("textInput") }) {
        if (raw.contains(key))
            result.insert(key, raw.value(key).toBool());
    }

    return result;
}

void WebSiteRules::applyDocument(const QVariantMap &document)
{
    m_default = sanitizeRule(document.value(QStringLiteral("default")).toMap(), defaultRule());

    m_sites.clear();
    const QVariantList sites = document.value(QStringLiteral("sites")).toList();
    for (const QVariant &entry : sites) {
        const QVariantMap raw = entry.toMap();
        const QString pattern = raw.value(QStringLiteral("match")).toString().trimmed();
        if (pattern.isEmpty())
            continue;

        QVariantMap site = sanitizeRule(raw, m_default);
        site.insert(QStringLiteral("match"), pattern);
        m_sites.append(site);
    }

    emit rulesChanged();
}

bool WebSiteRules::reload()
{
    QVariantMap document;
    document.insert(QStringLiteral("default"), defaultRule());
    document.insert(QStringLiteral("sites"), QVariantList());

    const QString path = configPath();
    QFile file(path);
    if (file.open(QIODevice::ReadOnly)) {
        QJsonParseError error { };
        const QJsonDocument parsed = QJsonDocument::fromJson(file.readAll(), &error);
        if (error.error == QJsonParseError::NoError && parsed.isObject()) {
            document = parsed.object().toVariantMap();
        } else {
            qWarning() << "[WebSiteRules] 配置文件解析失败，回退内建默认规则:" << error.errorString();
        }
    }

    applyDocument(document);
    return true;
}

void WebSiteRules::setRulesForTesting(const QVariantMap &document)
{
    applyDocument(document);
}

bool WebSiteRules::matches(const QString &pattern, const QUrl &url)
{
    if (pattern.isEmpty() || !url.isValid())
        return false;

    const QString host = url.host().toLower();
    const QString fullUrl = url.toDisplayString().toLower();
    QString p = pattern.trimmed().toLower();

    // 带协议的精确/前缀匹配，例如 file:///home/, https://example.com/portal
    if (p.contains(QLatin1String("://"))) {
        if (p.endsWith(QLatin1Char('/')))
            return fullUrl.startsWith(p);
        return fullUrl == p;
    }

    // 含路径的站点规则，例如 example.com/account
    if (p.contains(QLatin1Char('/'))) {
        const QString hostPart = p.section(QLatin1Char('/'), 0, 0);
        const QString pathPart = p.mid(hostPart.length());
        const bool hostOk = host == hostPart
                || (hostPart.startsWith(QLatin1String("*."))
                    && host.endsWith(hostPart.mid(1)));
        return hostOk && url.path().toLower().startsWith(pathPart);
    }

    // 通配符：*.example.com 只匹配子域；example.com 匹配其自身与所有子域。
    if (p.startsWith(QLatin1String("*."))) {
        p = p.mid(2);
        return host.endsWith(QLatin1Char('.') + p);
    }

    return host == p || host.endsWith(QLatin1Char('.') + p);
}

QVariantMap WebSiteRules::ruleFor(const QUrl &url) const
{
    QVariantMap rule = m_default;
    for (const QVariant &entry : m_sites) {
        const QVariantMap site = entry.toMap();
        if (matches(site.value(QStringLiteral("match")).toString(), url)) {
            rule = sanitizeRule(site, rule);
            break;
        }
    }
    return rule;
}

bool WebSiteRules::scriptEnabledFor(const QUrl &url) const
{
    return ruleFor(url).value(QStringLiteral("script"), true).toBool();
}

QString WebSiteRules::navigationModeFor(const QUrl &url) const
{
    return ruleFor(url).value(QStringLiteral("navigation"), QStringLiteral("managed")).toString();
}