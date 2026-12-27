#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 大屏系统设置、音量悬浮条与系统菜单自动化测试套件
测试目标：
1. 全局系统菜单 (PowerDialog) 作为系统设置唯一入口的调起、导航与执行闭环
2. 10-Foot 电视大屏系统设置 (SettingsPage) 页面流转、分类切换与双栏焦点漫游
3. 从全局系统菜单进入设置后，按来源视图精准返回 (Home / Drawer / Media)
4. 系统设置不再出现在 Home 内容船坞与应用库中 (无重复入口)
5. 大屏音量悬浮条 (VolumeOSD) 增减调节、静音切换与显隐状态
6. Gamepad 手柄在系统设置与全局系统菜单中的全局事件调度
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
    temp_qml = os.path.join(PROJECT_ROOT, "temp_test_settings.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected)

    cmd = ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", temp_qml]
    start_t = time.time()
    try:
        env = os.environ.copy()
        env["QT_ASSUME_STDERR_HAS_CONSOLE"] = "1"
        env.setdefault("AETHERIS_DISABLE_AUTO_SCAN", "1")
        env.setdefault("AETHERIS_TEST_MOCK_POWER", "1")
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, timeout=timeout, env=env)
        elapsed = time.time() - start_t
        lines = (proc.stdout + proc.stderr).splitlines()
        logs = [l.strip() for l in lines if "[TEST]" in l or "[SETTINGS]" in l or "[VOLUME]" in l or "[POWER]" in l or "[SYSTEM-MENU]" in l]

        passed = any("[TEST] PASS" in l for l in logs)
        if passed:
            print(f"  -> 测试通过! 耗时: {elapsed:.2f}s")
            for l in logs:
                print("     " + l)
            return True, logs
        else:
            print(f"  -> 测试未通过! 耗时: {elapsed:.2f}s")
            print("  STDOUT / STDERR 最后输出:")
            for l in lines[-15:]:
                print("     " + l)
            return False, logs
    except subprocess.TimeoutExpired:
        print(f"  -> 【超时】测试未在 {timeout}s 内结束")
        return False, []
    except Exception as e:
        print(f"  -> 【异常】{e}")
        return False, []
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)

