#include "system_admin_ops.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QDebug>

namespace Aetheris {
namespace SystemAdmin {
namespace {

const QString kDisabledPrefix = QStringLiteral("#AETHERIS-OFF# ");

QString readAll(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return {};
    return QString::fromUtf8(file.readAll());
}

bool writeAtomic(const QString &path, const QString &content, QString *error,
                 QFileDevice::Permissions permissions = QFileDevice::ReadOwner
                     | QFileDevice::WriteOwner | QFileDevice::ReadGroup
                     | QFileDevice::ReadOther)
{
    QDir().mkpath(QFileInfo(path).absolutePath());
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        if (error)
            *error = file.errorString();
        return false;
    }
    file.setPermissions(permissions);
    const QByteArray payload = content.toUtf8();
    if (file.write(payload) != payload.size() || !file.commit()) {
        if (error)
            *error = file.errorString();
        return false;
    }
    return true;
}

QString timestampSlug()
{
    return QDateTime::currentDateTimeUtc().toString(QStringLiteral("yyyyMMdd-HHmmss-zzz"));
}

QStringList splitLines(const QString &content)
{
    QStringList lines = content.split(QLatin1Char('\n'));
    if (!lines.isEmpty() && lines.last().isEmpty())
        lines.removeLast();
    return lines;
}

bool runPacmanConfCheck(const QString &path, QString *error)
{
    const QString program = QStandardPaths::findExecutable(QStringLiteral("pacman-conf"));
    if (program.isEmpty()) {
        if (error)
            *error = QStringLiteral("未找到 pacman-conf，无法验证配置");
        return false;
    }
    QProcess process;
    process.setProgram(program);
    process.setArguments({QStringLiteral("-c"), path, QStringLiteral("-l")});
    process.start();
    if (!process.waitForFinished(4000)) {
        process.kill();
        process.waitForFinished(500);
        if (error)
            *error = QStringLiteral("pacman-conf 验证超时");
        return false;
    }
    if (process.exitCode() != 0) {
        if (error)
            *error = QString::fromUtf8(process.readAllStandardError()).trimmed();
        return false;
    }
    return true;
}

bool validateConfigCopy(const QString &sourcePath, QString *error)
{
    // 在同一个目录写临时文件，保证 Include 的相对路径语义不变。
    const QFileInfo info(sourcePath);
    const QString tempPath = info.absolutePath() + QStringLiteral("/.aetheris-validate-")
                             + QString::number(QCoreApplication::applicationPid())
                             + QStringLiteral(".conf");
    const QString content = readAll(sourcePath);
    QString writeError;
    if (!writeAtomic(tempPath, content, &writeError, QFileDevice::ReadOwner | QFileDevice::WriteOwner)) {
        if (error)
            *error = writeError;
        return false;
    }
    QString checkError;
    const bool ok = runPacmanConfCheck(tempPath, &checkError);
    QFile::remove(tempPath);
    if (!ok && error)
        *error = checkError;
    return ok;
}

} // namespace

OpsResult OpsResult::success(const QVariantMap &data)
{
    OpsResult result;
    result.ok = true;
    result.data = data;
    return result;
}

OpsResult OpsResult::failure(const QString &code, const QString &message)
{
    OpsResult result;
    result.ok = false;
    result.code = code;
    result.message = message;
    return result;
}

QVariantMap RepositoryBlock::toMap() const
{
    return {
        {QStringLiteral("name"), name},
        {QStringLiteral("enabled"), enabled},
        {QStringLiteral("sigLevel"), sigLevel},
        {QStringLiteral("servers"), servers},
        {QStringLiteral("includes"), includes},
        {QStringLiteral("official"), official},
        {QStringLiteral("text"), text}
    };
}

SystemAdminOps::SystemAdminOps(QString stateRoot)
    : m_stateRoot(std::move(stateRoot)),
      m_pacmanConf(QStringLiteral("/etc/pacman.conf")),
      m_mirrorlist(QStringLiteral("/etc/pacman.d/mirrorlist"))
{
}

QString SystemAdminOps::backupRoot() const
{
    return m_stateRoot + QStringLiteral("/system-backups");
}

QList<RepositoryBlock> SystemAdminOps::parseRepositories(const QString &pacmanConf,
                                                         QString *error)
{
    const QString content = readAll(pacmanConf);
    if (content.isEmpty()) {
        if (error)
            *error = QStringLiteral("无法读取 %1").arg(pacmanConf);
        return {};
    }
    const QStringList lines = splitLines(content);
    QList<RepositoryBlock> blocks;
    static const QRegularExpression headerRe(QStringLiteral(R"(^\s*\[([^\]]+)\]\s*$)"));
    static const QRegularExpression disabledHeaderRe(
        QStringLiteral(R"(^#AETHERIS-OFF# \s*\[([^\]]+)\]\s*$)"));
    static const QRegularExpression includeRe(
        QStringLiteral(R"(^\s*Include\s*=\s*(\S+)\s*$)"));
    static const QRegularExpression serverRe(
        QStringLiteral(R"(^\s*Server\s*=\s*(\S+)\s*$)"));
    static const QRegularExpression sigRe(
        QStringLiteral(R"(^\s*SigLevel\s*=\s*(.+?)\s*$)"));

    int currentStart = -1;
    QString currentName;
    bool currentEnabled = true;

    auto flush = [&](int endExclusive) {
        if (currentStart < 0 || currentName.isEmpty())
            return;
        RepositoryBlock block;
        block.name = currentName;
        block.enabled = currentEnabled;
        block.startLine = currentStart;
        block.endLine = endExclusive - 1;
        QStringList textLines;
        for (int i = currentStart; i < endExclusive; ++i) {
            QString line = lines.at(i);
            if (line.startsWith(kDisabledPrefix))
                line = line.mid(kDisabledPrefix.size());
            textLines.append(line);
            const QRegularExpressionMatch includeMatch = includeRe.match(line);
            if (includeMatch.hasMatch())
                block.includes.append(includeMatch.captured(1));
            const QRegularExpressionMatch serverMatch = serverRe.match(line);
            if (serverMatch.hasMatch())
                block.servers.append(serverMatch.captured(1));
            const QRegularExpressionMatch sigMatch = sigRe.match(line);
            if (sigMatch.hasMatch())
                block.sigLevel = sigMatch.captured(1).trimmed();
        }
        block.text = textLines.join(QLatin1Char('\n'));
        block.official = (block.name == QStringLiteral("core")
                          || block.name == QStringLiteral("extra")
                          || block.name == QStringLiteral("multilib"));
        // 官方仓库通常通过 Include=/etc/pacman.d/mirrorlist 提供 Server；
        // 把实际镜像读出来，UI 不需要再推断。
        if (block.servers.isEmpty() && !block.includes.isEmpty()) {
            QString mirrorError;
            for (const QString &include : block.includes) {
                QString path = include;
                if (!path.startsWith(QLatin1Char('/')))
                    path = QFileInfo(pacmanConf).absolutePath() + QLatin1Char('/') + path;
                const QList<RepositoryBlock> mirrors = parseMirrorlist(path, &mirrorError);
                for (const RepositoryBlock &mirror : mirrors)
                    block.servers.append(mirror.servers);
            }
        }
        blocks.append(block);
        currentStart = -1;
        currentName.clear();
        currentEnabled = true;
    };

    for (int i = 0; i < lines.size(); ++i) {
        const QString &line = lines.at(i);
        QRegularExpressionMatch match = disabledHeaderRe.match(line);
        bool disabled = false;
        if (match.hasMatch()) {
            disabled = true;
        } else {
            match = headerRe.match(line);
        }
        if (match.hasMatch()) {
            flush(i);
            currentStart = i;
            currentName = match.captured(1).trimmed();
            currentEnabled = !disabled;
            // [options] 不是软件源。
            if (currentName == QStringLiteral("options")) {
                currentStart = -1;
                currentName.clear();
            }
        }
    }
    flush(lines.size());
    return blocks;
}

QList<RepositoryBlock> SystemAdminOps::parseMirrorlist(const QString &path, QString *error)
{
    const QString content = readAll(path);
    if (content.isEmpty()) {
        if (error)
            *error = QStringLiteral("无法读取 %1").arg(path);
        return {};
    }
    QList<RepositoryBlock> mirrors;
    const QStringList lines = splitLines(content);
    static const QRegularExpression serverRe(
        QStringLiteral(R"(^\s*Server\s*=\s*(\S+)\s*$)"));
    for (const QString &line : lines) {
        const QRegularExpressionMatch match = serverRe.match(line);
        if (!match.hasMatch())
            continue;
        RepositoryBlock block;
        block.name = match.captured(1);
        block.servers.append(block.name);
        block.enabled = true;
        block.text = line;
        block.startLine = block.endLine = -1;
        mirrors.append(block);
    }
    return mirrors;
}

QStringList SystemAdminOps::availableMirrors(const QString &mirrorlistPath)
{
    QStringList result;
    for (const RepositoryBlock &block : parseMirrorlist(mirrorlistPath))
        result.append(block.servers);
    return result;
}

bool SystemAdminOps::isValidPackageName(const QString &package)
{
    static const QRegularExpression re(QStringLiteral(R"(^[A-Za-z0-9@._+:-]{1,80}$)"));
    return re.match(package).hasMatch() && !package.contains(QStringLiteral(".."));
}

bool SystemAdminOps::isValidModuleName(const QString &module)
{
    static const QRegularExpression re(QStringLiteral(R"(^[A-Za-z0-9_]{1,64}$)"));
    return re.match(module).hasMatch();
}

bool SystemAdminOps::isValidMirrorUrl(const QString &url)
{
    if (url.size() > 300 || url.contains(QLatin1Char('\n')) || url.contains(QLatin1Char('\r')))
        return false;
    static const QRegularExpression re(
        QStringLiteral(R"(^https?://[A-Za-z0-9._~%+\-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~%+\-/$]*)?$)"));
    return re.match(url).hasMatch();
}

bool SystemAdminOps::isValidRepositoryName(const QString &name)
{
    static const QRegularExpression re(QStringLiteral(R"(^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$)"));
    return re.match(name).hasMatch();
}

bool SystemAdminOps::isSafeSigLevel(const QString &sigLevel)
{
    const QString lower = sigLevel.toLower();
    if (lower.contains(QStringLiteral("never")) || lower.contains(QStringLiteral("trustall"))
        || lower.contains(QStringLiteral("trustallkeys"))) {
        return false;
    }
    // 必须显式要求软件包与数据库签名；不允许 Optional 作为唯一的 Required 替代。
    return lower.contains(QStringLiteral("required"));
}

bool SystemAdminOps::isProtectedRepository(const QString &name)
{
    return name == QStringLiteral("core") || name == QStringLiteral("extra")
           || name == QStringLiteral("multilib");
}

OpsResult SystemAdminOps::backupFile(const QString &path, const QString &tag, QString *backupPath)
{
    const QFileInfo info(path);
    if (!info.exists())
        return OpsResult::failure(QStringLiteral("not_found"),
                                  QStringLiteral("文件不存在：%1").arg(path));
    QDir().mkpath(backupRoot());
    const QString name = tag + QStringLiteral("-") + timestampSlug() + QStringLiteral(".bak");
    const QString target = backupRoot() + QLatin1Char('/') + name;
    const QByteArray content = [&path]() {
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly))
            return QByteArray();
        return file.readAll();
    }();
    if (content.isEmpty() && info.size() > 0)
        return OpsResult::failure(QStringLiteral("backup_failed"),
                                  QStringLiteral("无法读取 %1").arg(path));
    QString writeError;
    if (!writeAtomic(target, QString::fromUtf8(content), &writeError,
                     QFileDevice::ReadOwner | QFileDevice::WriteOwner)) {
        return OpsResult::failure(QStringLiteral("backup_failed"), writeError);
    }
    if (backupPath)
        *backupPath = target;
    return OpsResult::success({{QStringLiteral("path"), target}});
}

