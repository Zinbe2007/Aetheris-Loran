#include "media_engine.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStandardPaths>
#include <QDebug>
#include <QUrl>
#include <QSettings>
#include <QTimer>

MediaEngine *MediaEngine::s_instance = nullptr;

MediaEngine::MediaEngine(QObject *parent)
    : QObject(parent)
    , m_scanner(new MediaScanner(this))
    , m_scraper(new MediaScraper(this))
    , m_thumbnailGen(new ThumbnailGenerator(this))
    , m_player(new MediaPlayerController(this))
{
    s_instance = this;
    if (m_player)
        m_player->setHardwareDecodingEnabled(m_hwdecEnabled);

    connect(m_scanner, &MediaScanner::scanFinished, this, &MediaEngine::onScanFinished);
    connect(m_scanner, &MediaScanner::scanCancelled, this, &MediaEngine::onScanCancelled);
    m_thumbRebuildTimer = new QTimer(this);
    m_thumbRebuildTimer->setSingleShot(true);
    m_thumbRebuildTimer->setInterval(300);
    connect(m_thumbRebuildTimer, &QTimer::timeout, this, &MediaEngine::rebuildPreviewClips);
    connect(m_thumbnailGen, &ThumbnailGenerator::thumbnailReady, this, &MediaEngine::onThumbnailReady);

    connect(m_player, &MediaPlayerController::playbackStarted, this, [this](const QString &path, const QString &title) {
        emit isPlayingChanged();
        emit isPausedChanged();
        emit playbackStarted(title, path);
    });
    connect(m_player, &MediaPlayerController::playbackStopped, this, [this](const QString &path, int lastSec) {
        emit isPlayingChanged();
        emit isPausedChanged();
        emit playbackStopped(path, lastSec);
        rebuildPreviewClips();
    });
    connect(m_player, &MediaPlayerController::playbackError, this, [this](const QString &err) {
        emit playbackError(err);
        emit messageToast(err);
    });
    connect(m_player, &MediaPlayerController::playbackStateChanged, this, [this]() {
        emit isPlayingChanged();
        emit isPausedChanged();
    });
    connect(m_player, &MediaPlayerController::positionChanged, this, &MediaEngine::positionChanged);
    connect(m_player, &MediaPlayerController::durationChanged, this, &MediaEngine::durationChanged);
    connect(m_player, &MediaPlayerController::audioTrackChanged, this, &MediaEngine::audioTrackChanged);
    connect(m_player, &MediaPlayerController::subtitleTrackChanged, this, &MediaEngine::subtitleTrackChanged);
    connect(m_player, &MediaPlayerController::tracksChanged, this, &MediaEngine::tracksChanged);
    connect(m_player, &MediaPlayerController::hwdecStatusChanged, this, &MediaEngine::hwdecStatusChanged);
    connect(m_player, &MediaPlayerController::volumeChanged, this, &MediaEngine::volumeChanged);
    connect(m_player, &MediaPlayerController::playbackSpeedChanged, this, &MediaEngine::playbackSpeedChanged);

    // 初始化默认扫描源
    QStringList paths = m_scanner->scanPaths();
    for (const QString &p : paths) {
        QVariantMap src;
        src[QStringLiteral("path")] = p;
        if (p.contains(QStringLiteral("nas"), Qt::CaseInsensitive)) {
            src[QStringLiteral("name")] = QStringLiteral("NAS 媒体共享");
            src[QStringLiteral("type")] = QStringLiteral("nas");
        } else if (p.startsWith(QStringLiteral("/media")) || p.startsWith(QStringLiteral("/run/media"))) {
            src[QStringLiteral("name")] = QStringLiteral("外接移动存储设备");
            src[QStringLiteral("type")] = QStringLiteral("removable");
        } else {
            src[QStringLiteral("name")] = QStringLiteral("本地影视库");
            src[QStringLiteral("type")] = QStringLiteral("local");
        }
        m_scanSources.append(src);
    }

    // 片库只来自真实媒体扫描；改为进入影视视图时按需触发，避免在音乐页后台抢占 CPU/弹出视频 Toast。
    loadWatchlist();
}

MediaEngine::~MediaEngine()
{
    if (s_instance == this) {
        s_instance = nullptr;
    }
}

MediaEngine *MediaEngine::instance()
{
    return s_instance;
}

QVariantList MediaEngine::mediaList() const
{
    return m_cachedMediaList;
}

QVariantList MediaEngine::previewClips() const
{
    return m_cachedPreviewClips;
}

