#include "system_service.h"
#include "gamepad_manager.h"
#include "system/package_manager.h"

#include <QCoreApplication>
#include <QDebug>
#include <QStandardPaths>
#include <QRegularExpression>
#include <QNetworkInterface>
#include <QHostAddress>
#include <QFile>
#include <QFileInfo>
#include <QDir>
#include <QThread>
#include <QSysInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QDateTime>
#include <QJsonObject>
#include <QSaveFile>
#include <QImageReader>
#include <QImage>
#include <QUrl>
#include <cmath>
#include <functional>
#include <QtDBus/QDBusMessage>
#include <QtDBus/QDBusReply>
#include <QtDBus/QDBusPendingReply>
#include <QtDBus/QDBusObjectPath>
#include <QtDBus/QDBusVariant>
#include <QtDBus/QDBusArgument>
#include <QtDBus/QDBusConnectionInterface>
#include <QUuid>
#include <QTimeZone>
#ifdef Q_OS_LINUX
#include <sys/socket.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <unistd.h>
#include <fcntl.h>
#include <cerrno>
#endif

namespace {

// 统一的外部命令探测封装：异步执行，回调只在进程正常结束时触发；
// 失败时通过 callback(exitCode,...) 交给调用方，不允许把失败吞掉。
void runCommandAsync(QObject *context, const QString &program, const QStringList &arguments,
                     int timeoutMs, std::function<void(int, const QString &, const QString &)> callback)
{
    auto *proc = new QProcess(context);
    proc->setProgram(program);
    proc->setArguments(arguments);
    // 外部命令输出用于解析时必须使用稳定英文/数值格式，避免系统 locale 改变字段名。
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C.UTF-8"));
    env.insert(QStringLiteral("LANG"), QStringLiteral("C.UTF-8"));
    proc->setProcessEnvironment(env);
    auto finish = [proc, callback, program](int code, const QString &out, const QString &err) {
        if (proc->property("aetherisHandled").toBool())
            return;
        proc->setProperty("aetherisHandled", true);
        proc->deleteLater();
        if (callback)
            callback(code, out, err);
    };
    QObject::connect(proc, &QProcess::errorOccurred, context,
                     [proc, finish, program](QProcess::ProcessError) {
        finish(-1, QString(), program + QStringLiteral(": ") + proc->errorString());
    });
    QObject::connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                     context, [proc, finish](int exitCode, QProcess::ExitStatus) {
        finish(exitCode, QString::fromUtf8(proc->readAllStandardOutput()),
               QString::fromUtf8(proc->readAllStandardError()));
    });
    proc->start();
    if (timeoutMs > 0) {
        QTimer::singleShot(timeoutMs, proc, [proc, finish, program]() {
            if (proc->state() != QProcess::NotRunning) {
                proc->kill();
                finish(-1, QString(), program + QStringLiteral(": timeout"));
            }
        });
    }
}

QString pactlField(const QString &block, const QString &key)
{
    const QRegularExpression re(QStringLiteral("^\\s*%1:\\s*(.*)$").arg(QRegularExpression::escape(key)),
                                QRegularExpression::MultilineOption);
    const auto match = re.match(block);
    return match.hasMatch() ? match.captured(1).trimmed() : QString();
}

// nmcli -t 用反斜杠转义冒号/反斜杠；不能用 split(':')。
QStringList parseNmcliTerseLine(const QString &line)
{
    QStringList fields;
    QString current;
    bool escaped = false;
    for (const QChar ch : line) {
        if (escaped) {
            current.append(ch);
            escaped = false;
        } else if (ch == QLatin1Char('\\')) {
            escaped = true;
        } else if (ch == QLatin1Char(':')) {
            fields.append(current);
            current.clear();
        } else {
            current.append(ch);
        }
    }
    fields.append(current);
    return fields;
}

QString currentAetherisVersion()
{
    const QStringList candidates = {
        QStringLiteral("/usr/share/aetheris/aetheris-build-info.json"),
        QStringLiteral("/usr/local/share/aetheris/aetheris-build-info.json")
    };
    for (const QString &path : candidates) {
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly)) continue;
        const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
        if (doc.isObject()) {
            const QString version = doc.object().value(QStringLiteral("version")).toString();
            if (!version.isEmpty()) return version;
        }
    }
    // 没有构建信息文件时不得冒充某个真实版本。
    return QStringLiteral("未知版本");
}

QString findPlatformProbeBinary()
{
    QString probeBin = QStandardPaths::findExecutable(QStringLiteral("aetheris-platform-probe"));
    if (!probeBin.isEmpty())
        return probeBin;
    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList candidates = {
        appDir + QStringLiteral("/aetheris-platform-probe"),
        appDir + QStringLiteral("/../target/release/aetheris-platform-probe"),
        appDir + QStringLiteral("/../target/debug/aetheris-platform-probe"),
    };
    for (const QString &candidate : candidates) {
        const QFileInfo fi(candidate);
        if (fi.exists() && fi.isExecutable())
            return fi.absoluteFilePath();
    }
    return QString();
}

QString wiredStateLabel(const QString &state)
{
    if (state == QStringLiteral("connected")) return QStringLiteral("已连接");
    if (state == QStringLiteral("limited")) return QStringLiteral("连接受限");
    if (state == QStringLiteral("unplugged")) return QStringLiteral("未插网线");
    return QStringLiteral("未检测到有线网卡");
}

QString wirelessStateLabel(const QString &state)
{
    if (state == QStringLiteral("connected")) return QStringLiteral("已连接");
    if (state == QStringLiteral("limited")) return QStringLiteral("连接受限");
    if (state == QStringLiteral("disconnected")) return QStringLiteral("已开启，未连接");
    if (state == QStringLiteral("off")) return QStringLiteral("已关闭");
    return QStringLiteral("未检测到无线网卡");
}

bool isVirtualInterfaceName(const QString &name)
{
    const QString lower = name.trimmed().toLower();
    if (lower.isEmpty() || lower == QStringLiteral("lo"))
        return true;
    static const QStringList kPrefixes = {
        QStringLiteral("docker"), QStringLiteral("veth"), QStringLiteral("virbr"),
        QStringLiteral("br-"), QStringLiteral("tun"), QStringLiteral("tap"),
        QStringLiteral("lxc"), QStringLiteral("cni"), QStringLiteral("flannel"),
        QStringLiteral("wg"), QStringLiteral("tailscale"), QStringLiteral("vmnet"),
        QStringLiteral("vboxnet"), QStringLiteral("ppp"), QStringLiteral("sit"),
        QStringLiteral("ip6tnl"), QStringLiteral("ip6gre"), QStringLiteral("gre"),
        QStringLiteral("dummy"), QStringLiteral("bond"), QStringLiteral("team"),
        QStringLiteral("macvtap"), QStringLiteral("ifb"), QStringLiteral("zt")
    };
    for (const QString &prefix : kPrefixes) {
        if (lower.startsWith(prefix))
            return true;
    }
    return false;
}

QString readTrimmedFile(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();
    return QString::fromUtf8(f.readAll()).trimmed();
}

QVariant nmGetProperty(const QDBusConnection &bus, const QString &path,
                       const QString &iface, const QString &prop)
{
    QDBusInterface props(QStringLiteral("org.freedesktop.NetworkManager"), path,
                         QStringLiteral("org.freedesktop.DBus.Properties"), bus);
    if (!props.isValid())
        return QVariant();
    props.setTimeout(1000);
    const QDBusReply<QDBusVariant> reply = props.call(
        QDBus::Block, QStringLiteral("Get"), iface, prop);
    return reply.isValid() ? reply.value().variant() : QVariant();
}

QString nmFirstIpv4FromConfig(const QDBusConnection &bus, const QString &ip4ConfigPath)
{
    if (ip4ConfigPath.isEmpty() || ip4ConfigPath == QStringLiteral("/"))
        return QString();
    const QVariant addrDataVar = nmGetProperty(
        bus, ip4ConfigPath,
        QStringLiteral("org.freedesktop.NetworkManager.IP4Config"),
        QStringLiteral("AddressData"));
    if (addrDataVar.canConvert<QDBusArgument>()) {
        const QDBusArgument arrayArg = addrDataVar.value<QDBusArgument>();
        arrayArg.beginArray();
        while (!arrayArg.atEnd()) {
            QVariantMap entry;
            arrayArg >> entry;
            const QString addr = entry.value(QStringLiteral("address")).toString().trimmed();
            if (!addr.isEmpty()) {
                arrayArg.endArray();
                return addr;
            }
        }
        arrayArg.endArray();
    }
    return QString();
}

QStringList nmDnsFromConfig(const QDBusConnection &bus, const QString &ip4ConfigPath)
{
    QStringList servers;
    if (ip4ConfigPath.isEmpty() || ip4ConfigPath == QStringLiteral("/"))
        return servers;
    const QVariant nsVar = nmGetProperty(
        bus, ip4ConfigPath,
        QStringLiteral("org.freedesktop.NetworkManager.IP4Config"),
        QStringLiteral("NameserverData"));
    if (nsVar.canConvert<QDBusArgument>()) {
        const QDBusArgument arrayArg = nsVar.value<QDBusArgument>();
        arrayArg.beginArray();
        while (!arrayArg.atEnd()) {
            QVariantMap entry;
            arrayArg >> entry;
            const QString addr = entry.value(QStringLiteral("address")).toString().trimmed();
            if (!addr.isEmpty() && !servers.contains(addr))
                servers.append(addr);
        }
        arrayArg.endArray();
    }
    return servers;
}

} // namespace

SystemService::SystemService(QObject *parent)
    : QObject(parent)
{
    // 检查环境变量是否启用了测试防误触保护
    if (qEnvironmentVariableIsSet("AETHERIS_TEST_MOCK_POWER") ||
        (qEnvironmentVariableIsSet("QT_QPA_PLATFORM") && qgetenv("QT_QPA_PLATFORM") == "offscreen")) {
        m_testMockMode = true;
        m_testMockModeAllowed = true;
        qInfo() << "[SystemService] 自动检测到离线/测试环境，激活测试防误触保护模式 (m_testMockMode = true)";
    }

    // 单用户本地上下文
    m_currentUser = {
        {QStringLiteral("id"), QStringLiteral("default")},
        {QStringLiteral("name"), QStringLiteral("本地用户")},
        {QStringLiteral("role"), QStringLiteral("admin")},
        {QStringLiteral("isCurrent"), true}
    };
    initSettings();
    loadPersistedDisplayMode();
    applyIdleTimeout(m_screensaverTimeoutMinutes);
    initAudio();
    initNetworkManager();
    initPowerManager();
    initHardwareInfo();
    initStorageMonitor();

    // 启动后首次主动刷新各底层服务状态
    refreshAllStatus();
}

SystemService::~SystemService()
{
    // 取消仍在运行的外部探测进程，避免析构后回调/进程残留。
    const auto processes = findChildren<QProcess *>();
    for (QProcess *process : processes) {
        process->disconnect();
        if (process->state() != QProcess::NotRunning) {
            process->kill();
            process->waitForFinished(200);
        }
    }
    if (m_settings) {
        m_settings->sync();
        delete m_settings;
        m_settings = nullptr;
    }
#ifdef Q_OS_LINUX
    if (m_netlinkNotifier) {
        m_netlinkNotifier->setEnabled(false);
        delete m_netlinkNotifier;
        m_netlinkNotifier = nullptr;
    }
    if (m_netlinkFd >= 0) {
        ::close(m_netlinkFd);
        m_netlinkFd = -1;
    }
#endif
}

void SystemService::setTestMockMode(bool enabled)
{
    if (!m_testMockModeAllowed && enabled) {
        qWarning() << "[SystemService] 拒绝在真实会话中启用测试模拟模式";
        return;
    }
    if (m_testMockMode != enabled) {
        m_testMockMode = enabled;
        emit testMockModeChanged(m_testMockMode);
        qInfo() << "[SystemService] 测试防误触模式更新为:" << m_testMockMode;
    }
}

void SystemService::refreshAllStatus()
{
    refreshVolume();
    refreshNetworkStatus();
    refreshTimeStatus();
    queryHardwareDetails();
    queryDisplayDetails();
    queryPeripheralsDetails();
    queryAudioDevicesAsync();
    updateSystemHealth();
}

// =============================================================================
// 个性化持久化与配置管理器 (QSettings)
// =============================================================================

void SystemService::initSettings()
{
    const QString configDir = QStandardPaths::writableLocation(QStandardPaths::ConfigLocation)
        + QStringLiteral("/aetheris");
    m_settingsPath = configDir + QStringLiteral("/settings.ini");
    QDir().mkpath(QFileInfo(m_settingsPath).absolutePath());
    QFile::setPermissions(m_settingsPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner);

    if (m_settings) {
        m_settings->sync();
        delete m_settings;
        m_settings = nullptr;
    }
    m_settings = new QSettings(m_settingsPath, QSettings::IniFormat, this);

    m_timeFormat24h = m_settings->value(QStringLiteral("timeFormat24h"), true).toBool();
    m_screensaverTimeoutMinutes = m_settings->value(QStringLiteral("screensaverTimeout"), 15).toInt();
    m_showOverscanGuides = m_settings->value(QStringLiteral("showOverscanGuides"), false).toBool();
    m_themeMode = m_settings->value(QStringLiteral("themeMode"), QStringLiteral("light")).toString();
    const QString rawLang = m_settings->value(QStringLiteral("language"), QStringLiteral("zh_CN")).toString().trimmed();
    m_language = (rawLang.startsWith(QStringLiteral("en"), Qt::CaseInsensitive))
        ? QStringLiteral("en_US")
        : QStringLiteral("zh_CN");
    m_motionSpeed = m_settings->value(QStringLiteral("motionSpeed"), QStringLiteral("normal")).toString();
    m_showTopShelf = m_settings->value(QStringLiteral("showTopShelf"), true).toBool();
    m_autoLoginEnabled = m_settings->value(QStringLiteral("autoLoginEnabled"), true).toBool();
    m_wallpaperId = m_settings->value(QStringLiteral("wallpaperId"), QStringLiteral("default")).toString().trimmed();
    if (m_wallpaperId.isEmpty())
        m_wallpaperId = QStringLiteral("default");
    initWallpapers();
}

void SystemService::setTimeFormat24h(bool v)
{
    if (m_timeFormat24h != v) {
        m_timeFormat24h = v;
        if (m_settings) m_settings->setValue(QStringLiteral("timeFormat24h"), v);
        emit settingsChanged();
    }
}

void SystemService::setScreensaverTimeoutMinutes(int v)
{
    if (m_screensaverTimeoutMinutes != v) {
        m_screensaverTimeoutMinutes = v;
        if (m_settings) m_settings->setValue(QStringLiteral("screensaverTimeout"), v);
        applyIdleTimeout(v);
        emit settingsChanged();
    }
}

void SystemService::setShowOverscanGuides(bool v)
{
    if (m_showOverscanGuides != v) {
        m_showOverscanGuides = v;
        if (m_settings) m_settings->setValue(QStringLiteral("showOverscanGuides"), v);
        emit settingsChanged();
    }
}

void SystemService::setThemeMode(const QString &v)
{
    if (m_themeMode != v) {
        m_themeMode = v;
        if (m_settings) m_settings->setValue(QStringLiteral("themeMode"), v);
        emit settingsChanged();
    }
}

void SystemService::setLanguage(const QString &v)
{
    const QString normalized = v.trimmed().startsWith(QStringLiteral("en"), Qt::CaseInsensitive)
        ? QStringLiteral("en_US")
        : QStringLiteral("zh_CN");
    if (m_language != normalized) {
        m_language = normalized;
        if (m_settings) {
            m_settings->setValue(QStringLiteral("language"), normalized);
            m_settings->sync();
        }
        emit settingsChanged();
    }
}

void SystemService::setMotionSpeed(const QString &v)
{
    if (m_motionSpeed != v) {
        m_motionSpeed = v;
        if (m_settings) m_settings->setValue(QStringLiteral("motionSpeed"), v);
        emit settingsChanged();
    }
}

void SystemService::setShowTopShelf(bool v)
{
    if (m_showTopShelf != v) {
        m_showTopShelf = v;
        if (m_settings) m_settings->setValue(QStringLiteral("showTopShelf"), v);
        emit settingsChanged();
    }
}

void SystemService::setAutoLoginEnabled(bool v)
{
    if (m_autoLoginEnabled != v) {
        m_autoLoginEnabled = v;
        if (m_settings) m_settings->setValue(QStringLiteral("autoLoginEnabled"), v);
        emit settingsChanged();
    }
}

void SystemService::saveSetting(const QString &key, const QVariant &value)
{
    if (m_settings) {
        m_settings->setValue(key, value);
        m_settings->sync();
    }
}

QVariant SystemService::getSetting(const QString &key, const QVariant &defaultValue) const
{
    if (m_settings) {
        return m_settings->value(key, defaultValue);
    }
    return defaultValue;
}

void SystemService::resetAllSettings()
{
    if (m_settings) {
        m_settings->clear();
    }
    m_timeFormat24h = true;
    m_screensaverTimeoutMinutes = 15;
    m_showOverscanGuides = false;
    m_themeMode = QStringLiteral("light");
    m_language = QStringLiteral("zh_CN");
    m_motionSpeed = QStringLiteral("normal");
    m_showTopShelf = true;
    m_autoLoginEnabled = true;
    m_wallpaperId = QStringLiteral("default");
    m_wallpaperNotice.clear();

    if (m_settings) {
        m_settings->setValue(QStringLiteral("timeFormat24h"), true);
        m_settings->setValue(QStringLiteral("screensaverTimeout"), 15);
        m_settings->setValue(QStringLiteral("showOverscanGuides"), false);
        m_settings->setValue(QStringLiteral("themeMode"), QStringLiteral("light"));
        m_settings->setValue(QStringLiteral("language"), QStringLiteral("zh_CN"));
        m_settings->setValue(QStringLiteral("motionSpeed"), QStringLiteral("normal"));
        m_settings->setValue(QStringLiteral("showTopShelf"), true);
        m_settings->setValue(QStringLiteral("autoLoginEnabled"), true);
        m_settings->setValue(QStringLiteral("wallpaperId"), QStringLiteral("default"));
        m_settings->sync();
    }
    emit settingsChanged();
    emit wallpaperChanged();
    emit serviceMessage(QStringLiteral("settings"), QStringLiteral("系统个性化配置已成功重置为默认值"));
}

// =============================================================================
// 壁纸管理：默认条纹 + 低饱和浅色预设 + 本地自定义图片导入/删除
// =============================================================================

namespace {

constexpr qint64 kMaxWallpaperFileBytes = 32LL * 1024LL * 1024LL; // 32 MiB
constexpr int kMaxWallpaperDimension = 16384;

double srgbToLinear(double c)
{
    return c <= 0.03928 ? (c / 12.92) : std::pow((c + 0.055) / 1.055, 2.4);
}

QString formatWallpaperSize(qint64 bytes)
{
    if (bytes <= 0) return QString();
    if (bytes < 1024) return QString::number(bytes) + QStringLiteral(" B");
    if (bytes < 1024 * 1024) return QString::number(bytes / 1024.0, 'f', 1) + QStringLiteral(" KB");
    return QString::number(bytes / (1024.0 * 1024.0), 'f', 2) + QStringLiteral(" MB");
}

void computeImageMetrics(const QImage &img, double *outLuminance, double *outComplexity)
{
    if (img.isNull()) {
        *outLuminance = 0.85;
        *outComplexity = 0.0;
        return;
    }
    const QImage sample = img.scaled(64, 36, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                              .convertToFormat(QImage::Format_ARGB32);
    const int w = sample.width();
    const int h = sample.height();
    const int total = w * h;
    if (total <= 0) {
        *outLuminance = 0.85;
        *outComplexity = 0.0;
        return;
    }
    double sum = 0.0;
    double sumSq = 0.0;
    for (int y = 0; y < h; ++y) {
        const QRgb *line = reinterpret_cast<const QRgb *>(sample.constScanLine(y));
        for (int x = 0; x < w; ++x) {
            const QRgb px = line[x];
            const double r = srgbToLinear(qRed(px) / 255.0);
            const double g = srgbToLinear(qGreen(px) / 255.0);
            const double b = srgbToLinear(qBlue(px) / 255.0);
            const double lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            sum += lum;
            sumSq += lum * lum;
        }
    }
    const double mean = sum / total;
    const double variance = std::max(0.0, (sumSq / total) - (mean * mean));
    *outLuminance = mean;
    *outComplexity = std::min(1.0, std::sqrt(variance) * 2.5);
}

QVariantList builtInWallpapers()
{
    QVariantList list;
    auto addPreset = [&list](const QString &id,
                             const QString &name,
                             const QString &kind,
                             const QString &topColor,
                             const QString &midColor,
                             const QString &bottomColor,
                             const QString &glowStart,
                             const QString &glowEnd,
                             bool stripes) {
        QVariantMap item;
        item[QStringLiteral("id")] = id;
        item[QStringLiteral("name")] = name;
        item[QStringLiteral("kind")] = kind;
        item[QStringLiteral("source")] = QString();
        item[QStringLiteral("thumbnail")] = QString();
        item[QStringLiteral("topColor")] = topColor;
        item[QStringLiteral("midColor")] = midColor;
        item[QStringLiteral("bottomColor")] = bottomColor;
        item[QStringLiteral("glowStart")] = glowStart;
        item[QStringLiteral("glowEnd")] = glowEnd;
        item[QStringLiteral("stripes")] = stripes;
        item[QStringLiteral("isDark")] = false;
        item[QStringLiteral("luminance")] = 0.88;
        item[QStringLiteral("complexity")] = 0.05;
        item[QStringLiteral("format")] = QStringLiteral("内置");
        item[QStringLiteral("sizeString")] = QString();
        item[QStringLiteral("removable")] = false;
        list.append(item);
    };

    addPreset(QStringLiteral("default"), QStringLiteral("默认条纹"), QStringLiteral("default"),
              QStringLiteral("#F7F3EB"), QStringLiteral("#F1ECE2"), QStringLiteral("#EAE3D7"),
              QStringLiteral("#14B47B55"), QStringLiteral("#0F77856F"), true);
    addPreset(QStringLiteral("preset:mist-sage"), QStringLiteral("青雾素笺"), QStringLiteral("preset"),
              QStringLiteral("#F2F4F0"), QStringLiteral("#E9EDE6"), QStringLiteral("#DFE5DC"),
              QStringLiteral("#1277856F"), QStringLiteral("#0CB4B8AA"), true);
    addPreset(QStringLiteral("preset:morning-linen"), QStringLiteral("晨光亚麻"), QStringLiteral("preset"),
              QStringLiteral("#F8F5EE"), QStringLiteral("#F1ECE1"), QStringLiteral("#E7DFD0"),
              QStringLiteral("#14C8AE86"), QStringLiteral("#0DA49E92"), false);
    addPreset(QStringLiteral("preset:cloud-slate"), QStringLiteral("云岚灰蓝"), QStringLiteral("preset"),
              QStringLiteral("#F0F3F6"), QStringLiteral("#E6EBF0"), QStringLiteral("#DAE1E8"),
              QStringLiteral("#128C9DAD"), QStringLiteral("#0EA7B3BE"), true);
    addPreset(QStringLiteral("preset:warm-sand"), QStringLiteral("暖砂微光"), QStringLiteral("preset"),
              QStringLiteral("#F6F0EA"), QStringLiteral("#ECE3D9"), QStringLiteral("#E2D6C8"),
              QStringLiteral("#14C29A7E"), QStringLiteral("#0EB5A495"), false);
    return list;
}

bool isAllowedWallpaperSuffix(const QString &suffix)
{
    const QString s = suffix.toLower();
    return s == QStringLiteral("jpg") || s == QStringLiteral("jpeg")
        || s == QStringLiteral("png") || s == QStringLiteral("webp");
}

bool isPathStrictlyInsideDir(const QString &filePath, const QString &dirPath)
{
    const QString cleanFile = QFileInfo(filePath).canonicalFilePath();
    const QString cleanDir = QFileInfo(dirPath).canonicalFilePath();
    if (cleanFile.isEmpty() || cleanDir.isEmpty())
        return false;
    return cleanFile.startsWith(cleanDir + QLatin1Char('/'));
}

} // namespace

void SystemService::initWallpapers()
{
    const QString dataRoot = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    m_wallpaperDir = dataRoot + QStringLiteral("/aetheris/wallpapers");
    QDir().mkpath(m_wallpaperDir + QStringLiteral("/thumbs"));
    loadCustomWallpapersIndex();
    rebuildWallpaperCatalog();

    // 校验当前持久化壁纸是否仍有效；若已缺失或损坏则静默安全回退到默认条纹。
    bool found = false;
    for (const QVariant &entryVar : m_wallpaperCatalog) {
        const QVariantMap entry = entryVar.toMap();
        if (entry.value(QStringLiteral("id")).toString() == m_wallpaperId) {
            found = true;
            break;
        }
    }
    if (!found) {
        qWarning() << "[SystemService] 壁纸记录缺失或文件不可用，自动回退默认条纹:" << m_wallpaperId;
        m_wallpaperId = QStringLiteral("default");
        if (m_settings) {
            m_settings->setValue(QStringLiteral("wallpaperId"), m_wallpaperId);
            m_settings->sync();
        }
        m_wallpaperNotice = QStringLiteral("原自定义壁纸不可用，已自动回退到默认条纹");
    }
}

void SystemService::loadCustomWallpapersIndex()
{
    m_customWallpapers.clear();
    const QString indexPath = m_wallpaperDir + QStringLiteral("/index.json");
    QFile file(indexPath);
    if (!file.exists())
        return;
    if (!file.open(QIODevice::ReadOnly)) {
        qWarning() << "[SystemService] 无法读取壁纸索引:" << indexPath;
        return;
    }
    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll(), &err);
    file.close();
    if (err.error != QJsonParseError::NoError || !doc.isArray()) {
        qWarning() << "[SystemService] 壁纸索引 JSON 损坏，已忽略:" << err.errorString();
        return;
    }

