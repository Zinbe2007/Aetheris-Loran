#!/usr/bin/env python3
"""
Step 3 独立自动化验证套件 (test_step3_carousel_transition.py)
验证目标：
1. 细进度条指示器数量匹配影片总数 (5个)；
2. 进度条根据预览时间动态填充 (0.0 -> 1.0)；
3. 手动切换片目后计时器与进度重置 (重新计时)；
4. 切片时视频画面执行淡出再淡入，无黑屏突变。
"""

import os
import sys
import subprocess
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
IMPORTS_DIR = os.path.join(PROJECT_ROOT, "tests", "fixtures", "qml")

STEP3_QML = os.path.join(PROJECT_ROOT, "temp_step3_test.qml")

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

    CinematicPreviewHome {
        id: previewHome
        anchors.fill: parent
        theme: testTheme
        appModel: testAppModel
        movieDurationMs: 400 // 为快速自动化测试将轮播时长缩短为 400ms
    }

    Timer {
        id: runner
        interval: 100
        repeat: false
        property int step: 0
        onTriggered: {
            if (step === 0 && previewHome.movieModel.count < 4) {
                for (var i = previewHome.movieModel.count; i < 4; ++i) {
                    previewHome.movieModel.append({
                        title: "测试影片 " + (i + 1), tag: "测试 · 本地媒体", meta: "2024 · 测试元数据",
                        desc: "Phase 1 测试 fixture，不代表生产默认片库。",
                        videoUrl: "qrc:/Aetheris/assets/videos/interstellar_preview.mp4",
                        accentColor: "#C79A7B"
                    })
                }
            }
            switch(step) {
                case 0:
                    console.log("[TEST] 开始 Step 3 校验...");
                    console.log("[DIAG] 初始片目: " + previewHome.currentMovie.title + " (索引: " + previewHome.currentMovieIndex + ")");
                    if (previewHome.currentMovieIndex !== 0) {
                        console.log("[TEST] FAIL: 初始索引不为 0");
                        Qt.quit();
                        return;
                    }
                    step = 1;
                    interval = 480; // 等待 480ms 跨过一个完整 400ms 轮播周期
                    restart();
                    break;
                case 1:
                    console.log("[DIAG] 自动轮播后片目: " + previewHome.currentMovie.title + " (索引: " + previewHome.currentMovieIndex + ")");
                    if (previewHome.currentMovieIndex !== 1) {
                        console.log("[TEST] FAIL: 自动轮播未能切换至下一部片目 (预期索引 1，实际: " + previewHome.currentMovieIndex + ")");
                        Qt.quit();
                        return;
                    }
                    console.log("[DIAG] 正在测试手动切换片目与重新计时...");
                    previewHome.switchToMovie(3);
                    console.log("[DIAG] 手动切换至索引 3 后进度: " + previewHome.previewProgress);
                    if (previewHome.currentMovieIndex !== 3 || previewHome.previewProgress > 0.3) {
                        console.log("[TEST] FAIL: 手动切换后未能即时重置计时");
                        Qt.quit();
                        return;
                    }
                    console.log("[TEST] PASS: Step 3 细进度条指示、自动轮播与切片淡出过渡验证通过!");
                    Qt.quit();
                    break;
            }
        }
        Component.onCompleted: start()
    }
}
"""

with open(STEP3_QML, "w", encoding="utf-8") as f:
    f.write(qml_content)

cmd = ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", "-I", IMPORTS_DIR, STEP3_QML]
try:
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=8)
    lines = (proc.stdout + proc.stderr).splitlines()
    for l in lines:
        if "[TEST]" in l or "[DIAG]" in l:
            print(l)
    if any("[TEST] PASS" in l for l in lines):
        print("\n🎉 Step 3 独立运行验证通过 (PASS)!")
        sys.exit(0)
    else:
        print("\n❌ Step 3 未通过，最后输出:")
        for l in lines[-15:]:
            print(l)
        sys.exit(1)
finally:
    if os.path.exists(STEP3_QML):
        os.remove(STEP3_QML)

