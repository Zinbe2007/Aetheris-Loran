#!/usr/bin/env python3
"""Phase 2: 性能基线冒烟测试（真实进程树采样 30s）。

阈值基于 Phase 2 首次实测基线，仅用于捕获明显回归：
- 空闲 CPU 平均 < 20%
- 30s RSS 增长 < 100 MB
- 线程 < 200，FD < 400（含 WebEngine/Apple backend）
- 冷启动截图退出 < 5s
"""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "scripts", "perf_baseline.py")
BIN = os.path.join(ROOT, "build", "appAetherisLoran")


def main():
    if not os.path.exists(BIN):
        print("FAIL: binary missing")
        return 1
    out = tempfile.mktemp(prefix="aetheris-phase2-perf-", suffix=".json")
    try:
        proc = subprocess.run([sys.executable, SCRIPT, "--binary", BIN,
                               "--duration", "30", "--output", out],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=120)
        print(proc.stdout[-1800:])
        if proc.returncode != 0:
            print("FAIL: baseline sampler failed")
            return 1
        data = json.load(open(out, encoding="utf-8"))
        base = data["shell_plus_children"]
        growth_mb = (base.get("rss_growth_kb") or 0) / 1024.0
        cpu_avg = base.get("cpu_percent_avg") or 0
        last = base.get("last") or {}
        starts = data.get("cold_start_screenshot_sec") or [99]
        checks = [
            ("idle cpu avg < 20%", cpu_avg < 20.0),
            ("30s rss growth < 100MB", growth_mb < 100.0),
            ("threads < 200", int(last.get("threads", 0)) < 200),
            ("fds < 400", int(last.get("fds", 0)) < 400),
            ("cold start < 5s", max(starts) < 5.0),
        ]
        ok = True
        for name, passed in checks:
            print(("PASS" if passed else "FAIL") + ": " + name)
            ok = ok and passed
        print(f"INFO: cpu_avg={cpu_avg}% rss_growth={growth_mb:.1f}MB "
              f"threads={last.get('threads')} fds={last.get('fds')} start={starts}")
        print("RESULT:", "PASS" if ok else "FAIL")
        return 0 if ok else 1
    finally:
        if os.path.exists(out):
            os.remove(out)


if __name__ == "__main__":
    sys.exit(main())