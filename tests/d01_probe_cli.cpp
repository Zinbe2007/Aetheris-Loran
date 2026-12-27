// D-01 probe CLI：直接调用产品同一份 probeUserNamespace()。
// 用于本地自动化测试（可配 LD_PRELOAD 故障注入），不进入产品构建。
//
// 编译：
//   g++ -std=c++17 -fPIC -I. tests/d01_probe_cli.cpp \
//       src/security/webengine_sandbox_guard.cpp \
//       $(pkg-config --cflags --libs Qt6Core) -o d01-probe
//
// 输出：available=0/1 error=<text>；可用 exit 0，不可用 exit 1。

#include "src/security/webengine_sandbox_guard.h"

#include <QString>

#include <chrono>
#include <cstdio>

int main()
{
    const auto start = std::chrono::steady_clock::now();
    const AetherisSecurity::UserNamespaceProbeResult result =
        AetherisSecurity::probeUserNamespace(2000);
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                             std::chrono::steady_clock::now() - start)
                             .count();

    std::printf("available=%d elapsed_ms=%lld error=%s\n",
                result.available ? 1 : 0,
                static_cast<long long>(elapsed),
                qPrintable(result.error));
    return result.available ? 0 : 1;
}
