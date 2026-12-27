#include "gamepad_manager.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDebug>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QTimer>

GamepadManager::GamepadManager(QObject *parent)
    : QObject(parent)
{
    seedDefaultBindings();
    if (qEnvironmentVariable("AETHERIS_DISABLE_INPUT_DAEMON") != QStringLiteral("1"))
        startDaemon();
}

void GamepadManager::seedDefaultBindings()
{
    // Match Rust `input_config::default_bindings_for_device` so QML ActionHintBar
    // always has restrained defaults even before the daemon responds or in previews.
    QVariantMap gamepad;
    gamepad.insert(QStringLiteral("confirm"), QStringLiteral("A"));
    gamepad.insert(QStringLiteral("back"), QStringLiteral("B"));
    gamepad.insert(QStringLiteral("nav_up"), QStringLiteral("DPAD_UP"));
    gamepad.insert(QStringLiteral("nav_down"), QStringLiteral("DPAD_DOWN"));
    gamepad.insert(QStringLiteral("nav_left"), QStringLiteral("DPAD_LEFT"));
    gamepad.insert(QStringLiteral("nav_right"), QStringLiteral("DPAD_RIGHT"));
    gamepad.insert(QStringLiteral("open_multitask"), QStringLiteral("GUIDE"));
    gamepad.insert(QStringLiteral("open_multitask_backup"), QStringLiteral("VIEW"));
    gamepad.insert(QStringLiteral("context_menu"), QStringLiteral("X"));
    gamepad.insert(QStringLiteral("search"), QStringLiteral("Y"));
    gamepad.insert(QStringLiteral("prev_tab"), QStringLiteral("LB"));
    gamepad.insert(QStringLiteral("next_tab"), QStringLiteral("RB"));
    gamepad.insert(QStringLiteral("volume_down"), QStringLiteral("LT"));
    gamepad.insert(QStringLiteral("volume_up"), QStringLiteral("RT"));
    gamepad.insert(QStringLiteral("mute"), QStringLiteral("R3"));

    QVariantMap remote;
    remote.insert(QStringLiteral("confirm"), QStringLiteral("OK"));
    remote.insert(QStringLiteral("back"), QStringLiteral("BACK"));
    remote.insert(QStringLiteral("nav_up"), QStringLiteral("UP"));
    remote.insert(QStringLiteral("nav_down"), QStringLiteral("DOWN"));
    remote.insert(QStringLiteral("nav_left"), QStringLiteral("LEFT"));
    remote.insert(QStringLiteral("nav_right"), QStringLiteral("RIGHT"));
    remote.insert(QStringLiteral("home"), QStringLiteral("HOME"));
    remote.insert(QStringLiteral("open_multitask"), QStringLiteral("APPSELECT"));
    remote.insert(QStringLiteral("open_multitask_backup"), QStringLiteral("HOLD_HOME"));
    remote.insert(QStringLiteral("context_menu"), QStringLiteral("MENU"));
    remote.insert(QStringLiteral("search"), QString());
    remote.insert(QStringLiteral("prev_tab"), QStringLiteral("CH-"));
    remote.insert(QStringLiteral("next_tab"), QStringLiteral("CH+"));
    remote.insert(QStringLiteral("volume_down"), QStringLiteral("VOL-"));
    remote.insert(QStringLiteral("volume_up"), QStringLiteral("VOL+"));
    remote.insert(QStringLiteral("mute"), QStringLiteral("MUTE"));

    QVariantMap kbd;
    kbd.insert(QStringLiteral("confirm"), QStringLiteral("ENTER"));
    kbd.insert(QStringLiteral("back"), QStringLiteral("ESC"));
    kbd.insert(QStringLiteral("nav_up"), QStringLiteral("UP"));
    kbd.insert(QStringLiteral("nav_down"), QStringLiteral("DOWN"));
    kbd.insert(QStringLiteral("nav_left"), QStringLiteral("LEFT"));
    kbd.insert(QStringLiteral("nav_right"), QStringLiteral("RIGHT"));
    kbd.insert(QStringLiteral("open_multitask"), QStringLiteral("ALT+TAB"));
    kbd.insert(QStringLiteral("open_multitask_backup"), QStringLiteral("SUPER"));
    kbd.insert(QStringLiteral("context_menu"), QStringLiteral("CONTEXT_MENU"));
    kbd.insert(QStringLiteral("search"), QStringLiteral("CTRL+K"));
    kbd.insert(QStringLiteral("prev_tab"), QStringLiteral("PGUP"));
    kbd.insert(QStringLiteral("next_tab"), QStringLiteral("PGDN"));
    kbd.insert(QStringLiteral("volume_down"), QStringLiteral("XF86VOL-"));
    kbd.insert(QStringLiteral("volume_up"), QStringLiteral("XF86VOL+"));
    kbd.insert(QStringLiteral("mute"), QStringLiteral("XF86MUTE"));

    m_effectiveBindings.insert(QStringLiteral("gamepad"), gamepad);
    m_effectiveBindings.insert(QStringLiteral("remote"), remote);
    m_effectiveBindings.insert(QStringLiteral("keyboard_mouse"), kbd);
}

