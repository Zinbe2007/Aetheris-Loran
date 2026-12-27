#!/usr/bin/env python3
"""Low-end steady-state sampler for Aetheris.

Runs the real Shell offscreen with software rendering, waits for startup to
settle, then samples the process tree CPU/RSS for a fixed window. Intended to
be wrapped by `taskset`/cgroup limits to emulate 2 vCPU / 4 GiB.

Usage:
  taskset -c 0,1 python3 scripts/perf_lowend.py --warmup 15 --duration 20
"""
import argparse
import json
import os
import subprocess
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")


def cmdline(pid):
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            return f.read().replace(b"\0", b" ").decode("utf-8", "replace")
    except OSError:
        return ""


def parent(pid):
    try:
        with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
            return int(f.read().split()[3])
    except (OSError, ValueError, IndexError):
        return -1


def tree(root_pid):
    pids, frontier = [], [root_pid]
    while frontier:
        pid = frontier.pop()
        if pid in pids:
            continue
        pids.append(pid)
        for entry in os.listdir("/proc"):
            if entry.isdigit() and parent(int(entry)) == pid:
                frontier.append(int(entry))
    return pids


def rss_kb(pid):
    try:
        with open(f"/proc/{pid}/status", encoding="utf-8") as f:
            for line in f:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1])
    except OSError:
        pass
    return 0


def cpu_ticks(pid):
    try:
        with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
            fields = f.read().split()
        return int(fields[13]) + int(fields[14])
    except (OSError, ValueError, IndexError):
        return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--warmup", type=int, default=15)
    parser.add_argument("--duration", type=int, default=20)
    parser.add_argument("--output", default="/tmp/aetheris-perf/lowend.json")
    args = parser.parse_args()

    home = tempfile.mkdtemp(prefix="aetheris-lowend-")
    runtime = os.path.join(home, "run")
    os.makedirs(runtime, mode=0o700, exist_ok=True)
    env = os.environ.copy()
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "XDG_RUNTIME_DIR": runtime,
        "QT_QPA_PLATFORM": "offscreen",
        "QT_QUICK_BACKEND": "software",
        "AETHERIS_TEST_MOCK_POWER": "1",
        "AETHERIS_ALLOW_MULTI_INSTANCE": "1",
        "AETHERIS_DISABLE_AUTO_SCAN": "1",
        "AETHERIS_INPUT_AUTOSTART": "0",
        "AETHERIS_MUSIC_SOCKET": os.path.join(runtime, "music.sock"),
        "AETHERIS_MUSIC_CONFIG_DIR": os.path.join(home, ".config", "aetheris"),
    })
    start = time.time()
    proc = subprocess.Popen([BIN, "--view", "home"], env=env, cwd=ROOT,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # First-frame approximation: wait until the main process is up; the exact
    # cold-start number comes from scripts/perf_baseline.py.
    while time.time() - start < 10 and proc.poll() is None:
        if rss_kb(proc.pid) > 100000:
            break
        time.sleep(0.05)
    first_frame = time.time() - start
    time.sleep(max(0, args.warmup - (time.time() - start)))

    pids = tree(proc.pid)
    prev = {pid: cpu_ticks(pid) for pid in pids}
    t0 = time.time()
    samples = []
    while time.time() - t0 < args.duration and proc.poll() is None:
        time.sleep(1.0)
        pids = tree(proc.pid)
        total_ticks = sum(cpu_ticks(pid) for pid in pids)
        now = time.time()
        hz = os.sysconf("SC_CLK_TCK")
        cpu = ((total_ticks - sum(prev.values())) / hz) / max(0.001, now - t0) * 100.0
        prev = {pid: cpu_ticks(pid) for pid in pids}
        samples.append({
            "t": round(now - t0, 2),
            "cpu_percent": round(cpu, 2),
            "rss_kb": sum(rss_kb(pid) for pid in pids),
            "processes": len(pids),
        })
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
    result = {
        "cpu_percent_avg": round(sum(s["cpu_percent"] for s in samples) / max(1, len(samples)), 2),
        "cpu_percent_max": max((s["cpu_percent"] for s in samples), default=0),
        "rss_kb_avg": int(sum(s["rss_kb"] for s in samples) / max(1, len(samples))),
        "rss_kb_last": samples[-1]["rss_kb"] if samples else 0,
        "rss_growth_kb": (samples[-1]["rss_kb"] - samples[0]["rss_kb"]) if len(samples) > 1 else 0,
        "processes": samples[-1]["processes"] if samples else 0,
        "first_frame_sec": round(first_frame, 2),
        "warmup_sec": args.warmup,
        "duration_sec": args.duration,
        "samples": samples,
    }
    os.makedirs(os.path.dirname(args.output), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)
    print(json.dumps({k: v for k, v in result.items() if k != "samples"},
                     ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
