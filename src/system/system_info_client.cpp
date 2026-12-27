#include "system_info_client.h"

#include <QDBusMessage>
#include <QDBusServiceWatcher>
#include <QDebug>
#include <QCoreApplication>
#include <QUuid>
#include <QJsonArray>
#include <QJsonObject>
#include <QtMath>
#include <QThread>

#include <cmath>

namespace {
constexpr const char *kBusName = "io.aetheris.SystemInfo1";
constexpr const char *kObjectPath = "/io/aetheris/SystemInfo1";
constexpr const char *kInterface = "io.aetheris.SystemInfo1";
constexpr int kRetryIntervalMs = 30000;
constexpr int kMaxAutomaticRetries = 4;

qint64 integer(const QJsonObject &object, const char *key, bool *ok)
{
    const double value = object.value(QLatin1String(key)).toDouble(-1.0);
    *ok = std::isfinite(value) && value >= 0.0 && value <= 9.0e15
        && std::floor(value) == value;
    return *ok ? static_cast<qint64>(value) : -1;
}

QString text(const QJsonObject &object, const char *key, bool *ok)
{
    const QJsonValue value = object.value(QLatin1String(key));
    *ok = value.isString() && !value.toString().isEmpty();
    return value.toString();
}

QVariantMap requestSnapshot(const QString &address, bool sampleCpu)
{
    const QString connectionName = QStringLiteral("aetheris-system-info-call-%1")
                                       .arg(QUuid::createUuid().toString(QUuid::WithoutBraces));
    const QDBusConnection connection = address.isEmpty()
        ? QDBusConnection::connectToBus(QDBusConnection::SystemBus, connectionName)
        : QDBusConnection::connectToBus(address, connectionName);
    if (!connection.isConnected())
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QStringLiteral("系统 D-Bus 未连接")}};
    QDBusMessage message = QDBusMessage::createMethodCall(
        QLatin1String(kBusName), QLatin1String(kObjectPath), QLatin1String(kInterface),
        QStringLiteral("GetSnapshot"));
    message.setArguments({sampleCpu});
    const QDBusMessage reply = connection.call(message, QDBus::Block, 5000);
    QDBusConnection::disconnectFromBus(connectionName);
    if (reply.type() != QDBusMessage::ReplyMessage)
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), reply.errorMessage()}};
    if (reply.arguments().isEmpty())
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QStringLiteral("D-Bus 回复为空")}};
    return {{QStringLiteral("ok"), true},
            {QStringLiteral("payload"), reply.arguments().constFirst().toString()}};
}
} // namespace

class SystemInfoCallWorker : public QObject
{
    Q_OBJECT

public Q_SLOTS:
    void fetch(int generation, const QString &address, bool sampleCpu)
    {
        emit finished(generation, requestSnapshot(address, sampleCpu));
    }

Q_SIGNALS:
    void finished(int generation, const QVariantMap &result);
};

SystemInfoClient::SystemInfoClient(QObject *parent)
    : SystemInfoClient(QDBusConnection::connectToBus(
          QDBusConnection::SystemBus,
          QStringLiteral("aetheris-system-info-client-%1-%2")
              .arg(QCoreApplication::applicationPid())
              .arg(reinterpret_cast<quintptr>(this))),
          qEnvironmentVariable("DBUS_SYSTEM_BUS_ADDRESS"), parent)
{
    m_ownsConnection = true;
}

SystemInfoClient::SystemInfoClient(const QDBusConnection &connection, const QString &address,
                                   QObject *parent)
    : QObject(parent)
    , m_connection(connection)
    , m_busAddress(address)
{
    m_watcher = new QDBusServiceWatcher(QLatin1String(kBusName), m_connection,
                                      QDBusServiceWatcher::WatchForOwnerChange, this);
    connect(m_watcher, &QDBusServiceWatcher::serviceOwnerChanged, this,
            [this](const QString &name, const QString &, const QString &newOwner) {
        if (name != QLatin1String(kBusName))
            return;
        if (newOwner.isEmpty() && (m_available || m_loading))
            fail(QStringLiteral("Rust 系统信息服务已停止"));
        else if (!newOwner.isEmpty() && m_active && !m_loading)
            refresh();
    });
    m_retryTimer.setSingleShot(true);
    m_retryTimer.setInterval(kRetryIntervalMs);
    connect(&m_retryTimer, &QTimer::timeout, this, [this]() { refresh(m_sampleCpu); });
    m_connectionWasConnected = m_connection.isConnected();
    m_connectionTimer.setInterval(2000);
    connect(&m_connectionTimer, &QTimer::timeout, this, [this]() {
        const bool connected = m_connection.isConnected();
        if (!connected) {
            m_connectionWasConnected = false;
            fail(QStringLiteral("系统 D-Bus 连接已断开"));
        } else if (!m_connectionWasConnected) {
            m_connectionWasConnected = true;
            refresh(m_sampleCpu);
        }
    });
    m_workerThread = new QThread(this);
    m_worker = new SystemInfoCallWorker;
    m_worker->moveToThread(m_workerThread);
    connect(m_workerThread, &QThread::finished, m_worker, &QObject::deleteLater);
    connect(m_worker, &SystemInfoCallWorker::finished, this,
            [this](int generation, const QVariantMap &result) {
        finishCall(generation, result);
    });
    m_workerThread->start();
}

