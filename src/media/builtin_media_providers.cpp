#include "builtin_media_providers.h"

#include "../browser/browser_service.h"
#include "media_engine.h"
#include "music_player_controller.h"

#include <QDebug>
#include <QVariantList>
#include <QVariantMap>

// =============================================================================
// MusicMediaProvider
// =============================================================================

MusicMediaProvider::MusicMediaProvider(MusicPlayerController *player,
                                       QObject *parent)
    : MediaProvider(parent)
    , m_player(player)
{
    if (m_player) {
        connect(m_player, &MusicPlayerController::isPlayingChanged, this, &MediaProvider::stateChanged);
        connect(m_player, &MusicPlayerController::isPausedChanged, this, &MediaProvider::stateChanged);
        connect(m_player, &MusicPlayerController::volumeChanged, this, &MediaProvider::stateChanged);
        connect(m_player, &MusicPlayerController::mediaChanged, this, &MediaProvider::sessionChanged);
        connect(m_player, &MusicPlayerController::positionChanged, this, &MediaProvider::sessionChanged);
        connect(m_player, &MusicPlayerController::durationChanged, this, &MediaProvider::sessionChanged);
    }
}

QString MusicMediaProvider::displayName() const
{
    return QStringLiteral("本地音乐");
}

MediaProvider::PlaybackState MusicMediaProvider::playbackState() const
{
    if (!m_player)
        return PlaybackState::Stopped;
    if (m_player->isPlaying())
        return m_player->isPaused() ? PlaybackState::Paused : PlaybackState::Playing;
    return PlaybackState::Stopped;
}

bool MusicMediaProvider::audioOutputActive() const
{
    return playbackState() == PlaybackState::Playing
        && m_player && !m_player->isMuted() && m_player->volume() > 0;
}

QVariantMap MusicMediaProvider::sessionInfo() const
{
    QVariantMap session;
    session[QStringLiteral("source")] = QStringLiteral("local");
    if (!m_player)
        return session;
    session[QStringLiteral("title")] = m_player->currentTitle();
    session[QStringLiteral("artist")] = m_player->currentArtist();
    session[QStringLiteral("positionMs")] = m_player->positionMs();
    session[QStringLiteral("durationMs")] = static_cast<qint64>(m_player->durationSec()) * 1000;
    session[QStringLiteral("muted")] = m_player->isMuted();
    session[QStringLiteral("volume")] = m_player->volume();
    return session;
}

QStringList MusicMediaProvider::capabilities() const
{
    return {QStringLiteral("play"), QStringLiteral("pause"), QStringLiteral("stop"),
            QStringLiteral("seek"), QStringLiteral("background"), QStringLiteral("session-metadata")};
}

bool MusicMediaProvider::mediaPlay()
{
    if (!m_player)
        return false;
    m_player->play();
    return true;
}

bool MusicMediaProvider::mediaPause()
{
    if (!m_player)
        return false;
    m_player->pause();
    return true;
}

bool MusicMediaProvider::mediaTogglePlayPause()
{
    if (!m_player)
        return false;
    if (m_player->isPaused() || !m_player->isPlaying())
        m_player->play();
    else
        m_player->pause();
    return true;
}

bool MusicMediaProvider::mediaStop()
{
    if (!m_player)
        return false;
    m_player->stop();
    return true;
}

bool MusicMediaProvider::mediaNext()
{
    return false;
}

bool MusicMediaProvider::mediaPrevious()
{
    return false;
}

bool MusicMediaProvider::mediaSeekMs(qint64 positionMs)
{
    if (!m_player)
        return false;
    m_player->seek(static_cast<int>(qMax<qint64>(0, positionMs) / 1000));
    return true;
}

void MusicMediaProvider::mediaShutdown()
{
    if (m_player)
        m_player->pause();
}

// =============================================================================
// VideoMediaProvider
// =============================================================================

VideoMediaProvider::VideoMediaProvider(MediaEngine *engine, QObject *parent)
    : MediaProvider(parent)
    , m_engine(engine)
{
    if (!m_engine)
        return;
    connect(m_engine, &MediaEngine::playbackStarted, this, &MediaProvider::stateChanged);
    connect(m_engine, &MediaEngine::playbackStopped, this, &MediaProvider::stateChanged);
    connect(m_engine, &MediaEngine::isPlayingChanged, this, &MediaProvider::stateChanged);
    connect(m_engine, &MediaEngine::isPausedChanged, this, &MediaProvider::stateChanged);
    connect(m_engine, &MediaEngine::volumeChanged, this, &MediaProvider::stateChanged);
    connect(m_engine, &MediaEngine::positionChanged, this, &MediaProvider::sessionChanged);
    connect(m_engine, &MediaEngine::durationChanged, this, &MediaProvider::sessionChanged);
    connect(m_engine, &MediaEngine::audioTrackChanged, this, &MediaProvider::sessionChanged);
    connect(m_engine, &MediaEngine::subtitleTrackChanged, this, &MediaProvider::sessionChanged);
}

