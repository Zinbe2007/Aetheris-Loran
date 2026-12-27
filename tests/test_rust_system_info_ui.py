#!/usr/bin/env python3
"""Offscreen Qt/QML validation against a private bus and the real Rust service."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time


def terminate(process):
    if process is None or process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=3)


def start_service(binary, address, config, log_path):
    log = open(log_path, "w", encoding="utf-8")
    process = subprocess.Popen(
        [binary, "serve", "--bus-address", address, "--config", str(config)],
        stdout=log, stderr=subprocess.STDOUT,
        env={**os.environ, "AETHERIS_LOG_FORMAT": "stderr"},
    )
    log.close()
    return process


def run_case(app, service, config, output, name, mode):
    with tempfile.TemporaryDirectory(prefix=f"aetheris-ui-{name}-") as temp_name:
        temp = Path(temp_name)
        bus_log = open(temp / "bus.log", "w", encoding="utf-8")
        bus = subprocess.Popen(
            ["dbus-daemon", "--session", "--nofork", "--print-address=1"],
            stdout=subprocess.PIPE, stderr=bus_log, text=True,
        )
        bus_log.close()
        service_process = None
        app_process = None
        try:
            address = bus.stdout.readline().strip()
            if not address:
                raise RuntimeError("private D-Bus did not publish an address")
            if mode != "unavailable":
                service_process = start_service(service, address, config, temp / "service.log")
                time.sleep(0.3)
            env = {
                **os.environ,
                "DBUS_SYSTEM_BUS_ADDRESS": address,
                "QT_QPA_PLATFORM": "offscreen",
                "AETHERIS_TEST_MOCK_POWER": "1",
                "AETHERIS_DISABLE_AUTO_SCAN": "1",
                "AETHERIS_ALLOW_MULTI_INSTANCE": "1",
                "AETHERIS_SYSTEM_INFO_SCREENSHOT_DELAY_MS": "5000",
                "XDG_CONFIG_HOME": str(temp / "xdg/config"),
                "XDG_CACHE_HOME": str(temp / "xdg/cache"),
                "XDG_DATA_HOME": str(temp / "xdg/data"),
            }
            app_log_path = temp / "app.log"
            with open(app_log_path, "w", encoding="utf-8") as app_log:
                app_process = subprocess.Popen(
                    [str(app), "-platform", "offscreen", "--windowed", "--view", "settings",
                     "--screenshot-settings-system"],
                    stdout=app_log, stderr=subprocess.STDOUT, env=env,
                )
                time.sleep(1.5)
                if mode == "service_restart":
                    service_process.kill()
                    service_process.wait(timeout=3)
                    time.sleep(0.5)
                    service_process = start_service(service, address, config, temp / "recovered.log")
                elif mode == "bus_disconnect":
                    bus.terminate()
                    bus.wait(timeout=3)
                app_process.wait(timeout=25)
            if app_process.returncode != 0:
                raise RuntimeError(f"Shell exited {app_process.returncode}: {app_log_path.read_text()[-3000:]}")
            log = app_log_path.read_text()
            expected = "error" if mode in {"unavailable", "bus_disconnect"} else "ready"
            marker = f'status= "{expected}"'
            if marker not in log:
                raise RuntimeError(f"missing {marker}: {log[-3000:]}")
            screenshot = Path("tests/screenshots/settings_system_screenshot.png")
            if not screenshot.is_file() or screenshot.stat().st_size < 10000:
                raise RuntimeError(f"missing or empty screenshot: {screenshot}")
            target = output / f"{name}.png"
            target.write_bytes(screenshot.read_bytes())
            return {"case": name, "result": "PASS", "status": expected,
                    "screenshot": str(target), "shell_exit": app_process.returncode}
        finally:
            terminate(app_process)
            terminate(service_process)
            terminate(bus)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default="build-rust-phase4/appAetherisLoran")
    parser.add_argument("--service", default="target/release/aetheris-system-info")
    parser.add_argument("--output-dir", default="docs/testing/aetheris-rust-phase4-evidence")
    args = parser.parse_args()
    app = Path(args.app).resolve()
    service = Path(args.service).resolve()
    config = Path("services/system-info/packaging/config/system-info.toml").resolve()
    output = Path(args.output_dir)
    output.mkdir(parents=True, exist_ok=True)
    cases = [
        ("settings-system-ready", "ready"),
        ("settings-system-unavailable", "unavailable"),
        ("settings-system-restart", "service_restart"),
        ("settings-system-bus-disconnect", "bus_disconnect"),
    ]
    report = {"app": str(app), "service": str(service), "cases": []}
    for name, mode in cases:
        result = run_case(app, service, config, output, name, mode)
        report["cases"].append(result)
        print(f"PASS {name}: {result['status']}")
    report["result"] = "PASS"
    (output / "ui-validation.json").write_text(
        json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
