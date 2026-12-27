#include "toplevel_watcher.h"

#include <QDebug>
#include <QSocketNotifier>
#include <QSet>
#include <QVariantMap>
#include <cstring>
#include <wayland-client.h>

extern "C" {
#include "wlr-foreign-toplevel-management-unstable-v1-client-protocol.h"
}

namespace {

void registryGlobal(void *data, wl_registry *registry, uint32_t name,
                    const char *interface, uint32_t version)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleGlobal(registry, name, interface, version);
}

void registryGlobalRemove(void *data, wl_registry * /*registry*/, uint32_t name)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleGlobalRemove(name);
}

const wl_registry_listener kRegistryListener = {
    registryGlobal,
    registryGlobalRemove,
};

void toplevelTitle(void *data, zwlr_foreign_toplevel_handle_v1 *handle, const char *title)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleToplevelTitle(handle, title);
}

void toplevelAppId(void *data, zwlr_foreign_toplevel_handle_v1 *handle, const char *appId)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleToplevelAppId(handle, appId);
}

void toplevelOutputEnter(void *, zwlr_foreign_toplevel_handle_v1 *, wl_output *) {}
void toplevelOutputLeave(void *, zwlr_foreign_toplevel_handle_v1 *, wl_output *) {}

void toplevelState(void *data, zwlr_foreign_toplevel_handle_v1 *handle, wl_array *state)
{
    bool activated = false;
    bool minimized = false;
    const auto *vals = static_cast<const uint32_t *>(state->data);
    const size_t count = state->size / sizeof(uint32_t);
    for (size_t i = 0; i < count; ++i) {
        if (vals[i] == ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED)
            activated = true;
        else if (vals[i] == ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_MINIMIZED)
            minimized = true;
    }
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleToplevelState(handle, activated, minimized);
}

void toplevelDone(void *data, zwlr_foreign_toplevel_handle_v1 *handle)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleToplevelDone(handle);
}

void toplevelClosed(void *data, zwlr_foreign_toplevel_handle_v1 *handle)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleToplevelClosed(handle);
}

void toplevelParent(void *, zwlr_foreign_toplevel_handle_v1 *, zwlr_foreign_toplevel_handle_v1 *) {}

const zwlr_foreign_toplevel_handle_v1_listener kHandleListener = {
    toplevelTitle,
    toplevelAppId,
    toplevelOutputEnter,
    toplevelOutputLeave,
    toplevelState,
    toplevelDone,
    toplevelClosed,
    toplevelParent,
};

void managerToplevel(void *data, zwlr_foreign_toplevel_manager_v1 * /*mgr*/,
                     zwlr_foreign_toplevel_handle_v1 *toplevel)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleToplevelCreated(toplevel);
}

void managerFinished(void *data, zwlr_foreign_toplevel_manager_v1 * /*mgr*/)
{
    auto *watcher = static_cast<ToplevelWatcher *>(data);
    watcher->handleManagerFinished();
}

const zwlr_foreign_toplevel_manager_v1_listener kManagerListener = {
    managerToplevel,
    managerFinished,
};

} // namespace

ToplevelWatcher::ToplevelWatcher(QObject *parent)
    : QObject(parent)
{
}

ToplevelWatcher::~ToplevelWatcher()
{
    stop();
}

bool ToplevelWatcher::isSelfAppId(const QString &appId)
{
    const QString lower = appId.trimmed().toLower();
    return lower.isEmpty()
        || lower == QStringLiteral("appaetherisloran")
        || lower == QStringLiteral("aetheris")
        || lower == QStringLiteral("aetheris-loran")
        || lower == QStringLiteral("aetheris-action-bar")
        || lower == QStringLiteral("aetheris-power-menu")
        || lower == QStringLiteral("aetheris-task-switcher")
        || lower == QStringLiteral("aetheris-volume-osd");
}

QStringList ToplevelWatcher::externalAppIds() const
{
    QStringList out;
    QSet<QString> seen;
    for (const ToplevelEntry *e : m_entries) {
        if (!isSelfAppId(e->appId) && !seen.contains(e->appId)) {
            seen.insert(e->appId);
            out.append(e->appId);
        }
    }
    return out;
}

QVariantList ToplevelWatcher::externalWindows() const
{
    QVariantList out;
    QSet<QString> seen;
    for (const ToplevelEntry *e : m_entries) {
        if (isSelfAppId(e->appId))
            continue;
        const QString key = e->appId.trimmed().toLower();
        if (seen.contains(key))
            continue;
        seen.insert(key);
        QVariantMap map;
        map.insert(QStringLiteral("appId"), e->appId);
        map.insert(QStringLiteral("title"), e->title);
        map.insert(QStringLiteral("activated"), e->activated);
        map.insert(QStringLiteral("minimized"), e->minimized);
        out.append(map);
    }
    return out;
}