MediaProvider::PlaybackState VideoMediaProvider::playbackState() const
{
    if (!m_engine || !m_engine->isPlaying())
        return PlaybackState::Stopped;
    return m_engine->isPaused() ? PlaybackState::Paused : PlaybackState::Playing;
}

bool VideoMediaProvider::audioOutputActive() const
{
    return playbackState() == PlaybackState::Playing && m_engine && m_engine->volume() > 0;
}

QVariantMap VideoMediaProvider::sessionInfo() const
{
    QVariantMap session;
    session[QStringLiteral("source")] = QStringLiteral("aetheris-video");
    if (!m_engine)
        return session;
    session[QStringLiteral("title")] = m_engine->currentTitle();
    session[QStringLiteral("path")] = m_engine->currentPath();
    session[QStringLiteral("positionMs")] = static_cast<qint64>(m_engine->positionSec()) * 1000;
    session[QStringLiteral("durationMs")] = static_cast<qint64>(m_engine->durationSec()) * 1000;
    session[QStringLiteral("audioTrack")] = m_engine->currentAudioTrack();
    session[QStringLiteral("subtitleTrack")] = m_engine->currentSubtitleTrack();
    session[QStringLiteral("volume")] = m_engine->volume();
    session[QStringLiteral("speed")] = m_engine->playbackSpeed();
    return session;
}

QStringList VideoMediaProvider::capabilities() const
{
    return {QStringLiteral("play"), QStringLiteral("pause"), QStringLiteral("stop"),
            QStringLiteral("seek"), QStringLiteral("seek-relative"),
            QStringLiteral("background"), QStringLiteral("audio-track"),
            QStringLiteral("subtitle-track"), QStringLiteral("session-metadata")};
}

bool VideoMediaProvider::mediaPlay()
{
    if (!m_engine)
        return false;
    if (m_engine->isPlaying() && m_engine->isPaused()) {
        m_engine->resumePlayback();
        return true;
    }
    if (m_engine->currentPath().isEmpty())
        return false;
    return m_engine->playMedia(m_engine->currentPath(), m_engine->currentTitle(), true);
}

bool VideoMediaProvider::mediaPause()
{
    if (!m_engine || !m_engine->isPlaying())
        return false;
    m_engine->pausePlayback();
    return true;
}

bool VideoMediaProvider::mediaTogglePlayPause()
{
    if (!m_engine)
        return false;
    m_engine->togglePlayPause();
    return true;
}

bool VideoMediaProvider::mediaStop()
{
    if (!m_engine)
        return false;
    m_engine->stopPlayback();
    return true;
}

bool VideoMediaProvider::mediaNext()
{
    if (!m_engine)
        return false;
    m_engine->seekRelative(30);
    return true;
}

bool VideoMediaProvider::mediaPrevious()
{
    if (!m_engine)
        return false;
    m_engine->seekRelative(-30);
    return true;
}

bool VideoMediaProvider::mediaSeekMs(qint64 positionMs)
{
    if (!m_engine)
        return false;
    m_engine->seek(static_cast<int>(qMax<qint64>(0, positionMs) / 1000));
    return true;
}

void VideoMediaProvider::mediaShutdown()
{
    if (m_engine)
        m_engine->stopPlayback();
}

// =============================================================================
// BrowserMediaProvider
// =============================================================================

BrowserMediaProvider::BrowserMediaProvider(BrowserService *browser, QObject *parent)
    : MediaProvider(parent)
    , m_browser(browser)
{
    if (!m_browser)
        return;
    auto notify = [this]() {
        emit stateChanged();
        emit sessionChanged();
    };
    connect(m_browser, &BrowserService::activeTabChanged, this, notify);
    connect(m_browser, &BrowserService::tabsChanged, this, notify);
    connect(m_browser, &BrowserService::activeTabAudioChanged, this, notify);
    connect(m_browser, &BrowserService::tabAudioChanged, this, notify);
}