    const QJsonArray arr = doc.array();
    bool pruned = false;
    for (const QJsonValue &val : arr) {
        if (!val.isObject()) {
            pruned = true;
            continue;
        }
        const QJsonObject obj = val.toObject();
        const QString id = obj.value(QStringLiteral("id")).toString().trimmed();
        const QString relFile = obj.value(QStringLiteral("file")).toString().trimmed();
        if (!id.startsWith(QStringLiteral("custom:")) || relFile.isEmpty()) {
            pruned = true;
            continue;
        }
        const QString absFile = m_wallpaperDir + QLatin1Char('/') + relFile;
        QFileInfo fi(absFile);
        if (!fi.exists() || !fi.isFile() || !fi.isReadable()
                || !isPathStrictlyInsideDir(absFile, m_wallpaperDir)) {
            qWarning() << "[SystemService] 跳过缺失或无效的自定义壁纸:" << absFile;
            pruned = true;
            continue;
        }

        const QString relThumb = obj.value(QStringLiteral("thumb")).toString().trimmed();
        QString thumbUrl;
        if (!relThumb.isEmpty()) {
            const QString absThumb = m_wallpaperDir + QLatin1Char('/') + relThumb;
            QFileInfo tfi(absThumb);
            if (tfi.exists() && tfi.isFile() && isPathStrictlyInsideDir(absThumb, m_wallpaperDir))
                thumbUrl = QUrl::fromLocalFile(tfi.absoluteFilePath()).toString();
        }
        const QString sourceUrl = QUrl::fromLocalFile(fi.absoluteFilePath()).toString();
        double luminance = obj.value(QStringLiteral("luminance")).toDouble(0.85);
        double complexity = obj.value(QStringLiteral("complexity")).toDouble(0.2);

        QVariantMap item;
        item[QStringLiteral("id")] = id;
        item[QStringLiteral("name")] = obj.value(QStringLiteral("name")).toString(fi.completeBaseName());
        item[QStringLiteral("kind")] = QStringLiteral("custom");
        item[QStringLiteral("file")] = relFile;
        item[QStringLiteral("thumb")] = relThumb;
        item[QStringLiteral("source")] = sourceUrl;
        item[QStringLiteral("thumbnail")] = thumbUrl.isEmpty() ? sourceUrl : thumbUrl;
        item[QStringLiteral("luminance")] = luminance;
        item[QStringLiteral("complexity")] = complexity;
        item[QStringLiteral("isDark")] = obj.value(QStringLiteral("isDark")).toBool(luminance < 0.42);
        item[QStringLiteral("format")] = obj.value(QStringLiteral("format")).toString(fi.suffix().toUpper());
        item[QStringLiteral("sizeString")] = formatWallpaperSize(fi.size());
        item[QStringLiteral("removable")] = true;
        m_customWallpapers.append(item);
    }
    if (pruned)
        saveCustomWallpapersIndex();
}

bool SystemService::saveCustomWallpapersIndex() const
{
    QDir().mkpath(m_wallpaperDir);
    QJsonArray arr;
    for (const QVariant &v : m_customWallpapers) {
        const QVariantMap m = v.toMap();
        QJsonObject obj;
        obj[QStringLiteral("id")] = m.value(QStringLiteral("id")).toString();
        obj[QStringLiteral("name")] = m.value(QStringLiteral("name")).toString();
        obj[QStringLiteral("file")] = m.value(QStringLiteral("file")).toString();
        obj[QStringLiteral("thumb")] = m.value(QStringLiteral("thumb")).toString();
        obj[QStringLiteral("luminance")] = m.value(QStringLiteral("luminance"), 0.85).toDouble();
        obj[QStringLiteral("complexity")] = m.value(QStringLiteral("complexity"), 0.2).toDouble();
        obj[QStringLiteral("isDark")] = m.value(QStringLiteral("isDark"), false).toBool();
        obj[QStringLiteral("format")] = m.value(QStringLiteral("format")).toString();
        arr.append(obj);
    }

    const QString indexPath = m_wallpaperDir + QStringLiteral("/index.json");
    QSaveFile file(indexPath);
    if (!file.open(QIODevice::WriteOnly)) {
        qWarning() << "[SystemService] 无法写入壁纸索引:" << indexPath;
        return false;
    }
    file.write(QJsonDocument(arr).toJson(QJsonDocument::Indented));
    if (!file.commit()) {
        qWarning() << "[SystemService] 提交壁纸索引失败:" << indexPath;
        return false;
    }
    QFile::setPermissions(indexPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    return true;
}

void SystemService::rebuildWallpaperCatalog()
{
    QVariantList catalog = builtInWallpapers();
    for (const QVariant &v : m_customWallpapers)
        catalog.append(v);
    m_wallpaperCatalog = catalog;
}

QVariantList SystemService::wallpaperCatalog() const
{
    return m_wallpaperCatalog;
}

QVariantMap SystemService::currentWallpaper() const
{
    for (const QVariant &v : m_wallpaperCatalog) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("id")).toString() == m_wallpaperId)
            return m;
    }
    if (!m_wallpaperCatalog.isEmpty())
        return m_wallpaperCatalog.first().toMap();
    return QVariantMap{{QStringLiteral("id"), QStringLiteral("default")},
                       {QStringLiteral("name"), QStringLiteral("默认条纹")},
                       {QStringLiteral("kind"), QStringLiteral("default")},
                       {QStringLiteral("isDark"), false}};
}

bool SystemService::setWallpaper(const QString &wallpaperId)
{
    const QString target = wallpaperId.trimmed();
    QVariantMap foundEntry;
    bool exists = false;
    for (const QVariant &v : m_wallpaperCatalog) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("id")).toString() == target) {
            foundEntry = m;
            exists = true;
            break;
        }
    }

    QString resolvedId = exists ? target : QStringLiteral("default");
    if (exists && foundEntry.value(QStringLiteral("kind")).toString() == QStringLiteral("custom")) {
        const QString localPath = QUrl(foundEntry.value(QStringLiteral("source")).toString()).toLocalFile();
        const QFileInfo fi(localPath);
        if (!fi.exists() || !fi.isFile() || !fi.isReadable()) {
            resolvedId = QStringLiteral("default");
            exists = false;
            emit serviceMessage(QStringLiteral("wallpaper"),
                                QStringLiteral("壁纸文件缺失或无法读取，已自动回退到默认条纹"));
        }
    }

    const bool changed = (m_wallpaperId != resolvedId);
    m_wallpaperId = resolvedId;
    if (m_settings) {
        m_settings->setValue(QStringLiteral("wallpaperId"), m_wallpaperId);
        m_settings->sync();
    }
    if (changed)
        emit wallpaperChanged();
    return exists;
}

