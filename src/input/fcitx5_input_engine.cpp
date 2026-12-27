#include "fcitx5_input_engine.h"
#include "fcitx5_dbus_types.h"

#include <QDBusArgument>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusReply>
#include <QDateTime>
#include <QDebug>
#include <QElapsedTimer>
#include <QFile>
#include <QMetaType>
#include <QProcess>
#include <QProcessEnvironment>
#include <QStandardPaths>
#include <QTimer>
#include <QVariantMap>
#include <algorithm>

void registerFcitxInputDBusTypes()
{
    static bool registered = false;
    if (registered)
        return;
    registered = true;
    qDBusRegisterMetaType<FcitxStringPair>();
    qDBusRegisterMetaType<QList<FcitxStringPair>>();
    qDBusRegisterMetaType<FcitxFormattedText>();
    qDBusRegisterMetaType<QList<FcitxFormattedText>>();
    qDBusRegisterMetaType<FcitxCandidate>();
    qDBusRegisterMetaType<QList<FcitxCandidate>>();
}

namespace {
bool inputDebugEnabled()
{
    static const bool enabled = qEnvironmentVariableIsSet("AETHERIS_INPUT_DEBUG");
    return enabled;
}

constexpr auto kFcitxService = "org.fcitx.Fcitx5";
constexpr auto kInputMethodPath = "/org/freedesktop/portal/inputmethod";
constexpr auto kInputMethodInterface = "org.fcitx.Fcitx.InputMethod1";
constexpr auto kInputContextInterface = "org.fcitx.Fcitx.InputContext1";
constexpr auto kControllerPath = "/controller";
constexpr auto kControllerInterface = "org.fcitx.Fcitx.Controller1";

// Fcitx 5 CapabilityFlag:
// Preedit | FormattedPreedit | ClientSideInputPanel
constexpr qulonglong kCapabilityPreedit = (1ull << 1);
constexpr qulonglong kCapabilityFormattedPreedit = (1ull << 4);
constexpr qulonglong kCapabilityClientSideInputPanel = (1ull << 39);
constexpr qulonglong kClientCapabilities =
    kCapabilityPreedit | kCapabilityFormattedPreedit | kCapabilityClientSideInputPanel;

QString dbusErrorText(const QDBusMessage &reply)
{
    return reply.errorName() + QStringLiteral(": ") + reply.errorMessage();
}
} // namespace

Fcitx5InputEngine::Fcitx5InputEngine(QObject *parent)
    : QObject(parent)
    , m_bus(QDBusConnection::sessionBus())
{
    registerFcitxInputDBusTypes();
    m_watcher = new QDBusServiceWatcher(
        QString::fromLatin1(kFcitxService), m_bus,
        QDBusServiceWatcher::WatchForRegistration | QDBusServiceWatcher::WatchForUnregistration,
        this);

    connect(m_watcher, &QDBusServiceWatcher::serviceRegistered,
            this, &Fcitx5InputEngine::onServiceRegistered);
    connect(m_watcher, &QDBusServiceWatcher::serviceUnregistered,
            this, &Fcitx5InputEngine::onServiceUnregistered);

    m_startTimer = new QTimer(this);
    m_startTimer->setInterval(150);
    connect(m_startTimer, &QTimer::timeout, this, [this]() {
        ++m_startAttempts;
        refreshAvailability();
        if (m_available || m_startAttempts >= 26) {
            m_startTimer->stop();
            if (!m_available) {
                setStarting(false);
                setLastError(QStringLiteral(
                    "Fcitx 5 启动超时。请确认已安装 fcitx5 与 fcitx5-chinese-addons，"
                    "并在 Aetheris 会话中启动 fcitx5。"));
            }
        }
    });
}

Fcitx5InputEngine::~Fcitx5InputEngine()
{
    destroyInputContext();
}

void Fcitx5InputEngine::initialize()
{
    if (m_initialized)
        return;
    m_initialized = true;

    qInfo() << "[AetherisInput] 初始化 Fcitx 5 输入引擎客户端";
    refreshAvailability();
    if (!m_available)
        startEngineIfNeeded();
}

