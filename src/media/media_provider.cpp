#include "media_provider.h"

MediaProvider::MediaProvider(QObject *parent)
    : QObject(parent)
{
}

MediaProvider::~MediaProvider() = default;

QString MediaProvider::mediaTypeName(MediaType type)
{
    switch (type) {
    case MediaType::Audio: return QStringLiteral("audio");
    case MediaType::Video: return QStringLiteral("video");
    case MediaType::Browser: return QStringLiteral("browser");
    case MediaType::External: return QStringLiteral("external");
    case MediaType::Unknown:
    default: return QStringLiteral("unknown");
    }
}

MediaProvider::MediaType MediaProvider::mediaTypeFromName(const QString &name)
{
    const QString normalized = name.trimmed().toLower();
    if (normalized == QStringLiteral("audio")) return MediaType::Audio;
    if (normalized == QStringLiteral("video")) return MediaType::Video;
    if (normalized == QStringLiteral("browser")) return MediaType::Browser;
    if (normalized == QStringLiteral("external")) return MediaType::External;
    return MediaType::Unknown;
}

QString MediaProvider::playbackStateName(PlaybackState state)
{
    switch (state) {
    case PlaybackState::Loading: return QStringLiteral("loading");
    case PlaybackState::Playing: return QStringLiteral("playing");
    case PlaybackState::Paused: return QStringLiteral("paused");
    case PlaybackState::Stopped: return QStringLiteral("stopped");
    case PlaybackState::Error: return QStringLiteral("error");
    case PlaybackState::Idle:
    default: return QStringLiteral("idle");
    }
}

MediaProvider::PlaybackState MediaProvider::playbackStateFromName(const QString &name)
{
    const QString normalized = name.trimmed().toLower();
    if (normalized == QStringLiteral("loading")) return PlaybackState::Loading;
    if (normalized == QStringLiteral("playing")) return PlaybackState::Playing;
    if (normalized == QStringLiteral("paused")) return PlaybackState::Paused;
    if (normalized == QStringLiteral("stopped")) return PlaybackState::Stopped;
    if (normalized == QStringLiteral("error")) return PlaybackState::Error;
    return PlaybackState::Idle;
}

bool MediaProvider::isPlayingState(PlaybackState state)
{
    return state == PlaybackState::Playing || state == PlaybackState::Loading;
}