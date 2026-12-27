#include "mpris_media_provider.h"

#include "system_media_orchestrator.h"

#include <QCoreApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDBusReply>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>
#include <QDebug>
#include <QRegularExpression>
#include <QSet>
#include <QStringList>

namespace {

const QString kMprisPrefix = QStringLiteral("org.mpris.MediaPlayer2.");
const QString kMprisPath = QStringLiteral("/org/mpris/MediaPlayer2");
const QString kMprisRoot = QStringLiteral("org.mpris.MediaPlayer2");
const QString kMprisPlayer = QStringLiteral("org.mpris.MediaPlayer2.Player");
const QString kProperties = QStringLiteral("org.freedesktop.DBus.Properties");

QVariant unwrapDBusVariant(const QVariant &value)
{
    if (value.userType() == qMetaTypeId<QDBusVariant>())
        return qvariant_cast<QDBusVariant>(value).variant();
    return value;
}

QVariantMap toVariantMap(const QVariant &value)
{
    const QVariant unwrapped = unwrapDBusVariant(value);
    if (unwrapped.userType() == qMetaTypeId<QDBusArgument>())
        return qdbus_cast<QVariantMap>(unwrapped.value<QDBusArgument>());
    return unwrapped.toMap();
}

QStringList toStringList(const QVariant &value)
{
    const QVariant unwrapped = unwrapDBusVariant(value);
    if (unwrapped.userType() == qMetaTypeId<QDBusArgument>())
        return qdbus_cast<QStringList>(unwrapped.value<QDBusArgument>());
    return unwrapped.toStringList();
}

QString sanitizedProviderId(const QString &service)
{
    QString suffix = service;
    if (suffix.startsWith(kMprisPrefix))
        suffix = suffix.mid(kMprisPrefix.size());
    suffix = suffix.toLower();
    suffix.replace(QRegularExpression(QStringLiteral("[^a-z0-9._-]+")), QStringLiteral("-"));
    return QStringLiteral("external.mpris.") + suffix;
}

bool isOwnService(const QString &service)
{
    if (service.contains(QStringLiteral("aetheris"), Qt::CaseInsensitive)
            || service.endsWith(QStringLiteral(".playerctld"), Qt::CaseInsensitive)) {
        return true;
    }

    // Qt WebEngine (内嵌 Chromium) 会以本进程 PID 暴露
    // org.mpris.MediaPlayer2.chromium.instance<PID>；若当作外部播放器注册，
    // 播放 1~2 秒后会被 SystemMediaOrchestrator 误判为“外部播放器抢占 browser.web”
    // 并触发 pauseAudio -> audioMuted=true，导致网页音视频突然无声。
    const qint64 selfPid = QCoreApplication::applicationPid();
    if (selfPid > 0) {
        if (service.endsWith(QStringLiteral(".instance%1").arg(selfPid)))
            return true;
        QDBusConnection bus = QDBusConnection::sessionBus();
        if (bus.isConnected()) {
            const QDBusReply<uint> ownerPid = bus.interface()->servicePid(service);
            if (ownerPid.isValid() && qint64(ownerPid.value()) == selfPid)
                return true;
        }
    }
    return false;
}

} // namespace

MprisMediaProvider::MprisMediaProvider(const QString &service, QObject *parent)
    : MediaProvider(parent)
    , m_service(service)
    , m_providerId(sanitizedProviderId(service))
    , m_displayName(service.mid(kMprisPrefix.size()))
{
    readIdentity();
}

MprisMediaProvider::~MprisMediaProvider() = default;

void MprisMediaProvider::readIdentity()
{
    requestProperty(kMprisRoot, QStringLiteral("Identity"),
                    [this](const QVariant &identity, bool ok) {
        if (!ok) return;
        const QString name = identity.toString().trimmed();
        if (!name.isEmpty())
            m_displayName = name;
    });
}