bool ToplevelWatcher::start()
{
    if (m_display)
        return m_available;

    if (qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")) {
        qInfo() << "[ToplevelWatcher] WAYLAND_DISPLAY empty; skipping foreign-toplevel listener";
        return false;
    }

    m_display = wl_display_connect(nullptr);
    if (!m_display) {
        qWarning() << "[ToplevelWatcher] wl_display_connect failed; falling back to AppManager";
        return false;
    }

    m_registry = wl_display_get_registry(m_display);
    if (!m_registry) {
        stop();
        return false;
    }
    wl_registry_add_listener(m_registry, &kRegistryListener, this);
    wl_display_roundtrip(m_display);

    if (!m_manager) {
        qWarning() << "[ToplevelWatcher] compositor does not advertise zwlr_foreign_toplevel_manager_v1";
        stop();
        return false;
    }

    // Roundtrip once more to collect all initially mapped windows.
    wl_display_roundtrip(m_display);

    const int fd = wl_display_get_fd(m_display);
    m_notifier = new QSocketNotifier(fd, QSocketNotifier::Read, this);
    connect(m_notifier, &QSocketNotifier::activated, this, &ToplevelWatcher::dispatchEvents);

    m_available = true;
    emit availabilityChanged();
    qInfo() << "[ToplevelWatcher] zwlr_foreign_toplevel_manager_v1 active";
    recomputeActive();
    return true;
}

void ToplevelWatcher::stop()
{
    if (m_notifier) {
        delete m_notifier;
        m_notifier = nullptr;
    }
    for (ToplevelEntry *entry : std::as_const(m_entries)) {
        if (entry->handle)
            zwlr_foreign_toplevel_handle_v1_destroy(entry->handle);
        delete entry;
    }
    m_entries.clear();

    if (m_manager) {
        zwlr_foreign_toplevel_manager_v1_stop(m_manager);
        zwlr_foreign_toplevel_manager_v1_destroy(m_manager);
        m_manager = nullptr;
    }
    if (m_seat) {
        wl_seat_destroy(m_seat);
        m_seat = nullptr;
    }
    if (m_registry) {
        wl_registry_destroy(m_registry);
        m_registry = nullptr;
    }
    if (m_display) {
        wl_display_disconnect(m_display);
        m_display = nullptr;
    }
    if (m_available) {
        m_available = false;
        emit availabilityChanged();
    }
    if (!m_activeAppId.isEmpty() || !m_activeAppTitle.isEmpty()) {
        m_activeAppId.clear();
        m_activeAppTitle.clear();
        emit activeExternalAppChanged(QString(), QString());
    }
}

void ToplevelWatcher::dispatchEvents()
{
    if (!m_display)
        return;
    if (wl_display_dispatch(m_display) < 0) {
        qWarning() << "[ToplevelWatcher] Wayland display disconnected; resetting state";
        stop();
    }
}

void ToplevelWatcher::handleGlobal(wl_registry *registry, uint32_t name,
                                   const char *interface, uint32_t version)
{
    if (std::strcmp(interface, zwlr_foreign_toplevel_manager_v1_interface.name) == 0 && !m_manager) {
        const uint32_t bindVer = qMin<uint32_t>(version, 3);
        m_manager = static_cast<zwlr_foreign_toplevel_manager_v1 *>(
            wl_registry_bind(registry, name, &zwlr_foreign_toplevel_manager_v1_interface, bindVer));
        zwlr_foreign_toplevel_manager_v1_add_listener(m_manager, &kManagerListener, this);
    } else if (std::strcmp(interface, wl_seat_interface.name) == 0 && !m_seat) {
        const uint32_t bindVer = qMin<uint32_t>(version, 1);
        m_seat = static_cast<wl_seat *>(
            wl_registry_bind(registry, name, &wl_seat_interface, bindVer));
    }
}

void ToplevelWatcher::handleGlobalRemove(uint32_t) {}

void ToplevelWatcher::handleToplevelCreated(zwlr_foreign_toplevel_handle_v1 *handle)
{
    auto *entry = new ToplevelEntry();
    entry->handle = handle;
    m_entries.append(entry);
    zwlr_foreign_toplevel_handle_v1_add_listener(handle, &kHandleListener, this);
}

