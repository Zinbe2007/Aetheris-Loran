#include "webdav_service.h"
#include "webdav_client.h"
#include "webdav_store.h"
#include "webdav_types.h"

#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QStandardPaths>
#include <QUuid>
#include <QDebug>

WebDavService::WebDavService(QObject *parent)
    : QObject(parent)
    , m_store(new WebDavStore(this))
    , m_client(new WebDavClient(this))
{
    m_store->setProfile(QStringLiteral("shared"), nullptr);
    reloadServers();

    connect(m_client, &WebDavClient::listFinished, this, &WebDavService::onListFinished);
    connect(m_client, &WebDavClient::listFailed, this, &WebDavService::onListFailed);
    connect(m_client, &WebDavClient::operationFinished, this, &WebDavService::onOperationFinished);
    connect(m_client, &WebDavClient::transferProgress, this, &WebDavService::onTransferProgress);
    connect(m_client, &WebDavClient::transferConflict, this, &WebDavService::onTransferConflict);
    connect(m_client, &WebDavClient::transferFinished, this, &WebDavService::onTransferFinished);
    connect(m_client, &WebDavClient::testFinished, this,
            [this](const QString &id, bool ok, const QString &message, int) {
                setStatus(message);
                emit serverTestFinished(id, ok, message);
                emit toast(message);
            });
}

WebDavService::~WebDavService() = default;

QString WebDavService::profileId() const
{
    return m_store ? m_store->profileId() : QStringLiteral("shared");
}

QString WebDavService::homePath() const
{
    return QDir::homePath();
}

QString WebDavService::downloadRoot() const
{
    return QDir::homePath() + QStringLiteral("/Downloads/Aetheris WebDAV");
}

void WebDavService::setProfile(const QString &userId)
{
    if (!m_store)
        return;
    QString error;
    if (!m_store->setProfile(userId, &error)) {
        setStatus(error);
        return;
    }
    m_currentServerId.clear();
    m_currentPath = QStringLiteral("/");
    m_entries.clear();
    emit currentServerChanged();
    emit currentPathChanged();
    emit entriesChanged();
    reloadServers();
    emit profileChanged();
    setStatus(QStringLiteral("就绪"));
}

void WebDavService::reloadServers()
{
    m_servers = m_store ? m_store->servers() : QVariantList();
    emit serversChanged();
}

void WebDavService::setStatus(const QString &message)
{
    if (m_statusMessage == message)
        return;
    m_statusMessage = message;
    emit statusMessageChanged();
}

void WebDavService::setBusy(bool busy)
{
    if (m_busy == busy)
        return;
    m_busy = busy;
    emit busyChanged();
}

void WebDavService::setLoading(bool loading)
{
    if (m_loading == loading)
        return;
    m_loading = loading;
    emit loadingChanged();
}

QVariantMap WebDavService::currentServer() const
{
    if (!m_store || m_currentServerId.isEmpty())
        return {};
    return m_store->server(m_currentServerId);
}

QVariantMap WebDavService::networkServer(const QString &id) const
{
    if (!m_store || id.isEmpty())
        return {};
    QVariantMap server = m_store->server(id);
    if (server.isEmpty())
        return {};
    server.insert(QStringLiteral("password"), m_store->passwordFor(id));
    return server;
}

QVariantMap WebDavService::saveServer(const QVariantMap &input)
{
    QVariantMap result;
    if (!m_store) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), QStringLiteral("WebDAV 服务未初始化"));
        return result;
    }

    QVariantMap server = input;
    QString id = server.value(QStringLiteral("id")).toString().trimmed();
    if (id.isEmpty()) {
        id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        server.insert(QStringLiteral("id"), id);
    }

    const bool isNew = m_store->server(id).isEmpty();
    QString error;
    if (!m_store->upsert(server, &error)) {
        qWarning() << "[WebDAV] saveServer failed:" << error;
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), error);
        return result;
    }

    reloadServers();
    setStatus(isNew ? QStringLiteral("服务器已添加") : QStringLiteral("服务器已更新"));
    result.insert(QStringLiteral("ok"), true);
    result.insert(QStringLiteral("id"), id);
    result.insert(QStringLiteral("message"), isNew ? QStringLiteral("服务器已添加") : QStringLiteral("服务器已更新"));
    return result;
}

