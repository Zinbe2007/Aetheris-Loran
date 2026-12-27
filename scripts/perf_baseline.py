#!/usr/bin/env python3
"""Aetheris Phase 2 performance baseline sampler.

Samples the real Shell process tree (Shell + WebEngine children + Apple daemon):
RSS, CPU%, threads, file descriptors, process count. Also measures cold-start
screenshot wall time. Values are written as JSON and a human summary.

Usage:
  python3 scripts/perf_baseline.py --duration 30 --output /tmp/opencode/phase2/baseline.json
"""
import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")
PAGE_SIZE = os.sysconf("SC_PAGE_SIZE")


def read_status(pid):
    try:
        with open(f"/proc/{pid}/status", encoding="utf-8") as f:
            data = {}
            for line in f:
                if ":" in line:
                    k, v = line.split(":", 1)
                    data[k.strip()] = v.strip()
            return data
    except OSError:
        return {}


def read_cmdline(pid):
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            return f.read().replace(b"\0", b" ").decode("utf-8", "replace")
    except OSError:
        return ""


def all_pids():
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            yield int(entry)


def tree_pids(root_pid, home):
    """Root pid + Apple daemon + all descendants (including Chrome children)."""
    pids = {root_pid}

    # 先把本测试 HOME 下的 Apple daemon 纳入，再从所有根节点做一次
    # 完整 descendant 闭包，才能把 daemon 拉起的 Chrome/渲染进程计入。
    for pid in all_pids():
        cmd = read_cmdline(pid)
        if "backend/daemon.js" in cmd and home in cmd:
            pids.add(pid)
        elif "chrome" in cmd.lower() and home in cmd:
            # daemon 退出后 Chrome 可能被 reparent；通过临时 HOME 路径追踪孤儿。
            pids.add(pid)
    pidfile = os.path.join(home, ".config", "aetheris", "aetheris_music.pid")
    try:
        with open(pidfile, encoding="utf-8") as f:
            daemon_pid = int(f.read().strip())
        if os.path.exists(f"/proc/{daemon_pid}"):
            pids.add(daemon_pid)
    except (OSError, ValueError):
        pass

    changed = True
    while changed:
        changed = False
        for pid in all_pids():
            try:
                with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
                    fields = f.read().split()
                ppid = int(fields[3])
            except (OSError, ValueError, IndexError):
                continue
            if ppid in pids and pid not in pids:
                pids.add(pid)
                changed = True
    return pids


def sample_tree(root_pid, home, prev_cpu=None, prev_time=None):
    pids = sorted(tree_pids(root_pid, home))
    rss_kb = 0
    threads = 0
    fds = 0
    cpu_ticks = 0
    for pid in pids:
        status = read_status(pid)
        try:
            rss_kb += int(status.get("VmRSS", "0 kB").split()[0])
            threads += int(status.get("Threads", "0"))
            fds += len(os.listdir(f"/proc/{pid}/fd"))
        except (OSError, ValueError):
            pass
        try:
            with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
                fields = f.read().split()
            cpu_ticks += int(fields[13]) + int(fields[14])
        except (OSError, ValueError, IndexError):
            pass
    cpu_percent = None
    now = time.time()
    if prev_cpu is not None and prev_time is not None and now > prev_time:
        hz = os.sysconf("SC_CLK_TCK")
        cpu_percent = ((cpu_ticks - prev_cpu) / hz) / (now - prev_time) * 100.0
    return {
        "timestamp": now,
        "processes": len(pids),
        "rss_kb": rss_kb,
        "threads": threads,
        "fds": fds,
        "cpu_ticks": cpu_ticks,
        "cpu_percent": cpu_percent,
        "pids": pids,
    }