void Fcitx5InputEngine::refreshAvailability()
{
    if (!m_bus.isConnected()) {
        setAvailable(false);
        setStatusDetailInternal(QStringLiteral("当前进程无法连接会话 D-Bus。"));
        return;
    }

    QDBusConnectionInterface *iface = m_bus.interface();
    QDBusReply<bool> registered = iface ? iface->isServiceRegistered(QString::fromLatin1(kFcitxService))
                                        : QDBusReply<bool>();
    const bool available = registered.isValid() && registered.value();

    if (available && !m_available) {
        setAvailable(true);
        setStarting(false);
        m_lastError.clear();
        m_startTimer->stop();
        qInfo() << "[AetherisInput] Fcitx 5 服务已就绪:" << kFcitxService;
        checkClientSideUiSupport();
        // 不主动解析 AvailableInputMethods（737 个键盘条目对首屏无价值）。
        // 拼音是否可用由 CurrentIM 与 SetCurrentIM 的实际返回决定。
        m_chineseAvailable = true;
        if (m_sessionActive)
            ensureInputContext();
        emit statusChanged();
    } else if (!available && m_available) {
        setAvailable(false);
        setLastError(QStringLiteral("Fcitx 5 服务已停止，输入面板降级为英文/数字直输。"));
    }
}

void Fcitx5InputEngine::setAvailable(bool available)
{
    if (m_available == available)
        return;
    m_available = available;
    if (!available) {
        destroyInputContext();
        clearComposition();
        m_clientSideCandidates = false;
    }
    emit availabilityChanged();
    emit stateChanged();
    emit statusChanged();
}

void Fcitx5InputEngine::setStarting(bool starting)
{
    if (m_starting == starting)
        return;
    m_starting = starting;
    emit availabilityChanged();
    emit statusChanged();
}

void Fcitx5InputEngine::startEngineIfNeeded()
{
    if (qEnvironmentVariableIsSet("AETHERIS_INPUT_AUTOSTART")
        && qEnvironmentVariable("AETHERIS_INPUT_AUTOSTART") == QStringLiteral("0")) {
        setLastError(QStringLiteral(
            "Fcitx 5 未运行（已通过 AETHERIS_INPUT_AUTOSTART=0 禁用自动启动）。"));
        return;
    }

    const bool autoStartAllowed =
        qEnvironmentVariable("AETHERIS_STANDALONE_SESSION") == QStringLiteral("1")
        || qEnvironmentVariable("AETHERIS_INPUT_AUTOSTART") == QStringLiteral("1");
    if (!autoStartAllowed) {
        setLastError(QStringLiteral(
            "Fcitx 5 未运行。请在 Aetheris 会话中启动 fcitx5，"
            "或设置 AETHERIS_INPUT_AUTOSTART=1。"));
        return;
    }

    const QString executable = QStandardPaths::findExecutable(QStringLiteral("fcitx5"));
    if (executable.isEmpty()) {
        setLastError(QStringLiteral(
            "未找到 fcitx5 可执行文件。请安装 fcitx5 与 fcitx5-chinese-addons，"
            "或运行 scripts/setup-input-engine.sh。"));
        qWarning() << "[AetherisInput]" << m_lastError;
        emit engineError(m_lastError);
        return;
    }

    qInfo() << "[AetherisInput] Fcitx 5 未运行，尝试自动启动:" << executable;
    setStarting(true);
    setStatusDetailInternal(QStringLiteral("正在启动 Fcitx 5 输入引擎…"));

    QProcess process;
    process.setProgram(executable);
    process.setArguments({QStringLiteral("-d")});
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    // 仅 X11 下需要显式允许客户端候选协议；Wayland 使用 text-input/input-method
    // 协议，注入 X11 专用变量会误导 fcitx5 的前端选择。
    const bool waylandSession = qgetenv("XDG_SESSION_TYPE").toLower() == "wayland"
        || !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (!waylandSession)
        env.insert(QStringLiteral("FCITX_X11_USE_CLIENT_SIDE_UI"), QStringLiteral("1"));
    process.setProcessEnvironment(env);
    const bool started = process.startDetached();
    if (!started) {
        setStarting(false);
        setLastError(QStringLiteral("无法启动 fcitx5 进程。"));
        emit engineError(m_lastError);
        return;
    }

    m_startAttempts = 0;
    m_startTimer->start();
}

void Fcitx5InputEngine::onServiceRegistered(const QString &service)
{
    if (service != QString::fromLatin1(kFcitxService))
        return;
    qInfo() << "[AetherisInput] 检测到 Fcitx 5 服务注册";
    refreshAvailability();
}

void Fcitx5InputEngine::onServiceUnregistered(const QString &service)
{
    if (service != QString::fromLatin1(kFcitxService))
        return;
    qWarning() << "[AetherisInput] Fcitx 5 服务已注销";
    destroyInputContext();
    setAvailable(false);
    setLastError(QStringLiteral("Fcitx 5 已退出，输入面板降级为英文/数字直输。"));
    emit engineError(m_lastError);
}

