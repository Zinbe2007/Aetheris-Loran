#include "media_player_controller.h"
#include "mpv_backend.h"
#include "mpv_video_item.h"
#include <QCoreApplication>
#include <QGuiApplication>
#include <QStandardPaths>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QDateTime>
#include <QDebug>
#include <QSet>

namespace {

const QString kPreferredHwdecChain = QStringLiteral("vaapi,vaapi-copy,auto-safe");

QString escapeMpvString(QString value)
{
    value.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
    value.replace(QLatin1Char('"'), QStringLiteral("\\\""));
    return value;
}

QString formatDecoderDisplay(const QString &hwdecCurrent, bool fallbackActive, bool hwdecEnabled)
{
    const QString key = hwdecCurrent.trimmed().toLower();
    if (key == QStringLiteral("vaapi"))
        return QStringLiteral("VA-API 硬解");
    if (key == QStringLiteral("vaapi-copy"))
        return QStringLiteral("VA-API 硬解 (Copy)");
    if (key == QStringLiteral("nvdec"))
        return QStringLiteral("NVDEC 硬解");
    if (key == QStringLiteral("nvdec-copy"))
        return QStringLiteral("NVDEC 硬解 (Copy)");
    if (key == QStringLiteral("vdpau"))
        return QStringLiteral("VDPAU 硬解");
    if (key == QStringLiteral("vdpau-copy"))
        return QStringLiteral("VDPAU 硬解 (Copy)");
    if (key == QStringLiteral("vulkan"))
        return QStringLiteral("Vulkan 硬解");
    if (key == QStringLiteral("vulkan-copy"))
        return QStringLiteral("Vulkan 硬解 (Copy)");
    if (!key.isEmpty() && key != QStringLiteral("no"))
        return key.toUpper() + QStringLiteral(" 硬解");
    if (fallbackActive && hwdecEnabled)
        return QStringLiteral("CPU 软解回退");
    return QStringLiteral("CPU 软件解码");
}

QStringList parseMpvTrackLabels(const QString &json, const QString &type)
{
    QStringList result;
    const QJsonDocument doc = QJsonDocument::fromJson(json.toUtf8());
    if (!doc.isArray())
        return result;
    for (const QJsonValue &value : doc.array()) {
        const QJsonObject track = value.toObject();
        if (track.value(QStringLiteral("type")).toString() != type)
            continue;
        QString label = track.value(QStringLiteral("title")).toString();
        if (label.isEmpty())
            label = track.value(QStringLiteral("lang")).toString();
        if (label.isEmpty())
            label = track.value(QStringLiteral("codec")).toString();
        if (label.isEmpty())
            label = QStringLiteral("轨道 #%1").arg(track.value(QStringLiteral("id")).toInt());
        result.append(label);
    }
    return result;
}

} // namespace

MediaPlayerController *MediaPlayerController::s_activeInstance = nullptr;

MediaPlayerController::MediaPlayerController(QObject *parent)
    : QObject(parent)
    , m_tickTimer(new QTimer(this))
{
    s_activeInstance = this;
    m_tickTimer->setInterval(1000);
    connect(m_tickTimer, &QTimer::timeout, this, &MediaPlayerController::onTick);

    updateHistoryPath();
    loadHistory();
    qInfo() << "[MediaPlayerController] Aetheris 视频播放控制器已就绪（libmpv 按需懒加载，首选硬解="
            << kPreferredHwdecChain << "）";
}

MediaPlayerController::~MediaPlayerController()
{
    if (s_activeInstance == this)
        s_activeInstance = nullptr;

    m_tickTimer->stop();
    // mpv handle 必须在这里销毁：QML 树（含 MpvVideoItem render context）
    // 已先于本对象析构，防止 UAF。
    destroyMpvHandle();
    saveHistory();

    if (qEnvironmentVariableIsSet("AETHERIS_SHUTDOWN_TRACE")) {
        qInfo() << "[ShutdownTrace] MediaPlayerController destroyed, mpv handle released";
    }
}

MediaPlayerController *MediaPlayerController::activeInstance()
{
    return s_activeInstance;
}

bool MediaPlayerController::detectHardwareDecodeCapability(QString *fallbackReason) const
{
    const QString envPlatform = qEnvironmentVariable("QT_QPA_PLATFORM").trimmed().toLower();
    const QString appPlatform = QGuiApplication::platformName().trimmed().toLower();
    if (envPlatform == QStringLiteral("offscreen") || appPlatform == QStringLiteral("offscreen")) {
        if (fallbackReason)
            *fallbackReason = QStringLiteral("当前为无头/离屏渲染环境，已自动回退至软件解码");
        return false;
    }

    if (qEnvironmentVariable("LIBGL_ALWAYS_SOFTWARE") == QStringLiteral("1")) {
        if (fallbackReason)
            *fallbackReason = QStringLiteral("检测到软件 OpenGL 环境变量，已自动回退至软件解码");
        return false;
    }

    if (m_softwareRendererDetected) {
        if (fallbackReason) {
            *fallbackReason = m_glRenderer.isEmpty()
                ? QStringLiteral("检测到软件渲染器，已自动回退至软件解码")
                : QStringLiteral("检测到软件渲染器（%1），已自动回退至软件解码").arg(m_glRenderer);
        }
        return false;
    }

    QDir driDir(QStringLiteral("/dev/dri"));
    const QFileInfoList renderNodes = driDir.entryInfoList(
        QStringList{ QStringLiteral("renderD*") }, QDir::System | QDir::Readable);
    if (renderNodes.isEmpty()) {
        if (fallbackReason)
            *fallbackReason = QStringLiteral("未检测到可用的 GPU 渲染节点 (/dev/dri/renderD*)，已自动回退至软件解码");
        return false;
    }

    return true;
}

