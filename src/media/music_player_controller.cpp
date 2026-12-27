#include "music_player_controller.h"
#include "mpv_backend.h"
#include <QCoreApplication>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QUrl>

MusicPlayerController::MusicPlayerController(QObject *parent)
    : QObject(parent)
    , m_tickTimer(new QTimer(this))
{
    m_tickTimer->setInterval(120);
    connect(m_tickTimer, &QTimer::timeout, this, &MusicPlayerController::onTick);

    m_serviceRestartTimer = new QTimer(this);
    m_serviceRestartTimer->setSingleShot(true);
    connect(m_serviceRestartTimer, &QTimer::timeout, this, [this]() {
        if (!m_shuttingDown && (!m_serviceProcess || m_serviceProcess->state() != QProcess::Running)) {
            qInfo() << "[MusicPlayerController] 正在自动恢复 aetheris-music-service (尝试"
                    << m_serviceRestartAttempts << ")";
            startLibraryService();
        }
    });

    initMpvBackend();
    startLibraryService();
    qInfo() << "[MusicPlayerController] 本地音乐播放控制器已就绪 (libmpv="
            << (m_mpvLibLoaded ? "已加载" : "不可用，回退为状态机时钟")
            << ", music-service=" << (m_libraryServiceReady ? "已启动" : "未找到二进制") << ")";
}

MusicPlayerController::~MusicPlayerController()
{
    m_shuttingDown = true;
    if (m_serviceRestartTimer)
        m_serviceRestartTimer->stop();
    m_tickTimer->stop();
    if (m_serviceProcess) {
        m_serviceProcess->closeWriteChannel();
        if (!m_serviceProcess->waitForFinished(800)) {
            m_serviceProcess->terminate();
            m_serviceProcess->waitForFinished(400);
        }
    }
    destroyMpvHandle();
}

void MusicPlayerController::initMpvBackend()
{
    MpvBackend &backend = MpvBackend::instance();
    if (!backend.isLoaded()) {
        m_hasAudioOutput = false;
        emit audioOutputChanged();
        return;
    }
    m_mpvHandle = backend.create();
    if (!m_mpvHandle) {
        m_hasAudioOutput = false;
        emit audioOutputChanged();
        return;
    }
    // 纯音频解码管线：不创建视频输出窗口
    backend.setOptionString(m_mpvHandle, "vo", "null");
    backend.setOptionString(m_mpvHandle, "vid", "no");
    backend.setOptionString(m_mpvHandle, "audio-client-name", "Aetheris-Music");
    backend.setOptionString(m_mpvHandle, "gapless-audio", "yes");
    backend.setOptionString(m_mpvHandle, "volume-max", "100");
    backend.setOptionString(m_mpvHandle, "keep-open", "no");

    if (backend.initialize(m_mpvHandle) >= 0) {
        m_mpvLibLoaded = true;
        applyAudioFilters();
        qInfo() << "[MusicPlayerController] libmpv 纯音频引擎实例化成功";
    } else {
        backend.destroy(m_mpvHandle);
        m_mpvHandle = nullptr;
        m_hasAudioOutput = false;
        emit audioOutputChanged();
    }
}

void MusicPlayerController::destroyMpvHandle()
{
    if (m_mpvHandle) {
        MpvBackend::instance().commandString(m_mpvHandle, "stop");
        MpvBackend::instance().destroy(m_mpvHandle);
        m_mpvHandle = nullptr;
    }
}

QString MusicPlayerController::findMusicServiceBinary() const
{
    const QString envBin = qEnvironmentVariable("AETHERIS_MUSIC_SERVICE_BIN");
    if (!envBin.isEmpty() && QFileInfo::exists(envBin))
        return envBin;

    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList candidates = {
        appDir + QStringLiteral("/aetheris-music-service"),
        appDir + QStringLiteral("/../target/release/aetheris-music-service"),
        appDir + QStringLiteral("/../target/debug/aetheris-music-service"),
        QStringLiteral("/usr/bin/aetheris-music-service"),
        QStandardPaths::findExecutable(QStringLiteral("aetheris-music-service")),
    };
    for (const QString &candidate : candidates) {
        if (!candidate.isEmpty() && QFileInfo::exists(candidate))
            return candidate;
    }
    return QString();
}

