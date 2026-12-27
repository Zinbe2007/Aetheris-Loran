#include "system_admin_service.h"

#include "system_admin_ops.h"

#include <QDateTime>
#include <QElapsedTimer>
#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcess>
#include <QUrl>
#include <QRegularExpression>
#include <QSysInfo>
#include <QTimer>
#include <QtConcurrent/QtConcurrentRun>
#include <QDebug>

using Aetheris::SystemAdmin::InventorySnapshot;
using Aetheris::SystemAdmin::SystemAdminOps;

namespace {

QString jsonString(const QJsonObject &object, const QString &key)
{
    return object.value(key).toString();
}

QString errorMessage(const QJsonObject &response)
{
    const QJsonObject error = response.value(QStringLiteral("error")).toObject();
    const QString message = error.value(QStringLiteral("message")).toString();
    if (!message.isEmpty())
        return message;
    return QStringLiteral("系统管理服务返回失败");
}

QString formatElapsed(qint64 ms)
{
    if (ms < 1000)
        return QStringLiteral("%1 ms").arg(ms);
    return QStringLiteral("%1 s").arg(QString::number(ms / 1000.0, 'f', 1));
}

} // namespace

SystemAdminService::SystemAdminService(QObject *parent)
    : QObject(parent)
{
    m_network = new QNetworkAccessManager(this);
    m_jobTimer = new QTimer(this);
    m_jobTimer->setInterval(700);
    connect(m_jobTimer, &QTimer::timeout, this, &SystemAdminService::pollJob);

    m_inventoryWatcher = new QFutureWatcher<InventorySnapshot>(this);
    connect(m_inventoryWatcher, &QFutureWatcher<InventorySnapshot>::finished, this, [this]() {
        const InventorySnapshot snapshot = m_inventoryWatcher->result();
        applyInventory(snapshot);
        reloadRepositories();
        m_refreshing = false;
        emit refreshingChanged();
        emit refreshFinished();
    });

    m_job = {{QStringLiteral("state"), QStringLiteral("idle")},
             {QStringLiteral("message"), QString()},
             {QStringLiteral("log"), QVariantList()}};
    m_adminServiceAvailable = false;
}

SystemAdminService::~SystemAdminService() = default;

bool SystemAdminService::busy() const
{
    const QString state = m_job.value(QStringLiteral("state")).toString();
    return state == QStringLiteral("starting") || state == QStringLiteral("running");
}

void SystemAdminService::setLastError(const QString &message)
{
    if (m_lastError == message)
        return;
    m_lastError = message;
    emit lastErrorChanged();
    if (!message.isEmpty())
        qWarning() << "[SystemAdminService]" << message;
}

void SystemAdminService::refresh()
{
    if (m_refreshing)
        return;
    m_refreshing = true;
    emit refreshingChanged();
    setLastError(QString());
    m_inventoryWatcher->setFuture(QtConcurrent::run([]() {
        return Aetheris::SystemAdmin::collectInventory();
    }));
}

void SystemAdminService::applyInventory(const InventorySnapshot &snapshot)
{
    m_platform = snapshot.platform;
    m_productName = snapshot.productName;
    m_kernel = snapshot.kernel;
    m_secureBoot = snapshot.secureBoot;
    m_dkmsAvailable = snapshot.dkmsAvailable;
    m_pacmanAvailable = snapshot.pacmanAvailable;
    m_devices = snapshot.toVariantList();
    emit inventoryChanged();
}

