#include <QCoreApplication>
#include <QFileInfo>
#include <QDebug>
#include "../src/system/package_manager.h"

// Phase 2: 包管理器适配层单元测试（不执行安装，只验证探测/命令构造）。
int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    int failures = 0;
    auto check = [&](bool ok, const char *what) {
        if (ok) qInfo("PASS: %s", what);
        else { qCritical("FAIL: %s", what); ++failures; }
    };

    const QString id = PackageManager::backendId();
    qInfo() << "[PKG] backend=" << id << "display=" << PackageManager::displayName();
    check(!id.isEmpty(), "backend id is not empty");
    check(PackageManager::available() || id == "none", "availability consistent with backend");

    const PackageManager::InstallCommand cmd = PackageManager::installCommand();
    if (PackageManager::available() && cmd.available) {
        check(QFileInfo(cmd.program).fileName() == "pkexec", "install uses pkexec, not direct root");
        check(!cmd.arguments.isEmpty(), "install command has arguments");
        bool hasApt = false, hasPacman = false, hasDnf = false, hasZypper = false;
        for (const QString &arg : cmd.arguments) {
            const QString base = QFileInfo(arg).fileName();
            if (base == "apt-get") hasApt = true;
            if (base == "pacman") hasPacman = true;
            if (base == "dnf") hasDnf = true;
            if (base == "zypper") hasZypper = true;
        }
        if (id == "apt") check(hasApt, "apt command uses apt-get");
        if (id == "pacman") check(hasPacman && cmd.arguments.contains("-Syu"), "pacman command uses -Syu");
        if (id == "dnf") check(hasDnf, "dnf command uses dnf");
        if (id == "zypper") check(hasZypper, "zypper command uses zypper");
    } else {
        qInfo() << "[PKG] install unavailable (pkexec or package manager missing)";
    }

    qInfo() << (failures == 0 ? "test_package_manager: ALL PASS" : "test_package_manager: FAILED");
    return failures == 0 ? 0 : 1;
}