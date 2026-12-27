#include "package_manager.h"

#include <QProcess>
#include <QProcessEnvironment>
#include <QStandardPaths>
#include <QTimer>
#include <QDebug>
#include <QRegularExpression>
#include <QSharedPointer>

namespace PackageManager {
namespace {

struct DetectedBackend {
    QString id;
    QString display;
    QString program;
};

DetectedBackend detect()
{
    struct Candidate { const char *id; const char *display; const char *program; };
    static const Candidate candidates[] = {
        { "pacman", "Arch Linux pacman", "pacman" },
        { "apt", "Debian/Ubuntu APT", "apt-get" },
        { "dnf", "Fedora DNF", "dnf" },
        { "zypper", "openSUSE Zypper", "zypper" }
    };
    for (const auto &candidate : candidates) {
        const QString path = QStandardPaths::findExecutable(QString::fromLatin1(candidate.program));
        if (!path.isEmpty())
            return { QString::fromLatin1(candidate.id), QString::fromLatin1(candidate.display), path };
    }
    return { QStringLiteral("none"), QStringLiteral("未检测到受支持的包管理器"), QString() };
}

const DetectedBackend &backend()
{
    static const DetectedBackend value = detect();
    return value;
}

void runAsync(QObject *context, const QString &program, const QStringList &arguments,
              int timeoutMs, std::function<void(int, QString, QString)> callback)
{
    auto *proc = new QProcess(context);
    proc->setProgram(program);
    proc->setArguments(arguments);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C.UTF-8"));
    env.insert(QStringLiteral("LANG"), QStringLiteral("C.UTF-8"));
    proc->setProcessEnvironment(env);
    auto handled = QSharedPointer<bool>::create(false);
    auto finish = [proc, callback, handled](int code, const QString &out, const QString &err) {
        if (*handled) return;
        *handled = true;
        proc->deleteLater();
        if (callback) callback(code, out, err);
    };
    QObject::connect(proc, &QProcess::errorOccurred, context,
                     [proc, finish](QProcess::ProcessError) {
        finish(-1, QString(), proc->errorString());
    });
    QObject::connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                     context, [proc, finish](int code, QProcess::ExitStatus) {
        finish(code, QString::fromUtf8(proc->readAllStandardOutput()),
               QString::fromUtf8(proc->readAllStandardError()));
    });
    proc->start();
    if (timeoutMs > 0) {
        QTimer::singleShot(timeoutMs, proc, [proc, finish, program]() {
            if (proc->state() != QProcess::NotRunning) {
                proc->kill();
                finish(-1, QString(), program + QStringLiteral(": timeout"));
            }
        });
    }
}

} // namespace

QString backendId()
{
    return backend().id;
}

QString displayName()
{
    return backend().display;
}

bool available()
{
    return backend().id != QStringLiteral("none");
}

