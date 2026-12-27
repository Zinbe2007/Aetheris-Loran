#pragma once

#include <QObject>
#include <QVariantList>
#include <QVariantMap>
#include <QTimer>
#include "media_scanner.h"
#include "media_scraper.h"
#include "thumbnail_generator.h"
#include "media_player_controller.h"

// =============================================================================
// Aetheris 观澜 · Loran - 媒体中心核心引擎 (MediaEngine)
// =============================================================================
// 职责：
// 1. 统一调度 Scanner、Scraper、ThumbnailGenerator 与 MediaPlayerController；
// 2. 深度内置 Kodi 架构 VideoPlayer 播放栈，全内置播放，无缝衔接大屏；
// 3. 只读取可验证的本地 NFO/图片元数据，不伪造评分；
// 4. 向 QML、系统设置 (SettingsPage-应用-媒体中心) 导出配置与管理接口；
// 5. 驱动 Shell 界面媒体看板联动：提供真实剧照切片与元数据；
// 6. 管理本地磁盘、可移动硬盘与 NAS 媒体源挂载点。
// =============================================================================

class MediaEngine : public QObject
{
    Q_OBJECT

    Q_PROPERTY(QVariantList mediaList READ mediaList NOTIFY mediaListChanged)
    Q_PROPERTY(QVariantList previewClips READ previewClips NOTIFY previewClipsChanged)
    Q_PROPERTY(QVariantList scanSources READ scanSources NOTIFY scanSourcesChanged)
    Q_PROPERTY(bool isScanning READ isScanning NOTIFY isScanningChanged)
    Q_PROPERTY(QString detectedPlayer READ detectedPlayer CONSTANT)
    Q_PROPERTY(bool isPlaying READ isPlaying NOTIFY isPlayingChanged)
    Q_PROPERTY(bool isPaused READ isPaused NOTIFY isPausedChanged)
    Q_PROPERTY(int positionSec READ positionSec NOTIFY positionChanged)
    Q_PROPERTY(int durationSec READ durationSec NOTIFY durationChanged)
    Q_PROPERTY(QString currentAudioTrack READ currentAudioTrack NOTIFY audioTrackChanged)
    Q_PROPERTY(QString currentSubtitleTrack READ currentSubtitleTrack NOTIFY subtitleTrackChanged)
    Q_PROPERTY(int currentAudioTrackId READ currentAudioTrackId NOTIFY audioTrackChanged)
    Q_PROPERTY(int currentSubtitleTrackId READ currentSubtitleTrackId NOTIFY subtitleTrackChanged)
    Q_PROPERTY(QVariantList audioTracks READ audioTracks NOTIFY tracksChanged)
    Q_PROPERTY(QVariantList subtitleTracks READ subtitleTracks NOTIFY tracksChanged)
    Q_PROPERTY(QString activeDecoder READ activeDecoder NOTIFY hwdecStatusChanged)
    Q_PROPERTY(QString hwdecStatus READ hwdecStatus NOTIFY hwdecStatusChanged)
    Q_PROPERTY(QString hwdecFallbackReason READ hwdecFallbackReason NOTIFY hwdecStatusChanged)
    Q_PROPERTY(QString configuredHwdec READ configuredHwdec NOTIFY hwdecStatusChanged)
    Q_PROPERTY(int volume READ volume WRITE setVolume NOTIFY volumeChanged)
    Q_PROPERTY(qreal playbackSpeed READ playbackSpeed WRITE setPlaybackSpeed NOTIFY playbackSpeedChanged)
    Q_PROPERTY(QString scraperSource READ scraperSource WRITE setScraperSource NOTIFY scraperSourceChanged)
    Q_PROPERTY(bool hwdecEnabled READ hwdecEnabled WRITE setHwdecEnabled NOTIFY hwdecEnabledChanged)
    Q_PROPERTY(bool resumeEnabled READ resumeEnabled WRITE setResumeEnabled NOTIFY resumeEnabledChanged)
    Q_PROPERTY(QVariantList watchlist READ watchlist NOTIFY watchlistChanged)

public:
    explicit MediaEngine(QObject *parent = nullptr);
    ~MediaEngine() override;

    static MediaEngine *instance();

    QVariantList mediaList() const;
    QVariantList previewClips() const;
    QVariantList scanSources() const;
    bool isScanning() const;
    QString detectedPlayer() const;
    bool isPlaying() const;
    bool isPaused() const;
    int positionSec() const;
    int durationSec() const;
    QString currentAudioTrack() const;
    QString currentSubtitleTrack() const;
    int currentAudioTrackId() const;
    int currentSubtitleTrackId() const;
    QVariantList audioTracks() const;
    QVariantList subtitleTracks() const;
    QString activeDecoder() const;
    QString hwdecStatus() const;
    QString hwdecFallbackReason() const;
    QString configuredHwdec() const;
    QString currentPath() const;
    QString currentTitle() const;