QVariantList MediaEngine::scanSources() const
{
    return m_scanSources;
}

bool MediaEngine::isScanning() const
{
    return m_scanner ? m_scanner->isScanning() : false;
}

QString MediaEngine::detectedPlayer() const
{
    return m_player ? m_player->detectedPlayerName() : QStringLiteral("未知");
}

bool MediaEngine::isPlaying() const
{
    return m_player ? m_player->isPlaying() : false;
}

QString MediaEngine::scraperSource() const
{
    return m_scraper ? m_scraper->scraperSource() : QStringLiteral("douban");
}

void MediaEngine::setScraperSource(const QString &source)
{
    if (m_scraper && m_scraper->scraperSource() != source) {
        m_scraper->setScraperSource(source);
        emit scraperSourceChanged();
        emit messageToast(QStringLiteral("元数据抓取源已切换为: ") + (source == QStringLiteral("douban") ? QStringLiteral("豆瓣电影") : source.toUpper()));
    }
}

bool MediaEngine::hwdecEnabled() const
{
    return m_hwdecEnabled;
}

void MediaEngine::setHwdecEnabled(bool enabled)
{
    if (m_hwdecEnabled != enabled) {
        m_hwdecEnabled = enabled;
        if (m_player)
            m_player->setHardwareDecodingEnabled(enabled);
        emit hwdecEnabledChanged();
        emit messageToast(m_hwdecEnabled ? QStringLiteral("已启用 mpv/GPU 硬件加速解码 (下次起播生效)") : QStringLiteral("已切换为 CPU 软件兼容解码 (下次起播生效)"));
    }
}

bool MediaEngine::resumeEnabled() const
{
    return m_resumeEnabled;
}

void MediaEngine::setResumeEnabled(bool enabled)
{
    if (m_resumeEnabled != enabled) {
        m_resumeEnabled = enabled;
        emit resumeEnabledChanged();
        emit messageToast(m_resumeEnabled ? QStringLiteral("已开启断点续播位置记忆") : QStringLiteral("已关闭断点续播记忆"));
    }
}

void MediaEngine::refreshMediaLibrary()
{
    m_cachedMediaList.clear();

    for (const auto &item : m_items) {
        m_cachedMediaList.append(mediaItemToMap(item));
    }

    emit mediaListChanged();
    rebuildPreviewClips();
}

void MediaEngine::rebuildPreviewClips()
{
    m_cachedPreviewClips.clear();

    for (const auto &item : m_items) {
        for (const auto &ep : item.episodes) {
            QVariantMap clip;
            clip[QStringLiteral("showId")] = item.id;
            clip[QStringLiteral("showTitle")] = item.title;
            clip[QStringLiteral("episodeTitle")] = ep.title;
            clip[QStringLiteral("season")] = ep.season;
            clip[QStringLiteral("episode")] = ep.episode;
            clip[QStringLiteral("filePath")] = ep.filePath;
            clip[QStringLiteral("resolution")] = item.resolution;
            clip[QStringLiteral("rating")] = item.rating;
            clip[QStringLiteral("ratingSource")] = item.ratingSource;
            clip[QStringLiteral("progressPercent")] = item.progressPercent;

            QString stillPath = ep.localStillPath;
            if (stillPath.isEmpty() || !QFile::exists(stillPath)) {
                stillPath = m_thumbnailGen->getThumbnail(ep.filePath, item.title, ep.title, ep.episode * 180 + 60);
            }
            clip[QStringLiteral("thumbnail")] = stillPath.isEmpty()
                ? QStringLiteral("qrc:/Aetheris/assets/wallpapers/default_wallpaper.jpg")
                : QUrl::fromLocalFile(stillPath).toString();

            m_cachedPreviewClips.append(clip);
        }
    }

    emit previewClipsChanged();
}

