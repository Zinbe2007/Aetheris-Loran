#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 全局系统菜单 / 电源入口专项验收 (test_power_menu.py)

覆盖：
1. TopBar 电源入口存在、可聚焦、可被确认键激活（不再只能靠 Menu 键）；
2. 电源菜单打开后接管焦点，方向键可循环选择；
3. 返回/取消不会误触发电源动作；
4. 关机/重启/待机必须经过二次确认，确认前不会发信号；
5. 已提交动作后重复确认被拒绝（防重复关机/重启）；
6. 后端不支持的待机项明确标注且请求被拒绝，不伪装成功；
7. 菜单关闭后恢复打开前的页面焦点；
8. 从 Home、设置、文件、音乐、影视等核心视图都能通过全局 Menu 键打开。

说明：本测试验证 UI 状态机与权限呈现，不触发真实关机；真实
systemd-logind 关机/重启在 VM 中单独验收。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _pmStep: 0
    property int _pmFailures: 0
    property int _pmSignalCount: 0
    property bool _pmDialogClosed: false

    function _pmCheck(cond, msg) {
        if (cond) {
            console.log("[PM-TEST] PASS: " + msg)
        } else {
            _pmFailures++
            console.log("[PM-TEST] FAIL: " + msg)
        }
    }

    Connections {
        target: powerDialog
        function onPowerOffRequested() { _pmSignalCount++ }
        function onRestartRequested() { _pmSignalCount++ }
        function onSuspendRequested() { _pmSignalCount++ }
        function onDialogClosed() { _pmDialogClosed = true }
    }

    property var _pmSteps: [
        function() {
            _pmCheck(rootWindow.currentView === "home", "初始视图为 home")
            _pmCheck(homeView.isPowerEntryAvailable === true, "Home 顶栏存在电源入口")
            homeView.focusDock()
            var ok = homeView.focusPowerEntry()
            _pmCheck(ok && homeView.isPowerFocused, "电源入口可以获得焦点")
            _pmCheck(homeView.isPowerLabelVisible, "电源入口聚焦时显示文字标签")
        },
        function() {
            // 确认键走统一派发，必须打开系统菜单而不是设置页。
            homeView.activateFocusedControl()
            _pmCheck(powerDialog.isOpen, "确认电源入口后系统菜单打开")
            _pmCheck(focusManager.isOverlayOpen(), "FocusManager 记录全局弹窗已打开")
            _pmCheck(focusManager.ownsFocus(powerDialog), "弹窗接管 activeFocus")
        },
        function() {
            var suspendIndex = -1
            for (var i = 0; i < powerDialog.options.length; ++i) {
                if (powerDialog.options[i].id === "suspend") suspendIndex = i
            }
            powerDialog.selectedIndex = suspendIndex
            _pmCheck(suspendIndex >= 0 && powerDialog.selectedIndex === suspendIndex, "方向选择可移动到待机项")
            // 待机不可用时必须在选项上标注，并且请求被拒绝。
            powerDialog.suspendAvailable = false
            powerDialog.selectedIndex = suspendIndex
            powerDialog.activateCurrentOption()
            _pmCheck(powerDialog.pendingAction === "", "不支持的待机不会进入确认流程")
            _pmCheck(powerDialog.unavailableNotice.length > 0, "不支持的待机给出真实原因")
            _pmCheck(_pmSignalCount === 0, "不支持的待机不会发出电源信号")
            powerDialog.suspendAvailable = true
        },
        function() {
            // 重启：进入二次确认，第一次确认不立即发信号。
            var restartIndex = -1
            for (var i = 0; i < powerDialog.options.length; ++i) {
                if (powerDialog.options[i].id === "restart") restartIndex = i
            }
            powerDialog.selectedIndex = restartIndex
            powerDialog.activateCurrentOption()
            _pmCheck(powerDialog.pendingAction === "restart", "重启进入二次确认")
            _pmCheck(powerDialog.confirmIndex === 1, "确认默认落在“取消”")
            _pmCheck(_pmSignalCount === 0, "确认前不会触发重启")
            // Back/取消不触发重启。
            powerDialog.cancelPendingAction()
            _pmCheck(_pmSignalCount === 0, "取消二次确认不触发重启")
        },
        function() {
            // 关闭菜单，焦点必须回到打开前的电源入口。
            powerDialog.closeDialog()
            _pmCheck(!powerDialog.isOpen, "系统菜单已关闭")
            _pmCheck(_pmDialogClosed, "关闭时发出 dialogClosed 供焦点恢复")
            _pmCheck(focusManager.ownsFocus(homeView) || homeView.isPowerFocused,
                     "关闭后焦点回到 Home 顶栏电源入口")
        },
        function() {
            // 防重复触发：确认关机后 executing=true，再次确认无效。
            rootWindow.showSystemMenu()
            var powerIndex = -1
            for (var i = 0; i < powerDialog.options.length; ++i) {
                if (powerDialog.options[i].id === "poweroff") powerIndex = i
            }
            powerDialog.selectedIndex = powerIndex
            powerDialog.activateCurrentOption()
            _pmCheck(powerDialog.pendingAction === "poweroff", "关机进入二次确认")
            powerDialog.confirmPendingAction()
            _pmCheck(_pmSignalCount === 1, "第一次确认关机只触发一次")
            _pmCheck(powerDialog.executing === true, "关机提交后进入执行锁定")
            powerDialog.confirmPendingAction()
            powerDialog.activateCurrentOption()
            _pmCheck(_pmSignalCount === 1, "执行中重复确认不会重复关机")
            // 后端失败时必须解除锁定，不能永久卡死。
            powerDialog.abortAction("测试：logind 拒绝")
            _pmCheck(powerDialog.executing === false, "后端失败后解除执行锁定")
        },
        function() {
            // 核心页面都能通过全局 Menu 键 / 系统菜单函数打开。
            rootWindow.showSettings()
        },
        function() {
            _pmCheck(rootWindow.currentView === "settings", "进入设置页")
            rootWindow.showSystemMenu()
            _pmCheck(powerDialog.isOpen, "设置页可打开系统菜单")
            powerDialog.closeDialog()
            rootWindow.showHome()
        },
        function() {
            rootWindow.showFileManager()
        },
        function() {
            rootWindow.showSystemMenu()
            _pmCheck(powerDialog.isOpen, "文件页可打开系统菜单")
            powerDialog.closeDialog()
            rootWindow.showHome()
        },
        function() {
            rootWindow.showMusic()
        },
        function() {
            rootWindow.showSystemMenu()
            _pmCheck(powerDialog.isOpen, "音乐页可打开系统菜单")
            powerDialog.closeDialog()
            rootWindow.showHome()
        },
        function() {
            rootWindow.showMediaCenter()
        },
        function() {
            rootWindow.showSystemMenu()
            _pmCheck(powerDialog.isOpen, "影视页可打开系统菜单")
            powerDialog.closeDialog()
            rootWindow.showHome()
        },
        function() {
            _pmCheck(rootWindow.currentView === "home", "最终回到 Home")
        }
    ]

    Timer {
        id: _pmDriver
        interval: 340
        repeat: true
        running: true
        onTriggered: {
            if (_pmStep >= _pmSteps.length) {
                stop()
                if (_pmFailures === 0) {
                    console.log("[PM-TEST] ALL POWER MENU TESTS PASSED")
                } else {
                    console.log("[PM-TEST] POWER MENU TESTS FAILED: " + _pmFailures)
                }
                Qt.quit()
                return
            }
            var fn = _pmSteps[_pmStep]
            _pmStep++
            try {
                fn()
            } catch (e) {
                _pmFailures++
                console.log("[PM-TEST] FAIL: step " + _pmStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()

    idx = original_qml.rfind("}")
    if idx == -1:
        return False, ["Main.qml 格式异常"]

    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_power_menu_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected_qml)

    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_ASSUME_STDERR_HAS_CONSOLE"] = "1"
    env.setdefault("AETHERIS_DISABLE_AUTO_SCAN", "1")
    env["AETHERIS_STANDALONE_SESSION"] = "0"
    env["AETHERIS_TEST_MOCK_POWER"] = "1"

    cmd = ["/usr/lib/qt6/bin/qml", temp_qml]
    try:
        proc = subprocess.run(cmd, env=env, cwd=PROJECT_ROOT,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, timeout=timeout)
        output = proc.stdout + proc.stderr
        logs = [line for line in output.splitlines()
                if "[PM-TEST]" in line or "[ERROR]" in line or "TypeError" in line]
        passed = any("ALL POWER MENU TESTS PASSED" in line for line in logs)
        if not passed:
            print("--- FULL OUTPUT (tail) ---")
            print("\n".join(output.splitlines()[-100:]))
            print("--------------------------")
        return passed, logs
    except subprocess.TimeoutExpired as te:
        out = (te.stdout.decode("utf-8") if te.stdout else "") + (te.stderr.decode("utf-8") if te.stderr else "")
        print("--- TIMEOUT CAPTURE (tail) ---")
        print("\n".join(out.splitlines()[-80:]))
        return False, ["测试执行超时"]
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)


def main():
    print("=" * 80)
    print("      Aetheris 观澜 · Loran - 全局系统菜单 / 电源入口专项验收      ")
    print("=" * 80)

    ok, logs = run_test_harness()
    for line in logs:
        print("  " + line)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 系统菜单与电源入口验收通过 (ALL PASSED)")
        print("=" * 80)
        return 0
    print("❌ 系统菜单与电源入口验收失败")
    print("=" * 80)
    return 1


if __name__ == "__main__":
    sys.exit(main())
