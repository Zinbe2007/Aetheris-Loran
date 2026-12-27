#pragma once

#include <QQuickFramebufferObject>
#include <QAtomicPointer>
#include <QString>

// =============================================================================
// Aetheris 观澜 · Loran - 内嵌 mpv OpenGL 视频渲染表面 (MpvVideoItem)
// =============================================================================
// 职责：
// 1. 将 libmpv 的解码画面通过 OpenGL Render API 渲染到 Qt Quick 场景；
// 2. 与 MediaPlayerController 共享同一个 mpv handle，实现真正的内嵌播放；
// 3. 在 GUI 线程捕获 Wayland (wl_display) / X11 (Display*) 原生句柄并传入
//    mpv_render_context_create，使 Intel 核显 VA-API 等硬解路径可零拷贝工作；
// 4. 在软件渲染环境 (llvmpipe/offscreen 等) 自动回退至纯 OpenGL FBO 模式并上报。
// =============================================================================

class MpvVideoItem : public QQuickFramebufferObject
{
    Q_OBJECT
    Q_PROPERTY(bool playbackActive READ playbackActive WRITE setPlaybackActive NOTIFY playbackActiveChanged)
    Q_PROPERTY(bool hasVideoFrame READ hasVideoFrame NOTIFY videoFrameChanged)
    Q_PROPERTY(QString glRenderer READ glRenderer NOTIFY renderEnvironmentChanged)
    Q_PROPERTY(bool softwareRenderer READ isSoftwareRenderer NOTIFY renderEnvironmentChanged)

public:
    explicit MpvVideoItem(QQuickItem *parent = nullptr);
    ~MpvVideoItem() override;

    Renderer *createRenderer() const override;

    // 由 MediaPlayerController 注入/清理 mpv handle。必须在 GUI 线程调用。
    void setMpvHandle(void *handle);
    void *mpvHandle() const;

    // 当前 QML 页面实例 (同一时间只允许一个播放器画面)
    static MpvVideoItem *instance();

    // GUI 线程捕获的原生显示句柄（供渲染线程安全读取，避免跨线程访问 qApp）
    void *wlDisplay() const { return m_wlDisplay.loadAcquire(); }
    void *x11Display() const { return m_x11Display.loadAcquire(); }
    QString platformName() const { return m_platformName; }

    // 首帧渲染完成后由 renderer 异步回调
    Q_INVOKABLE void notifyFrameRendered();
    Q_INVOKABLE void reportRenderEnvironment(const QString &renderer, bool isSoftware);

    bool hasVideoFrame() const { return m_hasVideoFrame; }
    bool playbackActive() const { return m_playbackActive; }
    void setPlaybackActive(bool active);
    QString glRenderer() const { return m_glRenderer; }
    bool isSoftwareRenderer() const { return m_softwareRenderer; }

signals:
    void videoFrameChanged(bool available);
    void playbackActiveChanged();
    void renderEnvironmentChanged();

private:
    QAtomicPointer<void> m_mpvHandle;
    QAtomicPointer<void> m_wlDisplay;
    QAtomicPointer<void> m_x11Display;
    QString m_platformName;
    QString m_glRenderer;
    bool m_softwareRenderer = false;
    bool m_hasVideoFrame = false;
    bool m_playbackActive = false;
};
