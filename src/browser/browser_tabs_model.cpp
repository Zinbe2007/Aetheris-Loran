#include "browser_tabs_model.h"

#include <QUrl>

BrowserTabsModel::BrowserTabsModel(QObject *parent)
    : QAbstractListModel(parent)
{
}

int BrowserTabsModel::rowCount(const QModelIndex &parent) const
{
    if (parent.isValid())
        return 0;
    return currentTabs().size();
}

QVariant BrowserTabsModel::data(const QModelIndex &index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= currentTabs().size())
        return {};

    const Tab &tab = currentTabs().at(index.row());
    switch (role) {
    case TabIdRole: return tab.id;
    case TitleRole: return tab.title;
    case UrlRole: return tab.url;
    case IconRole: return tab.icon;
    case LoadingRole: return tab.loading;
    case ProgressRole: return tab.progress;
    case CanGoBackRole: return tab.canGoBack;
    case CanGoForwardRole: return tab.canGoForward;
    case ZoomRole: return tab.zoom;
    case PreviewRole: return tab.preview;
    case InitialUrlRole: return tab.initialUrl;
    case LoadSerialRole: return tab.loadSerial;
    case AudibleRole: return tab.audible;
    case MutedRole: return tab.muted;
    case CrashedRole: return tab.crashed;
    case ErrorTextRole: return tab.errorText;
    case ActiveRole: return tab.id == currentActiveId();
    case PrivateRole: return m_privateMode;
    default: return {};
    }
}

QHash<int, QByteArray> BrowserTabsModel::roleNames() const
{
    return {
        { TabIdRole, "tabId" },
        { TitleRole, "title" },
        { UrlRole, "url" },
        { IconRole, "icon" },
        { LoadingRole, "loading" },
        { ProgressRole, "progress" },
        { CanGoBackRole, "canGoBack" },
        { CanGoForwardRole, "canGoForward" },
        { ZoomRole, "zoom" },
        { PreviewRole, "preview" },
        { InitialUrlRole, "initialUrl" },
        { LoadSerialRole, "loadSerial" },
        { AudibleRole, "audible" },
        { MutedRole, "muted" },
        { CrashedRole, "crashed" },
        { ErrorTextRole, "errorText" },
        { ActiveRole, "isActiveTab" },
        { PrivateRole, "isPrivateTab" }
    };
}

int BrowserTabsModel::nextId()
{
    return m_nextId++;
}

int BrowserTabsModel::activeIndex() const
{
    return indexOfTab(currentActiveId());
}

int BrowserTabsModel::indexOfTab(int tabId) const
{
    const QList<Tab> &tabs = currentTabs();
    for (int i = 0; i < tabs.size(); ++i) {
        if (tabs.at(i).id == tabId)
            return i;
    }
    return -1;
}

BrowserTabsModel::Tab *BrowserTabsModel::tabById(int tabId)
{
    QList<Tab> &tabs = currentTabs();
    for (Tab &tab : tabs) {
        if (tab.id == tabId)
            return &tab;
    }
    return nullptr;
}

const BrowserTabsModel::Tab *BrowserTabsModel::tabById(int tabId) const
{
    const QList<Tab> &tabs = currentTabs();
    for (const Tab &tab : tabs) {
        if (tab.id == tabId)
            return &tab;
    }
    return nullptr;
}

void BrowserTabsModel::syncActiveFlags()
{
    const int count = currentTabs().size();
    if (count == 0)
        return;
    emit dataChanged(index(0), index(count - 1), { ActiveRole });
}

int BrowserTabsModel::addTab(const QString &initialUrl, const QString &title,
                             int insertAt, bool activate)
{
    if (insertAt < 0 || insertAt > currentTabs().size())
        insertAt = currentTabs().size();

    Tab tab;
    tab.id = nextId();
    tab.title = title.trimmed().isEmpty() ? QStringLiteral("新标签页") : title;
    tab.initialUrl = initialUrl;
    tab.url = initialUrl;
    tab.loadSerial = 1;
    tab.zoom = 1.5;

    beginInsertRows(QModelIndex(), insertAt, insertAt);
    currentTabs().insert(insertAt, tab);
    endInsertRows();

    if (activate || currentActiveId() < 0) {
        currentActiveId() = tab.id;
        syncActiveFlags();
        emit activeTabChanged(tab.id);
    }
    emit tabCountChanged(count());
    return tab.id;
}

