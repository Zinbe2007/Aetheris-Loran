#include "system_apps_bridge.h"
#include "media/media_engine.h"
#include <QDebug>
#include <QDateTime>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QClipboard>
#include <QGuiApplication>
#include <QNetworkInterface>
#include <QTimer>
#include <QFile>
#include <QDir>
#include <QUrlQuery>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QFileInfo>
#include <QMimeDatabase>
#include <QStringConverter>
#include <QImageReader>
#include <QUrl>
#include <QtDBus/QDBusMessage>
#include <functional>
#include <unistd.h>

// =============================================================================
// Aetheris 观澜 · Loran - 系统软件底层桥接服务实现 (SystemAppsBridge)
// =============================================================================

SystemAppsBridge::SystemAppsBridge(QObject *parent)
    : QObject(parent)
{
    registerDbusService();
}

SystemAppsBridge::~SystemAppsBridge()
{
    if (m_dbusRegistered) {
        QDBusConnection::sessionBus().unregisterObject(QStringLiteral("/org/aetheris/Loran/Shell"));
        QDBusConnection::sessionBus().unregisterService(QStringLiteral("org.aetheris.Loran.Shell"));
    }
}

void SystemAppsBridge::registerDbusService()
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        qDebug() << "[SystemAppsBridge] D-Bus 会话总线未连接，跳过 D-Bus 服务注册。";
        return;
    }

    const QString serviceName = QStringLiteral("org.aetheris.Loran.Shell");
    const QString objectPath = QStringLiteral("/org/aetheris/Loran/Shell");

    if (bus.registerService(serviceName)) {
        if (bus.registerObject(objectPath, this, QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllSignals)) {
            m_dbusRegistered = true;
            qInfo() << "[SystemAppsBridge] 成功注册 Shell D-Bus 远程接口: service=" << serviceName << "path=" << objectPath;
        } else {
            qWarning() << "[SystemAppsBridge] 无法挂载 D-Bus 对象路径:" << objectPath << bus.lastError().message();
        }
    } else {
        qDebug() << "[SystemAppsBridge] D-Bus 服务名已被占用或注册受限 (可能为多开或测试环境):" << bus.lastError().message();
    }
}

// -----------------------------------------------------------------------------
// 1. 文件接口实现
// -----------------------------------------------------------------------------

QVariantList SystemAppsBridge::storageDevices() const
{
    return const_cast<SystemAppsBridge*>(this)->getStorageDevices();
}

QVariantList SystemAppsBridge::getStorageDevices()
{
    QVariantList list;
    QList<QStorageInfo> volumes = QStorageInfo::mountedVolumes();

    for (const QStorageInfo &storage : volumes) {
        if (!storage.isValid() || !storage.isReady()) continue;
        if (storage.bytesTotal() <= 0) continue;

        // 过滤系统虚拟挂载伪文件系统 (如 tmpfs, devtmpfs, proc, sysfs, snap squashfs)
        QString fstype = QString::fromLatin1(storage.fileSystemType()).toLower();
        if (fstype == "squashfs" || fstype == "tmpfs" || fstype == "devtmpfs" || fstype == "overlay") {
            continue;
        }

        QString rootPath = storage.rootPath();
        if (rootPath.startsWith(QStringLiteral("/boot")) || rootPath.startsWith(QStringLiteral("/var/lib/docker"))) {
            continue;
        }

        bool isRemovable = rootPath.startsWith(QStringLiteral("/media")) ||
                           rootPath.startsWith(QStringLiteral("/run/media")) ||
                           rootPath.startsWith(QStringLiteral("/mnt"));

        QString displayName = storage.displayName();
        if (displayName.isEmpty() || displayName == "/") {
            displayName = isRemovable ? QStringLiteral("外接移动盘") : QStringLiteral("系统主存储");
        }

        qint64 total = storage.bytesTotal();
        qint64 free = storage.bytesAvailable();
        qint64 used = total - free;
        int usagePercent = (total > 0) ? static_cast<int>((used * 100.0) / total) : 0;

        QVariantMap dev;
        dev[QStringLiteral("name")] = displayName;
        dev[QStringLiteral("rootPath")] = rootPath;
        dev[QStringLiteral("mountpoint")] = rootPath;
        dev[QStringLiteral("devicePath")] = QString::fromLocal8Bit(storage.device());
        dev[QStringLiteral("fileSystemType")] = fstype;
        dev[QStringLiteral("bytesTotal")] = total;
        dev[QStringLiteral("bytesFree")] = free;
        dev[QStringLiteral("bytesUsed")] = used;
        dev[QStringLiteral("totalString")] = formatFileSize(total);
        dev[QStringLiteral("freeString")] = formatFileSize(free);
        dev[QStringLiteral("usagePercent")] = usagePercent;
        dev[QStringLiteral("isRemovable")] = isRemovable;
        dev[QStringLiteral("isReadOnly")] = storage.isReadOnly();

        list.append(dev);
    }

    // 没有真实挂载点时返回空列表；UI 必须显示空状态，不能伪造容量。
    return list;
}

