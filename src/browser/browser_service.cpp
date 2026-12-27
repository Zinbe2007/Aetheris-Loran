#include "browser_service.h"

#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFileInfo>
#include <QStandardPaths>
#include <QUrl>
#include <QUrlQuery>
#include <QDebug>

#ifdef AETHERIS_HAVE_WEBENGINE
#include <QWebEngineCookieStore>
#endif

namespace {
constexpr const char *kDesktopUserAgent =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/120.0.0.0 Safari/537.36 AetherisBrowser/1.0";
constexpr const char *kMobileUserAgent =
        "Mozilla/5.0 (X11; Linux; Aetheris Loran) AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/120.0.0.0 Safari/537.36 AetherisBrowser/1.0";

QString downloadStateName(int state)
{
    switch (state) {
    case 0: return QStringLiteral("requested");
    case 1: return QStringLiteral("progress");
    case 2: return QStringLiteral("completed");
    case 3: return QStringLiteral("cancelled");
    case 4: return QStringLiteral("interrupted");
    default: return QStringLiteral("unknown");
    }
}

double clampZoom(double zoom)
{
    return qBound(0.25, zoom, 3.0);
}
} // namespace

BrowserService::BrowserService(QObject *parent)
    : QObject(parent)
{
    m_store = new BrowserStore(this);
    m_tabs = new BrowserTabsModel(this);

    m_sessionTimer.setSingleShot(true);
    m_sessionTimer.setInterval(600);
    connect(&m_sessionTimer, &QTimer::timeout, this, &BrowserService::saveSessionNow);

    connect(m_tabs, &BrowserTabsModel::activeTabChanged, this, [this](int) {
        emit tabsChanged();
        emit activeTabChanged();
        scheduleSessionSave();
    });
    connect(m_tabs, &BrowserTabsModel::tabCountChanged, this, [this](int) {
        emit tabsChanged();
        emit tabCountChanged();
        scheduleSessionSave();
    });
    connect(m_tabs, &QAbstractItemModel::dataChanged, this,
            [this](const QModelIndex &, const QModelIndex &, const QList<int> &roles) {
        emit tabsChanged();
        if (roles.isEmpty() || roles.contains(BrowserTabsModel::UrlRole)
                || roles.contains(BrowserTabsModel::TitleRole))
            scheduleSessionSave();
    });
    connect(m_tabs, &QAbstractItemModel::rowsInserted, this,
            [this](const QModelIndex &, int, int) { emit tabsChanged(); scheduleSessionSave(); });
    connect(m_tabs, &QAbstractItemModel::rowsRemoved, this,
            [this](const QModelIndex &, int, int) { emit tabsChanged(); scheduleSessionSave(); });

    setUserProfile(QStringLiteral("default"), QStringLiteral("本地用户"));
}

BrowserService::~BrowserService()
{
    saveSessionNow();
}

int BrowserService::activeTabId() const { return m_tabs->activeTabId(); }
int BrowserService::tabCount() const { return m_tabs->count(); }

QVariantList BrowserService::tabSummaries() const
{
    QVariantList out;
    const auto list = m_tabs->tabs();
    for (const auto &tab : list) {
        out.append(QVariantMap {
            { QStringLiteral("tabId"), tab.id },
            { QStringLiteral("title"), tab.title },
            { QStringLiteral("url"), tab.url },
            { QStringLiteral("icon"), tab.icon },
            { QStringLiteral("preview"), tab.preview },
            { QStringLiteral("loading"), tab.loading },
            { QStringLiteral("active"), tab.id == m_tabs->activeTabId() },
            { QStringLiteral("audible"), tab.audible },
            { QStringLiteral("muted"), tab.muted },
            { QStringLiteral("crashed"), tab.crashed }
        });
    }
    return out;
}

