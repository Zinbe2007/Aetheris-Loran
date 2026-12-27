#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 10-foot 遥控器全页面操作验收 (test_ten_foot_remote.py)

不使用鼠标、不依赖 Tab 键，通过页面公开的遥控器路由函数和 GamepadService
语义信号，逐页验证：
1. 设置页三级导航、全屏选择/确认/信息弹窗的焦点接管与恢复；
2. 影视页侧栏/内容/二级菜单/详情弹窗的方向键闭环；
3. 音乐页登录与播放队列覆盖层的打开、导航、返回；
4. 文件页侧栏/文件网格切换与 LB/RB 分类过滤；
5. 所有页面返回后仍由当前页面持有 activeFocus。
"""

import os
import sys
import subprocess

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _trStep: 0
    property int _trFailures: 0
    property string _trChoiceResult: ""
    property string _trInputResult: ""
    property bool _trConfirmApplied: false

    function _trCheck(cond, msg) {
        if (cond) {
            console.log("[TR-TEST] PASS: " + msg)
        } else {
            _trFailures++
            console.log("[TR-TEST] FAIL: " + msg)
        }
    }

    function _trOwns(page) {
        return focusManager.ownsFocus(page)
    }

    property var _trSteps: [
        // -----------------------------------------------------------------
        // 设置页：三级导航 + 弹窗焦点
        // -----------------------------------------------------------------
        function() {
            rootWindow.showSettings()
        },
        function() {
            _trCheck(rootWindow.currentView === "settings" && _trOwns(settingsPage),
                     "设置页进入后持有焦点")
            _trCheck(settingsPage.activePane === "categories", "设置页默认焦点在分类栏")
            settingsPage.selectCategory(1)
            settingsPage.focusSubCategories()
        },
        function() {
            _trCheck(settingsPage.activePane === "subcategories",
                     "设置页 Right 进入子菜单")
            settingsPage.focusSettings()
        },
        function() {
            _trCheck(settingsPage.activePane === "settings", "设置页确认进入设置项")
            _trCheck(settingsPage.collectNavRows().length > 0, "当前子菜单存在可聚焦设置项")
            settingsPage.openChoice("测试选择", "验证选择器方向键与确认",
                                    ["选项 A", "选项 B"], 0,
                                    function(opt) { _trChoiceResult = opt.label })
        },
        function() {
            _trCheck(settingsPage.modalMode === "choice", "选择器弹窗已打开")
            settingsPage.handleDpadDown()
            _trCheck(settingsPage.choiceIndex === 1, "选择器 Down 切换到第二项")
            settingsPage.handleButtonA()
        },
        function() {
            _trCheck(settingsPage.modalMode === "", "选择器确认后关闭")
            _trCheck(_trChoiceResult === "选项 B", "选择器回传正确选项")
            _trCheck(_trOwns(settingsPage), "选择器关闭后设置页重新持有焦点")
            settingsPage.openConfirm("测试确认", "验证确认框左右切换与返回关闭",
                                     "确定", false, function() { _trConfirmApplied = true })
        },
        function() {
            _trCheck(settingsPage.modalMode === "confirm", "确认框已打开")
            settingsPage.handleDpadRight()
            _trCheck(settingsPage.confirmIndex === 1, "确认框 Right 聚焦确认按钮")
            settingsPage.handleBack()
        },
        function() {
            _trCheck(settingsPage.modalMode === "", "确认框返回键关闭")
            _trCheck(!_trConfirmApplied, "返回关闭确认框不会误触发确认动作")
            _trCheck(_trOwns(settingsPage), "确认框关闭后恢复设置页焦点")
            settingsPage.openInfo("信息面板", "诊断日志内容\n".repeat(40), true)
        },
        function() {
            _trCheck(settingsPage.modalMode === "info", "信息面板已打开")
            settingsPage.handleDpadDown()
            settingsPage.handleDpadDown()
            _trCheck(settingsPage.modalMode === "info", "信息面板方向键滚动不丢焦点")
            settingsPage.handleBack()
        },
        function() {
            _trCheck(settingsPage.modalMode === "", "信息面板返回键关闭")
            settingsPage.openInput("测试输入", "验证遥控器进入输入面板", "abc", false, true,
                                   function(value) { _trInputResult = value })
        },
        function() {
            _trCheck(settingsPage.modalMode === "input", "设置输入弹窗已打开")
            _trCheck(inputService.isOpen(), "确认键进入大屏输入面板")
            inputService.close(true)
        },
        function() {
            _trCheck(settingsPage.modalMode === "", "输入面板确认后关闭输入弹窗")
            _trCheck(!inputService.isOpen(), "输入面板已关闭")
            _trCheck(_trInputResult === "abc", "输入值回传给设置页")
            _trCheck(_trOwns(settingsPage), "输入结束后设置页恢复焦点")
            rootWindow.navigateBack()
        },
        function() {
            _trCheck(rootWindow.currentView === "home", "设置页返回 Home")
        },

        // -----------------------------------------------------------------
        // 影视页：侧栏 → 内容 → 二级菜单 / 详情弹窗
        // -----------------------------------------------------------------
        function() {
            rootWindow.showMediaCenter()
        },
        function() {
            _trCheck(rootWindow.currentView === "media" && _trOwns(mediaCenterPage),
                     "影视页进入后持有焦点")
            mediaCenterPage.activeSection = "sidebar"
            mediaCenterPage.selectedSidebarIndex = 0
            mediaCenterPage.handleDpadRight()
        },
        function() {
            _trCheck(mediaCenterPage.activeSection === "content",
                     "影视页 Right 从侧栏进入内容区")
            mediaCenterPage.handleButtonX()
        },
        function() {
            _trCheck(mediaCenterPage.isSubmenuOpen, "影视二级菜单通过菜单键打开")
            var before = mediaCenterPage.submenuIndex
            mediaCenterPage.handleDpadDown()
            _trCheck(mediaCenterPage.submenuIndex !== before, "影视二级菜单 Down 可导航")
            mediaCenterPage.handleBack()
        },
        function() {
            _trCheck(!mediaCenterPage.isSubmenuOpen, "影视二级菜单返回键关闭")
            _trCheck(_trOwns(mediaCenterPage), "影视二级菜单关闭后焦点回到页面")
            mediaCenterPage.activeSection = "content"
            mediaCenterPage.handleDpadUp()
            _trCheck(mediaCenterPage.activeSection === "content", "影视内容区 Up 不会进入已移除的 hero 死焦点")
            mediaCenterPage.restoreFocusContext({ section: "hero", sidebarIndex: 0, itemIndex: 0 })
            _trCheck(mediaCenterPage.activeSection !== "hero", "恢复旧 hero 上下文时不会落入死焦点")
            mediaCenterPage.isInfoModalOpen = true
        },
        function() {
            _trCheck(mediaCenterPage.isInfoModalOpen, "影视详情弹窗已打开")
            mediaCenterPage.handleBack()
        },
        function() {
            _trCheck(!mediaCenterPage.isInfoModalOpen, "影视详情弹窗返回键关闭")
            _trCheck(_trOwns(mediaCenterPage), "影视详情弹窗关闭后焦点回到页面")
            rootWindow.navigateBack()
        },
        function() {
            _trCheck(rootWindow.currentView === "home", "影视页返回 Home")
        },

        // -----------------------------------------------------------------
        // 音乐页：登录 / 队列覆盖层
        // -----------------------------------------------------------------
        function() {
            rootWindow.showMusic()
        },
        function() {
            _trCheck(rootWindow.currentView === "music" && _trOwns(musicPage),
                     "音乐页进入后持有焦点")
            musicPage.openDirs()
        },
        function() {
            _trCheck(musicPage.dirsOpen, "音乐目录管理层打开")
            var before = musicPage.dirsFocusIndex
            musicPage.handleDpadDown()
            _trCheck(musicPage.dirsFocusIndex !== before, "音乐目录管理层 Down 可导航")
            musicPage.handleDpadLeft()
            _trCheck(musicPage.dirsOpen, "音乐目录管理层 Left 不误关闭")
            musicPage.handleBack()
        },
        function() {
            _trCheck(!musicPage.dirsOpen, "音乐目录管理层返回键关闭")
            _trCheck(_trOwns(musicPage), "音乐目录管理层关闭后焦点回到页面")
            musicPage.openQueue()
        },
        function() {
            _trCheck(musicPage.queueOpen, "音乐播放队列打开")
            musicPage.handleDpadDown()
            _trCheck(musicPage.queueOpen, "队列 Down 导航后保持打开")
            musicPage.handleBack()
        },
        function() {
            _trCheck(!musicPage.queueOpen, "音乐播放队列返回键关闭")
            _trCheck(_trOwns(musicPage), "队列关闭后焦点回到页面")
            rootWindow.navigateBack()
        },
        function() {
            _trCheck(rootWindow.currentView === "home", "音乐页返回 Home")
        },

        // -----------------------------------------------------------------
        // 文件页：侧栏 / 文件网格 / 分类过滤
        // -----------------------------------------------------------------
        function() {
            rootWindow.showFileManager()
        },
        function() {
            _trCheck(rootWindow.currentView === "files" && _trOwns(fileManagerPage),
                     "文件页进入后持有焦点")
            fileManagerPage.focusSidebar()
            fileManagerPage.handleDpadRight()
        },
        function() {
            if (fileManagerPage.currentFiles.length > 0) {
                _trCheck(fileManagerPage.activeSection === "files",
                         "文件页 Right 从侧栏进入文件网格")
                var before = fileManagerPage.selectedFileIndex
                fileManagerPage.handleDpadRight()
                _trCheck(fileManagerPage.selectedFileIndex >= before,
                         "文件网格 Right 可移动，越界时安全停靠")
            } else {
                _trCheck(fileManagerPage.activeSection === "sidebar",
                         "空目录时焦点安全停留在侧栏")
            }
            var beforeFilter = fileService.activeCategory
            fileManagerPage.cycleFilter(1)
            _trCheck(fileService.activeCategory !== beforeFilter,
                     "文件页 LB/RB 可切换媒体分类")
            _trCheck(_trOwns(fileManagerPage), "文件分类切换后页面仍持有焦点")
            rootWindow.navigateBack()
        },
        function() {
            _trCheck(rootWindow.currentView === "home", "文件页返回 Home")
        },

        // -----------------------------------------------------------------
        // 播放器：遥控器语义键
        // -----------------------------------------------------------------
        function() {
            rootWindow.showPlayer()
        },
        function() {
            _trCheck(rootWindow.currentView === "player" && _trOwns(videoPlayerPage),
                     "播放器进入后持有焦点")
            videoPlayerPage.seekBy(10)
            videoPlayerPage.changeVolume(5)
            videoPlayerPage.focusDefaultFocus()
            _trCheck(_trOwns(videoPlayerPage), "播放器播控操作后焦点不丢失")
            rootWindow.navigateBack()
        },
        function() {
            _trCheck(rootWindow.currentView !== "player", "播放器返回上一级视图")
            _trCheck(homeView.focus === true || rootWindow.currentView === "home",
                     "播放器退出后 Shell 焦点仍可控")
        }
    ]

    Timer {
        id: _trDriver
        interval: 300
        repeat: true
        running: true
        onTriggered: {
            if (_trStep >= _trSteps.length) {
                stop()
                if (_trFailures === 0) {
                    console.log("[TR-TEST] ALL TEN-FOOT REMOTE TESTS PASSED")
                } else {
                    console.log("[TR-TEST] TEN-FOOT REMOTE TESTS FAILED: " + _trFailures)
                }
                Qt.quit()
                return
            }
            var fn = _trSteps[_trStep]
            _trStep++
            try {
                fn()
            } catch (e) {
                _trFailures++
                console.log("[TR-TEST] FAIL: step " + _trStep + " exception: " + e)
            }
        }
    }
"""


