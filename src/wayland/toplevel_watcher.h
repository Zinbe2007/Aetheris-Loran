#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>

class QSocketNotifier;
struct wl_display;
struct wl_registry;
struct wl_seat;
struct zwlr_foreign_toplevel_manager_v1;
struct zwlr_foreign_toplevel_handle_v1;

// =============================================================================
// Wayland Foreign-Toplevel Watcher (zwlr_foreign_toplevel_manager_v1)
// =============================================================================
// Tracks external (non-Aetheris) Wayland windows independently of Qt's display
// connection so Aetheris knows the active foreground app_id even while lowered.
// Gracefully becomes a no-op outside Wayland or if the compositor lacks the protocol.
// =============================================================================

class ToplevelWatcher : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool available READ isAvailable NOTIFY availabilityChanged)
    Q_PROPERTY(QString activeAppId READ activeAppId NOTIFY activeExternalAppChanged)
    Q_PROPERTY(QString activeAppTitle READ activeAppTitle NOTIFY activeExternalAppChanged)
    Q_PROPERTY(bool hasExternalWindow READ hasExternalWindow NOTIFY activeExternalAppChanged)
    Q_PROPERTY(QStringList externalAppIds READ externalAppIds NOTIFY externalWindowsChanged)

public:
    explicit ToplevelWatcher(QObject *parent = nullptr);
    ~ToplevelWatcher() override;

    bool isAvailable() const { return m_available; }
    QString activeAppId() const { return m_activeAppId; }
    QString activeAppTitle() const { return m_activeAppTitle; }
    bool hasExternalWindow() const { return !m_activeAppId.isEmpty(); }
    QStringList externalAppIds() const;
    Q_INVOKABLE QVariantList externalWindows() const;

    bool start();
    void stop();
    bool activateApp(const QString &appId);
    bool closeApp(const QString &appId);

    // Internal callbacks invoked from C Wayland listener trampolines.
    struct ToplevelEntry {
        zwlr_foreign_toplevel_handle_v1 *handle = nullptr;
        QString appId;
        QString title;
        bool activated = false;
        bool minimized = false;
        bool pendingDone = false;
    };

    void handleGlobal(wl_registry *registry, uint32_t name, const char *interface, uint32_t version);
    void handleGlobalRemove(uint32_t name);
    void handleToplevelCreated(zwlr_foreign_toplevel_handle_v1 *handle);
    void handleToplevelTitle(zwlr_foreign_toplevel_handle_v1 *handle, const char *title);
    void handleToplevelAppId(zwlr_foreign_toplevel_handle_v1 *handle, const char *appId);
    void handleToplevelState(zwlr_foreign_toplevel_handle_v1 *handle, bool activated, bool minimized);
    void handleToplevelDone(zwlr_foreign_toplevel_handle_v1 *handle);
    void handleToplevelClosed(zwlr_foreign_toplevel_handle_v1 *handle);
    void handleManagerFinished();

signals:
    void availabilityChanged();
    void activeExternalAppChanged(const QString &appId, const QString &title);
    void externalWindowsChanged();
    void externalAppClosed(const QString &appId);

private:
    static bool isSelfAppId(const QString &appId);
    void dispatchEvents();
    void recomputeActive();

    wl_display *m_display = nullptr;
    wl_registry *m_registry = nullptr;
    wl_seat *m_seat = nullptr;
    zwlr_foreign_toplevel_manager_v1 *m_manager = nullptr;
    QSocketNotifier *m_notifier = nullptr;
    bool m_available = false;

    QList<ToplevelEntry *> m_entries;
    QString m_activeAppId;
    QString m_activeAppTitle;
    QString m_lastKnownExternalAppId;
};