OpsResult SystemAdminOps::ensureInitialBackup(const QString &path, const QString &tag)
{
    QDir().mkpath(backupRoot());
    const QString initial = backupRoot() + QStringLiteral("/initial-") + tag + QStringLiteral(".conf");
    if (QFileInfo::exists(initial))
        return OpsResult::success({{QStringLiteral("path"), initial},
                                   {QStringLiteral("created"), false}});
    const QFileInfo info(path);
    if (!info.exists())
        return OpsResult::failure(QStringLiteral("not_found"),
                                  QStringLiteral("文件不存在：%1").arg(path));
    QFile source(path);
    if (!source.open(QIODevice::ReadOnly))
        return OpsResult::failure(QStringLiteral("backup_failed"), source.errorString());
    QString writeError;
    if (!writeAtomic(initial, QString::fromUtf8(source.readAll()), &writeError,
                     QFileDevice::ReadOwner | QFileDevice::WriteOwner))
        return OpsResult::failure(QStringLiteral("backup_failed"), writeError);
    return OpsResult::success({{QStringLiteral("path"), initial},
                               {QStringLiteral("created"), true}});
}

QStringList SystemAdminOps::listBackups() const
{
    QDir dir(backupRoot());
    if (!dir.exists())
        return {};
    const QStringList entries = dir.entryList({QStringLiteral("*.bak"),
                                               QStringLiteral("initial-*.conf")},
                                              QDir::Files, QDir::Time);
    QStringList result;
    for (const QString &entry : entries)
        result.append(dir.filePath(entry));
    return result;
}

