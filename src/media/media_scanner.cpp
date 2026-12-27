#include "media_scanner.h"
#include <QRegularExpression>
#include <QStandardPaths>
#include <QDebug>
#include <QtConcurrent/QtConcurrent>
#include <QCryptographicHash>

MediaScanner::MediaScanner(QObject *parent)
    : QObject(parent)
{
    m_scanPaths = defaultMediaPaths();
}

MediaScanner::~MediaScanner()
{
    m_stopRequested.store(true);
    if (m_scanFuture.isRunning())
        m_scanFuture.waitForFinished();
}

QStringList MediaScanner::defaultMediaPaths()
{
    QStringList paths;
    // 1. 当前用户的家目录。
    const QString profileHome = qEnvironmentVariable("AETHERIS_PROFILE_HOME").trimmed();
    const QString home = profileHome.isEmpty() ? QDir::homePath() : profileHome;
    QString movies = home + QStringLiteral("/Videos");
    if (QDir(movies).exists()) {
        paths.append(movies);
    }
    // 2. 共享媒体根。
    const QString mediaRoot = QStringLiteral("/srv/aetheris/media");
    for (const QString &name : {QStringLiteral("Movies"), QStringLiteral("Music"),
                                QStringLiteral("Pictures"), QStringLiteral("Shared"),
                                QStringLiteral("Public")}) {
        const QString path = mediaRoot + QLatin1Char('/') + name;
        const QFileInfo info(path);
        if (info.exists() && info.isReadable() && !paths.contains(path))
            paths.append(path);
    }

    // 2. 常见外接移动设备与 NAS 挂载路径
    QStringList mountDirs = {
        QStringLiteral("/media/") + QString::fromLatin1(qgetenv("USER")),
        QStringLiteral("/run/media/") + QString::fromLatin1(qgetenv("USER")),
        QStringLiteral("/mnt/nas"),
        QStringLiteral("/mnt/media"),
        QStringLiteral("/media/nas")
    };
    for (const QString &m : mountDirs) {
        if (QDir(m).exists() && !paths.contains(m)) {
            paths.append(m);
        }
    }

    return paths;
}

void MediaScanner::setScanPaths(const QStringList &paths)
{
    QMutexLocker locker(&m_mutex);
    m_scanPaths = paths;
}

QStringList MediaScanner::scanPaths() const
{
    QMutexLocker locker(&m_mutex);
    return m_scanPaths;
}

void MediaScanner::addScanPath(const QString &path)
{
    QMutexLocker locker(&m_mutex);
    if (!path.isEmpty() && !m_scanPaths.contains(path)) {
        m_scanPaths.append(path);
    }
}

void MediaScanner::removeScanPath(const QString &path)
{
    QMutexLocker locker(&m_mutex);
    m_scanPaths.removeAll(path);
}

bool MediaScanner::isVideoFile(const QString &filePath)
{
    static const QStringList videoExts = {
        QStringLiteral("mp4"), QStringLiteral("mkv"), QStringLiteral("avi"),
        QStringLiteral("mov"), QStringLiteral("wmv"), QStringLiteral("flv"),
        QStringLiteral("webm"), QStringLiteral("ts"), QStringLiteral("m2ts"),
        QStringLiteral("iso"), QStringLiteral("rmvb"), QStringLiteral("m4v")
    };
    QFileInfo info(filePath);
    return videoExts.contains(info.suffix().toLower());
}

bool MediaScanner::parseEpisodeInfo(const QString &fileName, int *outSeason, int *outEpisode)
{
    if (outSeason) *outSeason = 1;
    if (outEpisode) *outEpisode = 1;

    // 常见季集正则匹配：
    // 1. S01E02 / s1e02 / S1E2
    static const QRegularExpression seRegex(QStringLiteral(R"([sS](\d{1,2})[eE](\d{1,3}))"));
    auto match = seRegex.match(fileName);
    if (match.hasMatch()) {
        if (outSeason) *outSeason = match.captured(1).toInt();
        if (outEpisode) *outEpisode = match.captured(2).toInt();
        return true;
    }

    // 2. 1x05
    static const QRegularExpression xRegex(QStringLiteral(R"((\d{1,2})[xX](\d{1,3}))"));
    match = xRegex.match(fileName);
    if (match.hasMatch()) {
        if (outSeason) *outSeason = match.captured(1).toInt();
        if (outEpisode) *outEpisode = match.captured(2).toInt();
        return true;
    }

    // 3. EP02 / ep02
    static const QRegularExpression epRegex(QStringLiteral(R"([eE][pP](\d{1,3}))"));
    match = epRegex.match(fileName);
    if (match.hasMatch()) {
        if (outEpisode) *outEpisode = match.captured(1).toInt();
        return true;
    }

    // 4. 中文匹配：第2集 / 第02话
    static const QRegularExpression cnRegex(QStringLiteral(R"(第(\d{1,3})[集话期])"));
    match = cnRegex.match(fileName);
    if (match.hasMatch()) {
        if (outEpisode) *outEpisode = match.captured(1).toInt();
        return true;
    }

    return false;
}

