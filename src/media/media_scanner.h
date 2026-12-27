#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <QFileInfo>
#include <QDir>
#include <QThread>
#include <QMutex>
#include <atomic>
#include <QFuture>
#include <QElapsedTimer>

// =============================================================================
// Aetheris 观澜 · Loran - 媒体扫描器 (MediaScanner)
// =============================================================================
// 职责：
// 1. 扫描本地目录、移动硬盘及 NAS 挂载点下的影视文件；
// 2. 智能解析影视文件名，提取电影名称、电视剧季集编号 (如 S01E02 / EP03)；
// 3. 将单集聚合为电视剧目或独立电影，提取本地 NFO 与海报。
// =============================================================================

struct MediaEpisode {
    QString title;
    int season = 1;
    int episode = 1;
    QString filePath;
    qint64 fileSize = 0;
    QString localStillPath; // 本地剧照或截取切片
};

struct MediaItem {
    QString id;
    QString title;
    QString originalTitle;
    QString year;
    QString type; // "movie" | "tv"
    QString resolution;
    QString audio;
    int durationSec = 0;
    int watchedSec = 0;
    int progressPercent = 0;
    QString director;
    QString actors;
    QStringList tags;
    QString description;
    double rating = 0.0; // 0 = 未获取，不伪造评分
    QString ratingSource; // 空 = 未获取
    QString poster;
    QString backdrop;
    QString filePath; // 主文件或第一集文件
    QList<MediaEpisode> episodes;
};

class MediaScanner : public QObject
{
    Q_OBJECT

public:
    explicit MediaScanner(QObject *parent = nullptr);
    ~MediaScanner() override;

    // 扫描配置
    void setScanPaths(const QStringList &paths);
    QStringList scanPaths() const;
    void addScanPath(const QString &path);
    void removeScanPath(const QString &path);

    // 常用默认媒体路径获取
    static QStringList defaultMediaPaths();

    // 解析工具方法
    static bool isVideoFile(const QString &filePath);
    static QString cleanMediaTitle(const QString &rawName, QString *outYear = nullptr);
    static bool parseEpisodeInfo(const QString &fileName, int *outSeason, int *outEpisode);

    // 异步扫描控制
    void startScan();
    void stopScan();
    bool isScanning() const;

signals:
    void scanStarted();
    void scanProgress(int scannedFiles, const QString &currentPath);
    void scanFinished(const QList<MediaItem> &items);
    void scanCancelled();

private:
    void runScanInternal();
    void processDirectory(const QDir &dir, QList<MediaItem> &items, int &fileCount,
                          int depth, const QElapsedTimer &timer);
    void processFile(const QFileInfo &info, QList<MediaItem> &items);

    QStringList m_scanPaths;
    bool m_isScanning = false;
    std::atomic_bool m_stopRequested{false};
    QFuture<void> m_scanFuture;
    int m_maxDepth = 12;
    int m_maxFiles = 50000;
    int m_maxDurationMs = 180000;
    mutable QMutex m_mutex;
};

