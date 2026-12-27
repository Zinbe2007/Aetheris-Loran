#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>

// =============================================================================
// Aetheris Browser - 每用户独立浏览器数据仓库 (BrowserStore)
// =============================================================================
// 职责：
//   1. 按 Aetheris 用户 ID 隔离数据目录（Cookie/缓存由 WebEngineProfile 独立保存，
//      本类负责历史、收藏、下载记录、最近关闭标签、设置与浏览会话）；
//   2. 所有写入使用 QSaveFile 原子落盘，进程异常退出不会留下半截 JSON；
//   3. 不记录隐私浏览数据（由 BrowserService 决定是否调用）；
//   4. 目录可通过 AETHERIS_BROWSER_DATA_DIR 重定向，供自动化测试隔离使用。
// =============================================================================

class BrowserStore : public QObject
{
    Q_OBJECT

public:
    explicit BrowserStore(QObject *parent = nullptr);
    ~BrowserStore() override;

    // 切换用户：保存当前状态并重新加载该用户的数据目录。
    void setUser(const QString &userId);
    QString userId() const { return m_userId; }
    QString rootPath() const { return m_rootPath; }

    // 历史（同一 URL 只保留最近一次访问，便于大屏快速回访）
    QVariantList history() const { return m_history; }
    void recordVisit(const QString &url, const QString &title, const QString &icon);
    void removeHistory(const QString &url);
    void clearHistory();

    // 收藏
    QVariantList bookmarks() const { return m_bookmarks; }
    bool isBookmarked(const QString &url) const;
    bool addBookmark(const QString &title, const QString &url, const QString &icon);
    bool removeBookmark(const QString &url);
    bool toggleBookmark(const QString &title, const QString &url, const QString &icon);
    void clearBookmarks();

    // 最近关闭的标签页
    QVariantList closedTabs() const { return m_closedTabs; }
    void pushClosedTab(const QString &url, const QString &title);
    QVariantMap takeClosedTab();
    void clearClosedTabs();

    // 起始页固定快捷站点
    QVariantList quickLinks() const { return m_quickLinks; }
    bool addQuickLink(const QString &title, const QString &url);
    bool removeQuickLink(const QString &url);
    void clearQuickLinks();

    // 下载记录（由 BrowserService 维护进度）
    QVariantList downloads() const { return m_downloads; }
    void setDownloads(const QVariantList &items);
    void appendDownload(const QVariantMap &item);
    void updateDownload(const QString &id, const QVariantMap &patch);
    void removeDownload(const QString &id);
    void clearDownloads();

    // 设置
    QVariantMap settings() const { return m_settings; }
    QVariant setting(const QString &key, const QVariant &fallback = QVariant()) const;
    void setSetting(const QString &key, const QVariant &value);

    // 浏览会话（崩溃/退出后恢复）
    QVariantMap session() const { return m_session; }
    void saveSession(const QVariantList &tabs, int activeIndex);
    void clearSession();

    // 测试与设置页使用：清空全部用户数据（不含 WebEngine 缓存目录）
    void clearAll();

private:
    QString basePath() const;
    QString profilePath() const;
    QString filePath(const QString &name) const;
    QVariantList loadList(const QString &name) const;
    QVariantMap loadMap(const QString &name) const;
    void saveList(const QString &name, const QVariantList &items);
    void saveMap(const QString &name, const QVariantMap &map);
    void loadAll();
    void saveAll();
    void scheduleHistorySave();

    QString m_userId = QStringLiteral("user_admin");
    QString m_rootPath;
    QVariantList m_history;
    QVariantList m_bookmarks;
    QVariantList m_closedTabs;
    QVariantList m_quickLinks;
    QVariantList m_downloads;
    QVariantMap m_settings;
    QVariantMap m_session;
    class QTimer *m_saveTimer = nullptr;
    bool m_historyDirty = false;
};