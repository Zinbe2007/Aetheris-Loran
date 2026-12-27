#include "app_manager.h"

#include <QDir>
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QTextStream>
#include <QStandardPaths>
#include <QFileInfo>
#include <QJsonObject>
#include <QTimer>
#include <QDebug>
#include <QRegularExpression>
#include <QLocale>
#include <QPointer>
#include <QSet>
#include <QTimer>

namespace {

// 应用库展示大屏可启动入口，不是桌面环境的完整应用菜单。
// 这里只过滤展示列表，所有条目仍写入 m_appMap，launchDesktopId() 不受影响。
bool hasCategoryToken(const QString &categories, const QString &token)
{
    const QStringList parts = categories.split(QLatin1Char(';'), Qt::SkipEmptyParts);
    for (const QString &part : parts) {
        if (part.trimmed().compare(token, Qt::CaseInsensitive) == 0)
            return true;
    }
    return false;
}

bool isSelfEntry(const QString &desktopId, const QString &execCmd)
{
    if (desktopId == QStringLiteral("aetheris.desktop")
            || desktopId == QStringLiteral("aetheris-loran.desktop")) {
        return true;
    }
    const QString program = QFileInfo(execCmd.section(QLatin1Char(' '), 0, 0).trimmed()).fileName();
    return program == QStringLiteral("aetheris-loran")
            || program == QStringLiteral("appAetherisLoran")
            || program == QStringLiteral("aetheris");
}

bool isVisibleLibraryApp(const QString &desktopId, const QString &execCmd,
                       const QString &categories, bool terminal)
{
    // 开发/维护逃生口：仅用于宿主调试，不作为产品 UI。
    if (qEnvironmentVariableIsSet("AETHERIS_APP_LIBRARY_SHOW_ALL"))
        return true;

    if (terminal)
        return false;

    if (isSelfEntry(desktopId, execCmd))
        return false;

    // 内置 SettingsPage 已接管系统设置；桌面设置面板不进入应用库。
    if (desktopId == QStringLiteral("cinnamon-settings.desktop")
            || desktopId.startsWith(QStringLiteral("cinnamon-settings-"))) {
        return false;
    }

    // 明确有大屏使用价值的扩展应用：即使落入 Network/AudioVideo 等
    // “默认折叠”类别，也应保留一个可理解的主入口。
    static const QSet<QString> alwaysVisibleIds = {
        QStringLiteral("kodi.desktop"),
        QStringLiteral("org.xbmc.kodi.desktop"),
        // KDE Connect 主应用用于手机配对/遥控；指示器与短信子项仍隐藏。
        QStringLiteral("org.kde.kdeconnect.app.desktop")
    };
    if (alwaysVisibleIds.contains(desktopId))
        return true;

    // 游戏与教育内容是大屏的正向扩展，不因同时带有 Network/Development
    // 分类而被误隐藏（例如 Steam、RetroArch、Scratch）。
    if (hasCategoryToken(categories, QStringLiteral("Game"))
            || hasCategoryToken(categories, QStringLiteral("Education"))) {
        return true;
    }

    // 桌面/开发/系统管理类入口：保留软件包与启动映射，只是不进入应用库。
    static const QStringList hiddenCategories = {
        QStringLiteral("Development"),
        QStringLiteral("Debugger"),
        QStringLiteral("IDE"),
        QStringLiteral("TerminalEmulator"),
        QStringLiteral("TextEditor"),
        QStringLiteral("Monitor"),
        QStringLiteral("Filesystem"),
        QStringLiteral("Settings"),
        QStringLiteral("PackageManager"),
        QStringLiteral("Emulator"),
        QStringLiteral("Network"),
        QStringLiteral("System")
    };
    for (const QString &token : hiddenCategories) {
        if (hasCategoryToken(categories, token))
            return false;
    }

    // 外部音视频播放器与内置影视中心重复；mpv 作为唯一保留的兜底入口，
    // 其软件包同时是 libmpv 播放后端，绝不能因为隐藏入口而卸载。
    const bool isExternalPlayer = hasCategoryToken(categories, QStringLiteral("AudioVideo"))
            || hasCategoryToken(categories, QStringLiteral("Player"))
            || hasCategoryToken(categories, QStringLiteral("Video"));
    if (isExternalPlayer && desktopId != QStringLiteral("mpv.desktop"))
        return false;

    // 分类不可靠的桌面小工具/厂商面板，按 desktop id 精确隐藏。
    static const QSet<QString> hiddenIds = {
        QStringLiteral("qv4l2.desktop"),
        QStringLiteral("qvidcap.desktop"),
        QStringLiteral("haruna.desktop"),
        QStringLiteral("org.kde.haruna.desktop"),
        QStringLiteral("celluloid.desktop"),
        QStringLiteral("vlc.desktop"),
        QStringLiteral("stoken-gui.desktop"),
        QStringLiteral("stoken-gui-small.desktop"),
        QStringLiteral("kbd-layout-viewer5.desktop"),
        QStringLiteral("org.kde.plasma.emojier.desktop"),
        QStringLiteral("org.kde.spectacle.desktop"),
        QStringLiteral("wechat.desktop"),
        QStringLiteral("com.leon.deepseek-harness.desktop"),
        QStringLiteral("yad-icon-browser.desktop")
    };
    if (hiddenIds.contains(desktopId))
        return false;

    return true;
}

} // namespace