void SystemAdminService::reloadRepositories()
{
    const QString pacmanConf = QStringLiteral("/etc/pacman.conf");
    const QString mirrorlist = QStringLiteral("/etc/pacman.d/mirrorlist");
    QString error;
    const QList<Aetheris::SystemAdmin::RepositoryBlock> blocks =
        SystemAdminOps::parseRepositories(pacmanConf, &error);
    if (!error.isEmpty())
        setLastError(error);

    QVariantList repositories;
    QStringList mirrorUrls;
    for (const auto &block : blocks) {
        QVariantMap map = block.toMap();
        map.insert(QStringLiteral("serverCount"), block.servers.size());
        if (map.value(QStringLiteral("sigLevel")).toString().isEmpty())
            map.insert(QStringLiteral("sigLevel"), QStringLiteral("继承全局设置"));
        repositories.append(map);
        for (const QString &server : block.servers) {
            if (!mirrorUrls.contains(server))
                mirrorUrls.append(server);
        }
    }
    if (mirrorUrls.isEmpty()) {
        for (const QString &url : SystemAdminOps::availableMirrors(mirrorlist)) {
            if (!mirrorUrls.contains(url))
                mirrorUrls.append(url);
        }
    }
    m_repositories = repositories;

    // 保留上一轮测速结果，避免刷新时闪回未测试。
    QHash<QString, QVariantMap> previous;
    for (const QVariant &value : m_mirrors) {
        const QVariantMap map = value.toMap();
        previous.insert(map.value(QStringLiteral("url")).toString(), map);
    }
    QVariantList mirrors;
    for (int i = 0; i < mirrorUrls.size(); ++i) {
        const QString url = mirrorUrls.at(i);
        QVariantMap map = previous.value(url);
        if (map.isEmpty()) {
            map = {{QStringLiteral("url"), url},
                   {QStringLiteral("status"), QStringLiteral("untested")},
                   {QStringLiteral("latencyMs"), -1},
                   {QStringLiteral("speedKBps"), 0.0},
                   {QStringLiteral("httpStatus"), 0},
                   {QStringLiteral("lastModified"), QString()},
                   {QStringLiteral("error"), QString()}};
        }
        map.insert(QStringLiteral("index"), i);
        map.insert(QStringLiteral("active"), i == 0);
        map.insert(QStringLiteral("host"), QUrl(url).host());
        mirrors.append(map);
    }
    m_mirrors = mirrors;

    // 软件包数据库 / 签名 / 锁 的真实状态。
    QVariantMap status;
    QDir syncDir(QStringLiteral("/var/lib/pacman/sync"));
    QStringList databases = syncDir.entryList({QStringLiteral("*.db")},
                                              QDir::Files, QDir::Time);
    qint64 newest = 0;
    for (const QString &db : databases) {
        const qint64 modified = QFileInfo(syncDir.filePath(db)).lastModified().toSecsSinceEpoch();
        newest = qMax(newest, modified);
    }
    status.insert(QStringLiteral("databaseCount"), databases.size());
    status.insert(QStringLiteral("databaseNames"), databases);
    status.insert(QStringLiteral("lastSync"),
                  newest > 0 ? QDateTime::fromSecsSinceEpoch(newest).toString(Qt::ISODate)
                             : QString());
    status.insert(QStringLiteral("lastSyncAgeHours"),
                  newest > 0 ? (QDateTime::currentSecsSinceEpoch() - newest) / 3600 : -1);
    status.insert(QStringLiteral("lockHeld"),
                  QFileInfo::exists(QStringLiteral("/var/lib/pacman/db.lck")));
    status.insert(QStringLiteral("keyringPresent"),
                  QFileInfo::exists(QStringLiteral("/etc/pacman.d/gnupg")));
    status.insert(QStringLiteral("configPath"), pacmanConf);
    status.insert(QStringLiteral("mirrorlistPath"), mirrorlist);
    status.insert(QStringLiteral("mirrorCount"), mirrorUrls.size());
    status.insert(QStringLiteral("repoCount"), repositories.size());
    status.insert(QStringLiteral("adminServiceAvailable"), m_adminServiceAvailable);
    m_repositoryStatus = status;

    emit repositoriesChanged();
    emit mirrorsChanged();
}

QString SystemAdminService::probeUrlFor(const QString &server) const
{
    QString url = server.trimmed();
    if (url.isEmpty())
        return {};
    url.replace(QStringLiteral("$repo"), QStringLiteral("core"));
    const QString arch = QSysInfo::buildCpuArchitecture() == QStringLiteral("x86_64")
                             ? QStringLiteral("x86_64") : QSysInfo::buildCpuArchitecture();
    url.replace(QStringLiteral("$arch"), arch);
    if (!url.endsWith(QLatin1Char('/')))
        url += QLatin1Char('/');
    if (!url.endsWith(QStringLiteral("core.db")))
        url += QStringLiteral("core.db");
    return url;
}

void SystemAdminService::testMirrors()
{
    if (m_mirrorTesting || m_mirrors.isEmpty())
        return;
    m_mirrorTesting = true;
    emit mirrorTestingChanged();
    ++m_probeGeneration;
    m_probesPending = 0;
    for (int i = 0; i < m_mirrors.size(); ++i) {
        QVariantMap map = m_mirrors.at(i).toMap();
        map.insert(QStringLiteral("status"), QStringLiteral("testing"));
        map.insert(QStringLiteral("error"), QString());
        m_mirrors[i] = map;
    }
    emit mirrorsChanged();
    for (int i = 0; i < m_mirrors.size() && i < 12; ++i) {
        const QVariantMap map = m_mirrors.at(i).toMap();
        if (map.value(QStringLiteral("url")).toString().isEmpty())
            continue;
        ++m_probesPending;
        startMirrorProbe(map.value(QStringLiteral("url")).toString(), i);
    }
    if (m_probesPending == 0) {
        m_mirrorTesting = false;
        emit mirrorTestingChanged();
    }
}