QVariantMap WebDavService::removeServer(const QString &id)
{
    QVariantMap result;
    QString error;
    if (!m_store || !m_store->remove(id, &error)) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), error);
        return result;
    }
    if (m_currentServerId == id)
        disconnectServer();
    reloadServers();
    result.insert(QStringLiteral("ok"), true);
    result.insert(QStringLiteral("message"), QStringLiteral("服务器已删除"));
    setStatus(QStringLiteral("服务器已删除"));
    return result;
}

void WebDavService::testServer(const QString &id)
{
    const QVariantMap server = networkServer(id);
    if (server.isEmpty()) {
        setStatus(QStringLiteral("服务器不存在"));
        return;
    }
    setBusy(true);
    setStatus(QStringLiteral("正在测试连接…"));
    m_client->testConnection(id, server);
}

void WebDavService::connectServer(const QString &id)
{
    const QVariantMap server = networkServer(id);
    if (server.isEmpty()) {
        setStatus(QStringLiteral("服务器不存在"));
        return;
    }
    m_currentServerId = id;
    m_currentPath = QStringLiteral("/");
    emit currentServerChanged();
    emit currentPathChanged();
    list(QStringLiteral("/"));
}

void WebDavService::disconnectServer()
{
    m_currentServerId.clear();
    m_currentPath = QStringLiteral("/");
    m_entries.clear();
    m_pendingListId.clear();
    setBusy(false);
    setLoading(false);
    emit currentServerChanged();
    emit currentPathChanged();
    emit entriesChanged();
    setStatus(QStringLiteral("已断开"));
}

void WebDavService::list(const QString &path)
{
    if (m_currentServerId.isEmpty()) {
        setStatus(QStringLiteral("请先选择服务器"));
        return;
    }
    QString error;
    if (!WebDav::isValidRemotePath(path, &error)) {
        setStatus(error);
        return;
    }
    const QVariantMap server = networkServer(m_currentServerId);
    if (server.isEmpty()) {
        setStatus(QStringLiteral("服务器配置不可用"));
        return;
    }

    m_pendingListId = nextRequestId();
    setLoading(true);
    setStatus(QStringLiteral("正在读取目录…"));
    m_client->list(m_pendingListId, server, path);
}

void WebDavService::goUp()
{
    if (m_currentPath.isEmpty() || m_currentPath == QStringLiteral("/")) {
        setStatus(QStringLiteral("已在服务器根目录"));
        return;
    }
    QString parent = m_currentPath;
    while (parent.size() > 1 && parent.endsWith(QLatin1Char('/')))
        parent.chop(1);
    const int slash = parent.lastIndexOf(QLatin1Char('/'));
    parent = slash <= 0 ? QStringLiteral("/") : parent.left(slash);
    list(parent);
}

void WebDavService::refresh()
{
    if (!m_currentServerId.isEmpty())
        list(m_currentPath);
}

QVariantMap WebDavService::createFolder(const QString &name)
{
    QVariantMap result;
    QString error;
    if (!WebDav::isValidName(name, &error)) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), error);
        return result;
    }
    if (m_currentServerId.isEmpty()) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), QStringLiteral("请先选择服务器"));
        return result;
    }
    const QVariantMap server = networkServer(m_currentServerId);
    const QString path = joinRemote(m_currentPath, name.trimmed());
    setBusy(true);
    setStatus(QStringLiteral("正在创建目录…"));
    m_client->makeCollection(m_currentServerId, server, path);
    result.insert(QStringLiteral("ok"), true);
    result.insert(QStringLiteral("message"), QStringLiteral("正在创建目录"));
    return result;
}