GamepadManager::~GamepadManager()
{
    m_stopping = true;
    if (m_daemon) {
        if (m_daemon->state() == QProcess::Running) {
            sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("shutdown")}});
            m_daemon->closeWriteChannel();
            if (!m_daemon->waitForFinished(400)) {
                m_daemon->terminate();
                if (!m_daemon->waitForFinished(300))
                    m_daemon->kill();
            }
        }
        m_daemon->disconnect(this);
        delete m_daemon;
        m_daemon = nullptr;
    }
}

bool GamepadManager::isDaemonRunning() const
{
    return m_daemon && m_daemon->state() == QProcess::Running;
}

QString GamepadManager::locateDaemonBinary() const
{
    const QString envBin = qEnvironmentVariable("AETHERIS_INPUT_DAEMON_BIN").trimmed();
    if (!envBin.isEmpty() && QFileInfo::exists(envBin) && QFileInfo(envBin).isExecutable())
        return envBin;

    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList candidates = {
        appDir + QStringLiteral("/aetheris-input-daemon"),
        QStandardPaths::findExecutable(QStringLiteral("aetheris-input-daemon")),
        appDir + QStringLiteral("/../target/release/aetheris-input-daemon"),
        appDir + QStringLiteral("/../target/debug/aetheris-input-daemon"),
    };
    for (const QString &path : candidates) {
        if (!path.isEmpty() && QFileInfo::exists(path) && QFileInfo(path).isExecutable())
            return path;
    }
    return QString();
}

void GamepadManager::startDaemon()
{
    const QString binary = locateDaemonBinary();
    if (binary.isEmpty()) {
        qWarning() << "[Aetheris Input] 未找到纯 Rust aetheris-input-daemon，输入监听未启动";
        return;
    }

    if (m_daemon) {
        m_daemon->disconnect(this);
        m_daemon->deleteLater();
        m_daemon = nullptr;
    }

    m_daemon = new QProcess(this);
    m_daemon->setProgram(binary);
    m_daemon->setProcessChannelMode(QProcess::SeparateChannels);
    connect(m_daemon, &QProcess::readyReadStandardOutput,
            this, &GamepadManager::onDaemonReadyRead);
    connect(m_daemon, &QProcess::readyReadStandardError, this, [this]() {
        const QString err = QString::fromUtf8(m_daemon->readAllStandardError()).trimmed();
        if (!err.isEmpty())
            qInfo().noquote() << err;
    });
    connect(m_daemon, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &GamepadManager::onDaemonFinished);
    m_daemon->start();
    if (!m_daemon->waitForStarted(500)) {
        qWarning() << "[Aetheris Input] 启动 aetheris-input-daemon 失败:" << binary
                   << m_daemon->errorString();
        return;
    }
    qInfo() << "[Aetheris Input] 纯 Rust 输入与音频控制守护进程已启动:" << binary;
}

void GamepadManager::onDaemonFinished(int exitCode, QProcess::ExitStatus status)
{
    if (m_stopping)
        return;
    qWarning() << "[Aetheris Input] aetheris-input-daemon 异常退出:"
               << exitCode << status << "，500ms 后自动拉起";
    if (m_restartScheduled)
        return;
    m_restartScheduled = true;
    QTimer::singleShot(500, this, [this]() {
        m_restartScheduled = false;
        if (!m_stopping)
            startDaemon();
    });
}

