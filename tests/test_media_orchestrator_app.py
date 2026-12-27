#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 系统级媒体调度中心实机接线验收

验证真实应用进程内：
1. NativeMediaOrchestrator 已注入 QML 上下文；
2. 音乐 / 影视 / 浏览器三类 Provider 已注册；
3. 默认媒体策略为单一活动音频会话 (exclusive)；
4. 应用退出时不会残留媒体调度状态。
"""

import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
APP_BIN = os.path.join(PROJECT_ROOT, "build", "appAetherisLoran")


def main():
    env = os.environ.copy()
    env.setdefault("QT_QPA_PLATFORM", "offscreen")
    env.setdefault("AETHERIS_MUSIC_SOCKET", "/tmp/aetheris-orch-test.sock")
    env.setdefault("AETHERIS_MUSIC_CONFIG_DIR", "/tmp/aetheris-orch-test-config")

    proc = subprocess.run(
        [APP_BIN, "--windowed", "--test-media-orchestrator"],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=25,
        env=env,
    )
    output = proc.stdout or ""
    print(output)

    if proc.returncode != 0:
        print(f"❌ 调度中心实机验收失败，退出码 {proc.returncode}")
        return 1

    required = [
        "[MediaOrchestrator] 已注册 Provider: \"music.apple\"",
        "[MediaOrchestrator] 已注册 Provider: \"video.library\"",
        "[MediaOrchestrator] 已注册 Provider: \"browser.web\"",
        "[MediaOrchestrator] 已注册 Provider: \"android.runtime\"",
        "[TEST-MEDIA-ORCH] policy= \"exclusive\"",
        "result= PASS",
        "[MediaOrchestrator] 系统媒体退出清理完成",
    ]
    missing = [line for line in required if line not in output]
    if missing:
        print("❌ 缺少关键调度中心日志:")
        for line in missing:
            print("   -", line)
        return 1

    print("🎉 系统媒体调度中心实机验收通过：4 个 Provider 注册、exclusive 策略与退出清理全部正常")
    return 0


if __name__ == "__main__":
    sys.exit(main())