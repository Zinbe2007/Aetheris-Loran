#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 统一 FocusManager 专项验收 (test_focus_manager.py)
覆盖：
1. 页面 focus 绑定不再被命令式赋值破坏（访问过的页面不残留 focus=true）；
2. 页面切换历史：返回时恢复精确焦点，而非固定首页槽位；
3. 外部应用启动请求即捕获焦点，启动失败仍能精确恢复；
4. 外部应用退出后恢复原页面 / 原控件；
5. 焦点逃逸自愈恢复到最近一次有效焦点，而非页面默认焦点；
6. 全局弹窗打开/关闭的焦点陷阱与精确恢复；
7. 各页面首次进入都有明确默认焦点；
8. 动态扩展视图纳入统一焦点管理；
9. 损坏上下文的安全回退。
"""

import os
import re
import sys
import subprocess

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

TEST_LOGIC = r"""
    property int _fmStep: 0
    property int _fmFailures: 0
    property int _fmExpectedDrawerIndex: 0

    function _fmCheck(cond, msg) {
        if (cond) {
            console.log("[FM-TEST] PASS: " + msg)
        } else {
            _fmFailures++
            console.log("[FM-TEST] FAIL: " + msg)
        }
    }

    function _fmOwns(page) {
        return focusManager.ownsFocus(page)
    }

    property var _fmSteps: [
        function() {
            // 纯 QML 预览没有 NativeMediaEngine；本套件验证的是焦点状态机，
            // 显式注入两条测试影片作为 fixture（不是产品默认片单）。
            if (homeView.movieModel.count === 0) {
                mediaService.nativeEngine = {
                    mediaList: [
                        { id: "fm-test-1", title: "焦点测试影片一", filePath: "/tmp/aetheris-fm-1.mp4",
                          type: "movie", year: "2026", resolution: "1080p", duration: "90 分钟" },
                        { id: "fm-test-2", title: "焦点测试影片二", filePath: "/tmp/aetheris-fm-2.mp4",
                          type: "movie", year: "2025", resolution: "4K", duration: "120 分钟" }
                    ],
                    previewClips: [],
                    playMedia: function() { return true }
                }
                homeView.syncMovieModel()
            }
            _fmCheck(rootWindow.currentView === "home", "初始视图为 home")
            _fmCheck(homeView.isDockFocused, "首次加载默认焦点在 Dock")
            homeView.selectedIndex = 2
            homeView.focusDock()
            var ctx = focusManager.captureContext("home")
            focusManager.restoreContext(ctx)
            _fmCheck(homeView.selectedIndex === 2 && homeView.isDockFocused,
                     "Home 精确恢复 Dock 索引 2")
        },
        function() {
            rootWindow.showDrawer()
        },
        function() {
            _fmCheck(rootWindow.currentView === "drawer" && _fmOwns(appDrawerPage),
                     "进入抽屉后焦点属于抽屉")
            _fmCheck(appDrawerPage.isGridFocused, "抽屉默认焦点在应用网格")
            rootWindow.showHome()
        },
        function() {
            _fmCheck(rootWindow.currentView === "home" && homeView.selectedIndex === 2 && homeView.isDockFocused,
                     "抽屉返回 Home 恢复原 Dock 索引 2")
            rootWindow.showMediaCenter()
        },
        function() {
            _fmCheck(rootWindow.currentView === "media" && _fmOwns(mediaCenterPage),
                     "影视页首次进入获得焦点")
            mediaCenterPage.activeSection = "sidebar"
            mediaCenterPage.selectedSidebarIndex = 2
            rootWindow.navigateBack()
        },
        function() {
            _fmCheck(rootWindow.currentView === "home" && homeView.selectedIndex === 2 && homeView.isDockFocused,
                     "影视返回恢复进入前的 Dock 索引 2")
            homeView.selectedIndex = 4
            homeView.focusDock()
            rootWindow.showDrawer()
        },
        function() {
            appDrawerPage.activeCategoryIndex = 0
            appDrawerPage.focusFirstApp()
            appDrawerPage.restoreFocusContext({
                section: "grid", activeCategoryIndex: 0, gridIndex: 3
            })
            _fmExpectedDrawerIndex = appDrawerPage.currentGridIndex
            _fmCheck(_fmOwns(appDrawerPage) && appDrawerPage.isGridFocused,
                     "抽屉网格获得焦点（准备进入设置）")
            rootWindow.showSettings()
        },
        function() {
            _fmCheck(rootWindow.currentView === "settings" && _fmOwns(settingsPage),
                     "设置页获得焦点")
            rootWindow.navigateBack()
        },
        function() {
            _fmCheck(rootWindow.currentView === "drawer", "设置返回抽屉")
            _fmCheck(appDrawerPage.activeCategoryIndex === 0,
                     "设置返回恢复抽屉分类 0")
            _fmCheck(appDrawerPage.currentGridIndex === _fmExpectedDrawerIndex,
                     "设置返回恢复抽屉精确磁贴索引 " + _fmExpectedDrawerIndex)
            _fmCheck(appDrawerPage.isGridFocused, "设置返回后焦点仍由抽屉网格持有")
            // 启动失败：launch() 同步发出 appLaunchRequested，先捕获焦点再失败
            appService.launch("test_fail", "nonexistent_app.desktop", "test_fail", "失败应用")
        },
        function() {
            _fmCheck(rootWindow.currentView === "drawer", "启动失败后仍在抽屉")
            _fmCheck(appDrawerPage.currentGridIndex === _fmExpectedDrawerIndex,
                     "启动失败后磁贴索引仍为 " + _fmExpectedDrawerIndex)
            _fmCheck(appDrawerPage.isGridFocused, "启动失败后焦点回到抽屉网格")
            rootWindow.showHome()
        },
        function() {
            homeView.selectedIndex = 1
            homeView.focusDock()
            rootWindow.showMusic()
        },
        function() {
            musicPage.activeSection = "sidebar"
            musicPage.selectedSidebarIndex = 2
            musicPage.selectedItemIndex = 1
            _fmCheck(rootWindow.currentView === "music" && _fmOwns(musicPage),
                     "音乐页获得焦点")
            rootWindow.saveCurrentFocusContext()
            appService.appExited("fm_music_app", 0)
            rootWindow.restoreSavedFocus()
        },
        function() {
            _fmCheck(rootWindow.currentView === "music", "外部应用退出后回到音乐页")
            _fmCheck(musicPage.selectedSidebarIndex === 2 && musicPage.activeSection === "sidebar",
                     "音乐页精确恢复侧栏索引与分区")
            _fmCheck(_fmOwns(musicPage), "音乐页重新持有 activeFocus")
            rootWindow.navigateBack()
        },
        function() {
            _fmCheck(rootWindow.currentView === "home" && homeView.selectedIndex === 1,
                     "音乐返回恢复 Home 索引 1")
            homeView.selectedIndex = 2
            homeView.focusDock()
            focusManager.rememberContext("home")
        },
        function() {
            // 模拟隐藏浮层/控件抢占焦点（异步回调等），验证焦点逃逸自愈
            if (musicPage) musicPage.forceActiveFocus()
            else powerDialog.forceActiveFocus()
        },
        function() {
            _fmCheck(rootWindow.currentView === "home", "焦点逃逸自愈不切换页面")
            _fmCheck(homeView.isDockFocused && homeView.selectedIndex === 2,
                     "焦点逃逸自愈恢复到最近 Dock 索引 2（而非默认 0）")
            homeView.selectedIndex = 3
            homeView.focusDock()
            focusManager.rememberContext("home")
            rootWindow.showSystemMenu()
        },
        function() {
            _fmCheck(powerDialog.isOpen, "系统菜单已打开")
            _fmCheck(_fmOwns(powerDialog), "系统菜单持有焦点（焦点陷阱）")
            powerDialog.closeDialog()
        },
        function() {
            _fmCheck(!powerDialog.isOpen, "系统菜单已关闭")
            _fmCheck(rootWindow.currentView === "home" && homeView.isDockFocused,
                     "系统菜单关闭后 Home 重新持有焦点")
            _fmCheck(homeView.selectedIndex === 3, "系统菜单关闭后恢复 Dock 索引 3")
            _fmCheck(!_fmOwns(powerDialog), "系统菜单不再持有焦点")
        },
        function() {
            rootWindow.showDrawer()
        },
        function() {
            _fmCheck(rootWindow.currentView === "drawer" && _fmOwns(appDrawerPage),
                     "抽屉页面默认焦点有效")
            rootWindow.showMediaCenter()
        },
        function() {
            _fmCheck(rootWindow.currentView === "media" && _fmOwns(mediaCenterPage),
                     "影视页面默认焦点有效")
            rootWindow.showMusic()
        },
        function() {
            _fmCheck(rootWindow.currentView === "music" && _fmOwns(musicPage),
                     "音乐页面默认焦点有效")
            rootWindow.showFileManager()
        },
        function() {
            _fmCheck(rootWindow.currentView === "files" && _fmOwns(fileManagerPage),
                     "文件页面默认焦点有效")
            rootWindow.showSettings()
        },
        function() {
            _fmCheck(rootWindow.currentView === "settings" && _fmOwns(settingsPage),
                     "设置页面默认焦点有效")
            // 访问过所有页面后回到 Home，验证没有页面残留 focus=true
            rootWindow.showHome()
        },
        function() {
            _fmCheck(rootWindow.currentView === "home" && _fmOwns(homeView), "最终回到 Home")
            _fmCheck(homeView.focus === true, "Home 页面 focus 为 true")
            _fmCheck(!appDrawerPage || appDrawerPage.focus === false, "抽屉页面未残留 focus=true")
            _fmCheck(!settingsPage || settingsPage.focus === false, "设置页面未残留 focus=true")
            _fmCheck(!mediaCenterPage || mediaCenterPage.focus === false, "影视页面未残留 focus=true")
            _fmCheck(!musicPage || musicPage.focus === false, "音乐页面未残留 focus=true")
            _fmCheck(!fileManagerPage || fileManagerPage.focus === false, "文件页面未残留 focus=true")
            _fmCheck(!videoPlayerPage || videoPlayerPage.focus === false, "播放器页面未残留 focus=true")

            homeView.selectedIndex = 1
            homeView.focusDock()
            shellInterface.registerView("focusProbe", "tests/fixtures/FocusProbeView.qml", { title: "Focus Probe" })
            rootWindow.navigateToView("focusProbe")
        },
        function() {
            var probe = focusManager.pageFor("focusProbe")
            _fmCheck(rootWindow.currentView === "focusProbe", "动态扩展视图路由成功")
            _fmCheck(!!probe, "动态扩展视图已注册到 FocusManager")
            _fmCheck(!!probe && _fmOwns(probe), "动态扩展视图持有 activeFocus")
            if (probe) {
                probe.focusIndex = 0
                gamepadService.dpadRight()
                _fmCheck(probe.focusIndex === 1, "动态扩展视图接收手柄 D-Pad Right")
                gamepadService.dpadLeft()
                _fmCheck(probe.focusIndex === 0, "动态扩展视图接收手柄 D-Pad Left")
                probe.activationCount = 0
                gamepadService.simulateButton("A")
                _fmCheck(probe.activationCount === 1, "动态扩展视图接收手柄确认键")
                probe.backCount = 0
                gamepadService.simulateButton("B")
                _fmCheck(probe.backCount === 1 && rootWindow.currentView === "focusProbe",
                         "动态扩展视图优先消化手柄返回键")
                probe.focusIndex = 2
                focusManager.rememberContext("focusProbe")
            }
            rootWindow.navigateBack()
        },
        function() {
            _fmCheck(rootWindow.currentView === "home" && homeView.selectedIndex === 1 &&
                     homeView.isDockFocused,
                     "动态扩展视图返回恢复 Home 索引 1")
            rootWindow.showDrawer()
        },
        function() {
            // 损坏上下文安全回退：分类/索引越界
            appDrawerPage.restoreFocusContext({ section: "grid", activeCategoryIndex: 999, gridIndex: 999 })
            _fmCheck(_fmOwns(appDrawerPage) && appDrawerPage.isGridFocused,
                     "抽屉损坏上下文回退到有效网格焦点")
            _fmCheck(appDrawerPage.currentGridIndex >= 0 &&
                     appDrawerPage.currentGridIndex < Math.max(1, appDrawerPage.filteredApps.length),
                     "抽屉网格索引被 clamp 到有效范围")
        },
        function() {
            // 手柄 D-Pad 与键盘方向键必须走同一套 Home 看板路由
            rootWindow.showHome()
            homeView.selectedIndex = 0
            homeView.focusDock()
            homeView.focusHeroAction()
            _fmCheck(homeView.movieHeroInfo && homeView.movieHeroInfo.focusedButtonIndex === 0,
                     "媒体看板默认聚焦播放按钮")
            gamepadService.dpadRight()
        },
        function() {
            _fmCheck(homeView.movieHeroInfo.focusedButtonIndex === 1,
                     "手柄 D-Pad Right 在媒体看板切换到收藏按钮")
            gamepadService.dpadLeft()
        },
        function() {
            _fmCheck(homeView.movieHeroInfo.focusedButtonIndex === 0,
                     "手柄 D-Pad Left 回到播放按钮")
            rootWindow.showHome()
            homeView.selectedIndex = 4
            homeView.focusHeroAction() // 非媒体卡片 -> TopShelf 主操作按钮
            _fmCheck(homeView.isHeroActionFocused, "非媒体卡片 Up 进入 TopShelf 按钮")
            homeView.focusDock()
            rootWindow.showDrawer()
        },
        function() {
            appDrawerPage.categoryTabBar.forceActiveFocus()
            _fmCheck(appDrawerPage.isTabFocused, "抽屉分类条获得焦点")
            appDrawerPage.activateCurrent() // 与手柄 A / 键盘确认共用
            _fmCheck(appDrawerPage.isGridFocused, "分类条确认后进入应用网格")
        },
        function() {
            // 动态数据变为空列表时，焦点必须从空 GridView 收回分类条
            appDrawerPage.filteredApps = []
            appDrawerPage.focusFirstApp()
            _fmCheck(appDrawerPage.isTabFocused, "空应用列表不会把焦点留在空网格")
            appDrawerPage.activateCurrent()
            _fmCheck(appDrawerPage.isTabFocused, "空分类下确认键停留在分类条")
            appDrawerPage.updateFilteredApps()
        },
        function() {
            // Home 看板：播放/收藏 → 轮播条 → 顶部正在播放胶囊 → 返回播放按钮
            rootWindow.showHome()
            homeView.selectedIndex = 0
            homeView.focusDock()
            mediaService.playbackState = "playing"
            homeView.handleDpadUp()
            _fmCheck(homeView.movieHeroInfo.playButton.activeFocus,
                     "Home 看板 Up 进入播放按钮")
            homeView.handleDpadUp()
            _fmCheck(homeView.movieHeroInfo.isCarouselFocused,
                     "播放按钮 Up 进入影片轮播条")
            var beforeMovie = homeView.currentMovieIndex
            homeView.handleDpadRight()
            _fmCheck(homeView.currentMovieIndex !== beforeMovie,
                     "轮播条 Right 切换影片索引")
        },
        function() {
            _fmCheck(homeView.movieHeroInfo.isCarouselFocused,
                     "切换影片后轮播条仍保持焦点")
            _fmCheck(homeView.isMediaPillVisible, "播放中的顶部胶囊可见")
            homeView.handleDpadUp()
            _fmCheck(homeView.isTopBarFocused, "轮播条 Up 进入顶部正在播放胶囊")
            homeView.handleDpadDown()
            _fmCheck(homeView.movieHeroInfo.playButton.activeFocus,
                     "正在播放胶囊 Down 回到播放按钮")
        },
        function() {
            // 轮播条与顶部胶囊都进入焦点上下文并精确恢复
            homeView.movieHeroInfo.forceCarouselFocus()
            var carouselCtx = homeView.captureFocusContext()
            _fmCheck(carouselCtx.section === "mediaHero" && carouselCtx.heroButton === -1,
                     "轮播条焦点写入 Home 上下文")
            homeView.focusDock()
            homeView.restoreFocusContext(carouselCtx)
            _fmCheck(homeView.movieHeroInfo.isCarouselFocused, "Home 精确恢复轮播条焦点")

            homeView.focusMediaPill()
            var topbarCtx = homeView.captureFocusContext()
            _fmCheck(topbarCtx.section === "topbar", "顶部胶囊焦点写入 Home 上下文")
            homeView.focusDock()
            homeView.restoreFocusContext(topbarCtx)
            _fmCheck(homeView.isTopBarFocused, "Home 精确恢复顶部胶囊焦点")
            mediaService.playbackState = "stopped"
        },
        function() {
            _fmCheck(!homeView.isMediaPillVisible, "停止播放后顶部胶囊隐藏")
            _fmCheck(homeView.movieHeroInfo.playButton.activeFocus,
                     "顶部胶囊隐藏时焦点安全回落到播放按钮")
            homeView.movieHeroInfo.forceCarouselFocus()
            gamepadService.simulateButton("L1")
            _fmCheck(homeView.isDockFocused,
                     "看板轮播聚焦时 LB 切应用后焦点回到 Dock，不悬空")
        }
    ]

    Timer {
        id: _fmDriver
        interval: 380
        repeat: true
        running: true
        onTriggered: {
            if (_fmStep >= _fmSteps.length) {
                stop()
                if (_fmFailures === 0) {
                    console.log("[FM-TEST] ALL FOCUS MANAGER TESTS PASSED")
                } else {
                    console.log("[FM-TEST] FOCUS MANAGER TESTS FAILED: " + _fmFailures)
                }
                Qt.quit()
                return
            }
            var fn = _fmSteps[_fmStep]
            _fmStep++
            try {
                fn()
            } catch (e) {
                _fmFailures++
                console.log("[FM-TEST] FAIL: step " + _fmStep + " exception: " + e)
            }
        }
    }