void checkUpdatesAsync(QObject *context, std::function<void(const UpdateInfo &)> callback)
{
    UpdateInfo info;
    info.id = backend().id;
    info.displayName = backend().display;
    if (!available()) {
        info.error = QStringLiteral("未检测到 pacman / apt-get / dnf / zypper");
        if (callback) callback(info);
        return;
    }

    const QString program = backend().program;
    QStringList arguments;
    if (backend().id == QStringLiteral("pacman")) {
        arguments = { QStringLiteral("-Qu") };
    } else if (backend().id == QStringLiteral("apt")) {
        arguments = { QStringLiteral("-s"), QStringLiteral("-q"), QStringLiteral("upgrade") };
    } else if (backend().id == QStringLiteral("dnf")) {
        arguments = { QStringLiteral("-q"), QStringLiteral("check-update") };
    } else if (backend().id == QStringLiteral("zypper")) {
        arguments = { QStringLiteral("-q"), QStringLiteral("list-updates") };
    }

    runAsync(context, program, arguments, 30000,
             [info, callback](int code, const QString &out, const QString &err) mutable {
        info.available = true;
        const QStringList lines = out.split(QLatin1Char('\n'), Qt::SkipEmptyParts);

        if (info.id == QStringLiteral("pacman")) {
            // pacman -Qu 无更新时可能返回 1；只有 stderr 才视为错误。
            if (code != 0 && !err.trimmed().isEmpty()) {
                info.error = err.trimmed();
            } else {
                for (const QString &line : lines) {
                    const QString trimmed = line.trimmed();
                    if (trimmed.isEmpty() || trimmed.startsWith(QStringLiteral("error:")))
                        continue;
                    ++info.pendingCount;
                    if (info.packages.size() < 12)
                        info.packages.append(trimmed.split(QLatin1Char(' ')).first());
                }
            }
        } else if (info.id == QStringLiteral("apt")) {
            if (code != 0) {
                info.error = err.trimmed();
            } else {
                for (const QString &line : lines) {
                    if (!line.startsWith(QStringLiteral("Inst "))) continue;
                    ++info.pendingCount;
                    const QStringList parts = line.split(QLatin1Char(' '), Qt::SkipEmptyParts);
                    if (parts.size() >= 2 && info.packages.size() < 12)
                        info.packages.append(parts.at(1));
                }
            }
        } else if (info.id == QStringLiteral("dnf")) {
            // dnf check-update: 100 表示有更新，0 表示无更新。
            if (code != 0 && code != 100) {
                info.error = err.trimmed();
            } else {
                for (const QString &line : lines) {
                    const QString trimmed = line.trimmed();
                    if (trimmed.isEmpty() || trimmed.startsWith(QStringLiteral("Last metadata"))
                            || trimmed.startsWith(QStringLiteral("Obsoleting")))
                        continue;
                    const QStringList parts = trimmed.split(QRegularExpression(QStringLiteral("\\s+")),
                                                            Qt::SkipEmptyParts);
                    if (parts.size() < 3) continue;
                    ++info.pendingCount;
                    if (info.packages.size() < 12)
                        info.packages.append(parts.first());
                }
            }
        } else if (info.id == QStringLiteral("zypper")) {
            if (code != 0) {
                info.error = err.trimmed();
            } else {
                for (const QString &line : lines) {
                    if (!line.contains(QLatin1Char('|'))) continue;
                    const QStringList parts = line.split(QLatin1Char('|'));
                    if (parts.size() < 3) continue;
                    const QString name = parts.at(2).trimmed();
                    if (name.isEmpty() || name == QStringLiteral("Name")) continue;
                    ++info.pendingCount;
                    if (info.packages.size() < 12)
                        info.packages.append(name);
                }
            }
        }

        if (!info.error.isEmpty())
            qWarning() << "[PackageManager] 更新检查失败:" << info.id << info.error;
        if (callback) callback(info);
    });
}

InstallCommand installCommand()
{
    InstallCommand command;
    if (!available())
        return command;
    const QString pkexec = QStandardPaths::findExecutable(QStringLiteral("pkexec"));
    if (pkexec.isEmpty()) {
        command.available = false;
        command.requiresAuthentication = true;
        return command;
    }

    command.available = true;
    command.program = pkexec;
    command.requiresAuthentication = true;
    if (backend().id == QStringLiteral("pacman")) {
        command.arguments = { backend().program, QStringLiteral("-Syu"), QStringLiteral("--noconfirm") };
    } else if (backend().id == QStringLiteral("apt")) {
        command.arguments = { QStringLiteral("env"), QStringLiteral("DEBIAN_FRONTEND=noninteractive"),
                              backend().program, QStringLiteral("-y"), QStringLiteral("upgrade") };
    } else if (backend().id == QStringLiteral("dnf")) {
        command.arguments = { backend().program, QStringLiteral("-y"), QStringLiteral("upgrade") };
    } else if (backend().id == QStringLiteral("zypper")) {
        command.arguments = { backend().program, QStringLiteral("--non-interactive"),
                              QStringLiteral("update") };
    }
    return command;
}

} // namespace PackageManager