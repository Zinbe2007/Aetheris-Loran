#!/usr/bin/env python3
"""Phase 1 回归：未配置天气坐标时不得显示/请求任何天气。

覆盖 Qt 的 Number("") === 0 陷阱：空环境变量不能被当成 (0,0)。
"""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
QML = os.path.join(ROOT, "tests", "test_weather.qml")


def main():
    env = os.environ.copy()
    env.setdefault("QT_ASSUME_STDERR_HAS_CONSOLE", "1")
    for key in ("AETHERIS_WEATHER_LAT", "AETHERIS_WEATHER_LON"):
        env.pop(key, None)
    proc = subprocess.run(["/usr/lib/qt6/bin/qml", "-platform", "offscreen", "-I", ROOT, QML],
                          cwd=ROOT, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, timeout=30)
    print(proc.stdout.strip())
    ok = proc.returncode == 0 and "[WEATHER-TEST] PASS" in proc.stdout
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())