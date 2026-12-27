#pragma once

#include <QObject>
#include <QHash>
#include <QVariantList>
#include <QVariantMap>
#include <QByteArray>
#include <QElapsedTimer>

class QNetworkAccessManager;
class QNetworkReply;
class QFile;
class QSaveFile;

// =============================================================================
// Aetheris 观澜 · Loran - 异步 WebDAV 客户端
// =============================================================================
// 约束：
//   - 所有网络请求异步，绝不阻塞 GUI 线程；
//   - 上传/下载流式写盘，不把大文件读入内存；
//   - 每个请求都有超时、取消和明确的错误消息；
//   - 自签名证书仅在用户为该服务器显式开启时放行。
// =============================================================================

class WebDavClient : public QObject
{
    Q_OBJECT

public:
    explicit WebDavClient(QObject *parent = nullptr);
    ~WebDavClient() override;

    void list(const QString &requestId, const QVariantMap &server, const QString &path);
    void testConnection(const QString &serverId, const QVariantMap &server);
    void makeCollection(const QString &serverId, const QVariantMap &server, const QString &path);
    void removeResource(const QString &serverId, const QVariantMap &server, const QString &path);

    void upload(const QString &transferId, const QVariantMap &server,
                const QString &localPath, const QString &remotePath, bool overwrite);
    void download(const QString &transferId, const QVariantMap &server,
                  const QString &remotePath, const QString &localPath, bool overwrite);
    void cancel(const QString &transferId);

signals:
    void listFinished(const QString &requestId, const QString &path, const QVariantList &entries);
    void listFailed(const QString &requestId, const QString &path, const QString &message, int status);
    void testFinished(const QString &serverId, bool ok, const QString &message, int elapsedMs);
    void operationFinished(const QString &serverId, const QString &operation,
                           const QString &path, bool ok, const QString &message);
    void transferProgress(const QString &transferId, qint64 received, qint64 total);
    void transferConflict(const QString &transferId, const QString &remotePath,
                          const QString &localPath, bool upload);
    void transferFinished(const QString &transferId, bool ok, const QString &message, bool canceled);

private:
    enum class Kind {
        List,
        Test,
        Mkcol,
        Delete,
        ExistsForUpload,
        Upload,
        Download
    };

    struct Pending {
        Kind kind = Kind::List;
        QString requestId;
        QString serverId;
        QString path;          // 远程路径 / 请求路径
        QString localPath;
        QString remotePath;
        QVariantMap server;
        bool overwrite = false;
        QElapsedTimer timer;
        QFile *uploadFile = nullptr;
        QSaveFile *saveFile = nullptr;
        qint64 total = -1;
    };

    QNetworkReply *startRequest(const QByteArray &method, const QUrl &url,
                                const QVariantMap &server, const QByteArray &body,
                                const QByteArray &depth, Pending pending);
    void handleFinished(QNetworkReply *reply);
    void beginUpload(const Pending &pending);
    void beginDownload(const Pending &pending);
    void cleanupPending(Pending &pending);
    static QVariantList parseListing(const QByteArray &body, const QVariantMap &server,
                                     const QString &requestedPath, QString *error);
    static QString httpErrorText(int status);
    static QString networkErrorText(QNetworkReply *reply);

    QNetworkAccessManager *m_manager = nullptr;
    QHash<QNetworkReply *, Pending> m_pending;
};