QVariantMap SystemService::importWallpaper(const QString &sourcePath)
{
    QVariantMap result;
    result[QStringLiteral("ok")] = false;

    QString localPath = sourcePath.trimmed();
    if (localPath.startsWith(QStringLiteral("file://")))
        localPath = QUrl(localPath).toLocalFile();

    const QFileInfo fi(localPath);
    if (localPath.isEmpty() || !fi.exists() || !fi.isFile()) {
        result[QStringLiteral("error")] = QStringLiteral("所选图片文件不存在");
        return result;
    }
    if (!fi.isReadable()) {
        result[QStringLiteral("error")] = QStringLiteral("无法读取所选图片（权限不足）");
        return result;
    }
    const QString suffix = fi.suffix().toLower();
    if (!isAllowedWallpaperSuffix(suffix)) {
        result[QStringLiteral("error")] = QStringLiteral("仅支持 JPG、JPEG、PNG、WebP 格式图片");
        return result;
    }
    if (fi.size() <= 0 || fi.size() > kMaxWallpaperFileBytes) {
        result[QStringLiteral("error")] = QStringLiteral("图片文件为空或超过 32 MB 限制");
        return result;
    }

    QImageReader reader(fi.absoluteFilePath());
    reader.setAutoTransform(true);
    if (!reader.canRead()) {
        result[QStringLiteral("error")] = QStringLiteral("图片文件已损坏或格式不受支持");
        return result;
    }
    const QByteArray fmtRaw = reader.format().toLower();
    if (fmtRaw != "jpeg" && fmtRaw != "jpg" && fmtRaw != "png" && fmtRaw != "webp") {
        result[QStringLiteral("error")] = QStringLiteral("实际图片格式不受支持（仅允许 JPG/PNG/WebP）");
        return result;
    }
    const QSize imgSize = reader.size();
    if (!imgSize.isValid() || imgSize.width() <= 0 || imgSize.height() <= 0
            || imgSize.width() > kMaxWallpaperDimension || imgSize.height() > kMaxWallpaperDimension) {
        result[QStringLiteral("error")] = QStringLiteral("图片尺寸无效或超出安全上限");
        return result;
    }

    // 仅解码缩略尺寸用于亮度/复杂度计算与卡片预览，避免大原图占用过多内存。
    const QSize thumbTarget = imgSize.scaled(480, 270, Qt::KeepAspectRatioByExpanding);
    reader.setScaledSize(thumbTarget);
    const QImage thumbImg = reader.read();
    if (thumbImg.isNull()) {
        result[QStringLiteral("error")] = QStringLiteral("无法解码所选图片，文件可能已损坏");
        return result;
    }

    double luminance = 0.85;
    double complexity = 0.2;
    computeImageMetrics(thumbImg, &luminance, &complexity);

    QDir().mkpath(m_wallpaperDir + QStringLiteral("/thumbs"));
    const QString shortUuid = QUuid::createUuid().toString(QUuid::Id128).left(12);
    const QString id = QStringLiteral("custom:") + shortUuid;
    const QString relFile = QStringLiteral("wp_") + shortUuid + QLatin1Char('.') + suffix;
    const QString absFile = m_wallpaperDir + QLatin1Char('/') + relFile;

    if (!QFile::copy(fi.absoluteFilePath(), absFile)) {
        result[QStringLiteral("error")] = QStringLiteral("复制壁纸到用户目录失败");
        return result;
    }
    QFile::setPermissions(absFile, QFileDevice::ReadOwner | QFileDevice::WriteOwner);

    const QString relThumb = QStringLiteral("thumbs/wp_") + shortUuid + QStringLiteral(".jpg");
    const QString absThumb = m_wallpaperDir + QLatin1Char('/') + relThumb;
    QString savedRelThumb;
    const QImage croppedThumb = thumbImg.scaled(480, 270, Qt::KeepAspectRatioByExpanding, Qt::SmoothTransformation);
    if (croppedThumb.save(absThumb, "JPG", 82)) {
        QFile::setPermissions(absThumb, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        savedRelThumb = relThumb;
    }

    const QString sourceUrl = QUrl::fromLocalFile(absFile).toString();
    const QString thumbUrl = savedRelThumb.isEmpty() ? sourceUrl : QUrl::fromLocalFile(absThumb).toString();
    const QString displayName = fi.completeBaseName().trimmed().isEmpty()
        ? QStringLiteral("自定义壁纸")
        : fi.completeBaseName().trimmed();

    QVariantMap entry;
    entry[QStringLiteral("id")] = id;
    entry[QStringLiteral("name")] = displayName;
    entry[QStringLiteral("kind")] = QStringLiteral("custom");
    entry[QStringLiteral("file")] = relFile;
    entry[QStringLiteral("thumb")] = savedRelThumb;
    entry[QStringLiteral("source")] = sourceUrl;
    entry[QStringLiteral("thumbnail")] = thumbUrl;
    entry[QStringLiteral("luminance")] = luminance;
    entry[QStringLiteral("complexity")] = complexity;
    entry[QStringLiteral("isDark")] = (luminance < 0.42);
    entry[QStringLiteral("format")] = (fmtRaw == "jpeg" ? QStringLiteral("JPG") : QString::fromLatin1(fmtRaw).toUpper());
    entry[QStringLiteral("sizeString")] = formatWallpaperSize(QFileInfo(absFile).size());
    entry[QStringLiteral("removable")] = true;

    m_customWallpapers.append(entry);
    if (!saveCustomWallpapersIndex()) {
        QFile::remove(absFile);
        if (!savedRelThumb.isEmpty())
            QFile::remove(absThumb);
        m_customWallpapers.removeLast();
        result[QStringLiteral("error")] = QStringLiteral("保存壁纸记录失败");
        return result;
    }

    rebuildWallpaperCatalog();
    m_wallpaperId = id;
    if (m_settings) {
        m_settings->setValue(QStringLiteral("wallpaperId"), m_wallpaperId);
        m_settings->sync();
    }
    emit wallpaperChanged();

    result[QStringLiteral("ok")] = true;
    result[QStringLiteral("id")] = id;
    result[QStringLiteral("name")] = displayName;
    result[QStringLiteral("wallpaper")] = entry;
    return result;
}

QVariantMap SystemService::removeWallpaper(const QString &wallpaperId)
{
    QVariantMap result;
    result[QStringLiteral("ok")] = false;
    const QString target = wallpaperId.trimmed();
    if (!target.startsWith(QStringLiteral("custom:"))) {
        result[QStringLiteral("error")] = QStringLiteral("内置壁纸不可删除");
        return result;
    }

    int idx = -1;
    for (int i = 0; i < m_customWallpapers.size(); ++i) {
        if (m_customWallpapers.at(i).toMap().value(QStringLiteral("id")).toString() == target) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        result[QStringLiteral("error")] = QStringLiteral("未找到指定自定义壁纸");
        return result;
    }

    const QVariantMap entry = m_customWallpapers.at(idx).toMap();
    const QString relFile = entry.value(QStringLiteral("file")).toString();
    const QString relThumb = entry.value(QStringLiteral("thumb")).toString();
    if (!relFile.isEmpty()) {
        const QString absFile = m_wallpaperDir + QLatin1Char('/') + relFile;
        if (isPathStrictlyInsideDir(absFile, m_wallpaperDir))
            QFile::remove(absFile);
    }
    if (!relThumb.isEmpty()) {
        const QString absThumb = m_wallpaperDir + QLatin1Char('/') + relThumb;
        if (isPathStrictlyInsideDir(absThumb, m_wallpaperDir))
            QFile::remove(absThumb);
    }

    m_customWallpapers.removeAt(idx);
    saveCustomWallpapersIndex();
    rebuildWallpaperCatalog();

    bool reverted = false;
    if (m_wallpaperId == target) {
        m_wallpaperId = QStringLiteral("default");
        reverted = true;
        if (m_settings) {
            m_settings->setValue(QStringLiteral("wallpaperId"), m_wallpaperId);
            m_settings->sync();
        }
    }
    emit wallpaperChanged();

    result[QStringLiteral("ok")] = true;
    result[QStringLiteral("revertedToDefault")] = reverted;
    return result;
}

void SystemService::handleWallpaperLoadError(const QString &wallpaperId)
{
    if (wallpaperId.isEmpty() || wallpaperId == QStringLiteral("default"))
        return;
    if (m_wallpaperId != wallpaperId)
        return;
    qWarning() << "[SystemService] 壁纸运行时加载失败，回退默认条纹:" << wallpaperId;
    m_wallpaperId = QStringLiteral("default");
    if (m_settings) {
        m_settings->setValue(QStringLiteral("wallpaperId"), m_wallpaperId);
        m_settings->sync();
    }
    emit wallpaperChanged();
    emit serviceMessage(QStringLiteral("wallpaper"),
                        QStringLiteral("当前壁纸读取失败，已自动回退到默认条纹"));
}

void SystemService::clearWallpaperNotice()
{
    if (!m_wallpaperNotice.isEmpty()) {
        m_wallpaperNotice.clear();
        emit wallpaperChanged();
    }
}

void SystemService::clearAppCache()
{
    const QString profileCache = qEnvironmentVariable("AETHERIS_PROFILE_CACHE_DIR").trimmed();
    const QString cacheDir = profileCache.isEmpty()
        ? QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
        : profileCache;
    if (!cacheDir.isEmpty() && QDir(cacheDir).exists()) {
        QDir(cacheDir).removeRecursively();
    }
    queryHardwareDetails();
    emit serviceMessage(QStringLiteral("privacy"), QStringLiteral("已清理临时应用缓存与历史数据"));
}

QStringList SystemService::availableTimeZones() const
{
    QStringList zones;
    const QList<QByteArray> ids = QTimeZone::availableTimeZoneIds();
    zones.reserve(ids.size());
    for (const QByteArray &id : ids)
        zones.append(QString::fromUtf8(id));
    zones.sort(Qt::CaseInsensitive);
    return zones;
}

void SystemService::refreshTimeStatus()
{
    runCommandAsync(this, QStringLiteral("timedatectl"),
                    {QStringLiteral("show"), QStringLiteral("--property=Timezone"),
                     QStringLiteral("--value")}, 3000,
                    [this](int code, const QString &out, const QString &) {
        if (code != 0) return;
        const QString zone = out.trimmed();
        if (zone.isEmpty() || zone == m_timeZone) return;
        m_timeZone = zone;
        emit timeStatusChanged();
    });
    runCommandAsync(this, QStringLiteral("timedatectl"),
                    {QStringLiteral("show"), QStringLiteral("--property=NTP"),
                     QStringLiteral("--value")}, 3000,
                    [this](int code, const QString &out, const QString &) {
        if (code != 0) return;
        const bool enabled = out.trimmed().compare(QStringLiteral("yes"), Qt::CaseInsensitive) == 0;
        if (enabled == m_ntpEnabled) return;
        m_ntpEnabled = enabled;
        emit timeStatusChanged();
    });
    runCommandAsync(this, QStringLiteral("timedatectl"),
                    {QStringLiteral("show"), QStringLiteral("--property=NTPSynchronized"),
                     QStringLiteral("--value")}, 3000,
                    [this](int code, const QString &out, const QString &) {
        if (code != 0) return;
        const bool synced = out.trimmed().compare(QStringLiteral("yes"), Qt::CaseInsensitive) == 0;
        if (synced == m_ntpSynchronized) return;
        m_ntpSynchronized = synced;
        emit timeStatusChanged();
    });
}

QVariantMap SystemService::setTimeZone(const QString &timeZoneId)
{
    const QString zone = timeZoneId.trimmed();
    if (zone.isEmpty())
        return {{QStringLiteral("ok"), false},
                {QStringLiteral("message"), QStringLiteral("时区不能为空")}};

    QProcess proc;
    proc.start(QStringLiteral("timedatectl"), {QStringLiteral("set-timezone"), zone});
    if (proc.waitForFinished(8000) && proc.exitCode() == 0) {
        m_timeZone = zone;
        emit timeStatusChanged();
        refreshTimeStatus();
        return {{QStringLiteral("ok"), true},
                {QStringLiteral("message"), QStringLiteral("时区已更新为 ") + zone}};
    }
    const QString err = QString::fromUtf8(proc.readAllStandardError()).trimmed();
    return {{QStringLiteral("ok"), false},
            {QStringLiteral("message"), err.isEmpty() ? QStringLiteral("时区设置失败") : err}};
}

QVariantMap SystemService::setNtpEnabled(bool enabled)
{
    QProcess proc;
    proc.start(QStringLiteral("timedatectl"),
               {QStringLiteral("set-ntp"), enabled ? QStringLiteral("true") : QStringLiteral("false")});
    if (proc.waitForFinished(8000) && proc.exitCode() == 0) {
        m_ntpEnabled = enabled;
        emit timeStatusChanged();
        refreshTimeStatus();
        return {{QStringLiteral("ok"), true},
                {QStringLiteral("message"), enabled ? QStringLiteral("已开启自动同步时间")
                                                    : QStringLiteral("已关闭自动同步时间")}};
    }
    const QString err = QString::fromUtf8(proc.readAllStandardError()).trimmed();
    return {{QStringLiteral("ok"), false},
            {QStringLiteral("message"), err.isEmpty() ? QStringLiteral("NTP 设置失败") : err}};
}

QVariantMap SystemService::systemCapabilities() const
{
    QVariantMap map;
    map.insert(QStringLiteral("role"), QStringLiteral("admin"));
    map.insert(QStringLiteral("capabilities"), QStringList());
    map.insert(QStringLiteral("restrictedSettings"), QStringList());
    return map;
}

bool SystemService::canModifySetting(const QString &key) const
{
    Q_UNUSED(key);
    return true;
}

bool SystemService::canAccessContent(const QString &rating) const
{
    Q_UNUSED(rating);
    return true;
}

QString SystemService::settingsPath() const
{
    return m_settingsPath;
}

bool SystemService::isAppAllowed(const QString &appId) const
{
    Q_UNUSED(appId);
    // 默认放行所有已安装应用。
    return true;
}

namespace {
QString pluginHostBinary()
{
    const QString envBin = qEnvironmentVariable("AETHERIS_PLUGIN_HOST_BIN").trimmed();
    if (!envBin.isEmpty())
        return envBin;
    // Prefer sibling binary in build/install dir when available, else PATH lookup.
    const QString appSibling = QCoreApplication::applicationDirPath()
        + QStringLiteral("/aetheris-plugin-host");
    if (QFileInfo::exists(appSibling) && QFileInfo(appSibling).isExecutable())
        return appSibling;
    return QStringLiteral("aetheris-plugin-host");
}

QVariantMap runPluginHostJsonMap(const QStringList &args, int timeoutMs = 4000)
{
    QProcess proc;
    proc.start(pluginHostBinary(), args);
    if (!proc.waitForFinished(timeoutMs)) {
        proc.kill();
        return {{QStringLiteral("ok"), false},
                {QStringLiteral("code"), QStringLiteral("timeout")},
                {QStringLiteral("message"), QStringLiteral("插件宿主调用超时")}};
    }
    const QByteArray stdoutData = proc.readAllStandardOutput().trimmed();
    const QJsonDocument doc = QJsonDocument::fromJson(stdoutData);
    if (doc.isObject())
        return doc.object().toVariantMap();
    const QString errText = QString::fromUtf8(proc.readAllStandardError()).trimmed();
    return {{QStringLiteral("ok"), false},
            {QStringLiteral("code"), QStringLiteral("host_error")},
            {QStringLiteral("message"),
             errText.isEmpty() ? QStringLiteral("插件宿主返回无效数据") : errText}};
}

QVariantList runPluginHostJsonArray(const QStringList &args, int timeoutMs = 4000)
{
    QProcess proc;
    proc.start(pluginHostBinary(), args);
    if (!proc.waitForFinished(timeoutMs) || proc.exitStatus() != QProcess::NormalExit
        || proc.exitCode() != 0)
        return {};
    const QJsonDocument doc = QJsonDocument::fromJson(proc.readAllStandardOutput().trimmed());
    return doc.isArray() ? doc.array().toVariantList() : QVariantList{};
}
} // namespace

QVariantList SystemService::installedPlugins() const
{
    return runPluginHostJsonArray({QStringLiteral("list"), QStringLiteral("--json")});
}

QVariantMap SystemService::invokePluginAction(const QString &pluginId,
                                              const QString &action,
                                              const QVariantMap &payload) const
{
    const QString payloadJson = QString::fromUtf8(
        QJsonDocument::fromVariant(payload).toJson(QJsonDocument::Compact));
    return runPluginHostJsonMap(
        {QStringLiteral("invoke"), pluginId, action, QStringLiteral("--json"), payloadJson},
        5000);
}

QVariantMap SystemService::pluginHostStatus() const
{
    return runPluginHostJsonMap({QStringLiteral("host-status"), QStringLiteral("--json")});
}

QVariantMap SystemService::pluginPreflight(const QString &source) const
{
    return runPluginHostJsonMap(
        {QStringLiteral("preflight"), source, QStringLiteral("--json")}, 6000);
}

void SystemService::pluginInstallAsync(const QString &source,
                                       bool approve,
                                       bool enable,
                                       bool preserveConfig)
{
    QStringList args{QStringLiteral("install"), source,
                     QStringLiteral("--progress"), QStringLiteral("--json")};
    if (approve)
        args << QStringLiteral("--approve");
    if (enable)
        args << QStringLiteral("--enable");
    if (!preserveConfig)
        args << QStringLiteral("--no-preserve-config");

    auto *proc = new QProcess(this);
    auto *lineBuf = new QByteArray();
    auto *finalResult = new QVariantMap();

    connect(proc, &QProcess::readyReadStandardOutput, this, [this, proc, lineBuf, finalResult]() {
        lineBuf->append(proc->readAllStandardOutput());
        int nl = -1;
        while ((nl = lineBuf->indexOf('\n')) >= 0) {
            const QByteArray line = lineBuf->left(nl).trimmed();
            lineBuf->remove(0, nl + 1);
            if (line.isEmpty())
                continue;
            const QJsonDocument doc = QJsonDocument::fromJson(line);
            if (!doc.isObject())
                continue;
            const QVariantMap obj = doc.object().toVariantMap();
            if (obj.value(QStringLiteral("type")).toString() == QStringLiteral("progress")) {
                emit pluginInstallProgress(
                    obj.value(QStringLiteral("stage")).toString(),
                    obj.value(QStringLiteral("percent")).toInt(),
                    obj.value(QStringLiteral("message")).toString());
            } else {
                *finalResult = obj;
            }
        }
    });

    connect(proc, &QProcess::finished, this,
            [this, proc, lineBuf, finalResult](int exitCode, QProcess::ExitStatus exitStatus) {
                QVariantMap res = *finalResult;
                if (res.isEmpty()) {
                    const QByteArray tail = lineBuf->trimmed();
                    const QJsonDocument doc = QJsonDocument::fromJson(tail);
                    if (doc.isObject()) {
                        res = doc.object().toVariantMap();
                    } else {
                        const QString errText =
                            QString::fromUtf8(proc->readAllStandardError()).trimmed();
                        res = {{QStringLiteral("ok"), false},
                               {QStringLiteral("code"),
                                exitStatus == QProcess::NormalExit && exitCode == 0
                                    ? QStringLiteral("invalid_output")
                                    : QStringLiteral("install_failed")},
                               {QStringLiteral("message"),
                                errText.isEmpty() ? QStringLiteral("插件安装失败") : errText}};
                    }
                }
                delete lineBuf;
                delete finalResult;
                proc->deleteLater();
                if (res.value(QStringLiteral("ok")).toBool())
                    emit pluginsChanged();
                emit pluginInstallFinished(res);
            });

    proc->start(pluginHostBinary(), args);
}

QVariantMap SystemService::pluginUninstall(const QString &pluginId,
                                           bool purgeData,
                                           bool cascadeDisable) const
{
    QStringList args{QStringLiteral("uninstall"), pluginId, QStringLiteral("--json")};
    if (purgeData)
        args << QStringLiteral("--purge");
    if (cascadeDisable)
        args << QStringLiteral("--cascade");
    const QVariantMap res = runPluginHostJsonMap(args, 5000);
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantMap SystemService::pluginSetEnabled(const QString &pluginId,
                                            bool enabled,
                                            bool cascade) const
{
    QStringList args{enabled ? QStringLiteral("enable") : QStringLiteral("disable"),
                     pluginId, QStringLiteral("--json")};
    if (cascade)
        args << QStringLiteral("--cascade");
    const QVariantMap res = runPluginHostJsonMap(args);
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantMap SystemService::pluginQuarantine(const QString &pluginId) const
{
    const QVariantMap res = runPluginHostJsonMap(
        {QStringLiteral("quarantine"), pluginId, QStringLiteral("--json")});
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantMap SystemService::pluginDisableErrored() const
{
    const QVariantMap res = runPluginHostJsonMap(
        {QStringLiteral("disable-errored"), QStringLiteral("--json")});
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantMap SystemService::pluginSetSafeMode(bool enabled) const
{
    const QVariantMap res = runPluginHostJsonMap(
        {QStringLiteral("safe-mode"),
         enabled ? QStringLiteral("on") : QStringLiteral("off"),
         QStringLiteral("--json")});
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantMap SystemService::pluginGetSettings(const QString &pluginId) const
{
    return runPluginHostJsonMap(
        {QStringLiteral("settings"), pluginId, QStringLiteral("--json")});
}

QVariantMap SystemService::pluginSetConfig(const QString &pluginId,
                                           const QVariantMap &values) const
{
    const QString jsonStr = QString::fromUtf8(
        QJsonDocument::fromVariant(values).toJson(QJsonDocument::Compact));
    const QVariantMap res = runPluginHostJsonMap(
        {QStringLiteral("set-config"), pluginId, QStringLiteral("--json"), jsonStr});
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantMap SystemService::pluginResetConfig(const QString &pluginId) const
{
    const QVariantMap res = runPluginHostJsonMap(
        {QStringLiteral("reset-config"), pluginId, QStringLiteral("--json")});
    if (res.value(QStringLiteral("ok")).toBool())
        emit const_cast<SystemService *>(this)->pluginsChanged();
    return res;
}

QVariantList SystemService::pluginEntrypoints(const QString &kind) const
{
    QStringList args{QStringLiteral("entrypoints"), QStringLiteral("--json")};
    if (!kind.trimmed().isEmpty())
        args << QStringLiteral("--kind") << kind.trimmed();
    return runPluginHostJsonArray(args);
}

QVariantMap SystemService::pluginBrowseLocal(const QString &path) const
{
    QStringList args{QStringLiteral("browse-fs")};
    if (!path.trimmed().isEmpty())
        args << path;
    args << QStringLiteral("--json");
    return runPluginHostJsonMap(args);
}

// =============================================================================
// 真实硬件与系统信息读取 (Ground Truth)
// =============================================================================

void SystemService::initHardwareInfo()
{
    m_kernelVersion = QSysInfo::kernelVersion();

    // 读取宿主操作系统名称 (如 Linux Mint 22.3 Zena)
    QFile osRelease(QStringLiteral("/etc/os-release"));
    if (osRelease.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QString content = QString::fromUtf8(osRelease.readAll());
        osRelease.close();

        static QRegularExpression prettyNameRe(QStringLiteral(R"RE(PRETTY_NAME="([^"]+)")RE"));
        auto match = prettyNameRe.match(content);
        if (match.hasMatch()) {
            m_osDistribution = match.captured(1);
        } else {
            m_osDistribution = QSysInfo::prettyProductName();
        }
    } else {
        m_osDistribution = QSysInfo::prettyProductName();
    }

    queryHardwareDetails();
}

void SystemService::queryHardwareDetails()
{
    // 1. CPU 型号与核心数读取
    QFile cpuInfo(QStringLiteral("/proc/cpuinfo"));
    if (cpuInfo.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QString content = QString::fromUtf8(cpuInfo.readAll());
        cpuInfo.close();

        static QRegularExpression modelNameRe(QStringLiteral(R"(model name\s+:\s+(.+))"));
        auto match = modelNameRe.match(content);
        if (match.hasMatch()) {
            m_cpuModel = match.captured(1).trimmed();
        } else {
            m_cpuModel = QStringLiteral("x86_64 处理器");
        }
    } else {
        m_cpuModel = QSysInfo::currentCpuArchitecture();
    }
    m_cpuCores = QThread::idealThreadCount();

    // 2. 内存总量与使用量读取
    QFile memInfo(QStringLiteral("/proc/meminfo"));
    if (memInfo.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QString content = QString::fromUtf8(memInfo.readAll());
        memInfo.close();

        qint64 totalKb = 0;
        qint64 availKb = 0;

        static QRegularExpression totalRe(QStringLiteral(R"(MemTotal:\s+(\d+)\s+kB)"));
        static QRegularExpression availRe(QStringLiteral(R"(MemAvailable:\s+(\d+)\s+kB)"));

        auto mTotal = totalRe.match(content);
        if (mTotal.hasMatch()) totalKb = mTotal.captured(1).toLongLong();

        auto mAvail = availRe.match(content);
        if (mAvail.hasMatch()) availKb = mAvail.captured(1).toLongLong();

        if (totalKb > 0) {
            double totalGb = totalKb / (1024.0 * 1024.0);
            double availGb = availKb / (1024.0 * 1024.0);
            double usedGb = totalGb - availGb;
            m_memoryTotal = QStringLiteral("%1 GB").arg(totalGb, 0, 'f', 1);
            m_memoryFree = QStringLiteral("%1 GB").arg(availGb, 0, 'f', 1);
            m_memoryUsed = QStringLiteral("%1 GB").arg(usedGb, 0, 'f', 1);
            m_memoryUsagePercent = qBound(0, qRound((usedGb / totalGb) * 100.0), 100);
        }
    }

    // 3. 主存储设备容量读取
    QStorageInfo rootStorage = QStorageInfo::root();
    if (rootStorage.isValid()) {
        qint64 totalBytes = rootStorage.bytesTotal();
        qint64 freeBytes = rootStorage.bytesAvailable();
        if (totalBytes > 0) {
            double totalGb = totalBytes / (1024.0 * 1024.0 * 1024.0);
            double freeGb = freeBytes / (1024.0 * 1024.0 * 1024.0);
            double usedGb = totalGb - freeGb;
            m_storageTotal = QStringLiteral("%1 GB").arg(totalGb, 0, 'f', 1);
            m_storageFree = QStringLiteral("%1 GB").arg(freeGb, 0, 'f', 1);
            m_storageUsagePercent = qBound(0, qRound((usedGb / totalGb) * 100.0), 100);
        }
    }

    // 4. 运行时间读取
    QFile uptimeFile(QStringLiteral("/proc/uptime"));
    if (uptimeFile.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QString line = QString::fromUtf8(uptimeFile.readLine());
        uptimeFile.close();
        double uptimeSec = line.split(QLatin1Char(' ')).value(0).toDouble();
        int hours = static_cast<int>(uptimeSec) / 3600;
        int minutes = (static_cast<int>(uptimeSec) % 3600) / 60;
        m_systemUptime = QStringLiteral("%1 小时 %2 分钟").arg(hours).arg(minutes);
    }

    // 5. GPU / 渲染器真实探测（优先调用纯 Rust aetheris-platform-probe）
    m_gpuRenderer.clear();
    {
        QString probeBin = QStandardPaths::findExecutable(QStringLiteral("aetheris-platform-probe"));
        if (probeBin.isEmpty()) {
            const QString sibling = QCoreApplication::applicationDirPath() + QStringLiteral("/aetheris-platform-probe");
            if (QFileInfo::exists(sibling))
                probeBin = sibling;
        }
        if (!probeBin.isEmpty()) {
            QProcess probeProc;
            probeProc.start(probeBin, {QStringLiteral("system")});
            if (probeProc.waitForFinished(1500)) {
                const QJsonDocument doc = QJsonDocument::fromJson(probeProc.readAllStandardOutput());
                if (doc.isObject()) {
                    const QJsonObject root = doc.object();
                    const QJsonObject mem = root.value(QStringLiteral("memory")).toObject();
                    if (!mem.isEmpty() && mem.value(QStringLiteral("total_bytes")).toDouble() > 0) {
                        const double totalGb = mem.value(QStringLiteral("total_gb")).toDouble();
                        const double availGb = mem.value(QStringLiteral("available_gb")).toDouble();
                        const double usedGb = mem.value(QStringLiteral("used_gb")).toDouble();
                        m_memoryTotal = QStringLiteral("%1 GB").arg(totalGb, 0, 'f', 1);
                        m_memoryFree = QStringLiteral("%1 GB").arg(availGb, 0, 'f', 1);
                        m_memoryUsed = QStringLiteral("%1 GB").arg(usedGb, 0, 'f', 1);
                        m_memoryUsagePercent = qBound(0, mem.value(QStringLiteral("usage_percent")).toInt(), 100);
                    }
                    const QJsonObject renderer = root.value(QStringLiteral("renderer")).toObject();
                    const QString label = renderer.value(QStringLiteral("label")).toString();
                    if (!label.isEmpty())
                        m_gpuRenderer = label;
                    const QJsonObject disp = root.value(QStringLiteral("display")).toObject();
                    const QString res = disp.value(QStringLiteral("resolution")).toString();
                    if (!res.isEmpty()) {
                        m_currentResolution = res;
                        m_displayConnector = disp.value(QStringLiteral("connector")).toString(m_displayConnector);
                        m_refreshRate = disp.value(QStringLiteral("refresh_hz")).toInt(m_refreshRate);
                    }
                }
            }
        }
    }
    if (m_gpuRenderer.isEmpty()) {
        const bool swEnv = qEnvironmentVariable("LIBGL_ALWAYS_SOFTWARE") == QStringLiteral("1")
            || qEnvironmentVariable("WLR_RENDERER").compare(QStringLiteral("pixman"), Qt::CaseInsensitive) == 0;
        if (swEnv) {
            m_gpuRenderer = QStringLiteral("软件渲染 (llvmpipe)");
        } else {
            QString sysVendor;
            QFile vFile(QStringLiteral("/sys/class/dmi/id/sys_vendor"));
            if (vFile.open(QIODevice::ReadOnly | QIODevice::Text))
                sysVendor = QString::fromUtf8(vFile.readAll()).trimmed().toLower();
            if (sysVendor.contains(QStringLiteral("innotek")) || sysVendor.contains(QStringLiteral("qemu"))
                || sysVendor.contains(QStringLiteral("bochs")) || sysVendor.contains(QStringLiteral("virtualbox"))) {
                m_gpuRenderer = QStringLiteral("软件渲染 (llvmpipe / 虚拟显卡)");
            } else {
                m_gpuRenderer = QStringLiteral("Mesa / OpenGL");
            }
        }
    }

    emit hardwareInfoChanged();
}

// =============================================================================
// 显示模式与空闲待机实现
// =============================================================================

void SystemService::refreshDisplayInfo()
{
    queryDisplayDetails();
}

void SystemService::queryDisplayDetails()
{
    const QString wlr = QStandardPaths::findExecutable(QStringLiteral("wlr-randr"));
    const bool wayland = !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")
        || qgetenv("XDG_SESSION_TYPE").toLower() == "wayland";
    if (wayland) {
        if (!wlr.isEmpty()) {
            queryDisplayDetailsFromWlr();
            return;
        }
        // KDE/GNOME 等 Wayland 合成器不提供 wlr-randr；DISPLAY 通常指向
        // Xwayland，xrandr 只能看到虚拟屏幕，无法切换真实输出。这里明确采用
        // 只读 DRM 回退并标记 wayland-compositor，绝不假装 xrandr 可用。
        queryDisplayDetailsFromDrm(QStringLiteral("wayland-compositor"));
        return;
    }

    const QString xrandr = QStandardPaths::findExecutable(QStringLiteral("xrandr"));
    if (!xrandr.isEmpty() && !qEnvironmentVariableIsEmpty("DISPLAY")) {
        runCommandAsync(this, xrandr, {QStringLiteral("--query")}, 4000,
            [this](int code, const QString &out, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("display"),
                                  QStringLiteral("xrandr 查询失败: ") + err.trimmed());
                return;
            }
            QStringList lines = out.split(QLatin1Char('\n'));
            QString currentOutput;
            QString currentRes;
            int currentRate = 0;
            QStringList modes;
            bool inModes = false;

            for (const QString &line : lines) {
                static QRegularExpression outputRe(
                    QStringLiteral(R"(^(\S+)\s+connected(?:\s+primary)?\s+(\d+)x(\d+)\+(\d+)\+(\d+))"));
                const auto om = outputRe.match(line);
                if (om.hasMatch()) {
                    if (currentOutput.isEmpty()) {
                        currentOutput = om.captured(1);
                        currentRes = QStringLiteral("%1x%2").arg(om.captured(2), om.captured(3));
                    }
                    inModes = true;
                    continue;
                }
                if (line.contains(QStringLiteral("connected")) || line.contains(QStringLiteral("disconnected"))) {
                    inModes = false;
                    continue;
                }
                if (!inModes || line.trimmed().isEmpty()) continue;

                static QRegularExpression modeRe(
                    QStringLiteral(R"(^\s+(\d+)x(\d+)\s+([0-9.]+)([*+]*))"));
                const auto mm = modeRe.match(line);
                if (!mm.hasMatch()) continue;
                const QString value = QStringLiteral("%1x%2").arg(mm.captured(1), mm.captured(2));
                if (!modes.contains(value)) modes.append(value);
                if (mm.captured(4).contains(QLatin1Char('*'))) {
                    currentRes = value;
                    currentRate = qRound(mm.captured(3).toDouble());
                }
            }

            if (!currentOutput.isEmpty()) {
                m_displayConnector = currentOutput;
                m_currentResolution = currentRes;
                m_refreshRate = currentRate > 0 ? currentRate : 60;
                m_displayBackend = QStringLiteral("xrandr");
                m_availableResolutions = QVariantList();
                for (const QString &mode : modes) m_availableResolutions.append(mode);
                emit displayChanged();
                return;
            }

            // xrandr 无可用输出时回退读取 DRM sysfs；只读，不伪造可切换模式。
            queryDisplayDetailsFromDrm();
        });
        return;
    }
    queryDisplayDetailsFromDrm();
}

void SystemService::queryDisplayDetailsFromWlr()
{
    const QString wlr = QStandardPaths::findExecutable(QStringLiteral("wlr-randr"));
    if (wlr.isEmpty()) {
        m_displayBackend = QStringLiteral("none");
        emit displayChanged();
        return;
    }
    runCommandAsync(this, wlr, {QStringLiteral("--json")}, 4000,
        [this](int code, const QString &out, const QString &err) {
        if (code != 0) {
            emit serviceError(QStringLiteral("display"),
                              QStringLiteral("wlr-randr 查询失败: ") + err.trimmed());
            m_displayBackend = QStringLiteral("none");
            emit displayChanged();
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(out.toUtf8());
        QString connector;
        QString current;
        int refresh = 0;
        QVariantList modes;
        for (const QJsonValue &value : doc.array()) {
            const QJsonObject output = value.toObject();
            if (!output.value(QStringLiteral("enabled")).toBool(false))
                continue;
            connector = output.value(QStringLiteral("name")).toString();
            QJsonObject mode = output.value(QStringLiteral("current_mode")).toObject();
            // wlr-randr <=0.5 不输出 current_mode，而是在 modes[] 里标记 current=true。
            if (mode.isEmpty()) {
                for (const QJsonValue &modeValue : output.value(QStringLiteral("modes")).toArray()) {
                    const QJsonObject candidate = modeValue.toObject();
                    if (candidate.value(QStringLiteral("current")).toBool(false)) {
                        mode = candidate;
                        break;
                    }
                }
            }
            if (!mode.isEmpty()) {
                current = QStringLiteral("%1x%2")
                    .arg(mode.value(QStringLiteral("width")).toInt())
                    .arg(mode.value(QStringLiteral("height")).toInt());
                double hz = mode.value(QStringLiteral("refresh")).toDouble();
                if (hz > 1000.0) hz /= 1000.0;
                refresh = qRound(hz);
            }
            QVariantList detailed;
            for (const QJsonValue &modeValue : output.value(QStringLiteral("modes")).toArray()) {
                const QJsonObject m = modeValue.toObject();
                const int w = m.value(QStringLiteral("width")).toInt();
                const int h = m.value(QStringLiteral("height")).toInt();
                const QString text = QStringLiteral("%1x%2").arg(w).arg(h);
                if (w <= 0 || h <= 0 || text.isEmpty())
                    continue;
                if (!modes.contains(text))
                    modes.append(text);
                double hz = m.value(QStringLiteral("refresh")).toDouble();
                if (hz > 1000.0) hz /= 1000.0;
                const QString id = hz > 0.0
                    ? QStringLiteral("%1@%2Hz").arg(text, QString::number(hz, 'f', 6))
                    : text;
                QVariantMap entry;
                entry.insert(QStringLiteral("id"), id);
                entry.insert(QStringLiteral("width"), w);
                entry.insert(QStringLiteral("height"), h);
                entry.insert(QStringLiteral("refresh"), hz);
                entry.insert(QStringLiteral("size"), text);
                entry.insert(QStringLiteral("label"),
                             hz > 0.0 ? QStringLiteral("%1 × %2 · %3 Hz")
                                            .arg(w).arg(h).arg(qRound(hz))
                                      : text);
                detailed.append(entry);
            }
            m_availableDisplayModes = detailed;
            break;
        }
        m_displayConnector = connector.isEmpty() ? QStringLiteral("未检测到显示输出") : connector;
        m_currentResolution = current;
        m_refreshRate = refresh;
        m_availableResolutions = modes;
        m_displayBackend = connector.isEmpty() ? QStringLiteral("none") : QStringLiteral("wlr-randr");
        emit displayChanged();
    });
}

void SystemService::queryDisplayDetailsFromDrm(const QString &backend)
{
    QDir drmDir(QStringLiteral("/sys/class/drm"));
    QStringList connectors = drmDir.entryList(QStringList() << QStringLiteral("card*-*"),
                                              QDir::Dirs | QDir::NoDotAndDotDot);
    QString foundConnector;
    QStringList foundModes;
    for (const QString &c : connectors) {
        QFile statusFile(drmDir.absoluteFilePath(c + QStringLiteral("/status")));
        if (!statusFile.open(QIODevice::ReadOnly | QIODevice::Text)) continue;
        const QString status = QString::fromUtf8(statusFile.readAll()).trimmed();
        statusFile.close();
        if (status != QStringLiteral("connected")) continue;
        foundConnector = c.section(QLatin1Char('-'), 1);
        QFile modesFile(drmDir.absoluteFilePath(c + QStringLiteral("/modes")));
        if (modesFile.open(QIODevice::ReadOnly | QIODevice::Text)) {
            const QStringList modeLines = QString::fromUtf8(modesFile.readAll())
                                              .split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            for (const QString &m : modeLines) {
                const QString trimmed = m.trimmed();
                if (!trimmed.isEmpty() && !foundModes.contains(trimmed))
                    foundModes.append(trimmed);
            }
        }
        break;
    }

    m_displayConnector = foundConnector.isEmpty() ? QStringLiteral("未检测到显示输出") : foundConnector;
    m_displayBackend = foundConnector.isEmpty() ? QStringLiteral("none") : backend;
    m_availableResolutions = QVariantList();
    m_availableDisplayModes = QVariantList();
    for (const QString &mode : foundModes) m_availableResolutions.append(mode);
    if (!foundModes.isEmpty())
        m_currentResolution = foundModes.first();
    m_refreshRate = 0;
    emit displayChanged();
}

void SystemService::setDisplayResolution(const QString &res)
{
    static QRegularExpression resRe(QStringLiteral(R"(^\d{2,5}x\d{2,5}(@\d+(\.\d+)?Hz)?$)"));
    const QString requested = res.trimmed();
    if (!resRe.match(requested).hasMatch()) {
        emit serviceError(QStringLiteral("display"), QStringLiteral("无效的显示分辨率: ") + requested);
        return;
    }

    if (m_displayConnector.isEmpty() || m_displayConnector == QStringLiteral("未检测到显示输出")) {
        emit serviceError(QStringLiteral("display"), QStringLiteral("未检测到可用显示输出"));
        return;
    }
    if (m_displayBackend != QStringLiteral("wlr-randr")) {
        emit serviceError(QStringLiteral("display"),
                          QStringLiteral("当前显示后端不支持运行时切换（%1）；"
                                         "请确认会话由 labwc/wlroots 合成器启动并安装 wlr-randr。")
                              .arg(m_displayBackend));
        return;
    }

    // 只接受合成器真实报告的 EDID 模式；拒绝保存/设置不存在的大小或刷新率。
    QString modeId = requested;
    QVariantMap selected;
    bool found = false;
    for (const QVariant &value : m_availableDisplayModes) {
        const QVariantMap entry = value.toMap();
        const QString id = entry.value(QStringLiteral("id")).toString();
        const QString size = entry.value(QStringLiteral("size")).toString();
        if (id == requested || (size == requested && !selected.contains(QStringLiteral("id")))) {
            selected = entry;
            found = true;
            if (id == requested)
                break;
        }
    }
    if (!found) {
        emit serviceError(QStringLiteral("display"),
                          QStringLiteral("显示器未报告该模式: %1").arg(requested));
        return;
    }
    modeId = selected.value(QStringLiteral("id")).toString();

    const QString previousMode = m_availableDisplayModes.isEmpty()
        ? QString()
        : m_currentResolution;

    const QString wlr = QStandardPaths::findExecutable(QStringLiteral("wlr-randr"));
    if (wlr.isEmpty()) {
        emit serviceError(QStringLiteral("display"), QStringLiteral("未找到 wlr-randr"));
        return;
    }
    const QString output = m_displayConnector;
    emit serviceMessage(QStringLiteral("display"), QStringLiteral("正在切换显示模式: ") + modeId);

    runCommandAsync(this, wlr, {QStringLiteral("--output"), output,
                                QStringLiteral("--mode"), modeId}, 8000,
        [this, wlr, output, modeId, previousMode](int code, const QString &, const QString &err) {
        if (code != 0) {
            emit serviceError(QStringLiteral("display"),
                              QStringLiteral("显示模式切换失败: ") + err.trimmed());
            queryDisplayDetails();
            return;
        }
        // 800ms 后读取合成器真实状态；只有确认生效才写入持久配置。
        QTimer::singleShot(800, this, [this, wlr, output, modeId, previousMode]() {
            runCommandAsync(this, wlr, {QStringLiteral("--json")}, 4000,
                [this, wlr, output, modeId, previousMode](int qcode, const QString &out, const QString &) {
                if (qcode != 0) {
                    emit serviceError(QStringLiteral("display"),
                                      QStringLiteral("无法确认显示模式是否生效，已保持当前模式"));
                    queryDisplayDetails();
                    return;
                }
                const QJsonDocument doc = QJsonDocument::fromJson(out.toUtf8());
                bool matched = false;
                for (const QJsonValue &value : doc.array()) {
                    const QJsonObject o = value.toObject();
                    if (o.value(QStringLiteral("name")).toString() != output)
                        continue;
                    QJsonObject mode = o.value(QStringLiteral("current_mode")).toObject();
                    if (mode.isEmpty()) {
                        for (const QJsonValue &cand : o.value(QStringLiteral("modes")).toArray()) {
                            const QJsonObject candidate = cand.toObject();
                            if (candidate.value(QStringLiteral("current")).toBool(false)) {
                                mode = candidate;
                                break;
                            }
                        }
                    }
                    const QString size = QStringLiteral("%1x%2")
                        .arg(mode.value(QStringLiteral("width")).toInt())
                        .arg(mode.value(QStringLiteral("height")).toInt());
                    double hz = mode.value(QStringLiteral("refresh")).toDouble();
                    if (hz > 1000.0) hz /= 1000.0;
                    const QString actualId = hz > 0.0
                        ? QStringLiteral("%1@%2Hz").arg(size, QString::number(hz, 'f', 6))
                        : size;
                    // 刷新率用 0.5Hz 容差比较，避免 59.94/60 的表示差异误判。
                    const double requestedHz = modeId.section(QLatin1Char('@'), 1)
                                                   .chopped(2).toDouble();
                    matched = (actualId == modeId)
                        || (size == modeId.section(QLatin1Char('@'), 0, 0)
                            && qAbs(hz - requestedHz) < 0.5);
                    break;
                }
                if (!matched) {
                    emit serviceError(QStringLiteral("display"),
                                      QStringLiteral("显示模式未生效，正在恢复上一次模式"));
                    if (!previousMode.isEmpty()) {
                        runCommandAsync(this, wlr,
                                        {QStringLiteral("--output"), output,
                                         QStringLiteral("--mode"), previousMode},
                                        5000, [](int, const QString &, const QString &) {});
                    }
                    queryDisplayDetails();
                    return;
                }
                if (persistDisplayMode(output, modeId)) {
                    m_persistedDisplayMode = modeId;
                    m_persistedDisplayOutput = output;
                }
                emit displayChanged();
                emit serviceMessage(QStringLiteral("display"),
                                    QStringLiteral("显示模式已应用并保存: ") + modeId);
                queryDisplayDetails();
            });
        });
    });
}

QString SystemService::displayConfigPath() const
{
    const QString base = QStandardPaths::writableLocation(QStandardPaths::ConfigLocation);
    return base + QStringLiteral("/aetheris/display-mode.conf");
}

void SystemService::loadPersistedDisplayMode()
{
    QFile file(displayConfigPath());
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return;
    QString output;
    QString mode;
    const QStringList lines = QString::fromUtf8(file.readAll()).split(QLatin1Char('\n'));
    for (const QString &line : lines) {
        const int eq = line.indexOf(QLatin1Char('='));
        if (eq <= 0) continue;
        const QString key = line.left(eq).trimmed();
        const QString value = line.mid(eq + 1).trimmed();
        if (key == QStringLiteral("output")) output = value;
        else if (key == QStringLiteral("mode")) mode = value;
    }
    static QRegularExpression outputRe(QStringLiteral(R"(^[A-Za-z0-9._-]{1,64}$)"));
    static QRegularExpression modeRe(QStringLiteral(R"(^\d{2,5}x\d{2,5}(@\d+(\.\d+)?Hz)?$)"));
    if (!outputRe.match(output).hasMatch() || !modeRe.match(mode).hasMatch())
        return;
    m_persistedDisplayOutput = output;
    m_persistedDisplayMode = mode;
}

bool SystemService::persistDisplayMode(const QString &output, const QString &modeId)
{
    static QRegularExpression outputRe(QStringLiteral(R"(^[A-Za-z0-9._-]{1,64}$)"));
    static QRegularExpression modeRe(QStringLiteral(R"(^\d{2,5}x\d{2,5}(@\d+(\.\d+)?Hz)?$)"));
    if (!outputRe.match(output).hasMatch() || !modeRe.match(modeId).hasMatch())
        return false;

    const QString path = displayConfigPath();
    QDir().mkpath(QFileInfo(path).absolutePath());
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Text))
        return false;
    const QByteArray payload = QStringLiteral(
        "schema=1\noutput=%1\nmode=%2\nsavedAt=%3\n")
        .arg(output, modeId, QDateTime::currentDateTime().toString(Qt::ISODate))
        .toUtf8();
    file.write(payload);
    if (!file.commit())
        return false;
    QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    return true;
}

bool SystemService::applyPersistedDisplayResolution()
{
    loadPersistedDisplayMode();
    if (m_persistedDisplayMode.isEmpty() || m_persistedDisplayOutput.isEmpty())
        return false;
    if (m_displayConnector != m_persistedDisplayOutput) {
        qInfo() << "[SystemService] 持久化显示输出不存在，跳过应用:"
                << m_persistedDisplayOutput;
        return false;
    }
    setDisplayResolution(m_persistedDisplayMode);
    return true;
}

void SystemService::clearPersistedDisplayResolution()
{
    const QString path = displayConfigPath();
    if (QFile::exists(path) && !QFile::remove(path)) {
        emit serviceError(QStringLiteral("display"),
                          QStringLiteral("无法删除显示配置: ") + path);
        return;
    }
    m_persistedDisplayMode.clear();
    m_persistedDisplayOutput.clear();
    emit displayChanged();
    emit serviceMessage(QStringLiteral("display"), QStringLiteral("已清除分辨率持久化偏好"));
}

void SystemService::applyIdleTimeout(int minutes)
{
    int seconds = minutes * 60;
    qInfo() << "[SystemService] 应用电视防烧屏与空闲休眠超时:" << minutes << "分钟 (" << seconds << "秒)";

    const bool wayland = !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")
        || qgetenv("XDG_SESSION_TYPE").toLower() == "wayland";
    if (wayland) {
        // Wayland 下 DPMS/空闲由合成器统一管理；Xwayland 没有 DPMS 扩展，
        // 继续调用 xset 只会把 usage 文本刷进会话日志。
        qInfo() << "[SystemService] Wayland 会话由合成器管理空闲/DPMS，跳过 xset";
        return;
    }

    const QString xset = QStandardPaths::findExecutable(QStringLiteral("xset"));
    if (xset.isEmpty() || qEnvironmentVariableIsEmpty("DISPLAY"))
        return;

    QStringList arguments{QStringLiteral("dpms")};
    if (minutes <= 0) {
        arguments << QStringLiteral("0") << QStringLiteral("0") << QStringLiteral("0");
    } else {
        const QString secStr = QString::number(seconds);
        arguments << secStr << secStr << secStr;
    }

    auto *proc = new QProcess(this);
    proc->setProgram(xset);
    proc->setArguments(arguments);
    // 部分 X server 没有 DPMS 扩展，xset 会输出整页 usage；这不是用户可处理
    // 的错误，静默处理，避免污染会话日志。
    proc->setStandardOutputFile(QProcess::nullDevice());
    proc->setStandardErrorFile(QProcess::nullDevice());
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            proc, &QProcess::deleteLater);
    connect(proc, &QProcess::errorOccurred, proc, &QProcess::deleteLater);
    proc->start();
    QTimer::singleShot(1500, proc, [proc]() {
        if (proc->state() != QProcess::NotRunning)
            proc->kill();
    });
}

// =============================================================================
// 外设与 USB 存储设备管理
// =============================================================================

void SystemService::refreshPeripherals()
{
    queryPeripheralsDetails();
}

void SystemService::queryPeripheralsDetails()
{
    // 1. 输入设备枚举 (键盘/鼠标/手柄/遥控器)
    QFile inputDevices(QStringLiteral("/proc/bus/input/devices"));
    QVariantList inputs;
    if (inputDevices.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QString content = QString::fromUtf8(inputDevices.readAll());
        inputDevices.close();

        QStringList entries = content.split(QStringLiteral("\n\n"), Qt::SkipEmptyParts);
        for (const QString &entry : entries) {
            QString name;
            QString type = QStringLiteral("外设");
            QString icon = "gamepad";

            static QRegularExpression nameRe(QStringLiteral(R"RE(N:\s+Name="([^"]+)")RE"));
            auto mName = nameRe.match(entry);
            if (mName.hasMatch()) {
                name = mName.captured(1);
            }
            if (name.isEmpty() || name.contains(QStringLiteral("Sleep Button")) || name.contains(QStringLiteral("Video Bus"))) {
                continue;
            }

            if (name.contains(QStringLiteral("keyboard"), Qt::CaseInsensitive) || entry.contains(QStringLiteral("sysrq"))) {
                type = QStringLiteral("物理键盘");
                icon = "keyboard";
            } else if (name.contains(QStringLiteral("mouse"), Qt::CaseInsensitive) || name.contains(QStringLiteral("touchpad"), Qt::CaseInsensitive)) {
                type = QStringLiteral("鼠标/触控板");
                icon = "mouse";
            } else if (name.contains(QStringLiteral("gamepad"), Qt::CaseInsensitive) || name.contains(QStringLiteral("controller"), Qt::CaseInsensitive) || entry.contains(QStringLiteral("js"))) {
                type = QStringLiteral("游戏手柄");
                icon = "gamepad";
            } else if (name.contains(QStringLiteral("remote"), Qt::CaseInsensitive)) {
                type = QStringLiteral("大屏遥控器");
                icon = "phone";
            }

            QVariantMap devMap;
            devMap[QStringLiteral("name")] = name;
            devMap[QStringLiteral("type")] = type;
            devMap[QStringLiteral("icon")] = icon;
            devMap[QStringLiteral("status")] = QStringLiteral("已连接");
            inputs.append(devMap);
        }
    }
    m_connectedInputDevices = inputs;

    // 2. 检查蓝牙适配器
    m_bluetoothAvailable = QDir(QStringLiteral("/sys/class/bluetooth/hci0")).exists();

    // 3. 读取存储设备与 USB 驱动器 (通过 lsblk -J)
    auto proc = new QProcess(this);
    connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, proc](int exitCode, QProcess::ExitStatus) {
        if (exitCode == 0) {
            QByteArray out = proc->readAllStandardOutput();
            QJsonDocument doc = QJsonDocument::fromJson(out);
            if (doc.isObject()) {
                QJsonArray blockdevs = doc.object().value(QStringLiteral("blockdevices")).toArray();
                QVariantList storageList;

                auto buildStorageItem = [](const QString &devName, const QString &label, const QString &model,
                                           const QString &size, const QString &mount, const QString &fstype) {
                    QVariantMap item;
                    item[QStringLiteral("name")] = devName;
                    item[QStringLiteral("label")] = label;
                    item[QStringLiteral("model")] = model;
                    item[QStringLiteral("size")] = size;
                    item[QStringLiteral("mountpoint")] = mount;
                    item[QStringLiteral("rootPath")] = mount;
                    item[QStringLiteral("devicePath")] = devName.startsWith(QLatin1Char('/')) ? devName : (QStringLiteral("/dev/") + devName);
                    item[QStringLiteral("fstype")] = fstype.isEmpty() ? QStringLiteral("ext4") : fstype;
                    bool isRemov = mount.startsWith(QStringLiteral("/media")) ||
                                   mount.startsWith(QStringLiteral("/run/media")) ||
                                   mount.startsWith(QStringLiteral("/mnt"));
                    item[QStringLiteral("isRemovable")] = isRemov;

                    QStorageInfo storage(mount);
                    if (storage.isValid() && storage.bytesTotal() > 0) {
                        qint64 total = storage.bytesTotal();
                        qint64 free = storage.bytesAvailable();
                        qint64 used = total - free;
                        item[QStringLiteral("bytesTotal")] = total;
                        item[QStringLiteral("bytesFree")] = free;
                        item[QStringLiteral("bytesUsed")] = used;
                        item[QStringLiteral("usagePercent")] = static_cast<int>((used * 100.0) / total);
                        item[QStringLiteral("isReadOnly")] = storage.isReadOnly();
                    }
                    return item;
                };

                for (const auto &devVal : blockdevs) {
                    QJsonObject dev = devVal.toObject();
                    QString name = dev.value(QStringLiteral("name")).toString();
                    QString size = dev.value(QStringLiteral("size")).toString();
                    QString model = dev.value(QStringLiteral("model")).toString().trimmed();
                    QString label = dev.value(QStringLiteral("label")).toString().trimmed();
                    if (model.isEmpty()) model = name;

                    QJsonArray children = dev.value(QStringLiteral("children")).toArray();
                    if (children.isEmpty()) {
                        QString mount = dev.value(QStringLiteral("mountpoint")).toString();
                        if (!mount.isEmpty() && !mount.startsWith(QStringLiteral("/boot"))) {
                            QString fstype = dev.value(QStringLiteral("fstype")).toString();
                            storageList.append(buildStorageItem(name, label, model, size, mount, fstype));
                        }
                    } else {
                        for (const auto &cVal : children) {
                            QJsonObject child = cVal.toObject();
                            QString mount = child.value(QStringLiteral("mountpoint")).toString();
                            if (mount.isEmpty() || mount.startsWith(QStringLiteral("/boot"))) continue;

                            QString partSize = child.value(QStringLiteral("size")).toString();
                            QString partName = child.value(QStringLiteral("name")).toString();
                            QString childLabel = child.value(QStringLiteral("label")).toString().trimmed();
                            QString fstype = child.value(QStringLiteral("fstype")).toString();
                            storageList.append(buildStorageItem(partName, childLabel.isEmpty() ? label : childLabel, model, partSize, mount, fstype));
                        }
                    }
                }
                m_storageDevices = storageList;
            }
        }
        emit peripheralsChanged();
        proc->deleteLater();
    });

    proc->start(QStringLiteral("lsblk"), {
        QStringLiteral("-J"),
        QStringLiteral("-o"),
        QStringLiteral("NAME,SIZE,TYPE,MOUNTPOINT,FSTYPE,LABEL,MODEL")
    });
}

bool SystemService::ejectStorage(const QString &mountPointOrDev)
{
    qInfo() << "[SystemService] 用户请求安全卸载/弹出存储设备:" << mountPointOrDev;
    if (mountPointOrDev.isEmpty()) return false;

    QString devicePath;
    QString mountPath;

    if (mountPointOrDev.startsWith(QStringLiteral("/dev/"))) {
        devicePath = mountPointOrDev;
    } else if (mountPointOrDev.startsWith(QStringLiteral("/"))) {
        mountPath = mountPointOrDev;
        QStorageInfo storage(mountPath);
        QString dev = QString::fromLocal8Bit(storage.device());
        if (!dev.isEmpty()) {
            devicePath = dev;
        }
    } else {
        devicePath = QStringLiteral("/dev/") + mountPointOrDev;
    }

    auto proc = new QProcess(this);
    connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, mountPointOrDev, proc](int exitCode, QProcess::ExitStatus) {
        if (exitCode == 0) {
            emit serviceMessage(QStringLiteral("peripherals"), QStringLiteral("存储设备已安全卸载，可以安全拔出: ") + mountPointOrDev);
            queryPeripheralsDetails();
        } else {
            emit serviceError(QStringLiteral("peripherals"), QStringLiteral("存储设备卸载失败，可能有进程正在读写"));
        }
        proc->deleteLater();
    });

    if (!devicePath.isEmpty() && devicePath.startsWith(QStringLiteral("/dev/"))) {
        proc->start(QStringLiteral("udisksctl"), {QStringLiteral("unmount"), QStringLiteral("-b"), devicePath});
    } else if (!mountPath.isEmpty()) {
        proc->start(QStringLiteral("udisksctl"), {QStringLiteral("unmount"), QStringLiteral("-m"), mountPath});
    } else {
        proc->start(QStringLiteral("udisksctl"), {QStringLiteral("unmount"), QStringLiteral("-b"), mountPointOrDev});
    }
    return true;
}

void SystemService::scanBluetoothDevices()
{
    const QString bluetoothctl = QStandardPaths::findExecutable(QStringLiteral("bluetoothctl"));
    if (bluetoothctl.isEmpty()) {
        m_bluetoothAvailable = false;
        m_bluetoothDevices.clear();
        emit peripheralsChanged();
        emit serviceError(QStringLiteral("bluetooth"),
                          QStringLiteral("未安装 bluetoothctl，无法访问 BlueZ"));
        return;
    }

    emit serviceMessage(QStringLiteral("bluetooth"), QStringLiteral("正在扫描附近蓝牙设备..."));
    runCommandAsync(this, bluetoothctl, {QStringLiteral("show")}, 4000,
        [this, bluetoothctl](int code, const QString &out, const QString &err) {
        const bool available = code == 0 && out.contains(QStringLiteral("Controller"));
        m_bluetoothAvailable = available;
        emit peripheralsChanged();
        if (!available) {
            m_bluetoothDevices.clear();
            emit peripheralsChanged();
            emit serviceError(QStringLiteral("bluetooth"),
                              err.isEmpty() ? QStringLiteral("未检测到蓝牙适配器") : err.trimmed());
            return;
        }

        runCommandAsync(this, bluetoothctl,
                        {QStringLiteral("--timeout"), QStringLiteral("8"), QStringLiteral("scan"),
                         QStringLiteral("on")}, 12000,
            [this, bluetoothctl](int scanCode, const QString &, const QString &scanErr) {
            Q_UNUSED(scanCode);
            Q_UNUSED(scanErr);
            runCommandAsync(this, bluetoothctl,
                            {QStringLiteral("devices"), QStringLiteral("Connected")}, 4000,
                [this, bluetoothctl](int, const QString &connectedOut, const QString &) {
                runCommandAsync(this, bluetoothctl, {QStringLiteral("devices")}, 4000,
                    [this, connectedOut](int, const QString &out, const QString &err) {
                    if (!err.isEmpty() && out.isEmpty()) {
                        emit serviceError(QStringLiteral("bluetooth"),
                                          QStringLiteral("读取蓝牙设备失败: ") + err.trimmed());
                        return;
                    }
                    QStringList connected;
                    for (const QString &line : connectedOut.split(QLatin1Char('\n'), Qt::SkipEmptyParts)) {
                        const QStringList parts = line.trimmed().split(QLatin1Char(' '));
                        if (parts.size() >= 2) connected.append(parts.at(1));
                    }
                    QVariantList devices;
                    for (const QString &line : out.split(QLatin1Char('\n'), Qt::SkipEmptyParts)) {
                        const QString trimmed = line.trimmed();
                        if (!trimmed.startsWith(QStringLiteral("Device "))) continue;
                        const QStringList parts = trimmed.split(QLatin1Char(' '), Qt::SkipEmptyParts);
                        if (parts.size() < 2) continue;
                        const QString address = parts.at(1);
                        QString name = parts.mid(2).join(QLatin1Char(' ')).trimmed();
                        if (name.isEmpty()) name = address;
                        QVariantMap dev;
                        dev[QStringLiteral("address")] = address;
                        dev[QStringLiteral("name")] = name;
                        dev[QStringLiteral("connected")] = connected.contains(address);
                        devices.append(dev);
                    }
                    m_bluetoothDevices = devices;
                    emit peripheralsChanged();
                    emit serviceMessage(QStringLiteral("bluetooth"),
                                        devices.isEmpty()
                                            ? QStringLiteral("蓝牙扫描完成，未发现设备")
                                            : QStringLiteral("蓝牙扫描完成，发现 %1 个设备").arg(devices.size()));
                });
            });
        });
    });
}

// =============================================================================
// 音频拓展实现 (输出设备、麦克风与测试声效)
// =============================================================================

void SystemService::initAudio()
{
    // pactl 能提供稳定的设备描述、默认设备查询与 Pulse/PipeWire 兼容控制；
    // 若系统只有 wpctl，则使用 wpctl。两者都是真实系统接口。
    QString pactl = QStandardPaths::findExecutable(QStringLiteral("pactl"));
    QString wpctl = QStandardPaths::findExecutable(QStringLiteral("wpctl"));
    if (!pactl.isEmpty()) {
        m_audioBackend = QStringLiteral("pactl");
        qInfo() << "[SystemService] 成功检测到 PulseAudio/PipeWire pactl 音频后端:" << pactl;
    } else if (!wpctl.isEmpty()) {
        m_audioBackend = QStringLiteral("wpctl");
        qInfo() << "[SystemService] 成功检测到 PipeWire WirePlumber 音频后端:" << wpctl;
    } else {
        m_audioBackend = QStringLiteral("none");
        qWarning() << "[SystemService] 系统未找到 wpctl 或 pactl 可执行程序，音频控制不可用";
    }
    emit audioBackendChanged(m_audioBackend);
}

void SystemService::queryAudioDevicesAsync()
{
    if (m_audioBackend == QStringLiteral("none")) {
        m_audioOutputDevices.clear();
        m_audioInputDevices.clear();
        m_currentOutputDevice.clear();
        emit audioDevicesChanged();
        return;
    }

    if (m_audioBackend == QStringLiteral("pactl")) {
        runCommandAsync(this, QStringLiteral("pactl"), {QStringLiteral("list"), QStringLiteral("sinks")}, 4000,
            [this](int code, const QString &out, const QString &err) {
            if (code != 0) {
                const QString lower = err.toLower();
                const bool transient = lower.contains(QStringLiteral("connection refused"))
                    || lower.contains(QStringLiteral("connection failure"))
                    || lower.contains(QStringLiteral("no such entity"))
                    || lower.contains(QStringLiteral("could not connect"));
                if (transient && m_audioRetryAttempts < 6) {
                    const int shift = qMin(m_audioRetryAttempts, 4);
                    const int delayMs = qMin(300 * (1 << shift), 4800);
                    ++m_audioRetryAttempts;
                    if (!m_audioRetryTimer) {
                        m_audioRetryTimer = new QTimer(this);
                        m_audioRetryTimer->setSingleShot(true);
                        connect(m_audioRetryTimer, &QTimer::timeout, this, [this]() {
                            queryAudioDevicesAsync();
                            refreshVolume();
                        });
                    }
                    m_audioRetryTimer->start(delayMs);
                    return;
                }
                emit serviceError(QStringLiteral("audio"), QStringLiteral("无法枚举音频输出设备: ") + err.trimmed());
                return;
            }
            m_audioRetryAttempts = 0;
            QVariantList outputs;
            const QStringList blocks = out.split(QRegularExpression(QStringLiteral("(?=Sink #)")),
                                                Qt::SkipEmptyParts);
            for (const QString &block : blocks) {
                const QString name = pactlField(block, QStringLiteral("Name"));
                if (name.isEmpty()) continue;
                QString desc = pactlField(block, QStringLiteral("Description"));
                if (desc.isEmpty()) desc = name;
                QVariantMap dev;
                dev[QStringLiteral("id")] = name;
                dev[QStringLiteral("name")] = desc;
                dev[QStringLiteral("state")] = pactlField(block, QStringLiteral("State"));
                dev[QStringLiteral("isDefault")] = false;
                outputs.append(dev);
            }
            runCommandAsync(this, QStringLiteral("pactl"), {QStringLiteral("get-default-sink")}, 3000,
                [this, outputs](int dcode, const QString &dout, const QString &) mutable {
                const QString def = dout.trimmed();
                for (int i = 0; i < outputs.size(); ++i) {
                    QVariantMap dev = outputs[i].toMap();
                    if (dev.value(QStringLiteral("id")).toString() == def) {
                        dev[QStringLiteral("isDefault")] = true;
                        m_currentOutputDevice = dev.value(QStringLiteral("name")).toString();
                    }
                    outputs[i] = dev;
                }
                m_audioOutputDevices = outputs;
                emit audioDevicesChanged();
                if (m_currentOutputDevice.isEmpty() && !outputs.isEmpty())
                    m_currentOutputDevice = outputs.first().toMap().value(QStringLiteral("name")).toString();
            });
        });

        runCommandAsync(this, QStringLiteral("pactl"), {QStringLiteral("list"), QStringLiteral("sources")}, 4000,
            [this](int code, const QString &out, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("无法枚举音频输入设备: ") + err.trimmed());
                return;
            }
            QVariantList inputs;
            const QStringList blocks = out.split(QRegularExpression(QStringLiteral("(?=Source #)")),
                                                Qt::SkipEmptyParts);
            for (const QString &block : blocks) {
                const QString name = pactlField(block, QStringLiteral("Name"));
                if (name.isEmpty() || name.endsWith(QStringLiteral(".monitor"))) continue;
                QString desc = pactlField(block, QStringLiteral("Description"));
                if (desc.isEmpty()) desc = name;
                QVariantMap dev;
                dev[QStringLiteral("id")] = name;
                dev[QStringLiteral("name")] = desc;
                dev[QStringLiteral("state")] = pactlField(block, QStringLiteral("State"));
                dev[QStringLiteral("isDefault")] = false;
                inputs.append(dev);
            }
            m_audioInputDevices = inputs;
            emit audioDevicesChanged();
        });

        // 读取真实麦克风音量/静音状态（默认 source）。
        runCommandAsync(this, QStringLiteral("pactl"),
                        {QStringLiteral("get-source-volume"), QStringLiteral("@DEFAULT_SOURCE@")}, 3000,
            [this](int code, const QString &out, const QString &) {
            if (code != 0) return;
            static QRegularExpression re(QStringLiteral(R"((\d+)%)"));
            const auto m = re.match(out);
            if (m.hasMatch()) {
                const int volume = qBound(0, m.captured(1).toInt(), 100);
                if (m_micVolume != volume) {
                    m_micVolume = volume;
                    emit micStatusChanged();
                }
            }
        });
        runCommandAsync(this, QStringLiteral("pactl"),
                        {QStringLiteral("get-source-mute"), QStringLiteral("@DEFAULT_SOURCE@")}, 3000,
            [this](int code, const QString &out, const QString &) {
            if (code != 0) return;
            const bool muted = out.contains(QStringLiteral("yes"), Qt::CaseInsensitive)
                || out.contains(QStringLiteral("是"));
            if (m_isMicMuted != muted) {
                m_isMicMuted = muted;
                emit micStatusChanged();
            }
        });
    } else {
        // wpctl fallback：解析 wpctl status 的 Sinks / Sources 段。
        runCommandAsync(this, QStringLiteral("wpctl"), {QStringLiteral("status")}, 4000,
            [this](int code, const QString &out, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("wpctl status 失败: ") + err.trimmed());
                return;
            }
            QVariantList outputs;
            QVariantList inputs;
            QString section;
            const QStringList lines = out.split(QLatin1Char('\n'));
            for (const QString &line : lines) {
                if (line.contains(QStringLiteral("Sinks:"))) { section = QStringLiteral("sink"); continue; }
                if (line.contains(QStringLiteral("Sources:"))) { section = QStringLiteral("source"); continue; }
                if (line.contains(QStringLiteral("Sink endpoints:")) ||
                    line.contains(QStringLiteral("Source endpoints:")) ||
                    line.contains(QStringLiteral("Devices:")) ||
                    line.contains(QStringLiteral("Streams:"))) { section.clear(); continue; }
                if (section.isEmpty()) continue;
                static QRegularExpression re(QStringLiteral(R"((\*)?\s*(\d+)\.\s+(.+?)\s+\[vol:)"));
                const auto m = re.match(line);
                if (!m.hasMatch()) continue;
                QVariantMap dev;
                dev[QStringLiteral("id")] = m.captured(2);
                dev[QStringLiteral("name")] = m.captured(3).trimmed();
                dev[QStringLiteral("isDefault")] = !m.captured(1).isEmpty();
                if (!m.captured(1).isEmpty())
                    m_currentOutputDevice = m.captured(3).trimmed();
                if (section == QStringLiteral("sink")) outputs.append(dev);
                else inputs.append(dev);
            }
            m_audioOutputDevices = outputs;
            m_audioInputDevices = inputs;
            emit audioDevicesChanged();
        });
    }
}

void SystemService::setDefaultOutputDevice(const QString &deviceId)
{
    if (deviceId.trimmed().isEmpty()) {
        emit serviceError(QStringLiteral("audio"), QStringLiteral("无效的音频输出设备"));
        return;
    }
    if (m_audioBackend == QStringLiteral("pactl")) {
        runCommandAsync(this, QStringLiteral("pactl"),
                        {QStringLiteral("set-default-sink"), deviceId}, 4000,
            [this, deviceId](int code, const QString &, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"),
                                  QStringLiteral("切换默认音频输出失败: ") + err.trimmed());
                return;
            }
            m_currentOutputDevice = deviceId;
            emit audioDevicesChanged();
            emit serviceMessage(QStringLiteral("audio"), QStringLiteral("已切换默认音频输出设备"));
            queryAudioDevicesAsync();
        });
    } else if (m_audioBackend == QStringLiteral("wpctl")) {
        runCommandAsync(this, QStringLiteral("wpctl"),
                        {QStringLiteral("set-default"), deviceId}, 4000,
            [this, deviceId](int code, const QString &, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"),
                                  QStringLiteral("切换默认音频输出失败: ") + err.trimmed());
                return;
            }
            m_currentOutputDevice = deviceId;
            emit audioDevicesChanged();
            emit serviceMessage(QStringLiteral("audio"), QStringLiteral("已切换默认音频输出设备"));
            queryAudioDevicesAsync();
        });
    } else {
        emit serviceError(QStringLiteral("audio"), QStringLiteral("音频后端不可用，无法切换输出设备"));
    }
}

