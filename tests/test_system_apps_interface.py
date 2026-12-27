#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 系统软件与 Shell 统一接口自动化验证套件 (test_system_apps_interface.py)
测试目标：
1. 验证 ShellInterface 核心服务总线就绪并正常与系统软件双向通信；
2. 验证影视中心 (MediaCenterPage & MediaService) 播控状态机与 TopShelf 动态同步闭环；
3. 验证文件管理 (FileManagerPage & FileService) 存储驱动池、分类过滤与视频调度闭环；
4. 验证大屏统一路由栈与返回键 (Home ↔ Media ↔ Files ↔ Home) 零死锁。
"""

import os
import sys
import subprocess
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

def run_test(test_name, injection_code, timeout=12):
    print(f"\n[测试项] {test_name}...")

    with open(MAIN_QML, "r", encoding="utf-8") as f:
        content = f.read()

    last_brace = content.rfind("}")
    if last_brace == -1:
        print("  -> 【错误】无法解析 Main.qml 结构")
        return False, []

    injected = content[:last_brace] + injection_code + "\n}"
    temp_qml = os.path.join(PROJECT_ROOT, "temp_test_system_apps.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected)

    cmd = ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", temp_qml]
    start_t = time.time()
    try:
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
        elapsed = time.time() - start_t
        lines = (proc.stdout + proc.stderr).splitlines()
        logs = [l.strip() for l in lines if "[TEST]" in l or "[SHELL]" in l or "[MEDIA]" in l or "[FILES]" in l or "[DIAG]" in l]

        passed = any("[TEST] PASS" in l for l in logs)
        if passed:
            print(f"  -> 测试通过! 耗时: {elapsed:.2f}s")
            for l in logs:
                print("     " + l)
            return True, logs
        else:
            print(f"  -> 测试未通过! 耗时: {elapsed:.2f}s")
            for l in lines[-25:]:
                print("     " + l)
            return False, lines
    except subprocess.TimeoutExpired:
        print(f"  -> 【超时】测试在 {timeout}s 内未完成")
        return False, []
    finally:
        if os.path.exists(temp_qml):
            try:
                os.remove(temp_qml)
            except OSError:
                pass

def test_shell_interface_and_routing():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始验证 ShellInterface 核心总线与顶层路由...");

            // 1. 验证接口对象就绪
            if (!rootWindow.shellInterface) {
                console.log("[TEST] FAIL: shellInterface 未实例化");
                Qt.quit();
                return;
            }

            // 2. 测试通过统一总线跳转至 media 视图
            rootWindow.shellInterface.navigateTo("media");
            console.log("[DIAG] 切换至 media: currentView=" + rootWindow.currentView);
            if (rootWindow.currentView !== "media") {
                console.log("[TEST] FAIL: 未成功切换至 media 视图");
                Qt.quit();
                return;
            }

            // 3. 测试通过返回键信号回退至 home 视图
            rootWindow.shellInterface.navigateHome();
            console.log("[DIAG] 回退至 home: currentView=" + rootWindow.currentView);
            if (rootWindow.currentView !== "home") {
                console.log("[TEST] FAIL: 未成功回退至 home 视图");
                Qt.quit();
                return;
            }

            console.log("[TEST] PASS: ShellInterface 核心总线就绪与顶层路由切换验证通过!");
            Qt.quit();
        }
    }
    """
    return run_test("ShellInterface 统一总线与顶层路由调度", injection, timeout=20)

