#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantMap>

// =============================================================================
// Aetheris 观澜 · Loran - 统一媒体 Provider 接口 (MediaProvider)
// =============================================================================
// 所有媒体模块（音乐、影视、浏览器、第三方 MPRIS 播放器以及未来接入的媒体）
// 必须实现本接口，并向 SystemMediaOrchestrator 注册。
//
// Provider 只负责报告自身状态、执行调度中心下发的播控指令，禁止自行争抢
// 全局音频焦点或直接暂停其它 Provider。
//
// 时间单位约定：
//   * positionMs / durationMs 统一为毫秒；
//   * priority 越大优先级越高，仅用于仲裁拒绝/抢占，不改变默认“最新播放优先”。
// =============================================================================

class MediaProvider : public QObject
{
    Q_OBJECT

public:
    enum class MediaType {
        Unknown = 0,
        Audio,
        Video,
        Browser,
        External
    };
    Q_ENUM(MediaType)

    enum class PlaybackState {
        Idle = 0,
        Loading,
        Playing,
        Paused,
        Stopped,
        Error
    };
    Q_ENUM(PlaybackState)

    explicit MediaProvider(QObject *parent = nullptr);
    ~MediaProvider() override;

    // ---- 身份与能力（必须实现） -------------------------------------------
    virtual QString providerId() const = 0;
    virtual QString displayName() const = 0;
    virtual MediaType mediaType() const = 0;
    virtual PlaybackState playbackState() const = 0;
    virtual bool audioOutputActive() const = 0;
    virtual bool supportsBackgroundPlayback() const = 0;
    virtual bool allowPreemption() const = 0;

    // 可选元数据：标题、艺人、专辑、封面、进度、来源等。
    virtual QVariantMap sessionInfo() const = 0;

    // ---- 能力与优先级 -------------------------------------------------------
    virtual int priority() const { return 0; }
    virtual QStringList capabilities() const { return {}; }

    // ---- 播控指令（调度中心统一调用） --------------------------------------
    // mediaPlay 表示“开始或恢复播放”；没有可播放内容时返回 false。
    virtual bool mediaPlay() { return false; }
    virtual bool mediaPause() { return false; }
    virtual bool mediaTogglePlayPause() { return false; }
    virtual bool mediaStop() { return false; }
    virtual bool mediaNext() { return false; }
    virtual bool mediaPrevious() { return false; }
    virtual bool mediaSeekMs(qint64 positionMs) { Q_UNUSED(positionMs); return false; }

    // 失去音频焦点时的动作。默认暂停，Provider 可覆写为淡出/静音等。
    virtual void mediaPauseForFocusLoss() { mediaPause(); }

    // 进程退出、Provider 注销或异常清理。必须幂等。
    virtual void mediaShutdown() { mediaStop(); }

    // ---- 状态通知 -----------------------------------------------------------
    static QString mediaTypeName(MediaType type);
    static MediaType mediaTypeFromName(const QString &name);
    static QString playbackStateName(PlaybackState state);
    static PlaybackState playbackStateFromName(const QString &name);
    static bool isPlayingState(PlaybackState state);

signals:
    // Provider 内部状态（播放/暂停/静音/可见音频输出）发生变化时发出。
    void stateChanged();
    // 曲目、影片、网页或第三方播放器会话元数据变化时发出。
    void sessionChanged();
};