void Fcitx5InputEngine::checkClientSideUiSupport()
{
    const QString sessionType = qEnvironmentVariable("XDG_SESSION_TYPE").toLower();
    const bool isWayland = sessionType == QStringLiteral("wayland")
                           || !qEnvironmentVariable("WAYLAND_DISPLAY").isEmpty();
    if (isWayland) {
        m_statusDetail.clear();
        return;
    }

    QDBusConnectionInterface *iface = m_bus.interface();
    QDBusReply<uint> pidReply = iface ? iface->servicePid(QString::fromLatin1(kFcitxService))
                                      : QDBusReply<uint>();
    if (!pidReply.isValid()) {
        m_statusDetail = QStringLiteral("X11 会话需以 FCITX_X11_USE_CLIENT_SIDE_UI=1 启动 Fcitx 5，"
                                        "否则候选词不会发送给输入面板。");
        emit statusChanged();
        return;
    }

    QFile environFile(QStringLiteral("/proc/%1/environ").arg(pidReply.value()));
    if (!environFile.open(QIODevice::ReadOnly)) {
        m_statusDetail.clear();
        return;
    }
    const QByteArray environ = environFile.readAll();
    const bool enabled = environ.contains("FCITX_X11_USE_CLIENT_SIDE_UI=1");
    if (!enabled) {
        m_statusDetail = QStringLiteral(
            "检测到 Fcitx 5 运行在 X11 但未启用客户端候选协议。请以 "
            "FCITX_X11_USE_CLIENT_SIDE_UI=1 重启 fcitx5（Aetheris 会话脚本已内置该配置）。");
        qWarning() << "[AetherisInput]" << m_statusDetail;
    } else {
        m_statusDetail.clear();
    }
    emit statusChanged();
}

bool Fcitx5InputEngine::beginSession()
{
    initialize();
    if (!m_available) {
        refreshAvailability();
        if (!m_available) {
            m_sessionActive = true;
            emit stateChanged();
            qWarning() << "[AetherisInput] 无法开始输入会话：Fcitx 5 不可用";
            return false;
        }
    }

    if (!ensureInputContext()) {
        m_sessionActive = false;
        emit stateChanged();
        return false;
    }

    m_sessionActive = true;
    m_candidateIndex = 0;
    emit stateChanged();
    qInfo() << "[AetherisInput] 输入上下文已建立:" << m_icPath;
    return true;
}

void Fcitx5InputEngine::endSession()
{
    if (!m_sessionActive && m_icPath.isEmpty())
        return;
    destroyInputContext();
    m_sessionActive = false;
    clearComposition();
    emit stateChanged();
    qInfo() << "[AetherisInput] 输入会话已结束";
}

