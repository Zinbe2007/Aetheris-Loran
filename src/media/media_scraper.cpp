#include "media_scraper.h"
#include <QFile>
#include <QFileInfo>
#include <QDir>
#include <QStandardPaths>
#include <QJsonDocument>
#include <QJsonObject>
#include <QXmlStreamReader>
#include <QDebug>

// =============================================================================
// MediaScraper（Phase 1 真实性重写）
// -----------------------------------------------------------------------------
// 只使用可验证的本地元数据源：
//   1. 同目录 NFO（Kodi/Emby 兼容的 title/plot/year/rating/actor/genre）；
//   2. 同目录 poster/fanart 图片；
//   3. 媒体文件名/目录名解析结果（由 MediaScanner 提供）。
// 不再内置任何影片评分/简介/演职员特征库；没有来源时字段保持空值。
// 旧的 douban_media_cache.json（含伪造数据）不再读取。
// =============================================================================

MediaScraper::MediaScraper(QObject *parent)
    : QObject(parent)
    , m_nam(new QNetworkAccessManager(this))
{
    m_scraperSource = QStringLiteral("nfo");
    QByteArray envKey = qgetenv("TMDB_API_KEY");
    if (!envKey.isEmpty())
        m_tmdbApiKey = QString::fromLatin1(envKey);

    QString cacheDir = QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + QStringLiteral("/aetheris");
    QDir().mkpath(cacheDir);
    m_cacheFilePath = cacheDir + QStringLiteral("/media_metadata_cache_v2.json");
    loadCache();
}

MediaScraper::~MediaScraper()
{
    saveCache();
}

QString MediaScraper::scraperSource() const
{
    return m_scraperSource;
}

void MediaScraper::setScraperSource(const QString &source)
{
    // 当前可验证的实现只有 nfo/local。tmdb/douban 不再伪装成功。
    if (source == QStringLiteral("nfo") || source == QStringLiteral("local"))
        m_scraperSource = QStringLiteral("nfo");
    else
        m_scraperSource = QStringLiteral("nfo");
}

void MediaScraper::setApiKey(const QString &key)
{
    m_tmdbApiKey = key;
}

QString MediaScraper::apiKey() const
{
    return m_tmdbApiKey;
}

void MediaScraper::loadCache()
{
    QFile file(m_cacheFilePath);
    if (!file.open(QIODevice::ReadOnly)) return;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isObject()) return;
    const QJsonObject root = doc.object();
    for (auto it = root.begin(); it != root.end(); ++it)
        m_cache.insert(it.key(), it.value().toObject().toVariantMap());
}

void MediaScraper::saveCache()
{
    QJsonObject root;
    for (auto it = m_cache.begin(); it != m_cache.end(); ++it)
        root.insert(it.key(), QJsonObject::fromVariantMap(it.value()));
    QFile file(m_cacheFilePath);
    if (file.open(QIODevice::WriteOnly)) {
        file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        file.write(QJsonDocument(root).toJson(QJsonDocument::Compact));
    }
}

bool MediaScraper::parseNfoFile(const QString &nfoPath, MediaItem &item)
{
    QFile file(nfoPath);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) return false;

    bool sawTitle = false;
    QXmlStreamReader xml(&file);
    while (!xml.atEnd() && !xml.hasError()) {
        xml.readNext();
        if (!xml.isStartElement()) continue;
        const QString name = xml.name().toString().toLower();
        if (name == QStringLiteral("title")) {
            item.title = xml.readElementText().trimmed();
            sawTitle = !item.title.isEmpty();
        } else if (name == QStringLiteral("originaltitle")) {
            item.originalTitle = xml.readElementText().trimmed();
        } else if (name == QStringLiteral("plot") || name == QStringLiteral("outline")) {
            item.description = xml.readElementText().trimmed();
        } else if (name == QStringLiteral("year")) {
            item.year = xml.readElementText().trimmed();
        } else if (name == QStringLiteral("director")) {
            item.director = xml.readElementText().trimmed();
        } else if (name == QStringLiteral("rating")) {
            bool ok = false;
            const double rating = xml.readElementText().toDouble(&ok);
            if (ok && rating > 0.0) {
                item.rating = rating;
                item.ratingSource = QStringLiteral("本地 NFO");
            }
        } else if (name == QStringLiteral("actor")) {
            while (!(xml.isEndElement() && xml.name().toString().toLower() == QStringLiteral("actor"))) {
                xml.readNext();
                if (xml.isStartElement() && xml.name().toString().toLower() == QStringLiteral("name")) {
                    const QString actorName = xml.readElementText().trimmed();
                    if (!actorName.isEmpty())
                        item.actors = item.actors.isEmpty() ? actorName
                                                            : item.actors + QStringLiteral(" / ") + actorName;
                }
            }
        } else if (name == QStringLiteral("genre")) {
            const QString genre = xml.readElementText().trimmed();
            if (!genre.isEmpty())
                item.tags.append(genre);
        }
    }
    return sawTitle && !xml.hasError();
}

