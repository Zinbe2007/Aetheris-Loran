#!/usr/bin/env python3
"""Aetheris 0.9 Home Dock + TopBar 设置入口回归测试。

覆盖：
1. Home 首帧存在非空 Dock，且默认焦点在 Dock；
2. Dock Up 进入 TopBar 设置入口（原“系统菜单”入口）；
3. 确认键直接打开设置，不再打开 PowerDialog；
4. 从设置返回 Home 后 Dock 仍存在、可重新聚焦；
5. Dock 在身份权限过滤后不会变成空轨道（应用库导航项始终保留）。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _dockStep: 0
    property int _dockFailures: 0

    function _dockCheck(cond, msg) {
        if (cond) {
            console.log("[DOCK-TEST] PASS: " + msg)
        } else {
            _dockFailures++
            console.log("[DOCK-TEST] FAIL: " + msg)
        }
    }

    property var _dockSteps: [
        function() {
            _dockCheck(rootWindow.currentView === "home", "初始视图为 home")
            _dockCheck(homeView.dockEntries.length > 0, "Dock 条目非空")
            _dockCheck(homeView.appDock.visible, "Dock 可见")
            _dockCheck(homeView.appDock.height > 0, "Dock 有有效高度")
            _dockCheck(homeView.isDockFocused, "默认焦点在 Dock")
            homeView.focusDock()
        },
        function() {
            homeView.handleDpadUp()
        },
        function() {
            _dockCheck(homeView.isSystemFocused, "Dock Up 进入 TopBar 设置入口")
            _dockCheck(homeView.isSystemLabelVisible, "聚焦时显示“设置”标签")
            homeView.activateFocusedControl()
        },
        function() {
            _dockCheck(rootWindow.currentView === "settings", "确认键直接打开设置")
            _dockCheck(!powerDialog.isOpen, "不再打开系统菜单")
            rootWindow.navigateBack()
        },
        function() {
            _dockCheck(rootWindow.currentView === "home", "返回 Home")
            _dockCheck(homeView.dockEntries.length > 0, "返回后 Dock 仍非空")
            homeView.focusDock()
            _dockCheck(homeView.isDockFocused, "返回后可重新聚焦 Dock")
        },
        function() {
            // 权限过滤的最低保证：应用库导航项永远保留。
            var hasApps = false
            for (var i = 0; i < homeView.dockEntries.length; ++i) {
                if (String(homeView.dockEntries[i].appId) === "apps") hasApps = true
            }
            _dockCheck(hasApps, "Dock 始终保留应用库导航项")
            _dockCheck(homeView.permissionSignature.length > 0, "权限签名建立属性依赖")
        },
        function() {
            _dockCheck(_dockFailures === 0, "DOCK / TOPBAR ALL TESTS PASSED")
            console.log("[DOCK-TEST] DONE failures=" + _dockFailures)
            Qt.quit()
        }
    ]

    Timer {
        interval: 120
        repeat: true
        running: true
        onTriggered: {
            if (_dockStep >= _dockSteps.length) {
                running = false
                return
            }
            var fn = _dockSteps[_dockStep++]
            try { fn() } catch (e) {
                _dockFailures++
                console.log("[DOCK-TEST] FAIL: step " + _dockStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as handle:
        original_qml = handle.read()
    index = original_qml.rfind("}")
    if index == -1:
        return False, ["Main.qml 格式异常"]
    injected = original_qml[:index] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_dock_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as handle:
        handle.write(injected)

    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_ASSUME_STDERR_HAS_CONSOLE"] = "1"
    env["AETHERIS_STANDALONE_SESSION"] = "0"
    env["AETHERIS_TEST_MOCK_POWER"] = "1"
    env["AETHERIS_DISABLE_AUTO_SCAN"] = "1"

    try:
        process = subprocess.run(["/usr/lib/qt6/bin/qml", temp_qml],
                                 env=env, cwd=PROJECT_ROOT,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                 text=True, timeout=timeout)
        output = process.stdout + process.stderr
        logs = [line for line in output.splitlines()
                if "[DOCK-TEST]" in line or "TypeError" in line or "ReferenceError" in line]
        passed = (process.returncode == 0
                  and any("DOCK / TOPBAR ALL TESTS PASSED" in line for line in logs)
                  and not any("FAIL:" in line for line in logs))
        if not passed:
            print("--- FULL OUTPUT (tail) ---")
            print("\n".join(output.splitlines()[-60:]))
        return passed, logs
    except subprocess.TimeoutExpired:
        return False, ["测试执行超时"]
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)


def main():
    print("=" * 76)
    print("      Aetheris 0.9 · Home Dock + TopBar 设置入口回归测试")
    print("=" * 76)
    ok, logs = run_test_harness()
    for line in logs:
        print("  " + line)
    print("=" * 76)
    if ok:
        print("PASS: Dock / TopBar 设置入口回归通过")
        return 0
    print("FAIL: Dock / TopBar 设置入口回归失败")
    return 1


if __name__ == "__main__":
    sys.exit(main())