QVariantMap BrowserService::activeTabInfo() const
{
    const auto *tab = activeTab();
    if (!tab)
        return {};
    return QVariantMap {
        { QStringLiteral("tabId"), tab->id },
        { QStringLiteral("title"), tab->title },
        { QStringLiteral("url"), tab->url },
        { QStringLiteral("icon"), tab->icon },
        { QStringLiteral("zoom"), tab->zoom },
        { QStringLiteral("canGoBack"), tab->canGoBack },
        { QStringLiteral("canGoForward"), tab->canGoForward },
        { QStringLiteral("loading"), tab->loading },
        { QStringLiteral("progress"), tab->progress },
        { QStringLiteral("audible"), tab->audible },
        { QStringLiteral("muted"), tab->muted }
    };
}

BrowserTabsModel::Tab *BrowserService::activeTab()
{
    return m_tabs->tabById(m_tabs->activeTabId());
}

const BrowserTabsModel::Tab *BrowserService::activeTab() const
{
    return m_tabs->tabById(m_tabs->activeTabId());
}

QString BrowserService::activeTitle() const
{
    const auto *tab = activeTab();
    return tab ? tab->title : QString();
}

QString BrowserService::activeUrl() const
{
    const auto *tab = activeTab();
    return tab ? tab->url : QString();
}

bool BrowserService::activeTabAudible() const
{
    const auto *tab = activeTab();
    return tab && tab->audible;
}

bool BrowserService::activeTabMuted() const
{
    const auto *tab = activeTab();
    return tab && tab->muted;
}

bool BrowserService::activeCanGoBack() const
{
    const auto *tab = activeTab();
    return tab && tab->canGoBack;
}

bool BrowserService::activeCanGoForward() const
{
    const auto *tab = activeTab();
    return tab && tab->canGoForward;
}

QString BrowserService::downloadDirectory() const
{
    return normalizedDownloadDir();
}

QString BrowserService::normalizedDownloadDir() const
{
    const QString profileHome = qEnvironmentVariable("AETHERIS_PROFILE_HOME").trimmed();
    const QString base = profileHome.isEmpty()
        ? QStandardPaths::writableLocation(QStandardPaths::DownloadLocation)
        : profileHome + QStringLiteral("/Downloads");
    const QString dir = base + QStringLiteral("/Aetheris Browser");
    QDir().mkpath(dir);
    return dir;
}

int BrowserService::resolveTabId(int tabId) const
{
    if (tabId >= 0 && m_tabs->indexOfTab(tabId) >= 0)
        return tabId;
    return m_tabs->activeTabId();
}

QString BrowserService::resolveInput(const QString &input) const
{
    const QString text = input.trimmed();
    if (text.isEmpty())
        return {};

    const QString lower = text.toLower();
    if (lower == QStringLiteral("aetheris://home") || lower == QStringLiteral("home"))
        return QStringLiteral("about:blank");

    if (lower.startsWith(QStringLiteral("http://"))
            || lower.startsWith(QStringLiteral("https://"))
            || lower.startsWith(QStringLiteral("file://"))
            || lower.startsWith(QStringLiteral("about:"))) {
        return text;
    }

    // 明确拒绝脚本伪协议，按普通搜索处理，避免地址栏成为执行入口。
    if (lower.startsWith(QStringLiteral("javascript:"))
            || lower.startsWith(QStringLiteral("data:")))
        return QStringLiteral("https://www.bing.com/search?q=")
                + QString::fromLatin1(QUrl::toPercentEncoding(text));

    const bool looksLikeHost = !text.contains(QLatin1Char(' '))
            && (text.contains(QLatin1Char('.')) || lower.startsWith(QStringLiteral("localhost")));
    if (looksLikeHost)
        return QStringLiteral("https://") + text;

    const QString engine = m_store->setting(QStringLiteral("searchEngine"),
                                            QStringLiteral("https://www.bing.com/search?q=")).toString();
    return engine + QString::fromLatin1(QUrl::toPercentEncoding(text));
}

