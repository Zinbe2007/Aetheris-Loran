#include <QCursor>
#include <QDateTime>
#include <QEvent>
#include <QEnterEvent>
#include <QHoverEvent>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QWheelEvent>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickWindow>
#include <QSGRendererInterface>
#include <QImage>
#include <QFile>
#include <QProcess>
#include <QVariant>
#include <QTimer>
#include <QStandardPaths>
#include <QFontDatabase>
#include <QFont>
#include <QDir>
#include <QRegularExpression>
#include <QQmlEngine>
#include <QQmlComponent>
#include <QLockFile>
#include <QLocalServer>
#include <QLocalSocket>
#include <unistd.h>
#include <qqml.h>
#include <clocale>
#include <csignal>
#include <functional>
#include <memory>
#include "src/app_manager.h"
#include "src/gamepad_manager.h"
#include "src/input_mode_controller.h"
#include "src/system_service.h"
#include "src/system/system_admin_service.h"
#include "src/system/update_service.h"
#include "src/system_apps_bridge.h"
#include "src/system/system_info_client.h"
#include "src/input/fcitx5_input_engine.h"
#include "src/media/media_engine.h"
#include "src/media/music_player_controller.h"
#include "src/media/media_provider.h"
#include "src/media/system_media_orchestrator.h"
#include "src/media/builtin_media_providers.h"
#include "src/media/mpris_media_provider.h"
#include "src/media/mpv_video_item.h"
#include "src/web/spatial_focus_navigator.h"
#include "src/web/web_input_controller.h"
#include "src/web/web_scroll_controller.h"
#include "src/web/web_back_controller.h"
#include "src/web/web_site_rules.h"
#include "src/web/web_page_bridge.h"
#include "src/web/web_input_router.h"
#include "src/browser/browser_service.h"
#include "src/browser/browser_pointer_controller.h"
#include "src/terminal/terminal_bridge.h"
#include "src/webdav/webdav_service.h"
#include "src/licenses/license_registry.h"
#include "src/cli_test_runner.h"
#include "src/security/webengine_sandbox_guard.h"

#ifdef AETHERIS_HAVE_WEBENGINE
#include <QtWebEngineQuick/QtWebEngineQuick>
#endif

namespace {
// 会话管理器/终端在退出时通常发送 SIGTERM。Qt 默认不会把它转换为
// QCoreApplication::quit()，进程被直接终止时 aboutToQuit 不会执行，
// 媒体后端和 WebEngine 子进程可能残留。这里只做 async-signal-safe
// 的标志位写入，由主线程定时器转成正常退出。
volatile std::sig_atomic_t g_quitRequested = 0;
std::function<void()> g_requestGracefulShutdown;

void requestQuitFromSignal(int)
{
    g_quitRequested = 1;
}
} // namespace

// 键盘/鼠标真实活动检测：只用于底部控制器提示栏切换，绝不记录按键内容。
// 手柄/遥控器的输入走 evdev（GamepadManager），不会在这里被误判。
class HumanInputEventFilter : public QObject
{
public:
    explicit HumanInputEventFilter(GamepadManager *manager,
                                   BrowserPointerController *pointer = nullptr,
                                   InputModeController *inputMode = nullptr,
                                   QObject *parent = nullptr)
        : QObject(parent), m_manager(manager), m_pointer(pointer), m_inputMode(inputMode) {}

    void setPointerController(BrowserPointerController *pointer) { m_pointer = pointer; }
    void setInputModeController(InputModeController *inputMode) { m_inputMode = inputMode; }