def test_settings_page_flow():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始测试全局系统菜单入口与 10-Foot 设置页面流转...");
            console.log("[SETTINGS] 初始 currentView: " + rootWindow.currentView);

            // 1. 从主页调起全局系统菜单，并选择“系统设置”卡片
            rootWindow.homeView.selectedIndex = 0;
            var menu = rootWindow.powerDialog;
            rootWindow.showSystemMenu();
            var settingsIndex = -1;
            for (var i = 0; i < menu.options.length; ++i) {
                if (menu.options[i].id === "settings") settingsIndex = i;
            }
            console.log("[SETTINGS] 系统菜单选项数=" + menu.options.length +
                        " 系统设置卡片索引=" + settingsIndex);
            if (!menu.isOpen || settingsIndex < 0) {
                console.log("[TEST] FAIL: 全局系统菜单未提供系统设置入口");
                Qt.quit();
                return;
            }
            menu.selectedIndex = settingsIndex;
            menu.activateCurrentOption();
            checkEnterTimer.restart();
        }
    }

    Timer {
        id: checkEnterTimer
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[SETTINGS] 打开后 currentView: " + rootWindow.currentView +
                        " settingsFocused=" + (rootWindow.settingsPage.activeFocus));

            if (rootWindow.currentView !== "settings") {
                console.log("[TEST] FAIL: 未能成功切换至 settings 视图");
                Qt.quit();
                return;
            }

            // 2. 测试分类切换
            rootWindow.settingsPage.selectCategory(1);
            console.log("[SETTINGS] 切换至分类 1 (音频): " + rootWindow.settingsPage.currentCategoryIndex);

            // 3. 测试进入右侧面板与返回左侧分类
            rootWindow.settingsPage.focusRightPanel();
            console.log("[SETTINGS] 进入右侧详情 isRightPanelFocused=" + rootWindow.settingsPage.isRightPanelFocused);

            rootWindow.settingsPage.focusCategoryList();
            console.log("[SETTINGS] 返回左侧分类 isRightPanelFocused=" + rootWindow.settingsPage.isRightPanelFocused);

            // 4. 发起返回主页
            rootWindow.settingsPage.backRequested();
            checkBackTimer.restart();
        }
    }

    Timer {
        id: checkBackTimer
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[SETTINGS] 返回后 currentView: " + rootWindow.currentView +
                        " dockFocused=" + rootWindow.homeView.isDockFocused +
                        " selectedIndex=" + rootWindow.homeView.selectedIndex);

            if (rootWindow.currentView === "home" &&
                rootWindow.homeView.isDockFocused &&
                rootWindow.homeView.selectedIndex === 0) {
                console.log("[TEST] PASS: 全局系统菜单入口、设置流转与返回焦点保持测试通过!");
            } else {
                console.log("[TEST] FAIL: 返回主页状态或 Dock 槽位不匹配");
            }
            Qt.quit();
        }
    }
    """
    return run_test("全局系统菜单入口与 10-Foot 大屏设置页面流转", injection, timeout=6)


def test_settings_global_entry_and_return_stack():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始测试系统设置全局入口、来源返回栈与应用库去重...");

            // 1. 应用库不得再出现 cinnamon-settings 桌面设置入口
            rootWindow.showDrawer();
            var apps = rootWindow.appDrawerPage.filteredApps;
            var duplicated = false;
            for (var i = 0; i < apps.length; ++i) {
                var id = String(apps[i].appId || "");
                var desktop = String(apps[i].desktopFile || "");
                if (id.indexOf("cinnamon-settings") >= 0 || desktop === "cinnamon-settings.desktop") {
                    duplicated = true;
                }
            }
            console.log("[SETTINGS] 应用库应用数=" + apps.length + " 含系统设置重复入口=" + duplicated);
            if (duplicated) {
                console.log("[TEST] FAIL: 系统设置仍重复出现在应用库中");
                Qt.quit();
                return;
            }

            // 2. 从应用库通过全局系统菜单进入设置，返回后应回到应用库而不是 Home
            rootWindow.appDrawerPage.activeCategoryIndex = 2;
            rootWindow.showSystemMenu();
            rootWindow.powerDialog.selectedIndex = 0;
            rootWindow.powerDialog.activateCurrentOption();
            checkSettingsFromDrawer.restart();
        }
    }

    Timer {
        id: checkSettingsFromDrawer
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[SETTINGS] 从抽屉打开设置: currentView=" + rootWindow.currentView +
                        " previousView=" + rootWindow.previousViewBeforeSettings);
            if (rootWindow.currentView !== "settings" || rootWindow.previousViewBeforeSettings !== "drawer") {
                console.log("[TEST] FAIL: 系统菜单未能从应用库进入设置");
                Qt.quit();
                return;
            }
            rootWindow.settingsPage.backRequested();
            checkBackToDrawer.restart();
        }
    }

    Timer {
        id: checkBackToDrawer
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[SETTINGS] 返回后 currentView=" + rootWindow.currentView +
                        " category=" + rootWindow.appDrawerPage.activeCategoryIndex +
                        " gridFocused=" + rootWindow.appDrawerPage.isGridFocused);
            // 应用库为空时焦点合法落在分类栏；有应用时必须回到网格。
            var focusOk = rootWindow.appDrawerPage.isGridFocused
                          || rootWindow.appDrawerPage.filteredApps.length === 0
            if (rootWindow.currentView !== "drawer" ||
                rootWindow.appDrawerPage.activeCategoryIndex !== 2 ||
                !focusOk) {
                console.log("[TEST] FAIL: 设置返回栈未回到应用库原分类");
                Qt.quit();
                return;
            }

            // 3. 从影视中心进入设置，返回后应回到影视中心
            rootWindow.showMediaCenter();
            rootWindow.showSystemMenu();
            rootWindow.powerDialog.selectedIndex = 0;
            rootWindow.powerDialog.activateCurrentOption();
            checkSettingsFromMedia.restart();
        }
    }

    Timer {
        id: checkSettingsFromMedia
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[SETTINGS] 从影视打开设置: currentView=" + rootWindow.currentView +
                        " previousView=" + rootWindow.previousViewBeforeSettings);
            if (rootWindow.currentView !== "settings" || rootWindow.previousViewBeforeSettings !== "media") {
                console.log("[TEST] FAIL: 系统菜单未能从影视中心进入设置");
                Qt.quit();
                return;
            }
            rootWindow.settingsPage.backRequested();
            checkBackToMedia.restart();
        }
    }

    Timer {
        id: checkBackToMedia
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[SETTINGS] 返回后 currentView=" + rootWindow.currentView);
            if (rootWindow.currentView === "media") {
                console.log("[TEST] PASS: 系统设置全局入口、来源返回栈与应用库去重全部通过!");
            } else {
                console.log("[TEST] FAIL: 设置未能返回影视中心");
            }
            Qt.quit();
        }
    }
    """
    return run_test("系统设置全局入口、来源返回栈与应用库去重", injection, timeout=8)