#ifdef AETHERIS_HAVE_WEBENGINE
QQuickWebEngineProfile *BrowserService::profile() const
{
    if (m_privateMode)
        return m_privateProfile;
    // 延迟创建 WebEngine profile：未打开浏览器时不启动 WebEngine 进程树。
    if (!m_profile && !m_userId.isEmpty())
        const_cast<BrowserService *>(this)->m_profile = const_cast<BrowserService *>(this)->ensureProfile(m_userId);
    return m_profile;
}

QQuickWebEngineProfile *BrowserService::ensureProfile(const QString &userId)
{
    if (m_profiles.contains(userId))
        return m_profiles.value(userId);

    const QString enginePath = m_store->rootPath() + QStringLiteral("/engine");
    QDir().mkpath(enginePath);

    auto *profile = new QQuickWebEngineProfile(this);
    profile->setStorageName(QStringLiteral("aetheris-browser-") + userId);
    profile->setPersistentStoragePath(enginePath);
    profile->setCachePath(enginePath + QStringLiteral("/cache"));
    profile->setPersistentCookiesPolicy(QQuickWebEngineProfile::ForcePersistentCookies);
    profile->setHttpCacheType(QQuickWebEngineProfile::DiskHttpCache);
    profile->setDownloadPath(normalizedDownloadDir());
    applyUserAgent(profile);
    m_profiles.insert(userId, profile);
    qInfo() << "[BROWSER-PROFILE] engine profile ready:" << userId << enginePath;
    return profile;
}

void BrowserService::applyUserAgent(QQuickWebEngineProfile *profile)
{
    if (!profile)
        return;
    const bool desktop = m_store->setting(QStringLiteral("desktopUserAgent"), true).toBool();
    profile->setHttpUserAgent(QString::fromLatin1(desktop ? kDesktopUserAgent : kMobileUserAgent));
}
#endif

QString BrowserService::downloadFilePath(const QString &fileName) const
{
    QString safe = QFileInfo(fileName).fileName().trimmed();
    if (safe.isEmpty())
        safe = QStringLiteral("aetheris-download.bin");
    return normalizedDownloadDir() + QLatin1Char('/') + safe;
}

QString BrowserService::beginDownload(const QString &fileName, const QString &url,
                                      const QString &path, qint64 totalBytes)
{
    const QString id = QStringLiteral("dl-%1").arg(QDateTime::currentMSecsSinceEpoch());
    QVariantMap item {
        { QStringLiteral("id"), id },
        { QStringLiteral("fileName"), fileName },
        { QStringLiteral("url"), url },
        { QStringLiteral("path"), path },
        { QStringLiteral("totalBytes"), totalBytes },
        { QStringLiteral("receivedBytes"), 0 },
        { QStringLiteral("state"), QStringLiteral("progress") },
        { QStringLiteral("startedAt"), QDateTime::currentMSecsSinceEpoch() }
    };
    m_downloads.prepend(item);
    if (!m_privateMode)
        m_store->appendDownload(item);
    emit downloadsChanged();
    emit downloadStarted(fileName);
    qInfo() << "[BROWSER-DOWNLOAD] start" << fileName << url;
    return id;
}

void BrowserService::updateDownloadProgress(const QString &id, qint64 receivedBytes,
                                            qint64 totalBytes)
{
    for (int i = 0; i < m_downloads.size(); ++i) {
        QVariantMap item = m_downloads.at(i).toMap();
        if (item.value(QStringLiteral("id")).toString() != id)
            continue;
        item.insert(QStringLiteral("receivedBytes"), receivedBytes);
        item.insert(QStringLiteral("totalBytes"), totalBytes);
        m_downloads[i] = item;
        emit downloadsChanged();
        return;
    }
}