QString MediaScanner::cleanMediaTitle(const QString &rawName, QString *outYear)
{
    QString name = rawName;

    // 去除扩展名
    int dotIndex = name.lastIndexOf(QLatin1Char('.'));
    if (dotIndex > 0) {
        name = name.left(dotIndex);
    }

    // 提取年份 (如 19xx 或 20xx)
    static const QRegularExpression yearRegex(QStringLiteral(R"(\b(19\d{2}|20\d{2})\b)"));
    auto yearMatch = yearRegex.match(name);
    if (yearMatch.hasMatch()) {
        if (outYear) *outYear = yearMatch.captured(1);
        // 截取年份前的名字
        int pos = yearMatch.capturedStart();
        if (pos > 0) {
            name = name.left(pos);
        }
    } else if (outYear) {
        outYear->clear();
    }

    // 去除常见压制组、规格、编码标签
    static const QRegularExpression noiseRegex(
        QStringLiteral(R"((2160[pP]|1080[pP]|720[pP]|4[kK]|8[kK]|UHD|HDR|HDR10|DV|Dolby|Vision|Atmos|BluRay|BDRip|BRRip|REMUX|WEB-DL|WEBRip|HDTV|x264|x265|H264|H265|HEVC|AVC|AAC|DTS|DTS-HD|TrueHD|PROPER|REPACK|10bit|60fps|DDP\d|MA\.\d).*$)"),
        QRegularExpression::CaseInsensitiveOption
    );
    name.remove(noiseRegex);

    // 去除季集编号 S01E01 等
    static const QRegularExpression seRegex(QStringLiteral(R"([sS]\d{1,2}[eE]\d{1,3}|[eE][pP]\d{1,3}|第\d{1,3}[集话期])"));
    name.remove(seRegex);

    // 将点、下划线、加号替换为空格
    name.replace(QLatin1Char('.'), QLatin1Char(' '));
    name.replace(QLatin1Char('_'), QLatin1Char(' '));
    name.replace(QLatin1Char('+'), QLatin1Char(' '));

    // 清洗多余空格和首尾符号
    name = name.trimmed();
    static const QRegularExpression trailingSymbols(QStringLiteral(R"([\s\-–—]+$)"));
    name.remove(trailingSymbols);

    return name.isEmpty() ? rawName : name;
}

void MediaScanner::startScan()
{
    {
        QMutexLocker locker(&m_mutex);
        if (m_isScanning) return;
        m_isScanning = true;
    }
    m_stopRequested.store(false);
    emit scanStarted();

    m_scanFuture = QtConcurrent::run([this]() {
        this->runScanInternal();
    });
}

void MediaScanner::stopScan()
{
    m_stopRequested.store(true);
}

bool MediaScanner::isScanning() const
{
    QMutexLocker locker(&m_mutex);
    return m_isScanning;
}

void MediaScanner::runScanInternal()
{
    QStringList pathsToScan;
    {
        QMutexLocker locker(&m_mutex);
        pathsToScan = m_scanPaths;
    }

    QList<MediaItem> scannedItems;
    int totalFiles = 0;
    QElapsedTimer timer;
    timer.start();

    for (const QString &pathStr : pathsToScan) {
        if (m_stopRequested.load()) break;
        QDir dir(pathStr);
        if (!dir.exists()) continue;
        processDirectory(dir, scannedItems, totalFiles, 0, timer);
    }

    const bool cancelled = m_stopRequested.load();
    {
        QMutexLocker locker(&m_mutex);
        m_isScanning = false;
    }

    qInfo() << "[MediaScanner] 媒体扫描结束，cancelled=" << cancelled
            << "文件:" << totalFiles << "剧目:" << scannedItems.size()
            << "耗时ms:" << timer.elapsed();
    if (cancelled)
        emit scanCancelled();
    else
        emit scanFinished(scannedItems);
}