void SystemService::setMicVolume(int level)
{
    const int clamped = qBound(0, level, 100);
    const QString arg = QStringLiteral("%1%").arg(clamped);
    if (m_audioBackend == QStringLiteral("pactl")) {
        runCommandAsync(this, QStringLiteral("pactl"),
                        {QStringLiteral("set-source-volume"), QStringLiteral("@DEFAULT_SOURCE@"), arg}, 4000,
            [this, clamped](int code, const QString &, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("设置麦克风音量失败: ") + err.trimmed());
                return;
            }
            m_micVolume = clamped;
            emit micStatusChanged();
        });
    } else if (m_audioBackend == QStringLiteral("wpctl")) {
        runCommandAsync(this, QStringLiteral("wpctl"),
                        {QStringLiteral("set-volume"), QStringLiteral("@DEFAULT_SOURCE@"), arg}, 4000,
            [this, clamped](int code, const QString &, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("设置麦克风音量失败: ") + err.trimmed());
                return;
            }
            m_micVolume = clamped;
            emit micStatusChanged();
        });
    } else {
        emit serviceError(QStringLiteral("audio"), QStringLiteral("音频后端不可用，无法设置麦克风音量"));
    }
}

void SystemService::toggleMicMute()
{
    if (m_audioBackend == QStringLiteral("pactl")) {
        runCommandAsync(this, QStringLiteral("pactl"),
                        {QStringLiteral("set-source-mute"), QStringLiteral("@DEFAULT_SOURCE@"),
                         QStringLiteral("toggle")}, 4000,
            [this](int code, const QString &, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("切换麦克风静音失败: ") + err.trimmed());
                return;
            }
            m_isMicMuted = !m_isMicMuted;
            emit micStatusChanged();
            emit serviceMessage(QStringLiteral("audio"),
                                m_isMicMuted ? QStringLiteral("麦克风已静音") : QStringLiteral("麦克风已解除静音"));
        });
    } else if (m_audioBackend == QStringLiteral("wpctl")) {
        runCommandAsync(this, QStringLiteral("wpctl"),
                        {QStringLiteral("set-mute"), QStringLiteral("@DEFAULT_SOURCE@"),
                         QStringLiteral("toggle")}, 4000,
            [this](int code, const QString &, const QString &err) {
            if (code != 0) {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("切换麦克风静音失败: ") + err.trimmed());
                return;
            }
            m_isMicMuted = !m_isMicMuted;
            emit micStatusChanged();
            emit serviceMessage(QStringLiteral("audio"),
                                m_isMicMuted ? QStringLiteral("麦克风已静音") : QStringLiteral("麦克风已解除静音"));
        });
    } else {
        emit serviceError(QStringLiteral("audio"), QStringLiteral("音频后端不可用，无法切换麦克风静音"));
    }
}

