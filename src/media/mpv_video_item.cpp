#include "mpv_video_item.h"
#include "media_player_controller.h"
#include "mpv_backend.h"

#include <QGuiApplication>
#include <QtGui/qguiapplication_platform.h>
#include <QOpenGLContext>
#include <QOpenGLFramebufferObject>
#include <QOpenGLFunctions>
#include <QMetaObject>
#include <QPointer>
#include <QDebug>
#include <cstring>

// =============================================================================
// libmpv render API 的最小 ABI 声明
// -----------------------------------------------------------------------------
// 运行环境只保证 libmpv.so.2 存在，不依赖 libmpv-dev 头文件。
// 这里显式声明 mpv render API 的稳定 ABI 类型与符号，运行时动态解析。
// =============================================================================
namespace {

typedef struct mpv_render_context mpv_render_context;

struct mpv_render_param {
    int type;
    void *data;
};

enum {
    MPV_RENDER_PARAM_INVALID = 0,
    MPV_RENDER_PARAM_API_TYPE = 1,
    MPV_RENDER_PARAM_OPENGL_INIT_PARAMS = 2,
    MPV_RENDER_PARAM_OPENGL_FBO = 3,
    MPV_RENDER_PARAM_FLIP_Y = 4,
    MPV_RENDER_PARAM_X11_DISPLAY = 8,
    MPV_RENDER_PARAM_WL_DISPLAY = 9,
    MPV_RENDER_PARAM_ADVANCED_CONTROL = 10
};

struct mpv_opengl_init_params {
    void *(*get_proc_address)(void *ctx, const char *name);
    void *get_proc_address_ctx;
};

struct mpv_opengl_fbo {
    int fbo;
    int width;
    int height;
    int internal_format;
};

typedef int (*FnRenderContextCreate)(mpv_render_context **res, void *mpv,
                                     mpv_render_param *params);
typedef void (*FnRenderContextSetUpdateCallback)(mpv_render_context *ctx,
                                                 void (*callback)(void *), void *callback_ctx);
typedef uint64_t (*FnRenderContextUpdate)(mpv_render_context *ctx);
typedef int (*FnRenderContextRender)(mpv_render_context *ctx, mpv_render_param *params);
typedef void (*FnRenderContextReportSwap)(mpv_render_context *ctx);
typedef void (*FnRenderContextFree)(mpv_render_context *ctx);

struct MpvRenderApi {
    FnRenderContextCreate create = nullptr;
    FnRenderContextSetUpdateCallback setUpdateCallback = nullptr;
    FnRenderContextUpdate update = nullptr;
    FnRenderContextRender render = nullptr;
    FnRenderContextReportSwap reportSwap = nullptr;
    FnRenderContextFree free = nullptr;

    MpvRenderApi()
    {
        if (!MpvBackend::instance().isLoaded())
            return;

        create = reinterpret_cast<FnRenderContextCreate>(MpvBackend::instance().resolve("mpv_render_context_create"));
        setUpdateCallback = reinterpret_cast<FnRenderContextSetUpdateCallback>(MpvBackend::instance().resolve("mpv_render_context_set_update_callback"));
        update = reinterpret_cast<FnRenderContextUpdate>(MpvBackend::instance().resolve("mpv_render_context_update"));
        render = reinterpret_cast<FnRenderContextRender>(MpvBackend::instance().resolve("mpv_render_context_render"));
        reportSwap = reinterpret_cast<FnRenderContextReportSwap>(MpvBackend::instance().resolve("mpv_render_context_report_swap"));
        free = reinterpret_cast<FnRenderContextFree>(MpvBackend::instance().resolve("mpv_render_context_free"));
    }