QString MediaPlayerController::hwdecStatus() const
{
    if (!m_hwdecEnabled)
        return QStringLiteral("software");
    if (m_softwareFallbackActive)
        return QStringLiteral("software_fallback");
    return QStringLiteral("hardware");
}

void MediaPlayerController::setHardwareDecodingEnabled(bool enabled)
{
    if (m_hwdecEnabled == enabled)
        return;
    m_hwdecEnabled = enabled;
    if (enabled) {
        QString reason;
        if (detectHardwareDecodeCapability(&reason)) {
            m_softwareFallbackActive = false;
            m_hwdecFallbackReason.clear();
            m_configuredHwdec = kPreferredHwdecChain;
        } else {
            m_softwareFallbackActive = true;
            m_hwdecFallbackReason = reason;
            m_configuredHwdec = QStringLiteral("no");
        }
    } else {
        m_softwareFallbackActive = false;
        m_hwdecFallbackReason.clear();
        m_configuredHwdec = QStringLiteral("no");
    }
    applyHwdecOption();
    refreshActiveDecoderLabel();
    emit hwdecStatusChanged();
}

void MediaPlayerController::notifyRenderEnvironment(const QString &glRenderer, bool isSoftware)
{
    const bool changed = (m_glRenderer != glRenderer || m_softwareRendererDetected != isSoftware);
    m_glRenderer = glRenderer;
    m_softwareRendererDetected = isSoftware;

    if (isSoftware && m_hwdecEnabled && !m_softwareFallbackActive) {
        const QString reason = glRenderer.isEmpty()
            ? QStringLiteral("检测到软件渲染环境，已自动回退至软件解码")
            : QStringLiteral("检测到软件渲染器（%1），已自动回退至软件解码").arg(glRenderer);
        m_softwareFallbackActive = true;
        m_hwdecFallbackReason = reason;
        m_configuredHwdec = QStringLiteral("no");
        applyHwdecOption();
        refreshActiveDecoderLabel();
        qInfo() << "[MediaPlayerController] 硬解环境检测:" << reason;
        emit hwdecStatusChanged();
        return;
    }

    if (changed) {
        emit hwdecStatusChanged();
    }
}

void MediaPlayerController::applyHwdecOption()
{
    const bool useHwdec = m_hwdecEnabled && !m_softwareFallbackActive;
    m_configuredHwdec = useHwdec ? kPreferredHwdecChain : QStringLiteral("no");
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        const QString cmd = QStringLiteral("set hwdec %1").arg(m_configuredHwdec);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
}

void MediaPlayerController::fallbackToSoftwareDecoding(const QString &reason, bool reloadCurrent)
{
    if (m_softwareFallbackActive && !reloadCurrent)
        return;

    m_softwareFallbackActive = true;
    m_hwdecFallbackReason = reason;
    m_configuredHwdec = QStringLiteral("no");
    qWarning() << "[MediaPlayerController] 触发软件解码回退:" << reason;

    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        MpvBackend::instance().commandString(m_mpvHandle, "set hwdec no");
        if (reloadCurrent && !m_currentPath.isEmpty() && !m_retriedSoftwareForCurrentFile) {
            m_retriedSoftwareForCurrentFile = true;
            const int resumeAt = m_positionSec;
            const QString escapedPath = escapeMpvString(m_currentPath);
            const QString loadCmd = QStringLiteral("loadfile \"%1\" replace").arg(escapedPath);
            MpvBackend::instance().commandString(m_mpvHandle, loadCmd.toUtf8().constData());
            MpvBackend::instance().commandString(m_mpvHandle, "set pause no");
            if (resumeAt > 0) {
                const QString seekCmd = QStringLiteral("seek %1 absolute").arg(resumeAt);
                MpvBackend::instance().commandString(m_mpvHandle, seekCmd.toUtf8().constData());
            }
        }
    }

    refreshActiveDecoderLabel();
    emit hwdecStatusChanged();
}

