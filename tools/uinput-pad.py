#!/usr/bin/env python3
"""
Aetheris 验收夹具：uinput 虚拟游戏手柄
=========================================
在没有物理手柄的测试 VM 中创建标准 evdev gamepad，验证：
  - GamepadManager 的设备发现、打开与热插拔；
  - D-pad / A(BTN_SOUTH) / B(BTN_EAST) 的焦点与返回链路。

仅用于测试，不随产品安装。需要 root（/dev/uinput）。

用法：
  sudo python3 tools/uinput-pad.py --steps "down:1.2,a:0.6" --hold 20
  sudo python3 tools/uinput-pad.py --steps "" --hold 8   # 仅创建，测热插拔
"""
from __future__ import annotations

import argparse
import ctypes
import fcntl
import os
import re
import struct
import time

EV_SYN, EV_KEY, EV_ABS = 0x00, 0x01, 0x03
SYN_REPORT = 0x00

BTN = {
    "a": 0x130, "south": 0x130,
    "b": 0x131, "east": 0x131,
    "x": 0x133, "north": 0x132,
    "y": 0x134, "west": 0x133,
    "l1": 0x136, "r1": 0x137,
    "start": 0x13B, "select": 0x13A, "guide": 0x13C,
    "up": 0x220, "down": 0x221, "left": 0x222, "right": 0x223,
}
ABS = {"x": 0x00, "y": 0x01, "hatx": 0x10, "haty": 0x11}

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_ABSBIT = 0x40045567
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502


class InputEvent(ctypes.Structure):
    _fields_ = [
        ("sec", ctypes.c_long),
        ("usec", ctypes.c_long),
        ("type", ctypes.c_ushort),
        ("code", ctypes.c_ushort),
        ("value", ctypes.c_int),
    ]


class UInputUserDev(ctypes.Structure):
    _fields_ = [
        ("name", ctypes.c_char * 80),
        ("bustype", ctypes.c_ushort),
        ("vendor", ctypes.c_ushort),
        ("product", ctypes.c_ushort),
        ("version", ctypes.c_ushort),
        ("ff_effects_max", ctypes.c_uint32),
        ("absmax", ctypes.c_int32 * 64),
        ("absmin", ctypes.c_int32 * 64),
        ("absfuzz", ctypes.c_int32 * 64),
        ("absflat", ctypes.c_int32 * 64),
    ]


def emit(fd: int, ev_type: int, code: int, value: int) -> None:
    ev = InputEvent(0, 0, ev_type, code, value)
    os.write(fd, bytes(ev))
    os.write(fd, bytes(InputEvent(0, 0, EV_SYN, SYN_REPORT, 0)))


def create_device(device_name: str = "Aetheris Virtual Gamepad") -> int:
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_ABS)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_SYN)
    for code in sorted(set(BTN.values())):
        fcntl.ioctl(fd, UI_SET_KEYBIT, code)
    for code in ABS.values():
        fcntl.ioctl(fd, UI_SET_ABSBIT, code)

    dev = UInputUserDev()
    dev.name = device_name.encode("utf-8")[:79]
    dev.bustype = 0x03  # BUS_USB
    dev.vendor = 0x045E
    dev.product = 0x028E
    dev.version = 1
    for code in ABS.values():
        dev.absmin[code] = -1 if code in (ABS["hatx"], ABS["haty"]) else -32768
        dev.absmax[code] = 1 if code in (ABS["hatx"], ABS["haty"]) else 32767
    os.write(fd, bytes(dev))
    fcntl.ioctl(fd, UI_DEV_CREATE)
    return fd


def find_event_node(name: str) -> str | None:
    try:
        data = open("/proc/bus/input/devices", encoding="utf-8", errors="ignore").read()
    except OSError:
        return None
    for block in data.split("\n\n"):
        if name in block:
            match = re.search(r"Handlers=.*?(event\d+)", block)
            if match:
                return f"/dev/input/{match.group(1)}"
    return None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--steps", default="", help="逗号分隔，如 down:1.2,a:0.6")
    parser.add_argument("--name", default="Aetheris Virtual Gamepad", help="uinput 设备名称")
    parser.add_argument("--hold-key", default="", help="长按测试：按下该键并保持 --hold-duration 秒")
    parser.add_argument("--hold-duration", type=float, default=1.6, help="长按保持秒数")
    parser.add_argument("--hold", type=float, default=12.0, help="序列后保持设备的秒数")
    parser.add_argument("--start-delay", type=float, default=3.5,
                        help="设备创建后等待 GamepadManager 轮询接入的秒数")
    parser.add_argument("--chmod", action="store_true", help="将 event 节点设为 0666（仅测试）")
    args = parser.parse_args()

    fd = create_device(args.name)
    try:
        time.sleep(0.8)
        node = find_event_node("Aetheris Virtual Gamepad")
        if node and args.chmod:
            os.chmod(node, 0o666)
        print(f"VIRTUAL_GAMEPAD_CREATED node={node or 'unknown'}", flush=True)
        time.sleep(max(0.0, args.start_delay))

        hold_code = BTN.get(args.hold_key.lower()) if args.hold_key else None
        if hold_code:
            emit(fd, EV_KEY, hold_code, 1)
            print(f"HOLD_DOWN {args.hold_key} {args.hold_duration}s", flush=True)
            time.sleep(max(0.0, args.hold_duration))
            emit(fd, EV_KEY, hold_code, 0)
            print(f"HOLD_UP {args.hold_key}", flush=True)
            time.sleep(0.5)

        for step in [s.strip() for s in args.steps.split(",") if s.strip()]:
            key, _, delay = step.partition(":")
            delay = float(delay) if delay else 0.6
            code = BTN.get(key.lower())
            if code is None:
                print(f"UNKNOWN_KEY {key}", flush=True)
                continue
            emit(fd, EV_KEY, code, 1)
            time.sleep(0.08)
            emit(fd, EV_KEY, code, 0)
            print(f"TAP {key}", flush=True)
            time.sleep(delay)

        time.sleep(max(0.0, args.hold))
    finally:
        try:
            fcntl.ioctl(fd, UI_DEV_DESTROY)
        finally:
            os.close(fd)
        print("VIRTUAL_GAMEPAD_DESTROYED", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