void GamepadManager::sendCommand(const QJsonObject &cmd)
{
    if (!isDaemonRunning())
        return;
    QByteArray line = QJsonDocument(cmd).toJson(QJsonDocument::Compact);
    line.append('\n');
    m_daemon->write(line);
}

void GamepadManager::onDaemonReadyRead()
{
    if (!m_daemon)
        return;
    m_readBuffer.append(m_daemon->readAllStandardOutput());
    int nl = -1;
    while ((nl = m_readBuffer.indexOf('\n')) >= 0) {
        const QByteArray raw = m_readBuffer.left(nl).trimmed();
        m_readBuffer.remove(0, nl + 1);
        if (raw.isEmpty())
            continue;
        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(raw, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject())
            continue;
        handleDaemonMessage(doc.object());
    }
}

void GamepadManager::handleDaemonMessage(const QJsonObject &obj)
{
    const QString event = obj.value(QStringLiteral("event")).toString();

    if (event == QStringLiteral("action")) {
        m_lastEvdevActionMs = QDateTime::currentMSecsSinceEpoch();
        const QString source = obj.value(QStringLiteral("source")).toString();
        if (!source.isEmpty() && m_activeDeviceType != source) {
            m_activeDeviceType = source;
            emit activeDeviceChanged();
        }
        emitAction(obj.value(QStringLiteral("action")).toString());
        return;
    }

    if (event == QStringLiteral("key_state")) {
        m_lastEvdevActionMs = QDateTime::currentMSecsSinceEpoch();
        emit keyStateChanged(obj.value(QStringLiteral("action")).toString(),
                             obj.value(QStringLiteral("pressed")).toBool());
        return;
    }

    if (event == QStringLiteral("stick")) {
        m_stickX = obj.value(QStringLiteral("x")).toDouble();
        m_stickY = obj.value(QStringLiteral("y")).toDouble();
        if (qAbs(m_stickX) > 0.16 || qAbs(m_stickY) > 0.16) {
            m_lastEvdevActionMs = QDateTime::currentMSecsSinceEpoch();
            if (m_activeDeviceType != QStringLiteral("gamepad")) {
                m_activeDeviceType = QStringLiteral("gamepad");
                emit activeDeviceChanged();
            }
        }
        emit stickMoved(m_stickX, m_stickY);
        return;
    }

    if (event == QStringLiteral("right_stick")) {
        m_rstickX = obj.value(QStringLiteral("x")).toDouble();
        m_rstickY = obj.value(QStringLiteral("y")).toDouble();
        if (qAbs(m_rstickX) > 0.16 || qAbs(m_rstickY) > 0.16) {
            m_lastEvdevActionMs = QDateTime::currentMSecsSinceEpoch();
            if (m_activeDeviceType != QStringLiteral("gamepad")) {
                m_activeDeviceType = QStringLiteral("gamepad");
                emit activeDeviceChanged();
            }
        }
        emit rightStickMoved(m_rstickX, m_rstickY);
        return;
    }

    if (event == QStringLiteral("devices")) {
        const bool hadGamepad = m_gamepadConnected;
        const bool hadRemote = m_remoteConnected;
        const bool hadMedia = m_evdevHandlesMediaKeys;
        const bool hadAny = hadGamepad || hadRemote;

        const QVariantList nextDevices = obj.value(QStringLiteral("devices")).toArray().toVariantList();
        const bool listChanged = (m_devices != nextDevices);
        m_devices = nextDevices;
        m_gamepadConnected = obj.value(QStringLiteral("gamepad_connected")).toBool();
        m_remoteConnected = obj.value(QStringLiteral("remote_connected")).toBool();
        m_evdevHandlesMediaKeys = obj.value(QStringLiteral("handles_media_keys")).toBool();

        const QString nextType = obj.value(QStringLiteral("active_device_type")).toString(QStringLiteral("unknown"));
        const QString nextName = obj.value(QStringLiteral("active_device_name")).toString();
        const QString nextPath = obj.value(QStringLiteral("active_device_path")).toString();
        const bool activeChanged = (nextType != m_activeDeviceType
                                    || nextName != m_activeDeviceName
                                    || nextPath != m_activeDevicePath);
        if (activeChanged && !(nextType == QStringLiteral("unknown")
                               && m_activeDeviceType == QStringLiteral("keyboard_mouse"))) {
            m_activeDeviceType = nextType;
            m_activeDeviceName = nextName;
            m_activeDevicePath = nextPath;
            emit activeDeviceChanged();
        }
        if (hadAny != (m_gamepadConnected || m_remoteConnected))
            emit connectionChanged();
        if (listChanged || hadGamepad != m_gamepadConnected || hadRemote != m_remoteConnected
                || hadMedia != m_evdevHandlesMediaKeys || activeChanged)
            emit devicesChanged();
        return;
    }

    if (event == QStringLiteral("hardware_snapshot")) {
        m_hardwareDevices = obj.value(QStringLiteral("devices")).toArray().toVariantList();
        const QString source = obj.value(QStringLiteral("hotplug_source")).toString();
        if (!source.isEmpty())
            m_hotplugSource = source;
        emit hardwareDevicesChanged();
        return;
    }

    if (event == QStringLiteral("device_event")) {
        const QString action = obj.value(QStringLiteral("action")).toString();
        const QString subsystem = obj.value(QStringLiteral("subsystem")).toString();
        const QString devpath = obj.value(QStringLiteral("devpath")).toString();
        const QString devnode = obj.value(QStringLiteral("devnode")).toString();
        emit hardwareChanged(subsystem, action, devpath, devnode);
        if (subsystem == QStringLiteral("sound"))
            emit audioDevicesHotplugged();
        else if (subsystem == QStringLiteral("block"))
            emit storageHotplugged();
        else if (subsystem == QStringLiteral("drm"))
            emit displayHotplugged();
        return;
    }

    if (event == QStringLiteral("audio_state")) {
        emit audioStateUpdated(
            obj.value(QStringLiteral("backend")).toString(),
            obj.value(QStringLiteral("volume")).toInt(),
            obj.value(QStringLiteral("muted")).toBool(),
            static_cast<quint64>(obj.value(QStringLiteral("seq")).toDouble()));
        return;
    }

    if (event == QStringLiteral("audio_error")) {
        emit audioErrorOccurred(obj.value(QStringLiteral("message")).toString());
        return;
    }

    if (event == QStringLiteral("input_profile_resolved")) {
        emit inputProfileResolved(
            obj.value(QStringLiteral("app_id")).toString(),
            obj.value(QStringLiteral("mode")).toString(),
            obj.value(QStringLiteral("prompt_required")).toBool(),
            obj.value(QStringLiteral("is_saved")).toBool(),
            obj.value(QStringLiteral("is_native_gamepad")).toBool(),
            obj.value(QStringLiteral("reason")).toString(),
            obj.value(QStringLiteral("back_strategy")).toString());
        return;
    }

    if (event == QStringLiteral("input_profile_updated")) {
        emit inputProfileUpdated(
            obj.value(QStringLiteral("app_id")).toString(),
            obj.value(QStringLiteral("mode")).toString(),
            obj.value(QStringLiteral("is_saved")).toBool());
        return;
    }

    if (event == QStringLiteral("input_profiles_snapshot")) {
        QVariantMap profiles = obj.value(QStringLiteral("profiles")).toObject().toVariantMap();
        QStringList whitelist;
        const QJsonArray wl = obj.value(QStringLiteral("custom_gamepad_whitelist")).toArray();
        for (const QJsonValue &v : wl) {
            if (v.isString())
                whitelist.append(v.toString());
        }
        emit inputProfilesSnapshot(
            obj.value(QStringLiteral("path")).toString(),
            profiles,
            whitelist);
        return;
    }

    if (event == QStringLiteral("virtual_pointer_status")) {
        emit virtualPointerStatusChanged(
            obj.value(QStringLiteral("enabled")).toBool(),
            obj.value(QStringLiteral("active")).toBool(),
            obj.value(QStringLiteral("mode")).toString(),
            obj.value(QStringLiteral("app_id")).toString(),
            obj.value(QStringLiteral("uinput_ready")).toBool(),
            obj.value(QStringLiteral("grabbed")).toBool(),
            obj.value(QStringLiteral("error")).toString(),
            obj.value(QStringLiteral("back_strategy")).toString(),
            obj.value(QStringLiteral("keyboard_ready")).toBool());
        return;
    }

    if (event == QStringLiteral("managed_apps_snapshot")) {
        QVariantList apps;
        const QJsonArray arr = obj.value(QStringLiteral("apps")).toArray();
        for (const QJsonValue &v : arr) {
            if (v.isObject())
                apps.append(v.toObject().toVariantMap());
        }
        QVariantList tasks;
        const QJsonArray tarr = obj.value(QStringLiteral("tasks")).toArray();
        for (const QJsonValue &v : tarr) {
            if (v.isObject())
                tasks.append(v.toObject().toVariantMap());
        }
        emit managedAppsSnapshot(apps, tasks);
        return;
    }

    if (event == QStringLiteral("managed_app_exited")) {
        emit managedAppExited(
            static_cast<qint64>(obj.value(QStringLiteral("pid")).toDouble()),
            obj.value(QStringLiteral("app_id")).toString(),
            obj.value(QStringLiteral("signal_used")).toString());
        return;
    }

    if (event == QStringLiteral("input_control_snapshot")) {
        m_controlConfigPath = obj.value(QStringLiteral("path")).toString();
        const QJsonObject cfg = obj.value(QStringLiteral("config")).toObject();
        m_swapAb = cfg.value(QStringLiteral("swap_ab")).toBool(false);
        m_reserveGuideForSteam = cfg.value(QStringLiteral("reserve_guide_for_steam")).toBool(false);
        const QJsonObject eff = obj.value(QStringLiteral("effective_bindings")).toObject();
        if (!eff.isEmpty())
            m_effectiveBindings = eff.toVariantMap();
        emit controlConfigChanged();
        return;
    }

    if (event == QStringLiteral("key_binding_result")) {
        emit keyBindingResult(
            obj.value(QStringLiteral("ok")).toBool(),
            obj.value(QStringLiteral("device_type")).toString(),
            obj.value(QStringLiteral("action")).toString(),
            obj.value(QStringLiteral("key")).toString(),
            obj.value(QStringLiteral("error_code")).toString(),
            obj.value(QStringLiteral("message")).toString(),
            obj.value(QStringLiteral("conflict_action")).toString());
        return;
    }

    if (event == QStringLiteral("key_capture_state")) {
        QVariantMap st;
        st.insert(QStringLiteral("active"), obj.value(QStringLiteral("active")).toBool());
        st.insert(QStringLiteral("deviceType"), obj.value(QStringLiteral("device_type")).toString());
        st.insert(QStringLiteral("action"), obj.value(QStringLiteral("action")).toString());
        st.insert(QStringLiteral("capturedKey"), obj.value(QStringLiteral("captured_key")).toString());
        st.insert(QStringLiteral("conflictAction"), obj.value(QStringLiteral("conflict_action")).toString());
        st.insert(QStringLiteral("reason"), obj.value(QStringLiteral("reason")).toString());
        m_keyCaptureState = st;
        emit keyCaptureStateChanged();
        return;
    }
}

