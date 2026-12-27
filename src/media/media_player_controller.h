#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QTimer>

// =============================================================================
// Aetheris 观澜 · Loran - 内置视频播放器核心控制器 (MediaPlayerController)
// =============================================================================
// 职责：
// 1. 全内置原生 libmpv 播放引擎，画面通过 MpvVideoItem 渲染进 Qt Quick 场景；
// 2. 硬件解码优先级配置（vaapi,vaapi-copy,auto-safe，优先适配 Wayland/VA-API/Intel 核显）；
// 3. 无硬件加速环境（软件渲染/VM/无 renderD* 节点）与运行期硬解异常平滑自动回退至软件解码；
// 4. 结构化多音轨 / 多字幕流查询与直选，支持外挂字幕加载与安全插件参数扩展接口；
// 5. 断点续播高精度持久化 (~/.cache/aetheris/users/<uid>/playback_history.json)。
// =============================================================================

class MediaPlayerController : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool isPlaying READ isPlaying NOTIFY playbackStateChanged)
    Q_PROPERTY(bool isPaused READ isPaused NOTIFY playbackStateChanged)
    Q_PROPERTY(QString currentPath READ currentPath NOTIFY mediaChanged)
    Q_PROPERTY(QString currentTitle READ currentTitle NOTIFY mediaChanged)
    Q_PROPERTY(int positionSec READ positionSec WRITE setPositionSec NOTIFY positionChanged)
    Q_PROPERTY(int durationSec READ durationSec WRITE setDurationSec NOTIFY durationChanged)
    Q_PROPERTY(QString currentAudioTrack READ currentAudioTrack NOTIFY audioTrackChanged)
    Q_PROPERTY(QString currentSubtitleTrack READ currentSubtitleTrack NOTIFY subtitleTrackChanged)
    Q_PROPERTY(int currentAudioTrackId READ currentAudioTrackId NOTIFY audioTrackChanged)
    Q_PROPERTY(int currentSubtitleTrackId READ currentSubtitleTrackId NOTIFY subtitleTrackChanged)
    Q_PROPERTY(QVariantList audioTracks READ audioTracks NOTIFY tracksChanged)
    Q_PROPERTY(QVariantList subtitleTracks READ subtitleTracks NOTIFY tracksChanged)
    Q_PROPERTY(QString detectedPlayerName READ detectedPlayerName CONSTANT)
    Q_PROPERTY(bool isNativeMpvLoaded READ isNativeMpvLoaded CONSTANT)
    Q_PROPERTY(int volume READ volume WRITE setVolume NOTIFY volumeChanged)
    Q_PROPERTY(qreal playbackSpeed READ playbackSpeed WRITE setPlaybackSpeed NOTIFY playbackSpeedChanged)
    Q_PROPERTY(QString activeDecoder READ activeDecoder NOTIFY hwdecStatusChanged)
    Q_PROPERTY(QString hwdecStatus READ hwdecStatus NOTIFY hwdecStatusChanged)
    Q_PROPERTY(QString hwdecFallbackReason READ hwdecFallbackReason NOTIFY hwdecStatusChanged)
    Q_PROPERTY(QString configuredHwdec READ configuredHwdec NOTIFY hwdecStatusChanged)