QVariantMap WebDavService::deleteEntry(int index)
{
    QVariantMap result;
    if (index < 0 || index >= m_entries.size()) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), QStringLiteral("没有选中文件"));
        return result;
    }
    if (m_currentServerId.isEmpty()) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("message"), QStringLiteral("请先选择服务器"));
        return result;
    }
    const QVariantMap entry = m_entries[index].toMap();
    const QVariantMap server = networkServer(m_currentServerId);
    setBusy(true);
    setStatus(QStringLiteral("正在删除…"));
    m_client->removeResource(m_currentServerId, server, entry.value(QStringLiteral("path")).toString());
    result.insert(QStringLiteral("ok"), true);
    result.insert(QStringLiteral("message"), QStringLiteral("正在删除"));
    return result;
}

QString WebDavService::joinRemote(const QString &base, const QString &name) const
{
    QString parent = base;
    if (parent.isEmpty())
        parent = QStringLiteral("/");
    while (parent.size() > 1 && parent.endsWith(QLatin1Char('/')))
        parent.chop(1);
    if (parent == QStringLiteral("/"))
        return QLatin1Char('/') + name;
    return parent + QLatin1Char('/') + name;
}

void WebDavService::uploadLocal(const QString &localPath)
{
    if (m_currentServerId.isEmpty()) {
        emit toast(QStringLiteral("请先选择服务器"));
        return;
    }
    const QFileInfo info(localPath);
    if (!info.exists() || !info.isFile()) {
        emit toast(QStringLiteral("本地文件不存在"));
        return;
    }
    const QVariantMap server = networkServer(m_currentServerId);
    const QString remotePath = joinRemote(m_currentPath, info.fileName());
    const QString id = QUuid::createUuid().toString(QUuid::WithoutBraces);

    QVariantMap transfer;
    transfer.insert(QStringLiteral("id"), id);
    transfer.insert(QStringLiteral("direction"), QStringLiteral("upload"));
    transfer.insert(QStringLiteral("name"), info.fileName());
    transfer.insert(QStringLiteral("localPath"), info.absoluteFilePath());
    transfer.insert(QStringLiteral("remotePath"), remotePath);
    transfer.insert(QStringLiteral("bytes"), 0);
    transfer.insert(QStringLiteral("total"), info.size());
    transfer.insert(QStringLiteral("status"), QStringLiteral("running"));
    transfer.insert(QStringLiteral("message"), QStringLiteral("正在上传"));
    transfer.insert(QStringLiteral("serverId"), m_currentServerId);
    m_transfers.append(transfer);
    emit transfersChanged();
    setStatus(QStringLiteral("正在上传 %1").arg(info.fileName()));

    m_client->upload(id, server, info.absoluteFilePath(), remotePath, false);
}

void WebDavService::downloadEntry(int index)
{
    if (index < 0 || index >= m_entries.size()) {
        emit toast(QStringLiteral("没有选中文件"));
        return;
    }
    if (m_currentServerId.isEmpty()) {
        emit toast(QStringLiteral("请先选择服务器"));
        return;
    }
    const QVariantMap entry = m_entries[index].toMap();
    if (entry.value(QStringLiteral("isDir")).toBool()) {
        emit toast(QStringLiteral("请进入目录后选择文件下载"));
        return;
    }

    const QString name = entry.value(QStringLiteral("name")).toString();
    QDir().mkpath(downloadRoot());
    QString localPath = downloadRoot() + QLatin1Char('/') + name;
    const QFileInfo existing(localPath);
    const QString id = QUuid::createUuid().toString(QUuid::WithoutBraces);

    QVariantMap transfer;
    transfer.insert(QStringLiteral("id"), id);
    transfer.insert(QStringLiteral("direction"), QStringLiteral("download"));
    transfer.insert(QStringLiteral("name"), name);
    transfer.insert(QStringLiteral("localPath"), localPath);
    transfer.insert(QStringLiteral("remotePath"), entry.value(QStringLiteral("path")));
    transfer.insert(QStringLiteral("bytes"), 0);
    transfer.insert(QStringLiteral("total"), entry.value(QStringLiteral("size")));
    transfer.insert(QStringLiteral("status"), QStringLiteral("running"));
    transfer.insert(QStringLiteral("message"), QStringLiteral("正在下载"));
    transfer.insert(QStringLiteral("serverId"), m_currentServerId);
    m_transfers.append(transfer);
    emit transfersChanged();

    if (existing.exists()) {
        updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("conflict")},
                            {QStringLiteral("message"), QStringLiteral("本地已存在同名文件")}});
        emit transferConflict(id, name, false);
        return;
    }

    setStatus(QStringLiteral("正在下载 %1").arg(name));
    m_client->download(id, networkServer(m_currentServerId),
                       entry.value(QStringLiteral("path")).toString(), localPath, false);
}