bool Fcitx5InputEngine::ensureInputContext()
{
    if (!m_available)
        return false;
    if (!m_icPath.isEmpty())
        return true;

    QDBusMessage message = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), QString::fromLatin1(kInputMethodPath),
        QString::fromLatin1(kInputMethodInterface), QStringLiteral("CreateInputContext"));
    QList<FcitxStringPair> contextArgs;
    contextArgs.append({QStringLiteral("program"), QStringLiteral("aetheris-input")});
    contextArgs.append({QStringLiteral("display"), QStringLiteral("aetheris-shell")});
    message << QVariant::fromValue(contextArgs);

    const QDBusMessage reply = m_bus.call(message, QDBus::Block, 1200);
    if (reply.type() == QDBusMessage::ErrorMessage) {
        setLastError(QStringLiteral("创建 Fcitx 5 输入上下文失败: ") + dbusErrorText(reply));
        emit engineError(m_lastError);
        return false;
    }

    QString path;
    const QVariantList args = reply.arguments();
    if (args.size() >= 2 && args.at(0).userType() == qMetaTypeId<QDBusObjectPath>()) {
        path = args.at(0).value<QDBusObjectPath>().path();
    } else if (args.size() == 1) {
        const QVariant &value = args.at(0);
        if (value.userType() == qMetaTypeId<QDBusObjectPath>()) {
            path = value.value<QDBusObjectPath>().path();
        } else if (value.userType() == qMetaTypeId<QDBusArgument>()) {
            QDBusArgument arg = value.value<QDBusArgument>();
            if (arg.currentType() == QDBusArgument::StructureType) {
                arg.beginStructure();
                QDBusObjectPath objectPath;
                QByteArray uuid;
                arg >> objectPath >> uuid;
                arg.endStructure();
                path = objectPath.path();
            }
        }
    }

    if (path.isEmpty()) {
        setLastError(QStringLiteral("Fcitx 5 返回了无效的输入上下文路径。"));
        emit engineError(m_lastError);
        return false;
    }

    m_icPath = path;

    const auto connectSignal = [this](const char *signal, const char *slot) {
        const bool ok = m_bus.connect(QString::fromLatin1(kFcitxService), m_icPath,
                                      QString::fromLatin1(kInputContextInterface),
                                      QString::fromLatin1(signal), this, slot);
        if (!ok)
            qWarning() << "[AetherisInput] 信号连接失败:" << signal
                       << m_bus.lastError().message();
    };
    connectSignal("CommitString", SLOT(onCommitString(QString)));
    connectSignal("UpdateClientSideUI", SLOT(onUpdateClientSideUI(QList<FcitxFormattedText>,int,QList<FcitxFormattedText>,QList<FcitxFormattedText>,QList<FcitxCandidate>,int,int,bool,bool)));
    connectSignal("UpdateFormattedPreedit", SLOT(onUpdateFormattedPreedit(QList<FcitxFormattedText>,int)));
    connectSignal("DeleteSurroundingText", SLOT(onDeleteSurroundingText(int,uint)));
    connectSignal("ForwardKey", SLOT(onForwardKey(uint,uint,bool)));
    connectSignal("CurrentIM", SLOT(onCurrentInputMethod(QString,QString,QString)));
    connectSignal("NotifyFocusOut", SLOT(onNotifyFocusOut()));

    QDBusMessage capability = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), m_icPath,
        QString::fromLatin1(kInputContextInterface), QStringLiteral("SetCapability"));
    capability << QVariant::fromValue<qulonglong>(kClientCapabilities);
    const QDBusMessage capabilityReply = m_bus.call(capability, QDBus::Block, 400);
    if (capabilityReply.type() == QDBusMessage::ErrorMessage)
        qWarning() << "[AetherisInput] SetCapability 失败:" << dbusErrorText(capabilityReply);

    m_bus.call(QDBusMessage::createMethodCall(
                   QString::fromLatin1(kFcitxService), m_icPath,
                   QString::fromLatin1(kInputContextInterface), QStringLiteral("FocusIn")),
               QDBus::Block, 400);
    QDBusMessage cursor = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), m_icPath,
        QString::fromLatin1(kInputContextInterface), QStringLiteral("SetCursorRect"));
    cursor << 0 << 0 << 1 << 1;
    m_bus.call(cursor, QDBus::Block, 300);

    refreshInputMethodState();
    if (!m_chineseMode && m_chineseAvailable
        && qEnvironmentVariable("AETHERIS_INPUT_DEFAULT_ENGLISH") != QStringLiteral("1")) {
        // 大屏中文终端默认进入拼音；用户可在面板内用「中/英」随时切换。
        setChineseMode(true);
    }
    return true;
}

void Fcitx5InputEngine::destroyInputContext()
{
    if (m_icPath.isEmpty())
        return;

    const QString path = m_icPath;
    m_icPath.clear();

    m_bus.call(QDBusMessage::createMethodCall(
                   QString::fromLatin1(kFcitxService), path,
                   QString::fromLatin1(kInputContextInterface), QStringLiteral("FocusOut")),
               QDBus::Block, 200);
    m_bus.call(QDBusMessage::createMethodCall(
                   QString::fromLatin1(kFcitxService), path,
                   QString::fromLatin1(kInputContextInterface), QStringLiteral("DestroyIC")),
               QDBus::Block, 200);
}

void Fcitx5InputEngine::refreshInputMethodState()
{
    if (!m_available)
        return;

    QDBusMessage message = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), QString::fromLatin1(kControllerPath),
        QString::fromLatin1(kControllerInterface), QStringLiteral("CurrentInputMethod"));
    const QDBusMessage reply = m_bus.call(message, QDBus::Block, 400);
    QString unique;
    if (reply.type() != QDBusMessage::ErrorMessage && !reply.arguments().isEmpty())
        unique = reply.arguments().first().toString();

    if (unique.isEmpty() && m_chineseAvailable) {
        // 输入上下文建立后 Fcitx 5 尚未激活输入法时，优先进入拼音。
        QDBusMessage setMessage = QDBusMessage::createMethodCall(
            QString::fromLatin1(kFcitxService), QString::fromLatin1(kControllerPath),
            QString::fromLatin1(kControllerInterface), QStringLiteral("SetCurrentIM"));
        setMessage << m_lastChineseInputMethod;
        m_bus.call(setMessage, QDBus::Block, 400);
        unique = m_lastChineseInputMethod;
    }

    if (unique.isEmpty())
        return;

    const bool changed = (unique != m_currentInputMethod);
    m_currentInputMethod = unique;
    m_currentInputMethodLabel = unique;
    m_chineseMode = unique.contains(QStringLiteral("pinyin"), Qt::CaseInsensitive)
                    || unique.contains(QStringLiteral("shuangpin"), Qt::CaseInsensitive);
    if (m_chineseMode)
        m_lastChineseInputMethod = unique;

    if (changed) {
        qInfo() << "[AetherisInput] 当前输入法:" << unique
                << (m_chineseMode ? "(中文)" : "(英文)");
        emit inputMethodChanged();
    }
}