AppManager::AppManager(QObject *parent)
    : QObject(parent)
{
    scanDesktopFiles();
}

AppManager::~AppManager()
{
    for (const ManagedProcessEntry &entry : std::as_const(m_processes)) {
        if (entry.process && entry.process->state() != QProcess::NotRunning) {
            entry.process->terminate();
            if (!entry.process->waitForFinished(1200)) {
                entry.process->kill();
                entry.process->waitForFinished(400);
            }
        }
        if (entry.process) {
            entry.process->disconnect(this);
            delete entry.process;
        }
    }
    m_processes.clear();
}

bool AppManager::isAppRunning() const
{
    for (const ManagedProcessEntry &entry : m_processes) {
        if (entry.process && entry.process->state() != QProcess::NotRunning)
            return true;
    }
    return false;
}

QString AppManager::runningAppId() const
{
    return m_runningAppId;
}

QString AppManager::runningAppName() const
{
    return m_runningAppName;
}

QVariantList AppManager::runningApps() const
{
    QVariantList out;
    for (const ManagedProcessEntry &entry : m_processes) {
        if (!entry.process || entry.process->state() == QProcess::NotRunning)
            continue;
        QVariantMap map;
        map.insert(QStringLiteral("pid"), entry.pid);
        map.insert(QStringLiteral("appId"), entry.appId);
        map.insert(QStringLiteral("name"), entry.appName);
        map.insert(QStringLiteral("icon"), entry.icon);
        map.insert(QStringLiteral("desktopFile"), entry.desktopFile);
        map.insert(QStringLiteral("startedAt"), entry.startedAtUnix);
        map.insert(QStringLiteral("lastActiveAt"), entry.lastActiveAtUnix);
        map.insert(QStringLiteral("isForeground"), entry.appId == m_runningAppId);
        out.append(map);
    }
    return out;
}

QVariantList AppManager::installedApps() const
{
    return m_installedApps;
}

int AppManager::totalAppsCount() const
{
    return m_allAppsCount;
}

int AppManager::hiddenAppsCount() const
{
    return m_hiddenAppsCount;
}

void AppManager::refreshInstalledApps()
{
    scanDesktopFiles();
}

QVariantMap AppManager::getAppInfo(const QString &appId) const
{
    return m_appMap.value(appId);
}

bool AppManager::launchDesktopId(const QString &desktopId)
{
    QString id = desktopId;
    if (!id.endsWith(".desktop")) {
        id += ".desktop";
    }
    if (m_appMap.contains(id)) {
        QVariantMap info = m_appMap.value(id);
        return launchApp(info.value("appId").toString(),
                         info.value("desktopFile").toString(),
                         info.value("exec").toString(),
                         info.value("name").toString());
    }
    return launchApp(desktopId, desktopId);
}

