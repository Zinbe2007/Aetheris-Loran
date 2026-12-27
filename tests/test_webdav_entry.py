#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 文件应用 WebDAV 入口专项验收 (test_webdav_entry.py)

覆盖：
1. 文件应用侧边栏存在“网络位置 / WebDAV”一等条目；
2. 条目可被遥控器/手柄选中并打开既有 WebDavPanel；
3. 面板打开后焦点由面板接管，A/B 不穿透到文件列表；
4. 关闭面板后焦点回到打开前的侧边栏位置；
5. 提示栏使用 WebDAV 面板自己的操作描述，不显示文件页操作。

真实网络传输由 tests/test_webdav.cpp / test_webdav_integration.cpp 与
VM 中的真实服务器验收；本测试只验证 UI 集成与焦点。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _wdStep: 0
    property int _wdFailures: 0

    function _wdCheck(cond, msg) {
        if (cond) console.log("[WD-TEST] PASS: " + msg)
        else { _wdFailures++; console.log("[WD-TEST] FAIL: " + msg) }
    }

    function _wdMockBackend() {
        return {
            servers: [],
            entries: [],
            transfers: [],
            currentServerId: "",
            currentPath: "/",
            busy: false,
            loading: false,
            statusMessage: "",
            downloadRoot: "/tmp",
            homePath: "/tmp",
            setProfile: function(id) { this.profileId = String(id) },
            currentServer: function() { return null },
            connectServer: function(id) {},
            disconnectServer: function() {},
            testServer: function(id) {},
            saveServer: function(map) { return true },
            removeServer: function(id) { return true }
        }
    }

    property var _wdSteps: [
        function() {
            rootWindow.showFileManager()
        },
        function() {
            fileManagerPage.webDavBackend = _wdMockBackend()
            var entries = fileManagerPage.sidebarEntries
            var last = entries[entries.length - 1]
            _wdCheck(last && last.kind === "webdav", "侧边栏最后一项是 WebDAV 网络位置")
            _wdCheck(fileManagerPage.webDavEntryIndex === entries.length - 1,
                     "WebDAV 条目索引与侧边栏模型一致")
        },
        function() {
            // 从侧边栏用确认键打开
            fileManagerPage.selectedSidebarIndex = fileManagerPage.webDavEntryIndex
            fileManagerPage.focusSidebar()
            fileManagerPage.handleButtonA()
            _wdCheck(fileManagerPage.webDavPanelActive, "确认 WebDAV 条目后面板打开")
            _wdCheck(focusManager.isLayerOpen() || focusManager.ownsFocus(fileManagerPage),
                     "面板打开后焦点仍在文件页层级内")
        },
        function() {
            controllerActionBar.deviceType = "gamepad"
            var ids = []
            for (var i = 0; i < controllerActionBar.projected.length; ++i)
                ids.push(String(controllerActionBar.projected[i].id))
            _wdCheck(ids.indexOf("confirm") >= 0, "WebDAV 面板提供确认操作")
            _wdCheck(ids.indexOf("back") >= 0, "WebDAV 面板提供返回操作")
            _wdCheck(ids.indexOf("filterNext") < 0, "面板打开时不显示文件页筛选操作")
        },
        function() {
            // B 键必须由面板消费，不能穿透到文件页返回上级
            var before = fileService.currentPath
            gamepadService.simulateButton("B")
            _wdCheck(fileService.currentPath === before, "B 键不会穿透面板返回文件目录")
        },
        function() {
            fileManagerPage.closeWebDavPanel()
        },
        function() {
            _wdCheck(!fileManagerPage.webDavPanelActive, "关闭后 WebDAV 面板不再激活")
            _wdCheck(fileManagerPage.activeSection === "sidebar",
                     "关闭后焦点回到侧边栏而不是文件网格")
            _wdCheck(fileManagerPage.selectedSidebarIndex === fileManagerPage.webDavEntryIndex,
                     "关闭后仍停留在 WebDAV 条目")
        },
        function() {
            rootWindow.showHome()
        }
    ]

    Timer {
        id: _wdDriver
        interval: 320
        repeat: true
        running: true
        onTriggered: {
            if (_wdStep >= _wdSteps.length) {
                stop()
                if (_wdFailures === 0) console.log("[WD-TEST] ALL WEBDAV ENTRY TESTS PASSED")
                else console.log("[WD-TEST] WEBDAV ENTRY TESTS FAILED: " + _wdFailures)
                Qt.quit()
                return
            }
            var fn = _wdSteps[_wdStep]
            _wdStep++
            try { fn() } catch (e) {
                _wdFailures++
                console.log("[WD-TEST] FAIL: step " + _wdStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()
    idx = original_qml.rfind("}")
    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_webdav_entry_temp.qml")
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
                if "[WD-TEST]" in line or "[ERROR]" in line or "TypeError" in line]
        passed = any("ALL WEBDAV ENTRY TESTS PASSED" in line for line in logs)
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
    print("      Aetheris 观澜 · Loran - 文件应用 WebDAV 入口专项验收      ")
    print("=" * 80)
    ok, logs = run_test_harness()
    for line in logs:
        print("  " + line)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 WebDAV 文件应用入口验收通过 (ALL PASSED)")
        return 0
    print("❌ WebDAV 文件应用入口验收失败")
    return 1


if __name__ == "__main__":
    sys.exit(main())