void GamepadManager::emitAction(const QString &action)
{
    if (action == QStringLiteral("UP")) emit dpadUp();
    else if (action == QStringLiteral("DOWN")) emit dpadDown();
    else if (action == QStringLiteral("LEFT")) emit dpadLeft();
    else if (action == QStringLiteral("RIGHT")) emit dpadRight();
    else if (action == QStringLiteral("A")) emit buttonA();
    else if (action == QStringLiteral("B")) emit buttonB();
    else if (action == QStringLiteral("X")) emit buttonX();
    else if (action == QStringLiteral("Y")) emit buttonY();
    else if (action == QStringLiteral("L1")) emit buttonL1();
    else if (action == QStringLiteral("R1")) emit buttonR1();
    else if (action == QStringLiteral("HOME")) emit buttonHome();
    else if (action == QStringLiteral("OPEN_MULTITASK")) emit openMultitask();
    else if (action == QStringLiteral("GUIDE")) emit buttonGuide();
    else if (action == QStringLiteral("GUIDE_DOUBLE")) emit openMultitask();
    else if (action == QStringLiteral("POWER")) emit powerPressed();
    else if (action == QStringLiteral("MENU")) emit menuPressed();
    else if (action == QStringLiteral("VOL+")) emit volumeUp();
    else if (action == QStringLiteral("VOL-")) emit volumeDown();
    else if (action == QStringLiteral("MUTE")) emit mutePressed();
    else if (action == QStringLiteral("PLAYPAUSE")) emit playPausePressed();
}