void MprisMediaProvider::requestProperty(const QString &interface, const QString &property,
                                         std::function<void(const QVariant &, bool)> callback) const
{
    QDBusMessage message = QDBusMessage::createMethodCall(
            m_service, kMprisPath, kProperties, QStringLiteral("Get"));
    message << interface << property;
    auto *watcher = new QDBusPendingCallWatcher(
            QDBusConnection::sessionBus().asyncCall(message, 500),
            const_cast<MprisMediaProvider *>(this));
    QObject::connect(watcher, &QDBusPendingCallWatcher::finished,
                     const_cast<MprisMediaProvider *>(this),
                     [watcher, callback](QDBusPendingCallWatcher *) {
        const QDBusMessage reply = watcher->reply();
        const bool ok = reply.type() != QDBusMessage::ErrorMessage;
        QVariant value;
        if (ok && !reply.arguments().isEmpty())
            value = unwrapDBusVariant(reply.arguments().first());
        watcher->deleteLater();
        if (callback)
            callback(value, ok);
    });
}

void MprisMediaProvider::applyRefresh(int generation, PlaybackState state,
                                      const QVariantMap &metadata,
                                      qint64 positionMs, bool hasPosition)
{
    if (generation != m_refreshGeneration)
        return;

    QVariantMap session;
    session[QStringLiteral("source")] = QStringLiteral("mpris");
    session[QStringLiteral("service")] = m_service;
    session[QStringLiteral("title")] = metadata.value(QStringLiteral("xesam:title")).toString();
    session[QStringLiteral("artist")] = toStringList(metadata.value(QStringLiteral("xesam:artist")))
            .join(QStringLiteral(", "));
    session[QStringLiteral("album")] = metadata.value(QStringLiteral("xesam:album")).toString();
    session[QStringLiteral("artworkUrl")] = metadata.value(QStringLiteral("mpris:artUrl")).toString();
    session[QStringLiteral("trackId")] = metadata.value(QStringLiteral("mpris:trackid")).toString();
    const qint64 durationMicros = metadata.value(QStringLiteral("mpris:length")).toLongLong();
    session[QStringLiteral("durationMs")] = durationMicros > 0 ? durationMicros / 1000 : 0;

    m_trackId = metadata.value(QStringLiteral("mpris:trackid")).toString();
    if (m_trackId.isEmpty()) {
        const QVariant trackValue = unwrapDBusVariant(metadata.value(QStringLiteral("mpris:trackid")));
        if (trackValue.userType() == qMetaTypeId<QDBusObjectPath>())
            m_trackId = qvariant_cast<QDBusObjectPath>(trackValue).path();
    }

    if (hasPosition)
        session[QStringLiteral("positionMs")] = positionMs;
    else
        session[QStringLiteral("positionMs")] = m_session.value(QStringLiteral("positionMs"), 0);
    session[QStringLiteral("playbackState")] = playbackStateName(state);

    const bool stateChangedNow = (state != m_playbackState);
    const bool sessionChangedNow = (session != m_session);
    m_playbackState = state;
    m_session = session;
    m_reachable = true;
    m_refreshing = false;

    if (stateChangedNow)
        emit stateChanged();
    if (sessionChangedNow)
        emit sessionChanged();
}



bool MprisMediaProvider::callPlayerAsync(const QString &method)
{
    // 用户主动 Play/Pause/Next 等指令不能再阻塞 GUI 线程 300ms。
    // 异步发出后立即返回“已派发”，完成回调里再做状态核对；失败只记录并可
    // 由下一次 refresh() 收敛，绝不假装播放器已经切换成功。
    QDBusMessage message = QDBusMessage::createMethodCall(
            m_service, kMprisPath, kMprisPlayer, method);
    auto *watcher = new QDBusPendingCallWatcher(
            QDBusConnection::sessionBus().asyncCall(message, 300), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, method, watcher]() {
        if (watcher->isError()) {
            qWarning() << "[MprisMediaProvider] 指令失败:" << m_service << method
                       << watcher->error().message();
        }
        watcher->deleteLater();
        // 用真实播放器状态校准本地模型（成功/失败/被其他客户端改变）。
        refreshAsync();
    });
    return true;
}

void MprisMediaProvider::refresh()
{
    refreshAsync();
}