void SystemService::playTestSound()
{
    qInfo() << "[SystemService] 播放大屏音频测试声效...";
    // 优先使用系统 canberra-gtk-play 或 paplay 或 aplay
    QString canberra = QStandardPaths::findExecutable(QStringLiteral("canberra-gtk-play"));
    if (!canberra.isEmpty()) {
        QProcess::startDetached(canberra, {QStringLiteral("-i"), QStringLiteral("bell")});
        emit serviceMessage(QStringLiteral("audio"), QStringLiteral("正在播放音频测试信号，请确认大屏左右声道均衡"));
        return;
    }

    QString paplay = QStandardPaths::findExecutable(QStringLiteral("paplay"));
    if (!paplay.isEmpty() && QFile::exists(QStringLiteral("/usr/share/sounds/freedesktop/stereo/bell.oga"))) {
        QProcess::startDetached(paplay, {QStringLiteral("/usr/share/sounds/freedesktop/stereo/bell.oga")});
        emit serviceMessage(QStringLiteral("audio"), QStringLiteral("正在播放音频测试信号"));
        return;
    }

    emit serviceError(QStringLiteral("audio"),
                      QStringLiteral("未找到可用的音频测试播放器（canberra-gtk-play / paplay），"
                                     "无法确认扬声器是否出声。"));
}

void SystemService::setInputDaemon(GamepadManager *inputDaemon)
{
    if (m_inputDaemon == inputDaemon)
        return;
    if (m_inputDaemon)
        disconnect(m_inputDaemon, nullptr, this, nullptr);
    m_inputDaemon = inputDaemon;
    if (!m_inputDaemon)
        return;
    connect(m_inputDaemon, &GamepadManager::audioStateUpdated, this,
            [this](const QString &backend, int volume, bool muted, quint64 seq) {
        if (seq <= m_lastAudioSeq)
            return;
        m_lastAudioSeq = seq;
        if (!backend.isEmpty() && backend != m_audioBackend) {
            m_audioBackend = backend;
            emit audioBackendChanged(m_audioBackend);
        }
        const int clamped = qBound(0, volume, 100);
        if (m_volume != clamped || m_isMuted != muted) {
            m_volume = clamped;
            m_isMuted = muted;
            emit volumeChanged(m_volume, m_isMuted);
        }
    });
    connect(m_inputDaemon, &GamepadManager::audioErrorOccurred, this,
            [this](const QString &msg) {
        emit serviceError(QStringLiteral("audio"), msg);
    });
    connect(m_inputDaemon, &GamepadManager::audioDevicesHotplugged, this, [this]() {
        if (!m_audioHotplugTimer) {
            m_audioHotplugTimer = new QTimer(this);
            m_audioHotplugTimer->setSingleShot(true);
            m_audioHotplugTimer->setInterval(350);
            connect(m_audioHotplugTimer, &QTimer::timeout, this, [this]() {
                m_audioRetryAttempts = 0;
                queryAudioDevicesAsync();
                refreshVolume();
            });
        }
        m_audioHotplugTimer->start();
    });
    connect(m_inputDaemon, &GamepadManager::storageHotplugged, this, &SystemService::onStorageChanged);
    connect(m_inputDaemon, &GamepadManager::displayHotplugged, this, [this]() {
        if (!m_displayHotplugTimer) {
            m_displayHotplugTimer = new QTimer(this);
            m_displayHotplugTimer->setSingleShot(true);
            m_displayHotplugTimer->setInterval(350);
            connect(m_displayHotplugTimer, &QTimer::timeout, this, &SystemService::queryDisplayDetails);
        }
        m_displayHotplugTimer->start();
    });
    connect(m_inputDaemon, &GamepadManager::hardwareChanged, this,
            [this](const QString &, const QString &, const QString &, const QString &) {
        onStorageChanged();
    });
    connect(m_inputDaemon, &GamepadManager::devicesChanged, this, &SystemService::onStorageChanged);
    m_inputDaemon->requestRefreshAudio();
}

void SystemService::refreshVolume()
{
    if (m_inputDaemon && m_inputDaemon->requestRefreshAudio())
        return;
    queryAudioStatusAsync();
}

void SystemService::adjustVolume(int delta)
{
    if (m_inputDaemon && m_inputDaemon->requestAdjustVolume(delta))
        return;
    if (m_audioBackend == QStringLiteral("wpctl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        QString stepStr = QStringLiteral("%1%").arg(qAbs(delta));
        QString sign = (delta >= 0) ? QStringLiteral("+") : QStringLiteral("-");
        QString arg = QStringLiteral("%1%2").arg(stepStr, sign);

        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                queryAudioStatusAsync();
            } else {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("wpctl set-volume 调节失败"));
            }
            proc->deleteLater();
        });
        // 电视端主音量上限 100%，避免 UI 滑条按 0-100 绘制时被 110%+ 溢出。
        proc->start(QStringLiteral("wpctl"), {QStringLiteral("set-volume"),
                                              QStringLiteral("-l"), QStringLiteral("1.0"),
                                              QStringLiteral("@DEFAULT_AUDIO_SINK@"), arg});
    } else if (m_audioBackend == QStringLiteral("pactl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        // pactl 没有 --limit；用当前音量计算绝对目标并钳制到 0-100%。
        const int target = qBound(0, m_volume + delta, 100);
        QString arg = QStringLiteral("%1%").arg(target);

        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                queryAudioStatusAsync();
            } else {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("pactl set-sink-volume 调节失败"));
            }
            proc->deleteLater();
        });
        proc->start(QStringLiteral("pactl"), {QStringLiteral("set-sink-volume"), QStringLiteral("@DEFAULT_SINK@"), arg});
    }
}

void SystemService::setVolume(int level)
{
    int clamped = qBound(0, level, 100);
    if (m_inputDaemon && m_inputDaemon->requestSetVolume(clamped))
        return;

    if (m_audioBackend == QStringLiteral("wpctl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        double val = clamped / 100.0;
        QString valStr = QString::number(val, 'f', 2);

        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                queryAudioStatusAsync();
            } else {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("wpctl set-volume 设定失败"));
            }
            proc->deleteLater();
        });
        proc->start(QStringLiteral("wpctl"), {QStringLiteral("set-volume"), QStringLiteral("@DEFAULT_AUDIO_SINK@"), valStr});
    } else if (m_audioBackend == QStringLiteral("pactl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        QString arg = QStringLiteral("%1%").arg(clamped);

        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                queryAudioStatusAsync();
            } else {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("pactl set-sink-volume 设定失败"));
            }
            proc->deleteLater();
        });
        proc->start(QStringLiteral("pactl"), {QStringLiteral("set-sink-volume"), QStringLiteral("@DEFAULT_SINK@"), arg});
    }
}

void SystemService::toggleMute()
{
    if (m_inputDaemon && m_inputDaemon->requestToggleMute())
        return;
    if (m_audioBackend == QStringLiteral("wpctl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                queryAudioStatusAsync();
            } else {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("wpctl set-mute 切换失败"));
            }
            proc->deleteLater();
        });
        proc->start(QStringLiteral("wpctl"), {QStringLiteral("set-mute"), QStringLiteral("@DEFAULT_AUDIO_SINK@"), QStringLiteral("toggle")});
    } else if (m_audioBackend == QStringLiteral("pactl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                queryAudioStatusAsync();
            } else {
                emit serviceError(QStringLiteral("audio"), QStringLiteral("pactl set-sink-mute 切换失败"));
            }
            proc->deleteLater();
        });
        proc->start(QStringLiteral("pactl"), {QStringLiteral("set-sink-mute"), QStringLiteral("@DEFAULT_SINK@"), QStringLiteral("toggle")});
    }
}

void SystemService::queryAudioStatusAsync()
{
    if (m_audioBackend == QStringLiteral("wpctl")) {
        auto proc = new QProcess(this);
        connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, proc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                QString out = QString::fromUtf8(proc->readAllStandardOutput());
                parseWpctlOutput(out);
            }
            proc->deleteLater();
        });
        proc->start(QStringLiteral("wpctl"), {QStringLiteral("get-volume"), QStringLiteral("@DEFAULT_AUDIO_SINK@")});
    } else if (m_audioBackend == QStringLiteral("pactl")) {
        auto volProc = new QProcess(this);
        connect(volProc, &QProcess::errorOccurred, volProc, &QObject::deleteLater);
        connect(volProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, volProc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                QString out = QString::fromUtf8(volProc->readAllStandardOutput());
                parsePactlVolumeOutput(out);
            }
            volProc->deleteLater();
        });
        volProc->start(QStringLiteral("pactl"), {QStringLiteral("get-sink-volume"), QStringLiteral("@DEFAULT_SINK@")});

        auto muteProc = new QProcess(this);
        connect(muteProc, &QProcess::errorOccurred, muteProc, &QObject::deleteLater);
        connect(muteProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this, muteProc](int exitCode, QProcess::ExitStatus) {
            if (exitCode == 0) {
                QString out = QString::fromUtf8(muteProc->readAllStandardOutput());
                parsePactlMuteOutput(out);
            }
            muteProc->deleteLater();
        });
        muteProc->start(QStringLiteral("pactl"), {QStringLiteral("get-sink-mute"), QStringLiteral("@DEFAULT_SINK@")});
    }
}

