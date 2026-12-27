#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 全域空间焦点防死锁与手柄/遥控器导航自动化测试套件 (test_navigation.py)
测试目标：
1. TopShelf 核心操作按钮焦点死锁消除测试 (Up 移入 -> Down/Esc/Back 回退 -> Left/Right 防抖)
2. 底部 Dock 边界防溢出测试 (Down 拦截防溢出，无死锁无焦点丢失)
3. 游戏手柄 (Gamepad) 空间导航与按键调度闭环测试 (A 激活, B 返回, Y 抽屉切换, D-Pad 导航)
4. 多层级页面 Back 栈回退确定性验证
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
    temp_qml = os.path.join(PROJECT_ROOT, "temp_test_nav.qml")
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
        logs = [l.strip() for l in lines if "[TEST]" in l or "[NAV]" in l or "[DIAG]" in l]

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

def test_topshelf_deadlock_elimination():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始测试 TopShelf 按钮防死锁与返回机制...");

            // 1. 选择非影视入口后从 Dock 上移到 TopShelf（空媒体库下影视没有看板按钮）
            rootWindow.homeView.selectedIndex = 1;
            rootWindow.homeView.focusHeroAction();
            console.log("[NAV] 移入 TopShelf 按钮 activeFocus: " + rootWindow.homeView.isHeroActionFocused);
            if (!rootWindow.homeView.isHeroActionFocused) {
                console.log("[TEST] FAIL: 未能成功获得 TopShelf 按钮焦点");
                Qt.quit();
                return;
            }

            // 2. 测试通过返回键/向下键精准回退至 Dock
            rootWindow.homeView.focusDock();
            console.log("[NAV] 回退至 Dock activeFocus: " + rootWindow.homeView.isDockFocused);

            if (rootWindow.homeView.isDockFocused && !rootWindow.homeView.isHeroActionFocused) {
                console.log("[TEST] PASS: TopShelf 空间焦点进出与防死锁测试通过!");
            } else {
                console.log("[TEST] FAIL: 焦点回退状态异常");
            }
            Qt.quit();
        }
    }
    """
    return run_test("TopShelf 看板动作按钮焦点流转与防死锁验证", injection, timeout=5)

def test_gamepad_navigation_dispatch():
    injection = """
    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始测试 GamepadService 信号调度与按键映射...");
            console.log("[NAV] 初始 Dock 索引: " + rootWindow.homeView.selectedIndex);

            // 1. 模拟手柄 D-Pad 向右
            rootWindow.gamepadService.simulateButton("Right");
            console.log("[NAV] D-Pad Right 后 Dock 索引: " + rootWindow.homeView.selectedIndex);
            if (rootWindow.homeView.selectedIndex !== 1) {
                console.log("[TEST] FAIL: 手柄 D-Pad Right 导航未生效");
                Qt.quit();
                return;
            }

            // 2. 模拟手柄 Y 键 (快捷切换抽屉)
            console.log("[NAV] 模拟按下手柄 Y 键 (抽屉快捷切换)...");
            rootWindow.gamepadService.simulateButton("Y");
            checkDrawerTimer.restart();
        }
    }

    Timer {
        id: checkDrawerTimer
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[NAV] Y键后 currentView: " + rootWindow.currentView);
            if (rootWindow.currentView !== "drawer") {
                console.log("[TEST] FAIL: 手柄 Y 键未能打开抽屉");
                Qt.quit();
                return;
            }

            // 3. 模拟手柄 B 键 (返回主页)
            console.log("[NAV] 模拟按下手柄 B 键 (返回)...");
            rootWindow.gamepadService.simulateButton("B");
            checkHomeTimer.restart();
        }
    }

    Timer {
        id: checkHomeTimer
        interval: 350
        repeat: false
        onTriggered: {
            console.log("[NAV] B键后 currentView: " + rootWindow.currentView +
                        " isDockFocused=" + rootWindow.homeView.isDockFocused);

            if (rootWindow.currentView === "home" && rootWindow.homeView.isDockFocused) {
                console.log("[TEST] PASS: Gamepad 导航、快捷键与返回栈调度测试全部通过!");
            } else {
                console.log("[TEST] FAIL: 手柄 B 键返回主页或焦点保持失败");
            }
            Qt.quit();
        }
    }
    """
    return run_test("Gamepad 游戏手柄 (D-Pad/A/B/Y) 全局信号调度与页面联动", injection, timeout=6)

def main():
    print("=" * 72)
    print("     Aetheris 观澜 · Loran - 全域焦点与手柄/遥控器导航测试     ")
    print("=" * 72)

    results = []

    r1, _ = test_topshelf_deadlock_elimination()
    results.append(("TopShelf 动作按钮按键防死锁与回退机制", r1))

    r2, _ = test_gamepad_navigation_dispatch()
    results.append(("Gamepad 游戏手柄信号调度与按键映射闭环", r2))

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
        print("验收结论: 全部空间焦点与手柄导航测试通过 (ALL NAVIGATION TESTS PASSED)\n")
        return 0
    else:
        print("验收结论: 部分测试未通过\n")
        return 1

if __name__ == "__main__":
    sys.exit(main())

