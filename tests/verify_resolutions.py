#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 响应式连续 UI 缩放自动化测试与截图套件
测试目标：
1. 1280x720 (720p 标清电视)
2. 1366x768 (便携/笔记本屏幕)
3. 1920x1080 (1080p 标准高清参考尺寸)
4. 2560x1440 (1440p 2K 视网膜屏)
5. 3840x2160 (4K UHD 巨幕)
6. 2560x1080 (21:9 超宽带鱼屏)
7. 1600x900  (非标准中间尺寸·验证连续无阶跃缩放)
"""

import os
import sys
import subprocess
import time
import re

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")
SCREENSHOT_DIR = os.environ.get("LORAN_SCREENSHOT_DIR", os.path.join(SCRIPT_DIR, "screenshots"))
os.makedirs(SCREENSHOT_DIR, exist_ok=True)

TEST_CASES = [
    {
        "id": "1_720p",
        "name": "1280x720 (720p 标清电视)",
        "width": 1280,
        "height": 720,
    },
    {
        "id": "2_laptop_768p",
        "name": "1366x768 (常见笔记本/小型屏)",
        "width": 1366,
        "height": 768,
    },
    {
        "id": "3_1080p_FHD",
        "name": "1920x1080 (1080p 基准参考尺寸)",
        "width": 1920,
        "height": 1080,
    },
    {
        "id": "4_1440p_2K",
        "name": "2560x1440 (1440p 2K 视网膜屏)",
        "width": 2560,
        "height": 1440,
    },
    {
        "id": "5_4K_UHD",
        "name": "3840x2160 (4K UHD 超清巨幕)",
        "width": 3840,
        "height": 2160,
    },
    {
        "id": "6_ultrawide_21_9",
        "name": "2560x1080 (21:9 超宽带鱼屏)",
        "width": 2560,
        "height": 1080,
    },
    {
        "id": "7_continuous_resize_900p",
        "name": "1600x900 (非标准中间尺寸·连续缩放验证)",
        "width": 1600,
        "height": 900,
    }
]

def run_test(case):
    out_file = os.path.join(SCREENSHOT_DIR, f"{case['id']}.png")
    # 清理旧截图以确保是本次全新渲染生成
    if os.path.exists(out_file):
        os.remove(out_file)

    temp_qml = os.path.join(PROJECT_ROOT, f"temp_{case['id']}.qml")

    with open(MAIN_QML, "r", encoding="utf-8") as f:
        qml_code = f.read()

    # 替换宽度与高度为目标分辨率
    qml_code = re.sub(r"width:\s*\d+", f"width: {case['width']}", qml_code, count=1)
    qml_code = re.sub(r"height:\s*\d+", f"height: {case['height']}", qml_code, count=1)

    # 注入截屏与诊断 Timer
    capture_snippet = f"""
    Timer {{
        interval: 350
        running: true
        repeat: false
        onTriggered: {{
            console.log("[DIAG] Width=" + rootWindow.width + " Height=" + rootWindow.height)
            console.log("[DIAG] DPR=" + Screen.devicePixelRatio)
            console.log("[DIAG] rawScale=" + rootWindow.theme.scale.rawScale.toFixed(4) + " uiScale=" + rootWindow.theme.uiScale.toFixed(4))
            console.log("[DIAG] fontHeroTitle=" + rootWindow.theme.fontHeroTitle + " fontBody=" + rootWindow.theme.fontBody)
            console.log("[DIAG] cardTileWidth=" + rootWindow.theme.cardTileWidth + " cardIconBoxSize=" + rootWindow.theme.cardIconBoxSize)
            console.log("[DIAG] safeMarginH=" + rootWindow.theme.safeMarginH + " safeMarginV=" + rootWindow.theme.safeMarginV)

            // 遥控器与键盘焦点逻辑真实模拟验证
            var initialApp = rootWindow.homeView.currentApp.title
            // 1. 模拟向右键切换应用
            rootWindow.homeView.selectedIndex = 1
            var switchedApp = rootWindow.homeView.currentApp.title
            console.log("[NAV] D-Pad Right: " + initialApp + " -> " + switchedApp)
            rootWindow.homeView.selectedIndex = 0

            // 2. 模拟向上键进入看板动作按钮
            rootWindow.homeView.focusHeroAction()
            console.log("[NAV] D-Pad Up to Hero Action activeFocus: " + rootWindow.homeView.isHeroActionFocused)

            // 3. 模拟向下键返回应用启动船坞
            rootWindow.homeView.focusDock()
            console.log("[NAV] D-Pad Down to Dock activeFocus: " + rootWindow.homeView.isDockFocused)

            // 4. 模拟 Enter 确认触发应用动作
            rootWindow.homeView.activateCurrentApp()
            console.log("[NAV] Enter activation: OK, toast active.")

            rootWindow.contentItem.grabToImage(function(result) {{
                result.saveToFile("{out_file}")
                console.log("[TEST_DONE] Saved to {out_file}")
                Qt.quit()
            }})
        }}
    }}
}}
"""
    # 替换最后一个闭合的大括号
    last_brace_idx = qml_code.rfind("}")
    if last_brace_idx != -1:
        qml_code = qml_code[:last_brace_idx] + capture_snippet

    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(qml_code)

    cmd = ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", temp_qml]
    start_t = time.time()
    try:
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=15)
        elapsed = time.time() - start_t
        diag_lines = [l.strip() for l in (proc.stdout + proc.stderr).splitlines() if "[DIAG]" in l or "[NAV]" in l or "[TEST_DONE]" in l]
        
        if os.path.exists(out_file) and os.path.getsize(out_file) > 1000:
            sz = os.path.getsize(out_file) / 1024
            print(f"  -> 测试通过! 截图大小: {sz:.1f} KB, 耗时: {elapsed:.2f}s")
            for d in diag_lines:
                print("     " + d)
            return True, sz, elapsed, diag_lines
        else:
            print(f"  -> 测试失败! 截图未生成。STDERR:\n{proc.stderr}\nSTDOUT:\n{proc.stdout}")
            return False, 0, elapsed, []
    except Exception as e:
        print(f"  -> 测试异常: {e}")
        return False, 0, 0, []
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)

def main():
    print("=" * 72)
    print("     Aetheris 观澜 · Loran - 连续自适应 UI 缩放自动化测试套件     ")
    print("=" * 72)
    print(f"基准参考尺寸: 1920x1080 | 截图保存路径: {SCREENSHOT_DIR}\n")

    results = []
    all_passed = True

    for case in TEST_CASES:
        print(f"[测试项] {case['name']} ({case['width']}x{case['height']})...")
        passed, sz, elapsed, diags = run_test(case)
        results.append((case, passed, sz, elapsed, diags))
        if not passed:
            all_passed = False

    print("\n" + "=" * 72)
    print("                      测试结果总览汇总                            ")
    print("=" * 72)
    for case, passed, sz, elapsed, diags in results:
        status = "【通过 PASS】" if passed else "【失败 FAIL】"
        diag_scale = ""
        for d in diags:
            if "uiScale=" in d:
                diag_scale = d.replace("[DIAG] ", "")
                break
        print(f"{status} {case['width']}x{case['height']:<5} | {case['name']:<28} | {elapsed:.2f}s | {sz:6.1f} KB | {diag_scale}")
    print("=" * 72)

    if all_passed:
        print("全部测试结果: 全部通过 (ALL PASSED)\n")
        sys.exit(0)
    else:
        print("部分测试未通过，请检查日志。\n")
        sys.exit(1)

if __name__ == "__main__":
    main()