void MediaPlayerController::initMpvBackend()
{
    MpvBackend &backend = MpvBackend::instance();
    if (backend.isLoaded()) {
        m_mpvHandle = backend.create();
        if (m_mpvHandle) {
            QString fallbackReason;
            if (m_hwdecEnabled && !detectHardwareDecodeCapability(&fallbackReason)) {
                m_softwareFallbackActive = true;
                m_hwdecFallbackReason = fallbackReason;
                qInfo() << "[MediaPlayerController]" << fallbackReason;
            } else if (m_hwdecEnabled) {
                m_softwareFallbackActive = false;
                m_hwdecFallbackReason.clear();
            }

            m_configuredHwdec = (m_hwdecEnabled && !m_softwareFallbackActive)
                ? kPreferredHwdecChain
                : QStringLiteral("no");

            // 内嵌渲染模式：画面由 MpvVideoItem 的 OpenGL 渲染上下文接管，
            // 绝不弹出任何外部窗口。字幕由 mpv 直接烧录进视频帧。
            backend.setOptionString(m_mpvHandle, "vo", "libmpv");
            backend.setOptionString(m_mpvHandle, "hwdec", m_configuredHwdec.toUtf8().constData());
            backend.setOptionString(m_mpvHandle, "hwdec-codecs", "all");
            backend.setOptionString(m_mpvHandle, "hwdec-software-fallback", "yes");
            backend.setOptionString(m_mpvHandle, "gpu-hwdec-interop", "auto");
            backend.setOptionString(m_mpvHandle, "ao", "pulse,alsa");
            backend.setOptionString(m_mpvHandle, "keep-open", "yes");
            backend.setOptionString(m_mpvHandle, "osc", "no");
            backend.setOptionString(m_mpvHandle, "osd-level", "0");
            backend.setOptionString(m_mpvHandle, "input-default-bindings", "no");
            backend.setOptionString(m_mpvHandle, "input-vo-keyboard", "no");
            backend.setOptionString(m_mpvHandle, "sub-auto", "fuzzy");
            backend.setOptionString(m_mpvHandle, "sub-visibility", "yes");
            backend.setOptionString(m_mpvHandle, "vd-lavc-dr", "no");
            backend.setOptionString(m_mpvHandle, "volume", QByteArray::number(m_volume).constData());
            backend.setOptionString(m_mpvHandle, "terminal", "no");

            if (backend.initialize(m_mpvHandle) >= 0) {
                m_mpvLibLoaded = true;
                backend.requestLogMessages(m_mpvHandle, "warn");
                refreshActiveDecoderLabel();
                emit hwdecStatusChanged();
                qInfo() << "[MediaPlayerController] 成功初始化 libmpv 内嵌 OpenGL 播放管线 hwdec="
                        << m_configuredHwdec << "status=" << hwdecStatus();
            } else {
                qWarning() << "[MediaPlayerController] mpv_initialize 失败，无法启动原生播放管线";
                backend.destroy(m_mpvHandle);
                m_mpvHandle = nullptr;
                m_mpvLibLoaded = false;
            }
        } else {
            m_mpvLibLoaded = false;
        }
    } else {
        m_mpvLibLoaded = false;
    }
}

void MediaPlayerController::destroyMpvHandle()
{
    if (m_mpvHandle) {
        MpvBackend::instance().commandString(m_mpvHandle, "stop");
        MpvBackend::instance().destroy(m_mpvHandle);
        m_mpvHandle = nullptr;
    }
}

QString MediaPlayerController::detectedPlayerName() const
{
    return QStringLiteral("Aetheris Built-in VideoPlayer · libmpv OpenGL");
}

void MediaPlayerController::updateHistoryPath()
{
    const QString profileCache = qEnvironmentVariable("AETHERIS_PROFILE_CACHE_DIR").trimmed();
    const QString base = profileCache.isEmpty()
        ? QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
              + QStringLiteral("/aetheris")
        : profileCache;
    const QString cacheDir = base + QStringLiteral("/users/") + m_profileUserId;
    QDir().mkpath(cacheDir);
    m_historyFilePath = cacheDir + QStringLiteral("/playback_history.json");
}

void MediaPlayerController::setProfileUser(const QString &userId)
{
    const QString next = userId.trimmed().isEmpty() ? QStringLiteral("user_admin") : userId.trimmed();
    if (next == m_profileUserId) return;
    saveHistory();
    m_profileUserId = next;
    updateHistoryPath();
    loadHistory();
}

void MediaPlayerController::loadHistory()
{
    QFile file(m_historyFilePath);
    if (!file.open(QIODevice::ReadOnly)) return;

    QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (doc.isObject()) {
        m_history = doc.object().toVariantMap();
    }
}

void MediaPlayerController::saveHistory()
{
    QFile file(m_historyFilePath);
    if (file.open(QIODevice::WriteOnly)) {
        file.write(QJsonDocument(QJsonObject::fromVariantMap(m_history)).toJson(QJsonDocument::Compact));
    }
}

int MediaPlayerController::getResumePosition(const QString &mediaPath) const
{
    if (m_history.contains(mediaPath)) {
        QVariantMap info = m_history.value(mediaPath).toMap();
        return info.value(QStringLiteral("positionSec"), 0).toInt();
    }
    return 0;
}

void MediaPlayerController::savePlaybackPosition(const QString &mediaPath, int positionSec, int durationSec)
{
    if (mediaPath.isEmpty()) return;

    QVariantMap record;
    record[QStringLiteral("positionSec")] = positionSec;
    record[QStringLiteral("durationSec")] = durationSec;
    int percent = (durationSec > 0) ? (positionSec * 100 / durationSec) : 0;
    record[QStringLiteral("percent")] = percent;
    record[QStringLiteral("timestamp")] = QDateTime::currentSecsSinceEpoch();

    m_history.insert(mediaPath, record);
    saveHistory();
}

QVariantMap MediaPlayerController::getPlaybackHistory() const
{
    return m_history;
}