    bool isReady() const
    {
        return create && setUpdateCallback && update && render && reportSwap && free;
    }
};

MpvRenderApi &renderApi()
{
    static MpvRenderApi api;
    return api;
}

void *glProcAddress(void *, const char *name)
{
    QOpenGLContext *context = QOpenGLContext::currentContext();
    if (!context)
        return nullptr;
    return reinterpret_cast<void *>(context->getProcAddress(name));
}

bool isSoftwareGlString(const QString &renderer, const QString &vendor)
{
    const QString combined = (renderer + QLatin1Char(' ') + vendor).toLower();
    return combined.contains(QStringLiteral("llvmpipe"))
        || combined.contains(QStringLiteral("softpipe"))
        || combined.contains(QStringLiteral("swrast"))
        || combined.contains(QStringLiteral("swiftshader"))
        || combined.contains(QStringLiteral("mesa offscreen"))
        || combined.contains(QStringLiteral("gdi generic"));
}

struct UpdateContext {
    QPointer<MpvVideoItem> item;
};

void onMpvRenderUpdate(void *callbackContext)
{
    auto *context = static_cast<UpdateContext *>(callbackContext);
    if (!context || !context->item)
        return;

    MpvVideoItem *item = context->item.data();
    QMetaObject::invokeMethod(item, "update", Qt::QueuedConnection);
}

} // namespace

// =============================================================================
// MpvVideoItem
// =============================================================================
static MpvVideoItem *g_videoItem = nullptr;
class MpvVideoRenderer;

MpvVideoItem::MpvVideoItem(QQuickItem *parent)
    : QQuickFramebufferObject(parent)
{
    setFlag(ItemHasContents, true);
    setTextureFollowsItemSize(true);
    setMirrorVertically(false);

    g_videoItem = this;

    // 在 GUI 线程安全捕获平台与原生显示句柄，供渲染线程传递至 libmpv。
    m_platformName = QGuiApplication::platformName();
#if QT_CONFIG(wayland)
    if (auto *wl = qApp->nativeInterface<QNativeInterface::QWaylandApplication>()) {
        m_wlDisplay.storeRelease(wl->display());
    }
#endif
#if QT_CONFIG(xcb)
    if (auto *x11 = qApp->nativeInterface<QNativeInterface::QX11Application>()) {
        m_x11Display.storeRelease(x11->display());
    }
#endif

    // MediaPlayerController 先于 QML 引擎创建，此处直接接管它的 mpv handle。
    if (MediaPlayerController *player = MediaPlayerController::activeInstance()) {
        setMpvHandle(player->nativeMpvHandle());
    }
}

MpvVideoItem::~MpvVideoItem()
{
    if (g_videoItem == this)
        g_videoItem = nullptr;
}

MpvVideoItem *MpvVideoItem::instance()
{
    return g_videoItem;
}

void MpvVideoItem::setMpvHandle(void *handle)
{
    m_mpvHandle.storeRelease(handle);
    update();
}

void *MpvVideoItem::mpvHandle() const
{
    return m_mpvHandle.loadAcquire();
}

void MpvVideoItem::notifyFrameRendered()
{
    if (!m_hasVideoFrame) {
        m_hasVideoFrame = true;
        emit videoFrameChanged(true);
    }
}

void MpvVideoItem::reportRenderEnvironment(const QString &renderer, bool isSoftware)
{
    if (m_glRenderer != renderer || m_softwareRenderer != isSoftware) {
        m_glRenderer = renderer;
        m_softwareRenderer = isSoftware;
        emit renderEnvironmentChanged();
    }
    if (MediaPlayerController *player = MediaPlayerController::activeInstance()) {
        player->notifyRenderEnvironment(renderer, isSoftware);
    }
}

void MpvVideoItem::setPlaybackActive(bool active)
{
    if (m_playbackActive == active)
        return;

    m_playbackActive = active;
    if (!active && m_hasVideoFrame) {
        m_hasVideoFrame = false;
        emit videoFrameChanged(false);
    }
    update();
    emit playbackActiveChanged();
}

// =============================================================================
// MpvVideoRenderer
// =============================================================================
class MpvVideoRenderer : public QQuickFramebufferObject::Renderer
{
public:
    explicit MpvVideoRenderer(MpvVideoItem *item)
        : m_item(item)
    {
    }

