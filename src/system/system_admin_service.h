#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <QFutureWatcher>

#include "hardware_inventory.h"

class QNetworkAccessManager;
class QNetworkReply;
class QTimer;

// =============================================================================
// Aetheris 观澜 · Loran - 系统管理 Shell 侧服务 (SystemAdminService)
// =============================================================================
// 只做三件事：
//   1. 以只读方式采集真实硬件 / 软件源 / 镜像状态；
//   2. 测速与展示（网络请求在 Shell 内完成，不修改系统）；
//   3. 写操作需要独立的特权系统管理服务，未启用时拒绝以普通用户权限执行修改。
// QML 不拼接 Shell 命令，也不直接获得 root 权限。
// =============================================================================

class SystemAdminService : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool available READ available NOTIFY availableChanged)
    Q_PROPERTY(bool adminServiceAvailable READ adminServiceAvailable NOTIFY adminServiceAvailableChanged)
    Q_PROPERTY(bool refreshing READ refreshing NOTIFY refreshingChanged)
    Q_PROPERTY(bool mirrorTesting READ mirrorTesting NOTIFY mirrorTestingChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY jobChanged)
    Q_PROPERTY(QString platform READ platform NOTIFY inventoryChanged)
    Q_PROPERTY(QString productName READ productName NOTIFY inventoryChanged)
    Q_PROPERTY(QString kernel READ kernel NOTIFY inventoryChanged)
    Q_PROPERTY(QString secureBoot READ secureBoot NOTIFY inventoryChanged)
    Q_PROPERTY(bool dkmsAvailable READ dkmsAvailable NOTIFY inventoryChanged)
    Q_PROPERTY(bool pacmanAvailable READ pacmanAvailable NOTIFY inventoryChanged)
    Q_PROPERTY(QVariantList devices READ devices NOTIFY inventoryChanged)
    Q_PROPERTY(QVariantList repositories READ repositories NOTIFY repositoriesChanged)
    Q_PROPERTY(QVariantMap repositoryStatus READ repositoryStatus NOTIFY repositoriesChanged)
    Q_PROPERTY(QVariantList mirrors READ mirrors NOTIFY mirrorsChanged)
    Q_PROPERTY(QVariantMap job READ job NOTIFY jobChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY lastErrorChanged)

public:
    explicit SystemAdminService(QObject *parent = nullptr);
    ~SystemAdminService() override;

    bool available() const { return true; }
    bool adminServiceAvailable() const { return m_adminServiceAvailable; }
    bool refreshing() const { return m_refreshing; }
    bool mirrorTesting() const { return m_mirrorTesting; }
    bool busy() const;
    QString platform() const { return m_platform; }
    QString productName() const { return m_productName; }
    QString kernel() const { return m_kernel; }
    QString secureBoot() const { return m_secureBoot; }
    bool dkmsAvailable() const { return m_dkmsAvailable; }
    bool pacmanAvailable() const { return m_pacmanAvailable; }
    QVariantList devices() const { return m_devices; }
    QVariantList repositories() const { return m_repositories; }
    QVariantMap repositoryStatus() const { return m_repositoryStatus; }
    QVariantList mirrors() const { return m_mirrors; }
    QVariantMap job() const { return m_job; }
    QString lastError() const { return m_lastError; }

    Q_INVOKABLE void refresh();
    Q_INVOKABLE void testMirrors();
    Q_INVOKABLE void cancelJob();

    Q_INVOKABLE void installDriver(const QString &deviceId, const QString &package);
    Q_INVOKABLE void removeDriver(const QString &deviceId, const QString &package);
    Q_INVOKABLE void loadModule(const QString &deviceId, const QString &module);
    Q_INVOKABLE void unloadModule(const QString &deviceId, const QString &module);
    Q_INVOKABLE void setMirror(const QString &url);
    Q_INVOKABLE void restoreMirrors();
    Q_INVOKABLE void addRepository(const QString &name, const QString &url,
                                   const QString &sigLevel, bool trusted);
    Q_INVOKABLE void setRepositoryEnabled(const QString &name, bool enabled);
    Q_INVOKABLE void removeRepository(const QString &name);
    Q_INVOKABLE void restoreRepositories();
    Q_INVOKABLE void syncDatabases();
    Q_INVOKABLE void restoreDriverConfig();
    Q_INVOKABLE QString driverLogs() const;
    Q_INVOKABLE QString logTail(int lines = 40) const;

signals:
    void availableChanged();
    void adminServiceAvailableChanged();
    void refreshingChanged();
    void mirrorTestingChanged();
    void inventoryChanged();
    void repositoriesChanged();
    void mirrorsChanged();
    void jobChanged();
    void lastErrorChanged();
    void refreshFinished();
    void operationFinished(bool ok, const QString &message);

private:
    void applyInventory(const Aetheris::SystemAdmin::InventorySnapshot &snapshot);
    void reloadRepositories();
    void setLastError(const QString &message);
    void startJob(const QString &op, const QVariantMap &extra);
    void pollJob();
    void finishJob(bool ok, const QString &message);
    void startMirrorProbe(const QString &url, int index);
    QString probeUrlFor(const QString &server) const;

    bool m_adminServiceAvailable = false;
    bool m_refreshing = false;
    bool m_mirrorTesting = false;
    bool m_polling = false;
    bool m_jobCallInFlight = false;
    QString m_platform;
    QString m_productName;
    QString m_kernel;
    QString m_secureBoot;
    bool m_dkmsAvailable = false;
    bool m_pacmanAvailable = false;
    QVariantList m_devices;
    QVariantList m_repositories;
    QVariantMap m_repositoryStatus;
    QVariantList m_mirrors;
    QVariantMap m_job;
    QString m_lastError;
    QString m_jobId;

    QNetworkAccessManager *m_network = nullptr;
    QTimer *m_jobTimer = nullptr;
    QFutureWatcher<Aetheris::SystemAdmin::InventorySnapshot> *m_inventoryWatcher = nullptr;
    int m_probeGeneration = 0;
    int m_probesPending = 0;
};