bool MediaPlayerController::probeMediaValid(const QString &mediaPath, QString *errorOut) const
{
    const QString fallbackErr = QStringLiteral("无法播放：视频文件已损坏或格式不受支持");
    // 优先调用框架无关的纯 Rust 探测工具 aetheris-platform-probe
    QString probeBin = QStandardPaths::findExecutable(QStringLiteral("aetheris-platform-probe"));
    if (probeBin.isEmpty()) {
        const QString sibling = QCoreApplication::applicationDirPath() + QStringLiteral("/aetheris-platform-probe");
        if (QFileInfo::exists(sibling))
            probeBin = sibling;
    }
    if (!probeBin.isEmpty()) {
        QProcess proc;
        proc.start(probeBin, {QStringLiteral("probe-media"), mediaPath});
        if (proc.waitForFinished(2500)) {
            const QJsonDocument doc = QJsonDocument::fromJson(proc.readAllStandardOutput());
            if (doc.isObject()) {
                const QJsonObject obj = doc.object();
                if (!obj.value(QStringLiteral("ok")).toBool(false)) {
                    if (errorOut)
                        *errorOut = obj.value(QStringLiteral("message")).toString(fallbackErr);
                    return false;
                }
                return true;
            }
        }
    }
    // 轻量文件头兜底校验，防止探测二进制缺失时损坏文件黑屏假播
    QFile f(mediaPath);
    if (!f.exists() || f.size() < 16 || !f.open(QIODevice::ReadOnly)) {
        if (errorOut) *errorOut = fallbackErr;
        return false;
    }
    const QByteArray head = f.read(4096);
    if (head.size() < 16) {
        if (errorOut) *errorOut = fallbackErr;
        return false;
    }
    bool allZero = true;
    for (unsigned char c : head) {
        if (c != 0) { allZero = false; break; }
    }
    if (allZero) {
        if (errorOut) *errorOut = fallbackErr;
        return false;
    }
    const bool isMp4 = head.size() >= 12 && head.mid(4, 4) == "ftyp";
    const bool isMkv = head.size() >= 4
        && static_cast<unsigned char>(head[0]) == 0x1A
        && static_cast<unsigned char>(head[1]) == 0x45
        && static_cast<unsigned char>(head[2]) == 0xDF
        && static_cast<unsigned char>(head[3]) == 0xA3;
    const bool isAvi = head.size() >= 12 && head.left(4) == "RIFF" && head.mid(8, 4) == "AVI ";
    const bool isFlv = head.size() >= 4 && head.left(3) == "FLV";
    const bool isOgg = head.size() >= 4 && head.left(4) == "OggS";
    const bool isTs = head.size() >= 376 && head[0] == 0x47 && head[188] == 0x47;
    const bool isMpegPs = head.size() >= 4
        && head[0] == 0x00 && head[1] == 0x00 && head[2] == 0x01
        && static_cast<unsigned char>(head[3]) == 0xBA;
    if (!(isMp4 || isMkv || isAvi || isFlv || isOgg || isTs || isMpegPs)) {
        if (errorOut) *errorOut = fallbackErr;
        return false;
    }
    return true;
}

void MediaPlayerController::abortUnplayableMedia(const QString &reason)
{
    ++m_playGeneration;
    m_tickTimer->stop();
    m_noDurationTicks = 0;
    m_noVideoFrameTicks = 0;
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        MpvBackend::instance().commandString(m_mpvHandle, "stop");
    }
    const QString failedPath = m_currentPath;
    m_isPlaying = false;
    m_isPaused = false;
    m_positionSec = 0;
    m_durationSec = 0;
    m_currentPath.clear();
    m_currentTitle.clear();
    m_audioTracks.clear();
    m_subtitleTracks.clear();
    m_lastTrackListJson.clear();
    m_currentAudioTrackId = -1;
    m_currentSubtitleTrackId = -1;
    emit mediaChanged();
    emit tracksChanged();
    emit positionChanged();
    emit durationChanged();
    emit playbackStateChanged();
    emit playbackStopped(failedPath, 0);
    emit playbackError(reason.isEmpty()
        ? QStringLiteral("无法播放：视频文件已损坏或格式不受支持")
        : reason);
}

bool MediaPlayerController::play(const QString &mediaPath, const QString &title, int startSec)
{
    if (mediaPath.isEmpty()) {
        emit playbackError(QStringLiteral("播放路径为空"));
        return false;
    }

    if (!QFile::exists(mediaPath)) {
        abortUnplayableMedia(QStringLiteral("无法播放：找不到视频文件"));
        qWarning() << "[MediaPlayerController] 视频文件不存在:" << mediaPath;
        return false;
    }

    QString probeError;
    if (!probeMediaValid(mediaPath, &probeError)) {
        abortUnplayableMedia(probeError);
        qWarning() << "[MediaPlayerController] 媒体预检拦截损坏/无效文件:" << mediaPath << probeError;
        return false;
    }

    m_noDurationTicks = 0;
    m_noVideoFrameTicks = 0;
    m_retriedSoftwareForCurrentFile = false;

    if (!m_mpvHandle)
        initMpvBackend();

    if (!m_mpvHandle || !MpvBackend::instance().isLoaded()) {
        emit playbackError(QStringLiteral("内置播放器不可用：未能加载 libmpv"));
        qWarning() << "[MediaPlayerController] libmpv 不可用，拒绝模拟播放";
        return false;
    }

    m_currentPath = mediaPath;
    m_currentTitle = title.isEmpty() ? QFileInfo(mediaPath).fileName() : title;

    int resumeSec = (startSec >= 0) ? startSec : getResumePosition(mediaPath);
    ++m_playGeneration;
    const int playGeneration = m_playGeneration;
    m_positionSec = 0;
    m_durationSec = 0;
    m_lastTrackListJson.clear();

    // 将同一个 mpv core 交给内嵌渲染表面，保证视频画面进入 Qt Quick 场景
    if (auto *videoItem = MpvVideoItem::instance())
        videoItem->setMpvHandle(m_mpvHandle);

    // 重新检测环境并应用硬解/软解回退策略
    if (m_hwdecEnabled && !m_softwareFallbackActive) {
        QString fallbackReason;
        if (!detectHardwareDecodeCapability(&fallbackReason)) {
            fallbackToSoftwareDecoding(fallbackReason, false);
        }
    }
    applyHwdecOption();

    const QString escapedPath = escapeMpvString(mediaPath);
    const QString loadCmd = QStringLiteral("loadfile \"%1\" replace").arg(escapedPath);
    MpvBackend::instance().commandString(m_mpvHandle, loadCmd.toUtf8().constData());
    MpvBackend::instance().commandString(m_mpvHandle, "set pause no");

    if (resumeSec > 0) {
        const QString expectedPath = mediaPath;
        const int targetSec = resumeSec;
        QTimer::singleShot(750, this, [this, expectedPath, targetSec, playGeneration]() {
            if (!m_isPlaying || !m_mpvHandle || m_currentPath != expectedPath
                || m_playGeneration != playGeneration) {
                return;
            }
            const QString seekCmd = QStringLiteral("seek %1 absolute").arg(targetSec);
            MpvBackend::instance().commandString(m_mpvHandle, seekCmd.toUtf8().constData());
            m_positionSec = targetSec;
            emit positionChanged();
        });
    }

    m_isPlaying = true;
    m_isPaused = false;
    m_tickTimer->start();
    refreshTrackList(true);
    refreshActiveDecoderLabel();

    emit mediaChanged();
    emit positionChanged();
    emit durationChanged();
    emit playbackStateChanged();
    emit hwdecStatusChanged();
    emit playbackStarted(m_currentPath, m_currentTitle);

    qInfo() << "[MediaPlayerController] libmpv 内嵌播放开始:" << mediaPath
            << "hwdec=" << m_configuredHwdec
            << "status=" << hwdecStatus()
            << "起播位置=" << m_positionSec;
    return true;
}