void BrowserTabsModel::removeTab(int tabId)
{
    const int row = indexOfTab(tabId);
    if (row < 0)
        return;

    const bool wasActive = (tabId == currentActiveId());
    beginRemoveRows(QModelIndex(), row, row);
    currentTabs().removeAt(row);
    endRemoveRows();

    if (wasActive) {
        const QList<Tab> &tabs = currentTabs();
        if (tabs.isEmpty()) {
            currentActiveId() = -1;
        } else {
            const int nextRow = qMin(row, tabs.size() - 1);
            currentActiveId() = tabs.at(nextRow).id;
        }
        syncActiveFlags();
        emit activeTabChanged(currentActiveId());
    }
    emit tabCountChanged(count());
}

void BrowserTabsModel::clear()
{
    beginResetModel();
    currentTabs().clear();
    currentActiveId() = -1;
    endResetModel();
    emit activeTabChanged(-1);
    emit tabCountChanged(0);
}

bool BrowserTabsModel::activateTab(int tabId)
{
    if (tabId == currentActiveId())
        return true;
    const int row = indexOfTab(tabId);
    if (row < 0)
        return false;
    currentActiveId() = tabId;
    syncActiveFlags();
    emit activeTabChanged(tabId);
    return true;
}

void BrowserTabsModel::setActiveIndex(int index)
{
    if (index < 0 || index >= currentTabs().size())
        return;
    activateTab(currentTabs().at(index).id);
}

bool BrowserTabsModel::updateTab(int tabId, const QString &title, const QString &url,
                                 const QString &icon, bool canGoBack, bool canGoForward,
                                 bool loading, int progress)
{
    Tab *tab = tabById(tabId);
    if (!tab)
        return false;

    const int row = indexOfTab(tabId);
    bool changed = false;
    if (!title.isEmpty() && tab->title != title) { tab->title = title; changed = true; }
    if (!url.isEmpty() && tab->url != url) { tab->url = url; changed = true; }
    if (tab->icon != icon) { tab->icon = icon; changed = true; }
    if (tab->canGoBack != canGoBack) { tab->canGoBack = canGoBack; changed = true; }
    if (tab->canGoForward != canGoForward) { tab->canGoForward = canGoForward; changed = true; }
    if (tab->loading != loading) { tab->loading = loading; changed = true; }
    if (tab->progress != progress) { tab->progress = progress; changed = true; }

    if (changed && row >= 0) {
        emit dataChanged(index(row), index(row),
                         { TitleRole, UrlRole, IconRole, CanGoBackRole, CanGoForwardRole,
                           LoadingRole, ProgressRole });
    }
    return changed;
}

void BrowserTabsModel::clearTabError(int tabId)
{
    Tab *tab = tabById(tabId);
    if (!tab || (!tab->crashed && tab->errorText.isEmpty()))
        return;
    tab->crashed = false;
    tab->errorText.clear();
    const int row = indexOfTab(tabId);
    if (row >= 0)
        emit dataChanged(index(row), index(row), { CrashedRole, ErrorTextRole });
}

void BrowserTabsModel::setTabError(int tabId, const QString &errorText, bool crashed)
{
    Tab *tab = tabById(tabId);
    if (!tab)
        return;
    tab->errorText = errorText;
    tab->crashed = crashed;
    tab->loading = false;
    const int row = indexOfTab(tabId);
    if (row >= 0)
        emit dataChanged(index(row), index(row), { ErrorTextRole, CrashedRole, LoadingRole });
}

void BrowserTabsModel::setTabZoom(int tabId, double zoom)
{
    Tab *tab = tabById(tabId);
    if (!tab || qFuzzyCompare(tab->zoom, zoom))
        return;
    tab->zoom = zoom;
    const int row = indexOfTab(tabId);
    if (row >= 0)
        emit dataChanged(index(row), index(row), { ZoomRole });
}