bool AppManager::launchApp(const QString &appId, const QString &desktopFile, const QString &execCmd, const QString &title)
{
    // 1. 允许并行多任务：新应用全屏拉起，先前应用自动转入后台保持运行。
    //    若同一 appId 已在运行中，则仅发出启动信号交由合成器置顶，避免重复拉起副本。
    for (ManagedProcessEntry &entry : m_processes) {
        if (entry.appId == appId && entry.process && entry.process->state() != QProcess::NotRunning) {
            entry.lastActiveAtUnix = QDateTime::currentSecsSinceEpoch();
            m_runningAppId = entry.appId;
            m_runningAppName = entry.appName;
            qInfo() << "[Aetheris AppManager] 应用已在后台运行，请求置顶恢复:" << entry.appName
                    << "(PID=" << entry.pid << ")";
            emit appStateChanged();
            emit runningAppsChanged();
            emit appStarted(entry.appId, entry.appName);
            return true;
        }
    }

    // 2. 自动化测试专用的显式失败桩
    if (appId == "test_fail" || execCmd == "test_fail" || desktopFile == "nonexistent_app.desktop") {
        QString err = "目标应用程序不存在或无法执行 (No such file or directory)";
        qWarning() << "[Aetheris AppManager] 测试模式触发预设失败:" << err;
        emit appLaunchFailed(appId, err);
        return false;
    }

    // 3. 解析启动命令与目标应用名称
    QString command = execCmd;
    QString appName = title.isEmpty() ? appId : title;
    QString targetDesktop = desktopFile;

    if (command.isEmpty() && !targetDesktop.isEmpty()) {
        if (m_appMap.contains(targetDesktop)) {
            QVariantMap m = m_appMap.value(targetDesktop);
            command = m.value("exec").toString();
            if (appName.isEmpty() || appName == appId) {
                appName = m.value("name").toString();
            }
        }
    }

    if (command.isEmpty() && m_appMap.contains(appId)) {
        QVariantMap m = m_appMap.value(appId);
        command = m.value("exec").toString();
        if (appName.isEmpty() || appName == appId) {
            appName = m.value("name").toString();
        }
    }

    if (command.isEmpty()) {
        // 如果实在没有，尝试将 appId 直接当作二进制名
        command = appId;
    }

    command = cleanExecCommand(command);

    // 分割程序名与参数 (支持带引号参数的健壮切分)
    QStringList args;
    QString currentToken;
    bool inQuote = false;
    QChar quoteChar;

    for (int i = 0; i < command.length(); ++i) {
        QChar c = command.at(i);
        if ((c == '"' || c == '\'') && (!inQuote || c == quoteChar)) {
            inQuote = !inQuote;
            quoteChar = c;
        } else if (c.isSpace() && !inQuote) {
            if (!currentToken.isEmpty()) {
                args.append(currentToken);
                currentToken.clear();
            }
        } else {
            currentToken.append(c);
        }
    }
    if (!currentToken.isEmpty()) {
        args.append(currentToken);
    }

    if (args.isEmpty()) {
        QString err = QString("无法解析启动命令行: '%1'").arg(command);
        qWarning() << "[Aetheris AppManager]" << err;
        emit appLaunchFailed(appId, err);
        return false;
    }

    QString programName = args.takeFirst();
    QString resolvedProgram = QStandardPaths::findExecutable(programName);

    if (resolvedProgram.isEmpty()) {
        QString err = QString("未在系统 PATH 中找到可执行程序 '%1' (应用可能已卸载)").arg(programName);
        qWarning() << "[Aetheris AppManager]" << err;
        emit appLaunchFailed(appId, err);
        return false;
    }

    // In Wayland sessions, launch Chromium-family browsers in native Wayland mode
    // (avoids XWayland overhead and enables native Wayland IME). Never alter sandbox flags.
    const bool isWaylandSession = qgetenv("XDG_SESSION_TYPE").toLower() == "wayland"
        || !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    if (isWaylandSession) {
        const QString baseName = QFileInfo(resolvedProgram).fileName().toLower();
        const bool isChromiumFamily = baseName == QStringLiteral("chromium")
            || baseName == QStringLiteral("chromium-browser")
            || baseName == QStringLiteral("google-chrome")
            || baseName == QStringLiteral("google-chrome-stable")
            || baseName == QStringLiteral("brave")
            || baseName == QStringLiteral("brave-browser")
            || baseName == QStringLiteral("microsoft-edge")
            || baseName == QStringLiteral("microsoft-edge-stable");
        if (isChromiumFamily) {
            auto hasFlagPrefix = [&args](const QString &prefix) {
                for (const QString &a : std::as_const(args)) {
                    if (a == prefix || a.startsWith(prefix + QLatin1Char('=')))
                        return true;
                }
                return false;
            };
            if (!hasFlagPrefix(QStringLiteral("--ozone-platform"))
                    && !hasFlagPrefix(QStringLiteral("--ozone-platform-hint"))) {
                args.prepend(QStringLiteral("--ozone-platform-hint=auto"));
            }
            if (!hasFlagPrefix(QStringLiteral("--enable-wayland-ime"))) {
                args.prepend(QStringLiteral("--enable-wayland-ime"));
            }
            if (!hasFlagPrefix(QStringLiteral("--enable-features"))) {
                args.prepend(QStringLiteral("--enable-features=UseOzonePlatform,WaylandWindowDecorations"));
            }
        }
    }

    // 4. 初始化并监视 QProcess（多进程并发托管）
    QString iconPath = findIconPath(QStringLiteral("apps"));
    if (m_appMap.contains(targetDesktop))
        iconPath = m_appMap.value(targetDesktop).value(QStringLiteral("icon")).toString();
    else if (m_appMap.contains(appId))
        iconPath = m_appMap.value(appId).value(QStringLiteral("icon")).toString();

    auto *proc = new QProcess(this);
    ManagedProcessEntry entry;
    entry.process = proc;
    entry.appId = appId;
    entry.appName = appName;
    entry.icon = iconPath;
    entry.desktopFile = targetDesktop;
    entry.startedAtUnix = QDateTime::currentSecsSinceEpoch();
    entry.lastActiveAtUnix = entry.startedAtUnix;
    m_processes.prepend(entry);

    m_runningAppId = appId;
    m_runningAppName = appName;

    connect(proc, &QProcess::started, this, &AppManager::onProcessStarted);
    connect(proc, &QProcess::errorOccurred, this, &AppManager::onProcessError);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &AppManager::onProcessFinished);

    qInfo() << "[Aetheris AppManager] 正在启动外部应用:" << appName
            << "命令:" << resolvedProgram << args;

    proc->start(resolvedProgram, args);
    return true;
}