void BrowserService::finishDownload(const QString &id, const QString &state,
                                    const QString &error)
{
    for (int i = 0; i < m_downloads.size(); ++i) {
        QVariantMap item = m_downloads.at(i).toMap();
        if (item.value(QStringLiteral("id")).toString() != id)
            continue;
        item.insert(QStringLiteral("state"), state);
        if (!error.isEmpty())
            item.insert(QStringLiteral("error"), error);
        m_downloads[i] = item;
        if (!m_privateMode)
            m_store->setDownloads(m_downloads);
        emit downloadsChanged();
        qInfo() << "[BROWSER-DOWNLOAD] finish" << id << state;
        return;
    }
}

void BrowserService::setUserProfile(const QString &userId, const QString &userName)
{
    const QString nextId = userId.trimmed().isEmpty() ? QStringLiteral("user_admin") : userId.trimmed();
    const bool sameUser = (nextId == m_userId && !m_store->rootPath().isEmpty());

    if (m_privateMode)
        exitPrivateMode();
    if (!sameUser && !m_store->rootPath().isEmpty())
        saveSessionNow();

    const QString previousName = m_userName;
    m_userId = nextId;
    if (!userName.trimmed().isEmpty())
        m_userName = userName;
    else if (m_userName.isEmpty())
        m_userName = nextId;

    m_store->setUser(nextId);

#ifdef AETHERIS_HAVE_WEBENGINE
    // 已经打开过浏览器时切换用户才立即换 profile；否则留到首次打开浏览器。
    if (m_profile)
        m_profile = ensureProfile(nextId);
#endif

    if (!sameUser) {
        m_restoring = true;
        m_tabs->clear();
        restoreSession();
        m_restoring = false;
        m_downloads = m_store->downloads();
        emit historyChanged();
        emit bookmarksChanged();
        emit closedTabsChanged();
        emit quickLinksChanged();
        emit downloadsChanged();
        emit settingsChanged();
        emit profileChanged();
        emit userChanged();
        qInfo() << "[BROWSER-USER] switched to" << m_userId << "name=" << m_userName;
    } else if (previousName != m_userName) {
        emit userChanged();
    }
}

void BrowserService::restoreSession()
{
    const bool restore = m_store->setting(QStringLiteral("restoreSession"), true).toBool();
    if (!restore) {
        m_tabs->clear();
        return;
    }
    const QVariantMap session = m_store->session();
    const QVariantList tabList = session.value(QStringLiteral("tabs")).toList();
    if (tabList.isEmpty()) {
        m_tabs->clear();
        return;
    }
    m_tabs->importState(tabList, session.value(QStringLiteral("activeIndex"), 0).toInt());
    qInfo() << "[BROWSER-SESSION] restored tabs=" << tabList.size();
}

void BrowserService::enterPrivateMode()
{
    if (m_privateMode)
        return;
    saveSessionNow();
#ifdef AETHERIS_HAVE_WEBENGINE
    if (!m_privateProfile) {
        // off-the-record profile：Cookie / 缓存 / LocalStorage 均不落盘。
        m_privateProfile = new QQuickWebEngineProfile(this);
        m_privateProfile->setOffTheRecord(true);
        m_privateProfile->setDownloadPath(normalizedDownloadDir());
        applyUserAgent(m_privateProfile);
    }
#endif
    for (const auto &tab : m_tabs->privateTabs()) {
        const QString preview = previewPathForTab(tab.id);
        if (QFileInfo::exists(preview))
            QFile::remove(preview);
    }
    m_tabs->discardPrivateTabs();
    m_tabs->setPrivateMode(true);
    m_privateMode = true;
    emit privateModeChanged();
    emit profileChanged();
    emit toastRequested(QStringLiteral("已进入隐私浏览，关闭后不保留记录"));
    qInfo() << "[BROWSER-PRIVATE] enter";
}