namespace {

QString activeProfileHome()
{
    const QString profileHome = qEnvironmentVariable("AETHERIS_PROFILE_HOME").trimmed();
    return profileHome.isEmpty() ? QDir::homePath() : profileHome;
}

bool pathWithin(const QString &path, const QString &root)
{
    if (path.isEmpty() || root.isEmpty())
        return false;
    const QFileInfo rootInfo(root);
    const QFileInfo targetInfo(path);
    QString canonicalRoot = rootInfo.canonicalFilePath();
    if (canonicalRoot.isEmpty())
        canonicalRoot = QDir::cleanPath(rootInfo.absoluteFilePath());
    QString canonicalTarget = targetInfo.canonicalFilePath();
    if (canonicalTarget.isEmpty()) {
        // 新文件/尚不存在的路径：用父目录的真实路径判断。
        canonicalTarget = QDir::cleanPath(targetInfo.absoluteFilePath());
        const QFileInfo parentInfo(targetInfo.absolutePath());
        const QString canonicalParent = parentInfo.canonicalFilePath();
        if (!canonicalParent.isEmpty())
            canonicalTarget = canonicalParent + QLatin1Char('/') + targetInfo.fileName();
    }
    return canonicalTarget == canonicalRoot
        || canonicalTarget.startsWith(canonicalRoot + QLatin1Char('/'));
}

bool pathAllowedForActiveIdentity(const QString &path)
{
    if (path.isEmpty())
        return false;
    const QString cleaned = QDir::cleanPath(QFileInfo(path).absoluteFilePath());
    // 系统主存储根目录 "/" 及普通系统路径允许只读浏览，保护敏感私有目录。
    if (cleaned == QStringLiteral("/"))
        return true;
    const QString home = activeProfileHome();
    const QString media = QStringLiteral("/var/lib/aetheris/media");
    const QStringList roots = {
        home,
        media,
        QStringLiteral("/run/media"),
        QStringLiteral("/media"),
        QStringLiteral("/mnt"),
        QStringLiteral("/usr"),
        QStringLiteral("/opt"),
        QStringLiteral("/var"),
        QStringLiteral("/tmp"),
        QStringLiteral("/home"),
        QStringLiteral("/etc")
    };
    for (const QString &root : roots) {
        if (pathWithin(path, root))
            return true;
    }
    return false;
}

bool isPseudoFilesystemDir(const QString &absPath)
{
    const QString cleaned = QDir::cleanPath(absPath);
    return cleaned == QStringLiteral("/proc")
        || cleaned == QStringLiteral("/sys")
        || cleaned == QStringLiteral("/dev")
        || cleaned == QStringLiteral("/run")
        || cleaned == QStringLiteral("/lost+found")
        || cleaned.startsWith(QStringLiteral("/proc/"))
        || cleaned.startsWith(QStringLiteral("/sys/"))
        || cleaned.startsWith(QStringLiteral("/dev/"));
}

// 分类过滤时探测目录是否包含目标类型文件（带深度与目录数上限，跳过虚拟文件系统/隐藏目录/符号链接，避免在 / 下卡顿）。
bool directoryContainsCategory(const QString &dirPath,
                               const QString &category,
                               const std::function<QString(const QFileInfo &)> &categorize,
                               int remainingDepth,
                               int &remainingDirs)
{
    if (remainingDepth < 0 || remainingDirs <= 0)
        return false;
    if (isPseudoFilesystemDir(dirPath))
        return false;
    if (!pathAllowedForActiveIdentity(dirPath))
        return false;

    --remainingDirs;
    QDir dir(dirPath);
    if (!dir.isReadable())
        return false;

    const QFileInfoList files = dir.entryInfoList(QDir::Files | QDir::NoSymLinks);
    for (const QFileInfo &fi : files) {
        if (categorize(fi) == category)
            return true;
    }

    if (remainingDepth == 0)
        return false;

    const QFileInfoList subDirs = dir.entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot | QDir::NoSymLinks);
    for (const QFileInfo &sub : subDirs) {
        const QString name = sub.fileName();
        if (name.startsWith(QLatin1Char('.')))
            continue;
        if (directoryContainsCategory(sub.absoluteFilePath(), category, categorize,
                                      remainingDepth - 1, remainingDirs)) {
            return true;
        }
        if (remainingDirs <= 0)
            return false;
    }
    return false;
}

} // namespace