void Fcitx5InputEngine::onCurrentInputMethod(const QString &name, const QString &uniqueName,
                                             const QString &language)
{
    Q_UNUSED(language)
    if (uniqueName.isEmpty())
        return;
    const bool changed = (uniqueName != m_currentInputMethod);
    m_currentInputMethod = uniqueName;
    m_currentInputMethodLabel = name.isEmpty() ? uniqueName : name;
    m_chineseMode = uniqueName.contains(QStringLiteral("pinyin"), Qt::CaseInsensitive)
                    || uniqueName.contains(QStringLiteral("shuangpin"), Qt::CaseInsensitive);
    if (m_chineseMode) {
        m_lastChineseInputMethod = uniqueName;
        if (m_imRetryTimer)
            m_imRetryTimer->stop();
        m_imRetryCount = 0;
    }
    if (changed)
        emit inputMethodChanged();
}

void Fcitx5InputEngine::toggleLanguage()
{
    if (!m_available)
        return;

    if (m_chineseMode) {
        QDBusMessage message = QDBusMessage::createMethodCall(
            QString::fromLatin1(kFcitxService), QString::fromLatin1(kControllerPath),
            QString::fromLatin1(kControllerInterface), QStringLiteral("SetCurrentIM"));
        message << QStringLiteral("keyboard-us");
        m_bus.call(message, QDBus::Block, 400);
        m_currentInputMethod = QStringLiteral("keyboard-us");
        m_currentInputMethodLabel = QStringLiteral("English");
        m_chineseMode = false;
        reset();
        emit inputMethodChanged();
        qInfo() << "[AetherisInput] 切换到英文输入";
    } else {
        setChineseMode(true);
    }
}

void Fcitx5InputEngine::setChineseMode(bool enabled)
{
    if (!m_available)
        return;

    m_wantChinese = enabled;
    const QString target = enabled ? m_lastChineseInputMethod : QStringLiteral("keyboard-us");
    QDBusMessage message = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), QString::fromLatin1(kControllerPath),
        QString::fromLatin1(kControllerInterface), QStringLiteral("SetCurrentIM"));
    message << target;
    const QDBusMessage reply = m_bus.call(message, QDBus::Block, 400);
    if (reply.type() == QDBusMessage::ErrorMessage) {
        qWarning() << "[AetherisInput] 切换输入法失败:" << dbusErrorText(reply);
        if (enabled)
            startChineseRetry();
        return;
    }

    reset();
    if (!enabled) {
        if (m_imRetryTimer)
            m_imRetryTimer->stop();
        m_currentInputMethod = QStringLiteral("keyboard-us");
        m_currentInputMethodLabel = QStringLiteral("English");
        m_chineseMode = false;
        emit inputMethodChanged();
        qInfo() << "[AetherisInput] 输入模式切换: 英文";
        return;
    }

    // 不能假定 SetCurrentIM 立即成功：Fcitx 5 的拼音 addon 可能仍在加载，
    // 此时 Fcitx 会暂时停留在 keyboard-us，按键会被消费却不产生 preedit。
    // 查询真实状态，并在拼音就绪前低频重试；期间面板按英文直输，保证不丢字。
    refreshInputMethodState();
    if (!m_chineseMode)
        startChineseRetry();
    else
        qInfo() << "[AetherisInput] 输入模式切换: 中文";
}

void Fcitx5InputEngine::startChineseRetry()
{
    if (!m_imRetryTimer) {
        m_imRetryTimer = new QTimer(this);
        m_imRetryTimer->setInterval(500);
        connect(m_imRetryTimer, &QTimer::timeout, this, [this]() {
            if (!m_wantChinese || m_chineseMode || !m_available || m_icPath.isEmpty()) {
                m_imRetryTimer->stop();
                m_imRetryCount = 0;
                return;
            }
            if (++m_imRetryCount > 12) {
                m_imRetryTimer->stop();
                m_imRetryCount = 0;
                setStatusDetailInternal(QStringLiteral("拼音引擎尚未就绪，当前为英文直输"));
                return;
            }
            // 只用异步调用重试，避免在 GUI 线程反复阻塞 400ms。
            QDBusMessage retry = QDBusMessage::createMethodCall(
                QString::fromLatin1(kFcitxService), QString::fromLatin1(kControllerPath),
                QString::fromLatin1(kControllerInterface), QStringLiteral("SetCurrentIM"));
            retry << m_lastChineseInputMethod;
            m_bus.asyncCall(retry, 400);
        });
    }
    m_imRetryCount = 0;
    if (!m_imRetryTimer->isActive())
        m_imRetryTimer->start();
}

