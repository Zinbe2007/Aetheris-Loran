#include "system_media_orchestrator.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDebug>
#include <QMetaObject>
#include <QVariant>

namespace {

// -----------------------------------------------------------------------------
// QML Provider 适配器
// -----------------------------------------------------------------------------
// 未来用 QML 实现的媒体模块只需向调度中心传入一个 QObject，并暴露：
//   * 属性：playbackState / audioOutputActive / sessionInfo（可选）
//   * 方法：orchestratorPlay / orchestratorPause / orchestratorToggle /
//           orchestratorStop / orchestratorNext / orchestratorPrevious /
//           orchestratorSeek(positionMs) / orchestratorShutdown
//   * 信号：orchestratorStateChanged / orchestratorSessionChanged
// 本适配器把动态对象包装成统一的 C++ MediaProvider。
// -----------------------------------------------------------------------------
class QmlMediaProviderAdapter : public MediaProvider
{
public:
    QmlMediaProviderAdapter(QObject *target, const QVariantMap &descriptor, QObject *parent)
        : MediaProvider(parent)
        , m_target(target)
        , m_descriptor(descriptor)
    {
        if (!m_target)
            return;

        if (m_target->metaObject()->indexOfSignal("orchestratorStateChanged()") >= 0)
            connect(m_target, SIGNAL(orchestratorStateChanged()), this, SIGNAL(stateChanged()));
        if (m_target->metaObject()->indexOfSignal("orchestratorSessionChanged()") >= 0)
            connect(m_target, SIGNAL(orchestratorSessionChanged()), this, SIGNAL(sessionChanged()));
        connect(m_target, &QObject::destroyed, this, &QObject::deleteLater);
    }

    QString providerId() const override
    {
        return m_descriptor.value(QStringLiteral("providerId")).toString();
    }

    QString displayName() const override
    {
        return m_descriptor.value(QStringLiteral("displayName"),
                                  m_descriptor.value(QStringLiteral("providerId"))).toString();
    }

    MediaType mediaType() const override
    {
        return mediaTypeFromName(m_descriptor.value(QStringLiteral("mediaType")).toString());
    }

    PlaybackState playbackState() const override
    {
        if (!m_target)
            return PlaybackState::Stopped;
        return playbackStateFromName(m_target->property("playbackState").toString());
    }

    bool audioOutputActive() const override
    {
        if (!m_target)
            return false;
        const QVariant value = m_target->property("audioOutputActive");
        if (value.isValid())
            return value.toBool();
        return playbackState() == PlaybackState::Playing;
    }

    bool supportsBackgroundPlayback() const override
    {
        return m_descriptor.value(QStringLiteral("supportsBackgroundPlayback"), true).toBool();
    }

    bool allowPreemption() const override
    {
        return m_descriptor.value(QStringLiteral("allowPreemption"), true).toBool();
    }

    int priority() const override
    {
        return m_descriptor.value(QStringLiteral("priority"), 0).toInt();
    }

    QVariantMap sessionInfo() const override
    {
        if (!m_target)
            return {};
        const QVariant value = m_target->property("sessionInfo");
        if (value.isValid())
            return value.toMap();
        return m_target->property("session").toMap();
    }

    QStringList capabilities() const override
    {
        return m_descriptor.value(QStringLiteral("capabilities")).toStringList();
    }

    bool mediaPlay() override { return invoke("orchestratorPlay"); }
    bool mediaPause() override { return invoke("orchestratorPause"); }
    bool mediaTogglePlayPause() override { return invoke("orchestratorToggle"); }
    bool mediaStop() override { return invoke("orchestratorStop"); }
    bool mediaNext() override { return invoke("orchestratorNext"); }
    bool mediaPrevious() override { return invoke("orchestratorPrevious"); }

    bool mediaSeekMs(qint64 positionMs) override
    {
        if (!m_target || m_target->metaObject()->indexOfMethod("orchestratorSeek(QVariant)") < 0)
            return false;
        return QMetaObject::invokeMethod(m_target, "orchestratorSeek", Qt::DirectConnection,
                                         Q_ARG(QVariant, QVariant::fromValue(positionMs)));
    }