bool AppManager::terminateCurrentApp()
{
    if (m_processes.isEmpty())
        return false;
    return terminateApp(m_processes.first().pid, m_processes.first().appId);
}

bool AppManager::terminateApp(qint64 pid, const QString &appId)
{
    for (const ManagedProcessEntry &entry : std::as_const(m_processes)) {
        const bool matchPid = (pid > 1 && entry.pid == pid);
        const bool matchId = (!appId.isEmpty() && entry.appId.compare(appId, Qt::CaseInsensitive) == 0);
        if ((matchPid || matchId) && entry.process && entry.process->state() != QProcess::NotRunning) {
            qInfo() << "[Aetheris AppManager] 请求终止应用:" << entry.appName << "(PID=" << entry.pid << ")";
            QPointer<QProcess> process = entry.process;
            process->terminate();
            // 应用忽略 SIGTERM 时，1.5s 后升级 SIGKILL；不作为正常关闭的首选。
            QTimer::singleShot(1500, this, [process]() {
                if (process && process->state() != QProcess::NotRunning)
                    process->kill();
            });
            return true;
        }
    }
    return false;
}

void AppManager::onProcessStarted()
{
    auto *proc = qobject_cast<QProcess *>(sender());
    if (!proc)
        return;
    for (ManagedProcessEntry &entry : m_processes) {
        if (entry.process == proc) {
            entry.pid = proc->processId();
            entry.startedAtUnix = QDateTime::currentSecsSinceEpoch();
            entry.lastActiveAtUnix = entry.startedAtUnix;
            m_runningAppId = entry.appId;
            m_runningAppName = entry.appName;
            qInfo() << "[Aetheris AppManager] 外部应用成功启动:" << entry.appName
                    << "(ID=" << entry.appId << "PID=" << entry.pid << ")";
            emit appStateChanged();
            emit runningAppsChanged();
            emit appStarted(entry.appId, entry.appName);
            emit appPidStarted(entry.pid, entry.appId, entry.appName, entry.icon, entry.desktopFile);
            return;
        }
    }
}

