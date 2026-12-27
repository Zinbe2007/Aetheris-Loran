#!/usr/bin/env python3
"""Phase 2: 真实 WebEngine 后台标签冻结测试。"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")


def main():
    if not os.path.exists(BIN) or not os.environ.get("DISPLAY"):
        print("SKIP: binary or DISPLAY missing")
        return 0
    home = tempfile.mkdtemp(prefix="aetheris-phase2-freeze-")
    env = os.environ.copy()
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "XDG_RUNTIME_DIR": os.path.join(home, "run"),
        "QT_QPA_PLATFORM": "xcb",
        "AETHERIS_TEST_MOCK_POWER": "1",
    })
    os.makedirs(env["XDG_RUNTIME_DIR"], exist_ok=True)
    try:
        proc = subprocess.run([BIN, "--test-browser-freeze"], env=env, cwd=ROOT,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=30)
        print(proc.stdout.strip()[-2000:])
        ok = proc.returncode == 0 and "[TEST-BROWSER-FREEZE]" in proc.stdout \
             and "result= PASS" in proc.stdout
        print("RESULT:", "PASS" if ok else "FAIL")
        return 0 if ok else 1
    finally:
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())