    bool eventFilter(QObject *watched, QEvent *event) override
    {
        Q_UNUSED(watched)
        if (!m_manager)
            return false;
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        const bool fromRecentEvdev = (m_manager->lastEvdevActionMs() > 0)
            && (now - m_manager->lastEvdevActionMs() < 180);
        const bool evdevOwnsMedia = m_manager->evdevHandlesMediaKeys();
        switch (event->type()) {
        case QEvent::Enter: {
            // Focus/overlay transitions & external app exit generate synthetic Enter events
            // on Wayland/XWayland. Never treat them as physical mouse movement or wake the cursor.
            if (m_inputMode) {
                const auto *ee = static_cast<QEnterEvent *>(event);
                m_inputMode->notePointerEnter(ee->globalPosition().x(), ee->globalPosition().y());
            }
            break;
        }
        case QEvent::HoverEnter: {
            if (m_inputMode) {
                const QPoint pos = QCursor::pos();
                m_inputMode->notePointerEnter(pos.x(), pos.y());
            }
            break;
        }
        case QEvent::Show:
        case QEvent::WindowActivate: {
            if (m_inputMode)
                m_inputMode->ensureCursorHiddenIfNeeded();
            break;
        }
        case QEvent::ShortcutOverride:
        case QEvent::KeyPress: {
            auto *ke = static_cast<QKeyEvent *>(event);
            const int key = ke->key();
            const bool isMediaKey = (key == Qt::Key_VolumeUp
                || key == Qt::Key_VolumeDown
                || key == Qt::Key_VolumeMute
                || key == Qt::Key_MediaTogglePlayPause
                || key == Qt::Key_MediaPlay
                || key == Qt::Key_MediaPause);
            // 当纯 Rust evdev 守护进程已接管带媒体键的遥控器/手柄时，
            // 无条件屏蔽 QtWayland 的媒体键重复投递，彻底消除双路径时序竞态。
            if (evdevOwnsMedia && isMediaKey) {
                if (event->type() == QEvent::ShortcutOverride)
                    event->accept();
                return true;
            }
            if (fromRecentEvdev) {
                switch (key) {
                case Qt::Key_Up:
                case Qt::Key_Down:
                case Qt::Key_Left:
                case Qt::Key_Right:
                case Qt::Key_Return:
                case Qt::Key_Enter:
                case Qt::Key_Select:
                case Qt::Key_Back:
                case Qt::Key_Escape:
                case Qt::Key_Home:
                case Qt::Key_HomePage:
                case Qt::Key_Menu:
                    if (event->type() == QEvent::ShortcutOverride)
                        event->accept();
                    return true;
                default:
                    break;
                }
            }
            if (event->type() == QEvent::KeyPress) {
                if (m_inputMode)
                    m_inputMode->handleShellKeyboardActivity();
                m_manager->reportHumanInput(false);
            }
            break;
        }
        case QEvent::MouseMove: {
            const auto *me = static_cast<QMouseEvent *>(event);
            // Ignore Qt-synthesized pointer motion (e.g. touch/enter/reparent emulation).
            if (me->source() != Qt::MouseEventNotSynthesized)
                return false;
            if (m_pointer) {
                if (m_pointer->isSyntheticInputActive())
                    return false;
                const qint64 sinceSynthetic = (m_pointer->lastSyntheticMouseMs() > 0)
                    ? (now - m_pointer->lastSyntheticMouseMs())
                    : 999999;
                if (sinceSynthetic < 500)
                    return false;
                if (sinceSynthetic < 1200 && m_pointer->isNearSyntheticPosition(me->position(), 24.0))
                    return false;
            }
            const qreal gx = me->globalPosition().x();
            const qreal gy = me->globalPosition().y();
            if (m_inputMode && m_inputMode->shouldSuppressSyntheticMouseMove(gx, gy, now))
                return false;
            if (m_inputMode)
                m_inputMode->handleRealPointerMotion(gx, gy);
            // reportHumanInput() 内部 250ms 去抖 + 800ms 迟滞，避免指针移动造成底部指示栏闪烁。
            m_manager->reportHumanInput(true);
            break;
        }
        case QEvent::MouseButtonPress: {
            const auto *me = static_cast<QMouseEvent *>(event);
            if (me->source() != Qt::MouseEventNotSynthesized)
                return false;
            if (m_pointer && m_pointer->isSyntheticInputActive())
                return false;
            if (m_inputMode)
                m_inputMode->handleShellPointerActivity();
            m_manager->reportHumanInput(false);
            break;
        }
        case QEvent::Wheel: {
            const auto *we = static_cast<QWheelEvent *>(event);
            if (we->source() != Qt::MouseEventNotSynthesized)
                return false;
            if (m_pointer && m_pointer->isSyntheticInputActive())
                return false;
            if (m_inputMode)
                m_inputMode->handleShellPointerActivity();
            m_manager->reportHumanInput(false);
            break;
        }
        case QEvent::TouchBegin:
            if (m_pointer && m_pointer->isSyntheticInputActive())
                return false;
            if (m_inputMode)
                m_inputMode->handleShellPointerActivity();
            m_manager->reportHumanInput(false);
            break;
        default:
            break;
        }
        return false;
    }

private:
    GamepadManager *m_manager = nullptr;
    BrowserPointerController *m_pointer = nullptr;
    InputModeController *m_inputMode = nullptr;
};

// MiSans 是产品唯一正文字体。字体文件随 QML 资源打包，运行时注册到
// Qt 字体数据库，避免每个页面/每个 FontLoader 各自加载造成重复内存。
static bool installBundledFonts()
{
    const QStringList weights = {
        QStringLiteral("Regular"), QStringLiteral("Medium"),
        QStringLiteral("Demibold"), QStringLiteral("Bold")
    };
    bool installed = false;
    for (const QString &weight : weights) {
        const QString file = QStringLiteral("MiSans-%1.ttf").arg(weight);
        const QStringList candidates = {
            QStringLiteral(":/qt/qml/Aetheris/assets/fonts/") + file,
            QStringLiteral(":/Aetheris/assets/fonts/") + file,
            QStringLiteral(":/assets/fonts/") + file,
            QStringLiteral("assets/fonts/") + file
        };
        int fontId = -1;
        for (const QString &path : candidates) {
            fontId = QFontDatabase::addApplicationFont(path);
            if (fontId >= 0)
                break;
        }
        if (fontId < 0) {
            qWarning() << "[Fonts] failed to load MiSans weight:" << weight;
        } else {
            installed = true;
            qInfo() << "[Fonts] loaded MiSans" << weight
                    << QFontDatabase::applicationFontFamilies(fontId);
        }
    }
    if (installed && QFontDatabase::families().contains(QStringLiteral("MiSans"))) {
        QFont font(QStringLiteral("MiSans"));
        font.setPointSizeF(10.0);
        QGuiApplication::setFont(font);
        qInfo() << "[Fonts] application font set to MiSans";
    }
    const QString iconFile = QStringLiteral("MaterialIconsRound-Regular.otf");
    const QStringList iconCandidates = {
        QStringLiteral(":/qt/qml/Aetheris/assets/fonts/") + iconFile,
        QStringLiteral(":/Aetheris/assets/fonts/") + iconFile,
        QStringLiteral(":/assets/fonts/") + iconFile,
        QStringLiteral("assets/fonts/") + iconFile
    };
    for (const QString &path : iconCandidates) {
        if (QFontDatabase::addApplicationFont(path) >= 0) {
            qInfo() << "[Fonts] loaded Material Icons Round from" << path;
            break;
        }
    }
    return installed;
}

