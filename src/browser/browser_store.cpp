#include "browser_store.h"

#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonArray>
#include <QJsonObject>
#include <QSaveFile>
#include <QStandardPaths>
#include <QDateTime>
#include <QUrl>
#include <QDebug>
#include <QTimer>

namespace {
constexpr int kMaxHistory = 500;
constexpr int kMaxClosedTabs = 12;
constexpr int kMaxDownloads = 200;

QString sanitizedUserId(const QString &raw)
{
    QString id = raw.trimmed();
    if (id.isEmpty())
        id = QStringLiteral("user_admin");
    for (QChar &ch : id) {
        if (!(ch.isLetterOrNumber() || ch == QLatin1Char('_') || ch == QLatin1Char('-')))
            ch = QLatin1Char('_');
    }
    return id;
}

QString hostOf(const QString &url)
{
    const QUrl u(url);
    QString host = u.host();
    if (host.startsWith(QStringLiteral("www.")))
        host = host.mid(4);
    return host;
}
} // namespace

BrowserStore::BrowserStore(QObject *parent)
    : QObject(parent)
{
    m_saveTimer = new QTimer(this);
    m_saveTimer->setSingleShot(true);
    m_saveTimer->setInterval(500);
    connect(m_saveTimer, &QTimer::timeout, this, [this]() {
        if (m_historyDirty) {
            m_historyDirty = false;
            saveList(QStringLiteral("history.json"), m_history);
        }
    });
}

BrowserStore::~BrowserStore()
{
    if (m_saveTimer)
        m_saveTimer->stop();
    if (m_historyDirty) {
        m_historyDirty = false;
        saveList(QStringLiteral("history.json"), m_history);
    }
}

void BrowserStore::scheduleHistorySave()
{
    m_historyDirty = true;
    if (m_saveTimer)
        m_saveTimer->start();
}

QString BrowserStore::basePath() const
{
    const QString override = qEnvironmentVariable("AETHERIS_BROWSER_DATA_DIR").trimmed();
    if (!override.isEmpty())
        return override;
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
            + QStringLiteral("/aetheris/browser");
}

QString BrowserStore::profilePath() const
{
    return basePath() + QStringLiteral("/profiles/") + sanitizedUserId(m_userId);
}

QString BrowserStore::filePath(const QString &name) const
{
    return profilePath() + QLatin1Char('/') + name;
}

void BrowserStore::setUser(const QString &userId)
{
    const QString next = sanitizedUserId(userId);
    if (next == m_userId && !m_rootPath.isEmpty())
        return;

    if (!m_rootPath.isEmpty())
        saveAll();
    if (m_saveTimer)
        m_saveTimer->stop();
    m_historyDirty = false;

    m_userId = next;
    m_rootPath = profilePath();
    QDir().mkpath(m_rootPath);
    QFile::setPermissions(m_rootPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner
                                       | QFileDevice::ExeOwner);
    loadAll();
    qInfo() << "[BROWSER-PROFILE] user=" << m_userId << "data=" << m_rootPath;
}

QVariantList BrowserStore::loadList(const QString &name) const
{
    QFile file(filePath(name));
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isArray())
        return {};
    return doc.array().toVariantList();
}

QVariantMap BrowserStore::loadMap(const QString &name) const
{
    QFile file(filePath(name));
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isObject())
        return {};
    return doc.object().toVariantMap();
}

void BrowserStore::saveList(const QString &name, const QVariantList &items)
{
    QDir().mkpath(profilePath());
    QSaveFile file(filePath(name));
    if (!file.open(QIODevice::WriteOnly))
        return;
    const QJsonDocument doc(QJsonArray::fromVariantList(items));
    file.write(doc.toJson(QJsonDocument::Compact));
    file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    if (!file.commit())
        qWarning() << "[BROWSER-PROFILE] 写入失败:" << filePath(name);
}

void BrowserStore::saveMap(const QString &name, const QVariantMap &map)
{
    QDir().mkpath(profilePath());
    QSaveFile file(filePath(name));
    if (!file.open(QIODevice::WriteOnly))
        return;
    const QJsonDocument doc(QJsonObject::fromVariantMap(map));
    file.write(doc.toJson(QJsonDocument::Compact));
    file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    if (!file.commit())
        qWarning() << "[BROWSER-PROFILE] 写入失败:" << filePath(name);
}