QVariantList SystemAppsBridge::scanDirectory(const QString &dirPath, const QString &category)
{
    QVariantList results;
    QString targetPath = dirPath;
    if (targetPath.isEmpty()) {
        targetPath = activeProfileHome();
    }
    if (!pathAllowedForActiveIdentity(targetPath)) {
        qWarning() << "[SystemAppsBridge] 拒绝扫描当前身份无权访问的目录:" << targetPath;
        return results;
    }

    QDir dir(targetPath);
    if (!dir.exists()) {
        qWarning() << "[SystemAppsBridge] 扫描目录不存在:" << targetPath;
        return results;
    }

    const bool filtering = !category.isEmpty() && category != QStringLiteral("all");
    const auto categorize = [this](const QFileInfo &fi) { return categorizeFile(fi); };

    QFileInfoList entries = dir.entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot, QDir::DirsFirst | QDir::Name);

    for (const QFileInfo &info : entries) {
        QString fileCat = categorizeFile(info);

        // 分类过滤：仅保留匹配扩展名的文件，以及在有限深度内确实包含目标类型文件的目录。
        if (filtering) {
            if (info.isDir()) {
                int budget = 160;
                if (!directoryContainsCategory(info.absoluteFilePath(), category, categorize, 4, budget)) {
                    continue;
                }
            } else if (fileCat != category) {
                continue;
            }
        }

        QVariantMap item;
        item[QStringLiteral("name")] = info.fileName();
        item[QStringLiteral("filePath")] = info.absoluteFilePath();
        item[QStringLiteral("isDir")] = info.isDir();
        item[QStringLiteral("size")] = info.size();
        item[QStringLiteral("sizeString")] = info.isDir() ? QStringLiteral("文件夹") : formatFileSize(info.size());
        item[QStringLiteral("lastModified")] = info.lastModified().toString(QStringLiteral("yyyy-MM-dd hh:mm"));
        item[QStringLiteral("category")] = fileCat;
        item[QStringLiteral("suffix")] = info.suffix().toLower();

        results.append(item);
    }

    return results;
}