void GamepadManager::refreshControlConfig()
{
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("get_input_control_config")}});
}

void GamepadManager::setControlOption(const QString &key, bool value)
{
    if (isDaemonRunning()) {
        sendCommand(QJsonObject{
            {QStringLiteral("cmd"), QStringLiteral("set_control_option")},
            {QStringLiteral("key"), key},
            {QStringLiteral("value"), value}
        });
        return;
    }
    // Fallback for daemon-less tests/previews.
    if (key == QStringLiteral("swap_ab")) {
        m_swapAb = value;
        QVariantMap gp = m_effectiveBindings.value(QStringLiteral("gamepad")).toMap();
        gp.insert(QStringLiteral("confirm"), value ? QStringLiteral("B") : QStringLiteral("A"));
        gp.insert(QStringLiteral("back"), value ? QStringLiteral("A") : QStringLiteral("B"));
        m_effectiveBindings.insert(QStringLiteral("gamepad"), gp);
        emit controlConfigChanged();
    } else if (key == QStringLiteral("reserve_guide_for_steam")) {
        m_reserveGuideForSteam = value;
        emit controlConfigChanged();
    }
}

void GamepadManager::setKeyBinding(const QString &deviceType,
                                   const QString &action,
                                   const QString &key,
                                   bool overwrite)
{
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("set_key_binding")},
        {QStringLiteral("device_type"), deviceType},
        {QStringLiteral("action"), action},
        {QStringLiteral("key"), key},
        {QStringLiteral("overwrite"), overwrite}
    });
}

