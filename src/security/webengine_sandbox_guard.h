#pragma once

#include <QList>
#include <QString>
#include <QStringList>

// =============================================================================
// Aetheris 观澜 · Loran - QtWebEngine Sandbox 安全策略（D-01）
// =============================================================================
// 本模块只做两件事：
//   1. 在 QtWebEngineQuick::initialize() 之前检查环境变量，拒绝任何
//      试图关闭 Chromium sandbox 的配置；不修改、不清除环境变量。
//   2. 用子进程实测非特权 user namespace，失败即 fail-closed。
// 产品不提供无沙箱降级、自动 unset、setuid 回退或 --no-sandbox 绕过。
// =============================================================================

namespace AetherisSecurity {

struct SandboxViolation {
    enum class Kind {
        // QTWEBENGINE_DISABLE_SANDBOX 已设置。QtWebEngine 只判断“是否存在”，
        // 不解析值，因此即使值为 "0" 或空字符串也会关闭 sandbox。
        DisableSandboxVariable,
        // QTWEBENGINE_CHROMIUM_FLAGS 中包含 --no-sandbox / --no-sandbox=<value>。
        ChromiumFlagsNoSandbox,
    };

    Kind kind = Kind::DisableSandboxVariable;
    QString detail;
};

struct SandboxEnvironmentCheck {
    QList<SandboxViolation> violations;

    bool ok() const { return violations.isEmpty(); }
};

// 读取当前进程环境并返回所有关闭 sandbox 的配置；只读，不修改环境。
SandboxEnvironmentCheck checkSandboxEnvironment();

// 按 QtWebEngine 的 QTWEBENGINE_CHROMIUM_FLAGS 语义切分参数：
// 双引号内保留空格；引号外 ASCII 空白作为参数边界（Qt 只处理空格，
// 这里额外处理 TAB/换行，避免畸形空白绕过）。
QStringList splitChromiumFlagString(const QString &flags);

// 判断参数列表中是否包含关闭 Chromium sandbox 的开关。
// 精确匹配 --no-sandbox 和 --no-sandbox=<value>；不匹配 --no-sandboxed、
// --enable-features=NoSandbox 等普通参数。
bool containsNoSandboxSwitch(const QStringList &arguments);

struct UserNamespaceProbeResult {
    bool available = false;
    QString error;
};

// 在 QtWebEngine 初始化前 fork 子进程执行 unshare(CLONE_NEWUSER)。
// - fork/waitpid 失败：fail-closed，返回明确错误；
// - waitpid 对 EINTR 重试；
// - 默认 2 秒超时，超时 SIGKILL 并回收子进程；
// - 区分正常退出、异常退出（errno）与信号终止。
UserNamespaceProbeResult probeUserNamespace(int timeoutMs = 2000);

} // namespace AetherisSecurity
