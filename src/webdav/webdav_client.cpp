#include "webdav_client.h"
#include "webdav_types.h"

#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QSslError>
#include <QUrl>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>
#include <QDir>
#include <QXmlStreamReader>
#include <QDateTime>
#include <QLocale>
#include <QDebug>

namespace {

constexpr int kRequestTimeoutMs = 25000;
constexpr int kTransferTimeoutMs = 60000;

QByteArray propfindBody(int depth)
{
    Q_UNUSED(depth)
    return QByteArrayLiteral(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        "<d:propfind xmlns:d=\"DAV:\"><d:prop>"
        "<d:displayname/><d:resourcetype/><d:getcontentlength/>"
        "<d:getlastmodified/><d:getcontenttype/>"
        "</d:prop></d:propfind>");
}

QString authorizationHeader(const QVariantMap &server)
{
    const QString user = server.value(QStringLiteral("username")).toString();
    const QString password = server.value(QStringLiteral("password")).toString();
    if (user.isEmpty() && password.isEmpty())
        return QString();
    const QByteArray raw = (user + QLatin1Char(':') + password).toUtf8();
    return QStringLiteral("Basic ") + QString::fromLatin1(raw.toBase64());
}

QString modifiedFromString(const QString &text)
{
    if (text.trimmed().isEmpty())
        return QString();
    QDateTime dt = QDateTime::fromString(text, Qt::RFC2822Date);
    if (!dt.isValid())
        dt = QDateTime::fromString(text, QStringLiteral("ddd, dd MMM yyyy HH:mm:ss 'GMT'"));
    if (!dt.isValid())
        dt = QDateTime::fromString(text, Qt::ISODate);
    if (dt.isValid())
        return dt.toUTC().toString(Qt::ISODate);
    return QString();
}

} // namespace

WebDavClient::WebDavClient(QObject *parent)
    : QObject(parent)
    , m_manager(new QNetworkAccessManager(this))
{
}

WebDavClient::~WebDavClient()
{
    const auto replies = m_pending.keys();
    for (QNetworkReply *reply : replies) {
        Pending pending = m_pending.take(reply);
        cleanupPending(pending);
        reply->abort();
        reply->deleteLater();
    }
}

QNetworkReply *WebDavClient::startRequest(const QByteArray &method, const QUrl &url,
                                          const QVariantMap &server, const QByteArray &body,
                                          const QByteArray &depth, Pending pending)
{
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setTransferTimeout(kRequestTimeoutMs);
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("Aetheris-WebDAV/1.0"));
    if (!depth.isEmpty())
        request.setRawHeader("Depth", depth);
    if (!body.isEmpty() || method == QByteArrayLiteral("PROPFIND"))
        request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/xml; charset=utf-8"));
    const QString auth = authorizationHeader(server);
    if (!auth.isEmpty())
        request.setRawHeader("Authorization", auth.toLatin1());

    pending.server = server;
    pending.timer.start();

    QNetworkReply *reply = m_manager->sendCustomRequest(request, method, body);
    m_pending.insert(reply, pending);

    connect(reply, &QNetworkReply::sslErrors, reply, [reply, server](const QList<QSslError> &errors) {
        if (server.value(QStringLiteral("allowSelfSigned")).toBool()) {
            qWarning() << "[WebDAV] accepting self-signed certificate for"
                       << server.value(QStringLiteral("url")).toString()
                       << "errors:" << errors.size();
            reply->ignoreSslErrors();
        }
    });
    connect(reply, &QNetworkReply::uploadProgress, this,
            [this, reply](qint64 sent, qint64 total) {
                const auto it = m_pending.constFind(reply);
                if (it == m_pending.constEnd())
                    return;
                emit transferProgress(it->requestId, sent, total > 0 ? total : it->total);
            });
    connect(reply, &QNetworkReply::downloadProgress, this,
            [this, reply](qint64 received, qint64 total) {
                const auto it = m_pending.constFind(reply);
                if (it == m_pending.constEnd())
                    return;
                emit transferProgress(it->requestId, received, total > 0 ? total : it->total);
            });
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        handleFinished(reply);
    });

    return reply;
}

