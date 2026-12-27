#pragma once

#include <QString>
#include <QStringList>
#include <QDateTime>
#include <QUrl>
#include <QVariantMap>

// =============================================================================
// Aetheris 观澜 · Loran - WebDAV 基础类型与路径规则
// =============================================================================
// 该模块只包含纯函数与数据结构，便于单元测试，不依赖 GUI / 网络状态。
// =============================================================================

namespace WebDav {

struct Server {
    QString id;
    QString name;
    QString url;            // 规范化后的 http(s) 基地址，不带尾部斜杠
    QString username;
    QString password;       // 仅内存中使用；落盘由 WebDavStore 加密
    bool allowSelfSigned = false;

    bool isValid() const { return !url.isEmpty() && (url.startsWith("http://") || url.startsWith("https://")); }
    QVariantMap toMap(bool includePassword = false) const;
};

struct Entry {
    QString name;
    QString path;           // 以 / 开头，相对于服务器基地址
    QString contentType;
    bool isDir = false;
    qint64 size = 0;
    QDateTime modified;

    QVariantMap toMap() const;
};

// 规范化用户输入的服务器地址：
//   - 去空白与尾部斜杠；
//   - 无协议时补 http://；
//   - 仅接受 http/https；
//   - 丢弃 query/fragment，保留基础路径。
QString normalizeServerUrl(const QString &input, bool *ok = nullptr, QString *error = nullptr);

// 将服务器基路径与相对路径拼接为请求 URL。path 必须以 / 开头或为 "/"。
QUrl buildUrl(const QString &baseUrl, const QString &path);

// 将 WebDAV href 转换为相对于服务器基地址的路径。
QString hrefToPath(const QString &baseUrl, const QString &href);

// 校验远程路径（禁止 ..、空段、反斜杠）。
bool isValidRemotePath(const QString &path, QString *error = nullptr);

// 校验单个文件/目录名（用于新建目录）。
bool isValidName(const QString &name, QString *error = nullptr);

// URL 路径的最后一段（已解码）；根路径返回 "/"。
QString pathBaseName(const QString &path);

} // namespace WebDav
