#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <functional>

// =============================================================================
// Aetheris 观澜 · Loran - 包管理器适配层 (PackageManager)
// =============================================================================
// 目标发行版是 Arch Linux 系（pacman），但开发环境可能是 Debian/Ubuntu（apt）。
// 业务代码不得直接拼 apt-get；统一通过本适配层探测并生成更新/安装命令。
// =============================================================================

namespace PackageManager {

struct UpdateInfo {
    bool available = false;       // 是否找到包管理器
    QString id;                   // pacman / apt / dnf / zypper / none
    QString displayName;
    int pendingCount = 0;
    QStringList packages;
    QString error;
};

struct InstallCommand {
    bool available = false;
    QString program;
    QStringList arguments;
    bool requiresAuthentication = true;
};

QString backendId();
QString displayName();
bool available();

// 异步检查更新；callback 在 GUI 线程通过 QObject context 调用。
void checkUpdatesAsync(QObject *context, std::function<void(const UpdateInfo &)> callback);

// 返回需要管理员授权的真实安装命令；不做任何静默安装。
InstallCommand installCommand();

} // namespace PackageManager