void MusicPlayerController::startLibraryService()
{
    if (m_serviceProcess) {
        m_serviceProcess->kill();
        m_serviceProcess->deleteLater();
        m_serviceProcess = nullptr;
    }
    m_serviceBuffer.clear();
    const QString binary = findMusicServiceBinary();
    if (binary.isEmpty()) {
        m_libraryServiceReady = false;
        emit libraryServiceReadyChanged();
        qWarning() << "[MusicPlayerController] 未找到 Rust 本地音乐服务二进制 aetheris-music-service";
        return;
    }
    m_serviceProcess = new QProcess(this);
    m_serviceProcess->setProgram(binary);
    m_serviceProcess->setProcessChannelMode(QProcess::SeparateChannels);
    connect(m_serviceProcess, &QProcess::readyReadStandardOutput,
            this, &MusicPlayerController::onServiceStdout);
    connect(m_serviceProcess, &QProcess::errorOccurred, this, [this](QProcess::ProcessError err) {
        m_libraryServiceReady = false;
        emit libraryServiceReadyChanged();
        if (!m_shuttingDown && err == QProcess::Crashed && m_serviceRestartTimer && m_serviceRestartAttempts < 5) {
            const int delayMs = qMin(8000, 500 * (1 << m_serviceRestartAttempts));
            ++m_serviceRestartAttempts;
            m_serviceRestartTimer->start(delayMs);
        }
    });
    connect(m_serviceProcess, qOverload<int, QProcess::ExitStatus>(&QProcess::finished),
            this, [this](int exitCode, QProcess::ExitStatus status) {
        m_libraryServiceReady = false;
        emit libraryServiceReadyChanged();
        if (!m_shuttingDown && (status == QProcess::CrashExit || exitCode != 0)
                && m_serviceRestartTimer && m_serviceRestartAttempts < 5) {
            const int delayMs = qMin(8000, 500 * (1 << m_serviceRestartAttempts));
            ++m_serviceRestartAttempts;
            qWarning() << "[MusicPlayerController] aetheris-music-service 异常退出 (code="
                       << exitCode << ")，将在" << delayMs << "ms 后自动拉起";
            m_serviceRestartTimer->start(delayMs);
        }
    });
    m_serviceProcess->start();
    m_libraryServiceReady = m_serviceProcess->waitForStarted(1500);
    if (m_libraryServiceReady) {
        m_serviceRestartAttempts = 0;
        qInfo() << "[MusicPlayerController] 已连接 Rust 音乐服务:" << binary;
    }
    emit libraryServiceReadyChanged();
}

void MusicPlayerController::restartLibraryService()
{
    startLibraryService();
}

void MusicPlayerController::sendLibraryRequest(int requestId, const QString &method, const QString &paramsJson)
{
    if (!m_serviceProcess || m_serviceProcess->state() != QProcess::Running) {
        startLibraryService();
    }
    if (!m_serviceProcess || m_serviceProcess->state() != QProcess::Running) {
        const QString err = QStringLiteral("{\"id\":%1,\"ok\":false,\"error\":\"本地音乐服务进程不可用\"}")
                                .arg(requestId);
        emit libraryResponse(requestId, err);
        return;
    }
    QJsonObject paramsObj;
    if (!paramsJson.isEmpty()) {
        const QJsonDocument doc = QJsonDocument::fromJson(paramsJson.toUtf8());
        if (doc.isObject())
            paramsObj = doc.object();
    }
    QJsonObject envelope;
    envelope.insert(QStringLiteral("id"), requestId);
    envelope.insert(QStringLiteral("method"), method);
    envelope.insert(QStringLiteral("params"), paramsObj);
    const QByteArray line = QJsonDocument(envelope).toJson(QJsonDocument::Compact) + '\n';
    m_serviceProcess->write(line);
}

void MusicPlayerController::onServiceStdout()
{
    if (!m_serviceProcess)
        return;
    m_serviceBuffer.append(m_serviceProcess->readAllStandardOutput());
    while (true) {
        const int idx = m_serviceBuffer.indexOf('\n');
        if (idx < 0)
            break;
        const QByteArray line = m_serviceBuffer.left(idx).trimmed();
        m_serviceBuffer.remove(0, idx + 1);
        if (line.isEmpty())
            continue;
        int requestId = -1;
        const QJsonDocument doc = QJsonDocument::fromJson(line);
        if (doc.isObject())
            requestId = doc.object().value(QStringLiteral("id")).toInt(-1);
        emit libraryResponse(requestId, QString::fromUtf8(line));
    }
}

QString MusicPlayerController::mpvProperty(const char *name) const
{
    if (!m_mpvHandle)
        return QString();
    char *val = MpvBackend::instance().getPropertyString(m_mpvHandle, name);
    if (!val)
        return QString();
    QString ret = QString::fromUtf8(val);
    MpvBackend::instance().freeString(val);
    return ret;
}