OpsResult SystemAdminOps::restoreLatest(const QString &tag)
{
    const QStringList backups = listBackups();
    for (const QString &backup : backups) {
        if (!QFileInfo(backup).fileName().contains(tag))
            continue;
        QString target = m_pacmanConf;
        if (tag.contains(QStringLiteral("mirror")))
            target = m_mirrorlist;
        QFile source(backup);
        if (!source.open(QIODevice::ReadOnly))
            return OpsResult::failure(QStringLiteral("restore_failed"), source.errorString());
        QString writeError;
        if (!writeAtomic(target, QString::fromUtf8(source.readAll()), &writeError))
            return OpsResult::failure(QStringLiteral("restore_failed"), writeError);
        return OpsResult::success({{QStringLiteral("path"), target},
                                   {QStringLiteral("backup"), backup}});
    }
    return OpsResult::failure(QStringLiteral("no_backup"),
                              QStringLiteral("没有可恢复的备份：%1").arg(tag));
}

OpsResult SystemAdminOps::validatePacmanConfig(const QString &path)
{
    QString error;
    if (!validateConfigCopy(path, &error))
        return OpsResult::failure(QStringLiteral("invalid_config"), error);
    return OpsResult::success();
}

OpsResult SystemAdminOps::setMirror(const QString &url)
{
    const QString clean = url.trimmed();
    if (!isValidMirrorUrl(clean))
        return OpsResult::failure(QStringLiteral("invalid_url"),
                                  QStringLiteral("镜像地址必须是合法的 http(s) URL"));
    const QFileInfo info(m_mirrorlist);
    if (!info.exists())
        return OpsResult::failure(QStringLiteral("not_found"),
                                  QStringLiteral("找不到 mirrorlist：%1").arg(m_mirrorlist));
    const OpsResult initial = ensureInitialBackup(m_mirrorlist, QStringLiteral("mirrorlist"));
    if (!initial.ok)
        return initial;
    const OpsResult backup = backupFile(m_mirrorlist, QStringLiteral("mirrorlist"));
    if (!backup.ok)
        return backup;
    const QString content = QStringLiteral(
        "################################################################################\n"
        "# Aetheris 受控镜像配置\n"
        "# 由 Aetheris 软件源管理器写入；原始文件已备份到系统管理服务。\n"
        "# 修改时间：%1\n"
        "################################################################################\n\n"
        "Server = %2/$repo/os/$arch\n")
        .arg(QDateTime::currentDateTimeUtc().toString(Qt::ISODate), clean);
    QString writeError;
    if (!writeAtomic(m_mirrorlist, content, &writeError))
        return OpsResult::failure(QStringLiteral("write_failed"), writeError);
    // mirrorlist 本身不是完整 pacman 配置，无法单独用 pacman-conf 验证；
    // 用实际 pacman.conf 解析失败时立即回滚。
    const OpsResult validation = validatePacmanConfig(m_pacmanConf);
    if (!validation.ok) {
        restoreLatest(QStringLiteral("mirrorlist"));
        return OpsResult::failure(QStringLiteral("invalid_config"),
                                  QStringLiteral("镜像写入后配置验证失败，已回滚：")
                                      + validation.message);
    }
    return OpsResult::success({{QStringLiteral("mirror"), clean},
                               {QStringLiteral("backup"), backup.data.value(QStringLiteral("path"))}});
}