    void mediaShutdown() override
    {
        if (!invoke("orchestratorShutdown"))
            mediaPause();
    }

private:
    bool invoke(const char *method) const
    {
        if (!m_target)
            return false;
        QByteArray signature(method);
        signature.append("()");
        if (m_target->metaObject()->indexOfMethod(signature.constData()) < 0)
            return false;
        return QMetaObject::invokeMethod(m_target, method, Qt::DirectConnection);
    }

    QPointer<QObject> m_target;
    QVariantMap m_descriptor;
};

} // namespace

SystemMediaOrchestrator *SystemMediaOrchestrator::s_instance = nullptr;

SystemMediaOrchestrator::SystemMediaOrchestrator(QObject *parent)
    : QObject(parent)
{
    s_instance = this;
    if (QCoreApplication *app = QCoreApplication::instance()) {
        connect(app, &QCoreApplication::aboutToQuit, this, &SystemMediaOrchestrator::shutdown,
                Qt::DirectConnection);
    }
    qInfo() << "[MediaOrchestrator] 系统级媒体调度中心已初始化 (focusPolicy=exclusive)";
}

SystemMediaOrchestrator::~SystemMediaOrchestrator()
{
    if (!m_shuttingDown)
        shutdown();
    if (s_instance == this)
        s_instance = nullptr;
}

SystemMediaOrchestrator *SystemMediaOrchestrator::instance()
{
    return s_instance;
}

bool SystemMediaOrchestrator::registerProvider(MediaProvider *provider)
{
    if (!provider)
        return false;
    const QString id = provider->providerId().trimmed();
    if (id.isEmpty()) {
        qWarning() << "[MediaOrchestrator] 拒绝注册 Provider：providerId 为空";
        return false;
    }
    if (m_providers.contains(id)) {
        qWarning() << "[MediaOrchestrator] 拒绝重复注册 Provider:" << id;
        return false;
    }

    m_providers.insert(id, provider);
    m_providerOrder.append(id);

    connect(provider, &MediaProvider::stateChanged, this, [this, provider]() {
        onProviderStateChanged(provider);
    });
    connect(provider, &MediaProvider::sessionChanged, this, [this, provider]() {
        if (!provider)
            return;
        if (m_currentProviderId == provider->providerId())
            emit currentSessionChanged();
    });
    connect(provider, &QObject::destroyed, this, [this, id]() {
        onProviderAboutToBeDestroyed(id);
    });

    qInfo() << "[MediaOrchestrator] 已注册 Provider:" << id
            << "type=" << MediaProvider::mediaTypeName(provider->mediaType())
            << "priority=" << provider->priority();

    emit providersChanged();
    updateBackgroundTasks();

    if (provider->playbackState() == MediaProvider::PlaybackState::Playing)
        onProviderStateChanged(provider);

    return true;
}

bool SystemMediaOrchestrator::registerProvider(QObject *provider, const QVariantMap &descriptor)
{
    if (!provider)
        return false;
    if (auto *nativeProvider = qobject_cast<MediaProvider *>(provider))
        return registerProvider(nativeProvider);

    const QString id = descriptor.value(QStringLiteral("providerId")).toString().trimmed();
    if (id.isEmpty()) {
        qWarning() << "[MediaOrchestrator] 拒绝注册 QML Provider：descriptor.providerId 为空";
        return false;
    }
    if (m_providers.contains(id))
        return false;

    auto *adapter = new QmlMediaProviderAdapter(provider, descriptor, this);
    if (!registerProvider(adapter)) {
        delete adapter;
        return false;
    }
    m_qmlAdapters.insert(id, adapter);
    return true;
}

void SystemMediaOrchestrator::unregisterProvider(const QString &providerId)
{
    if (providerId.isEmpty())
        return;

    QPointer<QObject> adapter = m_qmlAdapters.take(providerId);
    removeProvider(providerId);
    if (adapter && adapter->parent() == this)
        adapter->deleteLater();
}

bool SystemMediaOrchestrator::isRegistered(const QString &providerId) const
{
    return m_providers.contains(providerId) && m_providers.value(providerId);
}

void SystemMediaOrchestrator::onProviderAboutToBeDestroyed(const QString &providerId)
{
    qWarning() << "[MediaOrchestrator] Provider 异常销毁，执行会话收敛:" << providerId;
    m_qmlAdapters.remove(providerId);
    removeProvider(providerId);
}