public:
    explicit MediaPlayerController(QObject *parent = nullptr);
    ~MediaPlayerController() override;

    // 全局唯一播放控制器 (供内嵌视频渲染表面接管 mpv handle)
    static MediaPlayerController *activeInstance();
    void *nativeMpvHandle() const { return m_mpvHandle; }

    void setHardwareDecodingEnabled(bool enabled);
    void setProfileUser(const QString &userId);
    bool hardwareDecodingEnabled() const { return m_hwdecEnabled; }
    void notifyRenderEnvironment(const QString &glRenderer, bool isSoftware);

    // 播放控制接口 (全内置，不拉起外部进程)
    Q_INVOKABLE bool play(const QString &mediaPath, const QString &title = QString(), int startSec = -1);
    Q_INVOKABLE void pause();
    Q_INVOKABLE void resume();
    Q_INVOKABLE void togglePlayPause();
    Q_INVOKABLE void stop();
    Q_INVOKABLE void seek(int targetSec);
    Q_INVOKABLE void seekRelative(int deltaSec);

    // 音轨与字幕管理
    Q_INVOKABLE void cycleAudioTrack();
    Q_INVOKABLE void cycleSubtitleTrack();
    Q_INVOKABLE void selectAudioTrack(int trackId);
    Q_INVOKABLE void selectSubtitleTrack(int trackId);
    Q_INVOKABLE bool addExternalSubtitle(const QString &filePath);
    Q_INVOKABLE QStringList availableAudioTracks() const;
    Q_INVOKABLE QStringList availableSubtitleTracks() const;
    QVariantList audioTracks() const { return m_audioTracks; }
    QVariantList subtitleTracks() const { return m_subtitleTracks; }
    int currentAudioTrackId() const { return m_currentAudioTrackId; }
    int currentSubtitleTrackId() const { return m_currentSubtitleTrackId; }

    // 插件扩展安全参数接口（白名单机制，不耦合未安装插件）
    Q_INVOKABLE bool applyPluginPlaybackOptions(const QVariantMap &options);

    // 播放器音量与倍速
    Q_INVOKABLE void cyclePlaybackSpeed();
    int volume() const { return m_volume; }
    void setVolume(int value);
    qreal playbackSpeed() const { return m_playbackSpeed; }
    void setPlaybackSpeed(qreal speed);

    // 解码器与渲染诊断信息
    Q_INVOKABLE QVariantMap codecDiagnostics() const;
    QString activeDecoder() const { return m_activeDecoder; }
    QString hwdecStatus() const;
    QString hwdecFallbackReason() const { return m_hwdecFallbackReason; }
    QString configuredHwdec() const { return m_configuredHwdec; }

    // 断点续播与历史记录接口
    Q_INVOKABLE int getResumePosition(const QString &mediaPath) const;
    Q_INVOKABLE void savePlaybackPosition(const QString &mediaPath, int positionSec, int durationSec);
    Q_INVOKABLE QVariantMap getPlaybackHistory() const;

    // 属性读取
    bool isPlaying() const { return m_isPlaying; }
    bool isPaused() const { return m_isPaused; }
    QString currentPath() const { return m_currentPath; }
    QString currentTitle() const { return m_currentTitle; }
    int positionSec() const { return m_positionSec; }
    int durationSec() const { return m_durationSec; }
    QString currentAudioTrack() const;
    QString currentSubtitleTrack() const;
    QString detectedPlayerName() const;
    bool isNativeMpvLoaded() const { return m_mpvLibLoaded; }

    void setPositionSec(int sec);
    void setDurationSec(int sec);

signals:
    void playbackStarted(const QString &mediaPath, const QString &title);
    void playbackStopped(const QString &mediaPath, int lastPositionSec);
    void playbackPaused();
    void playbackResumed();
    void playbackError(const QString &errorMsg);
    void playbackStateChanged();
    void mediaChanged();
    void positionChanged();
    void durationChanged();
    void audioTrackChanged();
    void subtitleTrackChanged();
    void tracksChanged();
    void volumeChanged();
    void playbackSpeedChanged();
    void hwdecStatusChanged();

private slots:
    void onTick();

private:
    void initMpvBackend();
    void destroyMpvHandle();
    void loadHistory();
    void saveHistory();
    bool detectHardwareDecodeCapability(QString *fallbackReason) const;
    void applyHwdecOption();
    void fallbackToSoftwareDecoding(const QString &reason, bool reloadCurrent);
    void refreshTrackList(bool forceEmit = false);
    void refreshActiveDecoderLabel();
    QString mpvProperty(const char *name) const;
    bool probeMediaValid(const QString &mediaPath, QString *errorOut) const;
    void abortUnplayableMedia(const QString &reason);
    void updateHistoryPath();

    static MediaPlayerController *s_activeInstance;

    bool m_isPlaying = false;
    bool m_isPaused = false;
    QString m_currentPath;
    QString m_currentTitle;
    int m_positionSec = 0;
    int m_durationSec = 0;
    int m_noDurationTicks = 0;
    int m_noVideoFrameTicks = 0;

    QVariantList m_audioTracks;
    QVariantList m_subtitleTracks;
    QString m_lastTrackListJson;
    int m_currentAudioTrackId = -1;
    int m_currentSubtitleTrackId = -1;
    QString m_lastAudioLabel;
    QString m_lastSubtitleLabel;
    int m_volume = 100;
    qreal m_playbackSpeed = 1.0;
    int m_playGeneration = 0;

    // 硬件解码与回退状态
    bool m_hwdecEnabled = true;
    bool m_softwareRendererDetected = false;
    bool m_softwareFallbackActive = false;
    bool m_retriedSoftwareForCurrentFile = false;
    QString m_glRenderer;
    QString m_configuredHwdec = QStringLiteral("vaapi,vaapi-copy,auto-safe");
    QString m_activeDecoder = QStringLiteral("待起播");
    QString m_hwdecFallbackReason;

    QTimer *m_tickTimer = nullptr;
    QString m_historyFilePath;
    QString m_profileUserId = QStringLiteral("user_admin");
    QVariantMap m_history;

    // libmpv 底层由 MpvBackend 统一管理
    bool m_mpvLibLoaded = false;
    void *m_mpvHandle = nullptr;
    void drainMpvLogs();
};