int main(int argc, char *argv[])
{
    // -------------------------------------------------------------------------
    // 轻量 IPC 快速通道：labwc 快捷键（F1 / Menu / W-m / W-h）与调试命令
    // 直接转发到运行中的单实例 socket，跳过 QtWebEngine 初始化实现毫秒级响应。
    // -------------------------------------------------------------------------
    {
        QStringList rawArgs;
        rawArgs.reserve(argc);
        for (int i = 1; i < argc; ++i)
            rawArgs.append(QString::fromLocal8Bit(argv[i]));
        const bool isFastIpc = rawArgs.contains(QStringLiteral("--toggle-system-menu"))
            || rawArgs.contains(QStringLiteral("--power-menu"))
            || rawArgs.contains(QStringLiteral("--toggle-task-switcher"))
            || rawArgs.contains(QStringLiteral("--open-task-switcher"))
            || rawArgs.contains(QStringLiteral("--volume-up"))
            || rawArgs.contains(QStringLiteral("--volume-down"))
            || rawArgs.contains(QStringLiteral("--toggle-mute"))
            || rawArgs.contains(QStringLiteral("--show-home"))
            || rawArgs.contains(QStringLiteral("--toggle-input-mode"))
            || rawArgs.contains(QStringLiteral("--set-input-mode"))
            || rawArgs.contains(QStringLiteral("--simulate-external-app"))
            || rawArgs.contains(QStringLiteral("--clear-external-app"));
        if (isFastIpc) {
            QString instanceKey;
            const bool wayland = qgetenv("XDG_SESSION_TYPE").toLower() == "wayland"
                || !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
            if (wayland)
                instanceKey = qEnvironmentVariable("WAYLAND_DISPLAY");
            if (instanceKey.isEmpty())
                instanceKey = qEnvironmentVariable("DISPLAY");
            if (instanceKey.isEmpty())
                instanceKey = QStringLiteral("headless");
            instanceKey.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9_.-]+")),
                                QStringLiteral("_"));
            QString runtimeDir = qEnvironmentVariable("XDG_RUNTIME_DIR");
            if (runtimeDir.isEmpty())
                runtimeDir = QStringLiteral("/tmp/aetheris-%1").arg(::getuid());
            const QString serverName = runtimeDir + QStringLiteral("/aetheris-shell-%1-%2.sock")
                .arg(::getuid()).arg(instanceKey);
            QCoreApplication ipcApp(argc, argv);
            QLocalSocket sock;
            sock.connectToServer(serverName);
            if (sock.waitForConnected(1500)) {
                sock.write(rawArgs.join(QLatin1Char('\n')).toUtf8());
                sock.waitForBytesWritten(500);
                sock.disconnectFromServer();
                return 0;
            }
            qWarning() << "[Aetheris IPC] 未能连接到运行中的 Shell:" << serverName;
            return 1;
        }
    }

    // Qt 6.12 起，当 stderr 不是终端（会话日志重定向、systemd journal、CI 管道）
    // 时 QML console.log/console.error 会被默认消息处理器静默丢弃，导致现场
    // 日志和自动化验收都看不到关键诊断。Shell 是长期运行的服务型应用，必须
    // 保证重定向后的日志仍然完整。仅在用户未显式覆盖时设置。
    if (!qEnvironmentVariableIsSet("QT_ASSUME_STDERR_HAS_CONSOLE"))
        qputenv("QT_ASSUME_STDERR_HAS_CONSOLE", "1");

#ifdef AETHERIS_HAVE_WEBENGINE
    // 必须在 QGuiApplication 之前初始化 Chromium 运行环境。
    // 安全默认：绝不设置 QTWEBENGINE_DISABLE_SANDBOX。
    // 若运行环境无法建立 Chromium 沙箱，必须明确失败；
    // 产品侧不提供无沙箱降级、自动绕过或静默回退。
    // 顺序：先拒绝环境变量绕过，再探测 namespace sandbox，最后才 initialize()。
    {
        const AetherisSecurity::SandboxEnvironmentCheck sandboxEnvironment =
            AetherisSecurity::checkSandboxEnvironment();
        if (!sandboxEnvironment.ok()) {
            for (const AetherisSecurity::SandboxViolation &violation
                 : sandboxEnvironment.violations) {
                qCritical("Security: %s", qPrintable(violation.detail));
            }
            qCritical("Security: Refusing to start with the QtWebEngine sandbox "
                      "disabled. Remove the environment variable/flag and retry.");
            return 1;
        }
    }