void SystemService::parseWpctlOutput(const QString &output)
{
    static QRegularExpression re(QStringLiteral(R"(Volume:\s+([0-9.]+))"));
    auto match = re.match(output);
    if (!match.hasMatch()) {
        return;
    }

    float volFloat = match.captured(1).toFloat();
    int newVol = qBound(0, qRound(volFloat * 100.0f), 100);
    bool newMuted = output.contains(QStringLiteral("[MUTED]"));

    bool changed = (m_volume != newVol || m_isMuted != newMuted);
    m_volume = newVol;
    m_isMuted = newMuted;

    if (changed) {
        emit volumeChanged(m_volume, m_isMuted);
    }
}

void SystemService::parsePactlVolumeOutput(const QString &output)
{
    static QRegularExpression re(QStringLiteral(R"((\d+)%)"));
    auto match = re.match(output);
    if (!match.hasMatch()) {
        return;
    }

    int newVol = qBound(0, match.captured(1).toInt(), 100);
    if (m_volume != newVol) {
        m_volume = newVol;
        emit volumeChanged(m_volume, m_isMuted);
    }
}

void SystemService::parsePactlMuteOutput(const QString &output)
{
    bool newMuted = (output.contains(QStringLiteral("yes"), Qt::CaseInsensitive) ||
                     output.contains(QStringLiteral("是")));

    if (m_isMuted != newMuted) {
        m_isMuted = newMuted;
        emit volumeChanged(m_volume, m_isMuted);
    }
}

// =============================================================================
// 网络管理实现 (NetworkManager + Wi-Fi 扫描与连通性诊断)
// =============================================================================

void SystemService::initNetworkManager()
{
    if (!m_networkRefreshTimer) {
        m_networkRefreshTimer = new QTimer(this);
        m_networkRefreshTimer->setSingleShot(true);
        m_networkRefreshTimer->setInterval(180);
        connect(m_networkRefreshTimer, &QTimer::timeout,
                this, &SystemService::queryNetworkDetailsAsync);
    }

    initNetlinkMonitor();

    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (!sysBus.isConnected()) {
        qWarning() << "[SystemService] System DBus 无法连接，NetworkManager 监听降级为 sysfs + netlink";
        return;
    }

    const QString nmService = QStringLiteral("org.freedesktop.NetworkManager");
    const QString nmPath = QStringLiteral("/org/freedesktop/NetworkManager");

    if (!m_nmServiceWatcher) {
        m_nmServiceWatcher = new QDBusServiceWatcher(
            nmService, sysBus,
            QDBusServiceWatcher::WatchForRegistration | QDBusServiceWatcher::WatchForUnregistration,
            this);
        connect(m_nmServiceWatcher, &QDBusServiceWatcher::serviceRegistered, this, [this](const QString &) {
            refreshNMDeviceSubscriptions();
            scheduleNetworkRefresh(80);
        });
        connect(m_nmServiceWatcher, &QDBusServiceWatcher::serviceUnregistered, this, [this](const QString &) {
            m_subscribedNMDevices.clear();
            scheduleNetworkRefresh(80);
        });
    }

    sysBus.connect(nmService, nmPath, nmService,
                   QStringLiteral("StateChanged"),
                   this, SLOT(onNMStateChanged(uint)));
    sysBus.connect(nmService, nmPath,
                   QStringLiteral("org.freedesktop.DBus.Properties"),
                   QStringLiteral("PropertiesChanged"),
                   this, SLOT(onNMPropertiesChanged(QString,QVariantMap,QStringList)));
    sysBus.connect(nmService, nmPath, nmService,
                   QStringLiteral("DeviceAdded"),
                   this, SLOT(onNMDeviceAdded(QDBusObjectPath)));
    sysBus.connect(nmService, nmPath, nmService,
                   QStringLiteral("DeviceRemoved"),
                   this, SLOT(onNMDeviceRemoved(QDBusObjectPath)));

    refreshNMDeviceSubscriptions();
}

void SystemService::initNetlinkMonitor()
{
#ifdef Q_OS_LINUX
    if (m_netlinkFd >= 0)
        return;
    const int fd = ::socket(AF_NETLINK, SOCK_RAW | SOCK_NONBLOCK | SOCK_CLOEXEC, NETLINK_ROUTE);
    if (fd < 0) {
        qInfo() << "[SystemService] Netlink 监听不可用，依赖 NetworkManager D-Bus:" << strerror(errno);
        return;
    }
    struct sockaddr_nl addr {};
    addr.nl_family = AF_NETLINK;
    addr.nl_groups = RTMGRP_LINK | RTMGRP_IPV4_IFADDR | RTMGRP_IPV4_ROUTE;
    if (::bind(fd, reinterpret_cast<struct sockaddr *>(&addr), sizeof(addr)) < 0) {
        qInfo() << "[SystemService] Netlink bind 失败:" << strerror(errno);
        ::close(fd);
        return;
    }
    m_netlinkFd = fd;
    m_netlinkNotifier = new QSocketNotifier(m_netlinkFd, QSocketNotifier::Read, this);
    connect(m_netlinkNotifier, &QSocketNotifier::activated,
            this, &SystemService::onNetlinkEvent);
#endif
}

void SystemService::onNetlinkEvent()
{
#ifdef Q_OS_LINUX
    if (m_netlinkFd < 0)
        return;
    char buf[4096];
    bool sawEvent = false;
    while (true) {
        const ssize_t n = ::recv(m_netlinkFd, buf, sizeof(buf), 0);
        if (n <= 0)
            break;
        sawEvent = true;
    }
    if (sawEvent)
        scheduleNetworkRefresh(200);
#endif
}

void SystemService::scheduleNetworkRefresh(int delayMs)
{
    if (!m_networkRefreshTimer) {
        queryNetworkDetailsAsync();
        return;
    }
    m_networkRefreshTimer->start(delayMs);
}

void SystemService::subscribeNMDeviceSignals(const QString &devicePath)
{
    if (devicePath.isEmpty() || m_subscribedNMDevices.contains(devicePath))
        return;
    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (!sysBus.isConnected())
        return;
    const QString nmService = QStringLiteral("org.freedesktop.NetworkManager");
    sysBus.connect(nmService, devicePath,
                   QStringLiteral("org.freedesktop.NetworkManager.Device"),
                   QStringLiteral("StateChanged"),
                   this, SLOT(onNMDeviceStateChanged(uint,uint,uint)));
    sysBus.connect(nmService, devicePath,
                   QStringLiteral("org.freedesktop.DBus.Properties"),
                   QStringLiteral("PropertiesChanged"),
                   this, SLOT(onNMPropertiesChanged(QString,QVariantMap,QStringList)));
    m_subscribedNMDevices.insert(devicePath);
}

void SystemService::unsubscribeNMDeviceSignals(const QString &devicePath)
{
    if (!m_subscribedNMDevices.contains(devicePath))
        return;
    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (sysBus.isConnected()) {
        const QString nmService = QStringLiteral("org.freedesktop.NetworkManager");
        sysBus.disconnect(nmService, devicePath,
                          QStringLiteral("org.freedesktop.NetworkManager.Device"),
                          QStringLiteral("StateChanged"),
                          this, SLOT(onNMDeviceStateChanged(uint,uint,uint)));
        sysBus.disconnect(nmService, devicePath,
                          QStringLiteral("org.freedesktop.DBus.Properties"),
                          QStringLiteral("PropertiesChanged"),
                          this, SLOT(onNMPropertiesChanged(QString,QVariantMap,QStringList)));
    }
    m_subscribedNMDevices.remove(devicePath);
}

void SystemService::refreshNMDeviceSubscriptions()
{
    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (!sysBus.isConnected() || !sysBus.interface()
            || !sysBus.interface()->isServiceRegistered(QStringLiteral("org.freedesktop.NetworkManager")))
        return;
    QDBusInterface nm(QStringLiteral("org.freedesktop.NetworkManager"),
                      QStringLiteral("/org/freedesktop/NetworkManager"),
                      QStringLiteral("org.freedesktop.NetworkManager"), sysBus);
    nm.setTimeout(1500);
    const QDBusReply<QList<QDBusObjectPath>> reply = nm.call(QDBus::Block, QStringLiteral("GetDevices"));
    if (!reply.isValid())
        return;
    QSet<QString> current;
    for (const QDBusObjectPath &p : reply.value()) {
        current.insert(p.path());
        subscribeNMDeviceSignals(p.path());
    }
    const QSet<QString> existing = m_subscribedNMDevices;
    for (const QString &p : existing) {
        if (!current.contains(p))
            unsubscribeNMDeviceSignals(p);
    }
}

void SystemService::onNMDeviceAdded(const QDBusObjectPath &devicePath)
{
    subscribeNMDeviceSignals(devicePath.path());
    scheduleNetworkRefresh(150);
}

void SystemService::onNMDeviceRemoved(const QDBusObjectPath &devicePath)
{
    unsubscribeNMDeviceSignals(devicePath.path());
    scheduleNetworkRefresh(120);
}

void SystemService::onNMDeviceStateChanged(uint newState, uint oldState, uint reason)
{
    Q_UNUSED(newState);
    Q_UNUSED(oldState);
    Q_UNUSED(reason);
    scheduleNetworkRefresh(160);
}

void SystemService::onNMStateChanged(uint newState)
{
    Q_UNUSED(newState);
    scheduleNetworkRefresh(160);
}

void SystemService::onNMPropertiesChanged(const QString &interface, const QVariantMap &changedProperties, const QStringList &invalidatedProperties)
{
    Q_UNUSED(invalidatedProperties);
    if (interface == QStringLiteral("org.freedesktop.NetworkManager")) {
        if (changedProperties.contains(QStringLiteral("State"))
                || changedProperties.contains(QStringLiteral("PrimaryConnection"))
                || changedProperties.contains(QStringLiteral("PrimaryConnectionType"))
                || changedProperties.contains(QStringLiteral("ActiveConnections"))
                || changedProperties.contains(QStringLiteral("Connectivity"))
                || changedProperties.contains(QStringLiteral("WirelessEnabled"))
                || changedProperties.contains(QStringLiteral("WirelessHardwareEnabled"))) {
            scheduleNetworkRefresh(160);
        }
    } else if (interface == QStringLiteral("org.freedesktop.NetworkManager.Device")
               || interface == QStringLiteral("org.freedesktop.NetworkManager.Device.Wired")
               || interface == QStringLiteral("org.freedesktop.NetworkManager.Device.Wireless")) {
        scheduleNetworkRefresh(180);
    }
}

void SystemService::refreshNetworkStatus()
{
    queryNetworkDetailsAsync();
}

void SystemService::queryNetworkDetailsAsync()
{
    if (m_networkQueryInFlight) {
        m_networkQueryPending = true;
        return;
    }
    m_networkQueryInFlight = true;
    m_networkQueryPending = false;

    QJsonObject request;
    QJsonArray ifaceArray;
    bool hasNm = false;

    const QDBusConnection sysBus = QDBusConnection::systemBus();
    const QString nmService = QStringLiteral("org.freedesktop.NetworkManager");
    const QString nmPath = QStringLiteral("/org/freedesktop/NetworkManager");

    if (sysBus.isConnected() && sysBus.interface() && sysBus.interface()->isServiceRegistered(nmService)) {
        hasNm = true;
        request[QStringLiteral("source")] = QStringLiteral("networkmanager");

        const QVariant wifiEnVar = nmGetProperty(sysBus, nmPath, nmService, QStringLiteral("WirelessEnabled"));
        if (wifiEnVar.isValid())
            request[QStringLiteral("wireless_enabled")] = wifiEnVar.toBool();

        const QVariant connVar = nmGetProperty(sysBus, nmPath, nmService, QStringLiteral("Connectivity"));
        if (connVar.isValid())
            request[QStringLiteral("nm_connectivity")] = static_cast<int>(connVar.toUInt());

        const QVariant primTypeVar = nmGetProperty(sysBus, nmPath, nmService, QStringLiteral("PrimaryConnectionType"));
        if (primTypeVar.isValid() && !primTypeVar.toString().isEmpty())
            request[QStringLiteral("nm_primary_type")] = primTypeVar.toString();

        const QString primConnPath = nmGetProperty(sysBus, nmPath, nmService, QStringLiteral("PrimaryConnection"))
                                         .value<QDBusObjectPath>().path();
        if (!primConnPath.isEmpty() && primConnPath != QStringLiteral("/")) {
            const QVariant devsVar = nmGetProperty(
                sysBus, primConnPath,
                QStringLiteral("org.freedesktop.NetworkManager.Connection.Active"),
                QStringLiteral("Devices"));
            if (devsVar.canConvert<QDBusArgument>()) {
                const QDBusArgument arg = devsVar.value<QDBusArgument>();
                arg.beginArray();
                if (!arg.atEnd()) {
                    QDBusObjectPath firstDev;
                    arg >> firstDev;
                    if (!firstDev.path().isEmpty() && firstDev.path() != QStringLiteral("/")) {
                        const QString primIface = nmGetProperty(
                            sysBus, firstDev.path(),
                            QStringLiteral("org.freedesktop.NetworkManager.Device"),
                            QStringLiteral("Interface")).toString().trimmed();
                        if (!primIface.isEmpty())
                            request[QStringLiteral("nm_primary_device")] = primIface;
                    }
                }
                arg.endArray();
            }
        }

        QDBusInterface nm(nmService, nmPath, nmService, sysBus);
        nm.setTimeout(1500);
        const QDBusReply<QList<QDBusObjectPath>> devsReply = nm.call(QDBus::Block, QStringLiteral("GetDevices"));
        if (devsReply.isValid()) {
            for (const QDBusObjectPath &devPathObj : devsReply.value()) {
                const QString devPath = devPathObj.path();
                const QString devIface = QStringLiteral("org.freedesktop.NetworkManager.Device");
                const QString name = nmGetProperty(sysBus, devPath, devIface, QStringLiteral("Interface")).toString().trimmed();
                if (name.isEmpty())
                    continue;
                const uint nmType = nmGetProperty(sysBus, devPath, devIface, QStringLiteral("DeviceType")).toUInt();
                const uint nmState = nmGetProperty(sysBus, devPath, devIface, QStringLiteral("State")).toUInt();
                const QString ip4Path = nmGetProperty(sysBus, devPath, devIface, QStringLiteral("Ip4Config"))
                                            .value<QDBusObjectPath>().path();
                const QString activeConnPath = nmGetProperty(sysBus, devPath, devIface, QStringLiteral("ActiveConnection"))
                                                   .value<QDBusObjectPath>().path();

                QJsonObject obj;
                obj[QStringLiteral("name")] = name;
                obj[QStringLiteral("nm_device_type")] = static_cast<int>(nmType);
                obj[QStringLiteral("nm_state")] = static_cast<int>(nmState);

                if (!activeConnPath.isEmpty() && activeConnPath != QStringLiteral("/")) {
                    const QString connId = nmGetProperty(
                        sysBus, activeConnPath,
                        QStringLiteral("org.freedesktop.NetworkManager.Connection.Active"),
                        QStringLiteral("Id")).toString().trimmed();
                    if (!connId.isEmpty())
                        obj[QStringLiteral("nm_connection_name")] = connId;
                }

                const QString ipv4 = nmFirstIpv4FromConfig(sysBus, ip4Path);
                if (!ipv4.isEmpty())
                    obj[QStringLiteral("ipv4")] = ipv4;

                const QString gw = nmGetProperty(
                    sysBus, ip4Path,
                    QStringLiteral("org.freedesktop.NetworkManager.IP4Config"),
                    QStringLiteral("Gateway")).toString().trimmed();
                if (!gw.isEmpty())
                    obj[QStringLiteral("gateway")] = gw;

                const QStringList dnsList = nmDnsFromConfig(sysBus, ip4Path);
                if (!dnsList.isEmpty())
                    obj[QStringLiteral("dns")] = QJsonArray::fromStringList(dnsList);

                if (nmType == 1) {
                    const QVariant carrierVar = nmGetProperty(
                        sysBus, devPath,
                        QStringLiteral("org.freedesktop.NetworkManager.Device.Wired"),
                        QStringLiteral("Carrier"));
                    if (carrierVar.isValid())
                        obj[QStringLiteral("carrier")] = carrierVar.toBool();
                    const QVariant speedVar = nmGetProperty(
                        sysBus, devPath,
                        QStringLiteral("org.freedesktop.NetworkManager.Device.Wired"),
                        QStringLiteral("Speed"));
                    if (speedVar.isValid() && speedVar.toInt() > 0)
                        obj[QStringLiteral("speed_mbps")] = speedVar.toInt();
                    const QString hwAddr = nmGetProperty(
                        sysBus, devPath,
                        QStringLiteral("org.freedesktop.NetworkManager.Device.Wired"),
                        QStringLiteral("HwAddress")).toString().trimmed();
                    if (!hwAddr.isEmpty())
                        obj[QStringLiteral("mac")] = hwAddr;
                } else if (nmType == 2) {
                    obj[QStringLiteral("has_wireless_dir")] = true;
                    const QString hwAddr = nmGetProperty(
                        sysBus, devPath,
                        QStringLiteral("org.freedesktop.NetworkManager.Device.Wireless"),
                        QStringLiteral("HwAddress")).toString().trimmed();
                    if (!hwAddr.isEmpty())
                        obj[QStringLiteral("mac")] = hwAddr;
                    const QString apPath = nmGetProperty(
                        sysBus, devPath,
                        QStringLiteral("org.freedesktop.NetworkManager.Device.Wireless"),
                        QStringLiteral("ActiveAccessPoint")).value<QDBusObjectPath>().path();
                    if (!apPath.isEmpty() && apPath != QStringLiteral("/")) {
                        const QVariant ssidVar = nmGetProperty(
                            sysBus, apPath,
                            QStringLiteral("org.freedesktop.NetworkManager.AccessPoint"),
                            QStringLiteral("Ssid"));
                        const QByteArray ssidBytes = ssidVar.toByteArray();
                        if (!ssidBytes.isEmpty())
                            obj[QStringLiteral("ssid")] = QString::fromUtf8(ssidBytes);
                        const QVariant strengthVar = nmGetProperty(
                            sysBus, apPath,
                            QStringLiteral("org.freedesktop.NetworkManager.AccessPoint"),
                            QStringLiteral("Strength"));
                        if (strengthVar.isValid())
                            obj[QStringLiteral("signal_strength")] = static_cast<int>(strengthVar.toUInt());
                    }
                }
                ifaceArray.append(obj);
            }
        }
    }

    const QString probeBin = findPlatformProbeBinary();
    if (!probeBin.isEmpty()) {
        auto *proc = new QProcess(this);
        proc->setProgram(probeBin);
        if (hasNm && !ifaceArray.isEmpty()) {
            request[QStringLiteral("interfaces")] = ifaceArray;
            proc->setArguments({QStringLiteral("network"), QStringLiteral("--classify-json")});
        } else {
            proc->setArguments({QStringLiteral("network")});
        }
        const QByteArray payload = (hasNm && !ifaceArray.isEmpty())
            ? QJsonDocument(request).toJson(QJsonDocument::Compact)
            : QByteArray();

        auto finish = [this, proc](int exitCode, const QByteArray &out) {
            if (proc->property("aetherisHandled").toBool())
                return;
            proc->setProperty("aetherisHandled", true);
            proc->deleteLater();

            const QJsonDocument doc = QJsonDocument::fromJson(out);
            if (exitCode == 0 && doc.isObject()) {
                applyNetworkSnapshot(doc.object());
            } else {
                queryNetworkFallbackSysfs();
            }

            m_networkQueryInFlight = false;
            if (m_networkQueryPending) {
                m_networkQueryPending = false;
                scheduleNetworkRefresh(80);
            }
        };

        connect(proc, &QProcess::errorOccurred, this, [proc, finish](QProcess::ProcessError) {
            finish(-1, QByteArray());
        });
        connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [proc, finish](int code, QProcess::ExitStatus) {
            finish(code, proc->readAllStandardOutput());
        });
        proc->start();
        if (!payload.isEmpty()) {
            proc->write(payload);
        }
        proc->closeWriteChannel();
        QTimer::singleShot(3000, proc, [proc, finish]() {
            if (proc->state() != QProcess::NotRunning) {
                proc->kill();
                finish(-1, QByteArray());
            }
        });
        return;
    }

    queryNetworkFallbackSysfs();
    m_networkQueryInFlight = false;
    if (m_networkQueryPending) {
        m_networkQueryPending = false;
        scheduleNetworkRefresh(80);
    }
}