QVariantList SystemAppsBridge::getQuickAccessBookmarks()
{
    QVariantList list;

    auto appendLocation = [&list](const QString &name,
                                  QStandardPaths::StandardLocation location,
                                  const QString &glyph) {
        const QString path = QStandardPaths::writableLocation(location);
        if (path.isEmpty()) return;
        const QFileInfo info(path);
        if (!info.exists() || !info.isDir()) return;

        QVariantMap item;
        item[QStringLiteral("name")] = name;
        item[QStringLiteral("path")] = path;
        item[QStringLiteral("glyph")] = glyph;
        list.append(item);
    };

    QVariantMap home;
    home[QStringLiteral("name")] = QStringLiteral("个人主目录");
    home[QStringLiteral("path")] = activeProfileHome();
    home[QStringLiteral("glyph")] = QStringLiteral("home");
    list.append(home);

    // 使用 XDG 标准目录，自动适配中文 / 英文桌面环境的本地化目录名
    const QString profileHome = activeProfileHome();
    const QList<QPair<QString, QString>> personalDirs = {
        {QStringLiteral("影视与视频"), profileHome + QStringLiteral("/Videos")},
        {QStringLiteral("下载内容"), profileHome + QStringLiteral("/Downloads")},
        {QStringLiteral("照片与相册"), profileHome + QStringLiteral("/Pictures")},
        {QStringLiteral("音乐与音频"), profileHome + QStringLiteral("/Music")},
        {QStringLiteral("文档资料"), profileHome + QStringLiteral("/Documents")}
    };
    for (const auto &entry : personalDirs) {
        const QFileInfo info(entry.second);
        if (!info.exists() || !info.isDir())
            continue;
        QVariantMap item;
        item[QStringLiteral("name")] = entry.first;
        item[QStringLiteral("path")] = entry.second;
        item[QStringLiteral("glyph")] = QStringLiteral("folder");
        list.append(item);
    }

    return list;
}

QString SystemAppsBridge::homePath() const
{
    return activeProfileHome();
}

bool SystemAppsBridge::directoryExists(const QString &path) const
{
    if (path.isEmpty() || !pathAllowedForActiveIdentity(path)) return false;
    const QFileInfo info(path);
    return info.exists() && info.isDir();
}

bool SystemAppsBridge::directoryReadable(const QString &path) const
{
    if (path.isEmpty() || !pathAllowedForActiveIdentity(path)) return false;
    const QFileInfo info(path);
    return info.exists() && info.isDir() && info.isReadable();
}

QString SystemAppsBridge::categorizeFile(const QFileInfo &info) const
{
    if (info.isDir()) return QStringLiteral("directory");

    QString ext = info.suffix().toLower();
    if (ext == "mp4" || ext == "mkv" || ext == "avi" || ext == "mov" || ext == "wmv" || ext == "flv" || ext == "webm" || ext == "iso" || ext == "m4v" || ext == "ts") {
        return QStringLiteral("video");
    }
    if (ext == "mp3" || ext == "flac" || ext == "wav" || ext == "aac" || ext == "ogg" || ext == "m4a"
        || ext == "opus" || ext == "ape" || ext == "wma" || ext == "alac" || ext == "aiff" || ext == "dsf") {
        return QStringLiteral("audio");
    }
    if (ext == "jpg" || ext == "jpeg" || ext == "png" || ext == "webp" || ext == "gif"
        || ext == "bmp" || ext == "svg" || ext == "avif" || ext == "heic" || ext == "tiff" || ext == "tif") {
        return QStringLiteral("image");
    }
    if (ext == "pdf" || ext == "txt" || ext == "doc" || ext == "docx" || ext == "xls" || ext == "xlsx" || ext == "ppt" || ext == "pptx" || ext == "md") {
        return QStringLiteral("document");
    }
    if (ext == "deb" || ext == "rpm" || ext == "tar" || ext == "gz" || ext == "zip" || ext == "7z" || ext == "flatpakref") {
        return QStringLiteral("package");
    }

    return QStringLiteral("other");
}

bool SystemAppsBridge::openPath(const QString &filePath)
{
    if (filePath.isEmpty() || !pathAllowedForActiveIdentity(filePath)) return false;
    qInfo() << "[SystemAppsBridge] 调度外部关联程序打开:" << filePath;
    return QProcess::startDetached(QStringLiteral("xdg-open"), QStringList() << filePath);
}

