#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <QHash>
#include <QPointer>
#include <QTimer>

#include "browser_store.h"
#include "browser_tabs_model.h"

#ifdef AETHERIS_HAVE_WEBENGINE
#include <QtWebEngineQuick/qquickwebengineprofile.h>
#endif

class QQuickWebEngineProfile;

// =============================================================================
// Aetheris Browser - 浏览器后端服务 (BrowserService)
// =============================================================================
// 浏览器状态（标签页、历史、收藏、下载、设置、用户配置、会话与隐私模式）全部
// 由本 C++ 服务管理。QML 只负责渲染 WebEngineView 与呈现 UI：
//   * 标签页列表是 QAbstractListModel，QML 通过 Repeater/ListView 消费；
//   * 所有导航动作以 tabCommand(tabId, action, argument) 下发给对应渲染代理；
//   * 渲染代理把真实 WebEngine 状态回写 updateTabState()，不在 QML 里保存副本。
//
// 每个 Aetheris 用户拥有独立的 WebEngineProfile（Cookie / Cache / LocalStorage /
// IndexedDB 均位于独立目录），隐私模式使用 off-the-record Profile。
// =============================================================================

class BrowserService : public QObject
{
    Q_OBJECT

    Q_PROPERTY(BrowserTabsModel *tabs READ tabs CONSTANT)
    Q_PROPERTY(int activeTabId READ activeTabId NOTIFY activeTabChanged)
    Q_PROPERTY(int tabCount READ tabCount NOTIFY tabCountChanged)
    Q_PROPERTY(QVariantList tabSummaries READ tabSummaries NOTIFY tabsChanged)
    Q_PROPERTY(QVariantMap activeTabInfo READ activeTabInfo NOTIFY tabsChanged)
    Q_PROPERTY(QString activeTitle READ activeTitle NOTIFY tabsChanged)
    Q_PROPERTY(QString activeUrl READ activeUrl NOTIFY tabsChanged)
    Q_PROPERTY(bool activeTabAudible READ activeTabAudible NOTIFY activeTabAudioChanged)
    Q_PROPERTY(bool activeTabMuted READ activeTabMuted NOTIFY activeTabAudioChanged)
    Q_PROPERTY(bool activeCanGoBack READ activeCanGoBack NOTIFY tabsChanged)
    Q_PROPERTY(bool activeCanGoForward READ activeCanGoForward NOTIFY tabsChanged)
    Q_PROPERTY(QString userId READ userId NOTIFY userChanged)
    Q_PROPERTY(QString userName READ userName NOTIFY userChanged)
    Q_PROPERTY(QString dataPath READ dataPath NOTIFY userChanged)
    Q_PROPERTY(bool privateMode READ privateMode NOTIFY privateModeChanged)
    Q_PROPERTY(QVariantList history READ history NOTIFY historyChanged)
    Q_PROPERTY(QVariantList bookmarks READ bookmarks NOTIFY bookmarksChanged)
    Q_PROPERTY(QVariantList downloads READ downloads NOTIFY downloadsChanged)
    Q_PROPERTY(QVariantList closedTabs READ closedTabs NOTIFY closedTabsChanged)
    Q_PROPERTY(QVariantList quickLinks READ quickLinks NOTIFY quickLinksChanged)
    Q_PROPERTY(QVariantMap settings READ settings NOTIFY settingsChanged)
    Q_PROPERTY(QString downloadDirectory READ downloadDirectory CONSTANT)
#ifdef AETHERIS_HAVE_WEBENGINE
    Q_PROPERTY(QQuickWebEngineProfile *profile READ profile NOTIFY profileChanged)
#else
    Q_PROPERTY(QObject *profile READ profile NOTIFY profileChanged)
#endif

public:
    explicit BrowserService(QObject *parent = nullptr);
    ~BrowserService() override;

    BrowserTabsModel *tabs() const { return m_tabs; }
    int activeTabId() const;
    int tabCount() const;
    QVariantList tabSummaries() const;
    QVariantMap activeTabInfo() const;
    QString activeTitle() const;
    QString activeUrl() const;
    bool activeTabAudible() const;
    bool activeTabMuted() const;
    bool activeCanGoBack() const;
    bool activeCanGoForward() const;
    QString userId() const { return m_userId; }
    QString userName() const { return m_userName; }
    QString dataPath() const { return m_store->rootPath(); }
    bool privateMode() const { return m_privateMode; }
    QVariantList history() const { return m_store->history(); }
    QVariantList bookmarks() const { return m_store->bookmarks(); }
    QVariantList downloads() const { return m_downloads; }
    QVariantList closedTabs() const { return m_store->closedTabs(); }
    QVariantList quickLinks() const { return m_store->quickLinks(); }
    QVariantMap settings() const { return m_store->settings(); }
    QString downloadDirectory() const;
#ifdef AETHERIS_HAVE_WEBENGINE
    QQuickWebEngineProfile *profile() const;
#else
    QObject *profile() const { return nullptr; }
#endif

    // ---- 用户与隐私 --------------------------------------------------------
    Q_INVOKABLE void setUserProfile(const QString &userId, const QString &userName = QString());
    Q_INVOKABLE void enterPrivateMode();
    Q_INVOKABLE void exitPrivateMode();
    Q_INVOKABLE void togglePrivateMode();
    Q_INVOKABLE void clearBrowsingData();

    // ---- 标签页 ------------------------------------------------------------
    Q_INVOKABLE int openTab(const QString &url = QString(), bool activate = true);
    Q_INVOKABLE void closeTab(int tabId);
    Q_INVOKABLE void closeActiveTab();
    Q_INVOKABLE void activateTab(int tabId);
    Q_INVOKABLE void nextTab();
    Q_INVOKABLE void previousTab();
    Q_INVOKABLE void reopenClosedTab();
    Q_INVOKABLE void moveTab(int from, int to);
    Q_INVOKABLE void clearClosedTabs();