void WebDavClient::list(const QString &requestId, const QVariantMap &server, const QString &path)
{
    Pending pending;
    pending.kind = Kind::List;
    pending.requestId = requestId;
    pending.serverId = server.value(QStringLiteral("id")).toString();
    pending.path = path;
    pending.server = server;

    const QUrl url = WebDav::buildUrl(server.value(QStringLiteral("url")).toString(), path);
    startRequest(QByteArrayLiteral("PROPFIND"), url, server, propfindBody(1),
                 QByteArrayLiteral("1"), pending);
}

void WebDavClient::testConnection(const QString &serverId, const QVariantMap &server)
{
    Pending pending;
    pending.kind = Kind::Test;
    pending.serverId = serverId;
    pending.path = QStringLiteral("/");
    pending.server = server;

    const QUrl url = WebDav::buildUrl(server.value(QStringLiteral("url")).toString(), QStringLiteral("/"));
    startRequest(QByteArrayLiteral("PROPFIND"), url, server, propfindBody(0),
                 QByteArrayLiteral("0"), pending);
}

void WebDavClient::makeCollection(const QString &serverId, const QVariantMap &server, const QString &path)
{
    Pending pending;
    pending.kind = Kind::Mkcol;
    pending.serverId = serverId;
    pending.path = path;
    pending.server = server;

    const QUrl url = WebDav::buildUrl(server.value(QStringLiteral("url")).toString(), path);
    startRequest(QByteArrayLiteral("MKCOL"), url, server, QByteArray(), QByteArray(), pending);
}

void WebDavClient::removeResource(const QString &serverId, const QVariantMap &server, const QString &path)
{
    Pending pending;
    pending.kind = Kind::Delete;
    pending.serverId = serverId;
    pending.path = path;
    pending.server = server;

    const QUrl url = WebDav::buildUrl(server.value(QStringLiteral("url")).toString(), path);
    startRequest(QByteArrayLiteral("DELETE"), url, server, QByteArray(), QByteArray(), pending);
}

void WebDavClient::upload(const QString &transferId, const QVariantMap &server,
                          const QString &localPath, const QString &remotePath, bool overwrite)
{
    Pending pending;
    pending.kind = Kind::ExistsForUpload;
    pending.requestId = transferId;
    pending.serverId = server.value(QStringLiteral("id")).toString();
    pending.path = remotePath;
    pending.remotePath = remotePath;
    pending.localPath = localPath;
    pending.server = server;
    pending.overwrite = overwrite;
    pending.total = QFileInfo(localPath).size();

    const QUrl url = WebDav::buildUrl(server.value(QStringLiteral("url")).toString(), remotePath);
    startRequest(QByteArrayLiteral("PROPFIND"), url, server, propfindBody(0),
                 QByteArrayLiteral("0"), pending);
}

void WebDavClient::download(const QString &transferId, const QVariantMap &server,
                            const QString &remotePath, const QString &localPath, bool overwrite)
{
    if (QFileInfo::exists(localPath) && !overwrite) {
        emit transferConflict(transferId, remotePath, localPath, false);
        return;
    }

    Pending pending;
    pending.kind = Kind::Download;
    pending.requestId = transferId;
    pending.serverId = server.value(QStringLiteral("id")).toString();
    pending.remotePath = remotePath;
    pending.localPath = localPath;
    pending.path = remotePath;
    pending.server = server;
    pending.total = -1;

    beginDownload(pending);
}

void WebDavClient::beginUpload(const Pending &pending)
{
    QFile *file = new QFile(pending.localPath);
    if (!file->open(QIODevice::ReadOnly)) {
        delete file;
        emit transferFinished(pending.requestId, false, QStringLiteral("无法读取本地文件"), false);
        return;
    }

    Pending running = pending;
    running.kind = Kind::Upload;
    running.uploadFile = file;
    running.total = file->size();

    QNetworkRequest request(WebDav::buildUrl(
        pending.server.value(QStringLiteral("url")).toString(), pending.remotePath));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setTransferTimeout(kTransferTimeoutMs);
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("Aetheris-WebDAV/1.0"));
    request.setHeader(QNetworkRequest::ContentLengthHeader, running.total);
    const QString auth = authorizationHeader(pending.server);
    if (!auth.isEmpty())
        request.setRawHeader("Authorization", auth.toLatin1());

    QNetworkReply *reply = m_manager->put(request, file);
    m_pending.insert(reply, running);

    connect(reply, &QNetworkReply::sslErrors, reply, [reply, pending](const QList<QSslError> &) {
        if (pending.server.value(QStringLiteral("allowSelfSigned")).toBool())
            reply->ignoreSslErrors();
    });
    connect(reply, &QNetworkReply::uploadProgress, this,
            [this, reply](qint64 sent, qint64 total) {
                const auto it = m_pending.constFind(reply);
                if (it != m_pending.constEnd())
                    emit transferProgress(it->requestId, sent, total > 0 ? total : it->total);
            });
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        handleFinished(reply);
    });
}

