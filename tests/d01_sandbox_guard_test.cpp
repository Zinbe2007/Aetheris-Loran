// D-01 QtWebEngine sandbox guard unit tests.
//
// 编译（不需要完整项目，只依赖 Qt Core）：
//   g++ -std=c++17 -fPIC -I. tests/d01_sandbox_guard_test.cpp \
//       src/security/webengine_sandbox_guard.cpp \
//       $(pkg-config --cflags --libs Qt6Core) -o /tmp/d01-guard-test
//
// 覆盖：
//   - QTWEBENGINE_DISABLE_SANDBOX 的“存在即关闭”语义（含 "0" / 空值）；
//   - QTWEBENGINE_CHROMIUM_FLAGS 的空格/引号/TAB/参数边界解析；
//   - --no-sandbox / --no-sandbox=<value> 识别；
//   - --no-sandboxed、--enable-features=NoSandbox 等普通参数不误判；
//   - 正常 user namespace 探测返回 available。

#include "src/security/webengine_sandbox_guard.h"

#include <QByteArray>
#include <QString>
#include <QStringList>

#include <cstdio>

using namespace AetherisSecurity;

static int g_failures = 0;

static void check(bool condition, const QString &message)
{
    if (condition) {
        std::printf("PASS: %s\n", qPrintable(message));
    } else {
        std::printf("FAIL: %s\n", qPrintable(message));
        ++g_failures;
    }
}

static bool listEquals(const QStringList &actual, const QStringList &expected)
{
    if (actual.size() != expected.size())
        return false;
    for (int i = 0; i < actual.size(); ++i) {
        if (actual.at(i) != expected.at(i))
            return false;
    }
    return true;
}

static void expectSplit(const QString &input, const QStringList &expected)
{
    const QStringList actual = splitChromiumFlagString(input);
    check(listEquals(actual, expected),
          QStringLiteral("split(%1) == [%2] (actual [%3])")
              .arg(input.isEmpty() ? QStringLiteral("<empty>") : input,
                   expected.join(QStringLiteral(" | ")),
                   actual.join(QStringLiteral(" | "))));
}

static void testSplit()
{
    std::printf("\n== flag 解析 ==\n");
    expectSplit(QString(), {});
    expectSplit(QStringLiteral("   "), {});
    expectSplit(QStringLiteral("--disable-gpu --disable-dev-shm-usage"),
                {QStringLiteral("--disable-gpu"),
                 QStringLiteral("--disable-dev-shm-usage")});
    expectSplit(QStringLiteral("  --a\t--b\n--c\r\n "),
                {QStringLiteral("--a"), QStringLiteral("--b"), QStringLiteral("--c")});
    expectSplit(QStringLiteral("--foo=\"bar baz\" --qux"),
                {QStringLiteral("--foo=bar baz"), QStringLiteral("--qux")});
    expectSplit(QStringLiteral("\"--no-sandbox\""), {QStringLiteral("--no-sandbox")});
    expectSplit(QStringLiteral("\"--no-sandbox --foo\""),
                {QStringLiteral("--no-sandbox --foo")});
}

static void testContainsNoSandbox()
{
    std::printf("\n== --no-sandbox 识别 ==\n");

    check(!containsNoSandboxSwitch({}), "空参数列表不命中");
    check(!containsNoSandboxSwitch({QStringLiteral("--disable-gpu"),
                                     QStringLiteral("--disable-dev-shm-usage")}),
          "普通 Chromium 参数不命中");
    check(containsNoSandboxSwitch({QStringLiteral("--no-sandbox")}),
          "精确 --no-sandbox 命中");
    check(containsNoSandboxSwitch({QStringLiteral("--disable-gpu"),
                                    QStringLiteral("--no-sandbox")}),
          "参数组合中 --no-sandbox 命中");
    check(containsNoSandboxSwitch({QStringLiteral("--no-sandbox=true")}),
          "--no-sandbox=<value> 命中");
    check(containsNoSandboxSwitch({QStringLiteral("--no-sandbox=")}),
          "--no-sandbox= 空值命中");
    check(!containsNoSandboxSwitch({QStringLiteral("--no-sandboxed")}),
          "--no-sandboxed 不误判");
    check(!containsNoSandboxSwitch({QStringLiteral("--no-sandbox-extra")}),
          "--no-sandbox-extra 不误判");
    check(!containsNoSandboxSwitch({QStringLiteral("--sandbox")}),
          "--sandbox 不误判");
    check(!containsNoSandboxSwitch({QStringLiteral("--enable-features=NoSandbox")}),
          "--enable-features=NoSandbox 不误判");
    check(!containsNoSandboxSwitch({QStringLiteral("--user-agent=--no-sandbox")}),
          "作为其它开关值出现的 --no-sandbox 不误判");
    check(!containsNoSandboxSwitch({QStringLiteral("--no-sandbox --disable-gpu")}),
          "单个带空格参数（引号分组）不误判");
}