    ~MpvVideoRenderer() override
    {
        releaseContext();
        delete m_updateContext;
        m_updateContext = nullptr;
        if (qEnvironmentVariableIsSet("AETHERIS_SHUTDOWN_TRACE"))
            qInfo() << "[ShutdownTrace] MpvVideoRenderer destroyed, render context released";
    }

    QOpenGLFramebufferObject *createFramebufferObject(const QSize &size) override
    {
        QOpenGLFramebufferObjectFormat format;
        format.setAttachment(QOpenGLFramebufferObject::NoAttachment);
        format.setInternalTextureFormat(GL_RGB8);
        return new QOpenGLFramebufferObject(size, format);
    }

    void synchronize(QQuickFramebufferObject *item) override
    {
        auto *videoItem = qobject_cast<MpvVideoItem *>(item);
        if (!videoItem)
            return;

        m_item = videoItem;
        m_wlDisplay = videoItem->wlDisplay();
        m_x11Display = videoItem->x11Display();
        m_platformName = videoItem->platformName();

        if (!videoItem->playbackActive())
            m_notifiedFirstFrame = false;

        void *handle = videoItem->mpvHandle();
        if (handle != m_handle) {
            releaseContext();
            m_handle = handle;
            createContext();
        }
    }

    void render() override
    {
        QOpenGLFramebufferObject *fbo = framebufferObject();
        QOpenGLContext *glContext = QOpenGLContext::currentContext();
        if (!fbo || !glContext)
            return;

        QOpenGLFunctions *gl = glContext->functions();
        gl->glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        gl->glClear(GL_COLOR_BUFFER_BIT);

        if (!m_renderContext || !m_api || !m_api->isReady())
            return;

        m_api->update(m_renderContext);

        mpv_opengl_fbo target;
        target.fbo = static_cast<int>(fbo->handle());
        target.width = fbo->width();
        target.height = fbo->height();
        target.internal_format = 0;

        int flipY = 0;
        mpv_render_param params[3];
        params[0].type = MPV_RENDER_PARAM_OPENGL_FBO;
        params[0].data = &target;
        params[1].type = MPV_RENDER_PARAM_FLIP_Y;
        params[1].data = &flipY;
        params[2].type = MPV_RENDER_PARAM_INVALID;
        params[2].data = nullptr;

        int result = m_api->render(m_renderContext, params);
        if (result < 0) {
            if (!m_loggedRenderError) {
                m_loggedRenderError = true;
                qWarning() << "[MpvVideoItem] mpv_render_context_render 失败:" << result
                           << "fbo=" << target.fbo << target.width << target.height;
            }
        } else {
            m_loggedRenderError = false;
            m_api->reportSwap(m_renderContext);

            if (!m_notifiedFirstFrame && m_item && m_item->playbackActive()) {
                m_notifiedFirstFrame = true;
                QMetaObject::invokeMethod(m_item, "notifyFrameRendered", Qt::QueuedConnection);
            }
        }
    }

private:
    int tryCreateRenderContext(bool withNativeDisplay, const char **usedInteropOut)
    {
        mpv_opengl_init_params initParams;
        initParams.get_proc_address = &glProcAddress;
        initParams.get_proc_address_ctx = nullptr;

        int advancedControl = 0;
        const char *apiType = "opengl";

        mpv_render_param params[6];
        int count = 0;
        params[count++] = { MPV_RENDER_PARAM_API_TYPE, const_cast<char *>(apiType) };
        params[count++] = { MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &initParams };
        params[count++] = { MPV_RENDER_PARAM_ADVANCED_CONTROL, &advancedControl };

        const char *interop = "opengl-fbo";
        if (withNativeDisplay) {
            if (m_wlDisplay) {
                params[count++] = { MPV_RENDER_PARAM_WL_DISPLAY, m_wlDisplay };
                interop = "wayland-egl";
            } else if (m_x11Display) {
                params[count++] = { MPV_RENDER_PARAM_X11_DISPLAY, m_x11Display };
                interop = "x11";
            }
        }
        params[count++] = { MPV_RENDER_PARAM_INVALID, nullptr };

        if (usedInteropOut)
            *usedInteropOut = interop;
        return m_api->create(&m_renderContext, m_handle, params);
    }

