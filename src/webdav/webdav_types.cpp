#include "webdav_types.h"

#include <QRegularExpression>
#include <QUrlQuery>

namespace WebDav {

QVariantMap Server::toMap(bool includePassword) const
{
    QVariantMap map;
    map.insert(QStringLiteral("id"), id);
    map.insert(QStringLiteral("name"), name);
    map.insert(QStringLiteral("url"), url);
    map.insert(QStringLiteral("username"), username);
    map.insert(QStringLiteral("allowSelfSigned"), allowSelfSigned);
    if (includePassword)
        map.insert(QStringLiteral("password"), password);
    return map;
}

QVariantMap Entry::toMap() const
{
    QVariantMap map;
    map.insert(QStringLiteral("name"), name);
    map.insert(QStringLiteral("path"), path);
    map.insert(QStringLiteral("contentType"), contentType);
    map.insert(QStringLiteral("isDir"), isDir);
    map.insert(QStringLiteral("size"), size);
    map.insert(QStringLiteral("modified"), modified.isValid() ? modified.toString(Qt::ISODate) : QString());
    return map;
}

QString normalizeServerUrl(const QString &input, bool *ok, QString *error)
{
    if (ok) *ok = false;
    auto fail = [&](const QString &message) {
        if (error) *error = message;
        return QString();
    };

    QString text = input.trimmed();
    if (text.isEmpty())
        return fail(QStringLiteral("服务器地址不能为空"));

    if (!text.contains(QStringLiteral("://")))
        text.prepend(QStringLiteral("http://"));

    QUrl url(text, QUrl::StrictMode);
    if (!url.isValid())
        return fail(QStringLiteral("服务器地址格式无效"));

    const QString scheme = url.scheme().toLower();
    if (scheme != QStringLiteral("http") && scheme != QStringLiteral("https"))
        return fail(QStringLiteral("仅支持 http:// 或 https:// 地址"));
    if (url.host().trimmed().isEmpty())
        return fail(QStringLiteral("服务器地址缺少主机名"));

    url.setQuery(QString());
    url.setFragment(QString());
    url.setUserInfo(QString());

    QString path = url.path();
    while (path.endsWith(QLatin1Char('/')) && path.size() > 1)
        path.chop(1);
    if (path.isEmpty())
        path = QStringLiteral("/");
    url.setPath(path);

    if (ok) *ok = true;
    return url.toString(QUrl::FullyEncoded);
}

QUrl buildUrl(const QString &baseUrl, const QString &path)
{
    QUrl base(baseUrl);
    QString basePath = QUrl::fromPercentEncoding(base.path().toUtf8());
    while (basePath.endsWith(QLatin1Char('/')) && basePath.size() > 1)
        basePath.chop(1);

    QString relative = path;
    if (!relative.startsWith(QLatin1Char('/')))
        relative.prepend(QLatin1Char('/'));
    if (relative == QStringLiteral("/"))
        relative.clear();

    QString full = basePath + relative;
    if (full.isEmpty())
        full = QStringLiteral("/");

    QString encoded;
    const QStringList segments = full.split(QLatin1Char('/'), Qt::SkipEmptyParts);
    for (const QString &segment : segments)
        encoded += QLatin1Char('/') + QString::fromLatin1(QUrl::toPercentEncoding(segment));
    if (encoded.isEmpty())
        encoded = QStringLiteral("/");

    QUrl result = base;
    result.setPath(encoded);
    return result;
}

QString hrefToPath(const QString &baseUrl, const QString &href)
{
    if (href.trimmed().isEmpty())
        return QString();

    QUrl url(href);
    QString hrefPath;
    if (url.isValid() && !url.scheme().isEmpty())
        hrefPath = url.path();
    else
        hrefPath = href;

    hrefPath = QUrl::fromPercentEncoding(hrefPath.toUtf8());

    QString basePath = QUrl::fromPercentEncoding(QUrl(baseUrl).path().toUtf8());
    while (basePath.endsWith(QLatin1Char('/')) && basePath.size() > 1)
        basePath.chop(1);
    if (basePath == QStringLiteral("/"))
        basePath.clear();

    if (!basePath.isEmpty() && hrefPath.startsWith(basePath))
        hrefPath = hrefPath.mid(basePath.size());

    if (hrefPath.isEmpty())
        hrefPath = QStringLiteral("/");
    if (!hrefPath.startsWith(QLatin1Char('/')))
        hrefPath.prepend(QLatin1Char('/'));
    while (hrefPath.size() > 1 && hrefPath.endsWith(QLatin1Char('/')))
        hrefPath.chop(1);
    return hrefPath;
}

bool isValidRemotePath(const QString &path, QString *error)
{
    if (!path.startsWith(QLatin1Char('/'))) {
        if (error) *error = QStringLiteral("远程路径必须以 / 开头");
        return false;
    }
    if (path.contains(QLatin1Char('\\')) || path.contains(QStringLiteral("//"))) {
        if (error) *error = QStringLiteral("远程路径包含非法字符");
        return false;
    }
    const QStringList segments = path.split(QLatin1Char('/'), Qt::KeepEmptyParts);
    for (const QString &segment : segments) {
        if (segment == QStringLiteral("..")) {
            if (error) *error = QStringLiteral("远程路径不允许包含 ..");
            return false;
        }
        if (segment.contains(QLatin1Char('\0'))) {
            if (error) *error = QStringLiteral("远程路径包含非法字符");
            return false;
        }
    }
    return true;
}

bool isValidName(const QString &name, QString *error)
{
    const QString trimmed = name.trimmed();
    if (trimmed.isEmpty()) {
        if (error) *error = QStringLiteral("名称不能为空");
        return false;
    }
    if (trimmed == QStringLiteral(".") || trimmed == QStringLiteral("..")) {
        if (error) *error = QStringLiteral("名称不合法");
        return false;
    }
    static const QRegularExpression forbidden(QStringLiteral("[\\\\/:*?\"<>|\\x00-\\x1f]"));
    if (trimmed.contains(forbidden)) {
        if (error) *error = QStringLiteral("名称不能包含 \\ / : * ? \" < > | 或控制字符");
        return false;
    }
    if (trimmed.size() > 200) {
        if (error) *error = QStringLiteral("名称过长");
        return false;
    }
    return true;
}

QString pathBaseName(const QString &path)
{
    QString trimmed = path;
    while (trimmed.size() > 1 && trimmed.endsWith(QLatin1Char('/')))
        trimmed.chop(1);
    if (trimmed == QStringLiteral("/") || trimmed.isEmpty())
        return QStringLiteral("/");
    const int slash = trimmed.lastIndexOf(QLatin1Char('/'));
    return slash >= 0 ? trimmed.mid(slash + 1) : trimmed;
}

} // namespace WebDav
