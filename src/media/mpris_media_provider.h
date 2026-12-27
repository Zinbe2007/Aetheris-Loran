#pragma once

#include <QHash>
#include <QPointer>
#include <QTimer>
#include <functional>

#include "media_provider.h"

class QDBusMessage;
class SystemMediaOrchestrator;

// =============================================================================
// 第三方媒体 Provider（Linux MPRIS2）
// =============================================================================
// 通过 org.mpris.MediaPlayer2.* D-Bus 服务发现第三方播放器（Spotify、VLC、
// Celluloid、Chromium 等），包装为统一 MediaProvider。第三方播放器开始播放时
// 同样参与全局音频焦点协调；被抢占时由调度中心调用 Pause，绝不强杀进程。
// =============================================================================

class MprisMediaProvider : public MediaProvider
{
    Q_OBJECT

public:
    explicit MprisMediaProvider(const QString &service, QObject *parent = nullptr);
    ~MprisMediaProvider() override;

    QString providerId() const override { return m_providerId; }
    QString displayName() const override { return m_displayName; }
    MediaType mediaType() const override { return MediaType::External; }
    PlaybackState playbackState() const override { return m_playbackState; }
    bool audioOutputActive() const override;
    bool supportsBackgroundPlayback() const override { return true; }
    bool allowPreemption() const override { return true; }
    int priority() const override { return 5; }
    QVariantMap sessionInfo() const override { return m_session; }
    QStringList capabilities() const override;

    bool mediaPlay() override;
    bool mediaPause() override;
    bool mediaTogglePlayPause() override;
    bool mediaStop() override;
    bool mediaNext() override;
    bool mediaPrevious() override;
    bool mediaSeekMs(qint64 positionMs) override;
    void mediaShutdown() override;

    QString serviceName() const { return m_service; }
    void refresh();
    void refreshAsync();

private:

    void requestProperty(const QString &interface, const QString &property,
                         std::function<void(const QVariant &, bool)> callback) const;
    void applyRefresh(int generation, PlaybackState state, const QVariantMap &metadata,
                      qint64 positionMs, bool hasPosition);
    bool callPlayerAsync(const QString &method);
    void readIdentity();

    QString m_service;
    QString m_providerId;
    QString m_displayName;
    QString m_trackId;
    MediaProvider::PlaybackState m_playbackState = PlaybackState::Stopped;
    QVariantMap m_session;
    bool m_reachable = true;
    bool m_refreshing = false;
    int m_refreshGeneration = 0;
};

class MprisMediaRegistry : public QObject
{
    Q_OBJECT

public:
    explicit MprisMediaRegistry(SystemMediaOrchestrator *orchestrator, QObject *parent = nullptr);
    ~MprisMediaRegistry() override;

    void start();
    void stop();

public slots:
    void refreshNames();
    void refreshNamesAsync();
    void onNameOwnerChanged(const QString &name, const QString &oldOwner, const QString &newOwner);

private:
    void addService(const QString &service);
    void removeService(const QString &service);
    void refreshAll();

    SystemMediaOrchestrator *m_orchestrator = nullptr;
    QHash<QString, QPointer<MprisMediaProvider>> m_players;
    QTimer m_pollTimer;
    bool m_running = false;
    bool m_namesRefreshInFlight = false;
};