void BrowserStore::loadAll()
{
    m_history = loadList(QStringLiteral("history.json"));
    m_bookmarks = loadList(QStringLiteral("bookmarks.json"));
    m_closedTabs = loadList(QStringLiteral("closed_tabs.json"));
    m_quickLinks = loadList(QStringLiteral("quick_links.json"));
    m_downloads = loadList(QStringLiteral("downloads.json"));
    m_session = loadMap(QStringLiteral("session.json"));

    if (m_quickLinks.isEmpty() && !QFile::exists(filePath(QStringLiteral("quick_links.json")))) {
        m_quickLinks = QVariantList {
            QVariantMap { { QStringLiteral("title"), QStringLiteral("Bing") }, { QStringLiteral("url"), QStringLiteral("https://www.bing.com") }, { QStringLiteral("pinned"), true } },
            QVariantMap { { QStringLiteral("title"), QStringLiteral("哔哩哔哩") }, { QStringLiteral("url"), QStringLiteral("https://www.bilibili.com") }, { QStringLiteral("pinned"), true } },
            QVariantMap { { QStringLiteral("title"), QStringLiteral("GitHub") }, { QStringLiteral("url"), QStringLiteral("https://github.com") }, { QStringLiteral("pinned"), true } },
            QVariantMap { { QStringLiteral("title"), QStringLiteral("维基百科") }, { QStringLiteral("url"), QStringLiteral("https://zh.wikipedia.org") }, { QStringLiteral("pinned"), true } },
            QVariantMap { { QStringLiteral("title"), QStringLiteral("YouTube") }, { QStringLiteral("url"), QStringLiteral("https://www.youtube.com") }, { QStringLiteral("pinned"), true } },
            QVariantMap { { QStringLiteral("title"), QStringLiteral("爱奇艺") }, { QStringLiteral("url"), QStringLiteral("https://www.iqiyi.com") }, { QStringLiteral("pinned"), true } }
        };
    }

    const QVariantMap defaults {
        { QStringLiteral("desktopUserAgent"), true },
        { QStringLiteral("defaultZoom"), 1.5 },
        { QStringLiteral("zoomSchemaVersion"), 2 },
        { QStringLiteral("restoreSession"), true },
        { QStringLiteral("searchEngine"), QStringLiteral("https://www.bing.com/search?q=") },
        { QStringLiteral("autoHideChrome"), true },
        { QStringLiteral("chromeTimeoutMs"), 9000 },
        { QStringLiteral("memorySaver"), true },
        { QStringLiteral("maxTabs"), 12 },
        { QStringLiteral("pointerSpeed"), 22.0 },
        { QStringLiteral("gamepad.confirm"), QStringLiteral("A") },
        { QStringLiteral("gamepad.back"), QStringLiteral("B") },
        { QStringLiteral("gamepad.menu"), QStringLiteral("START") },
        { QStringLiteral("gamepad.history"), QStringLiteral("Y") },
        { QStringLiteral("gamepad.address"), QStringLiteral("VIEW") },
        { QStringLiteral("gamepad.newTab"), QStringLiteral("X") },
        { QStringLiteral("gamepad.nextTab"), QStringLiteral("R1") },
        { QStringLiteral("gamepad.prevTab"), QStringLiteral("L1") },
        { QStringLiteral("keyboard.address"), QStringLiteral("Ctrl+L") },
        { QStringLiteral("keyboard.newTab"), QStringLiteral("Ctrl+T") },
        { QStringLiteral("keyboard.closeTab"), QStringLiteral("Ctrl+W") },
        { QStringLiteral("keyboard.reopenTab"), QStringLiteral("Ctrl+Shift+T") },
        { QStringLiteral("keyboard.history"), QStringLiteral("Ctrl+H") },
        { QStringLiteral("keyboard.bookmarks"), QStringLiteral("Ctrl+Shift+B") },
        { QStringLiteral("keyboard.downloads"), QStringLiteral("Ctrl+J") },
        { QStringLiteral("keyboard.find"), QStringLiteral("Ctrl+F") },
        { QStringLiteral("keyboard.reload"), QStringLiteral("Ctrl+R") },
        { QStringLiteral("keyboard.tabs"), QStringLiteral("Ctrl+Tab") }
    };
    const QVariantMap stored = loadMap(QStringLiteral("settings.json"));
    m_settings = defaults;
    for (auto it = stored.constBegin(); it != stored.constEnd(); ++it)
        m_settings.insert(it.key(), it.value());
    // 一次性迁移：旧版本默认缩放为 1.0，大屏版本升级默认至 1.5（150%）。
    const int schemaVer = stored.value(QStringLiteral("zoomSchemaVersion"), 0).toInt();
    if (schemaVer < 2) {
        if (!stored.contains(QStringLiteral("defaultZoom"))
                || qFuzzyCompare(stored.value(QStringLiteral("defaultZoom")).toDouble(), 1.0)) {
            m_settings.insert(QStringLiteral("defaultZoom"), 1.5);
        }
        m_settings.insert(QStringLiteral("zoomSchemaVersion"), 2);
        saveMap(QStringLiteral("settings.json"), m_settings);
    }
}

