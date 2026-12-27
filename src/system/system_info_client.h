#pragma once

#include <QDBusConnection>
#include <QJsonDocument>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QVariantMap>

class QDBusServiceWatcher;
class SystemInfoCallWorker;

class SystemInfoClient : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool available READ available NOTIFY stateChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY stateChanged)
    Q_PROPERTY(QString status READ status NOTIFY stateChanged)
    Q_PROPERTY(QString errorMessage READ errorMessage NOTIFY stateChanged)
    Q_PROPERTY(QString hostname READ hostname NOTIFY stateChanged)
    Q_PROPERTY(QString osName READ osName NOTIFY stateChanged)
    Q_PROPERTY(QString kernelVersion READ kernelVersion NOTIFY stateChanged)
    Q_PROPERTY(QString cpuModel READ cpuModel NOTIFY stateChanged)
    Q_PROPERTY(QString cpuModelSource READ cpuModelSource NOTIFY stateChanged)
    Q_PROPERTY(int logicalCpus READ logicalCpus NOTIFY stateChanged)
    Q_PROPERTY(QString memoryTotal READ memoryTotal NOTIFY stateChanged)
    Q_PROPERTY(QString memoryUsed READ memoryUsed NOTIFY stateChanged)
    Q_PROPERTY(QString memoryAvailable READ memoryAvailable NOTIFY stateChanged)
    Q_PROPERTY(int memoryUsagePercent READ memoryUsagePercent NOTIFY stateChanged)
    Q_PROPERTY(QString storageTotal READ storageTotal NOTIFY stateChanged)
    Q_PROPERTY(QString storageAvailable READ storageAvailable NOTIFY stateChanged)
    Q_PROPERTY(int storageUsagePercent READ storageUsagePercent NOTIFY stateChanged)
    Q_PROPERTY(QString systemUptime READ systemUptime NOTIFY stateChanged)
    Q_PROPERTY(double cpuUsagePercent READ cpuUsagePercent NOTIFY stateChanged)
    Q_PROPERTY(int cpuSampleWindowMs READ cpuSampleWindowMs NOTIFY stateChanged)
    Q_PROPERTY(qint64 capturedAtUnixMs READ capturedAtUnixMs NOTIFY stateChanged)

public:
    struct Usage {
        qint64 totalBytes = 0;
        qint64 availableBytes = 0;
        qint64 usedBytes = 0;
    };

    struct Snapshot {
        qint64 capturedAtUnixMs = 0;
        QString hostname;
        QString osName;
        QString kernelVersion;
        QString cpuModel;
        QString cpuModelSource;
        int logicalCpus = 0;
        double uptimeSeconds = 0.0;
        Usage memory;
        Usage rootFilesystem;
        bool hasCpuUsage = false;
        double cpuUsagePercent = 0.0;
        int cpuSampleWindowMs = 0;
    };

    explicit SystemInfoClient(QObject *parent = nullptr);
    explicit SystemInfoClient(const QDBusConnection &connection, const QString &address,
                              QObject *parent = nullptr);
    ~SystemInfoClient() override;

    static bool parseSnapshot(const QString &json, Snapshot *snapshot, QString *error = nullptr);

    bool available() const { return m_available; }
    bool loading() const { return m_loading; }
    QString status() const { return m_status; }
    QString errorMessage() const { return m_errorMessage; }
    QString hostname() const { return m_snapshot.hostname; }
    QString osName() const { return m_snapshot.osName; }
    QString kernelVersion() const { return m_snapshot.kernelVersion; }
    QString cpuModel() const { return m_snapshot.cpuModel; }
    QString cpuModelSource() const { return m_snapshot.cpuModelSource; }
    int logicalCpus() const { return m_snapshot.logicalCpus; }
    QString memoryTotal() const;
    QString memoryUsed() const;
    QString memoryAvailable() const;
    int memoryUsagePercent() const;
    QString storageTotal() const;
    QString storageAvailable() const;
    int storageUsagePercent() const;
    QString systemUptime() const;
    double cpuUsagePercent() const { return m_snapshot.cpuUsagePercent; }
    int cpuSampleWindowMs() const { return m_snapshot.cpuSampleWindowMs; }
    qint64 capturedAtUnixMs() const { return m_snapshot.capturedAtUnixMs; }

    Q_INVOKABLE bool refresh(bool sampleCpu = false);
    Q_INVOKABLE void setActive(bool active);

signals:
    void stateChanged();

private:
    void fail(const QString &message);
    void clearSnapshot();
    void applySnapshot(const Snapshot &snapshot);
    void finishCall(int generation, const QVariantMap &result);
    void scheduleRetry();
    static bool parseUsage(const QJsonValue &value, Usage *usage, QString *error);
    static QString formatBytes(qint64 bytes);
    static int usagePercent(const Usage &usage);

    QDBusConnection m_connection;
    QString m_busAddress;
    bool m_ownsConnection = false;
    QDBusServiceWatcher *m_watcher = nullptr;
    QThread *m_workerThread = nullptr;
    SystemInfoCallWorker *m_worker = nullptr;
    QTimer m_retryTimer;
    QTimer m_connectionTimer;
    Snapshot m_snapshot;
    bool m_active = false;
    bool m_available = false;
    bool m_loading = false;
    bool m_sampleCpu = false;
    bool m_connectionWasConnected = false;
    int m_retryAttempts = 0;
    int m_callGeneration = 0;
    QString m_status = QStringLiteral("idle");
    QString m_errorMessage;
};