SystemInfoClient::~SystemInfoClient()
{
    if (m_worker) {
        m_workerThread->quit();
        m_workerThread->wait(6000);
    }
    if (m_ownsConnection)
        QDBusConnection::disconnectFromBus(m_connection.name());
}

bool SystemInfoClient::parseSnapshot(const QString &json, Snapshot *snapshot, QString *error)
{
    if (!snapshot)
        return false;
    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(json.toUtf8(), &parseError);
    if (document.isObject() == false) {
        if (error) *error = QStringLiteral("返回数据不是合法 JSON: ") + parseError.errorString();
        return false;
    }
    const QJsonObject root = document.object();
    bool ok = false;
    const qint64 schema = integer(root, "schema_version", &ok);
    if (!ok || schema != 1) {
        if (error) *error = QStringLiteral("不支持的 schema_version");
        return false;
    }
    Snapshot parsed;
    parsed.capturedAtUnixMs = integer(root, "captured_at_unix_ms", &ok);
    if (!ok || parsed.capturedAtUnixMs <= 0) {
        if (error) *error = QStringLiteral("captured_at_unix_ms 无效");
        return false;
    }
    parsed.hostname = text(root, "hostname", &ok);
    parsed.osName = text(root, "os_pretty_name", &ok);
    parsed.kernelVersion = text(root, "kernel_version", &ok);
    parsed.cpuModel = text(root, "cpu_model", &ok);
    parsed.cpuModelSource = text(root, "cpu_model_source", &ok);
    parsed.logicalCpus = static_cast<int>(integer(root, "logical_cpus", &ok));
    if (!ok || parsed.logicalCpus <= 0) {
        if (error) *error = QStringLiteral("CPU 字段无效");
        return false;
    }
    const QJsonValue uptime = root.value(QStringLiteral("uptime_seconds"));
    parsed.uptimeSeconds = uptime.toDouble(-1.0);
    if (!uptime.isDouble() || !std::isfinite(parsed.uptimeSeconds) || parsed.uptimeSeconds < 0.0) {
        if (error) *error = QStringLiteral("uptime_seconds 无效");
        return false;
    }
    if (!parseUsage(root.value(QStringLiteral("memory")), &parsed.memory, error)
        || !parseUsage(root.value(QStringLiteral("root_filesystem")),
                       &parsed.rootFilesystem, error))
        return false;
    const QJsonValue load = root.value(QStringLiteral("load_average"));
    const QJsonObject loadObject = load.toObject();
    for (const char *key : {"one_minute", "five_minutes", "fifteen_minutes"}) {
        const double value = loadObject.value(QLatin1String(key)).toDouble(-1.0);
        if (!load.isObject() || !std::isfinite(value) || value < 0.0) {
            if (error) *error = QStringLiteral("load_average 无效");
            return false;
        }
    }
    const QJsonValue cpu = root.value(QStringLiteral("cpu_usage"));
    if (cpu.isObject()) {
        const QJsonObject usage = cpu.toObject();
        parsed.hasCpuUsage = true;
        parsed.cpuUsagePercent = usage.value(QStringLiteral("percent")).toDouble(-1.0);
        parsed.cpuSampleWindowMs = usage.value(QStringLiteral("sample_window_ms")).toInt(-1);
        if (!std::isfinite(parsed.cpuUsagePercent) || parsed.cpuUsagePercent < 0.0
            || parsed.cpuUsagePercent > 100.0 || parsed.cpuSampleWindowMs < 1
            || parsed.cpuSampleWindowMs > 1000) {
            if (error) *error = QStringLiteral("cpu_usage 无效");
            return false;
        }
    } else if (!cpu.isNull()) {
        if (error) *error = QStringLiteral("cpu_usage 应为对象或 null");
        return false;
    }
    *snapshot = parsed;
    if (error) error->clear();
    return true;
}

bool SystemInfoClient::parseUsage(const QJsonValue &value, Usage *usage, QString *error)
{
    if (!value.isObject()) {
        if (error) *error = QStringLiteral("容量字段缺失");
        return false;
    }
    const QJsonObject object = value.toObject();
    bool ok = false;
    const qint64 total = integer(object, "total_bytes", &ok);
    const qint64 available = integer(object, "available_bytes", &ok);
    const qint64 used = integer(object, "used_bytes", &ok);
    if (!ok || total <= 0 || available < 0 || available > total
        || used != total - available) {
        if (error) *error = QStringLiteral("容量数据不一致");
        return false;
    }
    *usage = {total, available, used};
    return true;
}