void WebDavClient::beginDownload(const Pending &pending)
{
    const QFileInfo target(pending.localPath);
    if (!QDir().mkpath(target.absolutePath())) {
        emit transferFinished(pending.requestId, false, QStringLiteral("无法创建下载目录"), false);
        return;
    }

    QSaveFile *file = new QSaveFile(pending.localPath);
    if (!file->open(QIODevice::WriteOnly)) {
        delete file;
        emit transferFinished(pending.requestId, false, QStringLiteral("无法写入本地文件"), false);
        return;
    }

    Pending running = pending;
    running.kind = Kind::Download;
    running.saveFile = file;

    QNetworkRequest request(WebDav::buildUrl(
        pending.server.value(QStringLiteral("url")).toString(), pending.remotePath));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setTransferTimeout(kTransferTimeoutMs);
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("Aetheris-WebDAV/1.0"));
    const QString auth = authorizationHeader(pending.server);
    if (!auth.isEmpty())
        request.setRawHeader("Authorization", auth.toLatin1());

    QNetworkReply *reply = m_manager->get(request);
    m_pending.insert(reply, running);

    connect(reply, &QNetworkReply::sslErrors, reply, [reply, pending](const QList<QSslError> &) {
        if (pending.server.value(QStringLiteral("allowSelfSigned")).toBool())
            reply->ignoreSslErrors();
    });
    connect(reply, &QNetworkReply::readyRead, reply, [this, reply, file]() {
        if (file && file->isOpen() && reply) {
            const QByteArray chunk = reply->readAll();
            if (!chunk.isEmpty())
                file->write(chunk);
        }
    });
    connect(reply, &QNetworkReply::downloadProgress, this,
            [this, reply](qint64 received, qint64 total) {
                const auto it = m_pending.constFind(reply);
                if (it != m_pending.constEnd())
                    emit transferProgress(it->requestId, received, total);
            });
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        handleFinished(reply);
    });
}

void WebDavClient::cancel(const QString &transferId)
{
    const auto replies = m_pending.keys();
    for (QNetworkReply *reply : replies) {
        const auto it = m_pending.constFind(reply);
        if (it == m_pending.constEnd() || it->requestId != transferId)
            continue;
        reply->abort();
        return;
    }
}

void WebDavClient::cleanupPending(Pending &pending)
{
    if (pending.uploadFile) {
        pending.uploadFile->close();
        delete pending.uploadFile;
        pending.uploadFile = nullptr;
    }
    if (pending.saveFile) {
        pending.saveFile->cancelWriting();
        delete pending.saveFile;
        pending.saveFile = nullptr;
    }
}