QVariantMap MediaEngine::mediaItemToMap(const MediaItem &item) const
{
    QVariantMap map;
    map[QStringLiteral("id")] = item.id;
    map[QStringLiteral("title")] = item.title;
    map[QStringLiteral("originalTitle")] = item.originalTitle;
    map[QStringLiteral("year")] = item.year;
    map[QStringLiteral("type")] = item.type;
    map[QStringLiteral("resolution")] = item.resolution;
    map[QStringLiteral("audio")] = item.audio;
    map[QStringLiteral("durationSec")] = item.durationSec;
    map[QStringLiteral("watchedSec")] = item.watchedSec;
    map[QStringLiteral("progressPercent")] = item.progressPercent;
    map[QStringLiteral("director")] = item.director;
    map[QStringLiteral("actors")] = item.actors;
    map[QStringLiteral("tags")] = item.tags;
    map[QStringLiteral("description")] = item.description;
    map[QStringLiteral("rating")] = item.rating;
    map[QStringLiteral("ratingSource")] = item.ratingSource;
    map[QStringLiteral("poster")] = item.poster;
    map[QStringLiteral("backdrop")] = item.backdrop.isEmpty() ? item.poster : item.backdrop;
    map[QStringLiteral("filePath")] = item.filePath;
    map[QStringLiteral("inWatchlist")] = m_watchlist.contains(item.id);

    if (item.durationSec <= 0) {
        map[QStringLiteral("duration")] = QStringLiteral("时长未知");
    } else {
        int h = item.durationSec / 3600;
        int m = (item.durationSec % 3600) / 60;
        map[QStringLiteral("duration")] = (h > 0)
            ? QStringLiteral("%1:%2:00").arg(h).arg(m, 2, 10, QLatin1Char('0'))
            : QStringLiteral("%1 分钟").arg(m);
    }

    QVariantList epsList;
    for (const auto &ep : item.episodes) {
        QVariantMap epMap;
        epMap[QStringLiteral("title")] = ep.title;
        epMap[QStringLiteral("season")] = ep.season;
        epMap[QStringLiteral("episode")] = ep.episode;
        epMap[QStringLiteral("filePath")] = ep.filePath;
        QString thumb = ep.localStillPath;
        if (thumb.isEmpty() || !QFile::exists(thumb)) {
            thumb = m_thumbnailGen->getThumbnail(ep.filePath, item.title, ep.title, ep.episode * 180 + 60);
        }
        epMap[QStringLiteral("still")] = thumb.isEmpty()
            ? QStringLiteral("qrc:/Aetheris/assets/wallpapers/default_wallpaper.jpg")
            : QUrl::fromLocalFile(thumb).toString();
        epsList.append(epMap);
    }
    map[QStringLiteral("episodes")] = epsList;
    map[QStringLiteral("episodeCount")] = epsList.size();

    return map;
}

void MediaEngine::setActiveUser(const QString &userId)
{
    const QString next = userId.trimmed().isEmpty() ? QStringLiteral("user_admin") : userId.trimmed();
    if (next == m_activeUserId) return;
    m_activeUserId = next;
    if (m_player) m_player->setProfileUser(m_activeUserId);
    loadWatchlist();
    refreshMediaLibrary();
}

QString MediaEngine::watchlistPath() const
{
    // 配置根默认跟随系统标准配置目录或环境变量指定的隔离目录
    // 的家目录；未安装服务时保持旧路径，测试/开发环境仍可运行。
    const QString profileConfig = qEnvironmentVariable("AETHERIS_PROFILE_CONFIG_DIR").trimmed();
    const QString base = profileConfig.isEmpty()
        ? QStandardPaths::writableLocation(QStandardPaths::ConfigLocation)
              + QStringLiteral("/aetheris")
        : profileConfig;
    const QString dir = base + QStringLiteral("/users/") + m_activeUserId;
    QDir().mkpath(dir);
    return dir + QStringLiteral("/media_watchlist.ini");
}

void MediaEngine::loadWatchlist()
{
    QSettings settings(watchlistPath(), QSettings::IniFormat);
    m_watchlist.clear();
    const QStringList ids = settings.value(QStringLiteral("ids")).toStringList();
    for (const QString &id : ids) {
        if (!id.isEmpty()) m_watchlist.insert(id);
    }
}

void MediaEngine::saveWatchlist()
{
    QSettings settings(watchlistPath(), QSettings::IniFormat);
    settings.setValue(QStringLiteral("ids"), QStringList(m_watchlist.begin(), m_watchlist.end()));
    settings.sync();
}

QVariantList MediaEngine::watchlist() const
{
    QVariantList result;
    for (const auto &item : m_items) {
        if (!m_watchlist.contains(item.id)) continue;
        result.append(mediaItemToMap(item));
    }
    return result;
}

bool MediaEngine::isInWatchlist(const QString &mediaId) const
{
    return m_watchlist.contains(mediaId);
}

bool MediaEngine::toggleWatchlist(const QString &mediaId)
{
    if (mediaId.isEmpty()) return false;
    if (m_watchlist.contains(mediaId)) m_watchlist.remove(mediaId);
    else m_watchlist.insert(mediaId);
    saveWatchlist();
    refreshMediaLibrary();
    emit watchlistChanged();
    return m_watchlist.contains(mediaId);
}