void MediaScanner::processDirectory(const QDir &dir, QList<MediaItem> &items, int &fileCount,
                                    int depth, const QElapsedTimer &timer)
{
    if (m_stopRequested.load()) return;
    if (depth > m_maxDepth || fileCount >= m_maxFiles
            || timer.elapsed() > m_maxDurationMs) {
        qWarning() << "[MediaScanner] 达到扫描保护上限，停止:" << dir.absolutePath()
                   << "depth=" << depth << "files=" << fileCount
                   << "elapsed=" << timer.elapsed();
        m_stopRequested.store(true);
        return;
    }

    // 递归深度防护，忽略隐藏目录、临时目录与虚拟文件系统
    const QString dirName = dir.dirName();
    const QString absPath = dir.absolutePath();
    if (dirName.startsWith(QLatin1Char('.'))
            || dirName == QStringLiteral("tmp")
            || dirName == QStringLiteral("lost+found")
            || absPath.startsWith(QStringLiteral("/proc"))
            || absPath.startsWith(QStringLiteral("/sys"))
            || absPath.startsWith(QStringLiteral("/dev"))
            || (absPath.startsWith(QStringLiteral("/run"))
                && !absPath.startsWith(QStringLiteral("/run/media")))) {
        return;
    }

    // 扫描当前目录中的视频
    QFileInfoList fileList = dir.entryInfoList(QDir::Files | QDir::NoSymLinks, QDir::Name);
    for (const QFileInfo &finfo : fileList) {
        if (m_stopRequested.load()) return;
        if (fileCount >= m_maxFiles || timer.elapsed() > m_maxDurationMs) {
            m_stopRequested.store(true);
            return;
        }
        if (isVideoFile(finfo.absoluteFilePath())) {
            fileCount++;
            if (fileCount == 1 || fileCount % 20 == 0)
                emit scanProgress(fileCount, finfo.absoluteFilePath());
            processFile(finfo, items);
        }
    }

    // 递归子目录
    QFileInfoList subDirs = dir.entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot | QDir::NoSymLinks, QDir::Name);
    for (const QFileInfo &sinfo : subDirs) {
        if (m_stopRequested.load()) return;
        processDirectory(QDir(sinfo.absoluteFilePath()), items, fileCount, depth + 1, timer);
    }
}

void MediaScanner::processFile(const QFileInfo &info, QList<MediaItem> &items)
{
    QString fileName = info.fileName();
    int season = 1;
    int episode = 1;
    bool isTv = parseEpisodeInfo(fileName, &season, &episode);

    QString year;
    QString showTitle = cleanMediaTitle(info.dir().dirName(), &year);
    if (showTitle.isEmpty() || showTitle == QStringLiteral("Videos") || showTitle == QStringLiteral("Movies") || showTitle.length() < 2) {
        showTitle = cleanMediaTitle(fileName, &year);
    }

    // 查找该剧目是否已存在
    MediaItem *targetItem = nullptr;
    for (auto &item : items) {
        if (item.title.compare(showTitle, Qt::CaseInsensitive) == 0) {
            targetItem = &item;
            break;
        }
    }

    MediaEpisode ep;
    ep.title = isTv ? QStringLiteral("第 %1 集").arg(episode) : showTitle;
    ep.season = season;
    ep.episode = episode;
    ep.filePath = info.absoluteFilePath();
    ep.fileSize = info.size();

    // 检查本地同级目录下是否有剧照或封面
    QString baseName = info.completeBaseName();
    QDir parentDir = info.dir();
    QString localStill;
    QStringList candidateStills = {
        baseName + QStringLiteral("-thumb.jpg"),
        baseName + QStringLiteral("-thumb.png"),
        baseName + QStringLiteral(".jpg"),
        baseName + QStringLiteral(".png")
    };
    for (const QString &c : candidateStills) {
        if (parentDir.exists(c)) {
            localStill = parentDir.absoluteFilePath(c);
            break;
        }
    }
    ep.localStillPath = localStill;

    if (!targetItem) {
        MediaItem newItem;
        QByteArray hashKey = QCryptographicHash::hash(showTitle.toUtf8(), QCryptographicHash::Md5).toHex();
        newItem.id = QStringLiteral("m_") + QString::fromLatin1(hashKey.left(8));
        newItem.title = showTitle;
        newItem.originalTitle = showTitle;
        newItem.year = year;
        newItem.type = isTv ? QStringLiteral("tv") : QStringLiteral("movie");
        newItem.filePath = info.absoluteFilePath();
        // 没有真实探测结果时保持未知，不再按文件名猜测画质/音轨。
        newItem.durationSec = 0;
        newItem.resolution.clear();
        newItem.audio.clear();
        newItem.episodes.append(ep);

        // 检查本地封面 poster.jpg / fanart.jpg
        QStringList candidatePosters = {
            QStringLiteral("poster.jpg"), QStringLiteral("poster.png"),
            QStringLiteral("cover.jpg"), QStringLiteral("folder.jpg"),
            baseName + QStringLiteral(".jpg")
        };
        for (const QString &cp : candidatePosters) {
            if (parentDir.exists(cp)) {
                newItem.poster = parentDir.absoluteFilePath(cp);
                break;
            }
        }
        QStringList candidateBackdrops = {
            QStringLiteral("fanart.jpg"), QStringLiteral("fanart.png"),
            QStringLiteral("backdrop.jpg"), QStringLiteral("background.jpg")
        };
        for (const QString &cb : candidateBackdrops) {
            if (parentDir.exists(cb)) {
                newItem.backdrop = parentDir.absoluteFilePath(cb);
                break;
            }
        }

        items.append(newItem);
    } else {
        targetItem->episodes.append(ep);
        if (isTv) {
            targetItem->type = QStringLiteral("tv");
        }
    }
}
