#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 应用路由与页面激活确定性自动化验证套件 (test_routing_verification.py)
测试目标：
1. 验证点击/激活应用库 (index 4) 正确打开应用库页面 (drawer)
2. 验证点击/激活文件 (index 3) 正确打开文件页面 (files)
3. 验证点击/激活影视 (index 0) 正确打开影视页面 (media)
4. 验证在应用库/文件下触发 TopShelf 看板主按钮正确打开对应目标页面
"""

import os
import sys
import subprocess
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")

def run_test(test_name, injection_code, timeout=15):
    print(f"\n[测试项] {test_name}...")

    with open(MAIN_QML, "r", encoding="utf-8") as f:
        content = f.read()

    last_brace = content.rfind("}")
    if last_brace == -1:
        print("  -> 【错误】无法解析 Main.qml 结构")
        return False, []

    injected = content[:last_brace] + injection_code + "\n}"
    temp_qml = os.path.join(PROJECT_ROOT, "temp_test_routing.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(injected)

    cmd = ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", temp_qml]
    start_t = time.time()
    try:
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
        elapsed = time.time() - start_t
        lines = (proc.stdout + proc.stderr).splitlines()
        logs = [l.strip() for l in lines if "[TEST]" in l or "[ROUTING]" in l or "[DIAG]" in l]

        passed = any("[TEST] PASS" in l for l in logs)
        if passed:
            print(f"  -> 测试通过! 耗时: {elapsed:.2f}s")
            for l in logs:
                print("     " + l)
            return True, logs
        else:
            print(f"  -> 测试未通过! 耗时: {elapsed:.2f}s")
            print("  STDOUT / STDERR 最后输出:")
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

def test_dock_item_activation_routing():
    injection = """
    Timer {
        id: stepRunner
        interval: 100
        repeat: false
        property int step: 0
        onTriggered: {
            console.log("[ROUTING] 执行步骤: " + step + ", 当前视图=" + rootWindow.currentView);
            switch(step) {
                case 0:
                    console.log("[ROUTING] 步骤 0: 模拟从 Dock 直接点击激活应用库 (index 4)...");
                    // 模拟 AppDock 的 itemActivated(4)
                    rootWindow.homeView.appDock.itemActivated(4);
                    step = 1;
                    interval = 250;
                    restart();
                    break;
                case 1:
                    console.log("[ROUTING] 步骤 1 核查: currentView=" + rootWindow.currentView);
                    if (rootWindow.currentView !== "drawer") {
                        console.log("[TEST] FAIL: 激活应用库后视图为: " + rootWindow.currentView + " (预期: drawer)");
                        Qt.quit();
                        return;
                    }
                    console.log("[ROUTING] 应用库激活成功，返回主页...");
                    rootWindow.showHome();
                    step = 2;
                    interval = 250;
                    restart();
                    break;
                case 2:
                    console.log("[ROUTING] 步骤 2: 模拟从 Dock 直接点击激活文件 (index 3)...");
                    rootWindow.homeView.appDock.itemActivated(3);
                    step = 3;
                    interval = 250;
                    restart();
                    break;
                case 3:
                    console.log("[ROUTING] 步骤 3 核查: currentView=" + rootWindow.currentView);
                    if (rootWindow.currentView !== "files") {
                        console.log("[TEST] FAIL: 激活文件后视图为: " + rootWindow.currentView + " (预期: files)");
                        Qt.quit();
                        return;
                    }
                    console.log("[ROUTING] 文件激活成功，返回主页...");
                    rootWindow.showHome();
                    step = 4;
                    interval = 250;
                    restart();
                    break;
                case 4:
                    console.log("[ROUTING] 步骤 4: 模拟从 Dock 直接点击激活影视 (index 0)...");
                    rootWindow.homeView.appDock.itemActivated(0);
                    step = 5;
                    interval = 250;
                    restart();
                    break;
                case 5:
                    console.log("[ROUTING] 步骤 5 核查: currentView=" + rootWindow.currentView);
                    if (rootWindow.currentView !== "media") {
                        console.log("[TEST] FAIL: 激活影视后视图为: " + rootWindow.currentView + " (预期: media)");
                        Qt.quit();
                        return;
                    }
                    console.log("[TEST] PASS: AppDock 全部应用卡片路由激活闭环验证通过!");
                    Qt.quit();
                    break;
            }
        }
        Component.onCompleted: start()
    }
    """
    return run_test("AppDock 应用卡片即时点击激活路由精准性验证", injection, timeout=8)

def test_topshelf_action_routing():
    injection = """
    Timer {
        id: stepRunner
        interval: 100
        repeat: false
        property int step: 0
        onTriggered: {
            switch(step) {
                case 0:
                    console.log("[ROUTING] 测试 TopShelf 动作触发应用库 (index 4)...");
                    rootWindow.homeView.selectedIndex = 4;
                    rootWindow.homeView.triggerHeroAction();
                    step = 1;
                    interval = 250;
                    restart();
                    break;
                case 1:
                    if (rootWindow.currentView !== "drawer") {
                        console.log("[TEST] FAIL: TopShelf 激活应用库失败，currentView=" + rootWindow.currentView);
                        Qt.quit();
                        return;
                    }
                    rootWindow.showHome();
                    step = 2;
                    interval = 250;
                    restart();
                    break;
                case 2:
                    console.log("[ROUTING] 测试 TopShelf 动作触发文件 (index 3)...");
                    rootWindow.homeView.selectedIndex = 3;
                    rootWindow.homeView.triggerHeroAction();
                    step = 3;
                    interval = 250;
                    restart();
                    break;
                case 3:
                    if (rootWindow.currentView !== "files") {
                        console.log("[TEST] FAIL: TopShelf 激活文件失败，currentView=" + rootWindow.currentView);
                        Qt.quit();
                        return;
                    }
                    rootWindow.showHome();
                    step = 4;
                    interval = 250;
                    restart();
                    break;
                case 4:
                    console.log("[ROUTING] 测试 TopShelf 动作触发影视 (index 0)...");
                    rootWindow.homeView.selectedIndex = 0;
                    rootWindow.homeView.triggerHeroAction();
                    step = 5;
                    interval = 250;
                    restart();
                    break;
                case 5:
                    if (rootWindow.currentView !== "media") {
                        console.log("[TEST] FAIL: 激活影视失败，currentView=" + rootWindow.currentView);
                        Qt.quit();
                        return;
                    }
                    console.log("[TEST] PASS: TopShelf 看板动作按钮路由全部验证通过!");
                    Qt.quit();
                    break;
            }
        }
        Component.onCompleted: start()
    }
    """
    return run_test("TopShelf 看板动作按钮路由精准性验证", injection, timeout=8)

if __name__ == "__main__":
    s1, _ = test_dock_item_activation_routing()
    s2, _ = test_topshelf_action_routing()
    if s1 and s2:
        print("\n🎉 全部路由精准性测试通过 (ALL ROUTING TESTS PASSED)!")
        sys.exit(0)
    else:
        print("\n❌ 存在未通过项!")
        sys.exit(1)

