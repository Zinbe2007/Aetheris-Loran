#!/usr/bin/env python3
"""Phase 1: 媒体库真实性测试。

- 有本地文件 + NFO 时，片库必须从真实扫描产生，并读取 NFO 评分；
- 空目录时必须返回 0 条目，不得出现默认 5 部影片；
- 不使用 Mock：直接运行正式 C++ 二进制。
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")
SAMPLE = os.path.join(ROOT, "assets", "videos", "interstellar_preview.mp4")


def run(home):
    env = os.environ.copy()
    env["HOME"] = home
    env["XDG_CONFIG_HOME"] = os.path.join(home, ".config")
    env["XDG_CACHE_HOME"] = os.path.join(home, ".cache")
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["AETHERIS_TEST_MOCK_POWER"] = "1"
    proc = subprocess.run([BIN, "--test-media-library"], env=env,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=40)
    return proc.returncode, proc.stdout


def main():
    if not os.path.exists(BIN):
        print(f"FAIL: binary not found: {BIN}")
        return 1

    ok = True
    with tempfile.TemporaryDirectory(prefix="aetheris-phase1-media-") as home:
        videos = os.path.join(home, "Videos")
        os.makedirs(videos)
        shutil.copyfile(SAMPLE, os.path.join(videos, "TestMovie.2024.mp4"))
        with open(os.path.join(videos, "TestMovie.2024.nfo"), "w", encoding="utf-8") as f:
            f.write("<movie><title>测试影片</title><plot>NFO 简介</plot>"
                    "<year>2024</year><rating>7.7</rating></movie>")
        rc, out = run(home)
        print(out.strip())
        if rc != 0 or "count= 1" not in out or 'title= "测试影片"' not in out \
                or 'rating= 7.7' not in out or 'source= "本地 NFO"' not in out:
            print("FAIL: 有媒体文件时未产生真实片库/NFO 元数据")
            ok = False
        banned = ["星际穿越", "沙丘 2", "奥本海默", "流浪地球", "边缘行者"]
        if any(name in out for name in banned):
            print("FAIL: 仍出现默认假影片")
            ok = False

    with tempfile.TemporaryDirectory(prefix="aetheris-phase1-empty-") as home:
        rc, out = run(home)
        print(out.strip())
        if rc != 0 or "count= 0" not in out:
            print("FAIL: 空媒体目录应返回 0 条目")
            ok = False

    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())