def test_volume_osd():
    injection = """
    Timer {
        interval: 200
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始测试大屏音量悬浮条 (VolumeOSD)...");
            var osd = rootWindow.volumeOSD;
            var startVol = osd.volume;
            console.log("[VOLUME] 初始音量: " + startVol + "% isMuted=" + osd.isMuted);

            // 1. 音量加
            osd.volumeUp(10);
            console.log("[VOLUME] volumeUp(10) 后音量: " + osd.volume + "% visible=" + osd.visible);
            if (osd.volume !== (startVol + 10) || !osd.visible) {
                console.log("[TEST] FAIL: 音量增加异常");
                Qt.quit();
                return;
            }

            // 2. 音量减
            osd.volumeDown(15);
            console.log("[VOLUME] volumeDown(15) 后音量: " + osd.volume + "%");
            if (osd.volume !== (startVol - 5)) {
                console.log("[TEST] FAIL: 音量减少异常");
                Qt.quit();
                return;
            }

            // 3. 静音切换
            osd.toggleMute();
            console.log("[VOLUME] toggleMute() 后 isMuted=" + osd.isMuted);
            if (!osd.isMuted) {
                console.log("[TEST] FAIL: 静音切换未生效");
                Qt.quit();
                return;
            }

            console.log("[TEST] PASS: VolumeOSD 音量与静音控制全部通过!");
            Qt.quit();
        }
    }
    """
    return run_test("VolumeOSD 大屏音量悬浮条调节与静音控制", injection, timeout=5)

def test_power_dialog():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始测试大屏全局系统菜单 (PowerDialog)...");
            var dlg = rootWindow.powerDialog;

            // 1. 呼出全局系统菜单，默认焦点应落在“系统设置”卡片
            rootWindow.showSystemMenu();
            console.log("[SYSTEM-MENU] 呼出菜单: isOpen=" + dlg.isOpen +
                        " selectedIndex=" + dlg.selectedIndex +
                        " first=" + dlg.options[0].id);
            if (!dlg.isOpen || dlg.selectedIndex !== 0 || dlg.options[0].id !== "settings") {
                console.log("[TEST] FAIL: 系统菜单未成功打开或系统设置入口未对齐");
                Qt.quit();
                return;
            }

            // 2. 模拟手柄/遥控器横向导航
            rootWindow.gamepadService.simulateButton("Right");
            console.log("[SYSTEM-MENU] D-Pad Right 后 selectedIndex: " + dlg.selectedIndex +
                        " (" + dlg.options[dlg.selectedIndex].title + ")");
            if (dlg.selectedIndex !== 1) {
                console.log("[TEST] FAIL: 系统菜单横向切换失败");
                Qt.quit();
                return;
            }

            // 3. 取消关闭系统菜单
            dlg.closeDialog();
            console.log("[SYSTEM-MENU] 关闭后 isOpen=" + dlg.isOpen +
                        " homeDockFocused=" + rootWindow.homeView.isDockFocused);
            if (!dlg.isOpen) {
                console.log("[TEST] PASS: 全局系统菜单呼出、导航与取消关闭全部通过!");
            } else {
                console.log("[TEST] FAIL: 系统菜单未能关闭");
            }
            Qt.quit();
        }
    }
    """
    return run_test("全局系统菜单 (系统设置 + 电源管理) 交互闭环", injection, timeout=5)

def main():
    print("=" * 72)
    print("   Aetheris 观澜 · Loran - 大屏系统设置与系统控制集成自动化测试   ")
    print("=" * 72)

    results = []

    r1, _ = test_settings_page_flow()
    results.append(("全局系统菜单入口与 10-Foot 大屏设置页面流转", r1))

    r2, _ = test_settings_global_entry_and_return_stack()
    results.append(("系统设置全局入口、来源返回栈与应用库去重", r2))

    r3, _ = test_volume_osd()
    results.append(("VolumeOSD 大屏音量悬浮条调节与静音控制", r3))

    r4, _ = test_power_dialog()
    results.append(("全局系统菜单 (系统设置 + 电源管理) 交互闭环", r4))

    print("\n" + "=" * 72)
    print("                        测试结果汇总报告                              ")
    print("=" * 72)
    all_ok = True
    for name, ok in results:
        status = "【通过 PASS】" if ok else "【失败 FAIL】"
        if not ok:
            all_ok = False
        print(f"{status}  {name}")
    print("=" * 72)

    if all_ok:
        print("验收结论: 全部大屏系统设置与系统控制测试通过 (ALL SETTINGS TESTS PASSED)\n")
        return 0
    else:
        print("验收结论: 部分测试未通过\n")
        return 1

if __name__ == "__main__":
    sys.exit(main())