void BrowserStore::saveAll()
{
    saveList(QStringLiteral("history.json"), m_history);
    saveList(QStringLiteral("bookmarks.json"), m_bookmarks);
    saveList(QStringLiteral("closed_tabs.json"), m_closedTabs);
    saveList(QStringLiteral("quick_links.json"), m_quickLinks);
    saveList(QStringLiteral("downloads.json"), m_downloads);
    saveMap(QStringLiteral("settings.json"), m_settings);
    saveMap(QStringLiteral("session.json"), m_session);
}

void BrowserStore::recordVisit(const QString &url, const QString &title, const QString &icon)
{
    const QUrl parsed(url);
    if (!parsed.isValid()
            || (parsed.scheme() != QStringLiteral("https")
                && parsed.scheme() != QStringLiteral("http")))
        return;

    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    QString finalTitle = title.trimmed();
    if (finalTitle.isEmpty())
        finalTitle = hostOf(url);
    if (finalTitle.isEmpty())
        finalTitle = url;

    QVariantList next;
    bool replaced = false;
    for (const QVariant &entry : m_history) {
        QVariantMap item = entry.toMap();
        if (item.value(QStringLiteral("url")).toString() == url) {
            item.insert(QStringLiteral("title"), finalTitle);
            item.insert(QStringLiteral("icon"), icon);
            item.insert(QStringLiteral("visitedAt"), now);
            item.insert(QStringLiteral("visitCount"),
                        item.value(QStringLiteral("visitCount")).toInt() + 1);
            next.prepend(item);
            replaced = true;
        } else {
            next.append(item);
        }
    }
    if (!replaced) {
        next.prepend(QVariantMap {
            { QStringLiteral("url"), url },
            { QStringLiteral("title"), finalTitle },
            { QStringLiteral("icon"), icon },
            { QStringLiteral("visitedAt"), now },
            { QStringLiteral("visitCount"), 1 }
        });
    }
    while (next.size() > kMaxHistory)
        next.removeLast();
    m_history = next;
    scheduleHistorySave();
}

void BrowserStore::removeHistory(const QString &url)
{
    for (int i = 0; i < m_history.size(); ++i) {
        if (m_history.at(i).toMap().value(QStringLiteral("url")).toString() == url) {
            m_history.removeAt(i);
            saveList(QStringLiteral("history.json"), m_history);
            return;
        }
    }
}

void BrowserStore::clearHistory()
{
    m_history.clear();
    saveList(QStringLiteral("history.json"), m_history);
}

bool BrowserStore::isBookmarked(const QString &url) const
{
    for (const QVariant &entry : m_bookmarks) {
        if (entry.toMap().value(QStringLiteral("url")).toString() == url)
            return true;
    }
    return false;
}

bool BrowserStore::addBookmark(const QString &title, const QString &url, const QString &icon)
{
    if (url.trimmed().isEmpty() || isBookmarked(url))
        return false;
    QString finalTitle = title.trimmed();
    if (finalTitle.isEmpty())
        finalTitle = hostOf(url);
    QVariantList next = m_bookmarks;
    next.prepend(QVariantMap {
        { QStringLiteral("url"), url },
        { QStringLiteral("title"), finalTitle },
        { QStringLiteral("icon"), icon },
        { QStringLiteral("createdAt"), QDateTime::currentMSecsSinceEpoch() }
    });
    m_bookmarks = next;
    saveList(QStringLiteral("bookmarks.json"), m_bookmarks);
    return true;
}

bool BrowserStore::removeBookmark(const QString &url)
{
    for (int i = 0; i < m_bookmarks.size(); ++i) {
        if (m_bookmarks.at(i).toMap().value(QStringLiteral("url")).toString() == url) {
            m_bookmarks.removeAt(i);
            saveList(QStringLiteral("bookmarks.json"), m_bookmarks);
            return true;
        }
    }
    return false;
}

bool BrowserStore::toggleBookmark(const QString &title, const QString &url, const QString &icon)
{
    if (isBookmarked(url)) {
        removeBookmark(url);
        return false;
    }
    addBookmark(title, url, icon);
    return true;
}

void BrowserStore::clearBookmarks()
{
    m_bookmarks.clear();
    saveList(QStringLiteral("bookmarks.json"), m_bookmarks);
}

void BrowserStore::pushClosedTab(const QString &url, const QString &title)
{
    if (url.trimmed().isEmpty())
        return;
    QVariantList next = m_closedTabs;
    next.prepend(QVariantMap {
        { QStringLiteral("url"), url },
        { QStringLiteral("title"), title.trimmed().isEmpty() ? hostOf(url) : title },
        { QStringLiteral("closedAt"), QDateTime::currentMSecsSinceEpoch() }
    });
    while (next.size() > kMaxClosedTabs)
        next.removeLast();
    m_closedTabs = next;
    saveList(QStringLiteral("closed_tabs.json"), m_closedTabs);
}