void MusicPlayerController::load(const QVariant &track)
{
    const QVariantMap trackMap = track.toMap();
    m_currentTitle = trackMap.value(QStringLiteral("title")).toString();
    m_currentArtist = trackMap.value(QStringLiteral("artist")).toString();
    m_lastError.clear();
    m_sawMediaActive = false;

    const int durMs = trackMap.value(QStringLiteral("duration_ms")).toInt();
    const int durSec = durMs > 0 ? (durMs / 1000) : trackMap.value(QStringLiteral("durationSec")).toInt();
    m_durationSec = qMax(0, durSec);
    emit durationChanged();

    m_positionSec = 0;
    m_positionMs = 0;
    m_isPlaying = false;
    m_isPaused = false;
    emit isPlayingChanged();
    emit isPausedChanged();
    emit positionChanged();
    emit positionMsChanged();
    emit mediaChanged();

    QString targetMedia = trackMap.value(QStringLiteral("streamUrl")).toString();
    if (targetMedia.isEmpty())
        targetMedia = trackMap.value(QStringLiteral("path")).toString();
    if (targetMedia.startsWith(QStringLiteral("file://")))
        targetMedia = QUrl(targetMedia).toLocalFile();
    m_currentPath = targetMedia;

    m_usingNativeMpv = false;
    if (targetMedia.isEmpty()) {
        m_lastError = QStringLiteral("曲目缺少可播放路径");
        emit errorOccurred(m_lastError);
        return;
    }

    const bool isValidRemote = targetMedia.startsWith(QStringLiteral("http://"))
        || targetMedia.startsWith(QStringLiteral("https://"));
    const bool isValidLocal = QFile::exists(targetMedia);
    if (!isValidRemote && !isValidLocal) {
        m_lastError = QStringLiteral("音频文件不存在或无法访问");
        emit errorOccurred(m_lastError);
        return;
    }

    if (m_mpvHandle) {
        QString escaped = targetMedia;
        escaped.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
        escaped.replace(QLatin1Char('"'), QStringLiteral("\\\""));
        const QString cmd = QStringLiteral("loadfile \"%1\" replace").arg(escaped);
        const int ret = MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
        if (ret >= 0) {
            m_usingNativeMpv = true;
            MpvBackend::instance().commandString(m_mpvHandle, "set pause yes");
            const QString volCmd = QStringLiteral("set volume %1").arg(m_isMuted ? 0 : m_volume);
            MpvBackend::instance().commandString(m_mpvHandle, volCmd.toUtf8().constData());
        } else {
            m_lastError = QStringLiteral("libmpv 无法加载该音频文件");
            emit errorOccurred(m_lastError);
        }
    }

    qInfo() << "[MusicPlayerController] 载入曲目:" << m_currentTitle << "-" << m_currentArtist
            << "(后端=" << (m_usingNativeMpv ? "libmpv" : "状态机时钟") << ")";
}

void MusicPlayerController::play()
{
    m_isPlaying = true;
    m_isPaused = false;
    if (m_mpvHandle && m_usingNativeMpv) {
        MpvBackend::instance().commandString(m_mpvHandle, "set pause no");
    }
    m_tickTimer->start();
    emit isPlayingChanged();
    emit isPausedChanged();
}

void MusicPlayerController::pause()
{
    m_isPaused = true;
    if (m_mpvHandle && m_usingNativeMpv) {
        MpvBackend::instance().commandString(m_mpvHandle, "set pause yes");
    }
    emit isPausedChanged();
}

void MusicPlayerController::stop()
{
    m_isPlaying = false;
    m_isPaused = false;
    m_positionSec = 0;
    m_positionMs = 0;
    m_sawMediaActive = false;
    if (m_mpvHandle && m_usingNativeMpv) {
        MpvBackend::instance().commandString(m_mpvHandle, "stop");
    }
    m_tickTimer->stop();
    emit isPlayingChanged();
    emit isPausedChanged();
    emit positionChanged();
    emit positionMsChanged();
}

