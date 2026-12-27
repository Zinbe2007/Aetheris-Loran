#!/usr/bin/env python3
"""
Phase 0 生命周期回归：AETH-001 / AETH-019

- 反复执行“首页视频播放中退出”，要求正常退出码、无 QML FINAL 错误；
- 若启用 AETHERIS_SHUTDOWN_TRACE，断言 render context 先于 mpv handle 释放；
- 反复执行“切离影视页后退出”，验证 Loader 销毁路径；
- 退出后检查无残留 appAetherisLoran / daemon.js 进程。

可选环境变量：
  AETHERIS_QTMM_ROOT=/path/to/extracted/qtmultimedia
      将 root/usr/lib/... 与 root/usr/lib/.../qt6/qml 加入运行环境。
  AETHERIS_TEST_RUNS=10
"""
import os
import re
import shutil
import subprocess
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
BIN = os.path.join(PROJECT_ROOT, "build", "appAetherisLoran")
RUNS = int(os.environ.get("AETHERIS_TEST_RUNS", "5"))
TIMEOUT = 25


def build_env():
    env = os.environ.copy()
    env.setdefault("QT_QPA_PLATFORM", "xcb" if env.get("DISPLAY") else "offscreen")
    env.setdefault("AETHERIS_TEST_MOCK_POWER", "1")
    env["AETHERIS_SHUTDOWN_TRACE"] = "1"
    root = env.get("AETHERIS_QTMM_ROOT")
    if root:
        libdir = os.path.join(root, "usr", "lib", "x86_64-linux-gnu")
        qmldir = os.path.join(libdir, "qt6", "qml")
        plugdir = os.path.join(libdir, "qt6", "plugins")
        env["LD_LIBRARY_PATH"] = libdir + ":" + env.get("LD_LIBRARY_PATH", "")
        for key in ("QML_IMPORT_PATH", "QML2_IMPORT_PATH"):
            env[key] = qmldir + ":/usr/lib/x86_64-linux-gnu/qt6/qml:" + env.get(key, "")
        env["QT_PLUGIN_PATH"] = plugdir + ":/usr/lib/x86_64-linux-gnu/qt6/plugins:" + env.get("QT_PLUGIN_PATH", "")
    return env


def run_once(flag):
    proc = subprocess.run(
        [BIN, flag], cwd=PROJECT_ROOT, env=build_env(),
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=TIMEOUT)
    return proc.returncode, proc.stdout


def check_output(label, rc, output):
    ok = True
    if rc != 0:
        print(f"  FAIL {label}: exit={rc}")
        ok = False
    if "Cannot override FINAL" in output:
        print(f"  FAIL {label}: QML FINAL property error returned")
        ok = False
    if "AddressSanitizer" in output:
        print(f"  FAIL {label}: AddressSanitizer report detected")
        ok = False
    trace = re.findall(r"\[ShutdownTrace\] (MpvVideoRenderer|MediaPlayerController) destroyed", output)
    if len(trace) == 2 and trace != ["MpvVideoRenderer", "MediaPlayerController"]:
        print(f"  FAIL {label}: shutdown order {trace}")
        ok = False
    return ok


def residual_processes():
    found = []
    for proc in os.listdir("/proc"):
        if not proc.isdigit():
            continue
        try:
            with open(f"/proc/{proc}/cmdline", "rb") as f:
                data = f.read().replace(b"\0", b" ").decode("utf-8", "replace")
        except OSError:
            continue
        if BIN in data or "aetheris/backend/daemon.js" in data:
            found.append((proc, data.strip()))
    return found


def main():
    print("=" * 72)
    print("Phase 0 lifecycle regression (AETH-001 / AETH-019)")
    print("=" * 72)
    if not os.path.exists(BIN):
        print(f"FAIL: binary not found: {BIN}")
        return 1

    ok = True
    for i in range(1, RUNS + 1):
        rc, out = run_once("--screenshot-home")
        print(f"[{i}/{RUNS}] 首页视频播放中退出: exit={rc}")
        ok = check_output("playback-exit", rc, out) and ok

    for i in range(1, max(2, RUNS // 2) + 1):
        rc, out = run_once("--screenshot-home-index1")
        print(f"[{i}] 切离影视页后退出: exit={rc}")
        ok = check_output("page-switch-exit", rc, out) and ok

    time.sleep(0.5)
    residual = residual_processes()
    if residual:
        print("FAIL: residual processes:")
        for pid, cmd in residual:
            print(f"  {pid}: {cmd[:180]}")
        ok = False
    else:
        print("PASS: no residual app/backend processes")

    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())