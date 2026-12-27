#!/usr/bin/env python3
"""Phase 2: 连续页面切换稳定性测试（预热 60 步后测量 120 步稳态增长）。"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")


def main():
    if not os.path.exists(BIN):
        print("FAIL: binary missing")
        return 1
    home = tempfile.mkdtemp(prefix="aetheris-phase2-pages-")
    env = os.environ.copy()
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "XDG_RUNTIME_DIR": os.path.join(home, "run"),
        "QT_QPA_PLATFORM": "offscreen",
        "AETHERIS_TEST_MOCK_POWER": "1",
        "AETHERIS_PAGE_CYCLES": "120",
        "AETHERIS_ALLOW_MULTI_INSTANCE": "1",
    })
    os.makedirs(env["XDG_RUNTIME_DIR"], exist_ok=True)
    try:
        proc = subprocess.run([BIN, "--test-page-cycle"], env=env, cwd=ROOT,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=90)
        print(proc.stdout[-1800:])
        growth = re.search(r"growth_kb= (-?\d+)", proc.stdout)
        ok = proc.returncode == 0 and "result= PASS" in proc.stdout
        if growth:
            print(f"INFO: steady-state RSS growth over 120 switches: {int(growth.group(1))/1024:.1f} MB")
        print("RESULT:", "PASS" if ok else "FAIL")
        return 0 if ok else 1
    finally:
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())