void WebDavService::cancelTransfer(const QString &id)
{
    m_client->cancel(id);
    updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("canceled")},
                        {QStringLiteral("message"), QStringLiteral("已取消")}});
    emit transferFinished(id, false, QStringLiteral("已取消"));
}

void WebDavService::retryTransfer(const QString &id)
{
    const int index = transferIndex(id);
    if (index < 0)
        return;
    const QVariantMap transfer = m_transfers[index].toMap();
    const QString status = transfer.value(QStringLiteral("status")).toString();
    if (status == QStringLiteral("running"))
        return;
    if (status == QStringLiteral("done"))
        return;

    const QString serverId = transfer.value(QStringLiteral("serverId")).toString();
    const QVariantMap server = networkServer(serverId);
    if (server.isEmpty()) {
        updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("failed")},
                            {QStringLiteral("message"), QStringLiteral("服务器配置已不存在")}});
        return;
    }

    updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("running")},
                        {QStringLiteral("bytes"), 0},
                        {QStringLiteral("message"), QStringLiteral("正在重试")}});
    if (transfer.value(QStringLiteral("direction")).toString() == QStringLiteral("upload")) {
        m_client->upload(id, server, transfer.value(QStringLiteral("localPath")).toString(),
                         transfer.value(QStringLiteral("remotePath")).toString(), true);
    } else {
        m_client->download(id, server, transfer.value(QStringLiteral("remotePath")).toString(),
                           transfer.value(QStringLiteral("localPath")).toString(), true);
    }
}

void WebDavService::resolveConflict(const QString &id, bool overwrite)
{
    const int index = transferIndex(id);
    if (index < 0)
        return;
    const QVariantMap transfer = m_transfers[index].toMap();
    if (!overwrite) {
        updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("canceled")},
                            {QStringLiteral("message"), QStringLiteral("已跳过")}});
        emit transferFinished(id, false, QStringLiteral("已跳过"));
        return;
    }

    const QVariantMap server = networkServer(transfer.value(QStringLiteral("serverId")).toString());
    if (server.isEmpty()) {
        updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("failed")},
                            {QStringLiteral("message"), QStringLiteral("服务器配置已不存在")}});
        return;
    }
    updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("running")},
                        {QStringLiteral("bytes"), 0},
                        {QStringLiteral("message"), QStringLiteral("正在覆盖")}});
    if (transfer.value(QStringLiteral("direction")).toString() == QStringLiteral("upload")) {
        m_client->upload(id, server, transfer.value(QStringLiteral("localPath")).toString(),
                         transfer.value(QStringLiteral("remotePath")).toString(), true);
    } else {
        m_client->download(id, server, transfer.value(QStringLiteral("remotePath")).toString(),
                           transfer.value(QStringLiteral("localPath")).toString(), true);
    }
}

void WebDavService::clearFinishedTransfers()
{
    QVariantList kept;
    for (const QVariant &value : m_transfers) {
        const QString status = value.toMap().value(QStringLiteral("status")).toString();
        if (status == QStringLiteral("running") || status == QStringLiteral("conflict"))
            kept.append(value);
    }
    m_transfers = kept;
    emit transfersChanged();
}

