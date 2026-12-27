#pragma once

#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

// =============================================================================
// Aetheris 观澜 · Loran - 系统管理受控操作 (SystemAdminOps)
// =============================================================================
// 仅供特权系统管理服务调用。所有路径都可以注入（用于单元测试），
// 所有写操作都先备份，再以原子方式落盘，并用 pacman-conf 重新解析验证。
// =============================================================================

namespace Aetheris {
namespace SystemAdmin {

struct OpsResult {
    bool ok = false;
    QString code;
    QString message;
    QVariantMap data;

    static OpsResult success(const QVariantMap &data = {});
    static OpsResult failure(const QString &code, const QString &message);
};

struct RepositoryBlock {
    QString name;
    bool enabled = true;
    QString sigLevel;
    QStringList servers;
    QStringList includes;
    int startLine = -1;
    int endLine = -1;
    QString text;
    bool official = false;

    QVariantMap toMap() const;
};

class SystemAdminOps
{
public:
    explicit SystemAdminOps(QString stateRoot = QStringLiteral("/var/lib/aetheris"));

    // 路径可在测试中替换。
    QString pacmanConfPath() const { return m_pacmanConf; }
    void setPacmanConfPath(const QString &path) { m_pacmanConf = path; }
    QString mirrorlistPath() const { return m_mirrorlist; }
    void setMirrorlistPath(const QString &path) { m_mirrorlist = path; }
    QString stateRoot() const { return m_stateRoot; }
    void setStateRoot(const QString &path) { m_stateRoot = path; }
    QString backupRoot() const;

    // 只读解析：供 Shell 展示，也可由测试验证。
    static QList<RepositoryBlock> parseRepositories(const QString &pacmanConf,
                                                    QString *error = nullptr);
    static QList<RepositoryBlock> parseMirrorlist(const QString &path,
                                                  QString *error = nullptr);
    static QStringList availableMirrors(const QString &mirrorlistPath);

    // 参数校验（daemon 必须在执行前再次调用，不能信任 QML）。
    static bool isValidPackageName(const QString &package);
    static bool isValidModuleName(const QString &module);
    static bool isValidMirrorUrl(const QString &url);
    static bool isValidRepositoryName(const QString &name);
    static bool isSafeSigLevel(const QString &sigLevel);
    static bool isProtectedRepository(const QString &name);

    // 备份与恢复。
    OpsResult backupFile(const QString &path, const QString &tag, QString *backupPath = nullptr);
    OpsResult ensureInitialBackup(const QString &path, const QString &tag);
    OpsResult restoreLatest(const QString &tag);
    QStringList listBackups() const;

    // 软件源变更（全部会先备份，再验证，失败回滚）。
    OpsResult setMirror(const QString &url);
    OpsResult restoreDefaultMirrors();
    OpsResult addRepository(const QString &name, const QString &url,
                            const QString &sigLevel, bool trusted);
    OpsResult setRepositoryEnabled(const QString &name, bool enabled);
    OpsResult removeRepository(const QString &name);
    OpsResult restorePacmanConfig();
    OpsResult validatePacmanConfig(const QString &path);

    // 命令构造：实际执行由特权系统管理服务的异步任务负责。
    static QStringList pacmanInstallArguments(const QStringList &packages);
    static QStringList pacmanRemoveArguments(const QStringList &packages);
    static QStringList pacmanSyncArguments();

private:
    QString m_stateRoot;
    QString m_pacmanConf;
    QString m_mirrorlist;
};

} // namespace SystemAdmin
} // namespace Aetheris