#ifdef __linux__
    {
        const AetherisSecurity::UserNamespaceProbeResult sandboxProbe =
            AetherisSecurity::probeUserNamespace();
        if (!sandboxProbe.available) {
            qCritical("Security: WebEngine sandbox unavailable (%s). "
                      "Refusing to start unsandboxed. Aetheris supports only the "
                      "user-namespace sandbox and will not fall back to setuid or "
                      "--no-sandbox.",
                      qPrintable(sandboxProbe.error));
            return 1;
        }
    }
#endif
    QtWebEngineQuick::initialize();
#endif

    QGuiApplication app(argc, argv);
    installBundledFonts();
    // 关闭主窗口后由统一退出路径停止本地音乐引擎并退出事件循环。
    app.setQuitOnLastWindowClosed(true);

    // -------------------------------------------------------------------------
    // 单实例：同一用户/同一显示会话只允许一个 Shell；第二实例转发 --view 后退出。
    // -------------------------------------------------------------------------
    // Wayland 会话优先使用 WAYLAND_DISPLAY：XWayland 可能仍设置 DISPLAY=:0，
    // 但那不是本会话的窗口身份，不能让它影响单实例键。
    QString instanceKey;
    const bool waylandSession = qgetenv("XDG_SESSION_TYPE").toLower() == "wayland"
        || !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (waylandSession)
        instanceKey = qEnvironmentVariable("WAYLAND_DISPLAY");
    if (instanceKey.isEmpty())
        instanceKey = qEnvironmentVariable("DISPLAY");
    if (instanceKey.isEmpty())
        instanceKey = QStringLiteral("headless");
    instanceKey.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9_.-]+")),
                        QStringLiteral("_"));
    QString runtimeDir = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation);
    if (runtimeDir.isEmpty())
        runtimeDir = QStringLiteral("/tmp/aetheris-%1").arg(::getuid());
    QDir().mkpath(runtimeDir);
    const QString lockPath = runtimeDir + QStringLiteral("/aetheris-shell-%1.lock").arg(instanceKey);
    const QString serverName = runtimeDir + QStringLiteral("/aetheris-shell-%1-%2.sock")
        .arg(::getuid()).arg(instanceKey);
    QLockFile instanceLock(lockPath);
    instanceLock.setStaleLockTime(5000);
    const bool allowMultiInstance = qEnvironmentVariableIsSet("AETHERIS_ALLOW_MULTI_INSTANCE");
    if (!allowMultiInstance && !instanceLock.tryLock(150)) {
        QLocalSocket socket;
        socket.connectToServer(serverName);
        if (socket.waitForConnected(2500)) {
            socket.write(app.arguments().join(QLatin1Char('\n')).toUtf8());
            socket.waitForBytesWritten(500);
            socket.disconnectFromServer();
        } else {
            qWarning() << "[Aetheris] 已有实例在运行，但激活通道暂不可用；本实例退出";
        }
        return 0;
    }

    // 将 SIGTERM/SIGINT 转为正常事件循环退出，保证 aboutToQuit 清理逻辑执行。
    std::signal(SIGTERM, requestQuitFromSignal);
    std::signal(SIGINT, requestQuitFromSignal);
    QTimer signalWatcher;
    signalWatcher.setInterval(200);
    QObject::connect(&signalWatcher, &QTimer::timeout, &app, [&app]() {
        if (!g_quitRequested)
            return;
        g_quitRequested = 0;
        if (g_requestGracefulShutdown)
            g_requestGracefulShutdown();
        else
            app.quit();
    });
    signalWatcher.start();

    // libmpv 要求 LC_NUMERIC 为 C locale，否则 mpv_create() 会直接返回空句柄。
    // Qt 初始化时会重新应用系统 locale，因此必须在 QGuiApplication 之后再次设置。
    std::setlocale(LC_NUMERIC, "C");

    // 内嵌 libmpv 渲染依赖 OpenGL 场景图，显式锁定 RHI 后端，避免不同桌面环境自动选择
    QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGLRhi);

    // 注册内嵌视频渲染表面，供播放器 QML 直接实例化
    qmlRegisterType<MpvVideoItem>("Aetheris.Media", 1, 0, "MpvVideoItem");

    // -------------------------------------------------------------------------
    // 大屏 WebView 运行时：输入映射 / 空间导航 / 滚动 / 返回 / 站点规则
    // 这些模块与 WebEngine 解耦，可在无图形环境下独立单元测试。
    // -------------------------------------------------------------------------
    qmlRegisterType<SpatialFocusNavigator>("Aetheris.Web", 1, 0, "SpatialFocusNavigator");
    qmlRegisterType<WebInputController>("Aetheris.Web", 1, 0, "WebInputController");
    qmlRegisterType<WebScrollController>("Aetheris.Web", 1, 0, "WebScrollController");
    qmlRegisterType<WebBackController>("Aetheris.Web", 1, 0, "WebBackController");
    qmlRegisterType<WebSiteRules>("Aetheris.Web", 1, 0, "WebSiteRules");
    qmlRegisterType<WebPageBridge>("Aetheris.Web", 1, 0, "WebPageBridge");
    qmlRegisterType<WebInputRouter>("Aetheris.Web", 1, 0, "WebInputRouter");

    // Aetheris Browser：C++ 后端统一管理标签页、历史、收藏、下载、设置与用户隔离。
    qmlRegisterType<BrowserPointerController>("Aetheris.Browser", 1, 0,
                                              "BrowserPointerController");
    qmlRegisterType<TerminalSession>("Aetheris.Terminal", 1, 0,
                                     "TerminalSession");
    // -------------------------------------------------------------------------
    // 生命周期约定（AETH-001）：
    //   所有 C++ context 服务必须先于 QQmlApplicationEngine 构造。
    //   C++ 局部对象按构造逆序析构，因此 engine 最后构造、最先析构，
    //   QML 对象树（含 MpvVideoItem 的 render context）会在任何服务对象
    //   析构之前完成销毁，避免 context property 悬空导致的 UAF。
    // -------------------------------------------------------------------------
    AppManager appManager;
    GamepadManager gamepadManager;
    InputModeController inputModeController(&appManager, &gamepadManager);
    // 观察键盘/鼠标活动；手柄与遥控器仍由 GamepadManager 的 evdev 通道负责。
    HumanInputEventFilter humanInputFilter(&gamepadManager, nullptr, &inputModeController);
    app.installEventFilter(&humanInputFilter);
    SystemService systemService;
    systemService.setInputDaemon(&gamepadManager);
    SystemInfoClient systemInfoClient;

    // 驱动管理器 / 软件源管理器：只读采集在 Shell，写操作需要独立的特权系统管理服务。
    SystemAdminService systemAdminService;

    // 本地更新转发桥：校验、轻量快照与受控 `pacman -U --needed` 事务全部位于 Rust 服务 aetheris-update。
    UpdateService updateService;

    // Aetheris Browser 后端：在 Shell 的 WebEngineProfile 之外维护独立的
    // 浏览器配置目录。
    BrowserService browserService;
    const QVariantMap browserUser = systemService.currentUser();
    browserService.setUserProfile(browserUser.value(QStringLiteral("id")).toString(),
                                  browserUser.value(QStringLiteral("name")).toString());

    BrowserPointerController browserPointerController;
    humanInputFilter.setPointerController(&browserPointerController);
    SystemAppsBridge systemAppsBridge;

    // 网页按键路由：安装为窗口事件过滤器，仅在 WebView 持有焦点时接管按键。
    WebInputRouter webInputRouter;

    // Fcitx 5 输入引擎：通过标准 D-Bus InputContext 协议服务大屏输入面板。
    Fcitx5InputEngine inputEngine;

    MediaEngine mediaEngine;

    // 用户切换：浏览器 profile / 媒体观看记录 / 收藏按用户隔离。
    auto applyActiveUser = [&systemService, &browserService, &mediaEngine]() {
        const QVariantMap user = systemService.currentUser();
        const QString id = user.value(QStringLiteral("id")).toString();
        browserService.setUserProfile(id, user.value(QStringLiteral("name")).toString());
        mediaEngine.setActiveUser(id);
    };
    QObject::connect(&systemService, &SystemService::currentUserChanged,
                     &app, applyActiveUser);
    applyActiveUser();

    // 0.10: local music engine only; online providers are optional external plugins.
    auto *musicPlayerController = new MusicPlayerController(&app);
    qInfo() << "[Aetheris] 本地音乐引擎已启用；在线音乐服务由独立插件提供";

    g_requestGracefulShutdown = [&app, musicPlayerController]() {
        musicPlayerController->stop();
        app.quit();
    };

    // -------------------------------------------------------------------------
    // 系统级媒体调度中心：音乐 / 影视 / 浏览器 / 第三方 MPRIS 统一注册。
    // Provider 先于调度中心构造，确保调度中心析构时仍可安全收敛 Provider。
    // -------------------------------------------------------------------------
    MusicMediaProvider musicMediaProvider(musicPlayerController);
    VideoMediaProvider videoMediaProvider(&mediaEngine);
    BrowserMediaProvider browserMediaProvider(&browserService);

    SystemMediaOrchestrator mediaOrchestrator;
    mediaOrchestrator.registerProvider(&musicMediaProvider);
    mediaOrchestrator.registerProvider(&videoMediaProvider);
    mediaOrchestrator.registerProvider(&browserMediaProvider);

    MprisMediaRegistry mprisMediaRegistry(&mediaOrchestrator);
    mprisMediaRegistry.start();

    WebDavService webDavService;
    LicenseRegistry licenseRegistry;

    // engine 最后构造：析构顺序与上面完全相反。
    QQmlApplicationEngine engine;

    // 注册核心应用生命周期、游戏手柄与底层系统服务至 QML 上下文
    engine.rootContext()->setContextProperty("NativeAppManager", &appManager);
    engine.rootContext()->setContextProperty("NativeGamepadManager", &gamepadManager);
    engine.rootContext()->setContextProperty("NativeInputModeController", &inputModeController);
    engine.rootContext()->setContextProperty("NativeSystemService", &systemService);
    engine.rootContext()->setContextProperty("NativeSystemInfo", &systemInfoClient);
    engine.rootContext()->setContextProperty("NativeSystemAdmin", &systemAdminService);
    engine.rootContext()->setContextProperty("NativeUpdateService", &updateService);
    engine.rootContext()->setContextProperty("NativeBrowserService", &browserService);
    engine.rootContext()->setContextProperty("NativeBrowserPointer", &browserPointerController);
    engine.rootContext()->setContextProperty("NativeSystemAppsBridge", &systemAppsBridge);
    engine.rootContext()->setContextProperty("NativeWebInputRouter", &webInputRouter);
    engine.rootContext()->setContextProperty("NativeInputEngine", &inputEngine);
    engine.rootContext()->setContextProperty("NativeMediaEngine", &mediaEngine);
    engine.rootContext()->setContextProperty("NativeMusicPlayer", musicPlayerController);
    engine.rootContext()->setContextProperty("NativeMediaOrchestrator", &mediaOrchestrator);
    engine.rootContext()->setContextProperty("NativeWebDav", &webDavService);
    engine.rootContext()->setContextProperty("NativeLicenses", &licenseRegistry);
    engine.rootContext()->setContextProperty("NativeTerminalAvailable", true);
    // 安装后的电视会话（session 脚本设置 AETHERIS_STANDALONE_SESSION=1）
    // 按启动参数初始化视图。
    engine.rootContext()->setContextProperty(
        "AetherisStandaloneSession",
        qEnvironmentVariable("AETHERIS_STANDALONE_SESSION") == QStringLiteral("1"));