int WebDavService::transferIndex(const QString &id) const
{
    for (int i = 0; i < m_transfers.size(); ++i) {
        if (m_transfers[i].toMap().value(QStringLiteral("id")).toString() == id)
            return i;
    }
    return -1;
}

void WebDavService::updateTransfer(const QString &id, const QVariantMap &patch)
{
    const int index = transferIndex(id);
    if (index < 0)
        return;
    QVariantMap transfer = m_transfers[index].toMap();
    for (auto it = patch.constBegin(); it != patch.constEnd(); ++it)
        transfer.insert(it.key(), it.value());
    m_transfers[index] = transfer;
    emit transfersChanged();
}

QString WebDavService::nextRequestId()
{
    return QString::number(++m_requestCounter);
}

void WebDavService::onListFinished(const QString &requestId, const QString &path,
                                   const QVariantList &entries)
{
    if (requestId != m_pendingListId)
        return;
    m_entries = entries;
    m_currentPath = path;
    setLoading(false);
    setBusy(false);
    setStatus(QStringLiteral("%1 项").arg(entries.size()));
    emit entriesChanged();
    emit currentPathChanged();
}

void WebDavService::onListFailed(const QString &requestId, const QString &path,
                                 const QString &message, int status)
{
    Q_UNUSED(path)
    Q_UNUSED(status)
    if (requestId != m_pendingListId)
        return;
    setLoading(false);
    setBusy(false);
    setStatus(message);
    emit listingFailed(message);
}

void WebDavService::onOperationFinished(const QString &serverId, const QString &operation,
                                       const QString &path, bool ok, const QString &message)
{
    Q_UNUSED(serverId)
    Q_UNUSED(operation)
    Q_UNUSED(path)
    setBusy(false);
    setStatus(message);
    emit operationFinished(message, ok);
    if (ok) {
        refresh();
    }
}

void WebDavService::onTransferProgress(const QString &id, qint64 received, qint64 total)
{
    const int index = transferIndex(id);
    if (index < 0)
        return;
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    const qint64 last = m_lastProgressMs.value(id, 0);
    QVariantMap transfer = m_transfers[index].toMap();
    transfer.insert(QStringLiteral("bytes"), received);
    if (total > 0)
        transfer.insert(QStringLiteral("total"), total);
    m_transfers[index] = transfer;
    if (now - last >= 200) {
        m_lastProgressMs.insert(id, now);
        emit transfersChanged();
    }
}

void WebDavService::onTransferConflict(const QString &id, const QString &remotePath,
                                       const QString &localPath, bool upload)
{
    Q_UNUSED(remotePath)
    Q_UNUSED(localPath)
    const int index = transferIndex(id);
    if (index < 0)
        return;
    const QString name = m_transfers[index].toMap().value(QStringLiteral("name")).toString();
    updateTransfer(id, {{QStringLiteral("status"), QStringLiteral("conflict")},
                        {QStringLiteral("message"), QStringLiteral("目标已存在，等待确认")}});
    emit transferConflict(id, name, upload);
}

void WebDavService::onTransferFinished(const QString &id, bool ok, const QString &message,
                                       bool canceled)
{
    const int index = transferIndex(id);
    if (index < 0)
        return;
    const QString current = m_transfers[index].toMap().value(QStringLiteral("status")).toString();
    if (current == QStringLiteral("conflict") && !ok) {
        // 冲突提示已经单独发出；不要用“目标已存在”覆盖等待状态。
        return;
    }

    const QString status = canceled ? QStringLiteral("canceled")
                                    : (ok ? QStringLiteral("done") : QStringLiteral("failed"));
    updateTransfer(id, {{QStringLiteral("status"), status},
                        {QStringLiteral("message"), message}});
    m_lastProgressMs.remove(id);
    setStatus(message);
    emit transferFinished(id, ok, message);
    if (ok) {
        const QVariantMap transfer = m_transfers[index].toMap();
        if (transfer.value(QStringLiteral("direction")).toString() == QStringLiteral("upload"))
            refresh();
        else
            emit toast(QStringLiteral("已下载到 %1").arg(transfer.value(QStringLiteral("localPath")).toString()));
    }
}