void BrowserService::exitPrivateMode()
{
    if (!m_privateMode)
        return;
#ifdef AETHERIS_HAVE_WEBENGINE
    if (m_privateProfile) {
        m_privateProfile->cookieStore()->deleteAllCookies();
        m_privateProfile->clearHttpCache();
    }
#endif
    m_privateMode = false;
    for (const auto &tab : m_tabs->privateTabs()) {
        const QString preview = previewPathForTab(tab.id);
        if (QFileInfo::exists(preview))
            QFile::remove(preview);
    }
    m_tabs->discardPrivateTabs();
    m_tabs->setPrivateMode(false);
    m_downloads = m_store->downloads();
    emit downloadsChanged();
    emit privateModeChanged();
    emit profileChanged();
    emit toastRequested(QStringLiteral("已退出隐私浏览"));
    qInfo() << "[BROWSER-PRIVATE] exit";
}

void BrowserService::togglePrivateMode()
{
    if (m_privateMode) {
        exitPrivateMode();
        if (m_tabs->count() == 0) {
            const int id = openTab(QString());
            m_tabs->activateTab(id);
        }
    } else {
        enterPrivateMode();
    }
}

void BrowserService::clearBrowsingData()
{
    m_store->clearHistory();
#ifdef AETHERIS_HAVE_WEBENGINE
    if (m_profile) {
        m_profile->cookieStore()->deleteAllCookies();
        m_profile->clearHttpCache();
    }
#endif
    emit historyChanged();
    emit toastRequested(QStringLiteral("浏览历史与网站缓存已清除"));
    qInfo() << "[BROWSER-PRIVACY] cleared history, cookies and cache";
}

int BrowserService::openTab(const QString &url, bool activate)
{
    const QString target = url.trimmed();
    const int maxTabs = qMax(1, m_store->setting(QStringLiteral("maxTabs"), 12).toInt());
    if (m_tabs->count() >= maxTabs) {
        emit toastRequested(QStringLiteral("标签页上限为 %1，请先关闭不用的标签").arg(maxTabs));
        return -1;
    }
    const int id = m_tabs->addTab(target, target.isEmpty()
                                  ? QStringLiteral("新标签页")
                                  : QString(), -1, activate);
    m_tabs->setTabZoom(id, m_store->setting(QStringLiteral("defaultZoom"), 1.5).toDouble());
    qInfo() << "[BROWSER-TAB] open id=" << id << "url=" << target
            << "activate=" << activate << "count=" << m_tabs->count();
    return id;
}

void BrowserService::closeTab(int tabId)
{
    const auto *tab = m_tabs->tabById(tabId);
    if (!tab)
        return;
    if (!m_privateMode && !tab->url.isEmpty() && tab->url != QStringLiteral("about:blank"))
        m_store->pushClosedTab(tab->url, tab->title);
    const QString preview = previewPathForTab(tabId);
    if (QFileInfo::exists(preview))
        QFile::remove(preview);
    emit closedTabsChanged();
    m_tabs->removeTab(tabId);
    qInfo() << "[BROWSER-TAB] close id=" << tabId << "count=" << m_tabs->count();
}

void BrowserService::closeActiveTab()
{
    closeTab(m_tabs->activeTabId());
}

void BrowserService::activateTab(int tabId)
{
    if (m_tabs->activateTab(tabId))
        qInfo() << "[BROWSER-TAB] activate id=" << tabId;
}

void BrowserService::nextTab()
{
    const int count = m_tabs->count();
    if (count <= 1)
        return;
    int index = m_tabs->activeIndex();
    index = (index + 1) % count;
    m_tabs->setActiveIndex(index);
    qInfo() << "[BROWSER-TAB] next index=" << index;
}

void BrowserService::previousTab()
{
    const int count = m_tabs->count();
    if (count <= 1)
        return;
    int index = m_tabs->activeIndex();
    index = (index + count - 1) % count;
    m_tabs->setActiveIndex(index);
    qInfo() << "[BROWSER-TAB] prev index=" << index;
}

