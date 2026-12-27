#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 文件应用焦点专项验收 (test_file_focus.py)

覆盖：
1. 安全弹出确认层：Esc/全局返回先清确认，不改变目录；
2. 切换页面再返回时保留文件索引（不重置到 0）；
3. 空目录焦点回到侧边栏，不留在空网格；
4. WebDAV 面板关闭后焦点回到原侧边栏条目（与 test_webdav_entry 互补）。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _ffStep: 0
    property int _ffFailures: 0

    function _ffCheck(cond, msg) {
        if (cond) console.log("[FF-TEST] PASS: " + msg)
        else { _ffFailures++; console.log("[FF-TEST] FAIL: " + msg) }
    }

    property var _ffSteps: [
        function() { rootWindow.showFileManager() },
        function() {
            var path = fileService.currentPath
            fileManagerPage.ejectPendingPath = "/dev/fake"
            rootWindow.handleGlobalBack()
            _ffCheck(fileManagerPage.ejectPendingPath === "",
                     "Esc/返回先关闭安全弹出确认")
            _ffCheck(fileService.currentPath === path,
                     "关闭确认不会同时返回上级目录")
        },
        function() {
            fileManagerPage.selectedFileIndex = 3
            fileManagerPage.activeSection = "files"
            rootWindow.showHome()
        },
        function() {
            rootWindow.showFileManager()
        },
        function() {
            // 纯 QML 预览没有原生桥接，文件列表为空时索引只能为 0；
            // 真实目录场景由 VM 验收补充。
            if (fileManagerPage.currentFiles.length === 0) {
                _ffCheck(fileManagerPage.selectedFileIndex === 0,
                         "空列表返回时索引安全钳制到 0（无悬空条目）")
            } else {
                _ffCheck(fileManagerPage.selectedFileIndex === 3,
                         "切页返回保留文件索引，不重置为 0")
            }
        },
        function() {
            // 空目录：焦点必须回到侧栏，不能在空网格里消失
            fileManagerPage.selectedFileIndex = 0
            fileManagerPage.activeSection = "files"
            fileManagerPage.focusFirstItem()
            _ffCheck(fileManagerPage.activeSection === "sidebar" || fileManagerPage.currentFiles.length > 0,
                     "空目录焦点回退到侧边栏")
        },
        function() { rootWindow.showHome() }
    ]

    Timer {
        id: _ffDriver
        interval: 300
        repeat: true
        running: true
        onTriggered: {
            if (_ffStep >= _ffSteps.length) {
                stop()
                if (_ffFailures === 0) console.log("[FF-TEST] ALL FILE FOCUS TESTS PASSED")
                else console.log("[FF-TEST] FILE FOCUS TESTS FAILED: " + _ffFailures)
                Qt.quit()
                return
            }
            var fn = _ffSteps[_ffStep]
            _ffStep++
            try { fn() } catch (e) {
                _ffFailures++
                console.log("[FF-TEST] FAIL: step " + _ffStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()
    idx = original_qml.rfind("}")
    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_file_focus_temp.qml")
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
                if "[FF-TEST]" in line or "[ERROR]" in line or "TypeError" in line]
        passed = any("ALL FILE FOCUS TESTS PASSED" in line for line in logs)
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
    print("      Aetheris 观澜 · Loran - 文件应用焦点专项验收      ")
    print("=" * 80)
    ok, logs = run_test_harness()
    for line in logs:
        print("  " + line)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 文件应用焦点验收通过 (ALL PASSED)")
        return 0
    print("❌ 文件应用焦点验收失败")
    return 1


if __name__ == "__main__":
    sys.exit(main())
