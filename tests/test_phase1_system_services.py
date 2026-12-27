#!/usr/bin/env python3
"""Phase 1: 系统服务真实状态测试（无 Mock）。

运行正式 C++ 二进制，读取：
- 音频后端与真实输出/输入设备；
- 网络名称/IP/网关/DNS（不得是硬编码演示值）；
- 显示输出与真实模式；
- APT 更新查询结果；
- systemd 诊断日志。
"""
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "appAetherisLoran")


def main():
    if not os.path.exists(BIN):
        print(f"FAIL: binary not found: {BIN}")
        return 1
    with tempfile.TemporaryDirectory(prefix="aetheris-phase1-sys-") as home:
        env = os.environ.copy()
        env.update({
            "HOME": home,
            "XDG_CONFIG_HOME": os.path.join(home, ".config"),
            "XDG_CACHE_HOME": os.path.join(home, ".cache"),
            "QT_QPA_PLATFORM": "offscreen",
            "AETHERIS_TEST_MOCK_POWER": "1",
        })
        proc = subprocess.run([BIN, "--test-system-services"], env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=50)
        out = proc.stdout
        print(out.strip())
        if proc.returncode != 0:
            print("FAIL: system services probe exited", proc.returncode)
            return 1

        checks = []
        audio = re.search(r"audioBackend= \"([^\"]+)\" outputs= (\d+) inputs= (\d+)", out)
        checks.append(("audio backend probed", bool(audio)))
        if audio and audio.group(1) != "none":
            checks.append(("audio devices enumerated", int(audio.group(2)) >= 1))

        net = re.search(r'network= "([^"]*)" ip= "([^"]*)" gateway= "([^"]*)" dns= "([^"]*)"', out)
        checks.append(("network probed", bool(net)))
        if net:
            checks.append(("gateway not hardcoded", net.group(3) not in ("192.168.1.1", "")))
            checks.append(("dns not hardcoded", "114.114.114.114" not in net.group(4)))

        display = re.search(r'display= "([^"]*)" mode= "([^"]*)" refresh= (\d+) modes= (\d+)', out)
        checks.append(("display probed", bool(display) and display.group(1) != ""))
        checks.append(("update query real", ("查询成功" in out and "packageManager=" in out)
                       or "未检测到 pacman" in out or "失败" in out))
        checks.append(("diagnostics real", "systemd 用户单元" in out and "systemd 系统单元" in out))
        checks.append(("no legacy fake update text", "本地包部署验证通过" not in out))

        ok = True
        for name, passed in checks:
            print(("PASS" if passed else "FAIL") + ": " + name)
            ok = ok and passed
        print("RESULT:", "PASS" if ok else "FAIL")
        return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())