void ToplevelWatcher::handleToplevelTitle(zwlr_foreign_toplevel_handle_v1 *handle, const char *title)
{
    for (ToplevelEntry *e : std::as_const(m_entries)) {
        if (e->handle == handle) {
            e->title = QString::fromUtf8(title ? title : "");
            break;
        }
    }
}

void ToplevelWatcher::handleToplevelAppId(zwlr_foreign_toplevel_handle_v1 *handle, const char *appId)
{
    for (ToplevelEntry *e : std::as_const(m_entries)) {
        if (e->handle == handle) {
            e->appId = QString::fromUtf8(appId ? appId : "").trimmed();
            break;
        }
    }
}

void ToplevelWatcher::handleToplevelState(zwlr_foreign_toplevel_handle_v1 *handle,
                                          bool activated, bool minimized)
{
    for (ToplevelEntry *e : std::as_const(m_entries)) {
        if (e->handle == handle) {
            e->activated = activated;
            e->minimized = minimized;
            break;
        }
    }
}

void ToplevelWatcher::handleToplevelDone(zwlr_foreign_toplevel_handle_v1 * /*handle*/)
{
    emit externalWindowsChanged();
    recomputeActive();
}

void ToplevelWatcher::handleToplevelClosed(zwlr_foreign_toplevel_handle_v1 *handle)
{
    QString closedId;
    for (int i = 0; i < m_entries.size(); ++i) {
        if (m_entries[i]->handle == handle) {
            closedId = m_entries[i]->appId;
            zwlr_foreign_toplevel_handle_v1_destroy(m_entries[i]->handle);
            delete m_entries[i];
            m_entries.removeAt(i);
            break;
        }
    }
    if (!closedId.isEmpty() && !isSelfAppId(closedId))
        emit externalAppClosed(closedId);
    emit externalWindowsChanged();
    recomputeActive();
}

void ToplevelWatcher::handleManagerFinished()
{
    qInfo() << "[ToplevelWatcher] foreign-toplevel manager finished";
    stop();
}

void ToplevelWatcher::recomputeActive()
{
    // Prefer an actively focused external window; otherwise fall back to empty
    // (Wait: if Aetheris shell is excluded via skipTaskbar=yes, an external window
    // stays listed and keeps activated=false when shell raises, or activated=true when focused).
    // Even better: if any external window is activated, that's definitely the foreground app.
    // If NO external window is activated, check whether external windows exist at all:
    // - zero external windows -> definitely Home (clear active app!)
    // - external windows exist but none activated -> shell overlay / launcher is focused; keep
    //   lastExternalAppId? NO! Return empty ONLY when closed or user explicitly returned home,
    //   OR track active external app cleanly. Actually: reporting "" when none activated lets
    //   the shell treat itself as foreground AND restore the action bar immediately!
    QString nextId;
    QString nextTitle;
    for (const ToplevelEntry *e : std::as_const(m_entries)) {
        if (!isSelfAppId(e->appId) && e->activated && !e->minimized) {
            nextId = e->appId;
            nextTitle = e->title;
            break;
        }
    }

    if (nextId != m_activeAppId || nextTitle != m_activeAppTitle) {
        m_activeAppId = nextId;
        m_activeAppTitle = nextTitle;
        if (!nextId.isEmpty())
            m_lastKnownExternalAppId = nextId;
        emit activeExternalAppChanged(m_activeAppId, m_activeAppTitle);
    }
}

bool ToplevelWatcher::activateApp(const QString &appId)
{
    if (!m_display || !m_seat || appId.isEmpty())
        return false;
    const QString target = appId.trimmed().toLower();
    for (const ToplevelEntry *e : std::as_const(m_entries)) {
        if (e->appId.toLower() == target && e->handle) {
            if (e->minimized)
                zwlr_foreign_toplevel_handle_v1_unset_minimized(e->handle);
            zwlr_foreign_toplevel_handle_v1_activate(e->handle, m_seat);
            wl_display_flush(m_display);
            return true;
        }
    }
    return false;
}

bool ToplevelWatcher::closeApp(const QString &appId)
{
    if (!m_display || appId.isEmpty())
        return false;
    const QString target = appId.trimmed().toLower();
    for (const ToplevelEntry *e : std::as_const(m_entries)) {
        if (e->appId.toLower() == target && e->handle) {
            zwlr_foreign_toplevel_handle_v1_close(e->handle);
            wl_display_flush(m_display);
            return true;
        }
    }
    return false;
}
