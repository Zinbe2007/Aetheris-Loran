#include "thumbnail_generator.h"
#include <QStandardPaths>
#include <QDir>
#include <QFileInfo>
#include <QProcess>
#include <QCryptographicHash>
#include <QPainter>
#include <QLinearGradient>
#include <QFont>
#include <QtConcurrent/QtConcurrent>
#include <QDebug>

ThumbnailGenerator::ThumbnailGenerator(QObject *parent)
    : QObject(parent)
{
    m_cacheDir = QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + QStringLiteral("/aetheris/thumbnails");
    QDir().mkpath(m_cacheDir);

    m_ffmpegthumbnailerPath = QStandardPaths::findExecutable(QStringLiteral("ffmpegthumbnailer"));
    m_ffmpegPath = QStandardPaths::findExecutable(QStringLiteral("ffmpeg"));

    qInfo() << "[ThumbnailGenerator] 初始化完成，截取工具状态: ffmpegthumbnailer="
            << (!m_ffmpegthumbnailerPath.isEmpty()) << "ffmpeg=" << (!m_ffmpegPath.isEmpty());
}

ThumbnailGenerator::~ThumbnailGenerator()
{
    m_stopRequested.store(true);
    {
        QMutexLocker locker(&m_mutex);
        m_taskQueue.clear();
        m_inFlight.clear();
    }
    // worker 捕获 this；析构必须等待它结束，避免访问已析构对象。
    if (m_workerFuture.isRunning())
        m_workerFuture.waitForFinished();
}

bool ThumbnailGenerator::hasThumbnailer() const
{
    return (!m_ffmpegthumbnailerPath.isEmpty() || !m_ffmpegPath.isEmpty());
}

QString ThumbnailGenerator::getThumbnail(const QString &videoPath, const QString &showTitle, const QString &episodeTitle, int timeOffsetSec)
{
    QByteArray hash = QCryptographicHash::hash((videoPath + showTitle + episodeTitle).toUtf8(), QCryptographicHash::Md5).toHex();
    QString outputPath = m_cacheDir + QStringLiteral("/") + QString::fromLatin1(hash) + QStringLiteral(".jpg");

    if (QFile::exists(outputPath)) {
        return outputPath;
    }

    // 未命中缓存：入队后台生成，立即返回空字符串；GUI 线程不做图片解码/编码。
    QMutexLocker locker(&m_mutex);
    if (m_inFlight.contains(outputPath))
        return QString();
    if (m_taskQueue.size() >= 256) {
        qWarning() << "[ThumbnailGenerator] 队列已满，跳过:" << outputPath;
        return QString();
    }

    ThumbnailTask task;
    task.videoPath = videoPath;
    task.showTitle = showTitle;
    task.episodeTitle = episodeTitle;
    task.timeOffsetSec = timeOffsetSec;
    task.outputKey = outputPath;
    m_inFlight.insert(outputPath);
    m_taskQueue.enqueue(task);
    if (!m_isWorkerRunning) {
        m_isWorkerRunning = true;
        m_stopRequested.store(false);
        m_workerFuture = QtConcurrent::run([this]() { this->processQueue(); });
    }
    return QString();
}

void ThumbnailGenerator::generateForEpisodes(const MediaItem &item)
{
    for (const auto &ep : item.episodes) {
        getThumbnail(ep.filePath, item.title, ep.title, ep.episode * 60 + 120);
    }
}

void ThumbnailGenerator::processQueue()
{
    while (!m_stopRequested.load()) {
        ThumbnailTask task;
        {
            QMutexLocker locker(&m_mutex);
            if (m_taskQueue.isEmpty()) {
                m_isWorkerRunning = false;
                break;
            }
            task = m_taskQueue.dequeue();
        }

        bool ok = false;
        if (!m_stopRequested.load() && QFile::exists(task.videoPath) && hasThumbnailer()) {
            ok = executeThumbnailer(task.videoPath, task.outputKey, task.timeOffsetSec);
        }

        if (!ok && !m_stopRequested.load()) {
            generateFallbackImage(task.outputKey, task.showTitle, task.episodeTitle);
        }

        {
            QMutexLocker locker(&m_mutex);
            m_inFlight.remove(task.outputKey);
        }
        if (!m_stopRequested.load())
            emit thumbnailReady(task.videoPath, task.outputKey);
    }
}