void SystemMediaOrchestrator::removeProvider(const QString &providerId)
{
    if (!m_providers.contains(providerId))
        return;

    if (m_activeProviderId == providerId) {
        m_activeProviderId.clear();
        ++m_focusGeneration;
        emit activeProviderChanged();
        emit focusReleased(providerId);
        emit focusChanged(QString(), providerId);
    }
    if (m_currentProviderId == providerId) {
        m_currentProviderId.clear();
        emit currentProviderChanged();
        emit currentSessionChanged();
    }

    m_providers.remove(providerId);
    m_providerOrder.removeAll(providerId);
    emit providersChanged();
    updateBackgroundTasks();
}

MediaProvider *SystemMediaOrchestrator::findProvider(const QString &providerId) const
{
    if (providerId.isEmpty())
        return nullptr;
    QPointer<MediaProvider> provider = m_providers.value(providerId);
    return provider.data();
}

QString SystemMediaOrchestrator::resolveProviderId(const QString &providerId) const
{
    if (!providerId.isEmpty())
        return providerId;
    if (!m_currentProviderId.isEmpty())
        return m_currentProviderId;
    return m_activeProviderId;
}

MediaProvider *SystemMediaOrchestrator::resolveProvider(const QString &providerId) const
{
    return findProvider(resolveProviderId(providerId));
}

void SystemMediaOrchestrator::onProviderStateChanged(MediaProvider *provider)
{
    if (!provider || m_shuttingDown)
        return;

    const QString id = provider->providerId();
    const MediaProvider::PlaybackState state = provider->playbackState();
    emit providerStateChanged(id, MediaProvider::playbackStateName(state));

    if (state == MediaProvider::PlaybackState::Playing && provider->audioOutputActive()) {
        grantFocus(provider, false, true);
    } else if (m_activeProviderId == id) {
        releaseActiveFocus(id);
    }

    if (m_currentProviderId == id)
        emit currentSessionChanged();
    emit providersChanged();
    updateBackgroundTasks();
}

bool SystemMediaOrchestrator::grantFocus(MediaProvider *provider, bool userIntent, bool fromStateChange)
{
    Q_UNUSED(fromStateChange);
    if (!provider || m_shuttingDown)
        return false;
    if (!m_providers.contains(provider->providerId()))
        return false;

    const QString id = provider->providerId();
    const QString previous = m_activeProviderId;

    if (m_focusPolicy != QStringLiteral("mixing")) {
        MediaProvider *active = findProvider(m_activeProviderId);
        if (active && active != provider
                && active->playbackState() == MediaProvider::PlaybackState::Playing
                && active->audioOutputActive()) {
            if (!active->allowPreemption() && provider->priority() <= active->priority()) {
                provider->mediaPauseForFocusLoss();
                qInfo() << "[MediaOrchestrator] 焦点请求被拒绝:" << id
                        << "当前活动 Provider 不允许被抢占:" << active->providerId();
                emit focusDenied(id, QStringLiteral("active-provider-not-preemptable"));
                return false;
            }
            preemptFor(provider);
        } else if (previous != id) {
            m_activeProviderId = id;
            ++m_focusGeneration;
            emit activeProviderChanged();
            emit focusChanged(m_activeProviderId, previous);
            emit focusAcquired(id);
            if (!previous.isEmpty())
                emit focusReleased(previous);
            qInfo() << "[MediaOrchestrator] 音频焦点分配:" << id
                    << (userIntent ? "(用户播放意图)" : "(播放状态)");
        }
    } else if (previous != id) {
        m_activeProviderId = id;
        ++m_focusGeneration;
        emit activeProviderChanged();
        emit focusChanged(m_activeProviderId, previous);
        emit focusAcquired(id);
        if (!previous.isEmpty())
            emit focusReleased(previous);
        qInfo() << "[MediaOrchestrator] 混音模式焦点切换:" << id;
    }

    setCurrentProvider(provider);
    updateBackgroundTasks();
    return true;
}

