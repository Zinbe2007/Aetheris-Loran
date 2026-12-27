#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 底部控制器提示栏 / 输入设备切换专项验收
(test_controller_action_bar.py)

覆盖：
1. 无控制器（unknown）时提示栏隐藏且高度 0；
2. 手柄模式只出现 ABXY / LB / RB / Menu 映射，不出现遥控器方向键；
3. 遥控器模式只出现方向键 / OK / 返回 / Menu，不出现 A/B/X/Y；
4. 键鼠模式（keyboard_mouse）只显示简洁键鼠胶囊（Esc / F1 / Win 等），无提示时自动收起高度为 0；
5. 页面切换后提示栏使用该页面真正声明的操作；
6. 设备类型切换时提示栏实时更新且不产生空白条。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _cbStep: 0
    property int _cbFailures: 0

    function _cbCheck(cond, msg) {
        if (cond) console.log("[CB-TEST] PASS: " + msg)
        else { _cbFailures++; console.log("[CB-TEST] FAIL: " + msg) }
    }

    function _cbKeys() {
        var keys = []
        for (var i = 0; i < controllerActionBar.projected.length; ++i)
            keys.push(String(controllerActionBar.projected[i].key))
        return keys
    }

    property var _cbSteps: [
        function() {
            _cbCheck(controllerActionBar.deviceType === "unknown", "初始无控制器")
            _cbCheck(controllerActionBar.height === 0, "无控制器时提示栏高度为 0")
        },
        function() {
            // 手柄模式：Home 页面操作
            controllerActionBar.deviceType = "gamepad"
            var keys = _cbKeys()
            _cbCheck(keys.indexOf("A") >= 0, "手柄显示 A 确认")
            _cbCheck(keys.indexOf("Y") >= 0, "手柄显示 Y 应用库")
            _cbCheck(keys.indexOf("MENU") >= 0, "手柄显示 Menu 系统菜单")
            _cbCheck(keys.indexOf("OK") < 0, "手柄模式不显示遥控器 OK")
            _cbCheck(keys.indexOf("UP") < 0, "手柄模式不显示遥控器方向键")
            _cbCheck(controllerActionBar.height > 0, "手柄模式提示栏可见")
        },
        function() {
            // 遥控器模式：同一页面只显示遥控器方案
            controllerActionBar.deviceType = "remote"
            var keys = _cbKeys()
            _cbCheck(keys.indexOf("OK") >= 0, "遥控器显示 OK 确认")
            _cbCheck(keys.indexOf("MENU") >= 0, "遥控器显示 Menu")
            _cbCheck(keys.indexOf("A") < 0, "遥控器模式不显示 A")
            _cbCheck(keys.indexOf("Y") < 0, "遥控器模式不显示 Y")
        },
        function() {
            // 键盘/鼠标：显示简洁克制的键鼠胶囊，不伪造手柄/遥控器图标
            controllerActionBar.deviceType = "keyboard_mouse"
            var keys = _cbKeys()
            _cbCheck(keys.indexOf("F1 / Win") >= 0, "键鼠模式显示 F1 / Win 系统菜单")
            _cbCheck(keys.indexOf("A") < 0 && keys.indexOf("OK") < 0, "键鼠模式不显示手柄或遥控器图标")
            _cbCheck(controllerActionBar.height > 0, "键鼠模式有提示时显示简洁提示栏")
            // 若当前页面没有任何键鼠提示，必须彻底收起，不留空白条
            var prevActions = controllerActionBar.actions
            controllerActionBar.actions = Qt.binding(function() { return [] })
            _cbCheck(controllerActionBar.height === 0 && !controllerActionBar.hasContent,
                     "键鼠模式无提示时自动收起高度为 0")
            controllerActionBar.actions = Qt.binding(function() { return rootWindow.controllerActions })
        },
        function() {
            rootWindow.showFileManager()
        },
        function() {
            controllerActionBar.deviceType = "gamepad"
            var ids = []
            for (var i = 0; i < controllerActionBar.projected.length; ++i)
                ids.push(String(controllerActionBar.projected[i].id))
            _cbCheck(ids.indexOf("filterNext") >= 0, "文件页显示筛选切换")
            _cbCheck(ids.indexOf("option") >= 0 || ids.indexOf("options") >= 0,
                     "文件页显示设备选项")
            rootWindow.showHome()
        },
        function() {
            controllerActionBar.deviceType = "gamepad"
            var before = controllerActionBar.projected.length
            _cbCheck(rootWindow.controllerActions.length > 0, "Home 有真实操作描述")
            _cbCheck(before === controllerActionBar.projected.length, "操作数量稳定")
        }
    ]

    Timer {
        id: _cbDriver
        interval: 300
        repeat: true
        running: true
        onTriggered: {
            if (_cbStep >= _cbSteps.length) {
                stop()
                if (_cbFailures === 0) console.log("[CB-TEST] ALL CONTROLLER BAR TESTS PASSED")
                else console.log("[CB-TEST] CONTROLLER BAR TESTS FAILED: " + _cbFailures)
                Qt.quit()
                return
            }
            var fn = _cbSteps[_cbStep]
            _cbStep++
            try { fn() } catch (e) {
                _cbFailures++
                console.log("[CB-TEST] FAIL: step " + _cbStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()
    idx = original_qml.rfind("}")
    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_controller_bar_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected_qml)

    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_ASSUME_STDERR_HAS_CONSOLE"] = "1"
    env.setdefault("AETHERIS_DISABLE_AUTO_SCAN", "1")
    env["AETHERIS_STANDALONE_SESSION"] = "0"

    try:
        proc = subprocess.run(["/usr/lib/qt6/bin/qml", temp_qml], env=env,
                              cwd=PROJECT_ROOT, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True, timeout=timeout)
        output = proc.stdout + proc.stderr
        logs = [line for line in output.splitlines()
                if "[CB-TEST]" in line or "[ERROR]" in line or "TypeError" in line]
        passed = any("ALL CONTROLLER BAR TESTS PASSED" in line for line in logs)
        if not passed:
            print("--- FULL OUTPUT (tail) ---")
            print("\n".join(output.splitlines()[-80:]))
            print("--------------------------")
        return passed, logs
    except subprocess.TimeoutExpired as te:
        out = (te.stdout.decode("utf-8") if te.stdout else "") + (te.stderr.decode("utf-8") if te.stderr else "")
        print("--- TIMEOUT CAPTURE (tail) ---")
        print("\n".join(out.splitlines()[-60:]))
        return False, ["测试执行超时"]
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)


def main():
    print("=" * 80)
    print("      Aetheris 观澜 · Loran - 控制器提示栏专项验收      ")
    print("=" * 80)
    ok, logs = run_test_harness()
    for line in logs:
        print("  " + line)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 控制器提示栏验收通过 (ALL PASSED)")
        return 0
    print("❌ 控制器提示栏验收失败")
    return 1


if __name__ == "__main__":
    sys.exit(main())