def test_media_center_interface():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始验证影视中心 (MediaCenter & MediaService)...");

            var ms = rootWindow.mediaService;
            if (!ms) {
                console.log("[TEST] FAIL: mediaService 未实例化");
                Qt.quit();
                return;
            }

            // 1. 验证片库数据类型（Phase 1：无原生引擎时允许且必须为空）
            var lib = ms.mediaLibrary;
            console.log("[DIAG] 片库数量=" + (lib ? lib.length : -1) + " 初始状态=" + ms.playbackState);
            if (!lib || typeof lib.length !== "number") {
                console.log("[TEST] FAIL: mediaLibrary 不是数组");
                Qt.quit();
                return;
            }

            if (lib.length === 0) {
                // 纯 QML 预览环境没有 NativeMediaEngine，空片库是正确契约；
                // 播放请求必须失败并停留在 stopped，不能伪造 playing。
                ms.playMedia({ title: "不存在的测试影片", filePath: "/nonexistent/aetheris-test.mp4" });
                if (ms.playbackState === "playing") {
                    console.log("[TEST] FAIL: 无原生引擎却伪造了 playing 状态");
                    Qt.quit();
                    return;
                }
                console.log("[TEST] 空片库 + 播放失败即 stopped：符合 Phase 1 真实数据契约");
            } else {
                // 2. 有真实片库时才验证播放状态机
                var film = lib[0];
                if (!ms.playMedia(film)) {
                    console.log("[TEST] FAIL: 有片库但 playMedia 返回失败");
                    Qt.quit();
                    return;
                }
                console.log("[DIAG] 发起播放后状态=" + ms.playbackState + " 当前片名=" + ms.currentTitle);
                if (ms.playbackState !== "playing" || ms.currentTitle !== film.title) {
                    console.log("[TEST] FAIL: 播放状态机未能进入 playing 态");
                    Qt.quit();
                    return;
                }

                // 3. 验证动态看板同步 (TopShelf Dynamic Context)
                console.log("[DIAG] 看板覆盖数据=" + JSON.stringify(rootWindow.homeView.dynamicShelfOverrides["media"]));
                if (!rootWindow.homeView.dynamicShelfOverrides["media"]) {
                    console.log("[TEST] FAIL: 影视中心未能向主页动态看板同步");
                    Qt.quit();
                    return;
                }

                // 4. 验证暂停与停止
                ms.pause();
                if (ms.playbackState !== "paused") {
                    console.log("[TEST] FAIL: 暂停失败");
                    Qt.quit();
                    return;
                }
                ms.stop();
                if (ms.playbackState !== "stopped") {
                    console.log("[TEST] FAIL: 停止失败");
                    Qt.quit();
                    return;
                }
            }

            console.log("[TEST] PASS: 影视中心播控状态机与主页看板联动验证通过!");
            Qt.quit();
        }
    }
    """
    return run_test("影视中心 (MediaCenter & MediaService) 播控与看板闭环", injection, timeout=20)

def test_file_manager_interface():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始验证文件管理 (FileManager & FileService)...");

            var fs = rootWindow.fileService;
            if (!fs) {
                console.log("[TEST] FAIL: fileService 未实例化");
                Qt.quit();
                return;
            }

            // 1. 验证存储设备来自真实 QStorageInfo，且没有虚构的 USB/NAS 条目
            var devices = fs.storageDevices || [];
            console.log("[DIAG] 存储设备数量=" + devices.length);
            var deviceJson = JSON.stringify(devices);
            if (deviceJson.indexOf("Sandisk4K") >= 0 || deviceJson.indexOf("aetheris_nas") >= 0) {
                console.log("[TEST] FAIL: 检测到虚构存储设备");
                Qt.quit();
                return;
            }

            // 2. 浏览主目录；无原生桥接时允许空列表，但绝不能出现伪造文件
            if (!fs.homePath) {
                console.log("[TEST] FAIL: homePath 未初始化");
                Qt.quit();
                return;
            }
            fs.browsePath(fs.homePath);
            console.log("[DIAG] 浏览目录=" + fs.currentPath + " 文件数=" + fs.currentFileList.length);
            var fileJson = JSON.stringify(fs.currentFileList || []);
            if (fileJson.indexOf("Interstellar.mkv") >= 0 || fileJson.indexOf("Dune2.mkv") >= 0) {
                console.log("[TEST] FAIL: 目录列表包含虚构文件");
                Qt.quit();
                return;
            }

            // 3. 分类筛选必须可用（空列表也应保持合法）
            fs.setCategoryFilter("video");
            console.log("[DIAG] 视频分类过滤后文件数=" + fs.currentFileList.length);

            // 4. 不存在的视频必须失败，不能伪造跨模块派发成功
            var beforeView = rootWindow.currentView;
            var sampleVideo = {
                name: "测试原盘影片.mkv",
                filePath: "/nonexistent/aetheris-test-movie.mkv",
                category: "video",
                isDir: false
            };
            var opened = fs.openFile(sampleVideo);

            console.log("[DIAG] 打开不存在视频 opened=" + opened +
                        " currentView=" + rootWindow.currentView);
            if (opened === true || rootWindow.currentView !== beforeView) {
                console.log("[TEST] FAIL: 不存在文件却伪造了播放/跳转成功");
                Qt.quit();
                return;
            }

            console.log("[TEST] PASS: 文件管理真实存储池/空状态与失败回退验证通过!");
            Qt.quit();
        }
    }
    """
    return run_test("文件管理 (FileManager & FileService) 存储池与跨模块联动", injection, timeout=20)

