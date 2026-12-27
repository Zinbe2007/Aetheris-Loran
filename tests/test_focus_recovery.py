#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 外部应用返回后焦点恢复全场景自动化集成测试 (test_focus_recovery.py)
覆盖验收场景：
1. 从首页打开外部应用并返回：精准恢复所属 Dock 卡片或看板动作按钮；
2. 从应用列表 (抽屉) 打开外部应用并返回：精准恢复原磁贴位置；
3. 连续多次打开、退出外部应用：焦点上下文栈不混乱、无残留；
4. 外部应用崩溃或异常退出 (exitCode != 0 / launchFail)：焦点不丢失；
5. 原上下文损坏或页面重建情况：优雅回退到当前页面的合理预设默认焦点；
6. 返回后立即响应遥控器方向键、确认键及手柄 D-Pad 操作：验证交互链通畅无死锁；
7. 后台隐藏页面 (异步回调) 抢占焦点后：Shell 焦点看门狗自动收回焦点并保持可控。
"""

import os
import sys
import time
import subprocess
import re

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

def find_qml_binary():
    for candidate in ["/usr/lib/qt6/bin/qml", "qml6", "qml"]:
        path = subprocess.run(["which", candidate], stdout=subprocess.PIPE, text=True).stdout.strip()
        if path and os.path.exists(path):
            return path
    return None

def run_test_harness(test_script_content, timeout=8):
    qml_bin = find_qml_binary()
    if not qml_bin:
        return False, ["未找到 Qt6 qml 运行工具"]

    # 读取原 Main.qml 内容
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()

    # 替换最后一个闭合大括号之前注入测试代码
    idx = original_qml.rfind("}")
    if idx == -1:
        return False, ["Main.qml 格式异常，未找到根闭合大括号"]

    injected_qml = original_qml[:idx] + "\n" + test_script_content + "\n}\n"

    temp_qml = os.path.join(PROJECT_ROOT, "_test_focus_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected_qml)

    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_ASSUME_STDERR_HAS_CONSOLE"] = "1"
    env["AETHERIS_STANDALONE_SESSION"] = "0"
    env["AETHERIS_TEST_MOCK_POWER"] = "1"

    cmd = [qml_bin, temp_qml]
    try:
        proc = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
        output = proc.stdout + proc.stderr
        logs = [line for line in output.splitlines() if "[TEST]" in line or "[FOCUS-DIAG]" in line or "[ERROR]" in line]
        passed = any("[TEST] ALL FOCUS RECOVERY TESTS PASSED" in l for l in logs)
        if not passed:
            print("--- FULL OUTPUT ---")
            print(output)
            print("-------------------")
        return passed, logs
    except subprocess.TimeoutExpired as te:
        out = (te.stdout.decode("utf-8") if te.stdout else "") + (te.stderr.decode("utf-8") if te.stderr else "")
        print("--- TIMEOUT CAPTURE ---")
        print(out)
        print("-----------------------")
        return False, ["测试执行超时 (TimeoutExpired)"]
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)

def run_all_focus_tests():
    print("=" * 80)
    print("      Aetheris 观澜 · Loran - 外部应用返回后焦点恢复专项集成测试套件      ")
    print("=" * 80)

    test_logic = """
    Timer {
        id: testRunnerTimer
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始执行焦点恢复 7 大场景全链路验证...");
            runScenario1();
        }
    }

    // -------------------------------------------------------------------------
    // 场景 1: 从首页打开外部应用并返回 (验证 Dock 与 HeroAction 的精准还原)
    // -------------------------------------------------------------------------
    function runScenario1() {
        console.log("[TEST] >>> 场景 1: 从首页打开外部应用并返回 <<<");
        rootWindow.currentView = "home";
        homeView.selectedIndex = 2; // 聚焦第 3 款卡片
        homeView.focusDock();

        console.log("[FOCUS-DIAG] 启动前: homeView.selectedIndex=" + homeView.selectedIndex +
                    " isDockFocused=" + homeView.isDockFocused);

        // 模拟调起外部应用
        rootWindow.saveCurrentFocusContext();
        rootWindow.lower();

        // 模拟外部应用运行结束，返回 Aetheris
        rootWindow.appService.appExited("test_app1", 0);
        rootWindow.restoreSavedFocus();

        if (homeView.selectedIndex !== 2) {
            console.log("[ERROR] 场景 1 失败: 首页索引未恢复，当前为: " + homeView.selectedIndex);
            Qt.quit();
            return;
        }
        if (!homeView.isDockFocused) {
            console.log("[ERROR] 场景 1 失败: Dock 卡片未获取 activeFocus");
            Qt.quit();
            return;
        }

        console.log("[TEST] 场景 1 通过: 首页 Dock 位置精准还原且保持活动焦点!");

        // 测试看板动作按钮情况
        homeView.focusHeroAction();
        rootWindow.saveCurrentFocusContext();
        rootWindow.lower();
        rootWindow.appService.appExited("test_hero_app", 0);
        rootWindow.restoreSavedFocus();

        if (!homeView.isHeroActionFocused) {
            console.log("[ERROR] 场景 1 看板失败: 看板动作按钮未恢复焦点");
            Qt.quit();
            return;
        }
        console.log("[TEST] 场景 1-B 通过: 首页看板 Hero 按钮焦点精准还原!");

        runScenario2();
    }

    // -------------------------------------------------------------------------
    // 场景 2: 从应用抽屉打开外部应用并返回 (验证网格磁贴位置恢复)
    // -------------------------------------------------------------------------
    function runScenario2() {
        console.log("[TEST] >>> 场景 2: 从应用抽屉打开外部应用并返回 <<<");
        rootWindow.showDrawer();
        appDrawerPage.activeCategoryIndex = 0;
        appDrawerPage.focusFirstApp();
        if (appDrawerPage.filteredApps.length > 3) {
            appDrawerPage.restoreFocusContext({ section: "grid", activeCategoryIndex: 0, gridIndex: 3 });
        }

        console.log("[FOCUS-DIAG] 抽屉启动前: gridIndex=" + appDrawerPage.currentGridIndex +
                    " isGridFocused=" + appDrawerPage.isGridFocused);

        rootWindow.saveCurrentFocusContext();
        rootWindow.lower();
        rootWindow.appService.appExited("test_drawer_app", 0);
        rootWindow.restoreSavedFocus();

        if (rootWindow.currentView !== "drawer") {
            console.log("[ERROR] 场景 2 失败: 视图跳出应用抽屉，当前为: " + rootWindow.currentView);
            Qt.quit();
            return;
        }
        if (!appDrawerPage.isGridFocused) {
            console.log("[ERROR] 场景 2 失败: 抽屉网格未获得 activeFocus");
            Qt.quit();
            return;
        }
        if (appDrawerPage.filteredApps.length > 3 && appDrawerPage.currentGridIndex !== 3) {
            console.log("[ERROR] 场景 2 失败: 磁贴索引未还原，当前=" + appDrawerPage.currentGridIndex);
            Qt.quit();
            return;
        }

        console.log("[TEST] 场景 2 通过: 应用抽屉磁贴焦点与索引精准还原!");
        runScenario3();
    }

    // -------------------------------------------------------------------------
    // 场景 3: 连续打开、退出多个外部应用
    // -------------------------------------------------------------------------
    function runScenario3() {
        console.log("[TEST] >>> 场景 3: 连续打开、退出多个外部应用 <<<");
        rootWindow.showHome();
        homeView.selectedIndex = 1;
        homeView.focusDock();

        for (var i = 0; i < 3; i++) {
            rootWindow.saveCurrentFocusContext();
            rootWindow.lower();
            rootWindow.appService.appExited("app_multi_" + i, 0);
            rootWindow.restoreSavedFocus();
        }

        if (homeView.selectedIndex !== 1 || !homeView.isDockFocused) {
            console.log("[ERROR] 场景 3 失败: 连续启动退出后焦点漂移或丢失");
            Qt.quit();
            return;
        }

        console.log("[TEST] 场景 3 通过: 连续 3 次启动退出，焦点上下文稳定无残留!");
        runScenario4();
    }

    // -------------------------------------------------------------------------
    // 场景 4: 外部应用异常崩溃或启动失败退出
    // -------------------------------------------------------------------------
    function runScenario4() {
        console.log("[TEST] >>> 场景 4: 外部应用异常崩溃或启动失败退出 <<<");
        homeView.selectedIndex = 3;
        homeView.focusDock();

        // 模拟异常崩溃 (ExitCode = 139 SIGSEGV)
        rootWindow.saveCurrentFocusContext();
        rootWindow.lower();
        rootWindow.appService.appExited("crash_app", 139);
        rootWindow.restoreSavedFocus();

        if (homeView.selectedIndex !== 3 || !homeView.isDockFocused) {
            console.log("[ERROR] 场景 4 崩溃退出测试失败: 未能正确收回焦点");
            Qt.quit();
            return;
        }

        // 模拟启动失败
        rootWindow.saveCurrentFocusContext();
        rootWindow.appService.appLaunchFailed("fail_app", "找不到程序");
        rootWindow.restoreSavedFocus();

        if (homeView.selectedIndex !== 3 || !homeView.isDockFocused) {
            console.log("[ERROR] 场景 4 启动失败测试失败: 焦点未自愈");
            Qt.quit();
            return;
        }

        console.log("[TEST] 场景 4 通过: 外部应用崩溃或失败时焦点无死锁恢复!");
        runScenario5();
    }

    // -------------------------------------------------------------------------
    // 场景 5: 原上下文丢失或页面重建时的安全回退 (Safe Fallback)
    // -------------------------------------------------------------------------
    function runScenario5() {
        console.log("[TEST] >>> 场景 5: 上下文损坏或页面重建的安全回退 <<<");
        rootWindow.showHome();

        // 传入非法/空上下文，验证是否优雅回退到合法预设焦点
        homeView.restoreFocusContext(null);
        if (!homeView.isDockFocused) {
            console.log("[ERROR] 场景 5 失败: 空上下文未能回退到 Dock 默认焦点");
            Qt.quit();
            return;
        }

        rootWindow.showDrawer();
        appDrawerPage.restoreFocusContext({ gridIndex: 999999 }); // 超大索引
        if (!appDrawerPage.isGridFocused) {
            console.log("[ERROR] 场景 5 失败: 超界索引未能回退到合法磁贴焦点");
            Qt.quit();
            return;
        }

        console.log("[TEST] 场景 5 通过: 异常/损坏上下文优雅回退到默认预设焦点!");
        runScenario6();
    }

    // -------------------------------------------------------------------------
    // 场景 6: 返回后立即响应遥控器方向键、确认键及手柄操作
    // -------------------------------------------------------------------------
    function runScenario6() {
        console.log("[TEST] >>> 场景 6: 返回后立即响应遥控器与手柄操作 <<<");
        rootWindow.showHome();
        homeView.selectedIndex = 0;
        homeView.focusDock();

        // 启动并退出
        rootWindow.saveCurrentFocusContext();
        rootWindow.lower();
        rootWindow.appService.appExited("test_nav_app", 0);
        rootWindow.restoreSavedFocus();

        // 立即触发手柄 DpadRight
        rootWindow.gamepadService.simulateButton("RIGHT");
        if (homeView.selectedIndex !== 1) {
            console.log("[ERROR] 场景 6 失败: 返回后手柄 DpadRight 未能切换卡片, 当前=" + homeView.selectedIndex);
            Qt.quit();
            return;
        }

        // 立即触发手柄 DpadLeft 回退
        rootWindow.gamepadService.simulateButton("LEFT");
        if (homeView.selectedIndex !== 0) {
            console.log("[ERROR] 场景 6 失败: 返回后手柄 DpadLeft 未能反向切换卡片");
            Qt.quit();
            return;
        }

        // 立即触发手柄 DpadUp 穿梭到看板动作按钮。
        // 媒体库为空时看板没有可聚焦的 Hero 按钮，Up 应安全保持在 Dock，
        // 而不是假装进入一个不存在的控件；有真实影片时才要求进入 Hero。
        rootWindow.gamepadService.simulateButton("UP");
        if (homeView.hasMovies && !homeView.isHeroActionFocused) {
            console.log("[ERROR] 场景 6 失败: 有影片时 DpadUp 未能移动至看板 Hero 按钮");
            Qt.quit();
            return;
        }
        // 空媒体库时没有 Hero 按钮；Up 的合法落点是 TopBar 设置入口
        // （见 test_home_system_entry.py 的 Dock Up 契约），或仍在 Dock。
        // 只要焦点由 Shell 中的可达控件持有，就不算焦点丢失。
        if (!homeView.hasMovies && !homeView.isDockFocused && !homeView.isTopBarFocused) {
            console.log("[ERROR] 场景 6 失败: 空媒体库时 DpadUp 后焦点既不在 Dock 也不在 TopBar");
            Qt.quit();
            return;
        }

        // 立即触发手柄 DpadDown 回到底部 Dock
        rootWindow.gamepadService.simulateButton("DOWN");
        if (!homeView.isDockFocused) {
            console.log("[ERROR] 场景 6 失败: 返回后手柄 DpadDown 未能回到 Dock");
            Qt.quit();
            return;
        }

        console.log("[TEST] 场景 6 通过: 返回后遥控器与手柄导航即时响应，零延迟零死锁!");

        runScenario7();
    }

    // -------------------------------------------------------------------------
    // 场景 7: 后台隐藏页面抢占焦点 (异步回调) 后 Shell 自动收回焦点
    // -------------------------------------------------------------------------
    function runScenario7() {
        console.log("[TEST] >>> 场景 7: 隐藏页面焦点逃逸自愈 <<<");
        rootWindow.showHome();
        homeView.selectedIndex = 0;
        homeView.focusDock();
        if (!homeView.isDockFocused) {
            console.log("[ERROR] 场景 7 失败: 测试前置条件不满足，Dock 未获得焦点");
            Qt.quit();
            return;
        }

        // 模拟后台服务异步回调在不可见的音乐页里调用 forceActiveFocus()
        rootWindow.musicPage.forceActiveFocus();
        console.log("[FOCUS-DIAG] 逃逸后 activeFocusItem=" + rootWindow.activeFocusItem +
                    " dockFocused=" + homeView.isDockFocused);
        focusEscapeCheckTimer.restart();
    }

    Timer {
        id: focusEscapeCheckTimer
        interval: 150
        repeat: false
        onTriggered: {
            if (!rootWindow.pageOwnsFocus(rootWindow.currentPageItem())) {
                console.log("[ERROR] 场景 7 失败: 隐藏页面抢占焦点后未被自动收回, activeFocusItem=" +
                            rootWindow.activeFocusItem);
                Qt.quit();
                return;
            }
            if (!homeView.isDockFocused) {
                console.log("[ERROR] 场景 7 失败: 焦点自愈后 Dock 未重新获得 activeFocus");
                Qt.quit();
                return;
            }

            // 焦点自愈后遥控器/手柄仍然立即可控
            homeView.selectedIndex = 0;
            rootWindow.gamepadService.simulateButton("RIGHT");
            if (homeView.selectedIndex !== 1) {
                console.log("[ERROR] 场景 7 失败: 焦点自愈后手柄导航仍失效");
                Qt.quit();
                return;
            }
            homeView.selectedIndex = 0;

            console.log("[TEST] 场景 7 通过: 隐藏页面焦点逃逸被自动纠正，Shell 遥控器恢复可控!");

            console.log("\\n================================================================================");
            console.log("[TEST] ALL FOCUS RECOVERY TESTS PASSED! 全部焦点恢复场景验证通过!");
            console.log("================================================================================");
            Qt.quit();
        }
    }
    """

    ok, logs = run_test_harness(test_logic)
    for l in logs:
        print("  " + l)

    print("\n" + "=" * 80)
    if ok:
        print("🎉 验收结论: 外部应用返回与焦点逃逸自愈 7 大场景全部通过 (ALL PASSED)!")
        print("=" * 80)
        return 0
    else:
        print("❌ 验收结论: 焦点恢复测试未全部通过，请检查日志！")
        print("=" * 80)
        return 1

if __name__ == "__main__":
    sys.exit(run_all_focus_tests())
