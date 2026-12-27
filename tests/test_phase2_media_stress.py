#!/usr/bin/env python3
"""Phase 2: 媒体扫描压力 / GUI 响应性测试（真实二进制，20 个视频文件）。"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")
SAMPLE = os.path.join(ROOT, "assets", "videos", "interstellar_preview.mp4")
COUNT = 20


def run(home):
    env = os.environ.copy()
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "XDG_RUNTIME_DIR": os.path.join(home, "run"),
        "QT_QPA_PLATFORM": "offscreen",
        "AETHERIS_TEST_MOCK_POWER": "1",
    })
    os.makedirs(env["XDG_RUNTIME_DIR"], exist_ok=True)
    return subprocess.run([BIN, "--test-media-library"], env=env, cwd=ROOT,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=60)


def main():
    if not os.path.exists(BIN):
        print("FAIL: binary missing")
        return 1
    home = tempfile.mkdtemp(prefix="aetheris-phase2-media-")
    try:
        videos = os.path.join(home, "Videos")
        os.makedirs(videos)
        for i in range(COUNT):
            shutil.copyfile(SAMPLE, os.path.join(videos, f"Stress{i:02d}.2024.mp4"))
        proc = run(home)
        print(proc.stdout[-2500:])
        gap = re.search(r"ui_max_gap_ms= (\d+)", proc.stdout)
        count = re.search(r"count= (\d+)", proc.stdout)
        ok = proc.returncode == 0
        if not count or int(count.group(1)) != COUNT:
            print("FAIL: scan count mismatch")
            ok = False
        if not gap or int(gap.group(1)) > 700:
            print("FAIL: GUI heartbeat gap too large (scanner/thumbnail blocking?)")
            ok = False
        if "段错误" in proc.stdout or "SIGSEGV" in proc.stdout:
            ok = False
        cancel_env = os.environ.copy()
        cancel_env.update({
            "HOME": home,
            "XDG_CONFIG_HOME": os.path.join(home, ".config"),
            "XDG_CACHE_HOME": os.path.join(home, ".cache"),
            "XDG_RUNTIME_DIR": os.path.join(home, "run"),
            "QT_QPA_PLATFORM": "offscreen",
            "AETHERIS_TEST_MOCK_POWER": "1",
        })
        cancel_proc = subprocess.run([BIN, "--test-media-cancel"], env=cancel_env, cwd=ROOT,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     text=True, timeout=20)
        print(cancel_proc.stdout[-800:])
        if cancel_proc.returncode != 0 or "result=PASS" not in cancel_proc.stdout:
            print("FAIL: media scan cancellation failed")
            ok = False
        print("RESULT:", "PASS" if ok else "FAIL")
        return 0 if ok else 1
    finally:
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())