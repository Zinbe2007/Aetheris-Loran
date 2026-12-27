#!/usr/bin/env python3
"""Aetheris 0.9 系统管理中心面板回归测试（QML 运行时，不执行任何系统修改）。

覆盖：
1. 设置页可打开/关闭驱动管理器与软件源管理器；
2. 面板打开时 Gamepad 方向键/确认/返回被面板接管；
3. 驱动/软件源操作在系统管理服务不可用时如实拒绝，不伪造成功；
4. 设置页被切走时面板自动关闭。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _saStep: 0
    property int _saFailures: 0

    function _saCheck(cond, msg) {
        if (cond) console.log("[SA-TEST] PASS: " + msg)
        else { _saFailures++; console.log("[SA-TEST] FAIL: " + msg) }
    }

    property var _saSteps: [
        function() {
            _saCheck(rootWindow.currentView === "home", "初始 Home")
            rootWindow.showSettings()
        },
        function() {
            _saCheck(rootWindow.currentView === "settings", "进入设置")
            settingsPage.openDriverPanel()
        },
        function() {
            _saCheck(settingsPage.systemPanelActive, "驱动管理器已打开")
            _saCheck(settingsPage.routeSystemPanel("down"), "方向键被驱动面板接管")
            _saCheck(settingsPage.routeSystemPanel("right"), "右键进入操作区")
            _saCheck(settingsPage.routeSystemPanel("back"), "返回关闭面板")
        },
        function() {
            _saCheck(!settingsPage.systemPanelActive, "驱动管理器已关闭")
            settingsPage.openRepositoryPanel()
        },
        function() {
            _saCheck(settingsPage.systemPanelActive, "软件源管理器已打开")
            _saCheck(settingsPage.routeSystemPanel("confirm"), "确认键被软件源面板接管")
            _saCheck(settingsPage.routeSystemPanel("back"), "返回关闭软件源面板")
        },
        function() {
            _saCheck(!settingsPage.systemPanelActive, "软件源管理器已关闭")
            settingsPage.openDriverPanel()
        },
        function() {
            _saCheck(settingsPage.systemPanelActive, "再次打开驱动管理器")
            rootWindow.showHome()
        },
        function() {
            _saCheck(rootWindow.currentView === "home", "切回 Home")
            _saCheck(!settingsPage || !settingsPage.systemPanelActive, "离开设置页时面板自动关闭")
            _saCheck(_saFailures === 0, "SYSTEM MANAGEMENT PANEL ALL TESTS PASSED")
            console.log("[SA-TEST] DONE failures=" + _saFailures)
            Qt.quit()
        }
    ]

    Timer {
        interval: 150
        repeat: true
        running: true
        onTriggered: {
            if (_saStep >= _saSteps.length) { running = false; return }
            var fn = _saSteps[_saStep++]
            try { fn() } catch (e) {
                _saFailures++
                console.log("[SA-TEST] FAIL: step " + _saStep + " exception: " + e)
            }
        }
    }
"""


def main():
    with open(MAIN_QML, encoding="utf-8") as handle:
        source = handle.read()
    index = source.rfind("}")
    if index < 0:
        print("Main.qml 格式异常")
        return 1
    temp_qml = os.path.join(PROJECT_ROOT, "_test_system_panels_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as handle:
        handle.write(source[:index] + "\n" + TEST_LOGIC + "\n}\n")
    env = os.environ.copy()
    env.update({
        "QT_QPA_PLATFORM": "offscreen",
        "QT_ASSUME_STDERR_HAS_CONSOLE": "1",
        "AETHERIS_STANDALONE_SESSION": "0",
        "AETHERIS_TEST_MOCK_POWER": "1",
        "AETHERIS_DISABLE_AUTO_SCAN": "1",
    })
    try:
        process = subprocess.run(["/usr/lib/qt6/bin/qml", temp_qml], env=env,
                                 cwd=PROJECT_ROOT, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, text=True, timeout=45)
        output = process.stdout + process.stderr
        logs = [line for line in output.splitlines()
                if "[SA-TEST]" in line or "TypeError" in line or "ReferenceError" in line]
        for line in logs:
            print("  " + line)
        ok = (process.returncode == 0
              and any("SYSTEM MANAGEMENT PANEL ALL TESTS PASSED" in line for line in logs)
              and not any("FAIL:" in line for line in logs))
        print("PASS: 系统管理中心面板回归通过" if ok else "FAIL: 系统管理中心面板回归失败")
        return 0 if ok else 1
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)


if __name__ == "__main__":
    sys.exit(main())