MediaItem MediaScraper::scrapeItem(const MediaItem &rawItem)
{
    MediaItem item = rawItem;
    if (item.ratingSource.isEmpty())
        item.ratingSource = QStringLiteral("未获取");
    if (item.rating < 0.0)
        item.rating = 0.0;

    const QString cacheKey = item.filePath.isEmpty() ? item.title : item.filePath;
    if (!cacheKey.isEmpty() && m_cache.contains(cacheKey)) {
        const QVariantMap cached = m_cache.value(cacheKey);
        if (cached.value(QStringLiteral("nfoFound")).toBool()) {
            item.title = cached.value(QStringLiteral("title"), item.title).toString();
            item.originalTitle = cached.value(QStringLiteral("originalTitle"), item.originalTitle).toString();
            item.year = cached.value(QStringLiteral("year"), item.year).toString();
            item.description = cached.value(QStringLiteral("description"), item.description).toString();
            item.director = cached.value(QStringLiteral("director"), item.director).toString();
            item.actors = cached.value(QStringLiteral("actors"), item.actors).toString();
            item.tags = cached.value(QStringLiteral("tags"), item.tags).toStringList();
            item.rating = cached.value(QStringLiteral("rating"), 0.0).toDouble();
            item.ratingSource = cached.value(QStringLiteral("ratingSource"), QStringLiteral("本地 NFO")).toString();
            if (item.poster.isEmpty())
                item.poster = cached.value(QStringLiteral("poster")).toString();
            if (item.backdrop.isEmpty())
                item.backdrop = cached.value(QStringLiteral("backdrop")).toString();
            return item;
        }
    }

    bool nfoFound = false;
    if (!item.filePath.isEmpty()) {
        const QFileInfo fi(item.filePath);
        const QDir dir = fi.dir();
        const QString baseName = fi.completeBaseName();
        const QStringList nfoCandidates = {
            dir.absoluteFilePath(baseName + QStringLiteral(".nfo")),
            dir.absoluteFilePath(QStringLiteral("movie.nfo")),
            dir.absoluteFilePath(QStringLiteral("tvshow.nfo"))
        };
        for (const QString &nfo : nfoCandidates) {
            if (QFile::exists(nfo) && parseNfoFile(nfo, item)) {
                nfoFound = true;
                qInfo() << "[MediaScraper] 从本地 NFO 读取元数据:" << nfo;
                break;
            }
        }

        // 本地图片资产（不是网络下载，也不伪造图片）。
        if (item.poster.isEmpty()) {
            const QStringList posters = {
                dir.absoluteFilePath(QStringLiteral("poster.jpg")),
                dir.absoluteFilePath(QStringLiteral("poster.png")),
                dir.absoluteFilePath(QStringLiteral("folder.jpg")),
                dir.absoluteFilePath(QStringLiteral("cover.jpg"))
            };
            for (const QString &p : posters) {
                if (QFile::exists(p)) { item.poster = p; break; }
            }
        }
        if (item.backdrop.isEmpty()) {
            const QStringList backdrops = {
                dir.absoluteFilePath(QStringLiteral("fanart.jpg")),
                dir.absoluteFilePath(QStringLiteral("backdrop.jpg")),
                dir.absoluteFilePath(QStringLiteral("background.jpg"))
            };
            for (const QString &p : backdrops) {
                if (QFile::exists(p)) { item.backdrop = p; break; }
            }
        }
    }

    if (nfoFound) {
        QVariantMap cached;
        cached[QStringLiteral("nfoFound")] = true;
        cached[QStringLiteral("title")] = item.title;
        cached[QStringLiteral("originalTitle")] = item.originalTitle;
        cached[QStringLiteral("year")] = item.year;
        cached[QStringLiteral("description")] = item.description;
        cached[QStringLiteral("director")] = item.director;
        cached[QStringLiteral("actors")] = item.actors;
        cached[QStringLiteral("tags")] = item.tags;
        cached[QStringLiteral("rating")] = item.rating;
        cached[QStringLiteral("ratingSource")] = item.ratingSource;
        cached[QStringLiteral("poster")] = item.poster;
        cached[QStringLiteral("backdrop")] = item.backdrop;
        m_cache.insert(cacheKey, cached);
    }

    return item;
}

QList<MediaItem> MediaScraper::scrapeAll(const QList<MediaItem> &rawItems)
{
    QList<MediaItem> result;
    for (const auto &raw : rawItems) {
        MediaItem scraped = scrapeItem(raw);
        result.append(scraped);
        emit itemScraped(scraped);
    }
    saveCache();
    emit scrapeFinished();
    return result;
}