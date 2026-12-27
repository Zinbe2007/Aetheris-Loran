#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>
#include <QTimer>
#include <QProcess>

// =============================================================================
// Aetheris 观澜 · Loran - 本地音乐播放控制器 (MusicPlayerController)
// =============================================================================
// 职责：
// 1. 动态桥接 libmpv.so.2 底层纯音频解码管线 (vo=null, gapless-audio=yes)；
// 2. 支持 FLAC / WAV / MP3 / M4A / AAC / OGG / OPUS 本地文件与插件流播放；
// 3. 提供毫秒级进度属性 (positionMs) 供本地 .lrc 歌词同步；
// 4. 在无可用音频输出设备或 mpv 库缺失时如实上报状态并安全降级；
// 5. 提供最小异步 JSON-Lines 传输槽，将曲库/歌词/歌单/插件请求转发给
//    Rust 服务进程 `aetheris-music-service`（本类不包含曲库业务逻辑）。
// =============================================================================

class MusicPlayerController : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool isPlaying READ isPlaying NOTIFY isPlayingChanged)
    Q_PROPERTY(bool isPaused READ isPaused NOTIFY isPausedChanged)
    Q_PROPERTY(int positionSec READ positionSec NOTIFY positionChanged)
    Q_PROPERTY(qint64 positionMs READ positionMs NOTIFY positionMsChanged)
    Q_PROPERTY(int durationSec READ durationSec NOTIFY durationChanged)
    Q_PROPERTY(int volume READ volume WRITE setVolume NOTIFY volumeChanged)
    Q_PROPERTY(bool isMuted READ isMuted WRITE setMuted NOTIFY volumeChanged)
    Q_PROPERTY(QString currentTitle READ currentTitle NOTIFY mediaChanged)
    Q_PROPERTY(QString currentArtist READ currentArtist NOTIFY mediaChanged)
    Q_PROPERTY(bool isNativeMpvLoaded READ isNativeMpvLoaded CONSTANT)
    Q_PROPERTY(bool hasAudioOutput READ hasAudioOutput NOTIFY audioOutputChanged)
    Q_PROPERTY(bool libraryServiceReady READ libraryServiceReady NOTIFY libraryServiceReadyChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY errorOccurred)
    Q_PROPERTY(QString spatialMode READ spatialMode WRITE setSpatialMode NOTIFY spatialModeChanged)
    Q_PROPERTY(QString channelLayout READ channelLayout WRITE setChannelLayout NOTIFY channelLayoutChanged)
    Q_PROPERTY(QString dspPreset READ dspPreset WRITE setDspPreset NOTIFY dspPresetChanged)
    Q_PROPERTY(bool hiResDirect READ hiResDirect WRITE setHiResDirect NOTIFY hiResDirectChanged)
    Q_PROPERTY(bool masteringEnhancer READ masteringEnhancer WRITE setMasteringEnhancer NOTIFY masteringEnhancerChanged)

public:
    explicit MusicPlayerController(QObject *parent = nullptr);
    ~MusicPlayerController() override;

    bool isPlaying() const { return m_isPlaying; }
    bool isPaused() const { return m_isPaused; }
    int positionSec() const { return m_positionSec; }
    qint64 positionMs() const { return m_positionMs; }
    int durationSec() const { return m_durationSec; }
    int volume() const { return m_volume; }
    bool isMuted() const { return m_isMuted; }
    QString currentTitle() const { return m_currentTitle; }
    QString currentArtist() const { return m_currentArtist; }
    bool isNativeMpvLoaded() const { return m_mpvLibLoaded; }
    bool hasAudioOutput() const { return m_hasAudioOutput; }
    bool libraryServiceReady() const { return m_libraryServiceReady; }
    QString lastError() const { return m_lastError; }
    QString spatialMode() const { return m_spatialMode; }
    QString channelLayout() const { return m_channelLayout; }
    QString dspPreset() const { return m_dspPreset; }
    bool hiResDirect() const { return m_hiResDirect; }
    bool masteringEnhancer() const { return m_masteringEnhancer; }

    Q_INVOKABLE void load(const QVariant &track);
    Q_INVOKABLE void play();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void stop();
    Q_INVOKABLE void seek(int positionSec);
    Q_INVOKABLE void setVolume(int volume);
    Q_INVOKABLE void setMuted(bool muted);

    // 最小 IPC 传输槽：透传 JSON 请求到 Rust `aetheris-music-service`。
    Q_INVOKABLE void sendLibraryRequest(int requestId, const QString &method, const QString &paramsJson = QStringLiteral("{}"));
    Q_INVOKABLE void restartLibraryService();

    // 音频滤镜与声道配置接口（本地 libmpv 可选能力）
    Q_INVOKABLE void setSpatialMode(const QString &mode);
    Q_INVOKABLE void setChannelLayout(const QString &layout);
    Q_INVOKABLE void setDspPreset(const QString &preset);
    Q_INVOKABLE void setHiResDirect(bool enabled);
    Q_INVOKABLE void setMasteringEnhancer(bool enabled);

signals:
    void playbackEnded();
    void positionChanged();
    void positionMsChanged();
    void isPlayingChanged();
    void isPausedChanged();
    void durationChanged();
    void volumeChanged();
    void mediaChanged();
    void audioOutputChanged();
    void libraryServiceReadyChanged();
    void libraryResponse(int requestId, const QString &responseJson);
    void errorOccurred(const QString &message);
    void spatialModeChanged();
    void channelLayoutChanged();
    void dspPresetChanged();
    void hiResDirectChanged();
    void masteringEnhancerChanged();

private slots:
    void onTick();
    void onServiceStdout();

private:
    void initMpvBackend();
    void destroyMpvHandle();
    void startLibraryService();
    QString findMusicServiceBinary() const;
    QString mpvProperty(const char *name) const;
    void applyAudioFilters();

    void *m_mpvHandle = nullptr;
    bool m_mpvLibLoaded = false;
    bool m_hasAudioOutput = true;
    bool m_libraryServiceReady = false;
    QTimer *m_tickTimer = nullptr;
    QProcess *m_serviceProcess = nullptr;
    QByteArray m_serviceBuffer;
    QTimer *m_serviceRestartTimer = nullptr;
    int m_serviceRestartAttempts = 0;
    bool m_shuttingDown = false;

    bool m_isPlaying = false;
    bool m_isPaused = false;
    int m_positionSec = 0;
    qint64 m_positionMs = 0;
    int m_durationSec = 0;
    int m_volume = 72;
    bool m_isMuted = false;

    QString m_spatialMode = QStringLiteral("off");
    QString m_channelLayout = QStringLiteral("auto");
    QString m_dspPreset = QStringLiteral("flat");
    bool m_hiResDirect = false;
    bool m_masteringEnhancer = false;

    QString m_currentPath;
    QString m_currentTitle;
    QString m_currentArtist;
    QString m_lastError;
    bool m_usingNativeMpv = false;
    bool m_sawMediaActive = false;
};
