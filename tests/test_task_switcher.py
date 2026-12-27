#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 大屏后台多任务切换器与独立音量解耦验收 (test_task_switcher.py)

覆盖：
1. 空状态打开多任务覆盖层仅包含固定“返回首页”卡片，且底栏不包含音量控制入口；
2. 注入多个后台应用卡片后 ← / → 严格只切换卡片焦点；
3. ↑ / ↓ 与摇杆纵轴在多任务内不调音量、不切卡、不关卡片；
4. 多任务打开时调节音量/静音只驱动独立 VolumeOSD，不关闭多任务、不移动卡片焦点；
5. 多任务关闭时（主页）调节音量/静音只驱动独立 VolumeOSD，绝不打开/跳转多任务页面；
6. 按 X 触发平滑关闭卡片，按 B / closeOverlay 关闭覆盖层。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _tsStep: 0
    property int _tsFailures: 0
    property int _tsSavedVol: 0
    property bool _tsSavedMuted: false

    function _tsCheck(cond, msg) {
        if (cond) console.log("[TS-TEST] PASS: " + msg)
        else { _tsFailures++; console.log("[TS-TEST] FAIL: " + msg) }
    }

    function _tsHasActionId(actions, id) {
        for (var i = 0; i < actions.length; ++i) {
            if (String(actions[i].id) === id) return true
        }
        return false
    }

    property var _tsSteps: [
        function() {
            // 1. 初始关闭状态：在主页调音量绝不能打开多任务，只弹独立 OSD
            _tsCheck(!taskSwitcherOverlay.isOpen, "初始多任务覆盖层关闭")
            _tsSavedVol = volumeOSD.volume
            _tsSavedMuted = volumeOSD.isMuted
            rootWindow.gamepadService.volumeUp()
            _tsCheck(!taskSwitcherOverlay.isOpen, "主页音量加不打开多任务页面")
            _tsCheck(volumeOSD.isShowing, "主页音量加触发独立 VolumeOSD")
            rootWindow.gamepadService.volumeDown()
            _tsCheck(!taskSwitcherOverlay.isOpen, "主页音量减不打开多任务页面")
            rootWindow.gamepadService.mutePressed()
            _tsCheck(!taskSwitcherOverlay.isOpen, "主页静音不打开多任务页面")
            // 还原静音状态，避免影响后续测试断言
            if (volumeOSD.isMuted !== _tsSavedMuted) rootWindow.gamepadService.mutePressed()
            volumeOSD.hideOSD()
            rootWindow.showTaskSwitcher()
        },
        function() {
            _tsCheck(taskSwitcherOverlay.isOpen, "showTaskSwitcher 成功打开覆盖层")
            _tsCheck(taskSwitcherOverlay.cardModel.count === 1, "初始仅保留固定“返回首页”卡片")
            _tsCheck(!_tsHasActionId(taskSwitcherOverlay.actionBarActions, "multitaskVol"),
                     "多任务底栏已移除调音量入口")
            _tsCheck(!_tsHasActionId(taskSwitcherOverlay.actionBarActions, "mute"),
                     "多任务底栏已移除静音入口")
            _tsCheck(taskSwitcherOverlay.actionBarActions.length === 3,
                     "空状态多任务底栏仅输出 3 项操作提示（切应用/返回首页/返回）")
            _tsCheck(String(taskSwitcherOverlay.cardSurface).toLowerCase() === String(globalTheme.paperCard).toLowerCase(),
                     "卡片表面复用全局 theme.paperCard")
            taskSwitcherOverlay.closeOverlay()
        },
        function() {
            _tsCheck(!taskSwitcherOverlay.isOpen, "B/closeOverlay 无缝关闭覆盖层")
            // 2. 注入两张模拟应用卡片验证横向导航与独立音量
            taskSwitcherOverlay.tasks = [
                { pid: 1001, appId: "chromium.desktop", name: "Chromium", icon: "", isForeground: true, state: "running", startedAt: Math.floor(Date.now()/1000) - 90 },
                { pid: 1002, appId: "mpv.desktop", name: "mpv Player", icon: "", isForeground: false, state: "background", startedAt: Math.floor(Date.now()/1000) - 30 }
            ]
            // 双击 Guide 信号唤醒
            rootWindow.gamepadService.doubleGuide()
        },
        function() {
            _tsCheck(taskSwitcherOverlay.isOpen, "doubleGuide 成功唤醒多任务覆盖层")
            _tsCheck(taskSwitcherOverlay.cardModel.count === 3, "显示 1 张返回首页卡 + 2 张应用卡")
            _tsCheck(taskSwitcherOverlay.actionBarActions.length === 4,
                     "有应用卡片时多任务底栏输出 4 项提示（切应用/切换/结束应用/返回）")
            _tsCheck(taskSwitcherOverlay.currentIndex === 0, "默认聚焦第 0 张卡片")
            rootWindow.gamepadService.dpadRight()
            _tsCheck(taskSwitcherOverlay.currentIndex === 1, "D-Pad 右键切换至第 1 张卡片")
            rootWindow.gamepadService.dpadLeft()
            _tsCheck(taskSwitcherOverlay.currentIndex === 0, "D-Pad 左键切回第 0 张卡片")
            rootWindow.gamepadService.dpadRight()
            _tsCheck(taskSwitcherOverlay.currentIndex === 1, "切到第 1 张应用卡片用于后续断言")

            // 3. ↑ / ↓ 与摇杆纵轴不调音量、不关卡片、不移焦点
            volumeOSD.hideOSD()
            _tsSavedVol = volumeOSD.volume
            rootWindow.gamepadService.dpadUp()
            rootWindow.gamepadService.dpadDown()
            taskSwitcherOverlay.handleStick(0, -0.95)
            taskSwitcherOverlay.handleStick(0, 0.95)
            _tsCheck(!volumeOSD.isShowing, "多任务内 ↑/↓ 与摇杆纵轴不触发音量调节")
            _tsCheck(taskSwitcherOverlay.currentIndex === 1, "多任务内 ↑/↓ 不改变卡片焦点")
            _tsCheck(taskSwitcherOverlay.closingIndex === -1, "多任务内 ↑/↓ 不关闭卡片")

            // 4. 多任务内独立音量键：只触发 VolumeOSD，不关闭多任务、不移动焦点
            rootWindow.gamepadService.volumeUp()
            _tsCheck(taskSwitcherOverlay.isOpen, "多任务内音量加不关闭多任务")
            _tsCheck(taskSwitcherOverlay.currentIndex === 1, "多任务内音量加不移动卡片焦点")
            _tsCheck(volumeOSD.isShowing, "多任务内音量加触发独立 VolumeOSD")

            rootWindow.gamepadService.volumeDown()
            _tsCheck(taskSwitcherOverlay.isOpen, "多任务内音量减不关闭多任务")
            _tsCheck(taskSwitcherOverlay.currentIndex === 1, "多任务内音量减不移动卡片焦点")

            rootWindow.gamepadService.mutePressed()
            _tsCheck(taskSwitcherOverlay.isOpen, "多任务内静音不关闭多任务")
            _tsCheck(taskSwitcherOverlay.currentIndex === 1, "多任务内静音不移动卡片焦点")

            // 5. 按 X 关闭当前选中的应用卡片（索引 1）
            rootWindow.gamepadService.buttonX()
            _tsCheck(taskSwitcherOverlay.closingIndex === 1, "按 X 触发当前应用卡片向上滑出动画")
        },
        function() {
            // 等待 260ms 动画结束
        },
        function() {
            _tsCheck(taskSwitcherOverlay.cardModel.count === 2, "第一张应用卡动画后移除，剩余首页卡 + 1 张应用卡")
            taskSwitcherOverlay.closeOverlay()
        },
        function() {
            _tsCheck(!taskSwitcherOverlay.isOpen, "关闭覆盖层成功")
        }
    ]

    Timer {
        id: _tsDriver
        interval: 320
        repeat: true
        running: true
        onTriggered: {
            if (_tsStep >= _tsSteps.length) {
                stop()
                if (_tsFailures === 0) console.log("[TS-TEST] ALL TASK SWITCHER TESTS PASSED")
                else console.log("[TS-TEST] TASK SWITCHER TESTS FAILED: " + _tsFailures)
                Qt.quit()
                return
            }
            var fn = _tsSteps[_tsStep]
            _tsStep++
            try { fn() } catch (e) {
                _tsFailures++
                console.log("[TS-TEST] FAIL: step " + _tsStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()
    idx = original_qml.rfind("}")
    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_task_switcher_temp.qml")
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
                if "[TS-TEST]" in line or "[ERROR]" in line or "TypeError" in line or "ReferenceError" in line]
        passed = any("ALL TASK SWITCHER TESTS PASSED" in line for line in logs)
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
    print("      Aetheris 观澜 · Loran - 大屏后台多任务切换器专项验收      ")
    print("=" * 80)
    ok, logs = run_test_harness()
    for line in logs:
        print("  " + line)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 后台多任务切换器验收通过 (ALL PASSED)")
        return 0
    print("❌ 后台多任务切换器验收失败")
    return 1


if __name__ == "__main__":
    sys.exit(main())