    // ---- 导航 --------------------------------------------------------------
    Q_INVOKABLE void navigateActive(const QString &input);
    Q_INVOKABLE void loadUrl(int tabId, const QString &url);
    Q_INVOKABLE void goBack(int tabId = -1);
    Q_INVOKABLE void goForward(int tabId = -1);
    Q_INVOKABLE void reload(int tabId = -1);
    Q_INVOKABLE void stop(int tabId = -1);
    Q_INVOKABLE void goHome();
    Q_INVOKABLE QString resolveInput(const QString &input) const;

    // ---- 缩放 / 桌面版站点 ------------------------------------------------
    Q_INVOKABLE void setZoom(int tabId, double zoom);
    Q_INVOKABLE void zoomIn();
    Q_INVOKABLE void zoomOut();
    Q_INVOKABLE void zoomReset();
    Q_INVOKABLE void setDesktopUserAgent(bool enabled);
    Q_INVOKABLE void toggleDesktopUserAgent();

    // ---- 收藏 / 历史 -------------------------------------------------------
    Q_INVOKABLE bool isBookmarked(const QString &url) const;
    Q_INVOKABLE bool addBookmark(const QString &title, const QString &url, const QString &icon);
    Q_INVOKABLE bool removeBookmark(const QString &url);
    Q_INVOKABLE bool toggleBookmark(const QString &title, const QString &url, const QString &icon);
    Q_INVOKABLE bool toggleActiveBookmark();
    Q_INVOKABLE void clearBookmarks();
    Q_INVOKABLE void removeHistory(const QString &url);
    Q_INVOKABLE void clearHistory();
    Q_INVOKABLE bool addQuickLink(const QString &title, const QString &url);
    Q_INVOKABLE bool removeQuickLink(const QString &url);

    // ---- 下载 --------------------------------------------------------------
    Q_INVOKABLE void cancelDownload(const QString &id);
    Q_INVOKABLE void removeDownload(const QString &id);
    Q_INVOKABLE void clearDownloads();
    Q_INVOKABLE void openDownload(const QString &path);
    Q_INVOKABLE QString downloadFilePath(const QString &fileName) const;
    Q_INVOKABLE QString beginDownload(const QString &fileName, const QString &url,
                                      const QString &path, qint64 totalBytes);
    Q_INVOKABLE void updateDownloadProgress(const QString &id, qint64 receivedBytes,
                                            qint64 totalBytes);
    Q_INVOKABLE void finishDownload(const QString &id, const QString &state,
                                    const QString &error);

    // ---- 设置 / 会话 -------------------------------------------------------
    Q_INVOKABLE QVariant setting(const QString &key, const QVariant &fallback = QVariant()) const;
    Q_INVOKABLE void setSetting(const QString &key, const QVariant &value);
    Q_INVOKABLE void saveSessionNow();

    // ---- 渲染代理回写 ------------------------------------------------------
    Q_INVOKABLE void updateTabState(int tabId, const QString &title, const QString &url,
                                    const QString &icon, bool canGoBack, bool canGoForward,
                                    bool loading, int progress);
    Q_INVOKABLE void reportTabError(int tabId, const QString &errorText, bool crashed);
    Q_INVOKABLE void clearTabError(int tabId);
    Q_INVOKABLE void setTabPreview(int tabId, const QString &preview);
    Q_INVOKABLE void setTabAudio(int tabId, bool audible, bool muted);
    Q_INVOKABLE void pauseTabAudio(int tabId = -1);
    Q_INVOKABLE void resumeTabAudio(int tabId = -1);
    Q_INVOKABLE void stopTabPlayback(int tabId = -1);
    Q_INVOKABLE void stopAllTabPlayback();
    Q_INVOKABLE void notifyNewTabRequested(const QString &url);
    Q_INVOKABLE QString previewPathForTab(int tabId) const;

signals:
    void activeTabChanged();
    void tabCountChanged();
    void tabsChanged();
    void activeTabAudioChanged();
    void tabAudioChanged(int tabId, bool audible, bool muted);
    void userChanged();
    void profileChanged();
    void privateModeChanged();
    void historyChanged();
    void bookmarksChanged();
    void downloadsChanged();
    void closedTabsChanged();
    void quickLinksChanged();
    void settingsChanged();
    void desktopUserAgentChanged();
    void tabCommand(int tabId, const QString &action, const QVariant &argument);
    void toastRequested(const QString &message);
    void downloadStarted(const QString &fileName);
    void downloadCancelRequested(const QString &id);

private slots:
    void saveSessionSoon();

private:
    BrowserTabsModel::Tab *activeTab();
    const BrowserTabsModel::Tab *activeTab() const;
    int resolveTabId(int tabId) const;
    void emitCommand(int tabId, const QString &action, const QVariant &argument = QVariant());
    void restoreSession();
    void scheduleSessionSave();
    QString normalizedDownloadDir() const;
#ifdef AETHERIS_HAVE_WEBENGINE
    QQuickWebEngineProfile *ensureProfile(const QString &userId);
    void applyUserAgent(QQuickWebEngineProfile *profile);
    QHash<QString, QQuickWebEngineProfile *> m_profiles;
    QQuickWebEngineProfile *m_profile = nullptr;
    QQuickWebEngineProfile *m_privateProfile = nullptr;
#endif

    BrowserStore *m_store = nullptr;
    BrowserTabsModel *m_tabs = nullptr;
    QVariantList m_downloads;
    QString m_userId = QStringLiteral("user_admin");
    QString m_userName;
    bool m_privateMode = false;
    bool m_restoring = false;
    QTimer m_sessionTimer;
};