static void resetSandboxEnvironment()
{
    qunsetenv("QTWEBENGINE_DISABLE_SANDBOX");
    qunsetenv("QTWEBENGINE_CHROMIUM_FLAGS");
}

static void testEnvironmentPolicy()
{
    std::printf("\n== 环境变量策略 ==\n");

    resetSandboxEnvironment();
    check(checkSandboxEnvironment().ok(), "干净环境通过");

    qputenv("QTWEBENGINE_DISABLE_SANDBOX", "1");
    {
        const SandboxEnvironmentCheck result = checkSandboxEnvironment();
        check(!result.ok() && result.violations.size() == 1
                  && result.violations.first().kind
                      == SandboxViolation::Kind::DisableSandboxVariable,
              "QTWEBENGINE_DISABLE_SANDBOX=1 被拒绝");
    }

    qputenv("QTWEBENGINE_DISABLE_SANDBOX", "0");
    check(!checkSandboxEnvironment().ok(),
          "QTWEBENGINE_DISABLE_SANDBOX=0 仍被拒绝（Qt 只看是否存在）");

    qputenv("QTWEBENGINE_DISABLE_SANDBOX", "");
    check(!checkSandboxEnvironment().ok(),
          "QTWEBENGINE_DISABLE_SANDBOX 空值仍被拒绝");

    resetSandboxEnvironment();
    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "--disable-gpu --disable-dev-shm-usage");
    check(checkSandboxEnvironment().ok(), "普通 CHROMIUM_FLAGS 通过");

    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "--disable-gpu --no-sandbox");
    {
        const SandboxEnvironmentCheck result = checkSandboxEnvironment();
        check(!result.ok() && result.violations.size() == 1
                  && result.violations.first().kind
                      == SandboxViolation::Kind::ChromiumFlagsNoSandbox,
              "CHROMIUM_FLAGS 中的 --no-sandbox 被拒绝");
    }

    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "  --disable-gpu\t--no-sandbox=true  ");
    check(!checkSandboxEnvironment().ok(),
          "TAB 分隔的 --no-sandbox=true 被拒绝");

    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "\"--no-sandbox\"");
    check(!checkSandboxEnvironment().ok(), "引号包裹的 --no-sandbox 被拒绝");

    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "--no-sandboxed --no-sandbox-extra");
    check(checkSandboxEnvironment().ok(), "近似参数不误判");

    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "--user-agent=--no-sandbox");
    check(checkSandboxEnvironment().ok(), "开关值中的 --no-sandbox 不误判");

    qputenv("QTWEBENGINE_DISABLE_SANDBOX", "1");
    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "--no-sandbox");
    check(checkSandboxEnvironment().violations.size() == 2,
          "同时设置两个变量时报告两条违规");

    resetSandboxEnvironment();
}

static void testUserNamespaceProbe()
{
    std::printf("\n== user namespace 探测 ==\n");
    const UserNamespaceProbeResult result = probeUserNamespace(2000);
    check(result.available,
          QStringLiteral("当前测试环境 user namespace 可用（error=%1）")
              .arg(result.error));
}

int main()
{
    std::printf("=== D-01 sandbox guard unit tests ===\n");
    testSplit();
    testContainsNoSandbox();
    testEnvironmentPolicy();
    testUserNamespaceProbe();

    std::printf("\nRESULT: %s (failures=%d)\n",
                g_failures == 0 ? "PASS" : "FAIL", g_failures);
    return g_failures == 0 ? 0 : 1;
}