void MediaPlayerController::pause()
{
    if (m_isPlaying && !m_isPaused) {
        m_isPaused = true;
        m_tickTimer->stop();
        if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
            MpvBackend::instance().commandString(m_mpvHandle, "set pause yes");
        }
        savePlaybackPosition(m_currentPath, m_positionSec, m_durationSec);
        emit playbackStateChanged();
        emit playbackPaused();
        qInfo() << "[MediaPlayerController] 全局播放器暂停于:" << m_positionSec << "秒";
    }
}

void MediaPlayerController::resume()
{
    if (m_isPlaying && m_isPaused) {
        m_isPaused = false;
        m_tickTimer->start();
        if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
            MpvBackend::instance().commandString(m_mpvHandle, "set pause no");
        }
        emit playbackStateChanged();
        emit playbackResumed();
        qInfo() << "[MediaPlayerController] 全局播放器恢复播放";
    }
}

void MediaPlayerController::togglePlayPause()
{
    if (!m_isPlaying) {
        if (!m_currentPath.isEmpty()) {
            play(m_currentPath, m_currentTitle, m_positionSec);
        }
    } else if (m_isPaused) {
        resume();
    } else {
        pause();
    }
}

void MediaPlayerController::stop()
{
    ++m_playGeneration;
    if (m_isPlaying) {
        m_tickTimer->stop();

        savePlaybackPosition(m_currentPath, m_positionSec, m_durationSec);
        int finalPos = m_positionSec;

        if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
            MpvBackend::instance().commandString(m_mpvHandle, "stop");
        }

        m_isPlaying = false;
        m_isPaused = false;
        m_noVideoFrameTicks = 0;
        emit playbackStateChanged();
        emit playbackStopped(m_currentPath, finalPos);

        qInfo() << "[MediaPlayerController] 全局播放器停止，已保存断点历史:" << finalPos << "秒";
    }
}

void MediaPlayerController::seek(int targetSec)
{
    ++m_playGeneration;
    int upperBound = (m_durationSec > 0) ? m_durationSec : qMax(0, targetSec);
    m_positionSec = qBound(0, targetSec, upperBound);
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        const QString cmd = QStringLiteral("seek %1 absolute").arg(m_positionSec);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    savePlaybackPosition(m_currentPath, m_positionSec, m_durationSec);
    emit positionChanged();
}

void MediaPlayerController::seekRelative(int deltaSec)
{
    seek(m_positionSec + deltaSec);
}

void MediaPlayerController::setPositionSec(int sec)
{
    if (m_positionSec != sec) {
        m_positionSec = sec;
        emit positionChanged();
    }
}

void MediaPlayerController::setDurationSec(int sec)
{
    if (m_durationSec != sec) {
        m_durationSec = sec;
        emit durationChanged();
    }
}

void MediaPlayerController::refreshTrackList(bool forceEmit)
{
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded())
        return;

    const QString json = mpvProperty("track-list");
    if (!forceEmit && json == m_lastTrackListJson)
        return;
    m_lastTrackListJson = json;

    QVariantList nextAudio;
    QVariantList nextSubs;
    int selectedAudioId = -1;
    int selectedSubId = -1;

    const QJsonDocument doc = QJsonDocument::fromJson(json.toUtf8());
    if (doc.isArray()) {
        for (const QJsonValue &val : doc.array()) {
            const QJsonObject obj = val.toObject();
            const QString type = obj.value(QStringLiteral("type")).toString();
            const int id = obj.value(QStringLiteral("id")).toInt(-1);
            if (id < 0)
                continue;
            const QString title = obj.value(QStringLiteral("title")).toString();
            const QString lang = obj.value(QStringLiteral("lang")).toString();
            const QString codec = obj.value(QStringLiteral("codec")).toString();
            const bool selected = obj.value(QStringLiteral("selected")).toBool(false);
            const bool external = obj.value(QStringLiteral("external")).toBool(false);

            QString label = title;
            if (label.isEmpty())
                label = !lang.isEmpty() ? lang : codec.toUpper();
            if (label.isEmpty())
                label = QStringLiteral("轨道 #%1").arg(id);
            if (!lang.isEmpty() && !title.isEmpty() && !title.contains(lang, Qt::CaseInsensitive))
                label += QStringLiteral(" · ") + lang;

            QVariantMap entry;
            entry.insert(QStringLiteral("id"), id);
            entry.insert(QStringLiteral("label"), label);
            entry.insert(QStringLiteral("title"), title);
            entry.insert(QStringLiteral("lang"), lang);
            entry.insert(QStringLiteral("codec"), codec.toUpper());
            entry.insert(QStringLiteral("selected"), selected);
            entry.insert(QStringLiteral("external"), external);

            if (type == QStringLiteral("audio")) {
                entry.insert(QStringLiteral("channels"), obj.value(QStringLiteral("demux-channel-count")).toInt(0));
                nextAudio.append(entry);
                if (selected)
                    selectedAudioId = id;
            } else if (type == QStringLiteral("sub")) {
                nextSubs.append(entry);
                if (selected)
                    selectedSubId = id;
            }
        }
    }

    const QString vis = mpvProperty("sub-visibility");
    if (vis == QStringLiteral("no"))
        selectedSubId = -1;

    const bool audioIdChanged = (m_currentAudioTrackId != selectedAudioId);
    const bool subIdChanged = (m_currentSubtitleTrackId != selectedSubId);
    m_audioTracks = nextAudio;
    m_subtitleTracks = nextSubs;
    m_currentAudioTrackId = selectedAudioId;
    m_currentSubtitleTrackId = selectedSubId;

    emit tracksChanged();
    if (audioIdChanged || forceEmit)
        emit audioTrackChanged();
    if (subIdChanged || forceEmit)
        emit subtitleTrackChanged();
}