QVariantMap SystemAppsBridge::readTextFile(const QString &filePath, int maxBytes)
{
    QVariantMap result;
    result[QStringLiteral("path")] = filePath;
    result[QStringLiteral("ok")] = false;
    result[QStringLiteral("isText")] = false;
    result[QStringLiteral("text")] = QString();
    result[QStringLiteral("error")] = QString();
    result[QStringLiteral("truncated")] = false;
    result[QStringLiteral("size")] = qint64(0);
    result[QStringLiteral("mimeType")] = QString();

    if (filePath.isEmpty() || !pathAllowedForActiveIdentity(filePath)) {
        result[QStringLiteral("error")] = QStringLiteral("当前身份无权访问该路径。");
        return result;
    }

    const QFileInfo info(filePath);
    if (!info.exists() || !info.isFile()) {
        result[QStringLiteral("error")] = QStringLiteral("文件不存在或不是普通文件。");
        return result;
    }

    if (maxBytes <= 0)
        maxBytes = 262144;

    const qint64 size = info.size();
    result[QStringLiteral("size")] = size;

    QMimeDatabase mimeDb;
    const QMimeType mime = mimeDb.mimeTypeForFile(filePath, QMimeDatabase::MatchContent);
    const QString mimeName = mime.name();
    // 无读权限时 MatchContent 可能退化为 octet-stream；常见文本扩展名仍应
    // 进入内置预览并给出“不可读”提示，而不是误走 xdg-open。
    const QString suffix = info.suffix().toLower();
    const bool textExtension = QStringList{
        QStringLiteral("txt"), QStringLiteral("md"), QStringLiteral("log"),
        QStringLiteral("csv"), QStringLiteral("json"), QStringLiteral("xml"),
        QStringLiteral("yaml"), QStringLiteral("yml"), QStringLiteral("ini"),
        QStringLiteral("conf"), QStringLiteral("cfg"), QStringLiteral("sh"),
        QStringLiteral("js"), QStringLiteral("css"), QStringLiteral("html"),
        QStringLiteral("htm")
    }.contains(suffix);
    const bool textMime = size == 0
            || textExtension
            || mime.name().startsWith(QStringLiteral("text/"))
            || mime.inherits(QStringLiteral("text/plain"))
            || mimeName == QStringLiteral("application/json")
            || mimeName == QStringLiteral("application/xml")
            || mimeName == QStringLiteral("application/x-yaml");
    result[QStringLiteral("mimeType")] = mimeName;
    result[QStringLiteral("isText")] = textMime;

    if (!textMime) {
        result[QStringLiteral("error")] = QStringLiteral("不是可预览的文本文件。");
        return result;
    }

    if (!info.isReadable()) {
        result[QStringLiteral("error")] = QStringLiteral("文件不可读（权限不足）。");
        return result;
    }

    QFile file(filePath);
    if (!file.open(QIODevice::ReadOnly)) {
        result[QStringLiteral("error")] = QStringLiteral("无法读取文件：")
                + file.errorString();
        return result;
    }

    const bool truncated = size > maxBytes;
    QByteArray data = file.read(maxBytes);
    file.close();
    result[QStringLiteral("truncated")] = truncated;

    if (data.contains('\0')) {
        result[QStringLiteral("error")] = QStringLiteral("文件包含二进制内容，无法作为文本预览。");
        return result;
    }

    QStringDecoder decoder(QStringDecoder::Utf8);
    QString text = decoder.decode(data);
    bool decodeError = decoder.hasError();

    // 截断可能刚好切在多字节 UTF-8 字符中间；最多回退 3 字节再解码。
    if (decodeError && truncated) {
        for (int cut = 1; cut <= 3 && cut < data.size(); ++cut) {
            const QByteArray prefix = data.left(data.size() - cut);
            QStringDecoder retry(QStringDecoder::Utf8);
            const QString retryText = retry.decode(prefix);
            if (!retry.hasError()) {
                data = prefix;
                text = retryText;
                decodeError = false;
                break;
            }
        }
    }

    if (decodeError) {
        result[QStringLiteral("error")] = QStringLiteral("文件不是有效的 UTF-8 文本。");
        return result;
    }

    if (text.startsWith(QChar(0xFEFF)))
        text.remove(0, 1);

    result[QStringLiteral("ok")] = true;
    result[QStringLiteral("text")] = text;
    result[QStringLiteral("error")] = QString();
    return result;
}