OpsResult SystemAdminOps::restoreDefaultMirrors()
{
    const QString initial = backupRoot() + QStringLiteral("/initial-mirrorlist.conf");
    if (!QFileInfo::exists(initial))
        return restoreLatest(QStringLiteral("mirrorlist"));
    QFile source(initial);
    if (!source.open(QIODevice::ReadOnly))
        return OpsResult::failure(QStringLiteral("restore_failed"), source.errorString());
    const OpsResult backup = backupFile(m_mirrorlist, QStringLiteral("mirrorlist"));
    if (!backup.ok)
        return backup;
    QString writeError;
    if (!writeAtomic(m_mirrorlist, QString::fromUtf8(source.readAll()), &writeError))
        return OpsResult::failure(QStringLiteral("restore_failed"), writeError);
    return OpsResult::success({{QStringLiteral("restored"), initial}});
}

OpsResult SystemAdminOps::addRepository(const QString &name, const QString &url,
                                        const QString &sigLevel, bool trusted)
{
    if (!isValidRepositoryName(name))
        return OpsResult::failure(QStringLiteral("invalid_name"),
                                  QStringLiteral("仓库名称只允许字母、数字、点、下划线与短横线"));
    if (!isValidMirrorUrl(url))
        return OpsResult::failure(QStringLiteral("invalid_url"),
                                  QStringLiteral("仓库地址必须是合法的 http(s) URL"));
    if (!trusted)
        return OpsResult::failure(QStringLiteral("not_trusted"),
                                  QStringLiteral("添加第三方仓库必须显式确认信任"));
    if (!isSafeSigLevel(sigLevel))
        return OpsResult::failure(QStringLiteral("unsafe_signature"),
                                  QStringLiteral("签名级别必须包含 Required，且不得关闭签名验证"));
    QString parseError;
    const QList<RepositoryBlock> existing = parseRepositories(m_pacmanConf, &parseError);
    if (!parseError.isEmpty())
        return OpsResult::failure(QStringLiteral("invalid_config"), parseError);
    for (const RepositoryBlock &block : existing) {
        if (block.name.compare(name, Qt::CaseInsensitive) == 0)
            return OpsResult::failure(QStringLiteral("duplicate"),
                                      QStringLiteral("仓库已存在：%1").arg(name));
    }
    const OpsResult initial = ensureInitialBackup(m_pacmanConf, QStringLiteral("pacman"));
    if (!initial.ok)
        return initial;
    const OpsResult backup = backupFile(m_pacmanConf, QStringLiteral("pacman"));
    if (!backup.ok)
        return backup;
    QString content = readAll(m_pacmanConf);
    if (!content.endsWith(QLatin1Char('\n')))
        content += QLatin1Char('\n');
    content += QStringLiteral(
        "\n# Aetheris 第三方仓库（由管理员显式添加；签名验证保持开启）\n"
        "[%1]\nSigLevel = %2\nServer = %3\n")
        .arg(name, sigLevel, url);
    QString writeError;
    if (!writeAtomic(m_pacmanConf, content, &writeError))
        return OpsResult::failure(QStringLiteral("write_failed"), writeError);
    const OpsResult validation = validatePacmanConfig(m_pacmanConf);
    if (!validation.ok) {
        restoreLatest(QStringLiteral("pacman"));
        return OpsResult::failure(QStringLiteral("invalid_config"),
                                  QStringLiteral("写入后配置校验失败，已回滚：")
                                      + validation.message);
    }
    return OpsResult::success({{QStringLiteral("name"), name},
                               {QStringLiteral("backup"), backup.data.value(QStringLiteral("path"))},
                               {QStringLiteral("keyImported"), false}});
}

