#include <QCoreApplication>
#include <QList>
#include <QString>
#include <QVariantMap>
#include <QDebug>

#include "../src/media/media_provider.h"
#include "../src/media/system_media_orchestrator.h"

namespace {

int g_failures = 0;

#define CHECK(condition, message)                                                \
    do {                                                                         \
        if (!(condition)) {                                                      \
            qCritical() << "[FAIL]" << message << "(line" << __LINE__ << ")";   \
            ++g_failures;                                                        \
        } else {                                                                 \
            qInfo() << "[PASS]" << message;                                      \
        }                                                                        \
    } while (0)

class FakeProvider : public MediaProvider
{
public:
    FakeProvider(const QString &id, MediaType type, int priority,
                 bool allow = true, bool background = true,
                 QObject *parent = nullptr)
        : MediaProvider(parent)
        , m_id(id)
        , m_type(type)
        , m_priority(priority)
        , m_allow(allow)
        , m_background(background)
    {
        m_session[QStringLiteral("title")] = id + QStringLiteral(" title");
        m_session[QStringLiteral("positionMs")] = qint64(10000);
        m_session[QStringLiteral("durationMs")] = qint64(120000);
    }

    QString providerId() const override { return m_id; }
    QString displayName() const override { return m_id + QStringLiteral(" provider"); }
    MediaType mediaType() const override { return m_type; }
    PlaybackState playbackState() const override { return m_state; }
    bool audioOutputActive() const override { return m_state == PlaybackState::Playing && !m_muted; }
    bool supportsBackgroundPlayback() const override { return m_background; }
    bool allowPreemption() const override { return m_allow; }
    int priority() const override { return m_priority; }
    QVariantMap sessionInfo() const override { return m_session; }
    QStringList capabilities() const override { return {QStringLiteral("play")}; }

    bool mediaPlay() override
    {
        ++playCalls;
        setState(PlaybackState::Playing);
        return true;
    }
    bool mediaPause() override
    {
        ++pauseCalls;
        setState(PlaybackState::Paused);
        return true;
    }
    bool mediaTogglePlayPause() override
    {
        return m_state == PlaybackState::Playing ? mediaPause() : mediaPlay();
    }
    bool mediaStop() override
    {
        ++stopCalls;
        setState(PlaybackState::Stopped);
        return true;
    }
    bool mediaNext() override { ++nextCalls; return true; }
    bool mediaPrevious() override { ++previousCalls; return true; }
    bool mediaSeekMs(qint64 positionMs) override
    {
        ++seekCalls;
        lastSeekMs = positionMs;
        m_session[QStringLiteral("positionMs")] = positionMs;
        emit sessionChanged();
        return true;
    }
    void mediaPauseForFocusLoss() override
    {
        ++pauseForFocusCalls;
        mediaPause();
    }
    void mediaShutdown() override
    {
        ++shutdownCalls;
        setState(PlaybackState::Stopped);
    }

    void startPlaying()
    {
        setState(PlaybackState::Playing);
    }
    void setMuted(bool muted)
    {
        m_muted = muted;
        emit stateChanged();
    }
    void setState(PlaybackState state)
    {
        if (m_state == state)
            return;
        m_state = state;
        emit stateChanged();
    }