QVariantMap SystemAppsBridge::inspectImageFile(const QString &filePath) const
{
    QVariantMap info;
    info[QStringLiteral("ok")] = false;
    info[QStringLiteral("path")] = filePath;
    info[QStringLiteral("fileUrl")] = QString();
    info[QStringLiteral("name")] = QString();
    info[QStringLiteral("dirPath")] = QString();
    info[QStringLiteral("width")] = 0;
    info[QStringLiteral("height")] = 0;
    info[QStringLiteral("format")] = QString();
    info[QStringLiteral("fileSize")] = qint64(0);
    info[QStringLiteral("sizeString")] = QString();
    info[QStringLiteral("modifiedText")] = QString();
    info[QStringLiteral("animated")] = false;
    info[QStringLiteral("error")] = QString();

    QString localPath = filePath;
    if (localPath.startsWith(QStringLiteral("file://")))
        localPath = QUrl(localPath).toLocalFile();

    if (localPath.isEmpty() || !pathAllowedForActiveIdentity(localPath)) {
        info[QStringLiteral("error")] = QStringLiteral("当前身份无权访问该图片。");
        return info;
    }

    const QFileInfo fi(localPath);
    if (!fi.exists() || !fi.isFile()) {
        info[QStringLiteral("error")] = QStringLiteral("图片文件不存在。");
        return info;
    }
    if (!fi.isReadable()) {
        info[QStringLiteral("error")] = QStringLiteral("无法读取图片（权限不足）。");
        return info;
    }

    info[QStringLiteral("path")] = fi.absoluteFilePath();
    info[QStringLiteral("fileUrl")] = QUrl::fromLocalFile(fi.absoluteFilePath()).toString();
    info[QStringLiteral("name")] = fi.fileName();
    info[QStringLiteral("dirPath")] = fi.absolutePath();
    info[QStringLiteral("fileSize")] = fi.size();
    info[QStringLiteral("sizeString")] = formatFileSize(fi.size());
    info[QStringLiteral("modifiedText")] = fi.lastModified().toString(QStringLiteral("yyyy-MM-dd hh:mm"));

    QImageReader reader(fi.absoluteFilePath());
    reader.setAutoTransform(true);
    if (!reader.canRead()) {
        info[QStringLiteral("error")] = QStringLiteral("不支持的图片格式或文件已损坏。");
        return info;
    }

    const QSize sz = reader.size();
    const QString fmt = QString::fromLatin1(reader.format()).toUpper();
    info[QStringLiteral("width")] = sz.isValid() ? sz.width() : 0;
    info[QStringLiteral("height")] = sz.isValid() ? sz.height() : 0;
    info[QStringLiteral("format")] = fmt.isEmpty() ? fi.suffix().toUpper() : fmt;
    info[QStringLiteral("animated")] = reader.supportsAnimation() && reader.imageCount() > 1;
    info[QStringLiteral("ok")] = true;
    return info;
}

QVariantList SystemAppsBridge::listSiblingImages(const QString &filePath) const
{
    QVariantList result;
    QString localPath = filePath;
    if (localPath.startsWith(QStringLiteral("file://")))
        localPath = QUrl(localPath).toLocalFile();

    if (localPath.isEmpty() || !pathAllowedForActiveIdentity(localPath))
        return result;

    const QFileInfo fi(localPath);
    const QDir dir = fi.absoluteDir();
    if (!dir.exists() || !dir.isReadable())
        return result;

    const QFileInfoList entries = dir.entryInfoList(QDir::Files | QDir::Readable, QDir::Name | QDir::IgnoreCase);
    for (const QFileInfo &entry : entries) {
        if (categorizeFile(entry) != QStringLiteral("image"))
            continue;
        QVariantMap item;
        item[QStringLiteral("name")] = entry.fileName();
        item[QStringLiteral("filePath")] = entry.absoluteFilePath();
        item[QStringLiteral("fileUrl")] = QUrl::fromLocalFile(entry.absoluteFilePath()).toString();
        item[QStringLiteral("fileSize")] = entry.size();
        item[QStringLiteral("sizeString")] = formatFileSize(entry.size());
        item[QStringLiteral("modifiedText")] = entry.lastModified().toString(QStringLiteral("yyyy-MM-dd hh:mm"));
        result.append(item);
    }
    return result;
}

bool SystemAppsBridge::mountDevice(const QString &devicePath)
{
    if (devicePath.isEmpty()) return false;
    qInfo() << "[SystemAppsBridge] 请求挂载存储设备:" << devicePath;
    return QProcess::startDetached(QStringLiteral("udisksctl"), QStringList() << QStringLiteral("mount") << QStringLiteral("-b") << devicePath);
}