void BrowserService::reopenClosedTab()
{
    if (m_privateMode) {
        emit toastRequested(QStringLiteral("隐私浏览不恢复普通窗口的关闭标签"));
        return;
    }
    const QVariantMap entry = m_store->takeClosedTab();
    if (entry.isEmpty()) {
        emit toastRequested(QStringLiteral("没有可恢复的标签页"));
        return;
    }
    emit closedTabsChanged();
    const int id = openTab(entry.value(QStringLiteral("url")).toString());
    qInfo() << "[BROWSER-TAB] reopen id=" << id
            << "url=" << entry.value(QStringLiteral("url")).toString();
}

void BrowserService::moveTab(int from, int to)
{
    m_tabs->moveTab(from, to);
}

void BrowserService::clearClosedTabs()
{
    m_store->clearClosedTabs();
    emit closedTabsChanged();
}

void BrowserService::navigateActive(const QString &input)
{
    const QString url = resolveInput(input);
    if (url.isEmpty() || url == QStringLiteral("about:blank")) {
        goHome();
        return;
    }
    int tabId = m_tabs->activeTabId();
    if (tabId < 0)
        tabId = openTab(url);
    else
        loadUrl(tabId, url);
    qInfo() << "[BROWSER-NAV] input=" << input << "resolved=" << url;
}

void BrowserService::loadUrl(int tabId, const QString &url)
{
    const int id = resolveTabId(tabId);
    if (id < 0) {
        openTab(url);
        return;
    }
    m_tabs->requestLoad(id, url);
    emitCommand(id, QStringLiteral("load"), url);
    qInfo() << "[BROWSER-NAV] tab=" << id << "url=" << url;
}

void BrowserService::emitCommand(int tabId, const QString &action, const QVariant &argument)
{
    emit tabCommand(tabId, action, argument);
    qInfo() << "[BROWSER-CMD] tab=" << tabId << "action=" << action;
}

void BrowserService::goBack(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("back"));
}

void BrowserService::goForward(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("forward"));
}

void BrowserService::reload(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("reload"));
}

void BrowserService::stop(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("stop"));
}

void BrowserService::goHome()
{
    qInfo() << "[BROWSER-HOME] requested";
    emit tabCommand(-1, QStringLiteral("home"), QVariant());
}

void BrowserService::setZoom(int tabId, double zoom)
{
    const int id = resolveTabId(tabId);
    if (id < 0)
        return;
    const double value = clampZoom(zoom);
    m_tabs->setTabZoom(id, value);
    emitCommand(id, QStringLiteral("setZoom"), value);
    m_store->setSetting(QStringLiteral("defaultZoom"), value);
    qInfo() << "[BROWSER-ZOOM] tab=" << id << "zoom=" << value;
}

void BrowserService::zoomIn()
{
    const auto *tab = activeTab();
    if (!tab)
        return;
    setZoom(tab->id, tab->zoom + 0.1);
}

void BrowserService::zoomOut()
{
    const auto *tab = activeTab();
    if (!tab)
        return;
    setZoom(tab->id, tab->zoom - 0.1);
}

void BrowserService::zoomReset()
{
    const auto *tab = activeTab();
    if (tab)
        setZoom(tab->id, 1.5);
}

void BrowserService::setDesktopUserAgent(bool enabled)
{
    m_store->setSetting(QStringLiteral("desktopUserAgent"), enabled);
#ifdef AETHERIS_HAVE_WEBENGINE
    if (m_profile) applyUserAgent(m_profile);
    if (m_privateProfile) applyUserAgent(m_privateProfile);
#endif
    emit settingsChanged();
    emit desktopUserAgentChanged();
    emit toastRequested(enabled ? QStringLiteral("已切换为桌面版网站")
                                : QStringLiteral("已切换为移动版网站"));
    qInfo() << "[BROWSER-UA] desktop=" << enabled;
}

void BrowserService::toggleDesktopUserAgent()
{
    setDesktopUserAgent(!m_store->setting(QStringLiteral("desktopUserAgent"), true).toBool());
}

bool BrowserService::isBookmarked(const QString &url) const
{
    return m_store->isBookmarked(url);
}