"""


def run_test_harness(timeout=30):
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original_qml = f.read()

    idx = original_qml.rfind("}")
    if idx == -1:
        return False, ["Main.qml 格式异常"]

    injected_qml = original_qml[:idx] + "\n" + TEST_LOGIC + "\n}\n"
    temp_qml = os.path.join(PROJECT_ROOT, "_test_focus_manager_temp.qml")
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
                if "[FM-TEST]" in line or "[ERROR]" in line or "TypeError" in line]
        passed = any("ALL FOCUS MANAGER TESTS PASSED" in l for l in logs)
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


# 模态对话框需要自己消费 Esc 才能关闭，这是焦点陷阱的一部分，
# 不属于“页面级返回入口”。只允许明确的模态组件例外。
MODAL_ESCAPE_ALLOWLIST = {
    os.path.join("qml", "components", "PowerDialog.qml"),
}


def static_audit():
    """静态护栏：防止重复返回入口 / 页面抢焦点回归。"""
    issues = []
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        main = f.read()

    esc_shortcuts = main.count('sequence: "Esc"')
    if esc_shortcuts != 1:
        issues.append(f'Main.qml 中 Esc Shortcut 数量应为 1，实际 {esc_shortcuts}（重复会导致快捷键歧义失效）')

    qml_root = os.path.join(PROJECT_ROOT, "qml")
    for dirpath, _, filenames in os.walk(qml_root):
        for name in filenames:
            if not name.endswith(".qml"):
                continue
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, PROJECT_ROOT)
            with open(path, "r", encoding="utf-8") as f:
                src = f.read()
            if ("Keys.onEscapePressed" in src or "Keys.onBackPressed" in src) \
                    and rel not in MODAL_ESCAPE_ALLOWLIST:
                issues.append(f"{rel} 仍存在页面级 Esc/Back 处理")
            if "focus: true" in src:
                issues.append(f"{os.path.relpath(path, PROJECT_ROOT)} 仍存在 focus: true 抢焦点声明")
            # 页面级 Shortcut 默认是窗口级：必须有 enabled 作用域，否则隐藏页面会偷按键
            for block in re.findall(r"Shortcut\s*\{(.*?)\n\s*\}", src, re.S):
                if "enabled:" not in block:
                    issues.append(f"{os.path.relpath(path, PROJECT_ROOT)} 的页面 Shortcut 缺少 enabled 作用域")
                    break
    return issues


def main():
    print("=" * 80)
    print("      Aetheris 观澜 · Loran - 统一 FocusManager 专项验收      ")
    print("=" * 80)

    issues = static_audit()
    if issues:
        for issue in issues:
            print("  ❌ 静态审计: " + issue)
        print("\n❌ 统一焦点管理器静态审计失败")
        return 1
    print("  ✅ 静态审计: 单一返回入口 / 无页面级 focus:true / 无重复 Esc 快捷键")

    ok, logs = run_test_harness()
    for l in logs:
        print("  " + l)
    print("\n" + "=" * 80)
    if ok:
        print("🎉 统一焦点管理器验收通过 (ALL PASSED)")
        print("=" * 80)
        return 0
    print("❌ 统一焦点管理器验收失败")
    print("=" * 80)
    return 1


if __name__ == "__main__":
    sys.exit(main())