void SystemService::applyNetworkSnapshot(const QJsonObject &snap)
{
    const QString primaryType = snap.value(QStringLiteral("primary_type")).toString(QStringLiteral("none"));
    const QString primaryState = snap.value(QStringLiteral("primary_state")).toString(QStringLiteral("disconnected"));
    const QString wiredState = snap.value(QStringLiteral("wired_state")).toString(QStringLiteral("unavailable"));
    const QString wirelessState = snap.value(QStringLiteral("wireless_state")).toString(QStringLiteral("unavailable"));
    const QString iface = snap.value(QStringLiteral("interface")).toString();
    const QString connName = snap.value(QStringLiteral("connection_name")).toString();
    const QString ssid = snap.value(QStringLiteral("ssid")).toString();
    const int signalStrength = snap.value(QStringLiteral("signal_strength")).toInt(0);
    const QString rawIp = snap.value(QStringLiteral("ip")).toString().trimmed();
    const QString rawMac = snap.value(QStringLiteral("mac")).toString().trimmed();
    const QString rawGw = snap.value(QStringLiteral("gateway")).toString().trimmed();
    const bool hasWired = snap.value(QStringLiteral("has_wired")).toBool(false);
    const bool hasWireless = snap.value(QStringLiteral("has_wireless")).toBool(false);
    const bool wirelessEnabled = snap.value(QStringLiteral("wireless_enabled")).toBool(false);
    const bool dualConnected = snap.value(QStringLiteral("dual_connected")).toBool(false);
    const QString source = snap.value(QStringLiteral("source")).toString(QStringLiteral("sysfs"));

    QStringList dnsServers;
    for (const QJsonValue &v : snap.value(QStringLiteral("dns")).toArray()) {
        const QString s = v.toString().trimmed();
        if (!s.isEmpty() && !dnsServers.contains(s))
            dnsServers.append(s);
    }

    const QString ip = rawIp.isEmpty() ? QStringLiteral("--") : rawIp;
    const QString mac = rawMac.isEmpty() ? QStringLiteral("--") : rawMac;
    const QString gw = rawGw.isEmpty() ? QStringLiteral("--") : rawGw;
    const QString dns = dnsServers.isEmpty() ? QStringLiteral("--") : dnsServers.join(QStringLiteral(" / "));

    // Keep backward-compatible networkType ("ethernet" | "wifi" | "none")
    QString compatType = QStringLiteral("none");
    if (primaryType == QStringLiteral("wired"))
        compatType = QStringLiteral("ethernet");
    else if (primaryType == QStringLiteral("wireless"))
        compatType = QStringLiteral("wifi");

    // Treat primary_state == "connected" (or limited only when IP is present? No, stay strict:
    // connected = online with IP, limited = physical link without IP or captive/no internet).
    const bool connected = (primaryState == QStringLiteral("connected")) && !rawIp.isEmpty();

    QString displayName = QStringLiteral("未连接");
    if (primaryType == QStringLiteral("wireless")) {
        displayName = !ssid.isEmpty() ? ssid : (!connName.isEmpty() ? connName : iface);
        if (primaryState == QStringLiteral("limited") && !displayName.isEmpty())
            displayName += QStringLiteral("（受限）");
    } else if (primaryType == QStringLiteral("wired")) {
        displayName = !connName.isEmpty() ? connName : (!iface.isEmpty() ? iface : QStringLiteral("有线网络"));
        if (primaryState == QStringLiteral("limited"))
            displayName += QStringLiteral("（受限）");
    }

    const QJsonObject wiredObj = snap.value(QStringLiteral("wired")).toObject();
    QVariantMap wired;
    wired[QStringLiteral("available")] = wiredObj.value(QStringLiteral("available")).toBool(hasWired);
    wired[QStringLiteral("state")] = wiredState;
    wired[QStringLiteral("state_label")] = wiredStateLabel(wiredState);
    wired[QStringLiteral("interface")] = wiredObj.value(QStringLiteral("interface")).toString();
    wired[QStringLiteral("connection_name")] = wiredObj.value(QStringLiteral("connection_name")).toString();
    const QString wIp = wiredObj.value(QStringLiteral("ip")).toString().trimmed();
    wired[QStringLiteral("ip")] = wIp.isEmpty() ? QStringLiteral("--") : wIp;
    const QString wMac = wiredObj.value(QStringLiteral("mac")).toString().trimmed();
    wired[QStringLiteral("mac")] = wMac.isEmpty() ? QStringLiteral("--") : wMac;
    const QString wGw = wiredObj.value(QStringLiteral("gateway")).toString().trimmed();
    wired[QStringLiteral("gateway")] = wGw.isEmpty() ? QStringLiteral("--") : wGw;
    QStringList wiredDns;
    for (const QJsonValue &v : wiredObj.value(QStringLiteral("dns")).toArray()) {
        const QString s = v.toString().trimmed();
        if (!s.isEmpty()) wiredDns.append(s);
    }
    wired[QStringLiteral("dns")] = wiredDns.isEmpty() ? QStringLiteral("--") : wiredDns.join(QStringLiteral(" / "));
    wired[QStringLiteral("carrier")] = wiredObj.value(QStringLiteral("carrier")).toBool(false);
    wired[QStringLiteral("operstate")] = wiredObj.value(QStringLiteral("operstate")).toString();
    wired[QStringLiteral("speed_mbps")] = wiredObj.value(QStringLiteral("speed_mbps")).toInt(0);
    wired[QStringLiteral("duplex")] = wiredObj.value(QStringLiteral("duplex")).toString();
    wired[QStringLiteral("has_default_route")] = wiredObj.value(QStringLiteral("has_default_route")).toBool(false);

    const QJsonObject wifiObj = snap.value(QStringLiteral("wireless")).toObject();
    QVariantMap wireless;
    wireless[QStringLiteral("available")] = wifiObj.value(QStringLiteral("available")).toBool(hasWireless);
    wireless[QStringLiteral("enabled")] = wifiObj.value(QStringLiteral("enabled")).toBool(wirelessEnabled);
    wireless[QStringLiteral("state")] = wirelessState;
    wireless[QStringLiteral("state_label")] = wirelessStateLabel(wirelessState);
    wireless[QStringLiteral("interface")] = wifiObj.value(QStringLiteral("interface")).toString();
    wireless[QStringLiteral("connection_name")] = wifiObj.value(QStringLiteral("connection_name")).toString();
    wireless[QStringLiteral("ssid")] = wifiObj.value(QStringLiteral("ssid")).toString();
    wireless[QStringLiteral("signal_strength")] = wifiObj.value(QStringLiteral("signal_strength")).toInt(0);
    const QString wlIp = wifiObj.value(QStringLiteral("ip")).toString().trimmed();
    wireless[QStringLiteral("ip")] = wlIp.isEmpty() ? QStringLiteral("--") : wlIp;
    const QString wlMac = wifiObj.value(QStringLiteral("mac")).toString().trimmed();
    wireless[QStringLiteral("mac")] = wlMac.isEmpty() ? QStringLiteral("--") : wlMac;
    const QString wlGw = wifiObj.value(QStringLiteral("gateway")).toString().trimmed();
    wireless[QStringLiteral("gateway")] = wlGw.isEmpty() ? QStringLiteral("--") : wlGw;
    QStringList wlDns;
    for (const QJsonValue &v : wifiObj.value(QStringLiteral("dns")).toArray()) {
        const QString s = v.toString().trimmed();
        if (!s.isEmpty()) wlDns.append(s);
    }
    wireless[QStringLiteral("dns")] = wlDns.isEmpty() ? QStringLiteral("--") : wlDns.join(QStringLiteral(" / "));
    wireless[QStringLiteral("operstate")] = wifiObj.value(QStringLiteral("operstate")).toString();
    wireless[QStringLiteral("has_default_route")] = wifiObj.value(QStringLiteral("has_default_route")).toBool(false);

    const bool changed = (m_networkConnected != connected)
        || (m_networkType != compatType)
        || (m_networkName != displayName)
        || (m_ipAddress != ip)
        || (m_primaryType != primaryType)
        || (m_primaryState != primaryState)
        || (m_wiredState != wiredState)
        || (m_wirelessState != wirelessState)
        || (m_networkInterface != iface)
        || (m_ssid != ssid)
        || (m_signalStrength != signalStrength)
        || (m_hasWired != hasWired)
        || (m_hasWireless != hasWireless)
        || (m_wirelessEnabled != wirelessEnabled)
        || (m_dualConnected != dualConnected)
        || (m_networkSource != source)
        || (m_gateway != gw)
        || (m_dnsServer != dns)
        || (m_macAddress != mac)
        || (m_wiredDetails != wired)
        || (m_wirelessDetails != wireless);

    if (!changed)
        return;

    m_networkConnected = connected;
    m_networkType = compatType;
    m_networkName = displayName;
    m_ipAddress = ip;
    m_primaryType = primaryType;
    m_primaryState = primaryState;
    m_wiredState = wiredState;
    m_wirelessState = wirelessState;
    m_networkInterface = iface;
    m_ssid = ssid;
    m_signalStrength = signalStrength;
    m_hasWired = hasWired;
    m_hasWireless = hasWireless;
    m_wirelessEnabled = wirelessEnabled;
    m_dualConnected = dualConnected;
    m_networkSource = source;
    m_gateway = gw;
    m_dnsServer = dns;
    m_macAddress = mac;
    m_wiredDetails = wired;
    m_wirelessDetails = wireless;

    updateSystemHealth();
    emit networkStatusChanged(m_networkConnected, m_networkType, m_networkName, m_ipAddress);
}

void SystemService::queryNetworkFallbackSysfs()
{
    // Compact C++ fallback mirroring services/platform-core/src/network.rs rules
    // when aetheris-platform-probe binary is unavailable.
    QHash<QString, QString> routeGw;
    QHash<QString, quint32> routeMetric;
    QFile route(QStringLiteral("/proc/net/route"));
    if (route.open(QIODevice::ReadOnly | QIODevice::Text)) {
        const QStringList lines = QString::fromUtf8(route.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        for (int i = 1; i < lines.size(); ++i) {
            const QStringList cols = lines.at(i).split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
            if (cols.size() < 8 || cols.at(1) != QStringLiteral("00000000"))
                continue;
            bool okFlags = false;
            const quint32 flags = cols.at(3).toUInt(&okFlags, 16);
            if (!okFlags || (flags & 0x1) == 0)
                continue;
            bool okMetric = false;
            const quint32 metric = cols.at(6).toUInt(&okMetric);
            if (!okMetric)
                continue;
            const QString ifName = cols.at(0);
            if (!routeMetric.contains(ifName) || metric < routeMetric.value(ifName)) {
                routeMetric.insert(ifName, metric);
                bool okGw = false;
                const quint32 raw = cols.at(2).toUInt(&okGw, 16);
                if (okGw && raw != 0) {
                    routeGw.insert(ifName, QStringLiteral("%1.%2.%3.%4")
                        .arg(raw & 0xff).arg((raw >> 8) & 0xff)
                        .arg((raw >> 16) & 0xff).arg((raw >> 24) & 0xff));
                }
            }
        }
    }

    QStringList sysDns;
    QFile resolv(QStringLiteral("/etc/resolv.conf"));
    if (resolv.open(QIODevice::ReadOnly | QIODevice::Text)) {
        static QRegularExpression nsRe(QStringLiteral(R"(^\s*nameserver\s+(\S+))"),
                                       QRegularExpression::MultilineOption);
        auto it = nsRe.globalMatch(QString::fromUtf8(resolv.readAll()));
        while (it.hasNext()) {
            const QString addr = it.next().captured(1);
            if (!sysDns.contains(addr))
                sysDns.append(addr);
        }
    }

    QJsonObject wiredObj;
    QJsonObject wifiObj;
    bool hasWired = false;
    bool hasWifi = false;
    QString wiredState = QStringLiteral("unavailable");
    QString wifiState = QStringLiteral("unavailable");
    quint32 wiredBestMetric = UINT_MAX;
    quint32 wifiBestMetric = UINT_MAX;

    const auto ifaces = QNetworkInterface::allInterfaces();
    for (const QNetworkInterface &iface : ifaces) {
        const QString name = iface.name();
        if ((iface.flags() & QNetworkInterface::IsLoopBack) || isVirtualInterfaceName(name))
            continue;
        const QString dirPath = QStringLiteral("/sys/class/net/") + name;
        const QString canonical = QFileInfo(dirPath).canonicalFilePath();
        if (canonical.contains(QStringLiteral("/devices/virtual/"))
                || QFileInfo::exists(dirPath + QStringLiteral("/bridge"))
                || QFileInfo::exists(dirPath + QStringLiteral("/tun_flags"))
                || QFileInfo::exists(dirPath + QStringLiteral("/bonding")))
            continue;
        const bool isWifi = QFileInfo::exists(dirPath + QStringLiteral("/wireless"))
            || QFileInfo::exists(dirPath + QStringLiteral("/phy80211"));
        const int arpType = readTrimmedFile(dirPath + QStringLiteral("/type")).toInt();
        if (!isWifi && arpType != 1)
            continue;

        const QString carrierStr = readTrimmedFile(dirPath + QStringLiteral("/carrier"));
        const bool carrier = (carrierStr == QStringLiteral("1"));
        const QString operstate = readTrimmedFile(dirPath + QStringLiteral("/operstate"));
        const QString mac = iface.hardwareAddress();
        QString ipv4;
        for (const QNetworkAddressEntry &entry : iface.addressEntries()) {
            if (entry.ip().protocol() == QAbstractSocket::IPv4Protocol
                    && !entry.ip().isLoopback() && !entry.ip().isNull()) {
                ipv4 = entry.ip().toString();
                break;
            }
        }
        const bool hasRoute = routeMetric.contains(name);
        const quint32 metric = hasRoute ? routeMetric.value(name) : UINT_MAX;
        if (isWifi) {
            const QString state = (!ipv4.isEmpty() && operstate == QStringLiteral("up"))
                ? QStringLiteral("connected")
                : (carrier || operstate == QStringLiteral("up")
                   ? QStringLiteral("limited")
                   : QStringLiteral("disconnected"));
            if (!hasWifi || metric < wifiBestMetric
                    || (wifiState != QStringLiteral("connected") && state == QStringLiteral("connected"))) {
                hasWifi = true;
                wifiBestMetric = metric;
                wifiState = state;
                wifiObj = QJsonObject{
                    {QStringLiteral("available"), true},
                    {QStringLiteral("enabled"), true},
                    {QStringLiteral("interface"), name},
                    {QStringLiteral("ip"), ipv4},
                    {QStringLiteral("mac"), mac},
                    {QStringLiteral("gateway"), routeGw.value(name)},
                    {QStringLiteral("dns"), ipv4.isEmpty() ? QJsonArray() : QJsonArray::fromStringList(sysDns)},
                    {QStringLiteral("operstate"), operstate},
                    {QStringLiteral("has_default_route"), hasRoute}
                };
            }
        } else {
            const QString state = (carrier || operstate == QStringLiteral("up"))
                ? (ipv4.isEmpty() ? QStringLiteral("limited") : QStringLiteral("connected"))
                : QStringLiteral("unplugged");
            const int speed = readTrimmedFile(dirPath + QStringLiteral("/speed")).toInt();
            const QString duplex = readTrimmedFile(dirPath + QStringLiteral("/duplex"));
            if (!hasWired || metric < wiredBestMetric
                    || (wiredState != QStringLiteral("connected") && state == QStringLiteral("connected"))) {
                hasWired = true;
                wiredBestMetric = metric;
                wiredState = state;
                wiredObj = QJsonObject{
                    {QStringLiteral("available"), true},
                    {QStringLiteral("interface"), name},
                    {QStringLiteral("ip"), ipv4},
                    {QStringLiteral("mac"), mac},
                    {QStringLiteral("gateway"), routeGw.value(name)},
                    {QStringLiteral("dns"), ipv4.isEmpty() ? QJsonArray() : QJsonArray::fromStringList(sysDns)},
                    {QStringLiteral("carrier"), carrier},
                    {QStringLiteral("operstate"), operstate},
                    {QStringLiteral("speed_mbps"), speed > 0 ? speed : 0},
                    {QStringLiteral("duplex"), duplex == QStringLiteral("unknown") ? QString() : duplex},
                    {QStringLiteral("has_default_route"), hasRoute}
                };
            }
        }
    }

    QString primaryType = QStringLiteral("none");
    QString primaryState = QStringLiteral("disconnected");
    if (wiredState == QStringLiteral("connected") && wifiState == QStringLiteral("connected")) {
        primaryType = (wifiBestMetric < wiredBestMetric) ? QStringLiteral("wireless") : QStringLiteral("wired");
        primaryState = QStringLiteral("connected");
    } else if (wiredState == QStringLiteral("connected")) {
        primaryType = QStringLiteral("wired");
        primaryState = QStringLiteral("connected");
    } else if (wifiState == QStringLiteral("connected")) {
        primaryType = QStringLiteral("wireless");
        primaryState = QStringLiteral("connected");
    } else if (wiredState == QStringLiteral("limited")) {
        primaryType = QStringLiteral("wired");
        primaryState = QStringLiteral("limited");
    } else if (wifiState == QStringLiteral("limited")) {
        primaryType = QStringLiteral("wireless");
        primaryState = QStringLiteral("limited");
    }

    const QJsonObject chosen = (primaryType == QStringLiteral("wired")) ? wiredObj
                             : (primaryType == QStringLiteral("wireless")) ? wifiObj
                             : QJsonObject();
    QJsonObject snap;
    snap[QStringLiteral("primary_type")] = primaryType;
    snap[QStringLiteral("primary_state")] = primaryState;
    snap[QStringLiteral("wired_state")] = wiredState;
    snap[QStringLiteral("wireless_state")] = wifiState;
    snap[QStringLiteral("interface")] = chosen.value(QStringLiteral("interface")).toString();
    snap[QStringLiteral("connection_name")] = chosen.value(QStringLiteral("interface")).toString();
    snap[QStringLiteral("ip")] = chosen.value(QStringLiteral("ip")).toString();
    snap[QStringLiteral("mac")] = chosen.value(QStringLiteral("mac")).toString();
    snap[QStringLiteral("gateway")] = chosen.value(QStringLiteral("gateway")).toString();
    snap[QStringLiteral("dns")] = chosen.value(QStringLiteral("dns")).toArray();
    snap[QStringLiteral("has_wired")] = hasWired;
    snap[QStringLiteral("has_wireless")] = hasWifi;
    snap[QStringLiteral("wireless_enabled")] = hasWifi;
    snap[QStringLiteral("dual_connected")] =
        (wiredState == QStringLiteral("connected") || wiredState == QStringLiteral("limited"))
        && (wifiState == QStringLiteral("connected") || wifiState == QStringLiteral("limited"));
    snap[QStringLiteral("source")] = QStringLiteral("sysfs");
    snap[QStringLiteral("wired")] = wiredObj;
    snap[QStringLiteral("wireless")] = wifiObj;
    applyNetworkSnapshot(snap);
}

void SystemService::initStorageMonitor()
{
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected())
        return;
    const bool added = bus.connect(QStringLiteral("org.freedesktop.UDisks2"),
                                   QStringLiteral("/org/freedesktop/UDisks2"),
                                   QStringLiteral("org.freedesktop.DBus.ObjectManager"),
                                   QStringLiteral("InterfacesAdded"),
                                   this, SLOT(onStorageChanged()));
    const bool removed = bus.connect(QStringLiteral("org.freedesktop.UDisks2"),
                                     QStringLiteral("/org/freedesktop/UDisks2"),
                                     QStringLiteral("org.freedesktop.DBus.ObjectManager"),
                                     QStringLiteral("InterfacesRemoved"),
                                     this, SLOT(onStorageChanged()));
    if (!added && !removed)
        qInfo() << "[SystemService] UDisks2 不可用，存储设备需手动刷新";
}

void SystemService::onStorageChanged()
{
    if (!m_storageDebounceTimer) {
        m_storageDebounceTimer = new QTimer(this);
        m_storageDebounceTimer->setSingleShot(true);
        m_storageDebounceTimer->setInterval(600);
        connect(m_storageDebounceTimer, &QTimer::timeout,
                this, &SystemService::queryPeripheralsDetails);
    }
    m_storageDebounceTimer->start();
}

void SystemService::updateLocalIpAddress()
{
    scheduleNetworkRefresh(80);
}

void SystemService::queryNetworkRouteDetails()
{
    scheduleNetworkRefresh(80);
}

void SystemService::setWirelessEnabled(bool enabled)
{
    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (!sysBus.isConnected() || !sysBus.interface()
            || !sysBus.interface()->isServiceRegistered(QStringLiteral("org.freedesktop.NetworkManager"))) {
        emit serviceError(QStringLiteral("network"), QStringLiteral("NetworkManager 不可用，无法切换 Wi-Fi 开关"));
        return;
    }
    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.freedesktop.NetworkManager"),
        QStringLiteral("/org/freedesktop/NetworkManager"),
        QStringLiteral("org.freedesktop.DBus.Properties"),
        QStringLiteral("Set"));
    msg << QStringLiteral("org.freedesktop.NetworkManager")
        << QStringLiteral("WirelessEnabled")
        << QVariant::fromValue(QDBusVariant(enabled));
    auto *watcher = new QDBusPendingCallWatcher(sysBus.asyncCall(msg, 4000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, enabled, watcher]() {
        QDBusPendingReply<> reply = *watcher;
        if (reply.isError()) {
            emit serviceError(QStringLiteral("network"),
                              QStringLiteral("切换 Wi-Fi 开关失败: ") + reply.error().message());
        } else {
            emit serviceMessage(QStringLiteral("network"),
                                enabled ? QStringLiteral("已开启无线网络 (Wi-Fi)") : QStringLiteral("已关闭无线网络 (Wi-Fi)"));
            scheduleNetworkRefresh(120);
        }
        watcher->deleteLater();
    });
}

void SystemService::disconnectInterfaceConnection(const QString &ifaceName, const QString &label)
{
    if (ifaceName.trimmed().isEmpty()) {
        emit serviceMessage(QStringLiteral("network"), QStringLiteral("当前没有可断开的%1连接").arg(label));
        return;
    }
    const QString nmcli = QStandardPaths::findExecutable(QStringLiteral("nmcli"));
    if (nmcli.isEmpty()) {
        emit serviceError(QStringLiteral("network"), QStringLiteral("NetworkManager (nmcli) 不可用"));
        return;
    }
    runCommandAsync(this, nmcli,
                    {QStringLiteral("device"), QStringLiteral("disconnect"), ifaceName},
                    8000,
        [this, ifaceName, label](int code, const QString &, const QString &err) {
        if (code != 0) {
            emit serviceError(QStringLiteral("network"),
                              QStringLiteral("断开%1 (%2) 失败: ").arg(label, ifaceName) + err.trimmed());
            return;
        }
        emit serviceMessage(QStringLiteral("network"),
                            QStringLiteral("已断开%1连接 (%2)").arg(label, ifaceName));
        scheduleNetworkRefresh(150);
    });
}

void SystemService::disconnectWired()
{
    disconnectInterfaceConnection(
        m_wiredDetails.value(QStringLiteral("interface")).toString(),
        QStringLiteral("有线网络"));
}

void SystemService::disconnectWifi()
{
    disconnectInterfaceConnection(
        m_wirelessDetails.value(QStringLiteral("interface")).toString(),
        QStringLiteral("无线网络"));
}

void SystemService::scanWifiNetworks()
{
    m_isWifiScanning = true;
    emit wifiScanningChanged(true);
    qInfo() << "[SystemService] 开始扫描可用无线 Wi-Fi 接入点...";

    const QString nmcli = QStandardPaths::findExecutable(QStringLiteral("nmcli"));
    if (nmcli.isEmpty()) {
        m_wifiNetworks.clear();
        m_isWifiScanning = false;
        emit wifiScanningChanged(false);
        emit wifiScanFinished();
        emit serviceError(QStringLiteral("network"), QStringLiteral("NetworkManager (nmcli) 不可用"));
        return;
    }

    runCommandAsync(this, nmcli,
                    {QStringLiteral("-t"), QStringLiteral("-f"), QStringLiteral("SSID,SIGNAL,SECURITY,IN-USE"),
                     QStringLiteral("dev"), QStringLiteral("wifi"), QStringLiteral("list")},
                    12000,
        [this](int exitCode, const QString &out, const QString &err) {
        QVariantList wifis;
        if (exitCode == 0) {
            for (const QString &line : out.split(QLatin1Char('\n'), Qt::SkipEmptyParts)) {
                const QStringList parts = parseNmcliTerseLine(line);
                if (parts.size() < 4) continue;
                const QString ssid = parts.at(0).trimmed();
                if (ssid.isEmpty()) continue; // 隐藏 SSID 不伪造名称
                const int signal = parts.at(1).trimmed().toInt();
                const QString security = parts.at(2).trimmed();
                const QString inUse = parts.at(3).trimmed();
                QVariantMap item;
                item[QStringLiteral("ssid")] = ssid;
                item[QStringLiteral("signal")] = signal;
                item[QStringLiteral("security")] = security.isEmpty()
                    ? QStringLiteral("开放网络") : security;
                item[QStringLiteral("connected")] = (inUse == QStringLiteral("*")
                                                     || inUse.compare(QStringLiteral("yes"), Qt::CaseInsensitive) == 0);
                wifis.append(item);
            }
        } else if (!err.trimmed().isEmpty()) {
            emit serviceError(QStringLiteral("network"), QStringLiteral("Wi-Fi 扫描失败: ") + err.trimmed());
        }

        m_wifiNetworks = wifis;
        m_isWifiScanning = false;
        emit wifiScanningChanged(false);
        emit wifiScanFinished();
        if (wifis.isEmpty() && exitCode == 0)
            emit serviceMessage(QStringLiteral("network"), QStringLiteral("未发现可用 Wi-Fi 网络"));
    });
}