def cold_start_runs(binary, runs=3):
    tmp = tempfile.mkdtemp(prefix="aetheris-perf-start-")
    os.makedirs(os.path.join(tmp, "run"), mode=0o700, exist_ok=True)
    env = os.environ.copy()
    env.update({
        "HOME": tmp,
        "XDG_CONFIG_HOME": os.path.join(tmp, ".config"),
        "XDG_CACHE_HOME": os.path.join(tmp, ".cache"),
        "XDG_RUNTIME_DIR": os.path.join(tmp, "run"),
        "AETHERIS_MUSIC_SOCKET": os.path.join(tmp, "run", "music.sock"),
        "AETHERIS_MUSIC_CONFIG_DIR": os.path.join(tmp, ".config", "aetheris"),
        "QT_QPA_PLATFORM": "offscreen",
        "AETHERIS_TEST_MOCK_POWER": "1",
        "AETHERIS_ALLOW_MULTI_INSTANCE": "1",
        "AETHERIS_SCREENSHOT_DELAY_MS": "0",
    })
    times = []
    try:
        for _ in range(runs):
            t0 = time.time()
            subprocess.run([binary, "--screenshot-home"], env=env, cwd=ROOT,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=30)
            times.append(round(time.time() - t0, 3))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return times


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--duration", type=int, default=30)
    parser.add_argument("--interval", type=float, default=1.0)
    parser.add_argument("--output", default="/tmp/opencode/phase2/perf_baseline.json")
    parser.add_argument("--binary", default=BIN)
    args = parser.parse_args()

    binary = args.binary
    if not os.path.exists(binary):
        print(f"FAIL: binary not found: {binary}")
        return 1

    home = tempfile.mkdtemp(prefix="aetheris-perf-")
    env = os.environ.copy()
    runtime_dir = os.path.join(home, "run")
    os.makedirs(runtime_dir, mode=0o700, exist_ok=True)
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "XDG_RUNTIME_DIR": runtime_dir,
        "QT_QPA_PLATFORM": "offscreen",
        "AETHERIS_TEST_MOCK_POWER": "1",
        "AETHERIS_ALLOW_MULTI_INSTANCE": "1",
        "AETHERIS_INPUT_AUTOSTART": "0",
        "AETHERIS_MUSIC_SOCKET": os.path.join(runtime_dir, "music.sock"),
        "AETHERIS_MUSIC_CONFIG_DIR": os.path.join(home, ".config", "aetheris"),
    })
    log = open(os.path.join(home, "shell.log"), "w", encoding="utf-8")
    proc = subprocess.Popen([binary, "--view", "home"], env=env, cwd=ROOT,
                            stdout=log, stderr=subprocess.STDOUT)
    samples = []
    try:
        time.sleep(3.0)
        prev_cpu = None
        prev_time = None
        end = time.time() + args.duration
        while time.time() < end:
            sample = sample_tree(proc.pid, home, prev_cpu, prev_time)
            prev_cpu = sample["cpu_ticks"]
            prev_time = sample["timestamp"]
            samples.append(sample)
            time.sleep(args.interval)
    finally:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=3)
        log.close()

    base = samples[len(samples) // 4] if len(samples) >= 4 else (samples[0] if samples else {})
    peak = max(samples, key=lambda s: s["rss_kb"]) if samples else {}
    last = samples[-1] if samples else {}
    cpu_values = [s["cpu_percent"] for s in samples if s["cpu_percent"] is not None]

    # 给异步退出一点时间，再判断是否有孤儿进程。
    residual = []
    for _ in range(20):
        residual = [p for p in tree_pids(proc.pid, home) if p != proc.pid]
        if not residual:
            break
        time.sleep(0.15)

    qml_errors = 0
    try:
        with open(os.path.join(home, "shell.log"), encoding="utf-8", errors="replace") as f:
            text = f.read()
        for token in ("Type .* unavailable", "ReferenceError", "Cannot assign",
                      "is not defined", "Cannot override FINAL"):
            qml_errors += len(re.findall(token, text))
    except OSError:
        pass

    result = {
        "duration_sec": args.duration,
        "samples": len(samples),
        "shell_plus_children": {
            "baseline": base,
            "peak": peak,
            "last": last,
            "cpu_percent_avg": round(sum(cpu_values) / len(cpu_values), 2) if cpu_values else None,
            "cpu_percent_peak": round(max(cpu_values), 2) if cpu_values else None,
            "rss_growth_kb": (last.get("rss_kb", 0) - base.get("rss_kb", 0))
                             if base and last else None,
        },
        "cold_start_screenshot_sec": cold_start_runs(binary, 3),
        "residual_processes": residual,
        "qml_error_lines": qml_errors,
    }
    os.makedirs(os.path.dirname(args.output), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=2)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    shutil.rmtree(home, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())