void GamepadManager::resetDeviceBindings(const QString &deviceType)
{
    if (isDaemonRunning()) {
        sendCommand(QJsonObject{
            {QStringLiteral("cmd"), QStringLiteral("reset_device_bindings")},
            {QStringLiteral("device_type"), deviceType}
        });
        return;
    }
    if (deviceType == QStringLiteral("gamepad")) {
        m_swapAb = false;
        m_reserveGuideForSteam = false;
    }
    seedDefaultBindings();
    emit controlConfigChanged();
}

void GamepadManager::startKeyCapture(const QString &deviceType, const QString &action)
{
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("start_key_capture")},
        {QStringLiteral("device_type"), deviceType},
        {QStringLiteral("action"), action}
    });
}

void GamepadManager::cancelKeyCapture()
{
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("cancel_key_capture")}});
}

void GamepadManager::submitExternalCaptureKey(const QString &deviceType, const QString &key)
{
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("submit_external_capture_key")},
        {QStringLiteral("device_type"), deviceType},
        {QStringLiteral("key"), key}
    });
}

QString GamepadManager::bindingFor(const QString &deviceType, const QString &action) const
{
    QString normDev = deviceType;
    if (normDev == QStringLiteral("keyboardMouse"))
        normDev = QStringLiteral("keyboard_mouse");
    const QVariantMap map = m_effectiveBindings.value(normDev).toMap();
    return map.value(action).toString();
}

bool GamepadManager::hasBinding(const QString &deviceType, const QString &action) const
{
    return !bindingFor(deviceType, action).trimmed().isEmpty();
}

void GamepadManager::rescanDevices()
{
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("rescan")}});
}

void GamepadManager::refreshHardwareDevices()
{
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("get_hardware_devices")}});
}

bool GamepadManager::requestToggleMute()
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("audio_toggle_mute")}});
    return true;
}

bool GamepadManager::requestAdjustVolume(int delta)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("audio_adjust_volume")},
        {QStringLiteral("delta"), delta}
    });
    return true;
}

bool GamepadManager::requestSetVolume(int level)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("audio_set_volume")},
        {QStringLiteral("level"), level}
    });
    return true;
}

bool GamepadManager::requestRefreshAudio()
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("audio_refresh")}});
    return true;
}

bool GamepadManager::requestResolveInputProfile(const QString &appId,
                                                const QString &desktopFile,
                                                const QString &categories,
                                                const QString &execCmd)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("resolve_input_profile")},
        {QStringLiteral("app_id"), appId},
        {QStringLiteral("desktop_file"), desktopFile},
        {QStringLiteral("categories"), categories},
        {QStringLiteral("exec_cmd"), execCmd}
    });
    return true;
}