QList<BrowserMediaProvider::TabAudioState> BrowserMediaProvider::tabStates() const
{
    QList<TabAudioState> states;
    if (!m_browser)
        return states;
    const QVariantList tabs = m_browser->tabSummaries();
    for (const QVariant &entry : tabs) {
        const QVariantMap map = entry.toMap();
        TabAudioState state;
        state.tabId = map.value(QStringLiteral("tabId"), -1).toInt();
        state.audible = map.value(QStringLiteral("audible"), false).toBool();
        state.muted = map.value(QStringLiteral("muted"), false).toBool();
        state.title = map.value(QStringLiteral("title")).toString();
        state.url = map.value(QStringLiteral("url")).toString();
        states.append(state);
    }
    return states;
}

bool BrowserMediaProvider::anyAudible() const
{
    for (const TabAudioState &state : tabStates()) {
        if (state.audible)
            return true;
    }
    return false;
}

bool BrowserMediaProvider::anyUnmutedAudible() const
{
    for (const TabAudioState &state : tabStates()) {
        if (state.audible && !state.muted)
            return true;
    }
    return false;
}

MediaProvider::PlaybackState BrowserMediaProvider::playbackState() const
{
    if (anyUnmutedAudible())
        return PlaybackState::Playing;
    if (anyAudible())
        return PlaybackState::Paused;
    return PlaybackState::Stopped;
}

bool BrowserMediaProvider::audioOutputActive() const
{
    return playbackState() == PlaybackState::Playing;
}

QVariantMap BrowserMediaProvider::sessionInfo() const
{
    QVariantMap session;
    session[QStringLiteral("source")] = QStringLiteral("aetheris-browser");
    if (!m_browser)
        return session;

    const int activeTabId = m_browser->activeTabId();
    const QList<TabAudioState> states = tabStates();
    const TabAudioState *selected = nullptr;
    for (const TabAudioState &state : states) {
        if (state.tabId == activeTabId && state.audible) {
            selected = &state;
            break;
        }
    }
    if (!selected) {
        for (const TabAudioState &state : states) {
            if (state.audible) {
                selected = &state;
                break;
            }
        }
    }

    if (selected) {
        session[QStringLiteral("title")] = selected->title.isEmpty()
                ? m_browser->activeTitle() : selected->title;
        session[QStringLiteral("url")] = selected->url.isEmpty()
                ? m_browser->activeUrl() : selected->url;
        session[QStringLiteral("tabId")] = selected->tabId;
        session[QStringLiteral("muted")] = selected->muted;
    } else {
        session[QStringLiteral("title")] = m_browser->activeTitle();
        session[QStringLiteral("url")] = m_browser->activeUrl();
        session[QStringLiteral("tabId")] = activeTabId;
        session[QStringLiteral("muted")] = false;
    }
    return session;
}

QStringList BrowserMediaProvider::capabilities() const
{
    return {QStringLiteral("play"), QStringLiteral("pause"), QStringLiteral("stop"),
            QStringLiteral("background"), QStringLiteral("session-metadata")};
}

bool BrowserMediaProvider::mediaPlay()
{
    if (!m_browser)
        return false;
    bool resumed = false;
    if (!m_focusPausedTabs.isEmpty()) {
        const QList<TabAudioState> states = tabStates();
        for (int tabId : m_focusPausedTabs) {
            for (const TabAudioState &state : states) {
                if (state.tabId == tabId && state.audible) {
                    m_browser->resumeTabAudio(tabId);
                    resumed = true;
                    break;
                }
            }
        }
        m_focusPausedTabs.clear();
        if (resumed)
            return true;
    }

    const int activeTabId = m_browser->activeTabId();
    if (activeTabId >= 0) {
        m_browser->resumeTabAudio(activeTabId);
        return true;
    }
    return false;
}

bool BrowserMediaProvider::mediaPause()
{
    if (!m_browser)
        return false;
    m_focusPausedTabs.clear();
    const QList<TabAudioState> states = tabStates();
    for (const TabAudioState &state : states) {
        if (state.audible && !state.muted) {
            m_focusPausedTabs.append(state.tabId);
            m_browser->pauseTabAudio(state.tabId);
        }
    }
    return !m_focusPausedTabs.isEmpty();
}

bool BrowserMediaProvider::mediaTogglePlayPause()
{
    return playbackState() == PlaybackState::Playing ? mediaPause() : mediaPlay();
}

bool BrowserMediaProvider::mediaStop()
{
    if (!m_browser)
        return false;
    m_focusPausedTabs.clear();
    m_browser->stopAllTabPlayback();
    return true;
}

bool BrowserMediaProvider::mediaSeekMs(qint64 positionMs)
{
    Q_UNUSED(positionMs);
    return false;
}

void BrowserMediaProvider::mediaShutdown()
{
    if (m_browser)
        m_browser->stopAllTabPlayback();
    m_focusPausedTabs.clear();
}