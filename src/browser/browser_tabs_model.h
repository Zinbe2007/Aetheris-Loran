#pragma once

#include <QAbstractListModel>
#include <QList>
#include <QString>
#include <QVariantMap>

// =============================================================================
// Aetheris Browser - 标签页状态模型 (BrowserTabsModel)
// =============================================================================
// 状态唯一来源：标签的创建、排序、激活、标题/URL/加载状态/缩放/预览都由
// C++ 管理；QML 的 WebEngineView 只是该状态的渲染代理，并把真实渲染结果
// 回报给本模型。普通与隐私浏览使用两套独立标签集合。
// =============================================================================

class BrowserTabsModel : public QAbstractListModel
{
    Q_OBJECT

public:
    enum Roles {
        TabIdRole = Qt::UserRole + 1,
        TitleRole,
        UrlRole,
        IconRole,
        LoadingRole,
        ProgressRole,
        CanGoBackRole,
        CanGoForwardRole,
        ZoomRole,
        PreviewRole,
        InitialUrlRole,
        LoadSerialRole,
        AudibleRole,
        MutedRole,
        CrashedRole,
        ErrorTextRole,
        ActiveRole,
        PrivateRole
    };
    Q_ENUM(Roles)

    struct Tab {
        int id = 0;
        QString title;
        QString url;
        QString icon;
        QString preview;
        QString initialUrl;
        QString errorText;
        int loadSerial = 0;
        int progress = 0;
        bool loading = false;
        bool canGoBack = false;
        bool canGoForward = false;
        bool audible = false;
        bool muted = false;
        bool crashed = false;
        double zoom = 1.0;
    };

    explicit BrowserTabsModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    int count() const { return currentTabs().size(); }
    int activeTabId() const { return currentActiveId(); }
    int activeIndex() const;
    int indexOfTab(int tabId) const;
    Tab *tabById(int tabId);
    const Tab *tabById(int tabId) const;
    QList<Tab> tabs() const { return currentTabs(); }
    QList<Tab> privateTabs() const { return m_privateTabs; }

    int addTab(const QString &initialUrl, const QString &title = QString(),
               int insertAt = -1, bool activate = true);
    void removeTab(int tabId);
    void clear();
    bool activateTab(int tabId);
    void setActiveIndex(int index);

    bool updateTab(int tabId, const QString &title, const QString &url,
                   const QString &icon, bool canGoBack, bool canGoForward,
                   bool loading, int progress);
    void setTabError(int tabId, const QString &errorText, bool crashed);
    void clearTabError(int tabId);
    void setTabZoom(int tabId, double zoom);
    void setTabPreview(int tabId, const QString &preview);
    bool setTabAudio(int tabId, bool audible, bool muted);
    void requestLoad(int tabId, const QString &url, const QString &title = QString());
    void moveTab(int from, int to);

    // 普通 / 隐私两套标签集合。切换模式会触发 modelReset。
    void setPrivateMode(bool privateMode);
    bool privateMode() const { return m_privateMode; }
    void discardPrivateTabs();
    QList<Tab> exportState() const;
    void importState(const QVariantList &state, int activeIndex);

signals:
    void activeTabChanged(int tabId);
    void tabCountChanged(int count);

private:
    QList<Tab> &currentTabs() { return m_privateMode ? m_privateTabs : m_normalTabs; }
    const QList<Tab> &currentTabs() const { return m_privateMode ? m_privateTabs : m_normalTabs; }
    int &currentActiveId() { return m_privateMode ? m_privateActiveId : m_normalActiveId; }
    int currentActiveId() const { return m_privateMode ? m_privateActiveId : m_normalActiveId; }
    void syncActiveFlags();
    int nextId();

    QList<Tab> m_normalTabs;
    QList<Tab> m_privateTabs;
    int m_normalActiveId = -1;
    int m_privateActiveId = -1;
    bool m_privateMode = false;
    int m_nextId = 1;
};