QVariantList WebDavService::localEntries(const QString &dir) const
{
    QVariantList result;
    const QString home = QDir::homePath();
    QString target = dir.trimmed();
    if (target.isEmpty())
        target = home;
    QFileInfo info(target);
    if (!info.exists() || !info.isDir())
        return result;

    const QString canonical = info.canonicalFilePath();
    const QString canonicalHome = QFileInfo(home).canonicalFilePath();
    if (!canonical.startsWith(canonicalHome))
        return result;

    QDir directory(canonical);
    if (canonical != canonicalHome) {
        QVariantMap parent;
        parent.insert(QStringLiteral("name"), QStringLiteral(".."));
        parent.insert(QStringLiteral("path"), QFileInfo(canonical).absolutePath());
        parent.insert(QStringLiteral("isDir"), true);
        parent.insert(QStringLiteral("size"), 0);
        result.append(parent);
    }

    const QFileInfoList list = directory.entryInfoList(
        QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Readable, QDir::DirsFirst | QDir::Name);
    for (const QFileInfo &entry : list) {
        if (entry.fileName().startsWith(QLatin1Char('.')))
            continue;
        QVariantMap map;
        map.insert(QStringLiteral("name"), entry.fileName());
        map.insert(QStringLiteral("path"), entry.absoluteFilePath());
        map.insert(QStringLiteral("isDir"), entry.isDir());
        map.insert(QStringLiteral("size"), entry.isDir() ? 0 : entry.size());
        result.append(map);
    }
    return result;
}

QVariantList WebDavService::localRoots() const
{
    QVariantList roots;
    const QString home = QDir::homePath();
    const QList<QPair<QString, QString>> candidates = {
        {QStringLiteral("主目录"), home},
        {QStringLiteral("下载"), home + QStringLiteral("/Downloads")},
        {QStringLiteral("视频"), home + QStringLiteral("/Videos")},
        {QStringLiteral("图片"), home + QStringLiteral("/Pictures")},
        {QStringLiteral("文档"), home + QStringLiteral("/Documents")},
    };
    for (const auto &item : candidates) {
        if (!QFileInfo(item.second).isDir())
            continue;
        QVariantMap map;
        map.insert(QStringLiteral("name"), item.first);
        map.insert(QStringLiteral("path"), item.second);
        roots.append(map);
    }
    return roots;
}

QString WebDavService::formatSize(qint64 bytes) const
{
    if (bytes < 0)
        return QStringLiteral("—");
    if (bytes < 1024)
        return QStringLiteral("%1 B").arg(bytes);
    const double kb = bytes / 1024.0;
    if (kb < 1024.0)
        return QStringLiteral("%1 KB").arg(kb, 0, 'f', 1);
    const double mb = kb / 1024.0;
    if (mb < 1024.0)
        return QStringLiteral("%1 MB").arg(mb, 0, 'f', 1);
    return QStringLiteral("%1 GB").arg(mb / 1024.0, 0, 'f', 2);
}

QString WebDavService::entrySubtitle(const QVariantMap &entry) const
{
    if (entry.value(QStringLiteral("isDir")).toBool())
        return QStringLiteral("文件夹");
    const qint64 size = entry.value(QStringLiteral("size")).toLongLong();
    const QString modified = entry.value(QStringLiteral("modified")).toString();
    if (modified.isEmpty())
        return formatSize(size);
    const QDateTime dt = QDateTime::fromString(modified, Qt::ISODate);
    if (!dt.isValid())
        return formatSize(size);
    return QStringLiteral("%1 · %2").arg(formatSize(size),
                                         dt.toLocalTime().toString(QStringLiteral("yyyy-MM-dd HH:mm")));
}