bool GamepadManager::requestSetInputProfile(const QString &appId, const QString &mode)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("set_input_profile")},
        {QStringLiteral("app_id"), appId},
        {QStringLiteral("mode"), mode}
    });
    return true;
}

bool GamepadManager::requestGetInputProfiles()
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("get_input_profiles")}});
    return true;
}

bool GamepadManager::requestSetInputMode(const QString &appId,
                                         const QString &mode,
                                         bool pointerActive,
                                         bool overlayActive)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("set_input_mode")},
        {QStringLiteral("app_id"), appId},
        {QStringLiteral("mode"), mode},
        {QStringLiteral("pointer_active"), pointerActive},
        {QStringLiteral("overlay_active"), overlayActive}
    });
    return true;
}

bool GamepadManager::requestInjectPointerMove(int dx, int dy)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("inject_pointer_move")},
        {QStringLiteral("dx"), dx},
        {QStringLiteral("dy"), dy}
    });
    return true;
}

bool GamepadManager::requestRegisterManagedApp(qint64 pid,
                                               const QString &appId,
                                               const QString &displayName,
                                               const QString &icon,
                                               const QString &desktopFile)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("register_managed_app")},
        {QStringLiteral("pid"), static_cast<double>(pid)},
        {QStringLiteral("app_id"), appId},
        {QStringLiteral("display_name"), displayName},
        {QStringLiteral("icon"), icon},
        {QStringLiteral("desktop_file"), desktopFile}
    });
    return true;
}

bool GamepadManager::requestUnregisterManagedApp(qint64 pid, const QString &appId)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("unregister_managed_app")},
        {QStringLiteral("pid"), static_cast<double>(pid)},
        {QStringLiteral("app_id"), appId}
    });
    return true;
}

bool GamepadManager::requestMarkAppForeground(const QString &appId)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("mark_app_foreground")},
        {QStringLiteral("app_id"), appId}
    });
    return true;
}

bool GamepadManager::requestTerminateManagedApp(qint64 pid, const QString &appId, int graceMs)
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("terminate_managed_app")},
        {QStringLiteral("pid"), static_cast<double>(pid)},
        {QStringLiteral("app_id"), appId},
        {QStringLiteral("grace_ms"), graceMs}
    });
    return true;
}

bool GamepadManager::requestSyncExternalWindows(const QVariantList &windows)
{
    if (!isDaemonRunning())
        return false;
    QJsonArray arr;
    for (const QVariant &v : windows) {
        const QVariantMap m = v.toMap();
        arr.append(QJsonObject{
            {QStringLiteral("app_id"), m.value(QStringLiteral("appId")).toString()},
            {QStringLiteral("title"), m.value(QStringLiteral("title")).toString()},
            {QStringLiteral("activated"), m.value(QStringLiteral("activated")).toBool()},
            {QStringLiteral("minimized"), m.value(QStringLiteral("minimized")).toBool()}
        });
    }
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("sync_external_windows")},
        {QStringLiteral("windows"), arr}
    });
    return true;
}

bool GamepadManager::requestListManagedApps()
{
    if (!isDaemonRunning())
        return false;
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("list_managed_apps")}});
    return true;
}

void GamepadManager::reportHumanInput(bool isMouseMove)
{
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    // 迟滞保护：仅对手柄/遥控器活跃 200ms 内的纯鼠标微动做防抖；真实按键/点击立即切换。
    if (isMouseMove && m_lastEvdevActionMs > 0 && (now - m_lastEvdevActionMs) < 200)
        return;
    if (isMouseMove && (now - m_lastHumanReportMs) < 120)
        return;
    m_lastHumanReportMs = now;
    if (m_activeDeviceType == QStringLiteral("keyboard_mouse"))
        return;
    m_activeDeviceType = QStringLiteral("keyboard_mouse");
    // 同步至纯 Rust 守护进程，确保下次手柄按键（含虚拟指针模式）能立即切回 gamepad。
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("note_external_input")},
        {QStringLiteral("device_type"), QStringLiteral("keyboard_mouse")}
    });
    emit activeDeviceChanged();
}

void GamepadManager::simulateStick(qreal x, qreal y)
{
    m_stickX = qBound<qreal>(-1.0, x, 1.0);
    m_stickY = qBound<qreal>(-1.0, y, 1.0);
    emit stickMoved(m_stickX, m_stickY);
}