void SystemAdminService::startMirrorProbe(const QString &url, int index)
{
    const QString probe = probeUrlFor(url);
    const int generation = m_probeGeneration;
    if (probe.isEmpty()) {
        --m_probesPending;
        return;
    }
    QNetworkRequest request{QUrl(probe)};
    request.setHeader(QNetworkRequest::UserAgentHeader,
                      QStringLiteral("Aetheris/0.9 system-admin"));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setAttribute(QNetworkRequest::CacheLoadControlAttribute,
                         QNetworkRequest::AlwaysNetwork);
    QNetworkReply *reply = m_network->get(request);
    auto *timer = new QTimer(reply);
    timer->setSingleShot(true);
    timer->setInterval(9000);
    auto *elapsed = new QElapsedTimer();
    elapsed->start();
    connect(timer, &QTimer::timeout, reply, [reply, elapsed, index, generation, this]() {
        reply->setProperty("aetherisHandled", true);
        reply->abort();
        QVariantMap map = m_mirrors.at(index).toMap();
        if (generation != m_probeGeneration)
            return;
        map.insert(QStringLiteral("status"), QStringLiteral("failed"));
        map.insert(QStringLiteral("latencyMs"), elapsed->elapsed());
        map.insert(QStringLiteral("error"), QStringLiteral("响应超时（9 秒）"));
        m_mirrors[index] = map;
    });
    timer->start();
    connect(reply, &QNetworkReply::finished, this,
            [this, reply, timer, elapsed, index, generation]() {
        timer->stop();
        const qint64 elapsedMs = elapsed->elapsed();
        delete elapsed;
        if (reply->property("aetherisHandled").toBool()) {
            reply->deleteLater();
            --m_probesPending;
            emit mirrorsChanged();
            if (m_probesPending <= 0) {
                m_mirrorTesting = false;
                emit mirrorTestingChanged();
            }
            return;
        }
        reply->deleteLater();
        if (generation != m_probeGeneration) {
            --m_probesPending;
            return;
        }
        QVariantMap map = index >= 0 && index < m_mirrors.size()
                              ? m_mirrors.at(index).toMap() : QVariantMap();
        const int httpStatus = reply->attribute(
            QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const qint64 bytes = reply->readAll().size();
        const QString lastModified = reply->header(
            QNetworkRequest::LastModifiedHeader).toDateTime().toString(Qt::ISODate);
        map.insert(QStringLiteral("httpStatus"), httpStatus);
        map.insert(QStringLiteral("latencyMs"), elapsedMs);
        map.insert(QStringLiteral("lastModified"), lastModified);
        if (reply->error() != QNetworkReply::NoError || httpStatus < 200 || httpStatus >= 400) {
            map.insert(QStringLiteral("status"), QStringLiteral("failed"));
            map.insert(QStringLiteral("speedKBps"), 0.0);
            map.insert(QStringLiteral("error"), reply->errorString().isEmpty()
                          ? QStringLiteral("HTTP %1").arg(httpStatus)
                          : reply->errorString());
        } else {
            const double seconds = qMax<qint64>(1, elapsedMs) / 1000.0;
            const double speed = (bytes / 1024.0) / seconds;
            map.insert(QStringLiteral("status"),
                       speed < 80.0 ? QStringLiteral("slow") : QStringLiteral("ok"));
            map.insert(QStringLiteral("speedKBps"), speed);
            map.insert(QStringLiteral("error"), QString());
        }
        map.insert(QStringLiteral("checkedAt"),
                   QDateTime::currentDateTime().toString(Qt::ISODate));
        if (index >= 0 && index < m_mirrors.size())
            m_mirrors[index] = map;
        --m_probesPending;
        emit mirrorsChanged();
        if (m_probesPending <= 0) {
            m_mirrorTesting = false;
            emit mirrorTestingChanged();
            qInfo() << "[SystemAdminService] 镜像测速完成:" << m_mirrors.size() << "个";
        }
    });
}

void SystemAdminService::startJob(const QString &op, const QVariantMap &extra)
{
    Q_UNUSED(op);
    Q_UNUSED(extra);
    if (busy()) {
        setLastError(QStringLiteral("已有系统管理任务正在执行"));
        return;
    }
    setLastError(QStringLiteral("特权系统管理服务未启用，拒绝以普通用户权限执行系统级修改。"));
    emit operationFinished(false, m_lastError);
}

void SystemAdminService::pollJob()
{
    m_jobTimer->stop();
    m_jobCallInFlight = false;
}

void SystemAdminService::finishJob(bool ok, const QString &message)
{
    m_jobTimer->stop();
    m_jobCallInFlight = false;
    m_job.insert(QStringLiteral("state"),
                 ok ? QStringLiteral("succeeded") : QStringLiteral("failed"));
    m_job.insert(QStringLiteral("message"), message);
    emit jobChanged();
    if (!ok)
        setLastError(message);
    emit operationFinished(ok, message);
    m_jobId.clear();
    QTimer::singleShot(600, this, [this]() { refresh(); });
}

void SystemAdminService::cancelJob()
{
    m_jobTimer->stop();
    m_jobCallInFlight = false;
    m_jobId.clear();
}

void SystemAdminService::installDriver(const QString &deviceId, const QString &package)
{
    startJob(QStringLiteral("driver.install"),
             {{QStringLiteral("deviceId"), deviceId},
              {QStringLiteral("package"), package}});
}

void SystemAdminService::removeDriver(const QString &deviceId, const QString &package)
{
    startJob(QStringLiteral("driver.remove"),
             {{QStringLiteral("deviceId"), deviceId},
              {QStringLiteral("package"), package}});
}

void SystemAdminService::loadModule(const QString &deviceId, const QString &module)
{
    startJob(QStringLiteral("driver.load"),
             {{QStringLiteral("deviceId"), deviceId},
              {QStringLiteral("module"), module}});
}

void SystemAdminService::unloadModule(const QString &deviceId, const QString &module)
{
    startJob(QStringLiteral("driver.unload"),
             {{QStringLiteral("deviceId"), deviceId},
              {QStringLiteral("module"), module}});
}

void SystemAdminService::setMirror(const QString &url)
{
    startJob(QStringLiteral("repo.mirror"), {{QStringLiteral("url"), url}});
}

void SystemAdminService::restoreMirrors()
{
    startJob(QStringLiteral("repo.restoreMirror"), {});
}

void SystemAdminService::addRepository(const QString &name, const QString &url,
                                       const QString &sigLevel, bool trusted)
{
    startJob(QStringLiteral("repo.add"),
             {{QStringLiteral("name"), name},
              {QStringLiteral("url"), url},
              {QStringLiteral("sigLevel"),
               sigLevel.isEmpty() ? QStringLiteral("Required DatabaseRequired") : sigLevel},
              {QStringLiteral("trusted"), trusted}});
}

void SystemAdminService::setRepositoryEnabled(const QString &name, bool enabled)
{
    startJob(enabled ? QStringLiteral("repo.enable") : QStringLiteral("repo.disable"),
             {{QStringLiteral("name"), name}});
}

void SystemAdminService::removeRepository(const QString &name)
{
    startJob(QStringLiteral("repo.remove"), {{QStringLiteral("name"), name}});
}

void SystemAdminService::restoreRepositories()
{
    startJob(QStringLiteral("repo.restore"), {});
}

void SystemAdminService::syncDatabases()
{
    startJob(QStringLiteral("repo.sync"), {});
}

void SystemAdminService::restoreDriverConfig()
{
    startJob(QStringLiteral("driver.restore"), {});
}

QString SystemAdminService::driverLogs() const
{
    // 内核环缓冲通常对普通会话可读；journalctl 不可用时如实回退。
    QProcess process;
    process.setProgram(QStringLiteral("journalctl"));
    process.setProcessChannelMode(QProcess::MergedChannels);
    process.setArguments({QStringLiteral("-k"), QStringLiteral("-n"), QStringLiteral("120"),
                          QStringLiteral("--no-pager"), QStringLiteral("--output=short")});
    process.start();
    if (process.waitForFinished(2500) && process.exitCode() == 0) {
        const QString output = QString::fromUtf8(process.readAll()).trimmed();
        if (!output.isEmpty())
            return output;
    }
    process.kill();
    process.waitForFinished(300);
    QProcess dmesg;
    dmesg.setProgram(QStringLiteral("dmesg"));
    dmesg.setProcessChannelMode(QProcess::MergedChannels);
    dmesg.setArguments({QStringLiteral("-T")});
    dmesg.start();
    if (dmesg.waitForFinished(2000) && dmesg.exitCode() == 0) {
        const QStringList lines = QString::fromUtf8(dmesg.readAll()).split(QLatin1Char('\n'));
        return lines.mid(qMax(0, lines.size() - 121)).join(QLatin1Char('\n'));
    }
    return QStringLiteral("当前会话无法读取内核日志（journalctl/dmesg 均不可用）");
}

QString SystemAdminService::logTail(int lines) const
{
    const QVariantList log = m_job.value(QStringLiteral("log")).toList();
    const int start = qMax(0, log.size() - qMax(1, lines));
    QStringList output;
    for (int i = start; i < log.size(); ++i)
        output.append(log.at(i).toString());
    return output.join(QLatin1Char('\n'));
}