QVariantMap BrowserStore::takeClosedTab()
{
    if (m_closedTabs.isEmpty())
        return {};
    const QVariantMap entry = m_closedTabs.takeFirst().toMap();
    saveList(QStringLiteral("closed_tabs.json"), m_closedTabs);
    return entry;
}

void BrowserStore::clearClosedTabs()
{
    m_closedTabs.clear();
    saveList(QStringLiteral("closed_tabs.json"), m_closedTabs);
}

bool BrowserStore::addQuickLink(const QString &title, const QString &url)
{
    const QString cleanedUrl = url.trimmed();
    if (cleanedUrl.isEmpty())
        return false;
    for (const QVariant &entry : m_quickLinks) {
        if (entry.toMap().value(QStringLiteral("url")).toString() == cleanedUrl)
            return false;
    }
    QString finalTitle = title.trimmed();
    if (finalTitle.isEmpty())
        finalTitle = hostOf(cleanedUrl);
    if (finalTitle.isEmpty())
        finalTitle = cleanedUrl;
    m_quickLinks.append(QVariantMap {
        { QStringLiteral("title"), finalTitle },
        { QStringLiteral("url"), cleanedUrl },
        { QStringLiteral("pinned"), true }
    });
    saveList(QStringLiteral("quick_links.json"), m_quickLinks);
    return true;
}

bool BrowserStore::removeQuickLink(const QString &url)
{
    for (int i = 0; i < m_quickLinks.size(); ++i) {
        if (m_quickLinks.at(i).toMap().value(QStringLiteral("url")).toString() == url) {
            m_quickLinks.removeAt(i);
            saveList(QStringLiteral("quick_links.json"), m_quickLinks);
            return true;
        }
    }
    return false;
}

void BrowserStore::clearQuickLinks()
{
    m_quickLinks.clear();
    saveList(QStringLiteral("quick_links.json"), m_quickLinks);
}

void BrowserStore::setDownloads(const QVariantList &items)
{
    m_downloads = items;
    while (m_downloads.size() > kMaxDownloads)
        m_downloads.removeLast();
    saveList(QStringLiteral("downloads.json"), m_downloads);
}

void BrowserStore::appendDownload(const QVariantMap &item)
{
    QVariantList next = m_downloads;
    next.prepend(item);
    setDownloads(next);
}

void BrowserStore::updateDownload(const QString &id, const QVariantMap &patch)
{
    for (int i = 0; i < m_downloads.size(); ++i) {
        QVariantMap item = m_downloads.at(i).toMap();
        if (item.value(QStringLiteral("id")).toString() == id) {
            for (auto it = patch.constBegin(); it != patch.constEnd(); ++it)
                item.insert(it.key(), it.value());
            m_downloads[i] = item;
            saveList(QStringLiteral("downloads.json"), m_downloads);
            return;
        }
    }
}

void BrowserStore::removeDownload(const QString &id)
{
    for (int i = 0; i < m_downloads.size(); ++i) {
        if (m_downloads.at(i).toMap().value(QStringLiteral("id")).toString() == id) {
            m_downloads.removeAt(i);
            saveList(QStringLiteral("downloads.json"), m_downloads);
            return;
        }
    }
}

void BrowserStore::clearDownloads()
{
    m_downloads.clear();
    saveList(QStringLiteral("downloads.json"), m_downloads);
}

QVariant BrowserStore::setting(const QString &key, const QVariant &fallback) const
{
    if (m_settings.contains(key))
        return m_settings.value(key);
    return fallback;
}

void BrowserStore::setSetting(const QString &key, const QVariant &value)
{
    m_settings.insert(key, value);
    saveMap(QStringLiteral("settings.json"), m_settings);
}

void BrowserStore::saveSession(const QVariantList &tabs, int activeIndex)
{
    m_session = QVariantMap {
        { QStringLiteral("tabs"), tabs },
        { QStringLiteral("activeIndex"), activeIndex },
        { QStringLiteral("updatedAt"), QDateTime::currentMSecsSinceEpoch() }
    };
    saveMap(QStringLiteral("session.json"), m_session);
}

void BrowserStore::clearSession()
{
    m_session.clear();
    saveMap(QStringLiteral("session.json"), m_session);
}

void BrowserStore::clearAll()
{
    m_history.clear();
    m_bookmarks.clear();
    m_closedTabs.clear();
    m_downloads.clear();
    m_session.clear();
    m_settings.clear();
    saveAll();
    loadAll();
}