bool Fcitx5InputEngine::processKey(int key, const QString &text, int modifiers, bool autoRepeat)
{
    return processKeyEx(key, text, modifiers, false, autoRepeat);
}

bool Fcitx5InputEngine::processKeyEx(int key, const QString &text, int modifiers,
                                     bool isRelease, bool autoRepeat)
{
    Q_UNUSED(autoRepeat)
    if (!m_sessionActive || m_icPath.isEmpty() || !m_available)
        return false;

    const uint keysym = keysymFor(key, text);
    if (keysym == 0)
        return false;

    // 只有真正的拼音/双拼引擎才把可打印字符交给 Fcitx。英文模式或
    // Fcitx 尚未完成拼音加载时，keyboard-us 会“消费”按键却不产生
    // preedit/commit，导致用户输入被静默吞掉。此时返回 false，让输入
    // 面板直接插入字符（fail-open，不丢输入）。
    const bool chineseEngineActive = m_chineseMode
        && (m_currentInputMethod.contains(QStringLiteral("pinyin"), Qt::CaseInsensitive)
            || m_currentInputMethod.contains(QStringLiteral("shuangpin"), Qt::CaseInsensitive));
    if (key == 0 && !text.isEmpty() && !chineseEngineActive)
        return false;

    const uint state = keyStateFor(modifiers);
    const uint time = static_cast<uint>(QDateTime::currentMSecsSinceEpoch() & 0xffffffff);

    QDBusMessage message = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), m_icPath,
        QString::fromLatin1(kInputContextInterface), QStringLiteral("ProcessKeyEvent"));
    message << QVariant::fromValue<quint32>(keysym)
            << QVariant::fromValue<quint32>(0)
            << QVariant::fromValue<quint32>(state)
            << isRelease
            << QVariant::fromValue<quint32>(time);

    // 可打印字符走异步 D-Bus：不阻塞 GUI 线程；Fcitx 会通过 CommitString /
    // ForwardKey 信号返回最终文本。返回 true 表示输入面板不应重复写入。
    if (key == 0 && !text.isEmpty()) {
        auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(message, 300), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this,
                [this, watcher, text](QDBusPendingCallWatcher *) {
            if (watcher->isError()) {
                qWarning() << "[AetherisInput] 异步 ProcessKeyEvent 失败:"
                           << watcher->error().message();
                // 引擎调用失败时不能丢字符：回退为面板直输。
                emit commitText(text);
            } else if (inputDebugEnabled()) {
                const QDBusMessage reply = watcher->reply();
                const bool handled = !reply.arguments().isEmpty()
                        && reply.arguments().first().toBool();
                qInfo() << "[AetherisInput] 异步 ProcessKeyEvent handled=" << handled
                        << "text=" << text;
            }
            watcher->deleteLater();
        });
        return true;
    }

    QElapsedTimer timer;
    timer.start();
    const QDBusMessage reply = m_bus.call(message, QDBus::Block, 120);
    if (reply.type() == QDBusMessage::ErrorMessage) {
        qWarning() << "[AetherisInput] ProcessKeyEvent 失败:" << dbusErrorText(reply);
        return false;
    }

    const bool handled = !reply.arguments().isEmpty() && reply.arguments().first().toBool();
    if (timer.elapsed() > 80)
        qWarning() << "[AetherisInput] ProcessKeyEvent 耗时" << timer.elapsed() << "ms";
    return handled;
}

void Fcitx5InputEngine::selectCandidate(int index)
{
    if (!m_available || m_icPath.isEmpty() || index < 0 || index >= m_candidates.size())
        return;
    QDBusMessage message = QDBusMessage::createMethodCall(
        QString::fromLatin1(kFcitxService), m_icPath,
        QString::fromLatin1(kInputContextInterface), QStringLiteral("SelectCandidate"));
    message << index;
    const QDBusMessage reply = m_bus.call(message, QDBus::Block, 400);
    if (reply.type() == QDBusMessage::ErrorMessage)
        qWarning() << "[AetherisInput] SelectCandidate 失败:" << dbusErrorText(reply);
}

void Fcitx5InputEngine::previousPage()
{
    if (!m_available || m_icPath.isEmpty())
        return;
    m_bus.call(QDBusMessage::createMethodCall(
                   QString::fromLatin1(kFcitxService), m_icPath,
                   QString::fromLatin1(kInputContextInterface), QStringLiteral("PrevPage")),
               QDBus::Block, 400);
}

void Fcitx5InputEngine::nextPage()
{
    if (!m_available || m_icPath.isEmpty())
        return;
    m_bus.call(QDBusMessage::createMethodCall(
                   QString::fromLatin1(kFcitxService), m_icPath,
                   QString::fromLatin1(kInputContextInterface), QStringLiteral("NextPage")),
               QDBus::Block, 400);
}

