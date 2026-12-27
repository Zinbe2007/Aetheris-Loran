#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - 虚拟控制器测试工具 (controller-sim.py)
================================================================
在没有物理手柄/遥控器的 VM 中创建真正的 Linux evdev 设备，用于验证：
  - 输入设备分类（Gamepad / Remote，而不是靠按键值猜）；
  - 多设备同时连接与“最后活跃设备”切换；
  - 热插拔、长按重复、A/B/X/Y、方向键、Menu、音量键。

仅用于测试，不随产品安装。需要可写的 /dev/uinput（root 或 uaccess ACL）。

示例：
  sudo python3 tools/controller-sim.py --device gamepad --hold 30
  sudo python3 tools/controller-sim.py --device remote --hold 30
  sudo python3 tools/controller-sim.py --device gamepad --count 2 --hold 20
  sudo python3 tools/controller-sim.py --device gamepad --script "down:0.2,a:0.3,up:0.2"
  sudo python3 tools/controller-sim.py --device remote --script "ok:0.2,down:0.2,back:0.3"

--script 语法：动作:秒数,动作:秒数,...；动作见下方 GAMEPAD_KEYS / REMOTE_KEYS。
"""
from __future__ import annotations

import argparse
import ctypes
import fcntl
import glob
import os
import re
import struct
import sys
import threading
import time

EV_SYN, EV_KEY, EV_ABS = 0x00, 0x01, 0x03
SYN_REPORT = 0x00

# Linux input-event-codes.h
GAMEPAD_KEYS = {
    "a": 0x130, "south": 0x130,
    "b": 0x131, "east": 0x131,
    "x": 0x133, "north": 0x133,
    "y": 0x134, "west": 0x134,
    "l1": 0x136, "lb": 0x136,
    "r1": 0x137, "rb": 0x137,
    "lt": 0x138, "l2": 0x138,
    "rt": 0x139, "r2": 0x139,
    "select": 0x13A, "view": 0x13A,
    "start": 0x13B, "menu": 0x13B,
    "guide": 0x13C, "home": 0x13C,
    "up": 0x220, "down": 0x221, "left": 0x222, "right": 0x223,
    "dpad_up": 0x220, "dpad_down": 0x221,
    "dpad_left": 0x222, "dpad_right": 0x223,
}

REMOTE_KEYS = {
    "up": 103, "down": 108, "left": 105, "right": 106,
    "ok": 0x160, "enter": 28, "select": 0x161,
    "back": 158, "esc": 1,
    "menu": 139,
    "home": 172, "homepage": 172,
    "volumeup": 115, "vol+": 115,
    "volumedown": 114, "vol-": 114,
}

ABS = {"x": 0x00, "y": 0x01, "z": 0x02, "rx": 0x03, "ry": 0x04, "rz": 0x05,
       "hatx": 0x10, "haty": 0x11}

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_ABSBIT = 0x40045567
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502


class InputEvent(ctypes.Structure):
    _fields_ = [("sec", ctypes.c_long), ("usec", ctypes.c_long),
                ("type", ctypes.c_ushort), ("code", ctypes.c_ushort),
                ("value", ctypes.c_int)]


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
    os.write(fd, bytes(InputEvent(0, 0, ev_type, code, value)))
    os.write(fd, bytes(InputEvent(0, 0, EV_SYN, SYN_REPORT, 0)))


def wait_for_node(name: str, timeout: float = 3.0) -> str:
    deadline = time.time() + timeout
    while time.time() < deadline:
        for path in glob.glob("/sys/class/input/event*"):
            try:
                with open(os.path.join(path, "device/name"), encoding="utf-8") as f:
                    if f.read().strip() == name:
                        return "/dev/input/" + os.path.basename(path)
            except OSError:
                continue
        time.sleep(0.05)
    return ""


def create_gamepad(device_name: str, vid: int, pid: int, index: int) -> int:
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_ABS)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_SYN)
    for code in sorted(set(GAMEPAD_KEYS.values())):
        fcntl.ioctl(fd, UI_SET_KEYBIT, code)
    for code in ABS.values():
        fcntl.ioctl(fd, UI_SET_ABSBIT, code)

    dev = UInputUserDev()
    dev.name = device_name.encode("utf-8")[:79]
    dev.bustype = 0x03  # BUS_USB
    dev.vendor = vid
    dev.product = pid + index
    dev.version = 1
    for code in ABS.values():
        if code in (ABS["hatx"], ABS["haty"]):
            dev.absmin[code], dev.absmax[code] = -1, 1
        else:
            dev.absmin[code], dev.absmax[code] = -32768, 32767
    os.write(fd, bytes(dev))
    fcntl.ioctl(fd, UI_DEV_CREATE)
    return fd


def create_remote(device_name: str, vid: int, pid: int, index: int) -> int:
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_SYN)
    for code in sorted(set(REMOTE_KEYS.values())):
        fcntl.ioctl(fd, UI_SET_KEYBIT, code)

    dev = UInputUserDev()
    dev.name = device_name.encode("utf-8")[:79]
    dev.bustype = 0x19  # BUS_HOST
    dev.vendor = vid
    dev.product = pid + index
    dev.version = 1
    os.write(fd, bytes(dev))
    fcntl.ioctl(fd, UI_DEV_CREATE)
    return fd


def parse_script(script: str, keys: dict[str, int]) -> list[tuple[str, float]]:
    steps: list[tuple[str, float]] = []
    if not script.strip():
        return steps
    for part in script.split(","):
        if not part.strip():
            continue
        if ":" not in part:
            raise SystemExit(f"脚本片段缺少秒数: {part!r}")
        action, seconds = part.split(":", 1)
        action = action.strip().lower()
        if action not in keys:
            raise SystemExit(f"未知按键 {action!r}；可用: {', '.join(sorted(keys))}")
        steps.append((action, float(seconds)))
    return steps


def run_device(kind: str, name: str, vid: int, pid: int, index: int,
               hold: float, script: str, stick: bool) -> None:
    keys = GAMEPAD_KEYS if kind == "gamepad" else REMOTE_KEYS
    fd = (create_gamepad if kind == "gamepad" else create_remote)(name, vid, pid, index)
    node = wait_for_node(name)
    print(f"[controller-sim] {kind} #{index} name={name!r} vid=0x{vid:04x} "
          f"pid=0x{pid + index:04x} node={node or '<not-found>'}", flush=True)
    try:
        time.sleep(0.4)  # 等 udev/合成器完成设备注册
        for action, seconds in parse_script(script, keys):
            code = keys[action]
            emit(fd, EV_KEY, code, 1)
            time.sleep(max(0.05, seconds))
            emit(fd, EV_KEY, code, 0)
            time.sleep(0.08)
        if hold > 0:
            if stick and kind == "gamepad":
                # 摇杆推到右下再回中，验证摇杆→方向映射。
                emit(fd, EV_ABS, ABS["x"], 24000)
                emit(fd, EV_ABS, ABS["y"], 24000)
                time.sleep(0.4)
                emit(fd, EV_ABS, ABS["x"], 0)
                emit(fd, EV_ABS, ABS["y"], 0)
            time.sleep(hold)
    finally:
        try:
            fcntl.ioctl(fd, UI_DEV_DESTROY)
        except OSError:
            pass
        os.close(fd)
        print(f"[controller-sim] {kind} #{index} destroyed (hotplug)", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Aetheris virtual evdev controller")
    parser.add_argument("--device", choices=["gamepad", "remote"], default="gamepad")
    parser.add_argument("--count", type=int, default=1, help="同时创建的设备数量")
    parser.add_argument("--name", default="", help="设备名（默认 Aetheris Virtual ...）")
    parser.add_argument("--vid", default="0x045e")
    parser.add_argument("--pid", default="0x028e")
    parser.add_argument("--hold", type=float, default=8.0, help="脚本执行后保持连接的秒数")
    parser.add_argument("--script", default="", help="动作:秒数,动作:秒数,...")
    parser.add_argument("--stick", action="store_true", help="额外测试一次右摇杆")
    args = parser.parse_args()

    if not os.access("/dev/uinput", os.W_OK):
        print("[controller-sim] /dev/uinput 不可写；请用 root 或确认 uaccess ACL。", file=sys.stderr)
        return 2

    vid = int(args.vid, 0)
    pid = int(args.pid, 0)
    base_name = args.name or ("Aetheris Virtual Gamepad" if args.device == "gamepad"
                              else "Aetheris Virtual Remote")
    threads = []
    for i in range(max(1, args.count)):
        name = base_name if args.count == 1 else f"{base_name} {i + 1}"
        thread = threading.Thread(target=run_device,
                                  args=(args.device, name, vid, pid, i,
                                        args.hold, args.script, args.stick),
                                  daemon=False)
        thread.start()
        threads.append(thread)
        time.sleep(0.35)
    for thread in threads:
        thread.join()
    return 0


if __name__ == "__main__":
    sys.exit(main())