bool ThumbnailGenerator::executeThumbnailer(const QString &videoPath, const QString &outputPath, int timeOffsetSec)
{
    if (!m_ffmpegthumbnailerPath.isEmpty()) {
        // ffmpegthumbnailer -i <input> -o <output> -s 640 -t 15% -q 8
        QStringList args;
        args << QStringLiteral("-i") << videoPath
             << QStringLiteral("-o") << outputPath
             << QStringLiteral("-s") << QStringLiteral("640")
             << QStringLiteral("-q") << QStringLiteral("8");

        QProcess proc;
        proc.start(m_ffmpegthumbnailerPath, args);
        if (proc.waitForFinished(3000) && proc.exitCode() == 0 && QFile::exists(outputPath)) {
            return true;
        }
    }

    if (!m_ffmpegPath.isEmpty()) {
        // ffmpeg -ss 00:02:00 -i <input> -vframes 1 -q:v 2 <output> -y
        QString timeStr = QStringLiteral("%1:%2:%3")
                              .arg(timeOffsetSec / 3600, 2, 10, QLatin1Char('0'))
                              .arg((timeOffsetSec % 3600) / 60, 2, 10, QLatin1Char('0'))
                              .arg(timeOffsetSec % 60, 2, 10, QLatin1Char('0'));
        QStringList args;
        args << QStringLiteral("-ss") << timeStr
             << QStringLiteral("-i") << videoPath
             << QStringLiteral("-vframes") << QStringLiteral("1")
             << QStringLiteral("-q:v") << QStringLiteral("3")
             << QStringLiteral("-y") << outputPath;

        QProcess proc;
        proc.start(m_ffmpegPath, args);
        if (proc.waitForFinished(4000) && proc.exitCode() == 0 && QFile::exists(outputPath)) {
            return true;
        }
    }

    return false;
}

void ThumbnailGenerator::generateFallbackImage(const QString &outputPath, const QString &showTitle, const QString &episodeTitle)
{
    // 生成与 Aetheris 观澜 Shell 风格统一的高清 16:9 质感切片预览图 (640x360)
    QImage img(640, 360, QImage::Format_ARGB32);
    img.fill(QColor(16, 20, 28));

    QPainter painter(&img);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setRenderHint(QPainter::TextAntialiasing);

    // 渐变背景光晕
    QLinearGradient bgGrad(0, 0, 640, 360);
    bgGrad.setColorAt(0.0, QColor(24, 32, 47));
    bgGrad.setColorAt(0.5, QColor(15, 23, 42));
    bgGrad.setColorAt(1.0, QColor(8, 10, 15));
    painter.fillRect(img.rect(), bgGrad);

    // 绘制装饰性影视网格与光影
    painter.setPen(QColor(56, 189, 248, 40));
    painter.drawRoundedRect(16, 16, 608, 328, 8, 8);

    // 播放光标装饰徽标
    painter.setPen(Qt::NoPen);
    painter.setBrush(QColor(56, 189, 248, 180));
    painter.drawEllipse(QPoint(320, 140), 32, 32);

    painter.setBrush(QColor(255, 255, 255));
    QPolygon triangle;
    triangle << QPoint(315, 126) << QPoint(332, 140) << QPoint(315, 154);
    painter.drawPolygon(triangle);

    // 剧目名字与分集文字
    painter.setPen(QColor(255, 255, 255));
    QFont titleFont(QStringLiteral("MiSans"), 18, QFont::Bold);
    painter.setFont(titleFont);
    QRect titleRect(30, 210, 580, 40);
    painter.drawText(titleRect, Qt::AlignCenter, showTitle.isEmpty() ? QStringLiteral("影视剧目切片") : showTitle);

    if (!episodeTitle.isEmpty()) {
        painter.setPen(QColor(148, 163, 184));
        QFont epFont(QStringLiteral("MiSans"), 14, QFont::Normal);
        painter.setFont(epFont);
        QRect epRect(30, 255, 580, 30);
        painter.drawText(epRect, Qt::AlignCenter, episodeTitle);
    }

    // 底部胶囊标签
    painter.setBrush(QColor(30, 41, 59, 220));
    painter.setPen(QColor(56, 189, 248, 120));
    painter.drawRoundedRect(250, 300, 140, 26, 13, 13);
    painter.setPen(QColor(56, 189, 248));
    QFont badgeFont(QStringLiteral("MiSans"), 11, QFont::DemiBold);
    painter.setFont(badgeFont);
    painter.drawText(QRect(250, 300, 140, 26), Qt::AlignCenter, QStringLiteral("Aetheris 切片"));

    painter.end();
    img.save(outputPath, "JPG", 85);
}