#ifdef AETHERIS_VERSION
    engine.rootContext()->setContextProperty("AetherisVersion", QStringLiteral(AETHERIS_VERSION));
#else
    engine.rootContext()->setContextProperty("AetherisVersion", QStringLiteral("0.9.0alpha1"));
#endif
#ifdef AETHERIS_GIT_COMMIT
    engine.rootContext()->setContextProperty("AetherisGitCommit", QStringLiteral(AETHERIS_GIT_COMMIT));
#else
    engine.rootContext()->setContextProperty("AetherisGitCommit", QStringLiteral("unknown"));
#endif
#ifdef AETHERIS_BUILD_TIMESTAMP
    engine.rootContext()->setContextProperty("AetherisBuildTimestamp", QStringLiteral(AETHERIS_BUILD_TIMESTAMP));
#else
    engine.rootContext()->setContextProperty("AetherisBuildTimestamp", QStringLiteral("unknown"));
#endif

    // 支持命令行参数快速拉起系统软件或指定大屏页面 (--view <home|media|music|files|drawer|settings>)
    QString initialView = QStringLiteral("home");
    int viewArgIndex = app.arguments().indexOf(QStringLiteral("--view"));
    if (viewArgIndex == -1) viewArgIndex = app.arguments().indexOf(QStringLiteral("--open-view"));
    if (viewArgIndex != -1 && viewArgIndex + 1 < app.arguments().size()) {
        initialView = app.arguments().at(viewArgIndex + 1);
    }
    engine.rootContext()->setContextProperty("InitialView", initialView);
    engine.rootContext()->setContextProperty("OpenWebDavOnStart",
                                            app.arguments().contains(QStringLiteral("--open-webdav")));
    engine.rootContext()->setContextProperty("OpenNoticesOnStart",
                                            app.arguments().contains(QStringLiteral("--open-notices")));

    // 默认全屏大屏运行（同本地 session.sh 体验一致），仅在开发者传入 --windowed 时降级为常规窗口
    bool isWindowed = app.arguments().contains(QStringLiteral("--windowed"));
    bool isStandalone = !isWindowed;
    engine.rootContext()->setContextProperty("IsStandaloneSession", isStandalone);

    // 仅主程序注册了 Aetheris.Media 模块；纯 QML 预览环境会跳过内嵌视频表面
    engine.rootContext()->setContextProperty("NativeVideoSurfaceAvailable", true);