void MediaPlayerController::cycleAudioTrack()
{
    if (availableAudioTracks().isEmpty())
        return;
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        MpvBackend::instance().commandString(m_mpvHandle, "cycle audio");
    }
    refreshTrackList(true);
    emit audioTrackChanged();
    qInfo() << "[MediaPlayerController] 音轨切换为:" << currentAudioTrack();
}

void MediaPlayerController::cycleSubtitleTrack()
{
    if (availableSubtitleTracks().isEmpty())
        return;
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        MpvBackend::instance().commandString(m_mpvHandle, "set sub-visibility yes");
        MpvBackend::instance().commandString(m_mpvHandle, "cycle sub");
    }
    refreshTrackList(true);
    emit subtitleTrackChanged();
    qInfo() << "[MediaPlayerController] 字幕切换为:" << currentSubtitleTrack();
}

void MediaPlayerController::selectAudioTrack(int trackId)
{
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded())
        return;
    const QString cmd = (trackId <= 0)
        ? QStringLiteral("set aid no")
        : QStringLiteral("set aid %1").arg(trackId);
    MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    refreshTrackList(true);
    emit audioTrackChanged();
}

void MediaPlayerController::selectSubtitleTrack(int trackId)
{
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded())
        return;
    if (trackId <= 0) {
        MpvBackend::instance().commandString(m_mpvHandle, "set sid no");
    } else {
        MpvBackend::instance().commandString(m_mpvHandle, "set sub-visibility yes");
        const QString cmd = QStringLiteral("set sid %1").arg(trackId);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    refreshTrackList(true);
    emit subtitleTrackChanged();
}

bool MediaPlayerController::addExternalSubtitle(const QString &filePath)
{
    const QString clean = filePath.trimmed();
    if (clean.isEmpty() || !QFileInfo::exists(clean)) {
        qWarning() << "[MediaPlayerController] 外挂字幕文件不存在:" << clean;
        return false;
    }
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded())
        return false;
    const QString cmd = QStringLiteral("sub-add \"%1\" select").arg(escapeMpvString(clean));
    const int ret = MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    if (ret < 0)
        return false;
    MpvBackend::instance().commandString(m_mpvHandle, "set sub-visibility yes");
    refreshTrackList(true);
    emit subtitleTrackChanged();
    return true;
}

bool MediaPlayerController::applyPluginPlaybackOptions(const QVariantMap &options)
{
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded() || options.isEmpty())
        return false;

    static const QSet<QString> allowedKeys = {
        QStringLiteral("hwdec"),
        QStringLiteral("sub-delay"),
        QStringLiteral("sub-scale"),
        QStringLiteral("audio-delay"),
        QStringLiteral("vf"),
        QStringLiteral("af"),
        QStringLiteral("deband"),
        QStringLiteral("interpolation")
    };

    bool appliedAny = false;
    for (auto it = options.constBegin(); it != options.constEnd(); ++it) {
        const QString key = it.key().trimmed();
        if (!allowedKeys.contains(key))
            continue;
        const QString value = it.value().toString();
        const QString cmd = QStringLiteral("set %1 \"%2\"").arg(key, escapeMpvString(value));
        if (MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData()) >= 0) {
            appliedAny = true;
            if (key == QStringLiteral("hwdec")) {
                m_configuredHwdec = value;
                refreshActiveDecoderLabel();
                emit hwdecStatusChanged();
            }
        }
    }
    return appliedAny;
}

void MediaPlayerController::setVolume(int value)
{
    int clamped = qBound(0, value, 100);
    if (m_volume == clamped)
        return;

    m_volume = clamped;
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        const QString cmd = QStringLiteral("set volume %1").arg(m_volume);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit volumeChanged();
}

void MediaPlayerController::setPlaybackSpeed(qreal speed)
{
    qreal clamped = qBound(0.25, speed, 4.0);
    if (qFuzzyCompare(m_playbackSpeed, clamped))
        return;

    m_playbackSpeed = clamped;
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        const QString cmd = QStringLiteral("set speed %1").arg(m_playbackSpeed, 0, 'f', 2);
        MpvBackend::instance().commandString(m_mpvHandle, cmd.toUtf8().constData());
    }
    emit playbackSpeedChanged();
}

