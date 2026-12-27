#pragma once

#include <QObject>
#include <QString>
#include <QImage>
#include <QMutex>
#include <QQueue>
#include <QSet>
#include <QFuture>
#include <atomic>
#include "media_scanner.h"

// =============================================================================
// Aetheris 观澜 · Loran - 视频切片与剧照缩略图生成器 (ThumbnailGenerator)
// =============================================================================
// 职责：
// 1. 调用 ffmpegthumbnailer / ffmpeg 生成分集剧照切片；
// 2. 线程安全队列异步处理，避免同时发起过多进程阻塞 CPU；
// 3. 磁盘缓存管理与极速命中 (~/.cache/aetheris/thumbnails)；
// 4. 离线/截取失败兜底：自动使用 QPainter 绘制与 Shell 风格同频的电影质感剧照卡片。
// =============================================================================

struct ThumbnailTask {
    QString videoPath;
    QString showTitle;
    QString episodeTitle;
    int timeOffsetSec = 120;
    QString outputKey;
};

class ThumbnailGenerator : public QObject
{
    Q_OBJECT

public:
    explicit ThumbnailGenerator(QObject *parent = nullptr);
    ~ThumbnailGenerator() override;

    // 获取剧照路径 (若已缓存直接返回，若未缓存则触发后台生成并返回占位图)
    QString getThumbnail(const QString &videoPath, const QString &showTitle, const QString &episodeTitle, int timeOffsetSec = 180);

    // 批量生成分集切片
    void generateForEpisodes(const MediaItem &item);

    // 检查是否有外部硬件截取器 (ffmpegthumbnailer / ffmpeg)
    bool hasThumbnailer() const;

signals:
    void thumbnailReady(const QString &videoPath, const QString &thumbnailPath);

private:
    void processQueue();
    bool executeThumbnailer(const QString &videoPath, const QString &outputPath, int timeOffsetSec);
    void generateFallbackImage(const QString &outputPath, const QString &showTitle, const QString &episodeTitle);

    QString m_cacheDir;
    QString m_ffmpegthumbnailerPath;
    QString m_ffmpegPath;
    QQueue<ThumbnailTask> m_taskQueue;
    QSet<QString> m_inFlight;
    QMutex m_mutex;
    std::atomic_bool m_stopRequested{false};
    QFuture<void> m_workerFuture;
    bool m_isWorkerRunning = false;
};