QString SystemInfoClient::formatBytes(qint64 bytes)
{
    static const char *units[] = {"B", "KiB", "MiB", "GiB", "TiB"};
    double value = static_cast<double>(bytes);
    int unit = 0;
    while (value >= 1024.0 && unit < 4) {
        value /= 1024.0;
        ++unit;
    }
    return QStringLiteral("%1 %2").arg(value, 0, 'f', unit == 0 ? 0 : 1)
        .arg(QLatin1String(units[unit]));
}

int SystemInfoClient::usagePercent(const Usage &usage)
{
    if (usage.totalBytes <= 0)
        return 0;
    return qBound(0, qRound(100.0 * static_cast<double>(usage.usedBytes)
                            / static_cast<double>(usage.totalBytes)), 100);
}

QString SystemInfoClient::memoryTotal() const { return formatBytes(m_snapshot.memory.totalBytes); }
QString SystemInfoClient::memoryUsed() const { return formatBytes(m_snapshot.memory.usedBytes); }
QString SystemInfoClient::memoryAvailable() const
{
    return formatBytes(m_snapshot.memory.availableBytes);
}
int SystemInfoClient::memoryUsagePercent() const { return usagePercent(m_snapshot.memory); }
QString SystemInfoClient::storageTotal() const
{
    return formatBytes(m_snapshot.rootFilesystem.totalBytes);
}
QString SystemInfoClient::storageAvailable() const
{
    return formatBytes(m_snapshot.rootFilesystem.availableBytes);
}
int SystemInfoClient::storageUsagePercent() const
{
    return usagePercent(m_snapshot.rootFilesystem);
}
QString SystemInfoClient::systemUptime() const
{
    if (!m_available)
        return QStringLiteral("—");
    const qint64 totalMinutes = static_cast<qint64>(m_snapshot.uptimeSeconds / 60.0);
    const qint64 days = totalMinutes / (24 * 60);
    const int hours = static_cast<int>((totalMinutes / 60) % 24);
    const int minutes = static_cast<int>(totalMinutes % 60);
    if (days > 0)
        return QStringLiteral("%1 天 %2 小时 %3 分钟").arg(days).arg(hours).arg(minutes);
    return QStringLiteral("%1 小时 %2 分钟").arg(hours).arg(minutes);
}

void SystemInfoClient::clearSnapshot()
{
    m_snapshot = Snapshot{};
    m_available = false;
}

void SystemInfoClient::applySnapshot(const Snapshot &snapshot)
{
    m_snapshot = snapshot;
    m_available = true;
    m_loading = false;
    m_status = QStringLiteral("ready");
    m_errorMessage.clear();
    m_retryAttempts = 0;
    emit stateChanged();
}

void SystemInfoClient::fail(const QString &message)
{
    ++m_callGeneration;
    qInfo() << "[SystemInfo] failed" << message;
    m_loading = false;
    clearSnapshot();
    m_status = QStringLiteral("error");
    m_errorMessage = message;
    m_retryAttempts = 0;
    emit stateChanged();
    scheduleRetry();
}

void SystemInfoClient::scheduleRetry()
{
    if (!m_active || m_retryAttempts >= kMaxAutomaticRetries)
        return;
    ++m_retryAttempts;
    m_retryTimer.start();
}

bool SystemInfoClient::refresh(bool sampleCpu)
{
    if (m_loading)
        return false;
    m_sampleCpu = sampleCpu;
    m_retryTimer.stop();
    clearSnapshot();
    m_loading = true;
    m_status = QStringLiteral("loading");
    m_errorMessage.clear();
    emit stateChanged();
    if (!m_connection.isConnected()) {
        fail(QStringLiteral("系统 D-Bus 未连接"));
        return false;
    }
    qInfo() << "[SystemInfo] GetSnapshot requested" << sampleCpu;
    const int generation = ++m_callGeneration;
    QMetaObject::invokeMethod(m_worker, "fetch", Qt::QueuedConnection,
                              Q_ARG(int, generation), Q_ARG(QString, m_busAddress),
                              Q_ARG(bool, sampleCpu));
    return true;
}

void SystemInfoClient::finishCall(int generation, const QVariantMap &result)
{
    if (generation != m_callGeneration)
        return;
    m_loading = false;
    if (!result.value(QStringLiteral("ok")).toBool()) {
        fail(result.value(QStringLiteral("error")).toString());
        return;
    }
    Snapshot snapshot;
    QString error;
    if (!parseSnapshot(result.value(QStringLiteral("payload")).toString(), &snapshot, &error)) {
        fail(QStringLiteral("系统信息校验失败: ") + error);
        return;
    }
    applySnapshot(snapshot);
}

void SystemInfoClient::setActive(bool active)
{
    m_active = active;
    if (!active) {
        m_retryTimer.stop();
        m_connectionTimer.stop();
        m_retryAttempts = 0;
        return;
    }
    m_connectionTimer.start();
    if (!m_loading && (!m_available || m_status == QStringLiteral("error")))
        refresh();
}

#include "system_info_client.moc"
