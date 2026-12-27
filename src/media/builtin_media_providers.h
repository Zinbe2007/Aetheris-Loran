#pragma once

#include <QPointer>
#include <QStringList>

#include "media_provider.h"

class BrowserService;
class MediaEngine;
class MusicPlayerController;

// =============================================================================
// 内置媒体 Provider 适配器
// =============================================================================
// 这些类只做“状态翻译 + 指令转发”，不持有独立播放实例：
//   * MusicMediaProvider   -> MusicPlayerController (libmpv 本地音乐引擎)
//   * VideoMediaProvider   -> MediaEngine / MediaPlayerController
//   * BrowserMediaProvider -> BrowserService / WebEngine 标签页
// 真正的播放实例由各自长期运行的系统服务持有，页面销毁不会影响它们。
// =============================================================================

class MusicMediaProvider : public MediaProvider
{
    Q_OBJECT

public:
    explicit MusicMediaProvider(MusicPlayerController *player,
                                QObject *parent = nullptr);

    QString providerId() const override { return QStringLiteral("music.local"); }
    QString displayName() const override;
    MediaType mediaType() const override { return MediaType::Audio; }
    PlaybackState playbackState() const override;
    bool audioOutputActive() const override;
    bool supportsBackgroundPlayback() const override { return true; }
    bool allowPreemption() const override { return true; }
    int priority() const override { return 10; }
    QVariantMap sessionInfo() const override;
    QStringList capabilities() const override;

    bool mediaPlay() override;
    bool mediaPause() override;
    bool mediaTogglePlayPause() override;
    bool mediaStop() override;
    bool mediaNext() override;
    bool mediaPrevious() override;
    bool mediaSeekMs(qint64 positionMs) override;
    void mediaShutdown() override;

private:
    QPointer<MusicPlayerController> m_player;
};

class VideoMediaProvider : public MediaProvider
{
    Q_OBJECT

public:
    explicit VideoMediaProvider(MediaEngine *engine, QObject *parent = nullptr);

    QString providerId() const override { return QStringLiteral("video.library"); }
    QString displayName() const override { return QStringLiteral("影视中心 · 内置播放器"); }
    MediaType mediaType() const override { return MediaType::Video; }
    PlaybackState playbackState() const override;
    bool audioOutputActive() const override;
    bool supportsBackgroundPlayback() const override { return true; }
    bool allowPreemption() const override { return true; }
    int priority() const override { return 20; }
    QVariantMap sessionInfo() const override;
    QStringList capabilities() const override;

    bool mediaPlay() override;
    bool mediaPause() override;
    bool mediaTogglePlayPause() override;
    bool mediaStop() override;
    bool mediaNext() override;
    bool mediaPrevious() override;
    bool mediaSeekMs(qint64 positionMs) override;
    void mediaShutdown() override;

private:
    QPointer<MediaEngine> m_engine;
};

class BrowserMediaProvider : public MediaProvider
{
    Q_OBJECT

public:
    explicit BrowserMediaProvider(BrowserService *browser, QObject *parent = nullptr);

    QString providerId() const override { return QStringLiteral("browser.web"); }
    QString displayName() const override { return QStringLiteral("Aetheris 浏览器 · WebEngine"); }
    MediaType mediaType() const override { return MediaType::Browser; }
    PlaybackState playbackState() const override;
    bool audioOutputActive() const override;
    bool supportsBackgroundPlayback() const override { return true; }
    bool allowPreemption() const override { return true; }
    int priority() const override { return 15; }
    QVariantMap sessionInfo() const override;
    QStringList capabilities() const override;

    bool mediaPlay() override;
    bool mediaPause() override;
    bool mediaTogglePlayPause() override;
    bool mediaStop() override;
    bool mediaSeekMs(qint64 positionMs) override;
    void mediaShutdown() override;

private:
    struct TabAudioState {
        int tabId = -1;
        bool audible = false;
        bool muted = false;
        QString title;
        QString url;
    };
    QList<TabAudioState> tabStates() const;
    bool anyAudible() const;
    bool anyUnmutedAudible() const;

    QPointer<BrowserService> m_browser;
    QList<int> m_focusPausedTabs;
};