void MediaPlayerController::cyclePlaybackSpeed()
{
    static const QList<qreal> speeds = { 0.5, 0.75, 1.0, 1.25, 1.5, 2.0 };
    int current = 2;
    for (int i = 0; i < speeds.size(); ++i) {
        if (qFuzzyCompare(speeds.at(i), m_playbackSpeed)) {
            current = i;
            break;
        }
    }
    setPlaybackSpeed(speeds.at((current + 1) % speeds.size()));
}

QString MediaPlayerController::currentAudioTrack() const
{
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        QString codec = mpvProperty("audio-codec-name");
        if (codec.isEmpty() || codec == QStringLiteral("no"))
            return QStringLiteral("无音频");

        QString title = mpvProperty("current-tracks/audio/title");
        QString lang = mpvProperty("current-tracks/audio/lang");
        QString label = title.isEmpty() ? codec.toUpper() : title;
        if (!lang.isEmpty())
            label += QStringLiteral(" · ") + lang;
        return label;
    }
    return QStringLiteral("无音频");
}

QString MediaPlayerController::currentSubtitleTrack() const
{
    if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
        QString sid = mpvProperty("sid");
        QString visibility = mpvProperty("sub-visibility");
        if (sid.isEmpty() || sid == QStringLiteral("no") || visibility == QStringLiteral("no"))
            return QStringLiteral("关闭字幕");

        QString title = mpvProperty("current-tracks/sub/title");
        QString lang = mpvProperty("current-tracks/sub/lang");
        if (!title.isEmpty())
            return title;
        if (!lang.isEmpty())
            return QStringLiteral("字幕 · ") + lang;
        return QStringLiteral("字幕 #") + sid;
    }
    return QStringLiteral("关闭字幕");
}

QString MediaPlayerController::mpvProperty(const char *name) const
{
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded())
        return QString();

    char *value = MpvBackend::instance().getPropertyString(m_mpvHandle, name);
    if (!value)
        return QString();

    QString result = QString::fromUtf8(value);
    MpvBackend::instance().freeString(value);
    return result;
}

void MediaPlayerController::refreshActiveDecoderLabel()
{
    const QString hwdecCurrent = (m_mpvHandle && MpvBackend::instance().isLoaded())
        ? mpvProperty("hwdec-current")
        : QString();
    const QString nextLabel = formatDecoderDisplay(hwdecCurrent, m_softwareFallbackActive, m_hwdecEnabled);
    if (nextLabel != m_activeDecoder) {
        m_activeDecoder = nextLabel;
        emit hwdecStatusChanged();
    }
}

QStringList MediaPlayerController::availableAudioTracks() const
{
    return parseMpvTrackLabels(mpvProperty("track-list"), QStringLiteral("audio"));
}

QStringList MediaPlayerController::availableSubtitleTracks() const
{
    QStringList tracks = parseMpvTrackLabels(mpvProperty("track-list"), QStringLiteral("sub"));
    if (!tracks.isEmpty())
        tracks.append(QStringLiteral("关闭字幕"));
    return tracks;
}

QVariantMap MediaPlayerController::codecDiagnostics() const
{
    QVariantMap diag;
    const bool native = m_mpvHandle && MpvBackend::instance().isLoaded();
    auto valueOrUnknown = [this, native](const char *name) {
        if (!native) return QStringLiteral("--");
        const QString value = mpvProperty(name);
        return value.isEmpty() ? QStringLiteral("--") : value;
    };

    diag[QStringLiteral("engine")] = native
        ? QStringLiteral("libmpv（内嵌 OpenGL 渲染）")
        : QStringLiteral("待起播（libmpv 按需加载）");
    diag[QStringLiteral("decoder")] = valueOrUnknown("hwdec-current");
    diag[QStringLiteral("configuredHwdec")] = m_configuredHwdec;
    diag[QStringLiteral("activeDecoder")] = m_activeDecoder;
    diag[QStringLiteral("hwdecStatus")] = hwdecStatus();
    diag[QStringLiteral("hwdecFallbackReason")] = m_hwdecFallbackReason;
    diag[QStringLiteral("glRenderer")] = m_glRenderer.isEmpty() ? QStringLiteral("--") : m_glRenderer;

    const QString width = valueOrUnknown("width");
    const QString height = valueOrUnknown("height");
    const QString fps = valueOrUnknown("container-fps");
    diag[QStringLiteral("resolution")] = (width == QStringLiteral("--") || height == QStringLiteral("--"))
        ? QStringLiteral("--")
        : QStringLiteral("%1×%2 @ %3 fps").arg(width, height, fps);
    diag[QStringLiteral("colorSpace")] = QStringLiteral("%1 / %2")
        .arg(valueOrUnknown("primaries"), valueOrUnknown("gamma"));
    diag[QStringLiteral("videoCodec")] = valueOrUnknown("video-codec");
    diag[QStringLiteral("audioCodec")] = native ? currentAudioTrack() : QStringLiteral("--");
    diag[QStringLiteral("subtitle")] = native ? currentSubtitleTrack() : QStringLiteral("--");
    const QString bitrate = valueOrUnknown("video-bitrate");
    bool bitrateOk = false;
    const double bps = bitrate.toDouble(&bitrateOk);
    diag[QStringLiteral("bitrate")] = bitrateOk
        ? QStringLiteral("%1 Mbps").arg(bps / 1000000.0, 0, 'f', 2)
        : QStringLiteral("--");
    diag[QStringLiteral("avSync")] = valueOrUnknown("avsync");
    diag[QStringLiteral("cacheBuffer")] = valueOrUnknown("demuxer-cache-duration");
    diag[QStringLiteral("renderer")] = native
        ? QStringLiteral("Qt Quick Scene Graph / OpenGL (MpvVideoItem)")
        : QStringLiteral("按需挂载");
    return diag;
}

