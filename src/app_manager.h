#pragma once

#include <QObject>
#include <QVariantList>
#include <QVariantMap>
#include <QProcess>
#include <QMap>
#include <QStringList>

class QTimer;

// =============================================================================
// Aetheris 观澜 · Loran - 应用生命周期与桌面服务管理器 (AppManager)
// =============================================================================
// 职责：
// 1. 扫描与解析 Linux 本机标准 .desktop 应用程序定义 (FreeDesktop 规范)；
// 2. 负责外部 GUI 应用程序的启动调用、环境变量与参数注入；
// 3. 全生命周期状态跟踪 (Idle / Launching / Running / Exited / Error)；
// 4. 异常捕获 (文件缺失、权限不足、启动崩溃)，向 UI 层提供清晰错误反馈；
// 5. 应用关闭后广播退出信号与退出码，触发 Shell 恢复焦点与前台交互。
// =============================================================================

class AppManager : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool isAppRunning READ isAppRunning NOTIFY appStateChanged)
    Q_PROPERTY(QString runningAppId READ runningAppId NOTIFY appStateChanged)
    Q_PROPERTY(QString runningAppName READ runningAppName NOTIFY appStateChanged)
    Q_PROPERTY(QVariantList runningApps READ runningApps NOTIFY runningAppsChanged)
    Q_PROPERTY(QVariantList installedApps READ installedApps NOTIFY installedAppsChanged)
    Q_PROPERTY(int totalAppsCount READ totalAppsCount NOTIFY installedAppsChanged)
    Q_PROPERTY(int hiddenAppsCount READ hiddenAppsCount NOTIFY installedAppsChanged)

public:
    explicit AppManager(QObject *parent = nullptr);
    ~AppManager() override;

    bool isAppRunning() const;
    QString runningAppId() const;
    QString runningAppName() const;
    QVariantList runningApps() const;
    QVariantList installedApps() const;
    int totalAppsCount() const;
    int hiddenAppsCount() const;

    // 核心调用接口
    Q_INVOKABLE bool launchApp(const QString &appId, const QString &desktopFile = QString(), const QString &execCmd = QString(), const QString &title = QString());
    Q_INVOKABLE bool launchDesktopId(const QString &desktopId);
    Q_INVOKABLE void refreshInstalledApps();
    Q_INVOKABLE QVariantMap getAppInfo(const QString &appId) const;
    Q_INVOKABLE bool terminateCurrentApp();
    Q_INVOKABLE bool terminateApp(qint64 pid, const QString &appId = QString());

signals:
    void appStateChanged();
    void runningAppsChanged();
    void installedAppsChanged();
    void appStarted(const QString &appId, const QString &appName);
    void appPidStarted(qint64 pid, const QString &appId, const QString &appName,
                       const QString &icon, const QString &desktopFile);
    void appLaunchFailed(const QString &appId, const QString &errorMsg);
    void appExited(const QString &appId, int exitCode);
    void appPidExited(qint64 pid, const QString &appId, int exitCode);

private slots:
    void onProcessStarted();
    void onProcessError(QProcess::ProcessError error);
    void onProcessFinished(int exitCode, QProcess::ExitStatus exitStatus);

private:
    struct ManagedProcessEntry {
        QProcess *process = nullptr;
        qint64 pid = 0;
        QString appId;
        QString appName;
        QString icon;
        QString desktopFile;
        qint64 startedAtUnix = 0;
        qint64 lastActiveAtUnix = 0;
    };

    void scanDesktopFiles();
    QString findIconPath(const QString &iconName) const;
    QString cleanExecCommand(const QString &rawExec) const;
    void cleanupProcess(QProcess *proc);
    void updateForegroundFromActive();

    QList<ManagedProcessEntry> m_processes;
    QString m_runningAppId;
    QString m_runningAppName;
    QVariantList m_installedApps;
    int m_hiddenAppsCount = 0;
    int m_allAppsCount = 0;
    QMap<QString, QVariantMap> m_appMap; // keyed by desktop filename or appId
};

