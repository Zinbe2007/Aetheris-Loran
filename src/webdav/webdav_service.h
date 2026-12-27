#pragma once

#include <QObject>
#include <QVariantList>
#include <QVariantMap>
#include <QHash>
#include <QElapsedTimer>

class WebDavStore;
class WebDavClient;

// =============================================================================
// Aetheris 观澜 · Loran - WebDAV 系统服务（QML 门面）
// =============================================================================
// 职责：
//   1. 服务器配置 CRUD 与加密凭据；
//   2. 当前服务器的目录浏览、上传、下载、删除、新建目录；
//   3. 传输队列、进度、取消、重试、覆盖冲突；
//   4. 面向遥控器/手柄的稳定状态输出（不依赖鼠标）。
// =============================================================================

class WebDavService : public QObject
{
    Q_OBJECT

    Q_PROPERTY(QVariantList servers READ servers NOTIFY serversChanged)
    Q_PROPERTY(QVariantList entries READ entries NOTIFY entriesChanged)
    Q_PROPERTY(QVariantList transfers READ transfers NOTIFY transfersChanged)
    Q_PROPERTY(QString currentServerId READ currentServerId NOTIFY currentServerChanged)
    Q_PROPERTY(QString currentPath READ currentPath NOTIFY currentPathChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(QString statusMessage READ statusMessage NOTIFY statusMessageChanged)
    Q_PROPERTY(QString profileId READ profileId NOTIFY profileChanged)
    Q_PROPERTY(QString downloadRoot READ downloadRoot CONSTANT)
    Q_PROPERTY(QString homePath READ homePath CONSTANT)

public:
    explicit WebDavService(QObject *parent = nullptr);
    ~WebDavService() override;

    QVariantList servers() const { return m_servers; }
    QVariantList entries() const { return m_entries; }
    QVariantList transfers() const { return m_transfers; }
    QString currentServerId() const { return m_currentServerId; }
    QString currentPath() const { return m_currentPath; }
    bool busy() const { return m_busy; }
    bool loading() const { return m_loading; }
    QString statusMessage() const { return m_statusMessage; }
    QString profileId() const;
    QString downloadRoot() const;
    QString homePath() const;

    Q_INVOKABLE void setProfile(const QString &userId);
    Q_INVOKABLE QVariantMap currentServer() const;

    Q_INVOKABLE QVariantMap saveServer(const QVariantMap &server);
    Q_INVOKABLE QVariantMap removeServer(const QString &id);
    Q_INVOKABLE void testServer(const QString &id);
    Q_INVOKABLE void connectServer(const QString &id);
    Q_INVOKABLE void disconnectServer();

    Q_INVOKABLE void list(const QString &path);
    Q_INVOKABLE void goUp();
    Q_INVOKABLE void refresh();
    Q_INVOKABLE QVariantMap createFolder(const QString &name);
    Q_INVOKABLE QVariantMap deleteEntry(int index);

    Q_INVOKABLE void uploadLocal(const QString &localPath);
    Q_INVOKABLE void downloadEntry(int index);
    Q_INVOKABLE void cancelTransfer(const QString &id);
    Q_INVOKABLE void retryTransfer(const QString &id);
    Q_INVOKABLE void resolveConflict(const QString &id, bool overwrite);
    Q_INVOKABLE void clearFinishedTransfers();

    Q_INVOKABLE QVariantList localEntries(const QString &dir) const;
    Q_INVOKABLE QVariantList localRoots() const;
    Q_INVOKABLE QString formatSize(qint64 bytes) const;
    Q_INVOKABLE QString entrySubtitle(const QVariantMap &entry) const;

signals:
    void serversChanged();
    void entriesChanged();
    void transfersChanged();
    void currentServerChanged();
    void currentPathChanged();
    void busyChanged();
    void loadingChanged();
    void statusMessageChanged();
    void profileChanged();
    void listingFailed(const QString &message);
    void operationFinished(const QString &message, bool ok);
    void serverTestFinished(const QString &id, bool ok, const QString &message);
    void transferConflict(const QString &id, const QString &name, bool upload);
    void transferFinished(const QString &id, bool ok, const QString &message);
    void toast(const QString &message);

private:
    void reloadServers();
    void setStatus(const QString &message);
    void setBusy(bool busy);
    void setLoading(bool loading);
    QVariantMap networkServer(const QString &id) const;
    void onListFinished(const QString &requestId, const QString &path, const QVariantList &entries);
    void onListFailed(const QString &requestId, const QString &path, const QString &message, int status);
    void onOperationFinished(const QString &serverId, const QString &operation,
                             const QString &path, bool ok, const QString &message);
    void onTransferProgress(const QString &id, qint64 received, qint64 total);
    void onTransferConflict(const QString &id, const QString &remotePath,
                            const QString &localPath, bool upload);
    void onTransferFinished(const QString &id, bool ok, const QString &message, bool canceled);
    int transferIndex(const QString &id) const;
    void updateTransfer(const QString &id, const QVariantMap &patch);
    QString joinRemote(const QString &base, const QString &name) const;
    QString nextRequestId();

    WebDavStore *m_store = nullptr;
    WebDavClient *m_client = nullptr;
    QVariantList m_servers;
    QVariantList m_entries;
    QVariantList m_transfers;
    QString m_currentServerId;
    QString m_currentPath = QStringLiteral("/");
    QString m_pendingListId;
    bool m_busy = false;
    bool m_loading = false;
    QString m_statusMessage;
    quint64 m_requestCounter = 0;
    QHash<QString, qint64> m_lastProgressMs;
};