    void createContext()
    {
        if (!m_handle)
            return;

        m_api = &renderApi();
        if (!m_api->isReady()) {
            qWarning() << "[MpvVideoItem] libmpv render API 不可用，无法创建视频渲染上下文";
            return;
        }

        QString rendererStr;
        QString vendorStr;
        if (QOpenGLContext *glCtx = QOpenGLContext::currentContext()) {
            QOpenGLFunctions *gl = glCtx->functions();
            if (const GLubyte *r = gl->glGetString(GL_RENDERER))
                rendererStr = QString::fromUtf8(reinterpret_cast<const char *>(r));
            if (const GLubyte *v = gl->glGetString(GL_VENDOR))
                vendorStr = QString::fromUtf8(reinterpret_cast<const char *>(v));
        }

        const bool forceSoftwareEnv = qEnvironmentVariable("LIBGL_ALWAYS_SOFTWARE") == QStringLiteral("1");
        const bool isOffscreen = (m_platformName == QStringLiteral("offscreen"));
        const bool isSoftware = isOffscreen || forceSoftwareEnv || isSoftwareGlString(rendererStr, vendorStr);

        if (m_item) {
            QMetaObject::invokeMethod(m_item, "reportRenderEnvironment", Qt::QueuedConnection,
                                      Q_ARG(QString, rendererStr),
                                      Q_ARG(bool, isSoftware));
        }

        const char *usedInterop = "opengl-fbo";
        const bool attemptNativeDisplay = !isSoftware && (m_wlDisplay != nullptr || m_x11Display != nullptr);
        int result = tryCreateRenderContext(attemptNativeDisplay, &usedInterop);

        // 若携带 Wayland/X11 原生句柄创建失败，自动回退到纯 OpenGL FBO 上下文避免黑屏崩溃
        if ((result < 0 || !m_renderContext) && attemptNativeDisplay) {
            qWarning() << "[MpvVideoItem] 原生显示句柄互操作创建失败 (" << usedInterop
                       << ", code=" << result << ")，自动回退至纯 OpenGL FBO 模式";
            m_renderContext = nullptr;
            result = tryCreateRenderContext(false, &usedInterop);
        }

        if (result < 0 || !m_renderContext) {
            qWarning() << "[MpvVideoItem] mpv_render_context_create 失败:" << result;
            m_renderContext = nullptr;
            return;
        }

        delete m_updateContext;
        m_updateContext = new UpdateContext;
        m_updateContext->item = m_item;
        m_api->setUpdateCallback(m_renderContext, &onMpvRenderUpdate, m_updateContext);
        qInfo() << "[MpvVideoItem] mpv OpenGL 视频渲染上下文创建成功"
                << "interop=" << usedInterop
                << "glRenderer=" << rendererStr
                << "software=" << isSoftware;
    }

    void releaseContext()
    {
        if (m_renderContext && m_api) {
            m_api->setUpdateCallback(m_renderContext, nullptr, nullptr);
            m_api->free(m_renderContext);
        }
        m_renderContext = nullptr;
        m_notifiedFirstFrame = false;
    }

    QPointer<MpvVideoItem> m_item;
    void *m_handle = nullptr;
    void *m_wlDisplay = nullptr;
    void *m_x11Display = nullptr;
    QString m_platformName;
    mpv_render_context *m_renderContext = nullptr;
    MpvRenderApi *m_api = nullptr;
    UpdateContext *m_updateContext = nullptr;
    bool m_notifiedFirstFrame = false;
    bool m_loggedRenderError = false;
};

QQuickFramebufferObject::Renderer *MpvVideoItem::createRenderer() const
{
    return new MpvVideoRenderer(const_cast<MpvVideoItem *>(this));
}