OpsResult SystemAdminOps::setRepositoryEnabled(const QString &name, bool enabled)
{
    if (!isValidRepositoryName(name))
        return OpsResult::failure(QStringLiteral("invalid_name"), QStringLiteral("仓库名称非法"));
    if (!enabled && isProtectedRepository(name))
        return OpsResult::failure(QStringLiteral("protected_repo"),
                                  QStringLiteral("核心仓库不允许禁用：%1").arg(name));
    const QString content = readAll(m_pacmanConf);
    if (content.isEmpty())
        return OpsResult::failure(QStringLiteral("not_found"),
                                  QStringLiteral("无法读取 pacman.conf"));
    const QStringList lines = splitLines(content);
    const QList<RepositoryBlock> blocks = parseRepositories(m_pacmanConf);
    const RepositoryBlock *target = nullptr;
    for (const RepositoryBlock &block : blocks) {
        if (block.name == name) {
            target = &block;
            break;
        }
    }
    if (!target)
        return OpsResult::failure(QStringLiteral("not_found"),
                                  QStringLiteral("仓库不存在：%1").arg(name));
    if (target->enabled == enabled)
        return OpsResult::success({{QStringLiteral("changed"), false},
                                   {QStringLiteral("enabled"), enabled}});
    const OpsResult initial = ensureInitialBackup(m_pacmanConf, QStringLiteral("pacman"));
    if (!initial.ok)
        return initial;
    const OpsResult backup = backupFile(m_pacmanConf, QStringLiteral("pacman"));
    if (!backup.ok)
        return backup;

    QStringList output;
    if (enabled) {
        // 去掉我们写入的禁用前缀，保留原始注释。
        bool inTarget = false;
        for (QString line : lines) {
            if (line.startsWith(kDisabledPrefix)) {
                const QString restored = line.mid(kDisabledPrefix.size());
                if (restored.trimmed() == QStringLiteral("[%1]").arg(name))
                    inTarget = true;
                if (inTarget)
                    line = restored;
            } else if (inTarget && line.trimmed().startsWith(QLatin1Char('['))) {
                inTarget = false;
            }
            output.append(line);
        }
    } else {
        for (int i = 0; i < lines.size(); ++i) {
            QString line = lines.at(i);
            if (i >= target->startLine && i <= target->endLine && !line.startsWith(kDisabledPrefix))
                line = kDisabledPrefix + line;
            output.append(line);
        }
    }
    QString writeError;
    if (!writeAtomic(m_pacmanConf, output.join(QLatin1Char('\n')) + QLatin1Char('\n'), &writeError))
        return OpsResult::failure(QStringLiteral("write_failed"), writeError);
    const OpsResult validation = validatePacmanConfig(m_pacmanConf);
    if (!validation.ok) {
        restoreLatest(QStringLiteral("pacman"));
        return OpsResult::failure(QStringLiteral("invalid_config"),
                                  QStringLiteral("配置校验失败，已回滚：") + validation.message);
    }
    return OpsResult::success({{QStringLiteral("changed"), true},
                               {QStringLiteral("enabled"), enabled},
                               {QStringLiteral("backup"), backup.data.value(QStringLiteral("path"))}});
}