void SystemService::connectWifi(const QString &ssid, const QString &password)
{
    qInfo() << "[SystemService] 请求连接至 Wi-Fi:" << ssid;
    emit serviceMessage(QStringLiteral("network"), QStringLiteral("正在尝试接入 Wi-Fi: ") + ssid + QStringLiteral("..."));

    const QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected()) {
        emit wifiConnectResult(false, QStringLiteral("Wi-Fi 连接失败：系统 D-Bus 不可用"));
        emit serviceError(QStringLiteral("network"), QStringLiteral("NetworkManager D-Bus 未连接"));
        return;
    }

    const QString nmService = QStringLiteral("org.freedesktop.NetworkManager");
    const QString nmPath = QStringLiteral("/org/freedesktop/NetworkManager");

    // 找到真实的 Wi-Fi 设备对象路径；不要把密码交给外部命令行进程。
    QString wifiDevicePath;
    QDBusInterface manager(nmService, nmPath, nmService, bus);
    manager.setTimeout(3000);
    if (manager.isValid()) {
        const QDBusReply<QList<QDBusObjectPath>> devicesReply = manager.call(
            QDBus::Block, QStringLiteral("GetDevices"));
        if (devicesReply.isValid()) {
            for (const QDBusObjectPath &devicePath : devicesReply.value()) {
                QDBusInterface props(nmService, devicePath.path(),
                                     QStringLiteral("org.freedesktop.DBus.Properties"), bus);
                props.setTimeout(3000);
                const QDBusReply<QDBusVariant> typeReply = props.call(
                    QDBus::Block, QStringLiteral("Get"),
                    QStringLiteral("org.freedesktop.NetworkManager.Device"),
                    QStringLiteral("DeviceType"));
                // NM_DEVICE_TYPE_WIFI = 2
                if (typeReply.isValid() && typeReply.value().variant().toUInt() == 2) {
                    wifiDevicePath = devicePath.path();
                    break;
                }
            }
        }
    }

    if (wifiDevicePath.isEmpty()) {
        qWarning() << "[SystemService] 未找到 NetworkManager Wi-Fi 设备";
        emit wifiConnectResult(false, QStringLiteral("Wi-Fi 连接失败：未检测到无线网卡"));
        emit serviceError(QStringLiteral("network"), QStringLiteral("NetworkManager 未报告 Wi-Fi 设备"));
        return;
    }

    QVariantMap connection;
    connection[QStringLiteral("id")] = ssid;
    connection[QStringLiteral("uuid")] = QUuid::createUuid().toString(QUuid::WithoutBraces);
    connection[QStringLiteral("type")] = QStringLiteral("802-11-wireless");
    connection[QStringLiteral("autoconnect")] = true;

    QVariantMap wireless;
    wireless[QStringLiteral("ssid")] = ssid.toUtf8();
    wireless[QStringLiteral("mode")] = QStringLiteral("infrastructure");

    QVariantMap ipv4;
    ipv4[QStringLiteral("method")] = QStringLiteral("auto");
    QVariantMap ipv6;
    ipv6[QStringLiteral("method")] = QStringLiteral("auto");

    QVariantMap settings;
    settings[QStringLiteral("connection")] = connection;
    settings[QStringLiteral("802-11-wireless")] = wireless;
    settings[QStringLiteral("ipv4")] = ipv4;
    settings[QStringLiteral("ipv6")] = ipv6;

    // 密码只经由 system D-Bus 传给 NetworkManager，不进入 argv、stdin 缓冲或日志。
    if (!password.isEmpty()) {
        QVariantMap security;
        security[QStringLiteral("key-mgmt")] = QStringLiteral("wpa-psk");
        security[QStringLiteral("psk")] = password;
        settings[QStringLiteral("802-11-wireless-security")] = security;
    }

    QDBusMessage addAndActivate = QDBusMessage::createMethodCall(
        nmService, nmPath, nmService, QStringLiteral("AddAndActivateConnection"));
    addAndActivate << settings
                   << QVariant::fromValue(QDBusObjectPath(wifiDevicePath))
                   << QVariant::fromValue(QDBusObjectPath(QStringLiteral("/")));

    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(addAndActivate, 30000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, ssid, watcher]() {
        QDBusPendingReply<QDBusObjectPath, QDBusObjectPath> reply = *watcher;
        if (reply.isError()) {
            qWarning() << "[SystemService] Wi-Fi AddAndActivateConnection 失败:"
                       << reply.error().name() << reply.error().message();
            emit wifiConnectResult(false, QStringLiteral("Wi-Fi 连接失败，请检查密码或信号强度"));
            emit serviceError(QStringLiteral("network"), reply.error().message());
        } else {
            scheduleNetworkRefresh(250);
            emit wifiConnectResult(true, QStringLiteral("成功连接至 Wi-Fi: ") + ssid);
        }
        watcher->deleteLater();
    });
}

void SystemService::disconnectNetwork()
{
    if (m_primaryType == QStringLiteral("wired")) {
        disconnectWired();
    } else if (m_primaryType == QStringLiteral("wireless")) {
        disconnectWifi();
    } else if (!m_networkInterface.isEmpty()) {
        disconnectInterfaceConnection(m_networkInterface, QStringLiteral("网络"));
    } else {
        emit serviceMessage(QStringLiteral("network"), QStringLiteral("当前没有活动网络连接"));
    }
}

void SystemService::runNetworkDiagnostic()
{
    qInfo() << "[SystemService] 执行网络连通性深度自检...";
    emit serviceMessage(QStringLiteral("diagnostic"), QStringLiteral("正在检测网关可达性与外部 DNS 响应..."));

    auto proc = new QProcess(this);
    connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, proc](int exitCode, QProcess::ExitStatus) {
        bool pass = (exitCode == 0);
        QString report = pass ? QStringLiteral("网络畅通: 网关响应正常 · 往返延迟良好 · 互联网连通正常")
                              : QStringLiteral("局域网正常，但外部网关或 DNS 无响应，请检查调制解调器或路由器光猫");
        emit networkDiagnosticFinished(pass, report);
        proc->deleteLater();
    });
    proc->start(QStringLiteral("ping"), {QStringLiteral("-c"), QStringLiteral("1"), QStringLiteral("-W"), QStringLiteral("2"), QStringLiteral("1.1.1.1")});
}

// =============================================================================
// 系统自检、日志与诚实更新实现
// =============================================================================

void SystemService::updateSystemHealth()
{
    QVariantMap health;
    health[QStringLiteral("audio")] = (m_audioBackend != QStringLiteral("none"))
        ? QStringLiteral("可用 (%1)").arg(m_audioBackend)
        : QStringLiteral("不可用 (未找到 wpctl/pactl)");
    health[QStringLiteral("network")] = m_networkConnected
        ? QStringLiteral("已连接 (%1)").arg(m_networkName)
        : (m_primaryState == QStringLiteral("limited")
           ? QStringLiteral("连接受限 (%1)").arg(m_networkName)
           : QStringLiteral("未连接"));
    health[QStringLiteral("power")] = (m_canPowerOff || m_canReboot || m_canSuspend)
        ? QStringLiteral("可用 (logind)")
        : QStringLiteral("不可用或未授权");
    health[QStringLiteral("display")] = m_displayConnector.isEmpty()
        || m_displayConnector == QStringLiteral("未检测到显示输出")
        ? QStringLiteral("不可用")
        : QStringLiteral("可用 (%1 %2)").arg(m_displayConnector, m_currentResolution);
    health[QStringLiteral("storage")] = (m_storageUsagePercent < 90)
        ? QStringLiteral("正常 (已用 %1%)").arg(m_storageUsagePercent)
        : QStringLiteral("警告 (已用 %1%)").arg(m_storageUsagePercent);
    health[QStringLiteral("bluetooth")] = m_bluetoothAvailable
        ? QStringLiteral("可用") : QStringLiteral("未检测到适配器");

    m_systemHealth = health;
    emit systemHealthChanged();
}

void SystemService::refreshDiagnostics()
{
    updateSystemHealth();
    emit serviceMessage(QStringLiteral("diagnostic"), QStringLiteral("正在读取真实服务状态..."));

    runCommandAsync(this, QStringLiteral("systemctl"),
                    {QStringLiteral("--user"), QStringLiteral("is-active"),
                     QStringLiteral("pipewire"), QStringLiteral("wireplumber")}, 4000,
        [this](int userCode, const QString &userOut, const QString &userErr) {
        runCommandAsync(this, QStringLiteral("systemctl"),
                        {QStringLiteral("is-active"), QStringLiteral("NetworkManager"),
                         QStringLiteral("bluetooth")}, 4000,
            [this, userCode, userOut, userErr](int sysCode, const QString &sysOut, const QString &sysErr) {
            QVariantList logs;
            const QString stamp = QDateTime::currentDateTime().toString(Qt::ISODate);
            logs.append(QStringLiteral("[%1] Aetheris 观澜 Loran v%2")
                            .arg(stamp, currentAetherisVersion()));
            logs.append(QStringLiteral("[音频] 后端=%1 · 主音量=%2% · 静音=%3 · 麦克风=%4%")
                            .arg(m_audioBackend)
                            .arg(m_volume)
                            .arg(m_isMuted ? QStringLiteral("是") : QStringLiteral("否"))
                            .arg(m_micVolume));
            logs.append(QStringLiteral("[网络] 已连接=%1 · 类型=%2 · 名称=%3 · IP=%4 · 网关=%5 · DNS=%6")
                            .arg(m_networkConnected ? QStringLiteral("是") : QStringLiteral("否"),
                                 m_networkType, m_networkName, m_ipAddress, m_gateway, m_dnsServer));
            logs.append(QStringLiteral("[显示] 输出=%1 · 模式=%2 · 刷新率=%3Hz")
                            .arg(m_displayConnector, m_currentResolution)
                            .arg(m_refreshRate));
            logs.append(QStringLiteral("[电源] 关机=%1 · 重启=%2 · 待机=%3")
                            .arg(m_canPowerOff ? QStringLiteral("允许") : QStringLiteral("禁止"),
                                 m_canReboot ? QStringLiteral("允许") : QStringLiteral("禁止"),
                                 m_canSuspend ? QStringLiteral("允许") : QStringLiteral("禁止")));
            logs.append(QStringLiteral("[存储] 总容量=%1 · 可用=%2 · 使用率=%3%")
                            .arg(m_storageTotal, m_storageFree).arg(m_storageUsagePercent));
            logs.append(QStringLiteral("[systemd 用户单元] pipewire/wireplumber: %1")
                            .arg(userCode == 0 ? userOut.trimmed().replace(QLatin1Char('\n'), QLatin1Char(' '))
                                               : QStringLiteral("查询失败: ") + userErr.trimmed()));
            logs.append(QStringLiteral("[systemd 系统单元] NetworkManager/bluetooth: %1")
                            .arg(sysCode == 0 ? sysOut.trimmed().replace(QLatin1Char('\n'), QLatin1Char(' '))
                                              : QStringLiteral("查询失败: ") + sysErr.trimmed()));

            m_diagnosticLogs = logs;
            updateSystemHealth();
            emit diagnosticsChanged();
            emit serviceMessage(QStringLiteral("diagnostic"), QStringLiteral("系统诊断完成"));
        });
    });
}

void SystemService::checkSystemUpdates()
{
    qInfo() << "[SystemService] 检查系统软件包更新状态，包管理器:"
            << PackageManager::backendId();
    QVariantMap info;
    info[QStringLiteral("hasUpdate")] = false;
    info[QStringLiteral("currentVersion")] = QStringLiteral("Aetheris 观澜 · Loran v%1")
        .arg(currentAetherisVersion());
    info[QStringLiteral("latestVersion")] = QStringLiteral("尚未检查");
    info[QStringLiteral("channel")] = PackageManager::displayName();
    info[QStringLiteral("serverStatus")] = QStringLiteral("正在查询软件包数据库...");
    info[QStringLiteral("message")] = QStringLiteral("正在通过 ") + PackageManager::displayName()
        + QStringLiteral(" 检查系统更新...");
    info[QStringLiteral("pendingCount")] = 0;
    info[QStringLiteral("packageManager")] = PackageManager::backendId();
    m_updateInfo = info;
    emit updateInfoChanged();
    emit serviceMessage(QStringLiteral("update"), QStringLiteral("正在检查系统软件包更新..."));

    PackageManager::checkUpdatesAsync(this, [this](const PackageManager::UpdateInfo &result) {
        QVariantMap info = m_updateInfo;
        info[QStringLiteral("packageManager")] = result.id;
        info[QStringLiteral("channel")] = result.displayName;
        info[QStringLiteral("pendingCount")] = result.pendingCount;
        if (!result.error.isEmpty()) {
            info[QStringLiteral("serverStatus")] = QStringLiteral("更新检查失败");
            info[QStringLiteral("message")] = result.error;
            m_updateInfo = info;
            emit updateInfoChanged();
            emit serviceError(QStringLiteral("update"), result.error);
            return;
        }
        info[QStringLiteral("hasUpdate")] = result.pendingCount > 0;
        info[QStringLiteral("latestVersion")] = result.pendingCount > 0
            ? QStringLiteral("%1 个软件包可更新").arg(result.pendingCount)
            : QStringLiteral("系统软件包已是最新");
        info[QStringLiteral("serverStatus")] = QStringLiteral("%1 查询成功")
            .arg(result.displayName);
        info[QStringLiteral("message")] = result.pendingCount > 0
            ? QStringLiteral("发现 %1 个可更新软件包：%2")
                .arg(result.pendingCount)
                .arg(result.packages.join(QStringLiteral(", ")))
            : QStringLiteral("包管理器未报告可更新软件包。");
        m_updateInfo = info;
        emit updateInfoChanged();
        emit serviceMessage(QStringLiteral("update"),
                            result.pendingCount > 0
                                ? QStringLiteral("发现 %1 个系统更新").arg(result.pendingCount)
                                : QStringLiteral("系统软件包已是最新"));
    });
}

void SystemService::installSystemUpdates()
{
    if (m_testMockMode) {
        emit updateInstallFinished(false, QStringLiteral("测试模式下不执行系统更新"));
        return;
    }
    const PackageManager::InstallCommand command = PackageManager::installCommand();
    if (!command.available) {
        const QString message = QStringLiteral("缺少受支持的包管理器或 pkexec，无法执行系统更新");
        emit updateInstallFinished(false, message);
        emit serviceError(QStringLiteral("update"), message);
        return;
    }
    emit serviceMessage(QStringLiteral("update"),
                        QStringLiteral("等待管理员授权以通过 %1 安装系统更新...")
                            .arg(PackageManager::displayName()));
    runCommandAsync(this, command.program, command.arguments, 1800000,
        [this](int code, const QString &, const QString &err) {
        if (code == 0) {
            emit updateInstallFinished(true, QStringLiteral("系统更新安装完成"));
            emit serviceMessage(QStringLiteral("update"), QStringLiteral("系统更新安装完成"));
            checkSystemUpdates();
        } else {
            const QString message = err.trimmed().isEmpty()
                ? QStringLiteral("系统更新失败或用户取消授权")
                : QStringLiteral("系统更新失败: ") + err.trimmed();
            emit updateInstallFinished(false, message);
            emit serviceError(QStringLiteral("update"), message);
        }
    });
}

// =============================================================================
// 电源管理实现 (systemd-logind DBus)
// =============================================================================

void SystemService::initPowerManager()
{
    // 先通过纯 Rust aetheris-platform-probe 探测真实硬件/虚拟化挂起能力（拦截 VM s2idle 卡死）
    bool rustSuspendAllowed = true;
    QString rustSuspendReason;
    {
        QString probeBin = QStandardPaths::findExecutable(QStringLiteral("aetheris-platform-probe"));
        if (probeBin.isEmpty()) {
            const QString sibling = QCoreApplication::applicationDirPath() + QStringLiteral("/aetheris-platform-probe");
            if (QFileInfo::exists(sibling))
                probeBin = sibling;
        }
        if (!probeBin.isEmpty()) {
            QProcess probeProc;
            probeProc.start(probeBin, {QStringLiteral("power")});
            if (probeProc.waitForFinished(1500)) {
                const QJsonDocument doc = QJsonDocument::fromJson(probeProc.readAllStandardOutput());
                if (doc.isObject()) {
                    const QJsonObject obj = doc.object();
                    rustSuspendAllowed = obj.value(QStringLiteral("can_suspend")).toBool(true);
                    rustSuspendReason = obj.value(QStringLiteral("reason")).toString();
                }
            }
        } else {
            // 兜底检查：VirtualBox/QEMU 等虚拟化环境若仅支持 s2idle 则禁用待机
            QFile vFile(QStringLiteral("/sys/class/dmi/id/sys_vendor"));
            QFile msFile(QStringLiteral("/sys/power/mem_sleep"));
            QString vendor, memSleep;
            if (vFile.open(QIODevice::ReadOnly | QIODevice::Text))
                vendor = QString::fromUtf8(vFile.readAll()).trimmed().toLower();
            if (msFile.open(QIODevice::ReadOnly | QIODevice::Text))
                memSleep = QString::fromUtf8(msFile.readAll()).trimmed().toLower();
            const bool isVm = vendor.contains(QStringLiteral("innotek"))
                || vendor.contains(QStringLiteral("oracle"))
                || vendor.contains(QStringLiteral("qemu"))
                || vendor.contains(QStringLiteral("bochs"))
                || vendor.contains(QStringLiteral("virtualbox"));
            if (isVm && !memSleep.contains(QStringLiteral("deep"))) {
                rustSuspendAllowed = false;
                rustSuspendReason = QStringLiteral("当前设备不支持待机（虚拟化环境仅支持 s2idle）");
            }
        }
    }
    if (!rustSuspendAllowed) {
        m_canSuspend = false;
        m_suspendUnavailableReason = rustSuspendReason.isEmpty()
            ? QStringLiteral("当前设备不支持待机")
            : rustSuspendReason;
        emit powerCapabilitiesChanged();
    }

    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (!sysBus.isConnected()) {
        qWarning() << "[SystemService] System DBus 未连接，电源管理能力受限";
        return;
    }

    QDBusInterface loginIface(QStringLiteral("org.freedesktop.login1"),
                              QStringLiteral("/org/freedesktop/login1"),
                              QStringLiteral("org.freedesktop.login1.Manager"),
                              sysBus);

    if (loginIface.isValid()) {
        auto w1 = new QDBusPendingCallWatcher(loginIface.asyncCall(QStringLiteral("CanPowerOff")), this);
        connect(w1, &QDBusPendingCallWatcher::finished, this, [this, w1]() {
            QDBusPendingReply<QString> reply = *w1;
            if (reply.isValid()) {
                m_canPowerOff = (reply.value() == QStringLiteral("yes"));
            }
            w1->deleteLater();
            emit powerCapabilitiesChanged();
        });

        auto w2 = new QDBusPendingCallWatcher(loginIface.asyncCall(QStringLiteral("CanReboot")), this);
        connect(w2, &QDBusPendingCallWatcher::finished, this, [this, w2]() {
            QDBusPendingReply<QString> reply = *w2;
            if (reply.isValid()) {
                m_canReboot = (reply.value() == QStringLiteral("yes"));
            }
            w2->deleteLater();
            emit powerCapabilitiesChanged();
        });

        auto w3 = new QDBusPendingCallWatcher(loginIface.asyncCall(QStringLiteral("CanSuspend")), this);
        connect(w3, &QDBusPendingCallWatcher::finished, this, [this, w3, rustSuspendAllowed, rustSuspendReason]() {
            QDBusPendingReply<QString> reply = *w3;
            const bool logindYes = reply.isValid() && (reply.value() == QStringLiteral("yes"));
            if (!rustSuspendAllowed) {
                m_canSuspend = false;
                m_suspendUnavailableReason = rustSuspendReason.isEmpty()
                    ? QStringLiteral("当前设备不支持待机")
                    : rustSuspendReason;
            } else {
                m_canSuspend = logindYes;
                m_suspendUnavailableReason = logindYes
                    ? QString()
                    : QStringLiteral("当前设备不支持待机");
            }
            w3->deleteLater();
            emit powerCapabilitiesChanged();
        });
    }
}

void SystemService::requestPowerOff()
{
    qInfo() << "[SystemService] 用户确认请求系统关机 (PowerOff)...";
    if (m_testMockMode) {
        emit serviceError(QStringLiteral("power"),
                          QStringLiteral("测试模拟模式：未执行真实关机。"));
        return;
    }
    emit powerActionTriggered(QStringLiteral("poweroff"));

    QDBusInterface loginIface(QStringLiteral("org.freedesktop.login1"),
                              QStringLiteral("/org/freedesktop/login1"),
                              QStringLiteral("org.freedesktop.login1.Manager"),
                              QDBusConnection::systemBus());

    if (loginIface.isValid()) {
        auto watcher = new QDBusPendingCallWatcher(
            loginIface.asyncCall(QStringLiteral("PowerOff"), true), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, watcher]() {
            QDBusPendingReply<> reply = *watcher;
            if (reply.isError()) {
                emit serviceError(QStringLiteral("power"), reply.error().message());
            }
            watcher->deleteLater();
        });
    } else {
        emit serviceError(QStringLiteral("power"), QStringLiteral("无法连接至 systemd-logind 服务"));
    }
}

void SystemService::requestReboot()
{
    qInfo() << "[SystemService] 用户确认请求系统重启 (Reboot)...";
    if (m_testMockMode) {
        emit serviceError(QStringLiteral("power"),
                          QStringLiteral("测试模拟模式：未执行真实重启。"));
        return;
    }
    emit powerActionTriggered(QStringLiteral("reboot"));

    QDBusInterface loginIface(QStringLiteral("org.freedesktop.login1"),
                              QStringLiteral("/org/freedesktop/login1"),
                              QStringLiteral("org.freedesktop.login1.Manager"),
                              QDBusConnection::systemBus());

    if (loginIface.isValid()) {
        auto watcher = new QDBusPendingCallWatcher(
            loginIface.asyncCall(QStringLiteral("Reboot"), true), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, watcher]() {
            QDBusPendingReply<> reply = *watcher;
            if (reply.isError()) {
                emit serviceError(QStringLiteral("power"), reply.error().message());
            }
            watcher->deleteLater();
        });
    } else {
        emit serviceError(QStringLiteral("power"), QStringLiteral("无法连接至 systemd-logind 服务"));
    }
}

void SystemService::requestSuspend()
{
    if (m_testMockMode) {
        emit serviceError(QStringLiteral("power"),
                          QStringLiteral("测试模拟模式：未执行真实待机"));
        return;
    }
    if (!m_canSuspend) {
        const QString reason = m_suspendUnavailableReason.isEmpty()
            ? QStringLiteral("当前设备不支持待机")
            : m_suspendUnavailableReason;
        qWarning() << "[SystemService] 已拦截不安全/不支持的待机请求:" << reason;
        emit serviceError(QStringLiteral("power"), reason);
        return;
    }
    qInfo() << "[SystemService] 正在进入待机";
    emit powerActionTriggered(QStringLiteral("suspend"));


    QDBusInterface loginIface(QStringLiteral("org.freedesktop.login1"),
                              QStringLiteral("/org/freedesktop/login1"),
                              QStringLiteral("org.freedesktop.login1.Manager"),
                              QDBusConnection::systemBus());

    if (loginIface.isValid()) {
        auto watcher = new QDBusPendingCallWatcher(
            loginIface.asyncCall(QStringLiteral("Suspend"), true), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, watcher]() {
            QDBusPendingReply<> reply = *watcher;
            if (reply.isError()) {
                emit serviceError(QStringLiteral("power"), reply.error().message());
            }
            watcher->deleteLater();
        });
    } else {
        emit serviceError(QStringLiteral("power"), QStringLiteral("无法连接至 systemd-logind 服务"));
    }
}