void MediaPlayerController::drainMpvLogs()
{
    if (!m_mpvHandle || !MpvBackend::instance().isLoaded())
        return;

    struct MpvEvent {
        int eventId;
        int error;
        quint64 replyUserdata;
        void *data;
    };
    struct MpvLogMessage {
        const char *prefix;
        const char *level;
        const char *text;
        int logLevel;
    };
    struct MpvEndFile {
        int reason;
        int error;
    };

    for (int i = 0; i < 32; ++i) {
        auto *event = static_cast<MpvEvent *>(MpvBackend::instance().waitEvent(m_mpvHandle, 0.0));
        if (!event || event->eventId == 0)
            break;
        if (event->eventId == 2 && event->data) {
            auto *message = static_cast<MpvLogMessage *>(event->data);
            const QString level = message->level ? QString::fromLatin1(message->level) : QString();
            const QString prefix = message->prefix ? QString::fromLatin1(message->prefix) : QString();
            const QString text = message->text ? QString::fromUtf8(message->text).trimmed() : QString();
            qInfo() << "[mpv]" << level << prefix << text;

            if (m_hwdecEnabled && !m_softwareFallbackActive
                && (level == QStringLiteral("error") || level == QStringLiteral("fatal"))
                && (text.contains(QStringLiteral("Cannot load libva"), Qt::CaseInsensitive)
                    || text.contains(QStringLiteral("Failed to initialize VAAPI"), Qt::CaseInsensitive)
                    || text.contains(QStringLiteral("hwdec"), Qt::CaseInsensitive)
                    || text.contains(QStringLiteral("vaapi"), Qt::CaseInsensitive))) {
                fallbackToSoftwareDecoding(QStringLiteral("硬件解码初始化异常，已自动回退至软件解码"), false);
            }
        } else if (event->eventId == 7 && event->data && m_isPlaying) {
            // MPV_EVENT_END_FILE (reason 4 = ERROR)
            auto *endFile = static_cast<MpvEndFile *>(event->data);
            if (endFile->reason == 4 || endFile->error < 0 || (endFile->reason == 0 && m_durationSec <= 0)) {
                qWarning() << "[MediaPlayerController] mpv 报告播放错误/无效文件: reason="
                           << endFile->reason << "error=" << endFile->error;
                abortUnplayableMedia(QStringLiteral("无法播放：视频文件已损坏或格式不受支持"));
                return;
            }
        }
    }
}

void MediaPlayerController::onTick()
{
    drainMpvLogs();
    if (!m_isPlaying)
        return;
    if (m_isPlaying && !m_isPaused) {
        if (m_mpvHandle && MpvBackend::instance().isLoaded()) {
            const QString positionText = mpvProperty("time-pos");
            if (!positionText.isEmpty()) {
                double pVal = positionText.toDouble();
                if (pVal >= 0) m_positionSec = static_cast<int>(pVal);
            }

            const QString durationText = mpvProperty("duration");
            if (!durationText.isEmpty()) {
                double dVal = durationText.toDouble();
                if (dVal > 0 && m_durationSec != static_cast<int>(dVal)) {
                    m_durationSec = static_cast<int>(dVal);
                    m_noDurationTicks = 0;
                    emit durationChanged();
                }
            }

            if (m_durationSec <= 0) {
                ++m_noDurationTicks;
                const QString idle = mpvProperty("idle-active");
                if (idle == QStringLiteral("yes") || m_noDurationTicks >= 4) {
                    qWarning() << "[MediaPlayerController] 媒体时长无效或已进入空闲，中止黑屏假播:" << m_currentPath;
                    abortUnplayableMedia(QStringLiteral("无法播放：视频文件已损坏或格式不受支持"));
                    return;
                }
            } else if (m_hwdecEnabled && !m_softwareFallbackActive && !m_retriedSoftwareForCurrentFile) {
                // 若文件包含视频流但硬解输出宽高连续 3 秒为空，主动回退软解并断点重载避免黑屏
                const QString outW = mpvProperty("video-out-params/w");
                const QString vid = mpvProperty("vid");
                if (!vid.isEmpty() && vid != QStringLiteral("no") && outW.isEmpty()) {
                    ++m_noVideoFrameTicks;
                    if (m_noVideoFrameTicks >= 3 && m_positionSec > 0) {
                        fallbackToSoftwareDecoding(QStringLiteral("硬解未能输出视频帧，已自动切换为软件解码"), true);
                        m_noVideoFrameTicks = 0;
                    }
                } else {
                    m_noVideoFrameTicks = 0;
                }
            }

            refreshTrackList(false);
            refreshActiveDecoderLabel();
        } else {
            m_positionSec++;
        }

        const QString audioLabel = currentAudioTrack();
        if (!audioLabel.isEmpty() && audioLabel != m_lastAudioLabel) {
            m_lastAudioLabel = audioLabel;
            emit audioTrackChanged();
        }
        const QString subtitleLabel = currentSubtitleTrack();
        if (!subtitleLabel.isEmpty() && subtitleLabel != m_lastSubtitleLabel) {
            m_lastSubtitleLabel = subtitleLabel;
            emit subtitleTrackChanged();
        }

        if (m_durationSec <= 0) {
            emit positionChanged();
        } else if (m_positionSec < m_durationSec - 1) {
            emit positionChanged();

            // 每 15 秒自动静默持久化一次断点
            if (m_positionSec % 15 == 0) {
                savePlaybackPosition(m_currentPath, m_positionSec, m_durationSec);
            }
        } else {
            stop();
        }
    }
}