OpsResult SystemAdminOps::removeRepository(const QString &name)
{
    if (!isValidRepositoryName(name))
        return OpsResult::failure(QStringLiteral("invalid_name"), QStringLiteral("仓库名称非法"));
    if (isProtectedRepository(name))
        return OpsResult::failure(QStringLiteral("protected_repo"),
                                  QStringLiteral("核心仓库不允许删除：%1").arg(name));
    const QStringList lines = splitLines(readAll(m_pacmanConf));
    const QList<RepositoryBlock> blocks = parseRepositories(m_pacmanConf);
    const RepositoryBlock *target = nullptr;
    for (const RepositoryBlock &block : blocks) {
        if (block.name == name) {
            target = &block;
            break;
        }
    }
    if (!target)
        return OpsResult::failure(QStringLiteral("not_found"),
                                  QStringLiteral("仓库不存在：%1").arg(name));
    const OpsResult initial = ensureInitialBackup(m_pacmanConf, QStringLiteral("pacman"));
    if (!initial.ok)
        return initial;
    const OpsResult backup = backupFile(m_pacmanConf, QStringLiteral("pacman"));
    if (!backup.ok)
        return backup;
    QStringList output;
    for (int i = 0; i < lines.size(); ++i) {
        if (i >= target->startLine && i <= target->endLine)
            continue;
        output.append(lines.at(i));
    }
    QString writeError;
    if (!writeAtomic(m_pacmanConf, output.join(QLatin1Char('\n')) + QLatin1Char('\n'), &writeError))
        return OpsResult::failure(QStringLiteral("write_failed"), writeError);
    const OpsResult validation = validatePacmanConfig(m_pacmanConf);
    if (!validation.ok) {
        restoreLatest(QStringLiteral("pacman"));
        return OpsResult::failure(QStringLiteral("invalid_config"),
                                  QStringLiteral("删除后配置校验失败，已回滚：")
                                      + validation.message);
    }
    return OpsResult::success({{QStringLiteral("removed"), name},
                               {QStringLiteral("backup"), backup.data.value(QStringLiteral("path"))}});
}