void MediaEngine::startInitialScanIfNeeded()
{
    if (m_initialScanDone || qEnvironmentVariableIsSet("AETHERIS_DISABLE_AUTO_SCAN"))
        return;
    m_initialScanDone = true;
    m_manualScanRequested = false;
    if (m_scanner && !m_scanner->isScanning()) {
        emit isScanningChanged();
        m_scanner->startScan();
    }
}

void MediaEngine::scanAll()
{
    if (m_scanner->isScanning()) {
        emit messageToast(QStringLiteral("媒体扫描正在进行中"));
        return;
    }
    m_initialScanDone = true;
    m_manualScanRequested = true;
    emit isScanningChanged();
    emit messageToast(QStringLiteral("正在扫描本地硬盘与 NAS 媒体源..."));
    m_scanner->startScan();
}

void MediaEngine::onScanCancelled()
{
    emit scanCancelled();
    emit isScanningChanged();
    emit messageToast(QStringLiteral("媒体扫描已取消"));
}

void MediaEngine::cancelScan()
{
    if (m_scanner)
        m_scanner->stopScan();
}

void MediaEngine::rescanAndScrapeDouban()
{
    if (m_scanner->isScanning()) {
        emit messageToast(QStringLiteral("媒体扫描正在进行中"));
        return;
    }
    m_initialScanDone = true;
    m_manualScanRequested = true;
    emit messageToast(QStringLiteral("正在重新扫描媒体库并读取本地元数据..."));
    emit isScanningChanged();
    m_scanner->startScan();
}

void MediaEngine::clearThumbnailCache()
{
    QString thumbDir = QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + QStringLiteral("/aetheris/thumbnails");
    QDir dir(thumbDir);
    if (dir.exists()) {
        dir.removeRecursively();
        dir.mkpath(thumbDir);
    }
    rebuildPreviewClips();
    emit messageToast(QStringLiteral("已清空切片与剧照缩略图缓存池"));
}

void MediaEngine::onScanFinished(const QList<MediaItem> &scannedItems)
{
    const bool wasManual = m_manualScanRequested;
    m_manualScanRequested = false;
    emit isScanningChanged();
    if (scannedItems.isEmpty()) {
        m_items.clear();
        refreshMediaLibrary();
        if (wasManual)
            emit messageToast(QStringLiteral("未在指定目录中扫描到视频文件"));
        return;
    }

    if (wasManual)
        emit messageToast(QStringLiteral("媒体扫描完成，正在读取本地元数据..."));

    QList<MediaItem> scraped = m_scraper->scrapeAll(scannedItems);
    m_items = scraped;
    refreshMediaLibrary();
    if (wasManual)
        emit messageToast(QStringLiteral("媒体库已更新：%1 个条目").arg(m_items.size()));
}

void MediaEngine::onThumbnailReady(const QString &videoPath, const QString &thumbnailPath)
{
    Q_UNUSED(videoPath);
    Q_UNUSED(thumbnailPath);
    // 缩略图可能在短时间内批量完成；防抖合并模型更新，避免 GUI 抖动。
    if (m_thumbRebuildTimer)
        m_thumbRebuildTimer->start();
}

bool MediaEngine::playMedia(const QString &filePath, const QString &title, bool resume)
{
    int resumeSec = (resume && m_resumeEnabled) ? -1 : 0;
    return m_player->play(filePath, title, resumeSec);
}

void MediaEngine::stopPlayback()
{
    if (m_player) {
        m_player->stop();
    }
}

void MediaEngine::addScanSource(const QString &path, const QString &name)
{
    if (path.isEmpty()) return;
    m_scanner->addScanPath(path);

    QVariantMap src;
    src[QStringLiteral("path")] = path;
    src[QStringLiteral("name")] = name.isEmpty() ? path : name;
    src[QStringLiteral("type")] = path.contains(QStringLiteral("nas"), Qt::CaseInsensitive) ? QStringLiteral("nas") : QStringLiteral("local");
    m_scanSources.append(src);

    emit scanSourcesChanged();
    scanAll();
}

void MediaEngine::removeScanSource(const QString &path)
{
    m_scanner->removeScanPath(path);
    for (int i = 0; i < m_scanSources.size(); ++i) {
        if (m_scanSources[i].toMap().value(QStringLiteral("path")).toString() == path) {
            m_scanSources.removeAt(i);
            break;
        }
    }
    emit scanSourcesChanged();
}