void MprisMediaProvider::refreshAsync()
{
    if (m_refreshing)
        return;
    m_refreshing = true;
    const int generation = ++m_refreshGeneration;

    requestProperty(kMprisPlayer, QStringLiteral("PlaybackStatus"),
                    [this, generation](const QVariant &statusValue, bool ok) {
        if (generation != m_refreshGeneration)
            return;
        if (!ok) {
            m_refreshing = false;
            m_reachable = false;
            return;
        }
        PlaybackState newState = PlaybackState::Stopped;
        const QString status = statusValue.toString();
        if (status == QStringLiteral("Playing"))
            newState = PlaybackState::Playing;
        else if (status == QStringLiteral("Paused"))
            newState = PlaybackState::Paused;

        requestProperty(kMprisPlayer, QStringLiteral("Metadata"),
                        [this, generation, newState](const QVariant &metaValue, bool metaOk) {
            if (generation != m_refreshGeneration)
                return;
            const QVariantMap metadata = metaOk ? toVariantMap(metaValue) : QVariantMap();
            if (newState == PlaybackState::Playing) {
                requestProperty(kMprisPlayer, QStringLiteral("Position"),
                                [this, generation, newState, metadata](const QVariant &posValue, bool posOk) {
                    if (generation != m_refreshGeneration)
                        return;
                    qint64 positionMs = 0;
                    if (posOk)
                        positionMs = posValue.toLongLong() / 1000;
                    applyRefresh(generation, newState, metadata, positionMs, posOk);
                });
            } else {
                applyRefresh(generation, newState, metadata,
                             m_session.value(QStringLiteral("positionMs"), 0).toLongLong(), false);
            }
        });
    });
}

bool MprisMediaProvider::audioOutputActive() const
{
    return m_playbackState == PlaybackState::Playing;
}

QStringList MprisMediaProvider::capabilities() const
{
    return {QStringLiteral("play"), QStringLiteral("pause"), QStringLiteral("stop"),
            QStringLiteral("next"), QStringLiteral("previous"), QStringLiteral("seek"),
            QStringLiteral("background"), QStringLiteral("session-metadata"),
            QStringLiteral("external-process")};
}

bool MprisMediaProvider::mediaPlay() { return callPlayerAsync(QStringLiteral("Play")); }
bool MprisMediaProvider::mediaPause() { return callPlayerAsync(QStringLiteral("Pause")); }
bool MprisMediaProvider::mediaTogglePlayPause() { return callPlayerAsync(QStringLiteral("PlayPause")); }
bool MprisMediaProvider::mediaStop() { return callPlayerAsync(QStringLiteral("Stop")); }
bool MprisMediaProvider::mediaNext() { return callPlayerAsync(QStringLiteral("Next")); }
bool MprisMediaProvider::mediaPrevious() { return callPlayerAsync(QStringLiteral("Previous")); }

bool MprisMediaProvider::mediaSeekMs(qint64 positionMs)
{
    if (m_trackId.isEmpty())
        return false;
    QDBusMessage message = QDBusMessage::createMethodCall(
            m_service, kMprisPath, kMprisPlayer, QStringLiteral("SetPosition"));
    message << QVariant::fromValue(QDBusObjectPath(m_trackId))
            << static_cast<qlonglong>(qMax<qint64>(0, positionMs) * 1000);
    auto *watcher = new QDBusPendingCallWatcher(
            QDBusConnection::sessionBus().asyncCall(message, 300), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, watcher]() {
        if (watcher->isError()) {
            qWarning() << "[MprisMediaProvider] Seek 失败:" << m_service
                       << watcher->error().message();
        }
        watcher->deleteLater();
        refreshAsync();
    });
    return true;
}

void MprisMediaProvider::mediaShutdown()
{
    // 第三方播放器不是 Aetheris 子进程，退出 Shell 时不得强杀或停止用户媒体。
}

// =============================================================================
// MprisMediaRegistry
// =============================================================================

