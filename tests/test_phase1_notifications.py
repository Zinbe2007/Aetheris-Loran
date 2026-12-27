#!/usr/bin/env python3
"""Phase 1: 全局通知中心 + 功能状态模型单元测试（QML 运行时）。"""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
QML = os.path.join(ROOT, "tests", "test_notifications.qml")


def main():
    # Qt 6.12 在 stderr 非终端时会丢弃 QML console 输出；测试通过管道收集
    # 日志，必须显式要求 Qt 把 console 消息写到 stderr。
    env = os.environ.copy()
    env.setdefault("QT_ASSUME_STDERR_HAS_CONSOLE", "1")
    proc = subprocess.run(["/usr/lib/qt6/bin/qml", "-platform", "offscreen", "-I", ROOT, QML],
                          cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=30)
    print(proc.stdout.strip())
    ok = proc.returncode == 0 and "[TEST] PASS" in proc.stdout
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())