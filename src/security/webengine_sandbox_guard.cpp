#include "src/security/webengine_sandbox_guard.h"

#include <QtGlobal>

#include <cerrno>
#include <chrono>
#include <cstring>
#include <ctime>

#include <signal.h>
#include <sched.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef CLONE_NEWUSER
#define CLONE_NEWUSER 0x10000000
#endif

namespace AetherisSecurity {
namespace {

constexpr int kPollIntervalMs = 10;
// 超时后等待 SIGKILL 生效并回收子进程的宽限时间；有界，避免 cleanup 自身挂死。
constexpr int kReapGraceMs = 1000;

QString errnoText(int error)
{
    return QStringLiteral("errno=%1: %2")
        .arg(error)
        .arg(QString::fromLocal8Bit(std::strerror(error)));
}

QString signalText(int signalNumber)
{
    const char *description = ::strsignal(signalNumber);
    if (!description || !*description)
        return QStringLiteral("unknown signal");
    return QString::fromLocal8Bit(description);
}

bool isAsciiWhitespace(QChar ch)
{
    switch (ch.unicode()) {
    case ' ':
    case '\t':
    case '\n':
    case '\r':
    case '\v':
    case '\f':
        return true;
    default:
        return false;
    }
}

bool sleepMilliseconds(int milliseconds)
{
    timespec remaining{};
    remaining.tv_sec = milliseconds / 1000;
    remaining.tv_nsec = static_cast<long>(milliseconds % 1000) * 1000L * 1000L;
    while (::nanosleep(&remaining, &remaining) != 0) {
        if (errno != EINTR)
            return false;
    }
    return true;
}

enum class WaitState {
    Exited,
    TimedOut,
    Failed,
};

// 有界等待：WNOHANG + 短睡眠，waitpid 的 EINTR 必须重试而不是当成失败。
WaitState waitForProbeChild(pid_t pid, int *status, QString *error, int timeoutMs)
{
    const auto deadline = std::chrono::steady_clock::now()
        + std::chrono::milliseconds(timeoutMs);

    for (;;) {
        int childStatus = 0;
        const pid_t rc = ::waitpid(pid, &childStatus, WNOHANG);
        if (rc == pid) {
            *status = childStatus;
            return WaitState::Exited;
        }
        if (rc < 0) {
            if (errno == EINTR)
                continue;
            *error = QStringLiteral("waitpid failed for sandbox probe child (pid=%1, %2)")
                         .arg(pid)
                         .arg(errnoText(errno));
            return WaitState::Failed;
        }

        if (std::chrono::steady_clock::now() >= deadline)
            return WaitState::TimedOut;

        if (!sleepMilliseconds(kPollIntervalMs))
            return WaitState::TimedOut;
    }
}

// 超时/等待失败后的兜底：SIGKILL 子进程，并在有界宽限内回收。
// 返回 true 表示已确认子进程退出（不会留下 zombie）。
bool killAndReapProbeChild(pid_t pid, int *status, QString *detail)
{
    if (::kill(pid, SIGKILL) == 0) {
        if (detail)
            detail->append(QStringLiteral("; probe child was sent SIGKILL"));
    } else if (errno != ESRCH) {
        if (detail) {
            detail->append(QStringLiteral("; kill(SIGKILL) failed for probe child (pid=%1, %2)")
                               .arg(pid)
                               .arg(errnoText(errno)));
        }
    }

    const auto deadline = std::chrono::steady_clock::now()
        + std::chrono::milliseconds(kReapGraceMs);

    for (;;) {
        int childStatus = 0;
        const pid_t rc = ::waitpid(pid, &childStatus, WNOHANG);
        if (rc == pid) {
            *status = childStatus;
            if (detail)
                detail->append(QStringLiteral("; probe child was reaped"));
            return true;
        }
        if (rc < 0) {
            if (errno == EINTR)
                continue;
            if (errno == ECHILD) {
                // 没有可回收的子进程，等价于已经不存在，不会留下 zombie。
                *status = 0;
                if (detail)
                    detail->append(QStringLiteral("; probe child no longer exists"));
                return true;
            }
            if (detail) {
                detail->append(QStringLiteral("; reap failed for probe child (pid=%1, %2)")
                                   .arg(pid)
                                   .arg(errnoText(errno)));
            }
            return false;
        }

        if (std::chrono::steady_clock::now() >= deadline) {
            if (detail) {
                detail->append(QStringLiteral("; probe child (pid=%1) was still not reaped "
                                              "after %2 ms")
                                   .arg(pid)
                                   .arg(kReapGraceMs));
            }
            return false;
        }

        if (!sleepMilliseconds(kPollIntervalMs))
            break;
    }

    if (detail) {
        detail->append(QStringLiteral("; probe child (pid=%1) was still not reaped "
                                      "after %2 ms")
                           .arg(pid)
                           .arg(kReapGraceMs));
    }
    return false;
}

} // namespace

SandboxEnvironmentCheck checkSandboxEnvironment()
{
    SandboxEnvironmentCheck result;

    // QtWebEngine 源码只判断变量是否存在（qEnvironmentVariableIsSet），
    // 不解析值；因此 "0"、空字符串同样会关闭 sandbox，必须在启动前拒绝。
    if (qEnvironmentVariableIsSet("QTWEBENGINE_DISABLE_SANDBOX")) {
        SandboxViolation violation;
        violation.kind = SandboxViolation::Kind::DisableSandboxVariable;
        violation.detail = QStringLiteral(
            "QTWEBENGINE_DISABLE_SANDBOX is set (value=\"%1\"); QtWebEngine "
            "disables the sandbox whenever this variable is present, regardless "
            "of its value.")
            .arg(qEnvironmentVariable("QTWEBENGINE_DISABLE_SANDBOX"));
        result.violations.append(violation);
    }

    if (qEnvironmentVariableIsSet("QTWEBENGINE_CHROMIUM_FLAGS")) {
        const QString flags = qEnvironmentVariable("QTWEBENGINE_CHROMIUM_FLAGS");
        if (containsNoSandboxSwitch(splitChromiumFlagString(flags))) {
            SandboxViolation violation;
            violation.kind = SandboxViolation::Kind::ChromiumFlagsNoSandbox;
            violation.detail = QStringLiteral(
                "QTWEBENGINE_CHROMIUM_FLAGS contains the --no-sandbox switch: \"%1\".")
                .arg(flags);
            result.violations.append(violation);
        }
    }

    return result;
}

QStringList splitChromiumFlagString(const QString &flags)
{
    QStringList arguments;
    QString current;
    bool inQuotes = false;
    bool tokenStarted = false;

    for (const QChar ch : flags) {
        if (ch == QLatin1Char('"')) {
            // QtWebEngine 的解析器把双引号当作分组边界，引号本身不进入参数。
            inQuotes = !inQuotes;
            tokenStarted = true;
            continue;
        }
        if (!inQuotes && isAsciiWhitespace(ch)) {
            if (tokenStarted) {
                arguments.append(current);
                current.clear();
                tokenStarted = false;
            }
            continue;
        }
        current.append(ch);
        tokenStarted = true;
    }

    if (tokenStarted)
        arguments.append(current);

    return arguments;
}

bool containsNoSandboxSwitch(const QStringList &arguments)
{
    for (const QString &argument : arguments) {
        // Chromium 的 switch 解析：开关名在第一个 '=' 之前。
        // 只匹配 --no-sandbox 本身或带值形式，避免误判 --no-sandboxed 等参数。
        if (argument == QStringLiteral("--no-sandbox"))
            return true;
        if (argument.startsWith(QStringLiteral("--no-sandbox=")))
            return true;
    }
    return false;
}

UserNamespaceProbeResult probeUserNamespace(int timeoutMs)
{
    UserNamespaceProbeResult result;

    if (timeoutMs <= 0)
        timeoutMs = 2000;

    const pid_t pid = ::fork();
    if (pid < 0) {
        // fail-closed：无法探测就不允许继续，交由上层明确拒绝启动。
        result.error = QStringLiteral("cannot fork sandbox probe (%1)")
                           .arg(errnoText(errno));
        return result;
    }

    if (pid == 0) {
        // 子进程只做 async-signal-safe 调用：unshare + _exit。
        const int rc = ::unshare(CLONE_NEWUSER);
        if (rc == 0)
            ::_exit(0);
        const int error = errno;
        ::_exit((error > 0 && error < 256) ? error : 255);
    }

    int status = 0;
    QString waitError;
    const WaitState state = waitForProbeChild(pid, &status, &waitError, timeoutMs);

    if (state == WaitState::Failed) {
        // waitpid 本身失败也必须 fail-closed；同时尽量回收，避免 zombie。
        QString reapDetail;
        killAndReapProbeChild(pid, &status, &reapDetail);
        result.error = waitError + reapDetail;
        return result;
    }

    if (state == WaitState::TimedOut) {
        QString reapDetail;
        const bool reaped = killAndReapProbeChild(pid, &status, &reapDetail);
        result.error = QStringLiteral("user namespace probe timed out after %1 ms")
                           .arg(timeoutMs)
                         + reapDetail;
        if (!reaped) {
            result.error += QStringLiteral(
                "; WARNING: probe child may still exist until this process exits");
        }
        return result;
    }

    if (WIFEXITED(status)) {
        const int exitCode = WEXITSTATUS(status);
        if (exitCode == 0) {
            result.available = true;
            return result;
        }
        result.error = QStringLiteral("cannot create user namespace (%1)")
                           .arg(errnoText(exitCode));
        return result;
    }

    if (WIFSIGNALED(status)) {
        const int signalNumber = WTERMSIG(status);
        result.error = QStringLiteral("user namespace probe terminated by signal %1 (%2)")
                           .arg(signalNumber)
                           .arg(signalText(signalNumber));
        return result;
    }

    result.error = QStringLiteral("user namespace probe ended in unexpected wait status 0x%1")
                       .arg(static_cast<uint>(status), 0, 16);
    return result;
}

} // namespace AetherisSecurity