def test_music_center_interface():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始验证本地音乐播放器 (MusicPage & MusicService)...");

            var ms = rootWindow.musicService;
            if (!ms || !rootWindow.musicPage) {
                console.log("[TEST] FAIL: 音乐中心服务或页面未实例化");
                Qt.quit();
                return;
            }

            rootWindow.showMusic();
            console.log("[DIAG] 音乐视图=" + rootWindow.currentView +
                        " 曲目=" + ms.tracks.length + " 专辑=" + ms.albums.length +
                        " 歌单=" + ms.playlists.length + " 后端=" + ms.backendReady);
            if (rootWindow.currentView !== "music" || !rootWindow.musicPage) {
                console.log("[TEST] FAIL: 音乐视图未就绪");
                Qt.quit();
                return;
            }
            if (rootWindow.musicPage.sidebarItems.length < 7) {
                console.log("[TEST] FAIL: 本地音乐分类视图未就绪");
                Qt.quit();
                return;
            }

            // 1. 空音乐库不得出现假数据
            if (ms.tracks.length !== 0 || ms.albums.length !== 0 || ms.playlists.length !== 0) {
                console.log("[TEST] FAIL: 空音乐库不应显示假曲库");
                Qt.quit();
                return;
            }
            if (ms.playbackState !== "idle" && ms.playbackState !== "stopped") {
                console.log("[TEST] FAIL: 播放状态异常: " + ms.playbackState);
                Qt.quit();
                return;
            }

            // 2. 搜索、目录管理与队列覆层可正常开合
            rootWindow.musicPage.openSearch();
            if (!rootWindow.musicPage.searchOpen) {
                console.log("[TEST] FAIL: 搜索覆盖层无法打开");
                Qt.quit();
                return;
            }
            rootWindow.musicPage.closeSearch();

            rootWindow.musicPage.openDirs();
            if (!rootWindow.musicPage.dirsOpen) {
                console.log("[TEST] FAIL: 目录管理覆盖层无法打开");
                Qt.quit();
                return;
            }
            rootWindow.musicPage.closeOverlays();

            // 3. 动态看板同步与返回路径
            console.log("[DIAG] 音乐看板覆盖=" + JSON.stringify(rootWindow.homeView.dynamicShelfOverrides["music"]));
            if (!rootWindow.homeView.dynamicShelfOverrides["music"]) {
                console.log("[TEST] FAIL: 本地音乐未向主页动态看板同步");
                Qt.quit();
                return;
            }
            rootWindow.musicPage.focusFirstItem();
            rootWindow.musicPage.handleBack();
            console.log("[DIAG] 返回后视图=" + rootWindow.currentView);
            if (rootWindow.currentView !== "home") {
                console.log("[TEST] FAIL: 音乐中心返回栈未能回到主页");
                Qt.quit();
                return;
            }

            console.log("[TEST] PASS: 本地音乐播放器框架、覆盖层与返回路径验证通过!");
            Qt.quit();
        }
    }
    """
    return run_test("本地音乐播放器 (MusicPage & MusicService) 空库与导航验证", injection, timeout=20)


def test_extensibility_architecture():
    injection = """
    Timer {
        interval: 1500
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始验证 ShellInterface 高级扩展性架构 (Extensibility v2.0)...");

            // 1. 验证动态视图注册
            var registered = shellInterface.registerView("smartHome", "qml/pages/HomeView.qml", { title: "智能家居", icon: "home" });
            var hasSmart = shellInterface.hasView("smartHome");
            var hasUnknown = shellInterface.hasView("nonexistent_view_xyz");
            console.log("[DIAG] 注册smartHome=" + registered + " hasSmart=" + hasSmart + " hasUnknown=" + hasUnknown);
            if (!registered || !hasSmart || hasUnknown) {
                console.log("[TEST] FAIL: 动态视图注册表校验失败");
                Qt.quit();
                return;
            }

            // 2. 验证深度链接统一协议 loran://
            var toastDispatched = shellInterface.dispatchUri("loran://toast?message=扩展架构测试气泡");
            var viewDispatched = shellInterface.dispatchUri("loran://view/media");
            console.log("[DIAG] toastDispatched=" + toastDispatched + " viewDispatched=" + viewDispatched + " currentView=" + rootWindow.currentView);
            if (!toastDispatched || !viewDispatched || rootWindow.currentView !== "media") {
                console.log("[TEST] FAIL: 深度链接 loran:// 分发未生效");
                Qt.quit();
                return;
            }

            // 3. 验证动态扩展页面路由与加载
            shellInterface.navigateTo("smartHome", { testMode: true });
            console.log("[DIAG] 动态扩展视图切换后 currentView=" + rootWindow.currentView);
            if (rootWindow.currentView !== "smartHome") {
                console.log("[TEST] FAIL: 动态扩展视图切换失败");
                Qt.quit();
                return;
            }

            // 回退到主页
            shellInterface.navigateHome();
            if (rootWindow.currentView !== "home") {
                console.log("[TEST] FAIL: 从扩展视图回退主页失败");
                Qt.quit();
                return;
            }

            console.log("[TEST] PASS: ShellInterface 动态扩展架构、插件注册与深度链接分发验证通过!");
            Qt.quit();
        }
    }
    """
    return run_test("动态扩展架构 (Plugin View Registry & Deep-Linking loran://)", injection, timeout=20)


def main():
    print("=" * 76)
    print("      Aetheris 观澜 · Loran - 系统软件与 Shell 统一接口自动化验证套件       ")
    print("=" * 76)

    results = []

    res1, _ = test_shell_interface_and_routing()
    results.append(("ShellInterface 统一总线与顶层路由调度", res1))

    res2, _ = test_media_center_interface()
    results.append(("影视中心 (MediaCenter & MediaService) 播控与看板闭环", res2))

    res3, _ = test_file_manager_interface()
    results.append(("文件管理 (FileManager & FileService) 存储池与跨模块联动", res3))

    res4, _ = test_music_center_interface()
    results.append(("音乐中心 (MusicPage & MusicService) 框架与登录预留", res4))

    res5, _ = test_extensibility_architecture()
    results.append(("动态扩展架构 (Plugin View Registry & Deep-Linking loran://)", res5))

    print("\n" + "=" * 76)
    print("                          测试结果汇总报告                              ")
    print("=" * 76)
    all_ok = True
    for name, ok in results:
        status = "【通过 PASS】" if ok else "【失败 FAIL】"
        if not ok:
            all_ok = False
        print(f"{status}  {name}")
    print("=" * 76)
    if all_ok:
        print("🎉 验收结论: 全部系统软件与 Shell 统一接口测试通过 (ALL PASSED)!\n")
        return 0
    else:
        print("❌ 验收结论: 存在未通过的测试项，请检查日志排查问题。\n")
        return 1

if __name__ == "__main__":
    sys.exit(main())