MprisMediaRegistry::MprisMediaRegistry(SystemMediaOrchestrator *orchestrator, QObject *parent)
    : QObject(parent)
    , m_orchestrator(orchestrator)
{
    // Discovery is event-driven via NameOwnerChanged; this timer is only a low-frequency
    // state refresh for active third-party MPRIS players.
    m_pollTimer.setInterval(10000);
    connect(&m_pollTimer, &QTimer::timeout, this, &MprisMediaRegistry::refreshAll);
}

MprisMediaRegistry::~MprisMediaRegistry()
{
    stop();
}

void MprisMediaRegistry::start()
{
    if (m_running)
        return;
    m_running = true;

    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        qInfo() << "[MprisMediaRegistry] 当前会话没有 D-Bus，第三方 MPRIS Provider 自动禁用";
        return;
    }

    bus.connect(QStringLiteral("org.freedesktop.DBus"),
                QStringLiteral("/org/freedesktop/DBus"),
                QStringLiteral("org.freedesktop.DBus"),
                QStringLiteral("NameOwnerChanged"),
                this, SLOT(onNameOwnerChanged(QString, QString, QString)));

    refreshNames();
    m_pollTimer.start();
    qInfo() << "[MprisMediaRegistry] 第三方 MPRIS 媒体发现已启动，当前 Provider 数:"
            << m_players.size();
}

void MprisMediaRegistry::stop()
{
    m_pollTimer.stop();
    m_running = false;
}

void MprisMediaRegistry::refreshNames()
{
    refreshNamesAsync();
}

void MprisMediaRegistry::refreshNamesAsync()
{
    if (m_namesRefreshInFlight)
        return;
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected())
        return;
    m_namesRefreshInFlight = true;

    QDBusMessage message = QDBusMessage::createMethodCall(
            QStringLiteral("org.freedesktop.DBus"),
            QStringLiteral("/org/freedesktop/DBus"),
            QStringLiteral("org.freedesktop.DBus"),
            QStringLiteral("ListNames"));
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(message, 1000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, watcher](QDBusPendingCallWatcher *) {
        QDBusPendingReply<QStringList> reply = *watcher;
        watcher->deleteLater();
        m_namesRefreshInFlight = false;
        if (reply.isError())
            return;

        QSet<QString> current;
        for (const QString &name : reply.value()) {
            if (name.startsWith(kMprisPrefix) && !isOwnService(name))
                current.insert(name);
        }
        for (const QString &name : current) {
            if (!m_players.contains(name))
                addService(name);
        }
        const QStringList known = m_players.keys();
        for (const QString &name : known) {
            if (!current.contains(name))
                removeService(name);
        }
    });
}

void MprisMediaRegistry::onNameOwnerChanged(const QString &name,
                                            const QString &oldOwner,
                                            const QString &newOwner)
{
    Q_UNUSED(oldOwner);
    if (!name.startsWith(kMprisPrefix) || isOwnService(name))
        return;
    if (newOwner.isEmpty())
        removeService(name);
    else
        addService(name);
}

void MprisMediaRegistry::addService(const QString &service)
{
    if (!m_orchestrator || m_players.contains(service))
        return;
    auto *provider = new MprisMediaProvider(service, this);
    if (!m_orchestrator->registerProvider(provider)) {
        delete provider;
        return;
    }
    m_players.insert(service, provider);
    provider->refresh();
    qInfo() << "[MprisMediaRegistry] 发现第三方播放器:" << service
            << "->" << provider->providerId();
}

void MprisMediaRegistry::removeService(const QString &service)
{
    QPointer<MprisMediaProvider> provider = m_players.take(service);
    if (!provider)
        return;
    if (m_orchestrator)
        m_orchestrator->unregisterProvider(provider->providerId());
    provider->deleteLater();
    qInfo() << "[MprisMediaRegistry] 第三方播放器已退出:" << service;
}

void MprisMediaRegistry::refreshAll()
{
    if (m_players.isEmpty())
        return;
    const auto players = m_players.values();
    for (const QPointer<MprisMediaProvider> &provider : players) {
        if (provider)
            provider->refresh();
    }
}