bool SystemAppsBridge::unmountDevice(const QString &mountPath)
{
    if (mountPath.isEmpty()) return false;

    QString devicePath;
    if (mountPath.startsWith(QStringLiteral("/dev/"))) {
        devicePath = mountPath;
    } else {
        QStorageInfo storage(mountPath);
        devicePath = QString::fromLocal8Bit(storage.device());
    }
    qInfo() << "[SystemAppsBridge] 请求安全卸载存储设备:" << mountPath << "device=" << devicePath;

    if (!devicePath.isEmpty() && devicePath.startsWith(QStringLiteral("/dev/"))) {
        return QProcess::startDetached(QStringLiteral("udisksctl"),
                                       QStringList() << QStringLiteral("unmount")
                                                     << QStringLiteral("-b")
                                                     << devicePath);
    }

    if (mountPath.startsWith(QStringLiteral("/"))) {
        return QProcess::startDetached(QStringLiteral("udisksctl"),
                                       QStringList() << QStringLiteral("unmount")
                                                     << QStringLiteral("-m")
                                                     << mountPath);
    }

    // 回退到标准 umount（适用于无 udisks 的独立会话环境）
    return QProcess::startDetached(QStringLiteral("umount"), QStringList() << mountPath);
}

QString SystemAppsBridge::formatFileSize(qint64 bytes) const
{
    if (bytes < 1024) return QString::number(bytes) + QStringLiteral(" B");
    double kb = bytes / 1024.0;
    if (kb < 1024) return QString::number(kb, 'f', 1) + QStringLiteral(" KB");
    double mb = kb / 1024.0;
    if (mb < 1024) return QString::number(mb, 'f', 1) + QStringLiteral(" MB");
    double gb = mb / 1024.0;
    return QString::number(gb, 'f', 1) + QStringLiteral(" GB");
}

// -----------------------------------------------------------------------------
// 2. 影视与 MPRIS2 多媒体标准接口实现
// -----------------------------------------------------------------------------

bool SystemAppsBridge::isMprisActive() const
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    QStringList services = bus.interface()->registeredServiceNames().value();
    for (const QString &svc : services) {
        if (svc.startsWith(QStringLiteral("org.mpris.MediaPlayer2."))) {
            return true;
        }
    }
    return false;
}

bool SystemAppsBridge::sendMprisCommand(const QString &command, const QString &playerName)
{
    QString targetPlayer = playerName;
    QDBusConnection bus = QDBusConnection::sessionBus();

    if (targetPlayer.isEmpty()) {
        QStringList services = bus.interface()->registeredServiceNames().value();
        for (const QString &svc : services) {
            if (svc.startsWith(QStringLiteral("org.mpris.MediaPlayer2."))) {
                targetPlayer = svc.mid(23); // 截取播放器标识
                break;
            }
        }
    }

    if (targetPlayer.isEmpty()) {
        qDebug() << "[SystemAppsBridge] 未检测到正在运行的 MPRIS2 播放器服务。";
        return false;
    }

    QString service = QStringLiteral("org.mpris.MediaPlayer2.") + targetPlayer;
    QDBusInterface playerIface(service,
                              QStringLiteral("/org/mpris/MediaPlayer2"),
                              QStringLiteral("org.mpris.MediaPlayer2.Player"),
                              bus);

    if (!playerIface.isValid()) {
        qWarning() << "[SystemAppsBridge] MPRIS2 接口无效:" << playerIface.lastError().message();
        return false;
    }

    qInfo() << "[SystemAppsBridge] 发送 MPRIS2 指令:" << command << "至" << service;
    QDBusReply<void> reply = playerIface.call(command);
    return reply.isValid();
}