void AppManager::onProcessError(QProcess::ProcessError error)
{
    auto *proc = qobject_cast<QProcess *>(sender());
    QString errString = proc ? proc->errorString() : QStringLiteral("未知进程错误");
    qWarning() << "[Aetheris AppManager] 进程发生错误:" << error << errString;

    QString failedId;
    qint64 failedPid = 0;
    for (const ManagedProcessEntry &entry : std::as_const(m_processes)) {
        if (entry.process == proc) {
            failedId = entry.appId;
            failedPid = entry.pid;
            break;
        }
    }
    int exitCode = (proc && proc->state() == QProcess::NotRunning) ? proc->exitCode() : -1;

    // 进程被信号杀死 / 崩溃属于“已退出”，必须走 appExited 恢复链路，
    // 否则 Shell 会把它误判为启动失败，外部应用退出后的焦点恢复语义不准确。
    const bool crashed = (error == QProcess::Crashed) ||
                         (proc && proc->state() == QProcess::NotRunning &&
                          proc->exitStatus() == QProcess::CrashExit);
    cleanupProcess(proc);

    if (crashed) {
        qWarning() << "[Aetheris AppManager] 外部应用异常退出，按退出事件处理:" << failedId;
        emit appPidExited(failedPid, failedId, exitCode);
        emit appExited(failedId, exitCode);
    } else {
        emit appLaunchFailed(failedId, errString);
    }
}

void AppManager::onProcessFinished(int exitCode, QProcess::ExitStatus exitStatus)
{
    Q_UNUSED(exitStatus);
    auto *proc = qobject_cast<QProcess *>(sender());
    QString exitedId;
    QString exitedName;
    qint64 exitedPid = 0;
    for (const ManagedProcessEntry &entry : std::as_const(m_processes)) {
        if (entry.process == proc) {
            exitedId = entry.appId;
            exitedName = entry.appName;
            exitedPid = entry.pid;
            break;
        }
    }
    qInfo() << "[Aetheris AppManager] 外部应用已关闭退出:" << exitedName
            << "(ID=" << exitedId << "PID=" << exitedPid << ") ExitCode=" << exitCode;

    cleanupProcess(proc);

    emit appPidExited(exitedPid, exitedId, exitCode);
    emit appExited(exitedId, exitCode);
}

void AppManager::cleanupProcess(QProcess *proc)
{
    for (int i = 0; i < m_processes.size(); ++i) {
        if (m_processes[i].process == proc) {
            if (proc) {
                proc->disconnect(this);
                proc->deleteLater();
            }
            m_processes.removeAt(i);
            break;
        }
    }
    updateForegroundFromActive();
    emit runningAppsChanged();
    emit appStateChanged();
}

void AppManager::updateForegroundFromActive()
{
    for (const ManagedProcessEntry &entry : std::as_const(m_processes)) {
        if (entry.process && entry.process->state() != QProcess::NotRunning) {
            m_runningAppId = entry.appId;
            m_runningAppName = entry.appName;
            return;
        }
    }
    m_runningAppId.clear();
    m_runningAppName.clear();
}

QString AppManager::cleanExecCommand(const QString &rawExec) const
{
    QString cmd = rawExec;
    // 移除 FreeDesktop 规范中的参数字段 (%f, %F, %u, %U, %d, %D, %n, %N, %i, %c, %k, %v, %m)
    QRegularExpression rx(R"(%[fFuUdDnNicckvm])");
    cmd.replace(rx, "");
    return cmd.trimmed();
}