    int playCalls = 0;
    int pauseCalls = 0;
    int stopCalls = 0;
    int nextCalls = 0;
    int previousCalls = 0;
    int seekCalls = 0;
    int pauseForFocusCalls = 0;
    int shutdownCalls = 0;
    qint64 lastSeekMs = -1;

private:
    QString m_id;
    MediaType m_type;
    int m_priority = 0;
    bool m_allow = true;
    bool m_background = true;
    bool m_muted = false;
    PlaybackState m_state = PlaybackState::Stopped;
    QVariantMap m_session;
};

void testRegistration()
{
    qInfo() << "\n== 1. Provider 注册 / 重复注册 / 注销 / 异常销毁 ==";
    SystemMediaOrchestrator orchestrator;
    FakeProvider music(QStringLiteral("music.apple"), MediaProvider::MediaType::Audio, 10);
    FakeProvider video(QStringLiteral("video.library"), MediaProvider::MediaType::Video, 20);

    CHECK(orchestrator.registerProvider(&music), "注册音乐 Provider");
    CHECK(orchestrator.registerProvider(&video), "注册影视 Provider");
    CHECK(orchestrator.providerCount() == 2, "Provider 数量为 2");
    CHECK(!orchestrator.registerProvider(&music), "重复 Provider ID 被拒绝");
    CHECK(orchestrator.providerInfo(QStringLiteral("music.apple"))
                  .value(QStringLiteral("mediaType")).toString() == QStringLiteral("audio"),
          "Provider 描述包含统一媒体类型");

    orchestrator.unregisterProvider(QStringLiteral("video.library"));
    CHECK(orchestrator.providerCount() == 1, "Provider 注销生效");
    CHECK(!orchestrator.isRegistered(QStringLiteral("video.library")), "注销后查询为未注册");

    auto *transient = new FakeProvider(QStringLiteral("transient"), MediaProvider::MediaType::Audio, 1);
    CHECK(orchestrator.registerProvider(transient), "注册临时 Provider");
    delete transient;
    CHECK(orchestrator.providerCount() == 1, "Provider 对象销毁后自动注销，无孤儿会话");
}

void testExclusivePreemption()
{
    qInfo() << "\n== 2. 默认单一活动音频会话 / 抢占记录 / 用户授权恢复 ==";
    SystemMediaOrchestrator orchestrator;
    FakeProvider music(QStringLiteral("music.apple"), MediaProvider::MediaType::Audio, 10);
    FakeProvider video(QStringLiteral("video.library"), MediaProvider::MediaType::Video, 20);
    orchestrator.registerProvider(&music);
    orchestrator.registerProvider(&video);

    CHECK(orchestrator.focusPolicy() == QStringLiteral("exclusive"), "默认策略为 exclusive");

    music.startPlaying();
    CHECK(orchestrator.activeProviderId() == QStringLiteral("music.apple"), "音乐获得音频焦点");
    CHECK(orchestrator.currentProviderId() == QStringLiteral("music.apple"), "当前媒体会话为音乐");
    CHECK(orchestrator.currentSession().value(QStringLiteral("title")).toString()
                  == QStringLiteral("music.apple title"),
          "当前会话元数据来自 Provider");
    CHECK(orchestrator.backgroundTaskCount() == 1, "后台播放任务被登记");

    video.startPlaying();
    CHECK(music.pauseForFocusCalls == 1, "影视起播时调度中心暂停音乐");
    CHECK(music.playbackState() == MediaProvider::PlaybackState::Paused, "音乐进入暂停态");
    CHECK(orchestrator.activeProviderId() == QStringLiteral("video.library"), "影视接管音频焦点");
    CHECK(orchestrator.currentProviderId() == QStringLiteral("video.library"), "当前会话切换为影视");
    CHECK(orchestrator.preemptions().size() == 1, "记录一条抢占历史");

    const QVariantMap record = orchestrator.preemptions().first().toMap();
    CHECK(record.value(QStringLiteral("providerId")).toString() == QStringLiteral("music.apple"),
          "抢占记录保存被抢占 Provider ID");
    CHECK(record.value(QStringLiteral("stateBefore")).toString() == QStringLiteral("playing"),
          "抢占记录保存原始播放状态");
    CHECK(record.value(QStringLiteral("positionMs")).toLongLong() == 10000,
          "抢占记录保存原始播放位置");

    const int musicPlayBefore = music.playCalls;
    CHECK(!orchestrator.resumePreempted(QStringLiteral("music.apple"), false),
          "未经用户授权不得自动恢复被抢占媒体");
    CHECK(music.playCalls == musicPlayBefore, "未授权时未向音乐下发播放指令");

    CHECK(orchestrator.resumePreempted(QStringLiteral("music.apple"), true),
          "用户显式授权后可恢复被抢占媒体");
    CHECK(music.playCalls == musicPlayBefore + 1, "授权恢复向音乐下发播放指令");
    CHECK(video.pauseForFocusCalls == 1, "恢复音乐时反向暂停影视");
    CHECK(orchestrator.activeProviderId() == QStringLiteral("music.apple"), "音乐重新获得音频焦点");
}

void testFocusReleaseAndCommands()
{
    qInfo() << "\n== 3. 暂停释放焦点 / 统一播控与跳转指令 ==";
    SystemMediaOrchestrator orchestrator;
    FakeProvider music(QStringLiteral("music.apple"), MediaProvider::MediaType::Audio, 10);
    orchestrator.registerProvider(&music);

    orchestrator.notifyUserPlaybackIntent(QStringLiteral("music.apple"));
    CHECK(orchestrator.hasActiveFocus(), "用户播放意图立即预留焦点");
    CHECK(orchestrator.play(), "统一 play() 作用于当前媒体");
    CHECK(orchestrator.currentProviderId() == QStringLiteral("music.apple"), "当前媒体为音乐");

    CHECK(orchestrator.next(), "统一 next() 路由到音乐 Provider");
    CHECK(music.nextCalls == 1, "音乐收到 next 指令");
    CHECK(orchestrator.previous(), "统一 previous() 路由");
    CHECK(music.previousCalls == 1, "音乐收到 previous 指令");

    CHECK(orchestrator.seekByMs(QString(), 5000), "统一 seekByMs() 路由");
    CHECK(music.lastSeekMs == 15000, "seek 基于当前会话位置增量计算");

    CHECK(orchestrator.pause(), "统一 pause() 路由");
    CHECK(music.pauseCalls >= 1, "音乐收到 pause 指令");
    CHECK(orchestrator.activeProviderId().isEmpty(), "暂停后释放音频焦点");
    CHECK(orchestrator.currentProviderId() == QStringLiteral("music.apple"),
          "暂停后仍保留当前媒体会话供媒体键使用");

    music.startPlaying();
    CHECK(orchestrator.hasActiveFocus(), "恢复播放后重新获得焦点");
    CHECK(orchestrator.stop(), "统一 stop() 路由");
    CHECK(music.stopCalls == 1, "音乐收到 stop 指令");
    CHECK(orchestrator.activeProviderId().isEmpty(), "停止后释放音频焦点");
}

void testMixingPolicy()
{
    qInfo() << "\n== 4. 混音必须显式配置，不能成为默认行为 ==";
    SystemMediaOrchestrator orchestrator;
    FakeProvider music(QStringLiteral("music.apple"), MediaProvider::MediaType::Audio, 10);
    FakeProvider video(QStringLiteral("video.library"), MediaProvider::MediaType::Video, 20);
    orchestrator.registerProvider(&music);
    orchestrator.registerProvider(&video);

    orchestrator.setMixingEnabled(true);
    CHECK(orchestrator.mixingEnabled(), "显式切换为 mixing 策略");
    music.startPlaying();
    video.startPlaying();
    CHECK(music.pauseForFocusCalls == 0, "混音模式下音乐不被暂停");
    CHECK(video.pauseForFocusCalls == 0, "混音模式下影视不被暂停");
    CHECK(music.playbackState() == MediaProvider::PlaybackState::Playing
                  && video.playbackState() == MediaProvider::PlaybackState::Playing,
          "两个 Provider 可同时播放");
    CHECK(orchestrator.backgroundTaskCount() == 2, "混音模式登记两个后台任务");

    orchestrator.setFocusPolicy(QStringLiteral("exclusive"));
    CHECK(!orchestrator.mixingEnabled(), "可切回默认 exclusive 策略");
}

void testPreemptionDenied()
{
    qInfo() << "\n== 5. Provider 可声明不可被抢占 ==";
    SystemMediaOrchestrator orchestrator;
    FakeProvider critical(QStringLiteral("critical.audio"), MediaProvider::MediaType::Audio, 100, false);
    FakeProvider low(QStringLiteral("low.priority"), MediaProvider::MediaType::Audio, 5, true);
    orchestrator.registerProvider(&critical);
    orchestrator.registerProvider(&low);

    int denied = 0;
    QObject::connect(&orchestrator, &SystemMediaOrchestrator::focusDenied,
                     [&denied](const QString &, const QString &) { ++denied; });

    critical.startPlaying();
    low.startPlaying();
    CHECK(orchestrator.activeProviderId() == QStringLiteral("critical.audio"),
          "不可抢占 Provider 保持音频焦点");
    CHECK(denied == 1, "低优先级抢占被明确拒绝");
    CHECK(low.pauseForFocusCalls == 1, "被拒绝的媒体立即收敛静音/暂停");
    CHECK(low.playbackState() == MediaProvider::PlaybackState::Paused,
          "被拒绝媒体进入暂停态");
}

void testShutdownCleanup()
{
    qInfo() << "\n== 6. 退出清理 / 孤儿会话收敛 ==";
    SystemMediaOrchestrator orchestrator;
    FakeProvider music(QStringLiteral("music.apple"), MediaProvider::MediaType::Audio, 10);
    FakeProvider video(QStringLiteral("video.library"), MediaProvider::MediaType::Video, 20);
    orchestrator.registerProvider(&music);
    orchestrator.registerProvider(&video);
    music.startPlaying();
    video.startPlaying();

    orchestrator.shutdown();
    CHECK(music.shutdownCalls == 1, "音乐 Provider 收到退出清理");
    CHECK(video.shutdownCalls == 1, "影视 Provider 收到退出清理");
    CHECK(orchestrator.activeProviderId().isEmpty(), "退出后无活动音频会话");
    CHECK(orchestrator.currentProviderId().isEmpty(), "退出后无残留当前会话");
    CHECK(orchestrator.backgroundTaskCount() == 0, "退出后无后台播放任务");

    orchestrator.shutdown();
    CHECK(music.shutdownCalls == 1, "shutdown 幂等，不重复清理");
}

} // namespace

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);

    testRegistration();
    testExclusivePreemption();
    testFocusReleaseAndCommands();
    testMixingPolicy();
    testPreemptionDenied();
    testShutdownCleanup();

    if (g_failures == 0) {
        qInfo() << "\n[TEST] SystemMediaOrchestrator: ALL PASS";
        return 0;
    }
    qCritical() << "\n[TEST] SystemMediaOrchestrator: FAILURES =" << g_failures;
    return 1;
}