void MusicPlayerController::seek(int positionSec)
{
    m_positionSec = m_durationSec > 0 ? qBound(0, positionSec, m_durationSec) : qMax(0, positionSec);
    m_positionMs = static_cast<qint64>(m_positionSec) * 1000;
    if (m_mpvHandle && m_usingNativeMpv) {
        const QString cmd = QStringLiteral("seek %1 absolute").arg(m_positionSec);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit positionChanged();
    emit positionMsChanged();
}

void MusicPlayerController::setVolume(int volume)
{
    m_volume = qBound(0, volume, 100);
    if (m_isMuted && m_volume > 0)
        m_isMuted = false;
    if (m_mpvHandle) {
        const QString cmd = QStringLiteral("set volume %1").arg(m_isMuted ? 0 : m_volume);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit volumeChanged();
}

void MusicPlayerController::setMuted(bool muted)
{
    m_isMuted = muted;
    if (m_mpvHandle) {
        const QString cmd = QStringLiteral("set mute %1").arg(m_isMuted ? QStringLiteral("yes") : QStringLiteral("no"));
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit volumeChanged();
}

void MusicPlayerController::onTick()
{
    if (!m_isPlaying || m_isPaused)
        return;

    if (m_usingNativeMpv && m_mpvHandle) {
        const QString idleStr = mpvProperty("idle-active");
        const QString posStr = mpvProperty("time-pos");
        const QString durStr = mpvProperty("duration");
        const QString eofStr = mpvProperty("eof-reached");

        bool ok = false;
        const double posVal = posStr.toDouble(&ok);
        if (ok && posVal >= 0.0) {
            m_sawMediaActive = true;
            const qint64 nextMs = static_cast<qint64>(posVal * 1000.0);
            const int nextSec = static_cast<int>(posVal);
            if (nextMs != m_positionMs) {
                m_positionMs = nextMs;
                emit positionMsChanged();
            }
            if (nextSec != m_positionSec) {
                m_positionSec = nextSec;
                emit positionChanged();
            }
        }

        const double durVal = durStr.toDouble(&ok);
        if (ok && durVal > 0.0 && static_cast<int>(durVal) != m_durationSec) {
            m_durationSec = static_cast<int>(durVal);
            emit durationChanged();
        }

        if (eofStr == QStringLiteral("yes")
            || (m_sawMediaActive && idleStr == QStringLiteral("yes"))) {
            m_sawMediaActive = false;
            m_positionSec = m_durationSec;
            m_positionMs = static_cast<qint64>(m_durationSec) * 1000;
            emit positionChanged();
            emit positionMsChanged();
            emit playbackEnded();
            return;
        }
        return;
    }

    // libmpv 不可用时的状态机时钟步进（确保 UI / 歌词同步可验证）
    m_positionMs += 120;
    emit positionMsChanged();
    const int nextSec = static_cast<int>(m_positionMs / 1000);
    if (nextSec != m_positionSec) {
        m_positionSec = nextSec;
        emit positionChanged();
    }
    if (m_durationSec > 0 && m_positionSec >= m_durationSec) {
        m_positionSec = m_durationSec;
        emit positionChanged();
        emit playbackEnded();
    }
}

void MusicPlayerController::setSpatialMode(const QString &mode)
{
    if (m_spatialMode == mode)
        return;
    m_spatialMode = mode;
    applyAudioFilters();
    emit spatialModeChanged();
}

void MusicPlayerController::setChannelLayout(const QString &layout)
{
    if (m_channelLayout == layout)
        return;
    m_channelLayout = layout;
    if (m_mpvHandle) {
        const QString actual = (layout == QStringLiteral("auto")) ? QStringLiteral("auto-safe") : layout;
        const QString cmd = QStringLiteral("set audio-channels %1").arg(actual);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit channelLayoutChanged();
}

void MusicPlayerController::setDspPreset(const QString &preset)
{
    if (m_dspPreset == preset)
        return;
    m_dspPreset = preset;
    applyAudioFilters();
    emit dspPresetChanged();
}

void MusicPlayerController::setHiResDirect(bool enabled)
{
    if (m_hiResDirect == enabled)
        return;
    m_hiResDirect = enabled;
    if (m_mpvHandle) {
        const QString cmd = QStringLiteral("set audio-samplerate %1").arg(enabled ? 0 : 48000);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit hiResDirectChanged();
}

void MusicPlayerController::setMasteringEnhancer(bool enabled)
{
    if (m_masteringEnhancer == enabled)
        return;
    m_masteringEnhancer = enabled;
    applyAudioFilters();
    emit masteringEnhancerChanged();
}

void MusicPlayerController::applyAudioFilters()
{
    if (!m_mpvHandle)
        return;
    QStringList filters;
    if (m_spatialMode == QStringLiteral("surround")) {
        filters << QStringLiteral("surround");
    } else if (m_spatialMode == QStringLiteral("widening")) {
        filters << QStringLiteral("extrastereo=m=1.25");
    }
    if (m_dspPreset == QStringLiteral("vocal")) {
        filters << QStringLiteral("equalizer=f=1200:t=q:w=1.2:g=2.5");
    } else if (m_dspPreset == QStringLiteral("warm")) {
        filters << QStringLiteral("equalizer=f=100:t=q:w=1.0:g=2.0");
    }
    if (m_masteringEnhancer) {
        filters << QStringLiteral("alimiter=limit=0.98:level=true");
    }
    const QString afStr = filters.isEmpty()
        ? QString()
        : QStringLiteral("lavfi=[%1]").arg(filters.join(QLatin1Char(',')));
    const QString cmd = QStringLiteral("set af \"%1\"").arg(afStr);
    MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
}