void WebDavClient::handleFinished(QNetworkReply *reply)
{
    if (!m_pending.contains(reply)) {
        reply->deleteLater();
        return;
    }
    Pending pending = m_pending.take(reply);
    const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const bool canceled = reply->error() == QNetworkReply::OperationCanceledError;

    auto finish = [&](bool ok, const QString &message) {
        cleanupPending(pending);
        if (pending.kind == Kind::Upload || pending.kind == Kind::Download
                || pending.kind == Kind::ExistsForUpload) {
            emit transferFinished(pending.requestId, ok, message, canceled);
        }
        reply->deleteLater();
    };

    if (canceled) {
        finish(false, QStringLiteral("已取消"));
        return;
    }

    switch (pending.kind) {
    case Kind::List: {
        if (reply->error() != QNetworkReply::NoError) {
            emit listFailed(pending.requestId, pending.path,
                            networkErrorText(reply), status);
            finish(false, networkErrorText(reply));
            return;
        }
        QString parseError;
        const QVariantList entries = parseListing(reply->readAll(), pending.server,
                                                  pending.path, &parseError);
        if (!parseError.isEmpty()) {
            emit listFailed(pending.requestId, pending.path, parseError, status);
        } else {
            emit listFinished(pending.requestId, pending.path, entries);
        }
        finish(true, QString());
        return;
    }
    case Kind::Test: {
        const int elapsed = static_cast<int>(pending.timer.elapsed());
        if (reply->error() == QNetworkReply::NoError && (status == 207 || status == 200 || status == 0)) {
            emit testFinished(pending.serverId, true,
                              QStringLiteral("连接成功 · %1 ms").arg(elapsed), elapsed);
        } else {
            emit testFinished(pending.serverId, false,
                              status > 0 ? httpErrorText(status) : networkErrorText(reply), elapsed);
        }
        finish(status == 207 || status == 200, QString());
        return;
    }
    case Kind::Mkcol: {
        const bool ok = reply->error() == QNetworkReply::NoError
                        && (status == 201 || status == 200 || status == 204);
        emit operationFinished(pending.serverId, QStringLiteral("mkcol"), pending.path,
                               ok, ok ? QStringLiteral("目录已创建") : httpErrorText(status));
        finish(ok, QString());
        return;
    }
    case Kind::Delete: {
        const bool ok = reply->error() == QNetworkReply::NoError
                        && (status == 204 || status == 200 || status == 202);
        emit operationFinished(pending.serverId, QStringLiteral("delete"), pending.path,
                               ok, ok ? QStringLiteral("已删除") : httpErrorText(status));
        finish(ok, QString());
        return;
    }
    case Kind::ExistsForUpload: {
        const bool exists = (status == 207 || status == 200) && reply->error() == QNetworkReply::NoError;
        if (reply->error() != QNetworkReply::NoError
                && reply->error() != QNetworkReply::ContentNotFoundError
                && status != 404) {
            finish(false, networkErrorText(reply));
            return;
        }
        if (exists && !pending.overwrite) {
            emit transferConflict(pending.requestId, pending.remotePath, pending.localPath, true);
            finish(false, QStringLiteral("目标已存在"));
            return;
        }
        beginUpload(pending);
        reply->deleteLater();
        return;
    }
    case Kind::Upload: {
        const bool ok = reply->error() == QNetworkReply::NoError
                        && (status == 201 || status == 200 || status == 204);
        finish(ok, ok ? QStringLiteral("上传完成") : httpErrorText(status));
        return;
    }
    case Kind::Download: {
        if (pending.saveFile) {
            const QByteArray tail = reply->readAll();
            if (!tail.isEmpty())
                pending.saveFile->write(tail);
        }
        const bool ok = reply->error() == QNetworkReply::NoError
                        && (status == 200 || status == 206 || status == 0);
        if (ok && pending.saveFile) {
            if (!pending.saveFile->commit()) {
                finish(false, QStringLiteral("写入本地文件失败"));
                return;
            }
            pending.saveFile = nullptr;
            finish(true, QStringLiteral("下载完成"));
        } else {
            if (pending.saveFile) {
                const QString failedPath = pending.saveFile->fileName();
                pending.saveFile->cancelWriting();
                delete pending.saveFile;
                pending.saveFile = nullptr;
                QFile::remove(failedPath);
            }
            finish(false, status > 0 ? httpErrorText(status) : networkErrorText(reply));
        }
        return;
    }
    }
    reply->deleteLater();
}