void GamepadManager::simulateRightStick(qreal x, qreal y)
{
    m_rstickX = qBound<qreal>(-1.0, x, 1.0);
    m_rstickY = qBound<qreal>(-1.0, y, 1.0);
    emit rightStickMoved(m_rstickX, m_rstickY);
}

void GamepadManager::simulateButton(const QString &btn)
{
    if (m_activeDeviceType != QStringLiteral("gamepad")) {
        m_activeDeviceType = QStringLiteral("gamepad");
        m_activeDeviceName = QStringLiteral("Simulated Gamepad");
        m_activeDevicePath = QStringLiteral("simulated:gamepad");
        emit activeDeviceChanged();
    }
    const QString b = btn.toUpper();
    if (b == QStringLiteral("A") || b == QStringLiteral("SELECT") || b == QStringLiteral("ENTER")) emit buttonA();
    else if (b == QStringLiteral("B") || b == QStringLiteral("BACK") || b == QStringLiteral("ESCAPE")) emit buttonB();
    else if (b == QStringLiteral("X") || b == QStringLiteral("MENU")) emit buttonX();
    else if (b == QStringLiteral("Y") || b == QStringLiteral("DRAWER")) emit buttonY();
    else if (b == QStringLiteral("L1") || b == QStringLiteral("LB")) emit buttonL1();
    else if (b == QStringLiteral("R1") || b == QStringLiteral("RB")) emit buttonR1();
    else if (b == QStringLiteral("GUIDE") || b == QStringLiteral("OPEN_MULTITASK")
             || b == QStringLiteral("GUIDE_DOUBLE") || b == QStringLiteral("TASK_SWITCHER")
             || b == QStringLiteral("VIEW")) emit openMultitask();
    else if (b == QStringLiteral("HOME")) emit buttonHome();
    else if (b == QStringLiteral("POWER")) emit powerPressed();
    else if (b == QStringLiteral("R3") || b == QStringLiteral("MUTE")) emit mutePressed();
    else if (b == QStringLiteral("LT") || b == QStringLiteral("VOL-")) emit volumeDown();
    else if (b == QStringLiteral("RT") || b == QStringLiteral("VOL+")) emit volumeUp();
    else if (b == QStringLiteral("LEFT")) emit dpadLeft();
    else if (b == QStringLiteral("RIGHT")) emit dpadRight();
    else if (b == QStringLiteral("UP")) emit dpadUp();
    else if (b == QStringLiteral("DOWN")) emit dpadDown();
}

void GamepadManager::simulateRemoteButton(const QString &btn)
{
    m_activeDeviceType = QStringLiteral("remote");
    m_activeDeviceName = QStringLiteral("Simulated Remote");
    m_activeDevicePath = QStringLiteral("simulated:remote");
    emit activeDeviceChanged();

    const QString b = btn.toUpper();
    if (b == QStringLiteral("OK") || b == QStringLiteral("A") || b == QStringLiteral("ENTER")) emit buttonA();
    else if (b == QStringLiteral("BACK") || b == QStringLiteral("B")) emit buttonB();
    else if (b == QStringLiteral("MENU")) emit buttonX();
    else if (b == QStringLiteral("HOME")) emit buttonHome();
    else if (b == QStringLiteral("APPSELECT") || b == QStringLiteral("OPEN_MULTITASK")
             || b == QStringLiteral("TASK_SWITCHER")) emit openMultitask();
    else if (b == QStringLiteral("POWER")) emit powerPressed();
    else if (b == QStringLiteral("UP")) emit dpadUp();
    else if (b == QStringLiteral("DOWN")) emit dpadDown();
    else if (b == QStringLiteral("LEFT")) emit dpadLeft();
    else if (b == QStringLiteral("RIGHT")) emit dpadRight();
    else if (b == QStringLiteral("VOLUMEUP") || b == QStringLiteral("VOL+")) emit volumeUp();
    else if (b == QStringLiteral("VOLUMEDOWN") || b == QStringLiteral("VOL-")) emit volumeDown();
    else if (b == QStringLiteral("MUTE")) emit mutePressed();
    else if (b == QStringLiteral("PLAYPAUSE")) emit playPausePressed();
}
