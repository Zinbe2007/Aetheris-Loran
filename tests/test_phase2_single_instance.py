#!/usr/bin/env python3
"""Phase 2: 单实例锁与第二实例激活转发测试。"""
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")


def main():
    if not os.path.exists(BIN):
        print("FAIL: binary missing")
        return 1
    tmp = tempfile.mkdtemp(prefix="aetheris-phase2-si-")
    env = os.environ.copy()
    env.update({
        "HOME": tmp,
        "XDG_CONFIG_HOME": os.path.join(tmp, ".config"),
        "XDG_CACHE_HOME": os.path.join(tmp, ".cache"),
        "XDG_RUNTIME_DIR": os.path.join(tmp, "run"),
        "QT_QPA_PLATFORM": "offscreen",
        "AETHERIS_TEST_MOCK_POWER": "1",
    })
    os.makedirs(env["XDG_RUNTIME_DIR"], exist_ok=True)
    first_log = open(os.path.join(tmp, "first.log"), "w", encoding="utf-8")
    first = subprocess.Popen([BIN, "--view", "home"], env=env, cwd=ROOT,
                             stdout=first_log, stderr=subprocess.STDOUT)
    ok = True
    try:
        time.sleep(3)
        second = subprocess.run([BIN, "--view", "media"], env=env, cwd=ROOT,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=12)
        print("second rc=", second.returncode)
        if second.returncode != 0:
            print(second.stdout[-1000:])
            ok = False
        time.sleep(1)
        first_log.flush()
        log = open(os.path.join(tmp, "first.log"), encoding="utf-8").read()
        if "顶层视图路由分发: media" not in log:
            print("FAIL: first instance did not receive --view media")
            print(log[-1500:])
            ok = False
        if not first.poll() is None:
            print("FAIL: first instance exited unexpectedly")
            ok = False
    finally:
        if first.poll() is None:
            first.send_signal(signal.SIGTERM)
        try:
            first.wait(timeout=8)
        except subprocess.TimeoutExpired:
            first.kill()
            first.wait(timeout=3)
        first_log.close()
        shutil.rmtree(tmp, ignore_errors=True)
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())