bool MediaEngine::isPaused() const
{
    return m_player ? m_player->isPaused() : false;
}

int MediaEngine::positionSec() const
{
    return m_player ? m_player->positionSec() : 0;
}

int MediaEngine::durationSec() const
{
    return m_player ? m_player->durationSec() : 0;
}

QString MediaEngine::currentAudioTrack() const
{
    return m_player ? m_player->currentAudioTrack() : QString();
}

QString MediaEngine::currentSubtitleTrack() const
{
    return m_player ? m_player->currentSubtitleTrack() : QString();
}

int MediaEngine::currentAudioTrackId() const
{
    return m_player ? m_player->currentAudioTrackId() : -1;
}

int MediaEngine::currentSubtitleTrackId() const
{
    return m_player ? m_player->currentSubtitleTrackId() : -1;
}

QVariantList MediaEngine::audioTracks() const
{
    return m_player ? m_player->audioTracks() : QVariantList();
}

QVariantList MediaEngine::subtitleTracks() const
{
    return m_player ? m_player->subtitleTracks() : QVariantList();
}

QString MediaEngine::activeDecoder() const
{
    return m_player ? m_player->activeDecoder() : QStringLiteral("待起播");
}

QString MediaEngine::hwdecStatus() const
{
    return m_player ? m_player->hwdecStatus() : QStringLiteral("software");
}

QString MediaEngine::hwdecFallbackReason() const
{
    return m_player ? m_player->hwdecFallbackReason() : QString();
}

QString MediaEngine::configuredHwdec() const
{
    return m_player ? m_player->configuredHwdec() : QStringLiteral("no");
}

QString MediaEngine::currentPath() const
{
    return m_player ? m_player->currentPath() : QString();
}

QString MediaEngine::currentTitle() const
{
    return m_player ? m_player->currentTitle() : QString();
}

int MediaEngine::volume() const
{
    return m_player ? m_player->volume() : 100;
}

void MediaEngine::setVolume(int value)
{
    if (m_player)
        m_player->setVolume(value);
}

qreal MediaEngine::playbackSpeed() const
{
    return m_player ? m_player->playbackSpeed() : 1.0;
}

void MediaEngine::setPlaybackSpeed(qreal speed)
{
    if (m_player)
        m_player->setPlaybackSpeed(speed);
}

void MediaEngine::cyclePlaybackSpeed()
{
    if (m_player) {
        m_player->cyclePlaybackSpeed();
        emit messageToast(QStringLiteral("播放速度: %1x").arg(m_player->playbackSpeed(), 0, 'f', 2));
    }
}

void MediaEngine::pausePlayback()
{
    if (m_player) m_player->pause();
}

void MediaEngine::resumePlayback()
{
    if (m_player) m_player->resume();
}

void MediaEngine::togglePlayPause()
{
    if (m_player) m_player->togglePlayPause();
}

void MediaEngine::seek(int targetSec)
{
    if (m_player) m_player->seek(targetSec);
}

void MediaEngine::seekRelative(int deltaSec)
{
    if (m_player) m_player->seekRelative(deltaSec);
}

void MediaEngine::cycleAudioTrack()
{
    if (m_player) {
        m_player->cycleAudioTrack();
        emit messageToast(QStringLiteral("音轨切换为: ") + m_player->currentAudioTrack());
    }
}

void MediaEngine::cycleSubtitleTrack()
{
    if (m_player) {
        m_player->cycleSubtitleTrack();
        emit messageToast(QStringLiteral("字幕切换为: ") + m_player->currentSubtitleTrack());
    }
}

void MediaEngine::selectAudioTrack(int trackId)
{
    if (m_player) {
        m_player->selectAudioTrack(trackId);
        emit messageToast(QStringLiteral("音轨切换为: ") + m_player->currentAudioTrack());
    }
}

void MediaEngine::selectSubtitleTrack(int trackId)
{
    if (m_player) {
        m_player->selectSubtitleTrack(trackId);
        emit messageToast(QStringLiteral("字幕切换为: ") + m_player->currentSubtitleTrack());
    }
}

bool MediaEngine::addExternalSubtitle(const QString &filePath)
{
    return m_player ? m_player->addExternalSubtitle(filePath) : false;
}

bool MediaEngine::applyPluginPlaybackOptions(const QVariantMap &options)
{
    return m_player ? m_player->applyPluginPlaybackOptions(options) : false;
}

QVariantMap MediaEngine::codecDiagnostics() const
{
    return m_player ? m_player->codecDiagnostics() : QVariantMap();
}