void SystemMediaOrchestrator::preemptFor(MediaProvider *incoming)
{
    MediaProvider *active = findProvider(m_activeProviderId);
    if (!active || !incoming || active == incoming)
        return;

    PreemptionRecord record;
    record.providerId = active->providerId();
    record.providerName = active->displayName();
    record.stateBefore = MediaProvider::playbackStateName(active->playbackState());
    record.positionMs = active->sessionInfo().value(QStringLiteral("positionMs"), 0).toLongLong();
    record.preemptedBy = incoming->providerId();
    record.timestampMs = QDateTime::currentMSecsSinceEpoch();
    record.restored = false;

    m_preemptions.prepend(record);
    while (m_preemptions.size() > 32)
        m_preemptions.removeLast();
    m_lastPreemptedProviderId = record.providerId;

    const QString previous = m_activeProviderId;
    m_activeProviderId = incoming->providerId();
    ++m_focusGeneration;

    qInfo() << "[MediaOrchestrator] 媒体抢占:" << previous << "->" << incoming->providerId()
            << "记录原始状态:" << record.stateBefore << record.positionMs << "ms";

    emit preemptionRecorded(preemptionToMap(record));
    emit preemptionsChanged();
    emit activeProviderChanged();
    emit focusChanged(m_activeProviderId, previous);
    emit focusAcquired(incoming->providerId());
    emit focusReleased(previous);

    // 先完成焦点切换，再回调旧 Provider 暂停，避免其暂停信号反向释放新焦点。
    active->mediaPauseForFocusLoss();
}

void SystemMediaOrchestrator::releaseActiveFocus(const QString &providerId)
{
    if (m_activeProviderId.isEmpty() || (!providerId.isEmpty() && m_activeProviderId != providerId))
        return;
    const QString previous = m_activeProviderId;
    m_activeProviderId.clear();
    ++m_focusGeneration;
    emit activeProviderChanged();
    emit focusChanged(QString(), previous);
    emit focusReleased(previous);
    updateBackgroundTasks();
}

void SystemMediaOrchestrator::setCurrentProvider(MediaProvider *provider)
{
    if (!provider) {
        if (m_currentProviderId.isEmpty())
            return;
        m_currentProviderId.clear();
        emit currentProviderChanged();
        emit currentSessionChanged();
        return;
    }

    const QString id = provider->providerId();
    if (m_currentProviderId == id)
        return;
    m_currentProviderId = id;
    emit currentProviderChanged();
    emit currentSessionChanged();
    qInfo() << "[MediaOrchestrator] 当前媒体会话:" << id << provider->displayName();
}

bool SystemMediaOrchestrator::notifyUserPlaybackIntent(const QString &providerId)
{
    MediaProvider *provider = findProvider(providerId);
    if (!provider)
        return false;
    return grantFocus(provider, true, false);
}

bool SystemMediaOrchestrator::requestFocus(const QString &providerId)
{
    return notifyUserPlaybackIntent(providerId);
}

bool SystemMediaOrchestrator::requestPlayback(const QString &providerId)
{
    return play(providerId);
}

void SystemMediaOrchestrator::releaseFocus(const QString &providerId)
{
    releaseActiveFocus(providerId);
}

bool SystemMediaOrchestrator::play(const QString &providerId)
{
    MediaProvider *provider = resolveProvider(providerId);
    if (!provider)
        return false;
    const QString id = provider->providerId();
    notifyUserPlaybackIntent(id);
    const bool ok = provider->mediaPlay();
    if (!ok && m_activeProviderId == id)
        releaseActiveFocus(id);
    updateBackgroundTasks();
    return ok;
}

bool SystemMediaOrchestrator::pause(const QString &providerId)
{
    MediaProvider *provider = resolveProvider(providerId);
    if (!provider)
        return false;
    const QString id = provider->providerId();
    const bool ok = provider->mediaPause();
    if (ok && provider->playbackState() != MediaProvider::PlaybackState::Playing
            && m_activeProviderId == id) {
        releaseActiveFocus(id);
    }
    updateBackgroundTasks();
    return ok;
}

bool SystemMediaOrchestrator::togglePlayPause(const QString &providerId)
{
    MediaProvider *provider = resolveProvider(providerId);
    if (!provider)
        return false;
    const QString id = provider->providerId();
    if (provider->playbackState() == MediaProvider::PlaybackState::Playing)
        return pause(id);
    return play(id);
}

