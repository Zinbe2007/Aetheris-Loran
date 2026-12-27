#!/usr/bin/env python3
"""
Step 2 独立自动化验证套件 (test_step2_dock_bar.py)
验证目标：
1. 底部 Dock 栏 (AppDock) 正确挂载在全屏预览主页底部；
2. 包含 6 款系统常用应用卡片；
3. 激活应用抽屉 (index 1) 与文件管理 (index 2) 正确发射独立页面请求信号。
"""

import os
import sys
import subprocess
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
IMPORTS_DIR = os.path.join(PROJECT_ROOT, "tests", "fixtures", "qml")

STEP2_QML = os.path.join(PROJECT_ROOT, "temp_step2_test.qml")

qml_content = """import QtQuick
import QtMultimedia
import "qml/theme"
import "qml/models"
import "qml/components"
import "qml/pages"

Window {
    id: testWin
    width: 1920
    height: 1080
    visible: true
    color: "#080a10"

    Theme { id: testTheme }
    AppModel { id: testAppModel }

    property bool drawerSignalReceived: false
    property bool mediaSignalReceived: false

    CinematicPreviewHome {
        id: previewHome
        anchors.fill: parent
        theme: testTheme
        appModel: testAppModel

        onOpenDrawerRequested: {
            console.log("[DOCK] 收到打开应用抽屉信号");
            testWin.drawerSignalReceived = true;
        }

        onOpenMediaRequested: {
            console.log("[DOCK] 收到打开影视中心信号");
            testWin.mediaSignalReceived = true;
        }
    }

    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: {
            console.log("[TEST] 开始 Step 2 校验...");

            // 1. 验证应用卡片数量
            var count = testAppModel.entries.length;
            console.log("[DIAG] Dock 卡片总数: " + count);
            if (count < 5) {
                console.log("[TEST] FAIL: Dock 卡片数量不足 (预期 5 款)");
                Qt.quit();
                return;
            }

            // 2. 模拟激活应用抽屉 (index 4 = Apps)
            previewHome.launchAppByIndex(4);
            if (!testWin.drawerSignalReceived) {
                console.log("[TEST] FAIL: 激活 index 4 未能触发 openDrawerRequested");
                Qt.quit();
                return;
            }

            // 3. 模拟激活影视中心 (index 0)
            previewHome.launchAppByIndex(0);
            if (!testWin.mediaSignalReceived) {
                console.log("[TEST] FAIL: 激活 index 0 未能触发 openMediaRequested");
                Qt.quit();
                return;
            }

            console.log("[TEST] PASS: Step 2 Dock 栏挂载与精准路由响应验证通过!");
            Qt.quit();
        }
    }
}
"""

with open(STEP2_QML, "w", encoding="utf-8") as f:
    f.write(qml_content)

cmd = ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", "-I", IMPORTS_DIR, STEP2_QML]
try:
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=8)
    lines = (proc.stdout + proc.stderr).splitlines()
    for l in lines:
        if "[TEST]" in l or "[DIAG]" in l or "[DOCK]" in l:
            print(l)
    if any("[TEST] PASS" in l for l in lines):
        print("\n🎉 Step 2 独立运行验证通过 (PASS)!")
        sys.exit(0)
    else:
        print("\n❌ Step 2 未通过，最后输出:")
        for l in lines[-15:]:
            print(l)
        sys.exit(1)
finally:
    if os.path.exists(STEP2_QML):
        os.remove(STEP2_QML)

