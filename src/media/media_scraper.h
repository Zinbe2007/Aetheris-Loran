#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include "media_scanner.h"

// =============================================================================
// Aetheris 观澜 · Loran - 本地元数据读取器 (MediaScraper)
// =============================================================================
// 职责：
// 1. 只读取可验证的本地元数据：NFO / 本地海报 / 文件名解析；
// 2. 没有 NFO 时保持空字段，不伪造评分/简介/演职员；
// 3. 旧 douban_media_cache.json 中的演示数据不再读取；
// 4. 缓存持久化到 ~/.cache/aetheris/media_metadata_cache_v2.json。
// =============================================================================

class MediaScraper : public QObject
{
    Q_OBJECT

public:
    explicit MediaScraper(QObject *parent = nullptr);
    ~MediaScraper() override;

    QString scraperSource() const;
    void setScraperSource(const QString &source); // "douban" (默认) | "tmdb" | "nfo"

    void setApiKey(const QString &key);
    QString apiKey() const;

    // 读取单一剧目的本地 NFO / 本地图片元数据
    MediaItem scrapeItem(const MediaItem &rawItem);

    // 批量刮削并更新列表
    QList<MediaItem> scrapeAll(const QList<MediaItem> &rawItems);

    // 解析本地 NFO 文件
    static bool parseNfoFile(const QString &nfoPath, MediaItem &item);

    // 缓存管理
    void loadCache();
    void saveCache();

signals:
    void itemScraped(const MediaItem &item);
    void scrapeFinished();

private:
    QString m_scraperSource = QStringLiteral("douban");
    QString m_tmdbApiKey;
    QNetworkAccessManager *m_nam = nullptr;
    QMap<QString, QVariantMap> m_cache;
    QString m_cacheFilePath;
};