bool SystemMediaOrchestrator::stop(const QString &providerId)
{
    MediaProvider *provider = resolveProvider(providerId);
    if (!provider)
        return false;
    const QString id = provider->providerId();
    const bool ok = provider->mediaStop();
    if (ok && provider->playbackState() != MediaProvider::PlaybackState::Playing
            && m_activeProviderId == id) {
        releaseActiveFocus(id);
    }
    updateBackgroundTasks();
    return ok;
}

bool SystemMediaOrchestrator::next(const QString &providerId)
{
    MediaProvider *provider = resolveProvider(providerId);
    return provider ? provider->mediaNext() : false;
}

bool SystemMediaOrchestrator::previous(const QString &providerId)
{
    MediaProvider *provider = resolveProvider(providerId);
    return provider ? provider->mediaPrevious() : false;
}

bool SystemMediaOrchestrator::seekMs(const QString &providerId, qint64 positionMs)
{
    MediaProvider *provider = resolveProvider(providerId);
    return provider ? provider->mediaSeekMs(positionMs) : false;
}

bool SystemMediaOrchestrator::seekByMs(const QString &providerId, qint64 deltaMs)
{
    MediaProvider *provider = resolveProvider(providerId);
    if (!provider)
        return false;
    const qint64 current = provider->sessionInfo().value(QStringLiteral("positionMs"), 0).toLongLong();
    return provider->mediaSeekMs(qMax<qint64>(0, current + deltaMs));
}

bool SystemMediaOrchestrator::resumePreempted(const QString &providerId, bool userAuthorized)
{
    if (!userAuthorized) {
        emit focusDenied(providerId, QStringLiteral("user-authorization-required"));
        qInfo() << "[MediaOrchestrator] 拒绝自动恢复被抢占媒体，缺少用户授权:" << providerId;
        return false;
    }
    int index = -1;
    for (int i = 0; i < m_preemptions.size(); ++i) {
        if (m_preemptions.at(i).providerId == providerId && !m_preemptions.at(i).restored) {
            index = i;
            break;
        }
    }
    if (index < 0)
        return false;

    MediaProvider *provider = findProvider(providerId);
    if (!provider)
        return false;

    m_preemptions[index].restored = true;
    emit preemptionsChanged();
    const bool ok = play(providerId);
    if (ok)
        emit preemptionRestored(providerId);
    return ok;
}

bool SystemMediaOrchestrator::resumeLastPreempted(bool userAuthorized)
{
    for (const PreemptionRecord &record : m_preemptions) {
        if (!record.restored)
            return resumePreempted(record.providerId, userAuthorized);
    }
    return false;
}

void SystemMediaOrchestrator::clearPreemptions()
{
    if (m_preemptions.isEmpty())
        return;
    m_preemptions.clear();
    m_lastPreemptedProviderId.clear();
    emit preemptionsChanged();
}

void SystemMediaOrchestrator::reportProviderStateChanged(const QString &providerId)
{
    onProviderStateChanged(findProvider(providerId));
}

void SystemMediaOrchestrator::shutdown()
{
    if (m_shuttingDown)
        return;
    m_shuttingDown = true;

    qInfo() << "[MediaOrchestrator] 开始系统媒体退出清理，Provider 数量:" << m_providers.size();
    const QStringList order = m_providerOrder;
    for (const QString &id : order) {
        if (MediaProvider *provider = findProvider(id)) {
            provider->mediaShutdown();
            qInfo() << "[MediaOrchestrator] 已清理 Provider:" << id;
        }
    }

    const QString previous = m_activeProviderId;
    m_activeProviderId.clear();
    m_currentProviderId.clear();
    ++m_focusGeneration;
    updateBackgroundTasks();
    emit activeProviderChanged();
    emit currentProviderChanged();
    emit currentSessionChanged();
    emit focusChanged(QString(), previous);
    if (!previous.isEmpty())
        emit focusReleased(previous);
    emit shutdownCompleted();
    qInfo() << "[MediaOrchestrator] 系统媒体退出清理完成";
}