def run_test(timeout=40):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()

    idx = original_qml.rfind("}")
    if idx == -1:
        return False, ["Main.qml 格式异常"]

    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_ten_foot_remote_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected_qml)

    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_ASSUME_STDERR_HAS_CONSOLE"] = "1"
    env["AETHERIS_STANDALONE_SESSION"] = "0"
    env["AETHERIS_TEST_MOCK_POWER"] = "1"
    env["AETHERIS_MUSIC_BACKGROUND"] = "0"

    cmd = ["/usr/lib/qt6/bin/qml", temp_qml]
    try:
        proc = subprocess.run(cmd, env=env, cwd=PROJECT_ROOT,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, timeout=timeout)
        output = proc.stdout + proc.stderr
        logs = [line for line in output.splitlines()
                if "[TR-TEST]" in line or "[ERROR]" in line or "TypeError" in line]
        passed = any("ALL TEN-FOOT REMOTE TESTS PASSED" in line for line in logs)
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
    print("      Aetheris 观澜 · Loran - 10-foot 遥控器全页面操作验收      ")
    print("=" * 80)
    ok, logs = run_test()
    for line in logs:
        print("  " + line)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 10-foot 遥控器全页面操作验收通过 (ALL PASSED)")
        print("=" * 80)
        return 0
    print("❌ 10-foot 遥控器全页面操作验收失败")
    print("=" * 80)
    return 1


if __name__ == "__main__":
    sys.exit(main())