void BrowserTabsModel::setTabPreview(int tabId, const QString &preview)
{
    Tab *tab = tabById(tabId);
    if (!tab || tab->preview == preview)
        return;
    tab->preview = preview;
    const int row = indexOfTab(tabId);
    if (row >= 0)
        emit dataChanged(index(row), index(row), { PreviewRole });
}

bool BrowserTabsModel::setTabAudio(int tabId, bool audible, bool muted)
{
    Tab *tab = tabById(tabId);
    if (!tab)
        return false;
    if (tab->audible == audible && tab->muted == muted)
        return false;
    tab->audible = audible;
    tab->muted = muted;
    const int row = indexOfTab(tabId);
    if (row >= 0)
        emit dataChanged(index(row), index(row), { AudibleRole, MutedRole });
    return true;
}

void BrowserTabsModel::requestLoad(int tabId, const QString &url, const QString &title)
{
    Tab *tab = tabById(tabId);
    if (!tab)
        return;
    tab->initialUrl = url;
    tab->url = url;
    tab->title = title.trimmed().isEmpty() ? QStringLiteral("新标签页") : title;
    tab->crashed = false;
    tab->errorText.clear();
    tab->loadSerial += 1;
    const int row = indexOfTab(tabId);
    if (row >= 0)
        emit dataChanged(index(row), index(row),
                         { InitialUrlRole, LoadSerialRole, UrlRole, TitleRole,
                           CrashedRole, ErrorTextRole });
}

void BrowserTabsModel::moveTab(int from, int to)
{
    if (from == to || from < 0 || from >= currentTabs().size()
            || to < 0 || to >= currentTabs().size())
        return;
    beginMoveRows(QModelIndex(), from, from, QModelIndex(),
                  to > from ? to + 1 : to);
    currentTabs().move(from, to);
    endMoveRows();
}

void BrowserTabsModel::setPrivateMode(bool privateMode)
{
    if (m_privateMode == privateMode)
        return;
    beginResetModel();
    m_privateMode = privateMode;
    if (privateMode && m_privateActiveId < 0 && !m_privateTabs.isEmpty())
        m_privateActiveId = m_privateTabs.first().id;
    endResetModel();
    emit activeTabChanged(currentActiveId());
    emit tabCountChanged(count());
}

void BrowserTabsModel::discardPrivateTabs()
{
    if (m_privateMode) {
        beginResetModel();
        m_privateTabs.clear();
        m_privateActiveId = -1;
        endResetModel();
        emit activeTabChanged(-1);
        emit tabCountChanged(0);
        return;
    }
    m_privateTabs.clear();
    m_privateActiveId = -1;
}

QList<BrowserTabsModel::Tab> BrowserTabsModel::exportState() const
{
    return currentTabs();
}

void BrowserTabsModel::importState(const QVariantList &state, int activeIndex)
{
    beginResetModel();
    QList<Tab> &tabs = currentTabs();
    tabs.clear();
    int id = -1;
    int index = 0;
    for (const QVariant &entry : state) {
        const QVariantMap map = entry.toMap();
        const QString url = map.value(QStringLiteral("url")).toString();
        if (url.isEmpty())
            continue;
        Tab tab;
        tab.id = nextId();
        tab.url = url;
        tab.initialUrl = url;
        tab.title = map.value(QStringLiteral("title")).toString();
        if (tab.title.isEmpty())
            tab.title = QUrl(url).host();
        tab.loadSerial = 1;
        tab.zoom = map.contains(QStringLiteral("zoom"))
                ? qBound(0.25, map.value(QStringLiteral("zoom")).toDouble(), 3.0)
                : 1.5;
        if (index == activeIndex)
            id = tab.id;
        tabs.append(tab);
        ++index;
    }
    if (id < 0 && !tabs.isEmpty())
        id = tabs.first().id;
    currentActiveId() = id;
    endResetModel();
    emit activeTabChanged(currentActiveId());
    emit tabCountChanged(count());
}