QVariantMap SystemMediaOrchestrator::describeProvider(MediaProvider *provider) const
{
    if (!provider)
        return {};
    QVariantMap map;
    map[QStringLiteral("providerId")] = provider->providerId();
    map[QStringLiteral("displayName")] = provider->displayName();
    map[QStringLiteral("mediaType")] = MediaProvider::mediaTypeName(provider->mediaType());
    map[QStringLiteral("playbackState")] = MediaProvider::playbackStateName(provider->playbackState());
    map[QStringLiteral("audioOutputActive")] = provider->audioOutputActive();
    map[QStringLiteral("supportsBackgroundPlayback")] = provider->supportsBackgroundPlayback();
    map[QStringLiteral("allowPreemption")] = provider->allowPreemption();
    map[QStringLiteral("priority")] = provider->priority();
    map[QStringLiteral("capabilities")] = provider->capabilities();
    map[QStringLiteral("active")] = provider->providerId() == m_activeProviderId;
    map[QStringLiteral("current")] = provider->providerId() == m_currentProviderId;
    map[QStringLiteral("session")] = sessionFor(provider);
    return map;
}

QVariantMap SystemMediaOrchestrator::sessionFor(MediaProvider *provider) const
{
    if (!provider)
        return {};
    QVariantMap session = provider->sessionInfo();
    session[QStringLiteral("providerId")] = provider->providerId();
    session[QStringLiteral("mediaType")] = MediaProvider::mediaTypeName(provider->mediaType());
    session[QStringLiteral("playbackState")] = MediaProvider::playbackStateName(provider->playbackState());
    return session;
}

QVariantMap SystemMediaOrchestrator::currentSession() const
{
    MediaProvider *provider = findProvider(m_currentProviderId);
    if (!provider)
        return {};
    QVariantMap session = sessionFor(provider);
    session[QStringLiteral("activeProviderId")] = m_activeProviderId;
    session[QStringLiteral("currentProviderId")] = m_currentProviderId;
    session[QStringLiteral("focusPolicy")] = m_focusPolicy;
    return session;
}

QVariantList SystemMediaOrchestrator::providers() const
{
    QVariantList list;
    for (const QString &id : m_providerOrder) {
        if (MediaProvider *provider = findProvider(id))
            list.append(describeProvider(provider));
    }
    return list;
}

QVariantMap SystemMediaOrchestrator::providerInfo(const QString &providerId) const
{
    return describeProvider(findProvider(providerId));
}

QVariantMap SystemMediaOrchestrator::preemptionToMap(const PreemptionRecord &record) const
{
    QVariantMap map;
    map[QStringLiteral("providerId")] = record.providerId;
    map[QStringLiteral("providerName")] = record.providerName;
    map[QStringLiteral("stateBefore")] = record.stateBefore;
    map[QStringLiteral("positionMs")] = record.positionMs;
    map[QStringLiteral("preemptedBy")] = record.preemptedBy;
    map[QStringLiteral("timestampMs")] = record.timestampMs;
    map[QStringLiteral("restored")] = record.restored;
    return map;
}

QVariantList SystemMediaOrchestrator::preemptions() const
{
    QVariantList list;
    for (const PreemptionRecord &record : m_preemptions)
        list.append(preemptionToMap(record));
    return list;
}

void SystemMediaOrchestrator::updateBackgroundTasks()
{
    QVariantList tasks;
    for (const QString &id : m_providerOrder) {
        MediaProvider *provider = findProvider(id);
        if (!provider)
            continue;
        if (provider->supportsBackgroundPlayback()
                && provider->playbackState() == MediaProvider::PlaybackState::Playing) {
            tasks.append(describeProvider(provider));
        }
    }
    if (tasks == m_cachedBackgroundTasks)
        return;
    m_cachedBackgroundTasks = tasks;
    emit backgroundTasksChanged();
}

QVariantList SystemMediaOrchestrator::backgroundTasks() const
{
    return m_cachedBackgroundTasks;
}

void SystemMediaOrchestrator::setFocusPolicy(const QString &policy)
{
    const QString normalized = policy.trimmed().toLower() == QStringLiteral("mixing")
            ? QStringLiteral("mixing") : QStringLiteral("exclusive");
    if (m_focusPolicy == normalized)
        return;
    m_focusPolicy = normalized;
    emit focusPolicyChanged();
    qInfo() << "[MediaOrchestrator] 全局媒体策略切换为:" << m_focusPolicy;
}

void SystemMediaOrchestrator::setMixingEnabled(bool enabled)
{
    setFocusPolicy(enabled ? QStringLiteral("mixing") : QStringLiteral("exclusive"));
}