    int volume() const;
    void setVolume(int value);
    qreal playbackSpeed() const;
    void setPlaybackSpeed(qreal speed);
    Q_INVOKABLE void cyclePlaybackSpeed();

    QString scraperSource() const;
    void setScraperSource(const QString &source);

    bool hwdecEnabled() const;
    void setHwdecEnabled(bool enabled);

    bool resumeEnabled() const;
    void setResumeEnabled(bool enabled);

    QVariantList watchlist() const;
    Q_INVOKABLE bool toggleWatchlist(const QString &mediaId);
    Q_INVOKABLE void setActiveUser(const QString &userId);
    QString activeUserId() const { return m_activeUserId; }
    Q_INVOKABLE bool isInWatchlist(const QString &mediaId) const;

    // 播控方法 (全内置)
    Q_INVOKABLE bool playMedia(const QString &filePath, const QString &title = QString(), bool resume = true);
    Q_INVOKABLE void pausePlayback();
    Q_INVOKABLE void resumePlayback();
    Q_INVOKABLE void togglePlayPause();
    Q_INVOKABLE void stopPlayback();
    Q_INVOKABLE void seek(int targetSec);
    Q_INVOKABLE void seekRelative(int deltaSec);

    // 音轨与字幕切换
    Q_INVOKABLE void cycleAudioTrack();
    Q_INVOKABLE void cycleSubtitleTrack();
    Q_INVOKABLE void selectAudioTrack(int trackId);
    Q_INVOKABLE void selectSubtitleTrack(int trackId);
    Q_INVOKABLE bool addExternalSubtitle(const QString &filePath);
    Q_INVOKABLE bool applyPluginPlaybackOptions(const QVariantMap &options);

    // Kodi 经典 'O' 键编解码诊断
    Q_INVOKABLE QVariantMap codecDiagnostics() const;

    // 扫描与刮削管理 (支持豆瓣元数据重抓)
    Q_INVOKABLE void startInitialScanIfNeeded();
    Q_INVOKABLE void scanAll();
    Q_INVOKABLE void cancelScan();
    Q_INVOKABLE void rescanAndScrapeDouban();
    Q_INVOKABLE void addScanSource(const QString &path, const QString &name = QString());
    Q_INVOKABLE void removeScanSource(const QString &path);

    // 缓存管理
    Q_INVOKABLE void clearThumbnailCache();

    // 重新生成/刷新切片与海报
    Q_INVOKABLE void refreshMediaLibrary();

signals:
    void mediaListChanged();
    void previewClipsChanged();
    void scanSourcesChanged();
    void isScanningChanged();
    void scanCancelled();
    void isPlayingChanged();
    void isPausedChanged();
    void positionChanged();
    void durationChanged();
    void audioTrackChanged();
    void subtitleTrackChanged();
    void tracksChanged();
    void hwdecStatusChanged();
    void volumeChanged();
    void playbackSpeedChanged();
    void scraperSourceChanged();
    void hwdecEnabledChanged();
    void resumeEnabledChanged();
    void watchlistChanged();
    void playbackStarted(const QString &title, const QString &path);
    void playbackStopped(const QString &title, int lastSec);
    void messageToast(const QString &msg);
    void playbackError(const QString &message);

private slots:
    void onScanFinished(const QList<MediaItem> &items);
    void onScanCancelled();
    void onThumbnailReady(const QString &videoPath, const QString &thumbnailPath);

private:
    void rebuildPreviewClips();
    QVariantMap mediaItemToMap(const MediaItem &item) const;
    void loadWatchlist();
    void saveWatchlist();
    QString watchlistPath() const;

    static MediaEngine *s_instance;

    MediaScanner *m_scanner = nullptr;
    MediaScraper *m_scraper = nullptr;
    ThumbnailGenerator *m_thumbnailGen = nullptr;
    MediaPlayerController *m_player = nullptr;
    QTimer *m_thumbRebuildTimer = nullptr;

    QList<MediaItem> m_items;
    QVariantList m_cachedMediaList;
    QVariantList m_cachedPreviewClips;
    QVariantList m_scanSources;

    bool m_hwdecEnabled = true;
    bool m_resumeEnabled = true;
    bool m_manualScanRequested = false;
    bool m_initialScanDone = false;
    QSet<QString> m_watchlist;
    QString m_activeUserId = QStringLiteral("user_admin");
};