void Fcitx5InputEngine::reset()
{
    if (m_available && !m_icPath.isEmpty()) {
        m_bus.call(QDBusMessage::createMethodCall(
                       QString::fromLatin1(kFcitxService), m_icPath,
                       QString::fromLatin1(kInputContextInterface), QStringLiteral("Reset")),
                   QDBus::Block, 300);
    }
    clearComposition();
}

void Fcitx5InputEngine::clearComposition()
{
    const bool hadPreedit = !m_preedit.isEmpty();
    const bool hadCandidates = !m_candidates.isEmpty();
    m_preedit.clear();
    m_candidates.clear();
    m_candidateIndex = 0;
    m_hasPrevPage = false;
    m_hasNextPage = false;
    if (hadPreedit)
        emit preeditChanged();
    if (hadCandidates || hadPreedit)
        emit candidatesChanged();
    emit stateChanged();
}

void Fcitx5InputEngine::onCommitString(const QString &text)
{
    if (text.isEmpty())
        return;
    if (m_sensitive)
        qInfo() << "[AetherisInput] 提交敏感文本:" << text.size() << "个字符";
    else if (inputDebugEnabled())
        qInfo() << "[AetherisInput] 提交文本:" << text;
    emit commitText(text);
    clearComposition();
}

void Fcitx5InputEngine::onUpdateClientSideUI(const QList<FcitxFormattedText> &preedit, int cursor,
                                             const QList<FcitxFormattedText> &auxUp,
                                             const QList<FcitxFormattedText> &auxDown,
                                             const QList<FcitxCandidate> &candidates,
                                             int candidateIndex, int layoutHint,
                                             bool hasPrevPage, bool hasNextPage)
{
    Q_UNUSED(cursor)
    Q_UNUSED(auxUp)
    Q_UNUSED(auxDown)
    Q_UNUSED(layoutHint)

    if (!m_clientSideCandidates) {
        m_clientSideCandidates = true;
        m_statusDetail.clear();
        emit statusChanged();
        qInfo() << "[AetherisInput] 已收到 Fcitx 5 客户端候选词数据";
    }

    const QString clientPreedit = textFromList(preedit);
    if (!clientPreedit.isEmpty())
        applyPreedit(clientPreedit);

    const QVariantList nextCandidates = candidatesFromList(candidates);
    const bool candidatesChangedNow = (nextCandidates.size() != m_candidates.size());
    m_candidates = nextCandidates;
    const int maxCandidateIndex = std::max(0, static_cast<int>(m_candidates.size()) - 1);
    m_candidateIndex = qBound(0, candidateIndex, maxCandidateIndex);
    m_hasPrevPage = hasPrevPage;
    m_hasNextPage = hasNextPage;

    if (candidatesChangedNow || !m_candidates.isEmpty()) {
        if (m_sensitive) {
            qInfo() << "[AetherisInput] 候选:" << m_candidates.size() << "个（敏感字段，不记录内容）";
        } else if (inputDebugEnabled()) {
            QStringList preview;
            const int count = std::min(9, static_cast<int>(m_candidates.size()));
            for (int i = 0; i < count; ++i) {
                const QVariantMap item = m_candidates.at(i).toMap();
                preview << QStringLiteral("%1=%2").arg(i + 1).arg(item.value(QStringLiteral("text")).toString());
            }
            qInfo() << "[AetherisInput] 候选:" << preview.join(QStringLiteral(" | "));
        }
        emit candidatesChanged();
    }
}

void Fcitx5InputEngine::onUpdateFormattedPreedit(const QList<FcitxFormattedText> &preedit, int cursor)
{
    Q_UNUSED(cursor)
    const QString text = textFromList(preedit);
    if (m_sensitive)
        qInfo() << "[AetherisInput] 组合文本:" << text.size() << "个字符";
    else if (inputDebugEnabled())
        qInfo() << "[AetherisInput] 组合文本:" << text;
    applyPreedit(text);
}

void Fcitx5InputEngine::onDeleteSurroundingText(int offset, uint count)
{
    emit deleteSurroundingText(offset, count);
}

void Fcitx5InputEngine::onForwardKey(uint sym, uint state, bool isRelease)
{
    if (isRelease)
        return;
    const QString text = textForKeysym(sym);
    if (!text.isEmpty()) {
        if (m_sensitive)
            qInfo() << "[AetherisInput] 输入法转发敏感按键:" << text.size() << "个字符";
        else if (inputDebugEnabled())
            qInfo() << "[AetherisInput] 输入法转发按键:" << text;
        emit forwardKey(sym, state);
        emit commitText(text);
    }
}