QString AppManager::findIconPath(const QString &iconName) const
{
    if (iconName.isEmpty()) {
        return "qrc:/Aetheris/assets/icons/apps.svg";
    }

    // 1. 如果本身就是绝对路径并且存在，直接使用
    if (iconName.startsWith('/') && QFile::exists(iconName)) {
        return "file://" + iconName;
    }

    // 2. 依次在 Linux 标准与桌面主题图标搜索路径中排查 (优先矢量 SVG，其次高清 PNG)
    const QString homeDir = QDir::homePath();
    const QStringList basePaths = {
        homeDir + "/.local/share/icons/hicolor/scalable/apps",
        homeDir + "/.local/share/icons/hicolor/256x256/apps",
        "/usr/share/icons/hicolor/scalable/apps",
        "/usr/share/icons/hicolor/scalable/categories",
        "/usr/share/icons/hicolor/256x256/apps",
        "/usr/share/icons/hicolor/128x128/apps",
        "/usr/share/icons/hicolor/64x64/apps",
        "/usr/share/icons/hicolor/48x48/apps",
        "/usr/share/icons/hicolor/48x48/categories",
        "/usr/share/icons/hicolor/32x32/apps",
        "/usr/share/icons/Mint-Y/apps/96",
        "/usr/share/icons/Mint-Y/apps/48",
        "/usr/share/icons/Mint-Y/categories/48",
        "/usr/share/icons/Mint-Y/places/48",
        "/usr/share/icons/Papirus/48x48/apps",
        "/usr/share/icons/Papirus/48x48/categories",
        "/usr/share/icons/Papirus/48x48/actions",
        "/usr/share/icons/Papirus/24x24/actions",
        "/usr/share/icons/Papirus/48x48/preferences",
        "/usr/share/icons/Papirus/48x48/devices",
        "/usr/share/icons/Papirus/48x48/places",
        "/usr/share/icons/Adwaita/scalable/apps",
        "/usr/share/icons/Adwaita/scalable/categories",
        "/usr/share/icons/Adwaita/scalable/devices",
        "/usr/share/icons/Adwaita/scalable/legacy",
        "/usr/share/icons/Adwaita/48x48/apps",
        "/usr/share/icons/gnome/scalable/apps",
        "/usr/share/icons/gnome/48x48/apps",
        "/usr/share/pixmaps"
    };

    const QStringList extensions = { ".svg", ".png", ".xpm" };

    for (const QString &dirPath : basePaths) {
        for (const QString &ext : extensions) {
            QString candidate = dirPath + "/" + iconName + ext;
            if (QFile::exists(candidate)) {
                return "file://" + candidate;
            }
        }
        // 如果传入的名本身带扩展名
        QString direct = dirPath + "/" + iconName;
        if (QFile::exists(direct)) {
            return "file://" + direct;
        }
    }

    // 3. 终极高清矢量占位符回退，杜绝任何破图与空白方盒
    return "qrc:/Aetheris/assets/icons/apps.svg";
}