OpsResult SystemAdminOps::restorePacmanConfig()
{
    const QString initial = backupRoot() + QStringLiteral("/initial-pacman.conf");
    if (QFileInfo::exists(initial)) {
        QFile source(initial);
        if (!source.open(QIODevice::ReadOnly))
            return OpsResult::failure(QStringLiteral("restore_failed"), source.errorString());
        const OpsResult backup = backupFile(m_pacmanConf, QStringLiteral("pacman"));
        if (!backup.ok)
            return backup;
        QString writeError;
        if (!writeAtomic(m_pacmanConf, QString::fromUtf8(source.readAll()), &writeError))
            return OpsResult::failure(QStringLiteral("restore_failed"), writeError);
        const OpsResult validation = validatePacmanConfig(m_pacmanConf);
        if (!validation.ok)
            return OpsResult::failure(QStringLiteral("invalid_config"), validation.message);
        return OpsResult::success({{QStringLiteral("restored"), initial}});
    }
    return restoreLatest(QStringLiteral("pacman"));
}

QStringList SystemAdminOps::pacmanInstallArguments(const QStringList &packages)
{
    QStringList args{QStringLiteral("-S"), QStringLiteral("--needed"), QStringLiteral("--noconfirm")};
    args.append(packages);
    return args;
}

QStringList SystemAdminOps::pacmanRemoveArguments(const QStringList &packages)
{
    QStringList args{QStringLiteral("-Rns"), QStringLiteral("--noconfirm")};
    args.append(packages);
    return args;
}

QStringList SystemAdminOps::pacmanSyncArguments()
{
    return {QStringLiteral("-Sy"), QStringLiteral("--noconfirm")};
}

} // namespace SystemAdmin
} // namespace Aetheris