bool BrowserService::addBookmark(const QString &title, const QString &url, const QString &icon)
{
    const bool added = m_store->addBookmark(title, url, icon);
    if (added) {
        emit bookmarksChanged();
        qInfo() << "[BROWSER-BOOKMARK] add" << url;
    }
    return added;
}

bool BrowserService::removeBookmark(const QString &url)
{
    const bool removed = m_store->removeBookmark(url);
    if (removed) {
        emit bookmarksChanged();
        qInfo() << "[BROWSER-BOOKMARK] remove" << url;
    }
    return removed;
}

bool BrowserService::toggleBookmark(const QString &title, const QString &url, const QString &icon)
{
    const bool result = m_store->toggleBookmark(title, url, icon);
    emit bookmarksChanged();
    emit toastRequested(result ? QStringLiteral("已加入收藏") : QStringLiteral("已取消收藏"));
    return result;
}

bool BrowserService::toggleActiveBookmark()
{
    const auto *tab = activeTab();
    if (!tab || tab->url.isEmpty() || tab->url == QStringLiteral("about:blank"))
        return false;
    return toggleBookmark(tab->title, tab->url, tab->icon);
}

void BrowserService::clearBookmarks()
{
    m_store->clearBookmarks();
    emit bookmarksChanged();
    emit toastRequested(QStringLiteral("收藏夹已清空"));
}

void BrowserService::removeHistory(const QString &url)
{
    m_store->removeHistory(url);
    emit historyChanged();
}

void BrowserService::clearHistory()
{
    m_store->clearHistory();
    emit historyChanged();
}

bool BrowserService::addQuickLink(const QString &title, const QString &url)
{
    const QString resolved = resolveInput(url);
    if (resolved.isEmpty() || resolved == QStringLiteral("about:blank"))
        return false;
    const bool ok = m_store->addQuickLink(title, resolved);
    if (ok) {
        emit quickLinksChanged();
        emit toastRequested(QStringLiteral("已添加到常用站点"));
    }
    return ok;
}

bool BrowserService::removeQuickLink(const QString &url)
{
    const bool ok = m_store->removeQuickLink(url);
    if (ok) {
        emit quickLinksChanged();
        emit toastRequested(QStringLiteral("已移除快捷站点"));
    }
    return ok;
}

void BrowserService::cancelDownload(const QString &id)
{
    emit downloadCancelRequested(id);
    qInfo() << "[BROWSER-DOWNLOAD] cancel requested" << id;
}

void BrowserService::removeDownload(const QString &id)
{
    for (int i = 0; i < m_downloads.size(); ++i) {
        if (m_downloads.at(i).toMap().value(QStringLiteral("id")).toString() == id) {
            m_downloads.removeAt(i);
            break;
        }
    }
    m_store->removeDownload(id);
    emit downloadsChanged();
}

void BrowserService::clearDownloads()
{
    m_downloads.clear();
    m_store->clearDownloads();
    emit downloadsChanged();
}

void BrowserService::openDownload(const QString &path)
{
    if (path.trimmed().isEmpty())
        return;
    const QFileInfo info(path);
    if (!info.exists() || !info.isFile()) {
        emit toastRequested(QStringLiteral("下载文件不存在"));
        return;
    }
    const QString canonical = info.canonicalFilePath();
    const QString downloadRoot = QFileInfo(normalizedDownloadDir()).canonicalFilePath();
    if (!canonical.startsWith(downloadRoot)) {
        emit toastRequested(QStringLiteral("已阻止打开下载目录外的文件"));
        return;
    }
    QDesktopServices::openUrl(QUrl::fromLocalFile(canonical));
    qInfo() << "[BROWSER-DOWNLOAD] open" << canonical;
}

QVariant BrowserService::setting(const QString &key, const QVariant &fallback) const
{
    return m_store->setting(key, fallback);
}