void Fcitx5InputEngine::onNotifyFocusOut()
{
    qInfo() << "[AetherisInput] Fcitx 5 通知输入上下文失焦";
    clearComposition();
}

void Fcitx5InputEngine::applyPreedit(const QString &preedit)
{
    const QString normalized = normalizePreedit(preedit);
    if (normalized == m_preedit)
        return;
    m_preedit = normalized;
    emit preeditChanged();
    emit stateChanged();
}

void Fcitx5InputEngine::setLastError(const QString &message)
{
    m_lastError = message;
    emit statusChanged();
}

void Fcitx5InputEngine::setStatusDetail(const QString &detail)
{
    setStatusDetailInternal(detail);
}

void Fcitx5InputEngine::setSensitiveMode(bool sensitive)
{
    m_sensitive = sensitive;
}

void Fcitx5InputEngine::setStatusDetailInternal(const QString &detail)
{
    if (m_statusDetail == detail)
        return;
    m_statusDetail = detail;
    emit statusChanged();
}

QString Fcitx5InputEngine::statusText() const
{
    if (m_starting)
        return QStringLiteral("正在启动 Fcitx 5…");
    if (!m_available)
        return QStringLiteral("输入引擎未运行");
    if (!m_sessionActive)
        return QStringLiteral("Fcitx 5 已就绪");
    if (m_chineseMode)
        return QStringLiteral("Fcitx 5 · 拼音");
    return QStringLiteral("Fcitx 5 · 英文");
}

QString Fcitx5InputEngine::textFromList(const QList<FcitxFormattedText> &items)
{
    QString result;
    for (const auto &item : items)
        result += item.text;
    return result;
}

QVariantList Fcitx5InputEngine::candidatesFromList(const QList<FcitxCandidate> &items)
{
    QVariantList result;
    int number = 1;
    for (const auto &candidate : items) {
        if (!candidate.text.isEmpty()) {
            QVariantMap item;
            item.insert(QStringLiteral("label"),
                        candidate.label.trimmed().isEmpty()
                            ? QString::number(number) : candidate.label.trimmed());
            item.insert(QStringLiteral("text"), candidate.text);
            item.insert(QStringLiteral("index"), number - 1);
            result.append(item);
        }
        ++number;
    }
    return result;
}

uint Fcitx5InputEngine::keysymFor(int key, const QString &text)
{
    switch (key) {
    case Qt::Key_Escape: return 0xff1b;
    case Qt::Key_Tab: return 0xff09;
    case Qt::Key_Backtab: return 0xfe20;
    case Qt::Key_Backspace: return 0xff08;
    case Qt::Key_Return: return 0xff0d;
    case Qt::Key_Enter: return 0xff8d;
    case Qt::Key_Insert: return 0xff63;
    case Qt::Key_Delete: return 0xffff;
    case Qt::Key_Home: return 0xff50;
    case Qt::Key_End: return 0xff57;
    case Qt::Key_PageUp: return 0xff55;
    case Qt::Key_PageDown: return 0xff56;
    case Qt::Key_Left: return 0xff51;
    case Qt::Key_Up: return 0xff52;
    case Qt::Key_Right: return 0xff53;
    case Qt::Key_Down: return 0xff54;
    case Qt::Key_Space: return 0x20;
    default: break;
    }

    if (!text.isEmpty()) {
        const QList<uint> codePoints = text.toUcs4();
        if (!codePoints.isEmpty() && codePoints.first() >= 0x20)
            return codePoints.first();
    }

    if (key >= Qt::Key_A && key <= Qt::Key_Z)
        return static_cast<uint>('a' + (key - Qt::Key_A));
    if (key >= Qt::Key_0 && key <= Qt::Key_9)
        return static_cast<uint>('0' + (key - Qt::Key_0));

    return 0;
}

uint Fcitx5InputEngine::keyStateFor(int modifiers)
{
    uint state = 0;
    if (modifiers & Qt::ShiftModifier) state |= (1u << 0);
    if (modifiers & Qt::ControlModifier) state |= (1u << 2);
    if (modifiers & Qt::AltModifier) state |= (1u << 3);
    if (modifiers & Qt::MetaModifier) state |= (1u << 6);
    return state;
}

QString Fcitx5InputEngine::textForKeysym(uint sym)
{
    if (sym >= 0x20 && sym <= 0x7e)
        return QString(QChar(static_cast<ushort>(sym)));
    if (sym >= 0xa0) {
        const char32_t codePoints[1] = {static_cast<char32_t>(sym)};
        return QString::fromUcs4(codePoints, 1);
    }
    return QString();
}

QString Fcitx5InputEngine::normalizePreedit(const QString &text)
{
    return text;
}