QVariantList WebDavClient::parseListing(const QByteArray &body, const QVariantMap &server,
                                        const QString &requestedPath, QString *error)
{
    QVariantList entries;
    QXmlStreamReader xml(body);

    WebDav::Entry current;
    bool inResponse = false;
    bool sawCollection = false;
    bool sawResponse = false;

    const QString baseUrl = server.value(QStringLiteral("url")).toString();
    QString normalizedRequest = requestedPath;
    if (!normalizedRequest.startsWith(QLatin1Char('/')))
        normalizedRequest.prepend(QLatin1Char('/'));
    while (normalizedRequest.size() > 1 && normalizedRequest.endsWith(QLatin1Char('/')))
        normalizedRequest.chop(1);

    while (!xml.atEnd()) {
        xml.readNext();
        if (xml.isStartElement()) {
            const QString name = xml.name().toString();
            if (name == QStringLiteral("response")) {
                current = WebDav::Entry();
                inResponse = true;
                sawCollection = false;
                sawResponse = true;
            } else if (!inResponse) {
                continue;
            } else if (name == QStringLiteral("href")) {
                current.path = WebDav::hrefToPath(baseUrl, xml.readElementText());
            } else if (name == QStringLiteral("displayname")) {
                current.name = xml.readElementText();
            } else if (name == QStringLiteral("getcontentlength")) {
                current.size = xml.readElementText().toLongLong();
            } else if (name == QStringLiteral("getlastmodified")) {
                current.modified = QDateTime::fromString(
                    modifiedFromString(xml.readElementText()), Qt::ISODate);
            } else if (name == QStringLiteral("getcontenttype")) {
                current.contentType = xml.readElementText();
            } else if (name == QStringLiteral("collection")) {
                sawCollection = true;
            }
        } else if (xml.isEndElement() && xml.name() == QStringLiteral("response")) {
            inResponse = false;
            if (current.path.isEmpty())
                continue;
            if (current.path == normalizedRequest)
                continue;
            if (normalizedRequest != QStringLiteral("/")
                    && !current.path.startsWith(normalizedRequest + QLatin1Char('/')))
                continue;

            current.isDir = sawCollection
                            || current.contentType == QStringLiteral("httpd/unix-directory")
                            || (current.path.endsWith(QLatin1Char('/')) && current.size == 0);
            if (current.name.trimmed().isEmpty())
                current.name = WebDav::pathBaseName(current.path);
            if (current.name.isEmpty() || current.name == QStringLiteral("/"))
                continue;
            if (current.path.endsWith(QLatin1Char('/')) && current.path.size() > 1)
                current.path.chop(1);
            entries.append(current.toMap());
        }
    }

    if (xml.hasError() && entries.isEmpty()) {
        if (error) *error = QStringLiteral("服务器返回的目录数据无法解析");
        return {};
    }
    if (!sawResponse && entries.isEmpty()) {
        if (error) *error = QStringLiteral("服务器未返回有效的 WebDAV 目录");
        return {};
    }

    std::sort(entries.begin(), entries.end(), [](const QVariant &a, const QVariant &b) {
        const QVariantMap ma = a.toMap();
        const QVariantMap mb = b.toMap();
        const bool da = ma.value(QStringLiteral("isDir")).toBool();
        const bool db = mb.value(QStringLiteral("isDir")).toBool();
        if (da != db)
            return da;
        return QString::localeAwareCompare(ma.value(QStringLiteral("name")).toString(),
                                           mb.value(QStringLiteral("name")).toString()) < 0;
    });
    return entries;
}

QString WebDavClient::httpErrorText(int status)
{
    switch (status) {
    case 0: return QStringLiteral("网络请求失败");
    case 400: return QStringLiteral("服务器拒绝了请求（400）");
    case 401: return QStringLiteral("身份验证失败，请检查用户名和密码（401）");
    case 403: return QStringLiteral("没有权限访问该路径（403）");
    case 404: return QStringLiteral("路径或文件不存在（404）");
    case 405: return QStringLiteral("服务器不允许该操作（405）");
    case 409: return QStringLiteral("目标已存在或父目录不存在（409）");
    case 412: return QStringLiteral("文件已被他人修改，请刷新后重试（412）");
    case 423: return QStringLiteral("文件被服务器锁定（423）");
    case 507: return QStringLiteral("服务器存储空间不足（507）");
    default:
        if (status >= 500)
            return QStringLiteral("服务器内部错误（%1）").arg(status);
        return QStringLiteral("请求失败（HTTP %1）").arg(status);
    }
}

QString WebDavClient::networkErrorText(QNetworkReply *reply)
{
    if (!reply)
        return QStringLiteral("网络请求失败");
    if (reply->error() == QNetworkReply::TimeoutError
            || reply->error() == QNetworkReply::OperationCanceledError) {
        if (reply->error() == QNetworkReply::OperationCanceledError)
            return QStringLiteral("操作已取消");
        return QStringLiteral("连接超时，请检查服务器地址与网络");
    }
    if (reply->error() == QNetworkReply::SslHandshakeFailedError) {
        return QStringLiteral("TLS 证书验证失败；如为自签名服务器，请在配置中显式允许");
    }
    if (reply->error() == QNetworkReply::AuthenticationRequiredError)
        return QStringLiteral("身份验证失败，请检查用户名和密码");
    if (reply->error() == QNetworkReply::HostNotFoundError)
        return QStringLiteral("无法解析服务器主机名");
    if (reply->error() == QNetworkReply::ConnectionRefusedError)
        return QStringLiteral("服务器拒绝连接，请检查地址与端口");
    return reply->errorString();
}