void BrowserService::setSetting(const QString &key, const QVariant &value)
{
    m_store->setSetting(key, value);
    if (key == QStringLiteral("desktopUserAgent"))
        setDesktopUserAgent(value.toBool());
    else
        emit settingsChanged();
    qInfo() << "[BROWSER-SETTING]" << key << "=" << value;
}

void BrowserService::updateTabState(int tabId, const QString &title, const QString &url,
                                    const QString &icon, bool canGoBack, bool canGoForward,
                                    bool loading, int progress)
{
    const auto *before = m_tabs->tabById(tabId);
    const QString oldUrl = before ? before->url : QString();
    const QString oldTitle = before ? before->title : QString();

    m_tabs->updateTab(tabId, title, url, icon, canGoBack, canGoForward, loading, progress);

    const auto *tab = m_tabs->tabById(tabId);
    if (!tab)
        return;

    if (!m_privateMode && !tab->url.isEmpty() && tab->url != QStringLiteral("about:blank")) {
        if (tab->url != oldUrl || (tab->title != oldTitle && tab->title != QStringLiteral("新标签页"))) {
            m_store->recordVisit(tab->url, tab->title, tab->icon);
            emit historyChanged();
        }
    }
}

void BrowserService::reportTabError(int tabId, const QString &errorText, bool crashed)
{
    m_tabs->setTabError(tabId, errorText, crashed);
    qWarning() << "[BROWSER-TAB] error id=" << tabId << errorText << "crashed=" << crashed;
}

void BrowserService::clearTabError(int tabId)
{
    m_tabs->clearTabError(tabId);
}

void BrowserService::setTabPreview(int tabId, const QString &preview)
{
    m_tabs->setTabPreview(tabId, preview);
}

void BrowserService::setTabAudio(int tabId, bool audible, bool muted)
{
    if (!m_tabs->setTabAudio(tabId, audible, muted))
        return;
    emit tabAudioChanged(tabId, audible, muted);
    if (tabId == m_tabs->activeTabId())
        emit activeTabAudioChanged();
}

void BrowserService::pauseTabAudio(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("pauseAudio"));
}

void BrowserService::resumeTabAudio(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("resumeAudio"));
}

void BrowserService::stopTabPlayback(int tabId)
{
    const int id = resolveTabId(tabId);
    if (id >= 0)
        emitCommand(id, QStringLiteral("stopPlayback"));
}

void BrowserService::stopAllTabPlayback()
{
    const auto tabs = m_tabs->tabs();
    for (const auto &tab : tabs)
        emitCommand(tab.id, QStringLiteral("stopPlayback"));
}

void BrowserService::notifyNewTabRequested(const QString &url)
{
    if (url.trimmed().isEmpty())
        return;
    openTab(resolveInput(url));
}

QString BrowserService::previewPathForTab(int tabId) const
{
    const QString dir = m_store->rootPath() + QStringLiteral("/previews");
    QDir().mkpath(dir);
    return dir + QStringLiteral("/tab-%1.png").arg(tabId);
}

void BrowserService::scheduleSessionSave()
{
    if (m_privateMode || m_restoring)
        return;
    m_sessionTimer.start();
}

void BrowserService::saveSessionSoon()
{
    saveSessionNow();
}

void BrowserService::saveSessionNow()
{
    if (m_privateMode || m_restoring || m_store->rootPath().isEmpty())
        return;
    if (m_tabs->privateMode())
        return;
    QVariantList tabs;
    const auto list = m_tabs->tabs();
    int activeIndex = -1;
    int index = 0;
    for (const auto &tab : list) {
        if (tab.url.isEmpty() || tab.url == QStringLiteral("about:blank"))
            continue;
        tabs.append(QVariantMap {
            { QStringLiteral("url"), tab.url },
            { QStringLiteral("title"), tab.title }
        });
        if (tab.id == m_tabs->activeTabId())
            activeIndex = index;
        ++index;
    }
    if (tabs.isEmpty()) {
        m_store->clearSession();
        return;
    }
    m_store->saveSession(tabs, qMax(0, activeIndex));
}