void AppManager::scanDesktopFiles()
{
    m_installedApps.clear();
    m_hiddenAppsCount = 0;
    m_allAppsCount = 0;
    m_appMap.clear();

    QStringList searchDirs = {
        "/usr/share/applications",
        QDir::homePath() + "/.local/share/applications",
        "/var/lib/flatpak/exports/share/applications",
        "/var/lib/snapd/desktop/applications"
    };

    QSet<QString> scannedIds;
    QSet<QString> seenNames;

    for (const QString &dirPath : searchDirs) {
        QDir dir(dirPath);
        if (!dir.exists()) {
            continue;
        }

        QStringList desktopFiles = dir.entryList({ "*.desktop" }, QDir::Files | QDir::Readable);

        for (const QString &filename : desktopFiles) {
            QString fullPath = dir.filePath(filename);
            QString desktopId = filename;

            // 避免重复覆盖
            if (scannedIds.contains(desktopId)) {
                continue;
            }

            QFile file(fullPath);
            if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
                continue;
            }

            QTextStream in(&file);
            bool inDesktopEntry = false;
            QString name, defaultName, shortName;
            QString genericName, defaultGenericName, shortGenericName;
            QString comment, defaultComment, shortComment;
            QString iconName, rawExec, categories;
            bool noDisplay = false;
            bool hidden = false;
            bool isApp = true;
            bool terminal = false;

            const QString localeName = QLocale::system().name();
            const QString shortLocale = localeName.split('_').first();
            const QString nameKeyExact = "Name[" + localeName + "]";
            const QString nameKeyShort = "Name[" + shortLocale + "]";
            const QString commentKeyExact = "Comment[" + localeName + "]";
            const QString commentKeyShort = "Comment[" + shortLocale + "]";
            const QString genericKeyExact = "GenericName[" + localeName + "]";
            const QString genericKeyShort = "GenericName[" + shortLocale + "]";

            while (!in.atEnd()) {
                QString line = in.readLine().trimmed();
                if (line.isEmpty() || line.startsWith('#')) {
                    continue;
                }

                if (line.startsWith('[') && line.endsWith(']')) {
                    inDesktopEntry = (line == "[Desktop Entry]");
                    continue;
                }

                if (!inDesktopEntry) {
                    continue;
                }

                int eqIdx = line.indexOf('=');
                if (eqIdx == -1) {
                    continue;
                }

                QString key = line.left(eqIdx).trimmed();
                QString val = line.mid(eqIdx + 1).trimmed();

                if (key == nameKeyExact) {
                    name = val;
                } else if (key == nameKeyShort) {
                    shortName = val;
                } else if (key == "Name" && defaultName.isEmpty()) {
                    defaultName = val;
                } else if (key == genericKeyExact) {
                    genericName = val;
                } else if (key == genericKeyShort) {
                    shortGenericName = val;
                } else if (key == "GenericName" && defaultGenericName.isEmpty()) {
                    defaultGenericName = val;
                } else if (key == commentKeyExact) {
                    comment = val;
                } else if (key == commentKeyShort) {
                    shortComment = val;
                } else if (key == "Comment" && defaultComment.isEmpty()) {
                    defaultComment = val;
                } else if (key == "Icon" && iconName.isEmpty()) {
                    iconName = val;
                } else if (key == "Exec" && rawExec.isEmpty()) {
                    rawExec = val;
                } else if (key == "Categories") {
                    categories = val;
                } else if (key == "NoDisplay") {
                    noDisplay = (val.compare("true", Qt::CaseInsensitive) == 0);
                } else if (key == "Hidden") {
                    hidden = (val.compare("true", Qt::CaseInsensitive) == 0);
                } else if (key == "Terminal") {
                    terminal = (val.compare("true", Qt::CaseInsensitive) == 0);
                } else if (key == "Type") {
                    isApp = (val.compare("Application", Qt::CaseInsensitive) == 0);
                }
            }
            file.close();

            if (name.isEmpty()) {
                name = !shortName.isEmpty() ? shortName : defaultName;
            }
            if (genericName.isEmpty()) {
                genericName = !shortGenericName.isEmpty() ? shortGenericName : defaultGenericName;
            }
            if (comment.isEmpty()) {
                comment = !shortComment.isEmpty() ? shortComment : defaultComment;
            }

            // 过滤无前台界面或非应用程序项
            if (noDisplay || hidden || !isApp || name.isEmpty() || rawExec.isEmpty()) {
                continue;
            }

            scannedIds.insert(desktopId);

            QString resolvedIcon = findIconPath(iconName);
            QString cleanExec = cleanExecCommand(rawExec);

            QVariantMap appData;
            appData["appId"] = desktopId;
            appData["name"] = name;
            appData["genericName"] = genericName;
            appData["comment"] = comment;
            appData["iconName"] = iconName;
            appData["icon"] = resolvedIcon;
            appData["exec"] = cleanExec;
            appData["desktopFile"] = fullPath;
            appData["categories"] = categories;
            appData["isTerminal"] = terminal;

            // 先登记启动映射：即使条目被应用库隐藏，launchDesktopId()、文件关联
            // 与外部 D-Bus 调用仍能按 desktop id 找到它。
            ++m_allAppsCount;
            m_appMap.insert(desktopId, appData);
            QString shortId = desktopId;
            if (shortId.endsWith(".desktop")) {
                shortId.chop(8);
                m_appMap.insert(shortId, appData);
            }

            // 应用库展示过滤：开发/系统/重复功能入口不展示，但不卸载、不删依赖。
            if (!isVisibleLibraryApp(desktopId, cleanExec, categories, terminal)) {
                ++m_hiddenAppsCount;
                continue;
            }

            // 仅在可见条目之间按名称去重；被隐藏的条目不能占用可见名称。
            QString cleanName = name.trimmed().toLower();
            if (seenNames.contains(cleanName)) {
                ++m_hiddenAppsCount;
                continue;
            }
            seenNames.insert(cleanName);

            m_installedApps.append(appData);
        }
    }

    // 按应用名称进行本地化自然字母排序
    std::sort(m_installedApps.begin(), m_installedApps.end(), [](const QVariant &a, const QVariant &b) {
        return a.toMap().value("name").toString().localeAwareCompare(b.toMap().value("name").toString()) < 0;
    });

    qInfo() << "[Aetheris AppManager] 扫描完成，应用库展示" << m_installedApps.size()
            << "个应用入口，隐藏" << m_hiddenAppsCount
            << "个开发/系统/重复条目（软件包与启动映射保留）。";
    emit installedAppsChanged();
}