#ifndef AETHERIS_HAVE_MULTIMEDIA
    // 运行时仍可能通过系统包或 QML_IMPORT_PATH 提供 QtMultimedia；
    // 不要仅凭编译期未链接就关闭首页视频。用一次真实 import 探测。
    QQmlComponent videoProbe(&engine);
    videoProbe.setData("import QtQuick\nimport QtMultimedia\nItem {}", QUrl());
    const bool cinematicVideoAvailable = (videoProbe.status() == QQmlComponent::Ready);
    engine.rootContext()->setContextProperty("CinematicVideoAvailable", cinematicVideoAvailable);
#else
    engine.rootContext()->setContextProperty("CinematicVideoAvailable", true);
#endif

#ifdef AETHERIS_HAVE_WEBENGINE
    engine.rootContext()->setContextProperty("WebRuntimeAvailable", true);
#else
    engine.rootContext()->setContextProperty("WebRuntimeAvailable", false);
#endif

    // 内置浏览器启动地址（--web-url 用于自动化测试与深度链接）
    QString initialWebUrl = QStringLiteral("https://www.bing.com");
    const int webUrlIndex = app.arguments().indexOf(QStringLiteral("--web-url"));
    if (webUrlIndex != -1 && webUrlIndex + 1 < app.arguments().size())
        initialWebUrl = app.arguments().at(webUrlIndex + 1);
    engine.rootContext()->setContextProperty("InitialWebUrl", initialWebUrl);

    // 内置浏览器启动地址（--browser-url 用于自动化验收与深链接）
    QString initialBrowserUrl;
    const int browserUrlIndex = app.arguments().indexOf(QStringLiteral("--browser-url"));
    if (browserUrlIndex != -1 && browserUrlIndex + 1 < app.arguments().size())
        initialBrowserUrl = app.arguments().at(browserUrlIndex + 1);
    engine.rootContext()->setContextProperty("InitialBrowserUrl", initialBrowserUrl);
    engine.rootContext()->setContextProperty(
        "InitialBrowserPrivate", app.arguments().contains(QStringLiteral("--browser-private")));

    // 天气服务：默认不显示天气；只有显式配置坐标时才请求真实数据。
    engine.rootContext()->setContextProperty(
        "WeatherLatitude", qEnvironmentVariable("AETHERIS_WEATHER_LAT"));
    engine.rootContext()->setContextProperty(
        "WeatherLongitude", qEnvironmentVariable("AETHERIS_WEATHER_LON"));
    engine.rootContext()->setContextProperty(
        "WeatherLocationName", qEnvironmentVariable("AETHERIS_WEATHER_LOCATION"));

    // 浏览器使用 QML WebEngineProfile（可独立指定 storageName / Cookie / 缓存），
    // 因此脚本不再依赖 QWebEngineProfile::scripts()，而由 WebViewPage 在页面加载
    // 成功后按顺序注入 QWebChannel 客户端与受控代理。脚本内容只来自 qrc，不接受
    // 任何网页输入。
    auto readTextResource = [](const QString &path) {
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly))
            return QString();
        return QString::fromUtf8(file.readAll());
    };
    engine.rootContext()->setContextProperty(
        "BrowserChannelScriptSource", readTextResource(QStringLiteral(":/qtwebchannel/qwebchannel.js")));
    engine.rootContext()->setContextProperty(
        "BrowserAgentScriptSource",
        readTextResource(QStringLiteral(":/Aetheris/resources/web/aetheris_agent.js")));

    // 焦点轨迹调试：AETHERIS_FOCUS_TRACE=1 时由 FocusManager 周期输出
    // [FOCUS-TRACE] 行，供真实 X11 输入测试解析。
    const QByteArray focusTraceEnv = qgetenv("AETHERIS_FOCUS_TRACE").trimmed().toLower();
    engine.rootContext()->setContextProperty(
        "FocusTraceEnabled",
        focusTraceEnv == "1" || focusTraceEnv == "true" || focusTraceEnv == "yes");

    // 类 macOS 冷启动入场淡入：仅在会话首次冷启动时由 aetheris-wayland-session
    // 传入 AETHERIS_COLD_BOOT_REVEAL=1，Shell 首帧提交后通知 Plymouth 退场并淡入。
    const bool coldBootReveal = (qEnvironmentVariable("AETHERIS_COLD_BOOT_REVEAL") == QStringLiteral("1"));
    engine.rootContext()->setContextProperty("ColdBootRevealEnabled", coldBootReveal);

    const QUrl url(QStringLiteral("qrc:/Aetheris/Main.qml"));
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreated,
                     &app, [url, coldBootReveal](QObject *obj, const QUrl &objUrl) {
        if (!obj && url == objUrl) {
            QCoreApplication::exit(-1);
            return;
        }
        QQuickWindow *win = qobject_cast<QQuickWindow *>(obj);
        if (!win)
            return;
        auto firstFrameDone = std::make_shared<bool>(false);
        QObject::connect(win, &QQuickWindow::frameSwapped, win,
                         [win, firstFrameDone, coldBootReveal]() {
            if (*firstFrameDone)
                return;
            *firstFrameDone = true;
            if (QFile::exists(QStringLiteral("/usr/bin/plymouth"))) {
                QProcess::startDetached(
                    QStringLiteral("/usr/bin/plymouth"),
                    {QStringLiteral("quit"), QStringLiteral("--retain-splash")});
            }
            if (coldBootReveal) {
                QMetaObject::invokeMethod(win, "startColdBootReveal", Qt::QueuedConnection);
            }
        });
    }, Qt::QueuedConnection);
    engine.load(url);
    inputModeController.startMonitoring();

    // 单实例激活通道：接收第二实例的 --view / --browser-url 并转到已有窗口。
    QLocalServer instanceServer;
    QLocalServer::removeServer(serverName);
    if (!allowMultiInstance && instanceServer.listen(serverName)) {
        // 第二实例可能写入后立即断开。只在 readyRead 里读取会与 disconnected
        // 产生竞态（数据已经在缓冲区里但不再触发 readyRead），在部分 Qt/内核
        // 组合下表现为“第二实例成功退出、第一实例毫无反应”。两条路径都尝试
        // 读取，readAll 保证数据只处理一次。
        auto handleActivation = [&engine, &inputModeController, &gamepadManager](QLocalSocket *client) {
            if (!client || !client->bytesAvailable())
                return;
            const QStringList forwarded = QString::fromUtf8(client->readAll())
                .split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            if (forwarded.isEmpty())
                return;

            QObject *root = engine.rootObjects().value(0);
            if (!root) return;

            if (forwarded.contains(QStringLiteral("--volume-up"))
                || forwarded.contains(QStringLiteral("--volume-down"))
                || forwarded.contains(QStringLiteral("--toggle-mute"))) {
                // 若带媒体键的遥控器/手柄刚刚通过纯 Rust evdev 通道触发了音量键，
                // 丢弃 labwc 同步转发的重复 IPC 事件，避免双倍步进或静音抖动。
                const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
                const bool fromRecentEvdev = gamepadManager.evdevHandlesMediaKeys()
                    && gamepadManager.lastEvdevActionMs() > 0
                    && (nowMs - gamepadManager.lastEvdevActionMs() < 180);
                if (fromRecentEvdev)
                    return;
                if (forwarded.contains(QStringLiteral("--toggle-mute"))) {
                    QMetaObject::invokeMethod(root, "toggleMuteFromExternal");
                } else {
                    const int delta = forwarded.contains(QStringLiteral("--volume-up")) ? 5 : -5;
                    QMetaObject::invokeMethod(root, "adjustVolumeFromExternal",
                                              Q_ARG(QVariant, QVariant(delta)));
                }
                return;
            }

            if (forwarded.contains(QStringLiteral("--power-menu"))) {
                QMetaObject::invokeMethod(root, "showPowerDialog");
                return;
            }
            if (forwarded.contains(QStringLiteral("--toggle-system-menu"))) {
                QMetaObject::invokeMethod(root, "toggleTaskSwitcherFromExternal");
                return;
            }
            if (forwarded.contains(QStringLiteral("--toggle-task-switcher"))) {
                QMetaObject::invokeMethod(root, "toggleTaskSwitcherFromExternal");
                return;
            }
            if (forwarded.contains(QStringLiteral("--open-task-switcher"))) {
                QMetaObject::invokeMethod(root, "showTaskSwitcher");
                return;
            }
            if (forwarded.contains(QStringLiteral("--show-home"))) {
                inputModeController.returnToShell();
                QMetaObject::invokeMethod(root, "showHome",
                                          Q_ARG(QVariant, QVariant(QVariantMap())));
                return;
            }
            if (forwarded.contains(QStringLiteral("--toggle-input-mode"))) {
                inputModeController.toggleCurrentAppInputMode();
                return;
            }
            const int setModeIdx = forwarded.indexOf(QStringLiteral("--set-input-mode"));
            if (setModeIdx != -1 && setModeIdx + 2 < forwarded.size()) {
                inputModeController.setAppInputMode(forwarded.at(setModeIdx + 1),
                                                    forwarded.at(setModeIdx + 2),
                                                    true);
                return;
            }
            const int simAppIdx = forwarded.indexOf(QStringLiteral("--simulate-external-app"));
            if (simAppIdx != -1 && simAppIdx + 1 < forwarded.size()) {
                const QString simTitle = (simAppIdx + 2 < forwarded.size())
                    ? forwarded.at(simAppIdx + 2)
                    : QString();
                inputModeController.simulateExternalApp(forwarded.at(simAppIdx + 1), simTitle);
                return;
            }
            if (forwarded.contains(QStringLiteral("--clear-external-app"))) {
                inputModeController.returnToShell();
                return;
            }

            QString view;
            QString browserUrl;
            for (int i = 0; i < forwarded.size(); ++i) {
                if ((forwarded.at(i) == QStringLiteral("--view")
                     || forwarded.at(i) == QStringLiteral("--open-view"))
                        && i + 1 < forwarded.size())
                    view = forwarded.at(i + 1);
                if (forwarded.at(i) == QStringLiteral("--browser-url")
                        && i + 1 < forwarded.size())
                    browserUrl = forwarded.at(i + 1);
            }
            if (!browserUrl.isEmpty()) {
                QMetaObject::invokeMethod(root, "openBrowser",
                                          Q_ARG(QVariant, QVariant(browserUrl)));
                return;
            }
            if (view.isEmpty())
                view = QStringLiteral("home");
            QVariantMap params;
            QVariantMap options;
            if (!QMetaObject::invokeMethod(root, "navigateToView",
                                           Q_ARG(QVariant, QVariant(view)),
                                           Q_ARG(QVariant, QVariant(params)),
                                           Q_ARG(QVariant, QVariant(options)))) {
                if (view == QStringLiteral("settings"))
                    QMetaObject::invokeMethod(root, "showSettings");
                else
                    QMetaObject::invokeMethod(root, "showHome");
            }
        };

        QObject::connect(&instanceServer, &QLocalServer::newConnection, &app, [&]() {
            while (instanceServer.hasPendingConnections()) {
                QLocalSocket *client = instanceServer.nextPendingConnection();
                QObject::connect(client, &QLocalSocket::readyRead, client,
                                 [handleActivation, client]() { handleActivation(client); });
                QObject::connect(client, &QLocalSocket::disconnected, client,
                                 [handleActivation, client]() {
                    handleActivation(client);
                    client->deleteLater();
                });
                // 连接建立时数据可能已经到达；主动处理一次，避免依赖 signal 时序。
                handleActivation(client);
            }
        });
        qInfo() << "[Aetheris] 单实例锁与激活通道就绪:" << serverName;
    }

    // 自动化验收与测试执行器（支持 --simulate-gamepad, --test-*, --screenshot-*）
    CliTestRunner::setupIfRequested(app, engine, gamepadManager, mediaEngine);

    return app.exec();
}