QVariantMap SystemAppsBridge::queryMprisMetadata(const QString &playerName)
{
    QVariantMap meta;
    QDBusConnection bus = QDBusConnection::sessionBus();

    QString targetService;
    if (!playerName.isEmpty()) {
        targetService = QStringLiteral("org.mpris.MediaPlayer2.") + playerName;
    } else {
        QStringList services = bus.interface()->registeredServiceNames().value();
        for (const QString &svc : services) {
            if (svc.startsWith(QStringLiteral("org.mpris.MediaPlayer2."))) {
                targetService = svc;
                break;
            }
        }
    }

    if (targetService.isEmpty()) {
        return meta;
    }

    QDBusInterface propIface(targetService,
                             QStringLiteral("/org/mpris/MediaPlayer2"),
                             QStringLiteral("org.freedesktop.DBus.Properties"),
                             bus);

    if (propIface.isValid()) {
        QDBusReply<QVariant> statusReply = propIface.call(QStringLiteral("Get"),
                                                          QStringLiteral("org.mpris.MediaPlayer2.Player"),
                                                          QStringLiteral("PlaybackStatus"));
        if (statusReply.isValid()) {
            meta[QStringLiteral("playbackStatus")] = statusReply.value().toString();
        }

        QDBusReply<QVariant> metaReply = propIface.call(QStringLiteral("Get"),
                                                        QStringLiteral("org.mpris.MediaPlayer2.Player"),
                                                        QStringLiteral("Metadata"));
        if (metaReply.isValid()) {
            QVariantMap rawMap = qdbus_cast<QVariantMap>(metaReply.value().value<QDBusArgument>());
            meta[QStringLiteral("title")] = rawMap.value(QStringLiteral("xesam:title")).toString();
            meta[QStringLiteral("artist")] = rawMap.value(QStringLiteral("xesam:artist")).toString();
            meta[QStringLiteral("artUrl")] = rawMap.value(QStringLiteral("mpris:artUrl")).toString();
            meta[QStringLiteral("length")] = rawMap.value(QStringLiteral("mpris:length")).toLongLong();
        }
    }

    return meta;
}

bool SystemAppsBridge::launchMediaPlayer(const QString &mediaPath)
{
    // 统一路由至内置 libmpv 播放内核，不再拉起外部 celluloid / mpv / xdg-open 窗口。
    if (MediaEngine::instance()) {
        return MediaEngine::instance()->playMedia(mediaPath);
    }
    qWarning() << "[SystemAppsBridge] MediaEngine 未就绪，拒绝拉起外部播放器:" << mediaPath;
    return false;
}

// -----------------------------------------------------------------------------
// 3. Shell D-Bus 远程接口暴露与槽函数
// -----------------------------------------------------------------------------

void SystemAppsBridge::OpenView(const QString &viewName)
{
    qInfo() << "[SystemAppsBridge] [DBUS] 收到外部进程切换视图请求:" << viewName;
    emit shellViewRequested(viewName);
}

void SystemAppsBridge::ShowToast(const QString &message)
{
    qInfo() << "[SystemAppsBridge] [DBUS] 收到外部进程气泡通知请求:" << message;
    emit shellToastRequested(message);
}

void SystemAppsBridge::UpdateShelf(const QString &appId, const QString &title, const QString &desc)
{
    qInfo() << "[SystemAppsBridge] [DBUS] 收到外部进程动态看板刷新请求: appId=" << appId << "title=" << title;
    emit shellShelfUpdateRequested(appId, title, desc);
}

void SystemAppsBridge::TriggerAction(const QString &action)
{
    qInfo() << "[SystemAppsBridge] [DBUS] 收到外部进程触发动作请求:" << action;
    emit shellActionTriggered(action);
}

// -----------------------------------------------------------------------------
// 4. 剪贴板系统接口实现
// -----------------------------------------------------------------------------

QString SystemAppsBridge::getClipboardText() const
{
    QClipboard *clipboard = QGuiApplication::clipboard();
    if (!clipboard) {
        return QString();
    }
    // 优先读取标准剪贴板 (Ctrl+C / 右键复制)
    QString text = clipboard->text(QClipboard::Clipboard);
    if (text.isEmpty()) {
        // 兼容 Linux 划选缓冲池 (Selection Buffer)
        text = clipboard->text(QClipboard::Selection);
    }
    return text.trimmed();
}

void SystemAppsBridge::setClipboardText(const QString &text)
{
    QClipboard *clipboard = QGuiApplication::clipboard();
    if (clipboard) {
        clipboard->setText(text, QClipboard::Clipboard);
    }
}
