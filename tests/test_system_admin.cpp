#include "src/system/hardware_inventory.h"
#include "src/system/system_admin_ops.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QTextStream>
#include <QDebug>

using namespace Aetheris::SystemAdmin;

static int g_failures = 0;

#define CHECK(condition, message)                                                    \
    do {                                                                             \
        if (!(condition)) {                                                          \
            ++g_failures;                                                            \
            QTextStream(stderr) << "FAIL: " << message << " (" << #condition << ")\n"; \
        } else {                                                                     \
            QTextStream(stdout) << "PASS: " << message << "\n";                      \
        }                                                                            \
    } while (0)

static bool writeFile(const QString &path, const QString &content)
{
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate | QIODevice::Text))
        return false;
    file.write(content.toUtf8());
    return true;
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    // ---------------------------------------------------------------------
    // 1. 参数校验：任何 Shell 输入都必须在服务端被拒绝或接受。
    // ---------------------------------------------------------------------
    CHECK(SystemAdminOps::isValidPackageName(QStringLiteral("mesa")), "合法包名 mesa");
    CHECK(!SystemAdminOps::isValidPackageName(QStringLiteral("mesa; rm -rf /")),
          "拒绝命令注入包名");
    CHECK(!SystemAdminOps::isValidPackageName(QStringLiteral("../mesa")), "拒绝路径穿越包名");
    CHECK(SystemAdminOps::isValidModuleName(QStringLiteral("i915")), "合法模块名");
    CHECK(!SystemAdminOps::isValidModuleName(QStringLiteral("i915;reboot")), "拒绝注入模块名");
    CHECK(SystemAdminOps::isValidMirrorUrl(QStringLiteral("https://mirror.example.com/archlinux")),
          "合法镜像 URL");
    CHECK(!SystemAdminOps::isValidMirrorUrl(QStringLiteral("file:///etc/passwd")), "拒绝非 http(s) URL");
    CHECK(!SystemAdminOps::isValidMirrorUrl(QStringLiteral("https://x/$(reboot)")), "拒绝命令替换 URL");
    CHECK(!SystemAdminOps::isValidMirrorUrl(QStringLiteral("https://x/a b")), "拒绝空白 URL");
    CHECK(SystemAdminOps::isValidRepositoryName(QStringLiteral("chaotic-aur")), "合法仓库名");
    CHECK(!SystemAdminOps::isValidRepositoryName(QStringLiteral("bad name]")), "拒绝非法仓库名");
    CHECK(SystemAdminOps::isSafeSigLevel(QStringLiteral("Required DatabaseRequired")),
          "接受强制签名级别");
    CHECK(!SystemAdminOps::isSafeSigLevel(QStringLiteral("Never")), "拒绝关闭签名验证");
    CHECK(!SystemAdminOps::isSafeSigLevel(QStringLiteral("Optional TrustAll")), "拒绝 TrustAll");
    CHECK(SystemAdminOps::isProtectedRepository(QStringLiteral("core")), "core 受保护");
    CHECK(!SystemAdminOps::isProtectedRepository(QStringLiteral("chaotic-aur")), "第三方仓库不自动保护");

    CHECK(isAllowedDriverPackage(QStringLiteral("mesa")), "mesa 在驱动白名单");
    CHECK(!isAllowedDriverPackage(QStringLiteral("bash")), "bash 不在驱动白名单");
    CHECK(isProtectedModule(QStringLiteral("nvme")), "nvme 为关键模块");
    CHECK(!isProtectedModule(QStringLiteral("vboxguest")), "vboxguest 可管理");

    // ---------------------------------------------------------------------
    // 2. 配置解析：真实 pacman.conf 结构（含 Include mirrorlist）。
    // ---------------------------------------------------------------------
    QTemporaryDir temp;
    CHECK(temp.isValid(), "临时目录可用");
    const QString root = temp.path();
    const QString pacmanConf = root + QStringLiteral("/pacman.conf");
    const QString mirrorlist = root + QStringLiteral("/mirrorlist");
    CHECK(writeFile(mirrorlist,
                    "# mirror list\n"
                    "Server = https://mirror.one/$repo/os/$arch\n"
                    "Server = https://mirror.two/$repo/os/$arch\n"),
          "写入测试 mirrorlist");
    CHECK(writeFile(pacmanConf,
                    "[options]\n"
                    "Architecture = auto\n"
                    "SigLevel = Required DatabaseOptional\n"
                    "\n"
                    "[core]\n"
                    "Include = " + mirrorlist + "\n"
                    "\n"
                    "[extra]\n"
                    "Include = " + mirrorlist + "\n"
                    "\n"
                    "[chaotic-aur]\n"
                    "SigLevel = Required DatabaseRequired\n"
                    "Server = https://cdn.example.com/chaotic-aur\n"),
          "写入测试 pacman.conf");

    QString error;
    QList<RepositoryBlock> blocks = SystemAdminOps::parseRepositories(pacmanConf, &error);
    CHECK(error.isEmpty(), "解析 pacman.conf 无错误");
    CHECK(blocks.size() == 3, "识别 3 个仓库（不含 options）");
    bool coreFound = false;
    bool chaoticFound = false;
    for (const RepositoryBlock &block : blocks) {
        if (block.name == QStringLiteral("core")) {
            coreFound = true;
            CHECK(block.official, "core 标记为官方仓库");
            CHECK(block.servers.size() == 2, "core 从 mirrorlist 读到 2 个镜像");
            CHECK(block.servers.first().contains(QStringLiteral("mirror.one")),
                  "core 镜像顺序保持");
        }
        if (block.name == QStringLiteral("chaotic-aur")) {
            chaoticFound = true;
            CHECK(!block.official, "第三方仓库不标记为官方");
            CHECK(block.sigLevel == QStringLiteral("Required DatabaseRequired"),
                  "读取第三方 SigLevel");
        }
    }
    CHECK(coreFound && chaoticFound, "core 与第三方仓库均识别");
    CHECK(SystemAdminOps::availableMirrors(mirrorlist).size() == 2, "读取 2 个镜像");

    // ---------------------------------------------------------------------
    // 3. 写操作：备份、持久化、禁用/启用、恢复。
    // ---------------------------------------------------------------------
    SystemAdminOps ops(root + QStringLiteral("/state"));
    ops.setPacmanConfPath(pacmanConf);
    ops.setMirrorlistPath(mirrorlist);
    const OpsResult initial = ops.ensureInitialBackup(pacmanConf, QStringLiteral("pacman"));
    CHECK(initial.ok, "建立 pacman.conf 初始备份");

    const OpsResult added = ops.addRepository(
        QStringLiteral("test-repo"), QStringLiteral("https://repo.example.com/$arch"),
        QStringLiteral("Required DatabaseRequired"), true);
    CHECK(added.ok, "添加可信第三方仓库");
    CHECK(QFileInfo(ops.backupRoot()).isDir(), "备份目录存在");
    QList<RepositoryBlock> afterAdd = SystemAdminOps::parseRepositories(pacmanConf, &error);
    CHECK(afterAdd.size() == 4, "添加后仓库数量为 4");
    const OpsResult duplicate = ops.addRepository(
        QStringLiteral("test-repo"), QStringLiteral("https://repo.example.com/$arch"),
        QStringLiteral("Required DatabaseRequired"), true);
    CHECK(!duplicate.ok && duplicate.code == QStringLiteral("duplicate"), "拒绝重复仓库");
    const OpsResult badSig = ops.addRepository(
        QStringLiteral("bad-sig"), QStringLiteral("https://repo.example.com/$arch"),
        QStringLiteral("Never"), true);
    CHECK(!badSig.ok && badSig.code == QStringLiteral("unsafe_signature"), "拒绝关闭签名的仓库");
    const OpsResult untrusted = ops.addRepository(
        QStringLiteral("untrusted"), QStringLiteral("https://repo.example.com/$arch"),
        QStringLiteral("Required"), false);
    CHECK(!untrusted.ok && untrusted.code == QStringLiteral("not_trusted"), "未授权信任时拒绝添加");

    const OpsResult disabled = ops.setRepositoryEnabled(QStringLiteral("test-repo"), false);
    CHECK(disabled.ok, "禁用第三方仓库");
    QList<RepositoryBlock> afterDisable = SystemAdminOps::parseRepositories(pacmanConf, &error);
    bool testRepoDisabled = false;
    for (const RepositoryBlock &block : afterDisable) {
        if (block.name == QStringLiteral("test-repo") && !block.enabled)
            testRepoDisabled = true;
    }
    CHECK(testRepoDisabled, "禁用状态可被重新解析");

    const OpsResult enabled = ops.setRepositoryEnabled(QStringLiteral("test-repo"), true);
    CHECK(enabled.ok, "重新启用第三方仓库");
    QList<RepositoryBlock> afterEnable = SystemAdminOps::parseRepositories(pacmanConf, &error);
    bool testRepoEnabled = false;
    for (const RepositoryBlock &block : afterEnable) {
        if (block.name == QStringLiteral("test-repo") && block.enabled)
            testRepoEnabled = true;
    }
    CHECK(testRepoEnabled, "启用后恢复原状");
    const OpsResult protectedCore = ops.setRepositoryEnabled(QStringLiteral("core"), false);
    CHECK(!protectedCore.ok && protectedCore.code == QStringLiteral("protected_repo"),
          "禁止禁用 core");

    const OpsResult removed = ops.removeRepository(QStringLiteral("test-repo"));
    CHECK(removed.ok, "删除第三方仓库");
    QList<RepositoryBlock> afterRemove = SystemAdminOps::parseRepositories(pacmanConf, &error);
    CHECK(afterRemove.size() == 3, "删除后仓库数量回到 3");

    const OpsResult restored = ops.restorePacmanConfig();
    CHECK(restored.ok, "从初始备份恢复 pacman.conf");
    QList<RepositoryBlock> afterRestore = SystemAdminOps::parseRepositories(pacmanConf, &error);
    CHECK(afterRestore.size() == 3, "恢复后配置结构正确");

    // ---------------------------------------------------------------------
    // 4. 镜像写入与恢复。
    // ---------------------------------------------------------------------
    const OpsResult mirrorSet = ops.setMirror(QStringLiteral("https://mirror.new/archlinux"));
    CHECK(mirrorSet.ok, "写入新镜像");
    const QString written = [&mirrorlist]() {
        QFile file(mirrorlist);
        return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()) : QString();
    }();
    CHECK(written.contains(QStringLiteral("mirror.new")), "mirrorlist 包含新镜像");
    CHECK(written.contains(QStringLiteral("$repo/os/$arch")), "mirrorlist 保留 pacman 变量");
    const OpsResult mirrorRestored = ops.restoreDefaultMirrors();
    CHECK(mirrorRestored.ok, "恢复默认镜像");
    const QString restoredMirror = [&mirrorlist]() {
        QFile file(mirrorlist);
        return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()) : QString();
    }();
    CHECK(restoredMirror.contains(QStringLiteral("mirror.one")), "恢复后包含原始镜像");

    CHECK(!ops.listBackups().isEmpty(), "备份列表非空");

    // ---------------------------------------------------------------------
    // 5. 真实硬件检测不会崩溃，且不伪造设备。
    // ---------------------------------------------------------------------
    const InventorySnapshot inventory = collectInventory();
    CHECK(!inventory.kernel.isEmpty(), "读取内核版本");
    CHECK(!inventory.devices.isEmpty(), "至少识别 CPU");
    bool hasCpu = false;
    for (const HardwareDevice &device : inventory.devices) {
        if (device.type == QStringLiteral("cpu"))
            hasCpu = true;
        CHECK(!device.name.isEmpty(), "设备名称非空: " + device.id.toUtf8());
        CHECK(!device.statusLabel.isEmpty(), "设备状态标签非空: " + device.id.toUtf8());
    }
    CHECK(hasCpu, "包含 CPU 条目");

    if (g_failures == 0) {
        QTextStream(stdout) << "\nALL SYSTEM ADMIN TESTS PASSED\n";
        return 0;
    }
    QTextStream(stderr) << "\nSYSTEM ADMIN TEST FAILURES: " << g_failures << "\n";
    return 1;
}
