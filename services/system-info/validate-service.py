#!/usr/bin/env python3
"""Repeatable real-process lifecycle/resource validation; no mock system data."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time

BUS = "io.aetheris.SystemInfo1"
PATH = "/io/aetheris/SystemInfo1"
INTERFACE = "io.aetheris.SystemInfo1"


def metrics(pid):
    stat = Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    status = Path(f"/proc/{pid}/status").read_text().splitlines()
    rss = next(int(line.split()[1]) for line in status if line.startswith("VmRSS:"))
    return {"rss_kib": rss, "cpu_ticks": int(stat[11]) + int(stat[12]), "at": time.monotonic()}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", default="target/release/aetheris-system-info")
    parser.add_argument("--soak-seconds", type=int, default=300)
    parser.add_argument("--report", required=True)
    args = parser.parse_args()
    binary = str(Path(args.binary).resolve())
    report = {"binary": binary, "binary_sha256": hashlib.sha256(Path(binary).read_bytes()).hexdigest(),
              "soak_seconds": args.soak_seconds, "checks": []}
    with tempfile.TemporaryDirectory(prefix="aetheris-validate-") as temp:
        temp = Path(temp)
        bus = subprocess.Popen(["dbus-daemon", "--session", "--nofork", "--print-address=1"],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        address = bus.stdout.readline().strip()
        service = None
        try:
            config = temp / "config.toml"
            config.write_text("cpu_sample_window_ms = 20\n")

            def call(method, *arguments):
                output = subprocess.check_output(
                    ["busctl", "--address=" + address, "--timeout=5", "call", BUS, PATH, INTERFACE, method, *arguments],
                    text=True, stderr=subprocess.PIPE)
                payload = json.loads(output.strip()[2:])
                return json.loads(payload) if isinstance(payload, str) else payload

            def start(label):
                nonlocal service
                log = open(temp / f"{label}.log", "w+")
                service = subprocess.Popen([binary, "serve", "--bus-address", address, "--config", str(config)],
                                           stdout=log, stderr=log, env={**os.environ, "AETHERIS_LOG_FORMAT": "stderr"})
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    try:
                        return call("GetIdentity")["pid"] == service.pid
                    except subprocess.CalledProcessError:
                        if service.poll() is not None:
                            log.seek(0)
                            raise RuntimeError("service exited: " + log.read())
                        time.sleep(0.05)
                raise RuntimeError("service not ready within 5 seconds")

            def stop(expected=0):
                nonlocal service
                service.send_signal(signal.SIGTERM)
                status = service.wait(timeout=6)
                assert status == expected, (status, expected)
                service = None

            report["checks"].append({"start": start("startup")})
            identity = call("GetIdentity")
            snapshot = call("GetSnapshot", "b", "false")
            assert snapshot["schema_version"] == 1 and snapshot["memory"]["total_bytes"] > 0
            assert snapshot["root_filesystem"]["total_bytes"] > 0 and snapshot["cpu_usage"] is None
            sampled = call("GetSnapshot", "b", "true")
            assert 0 <= sampled["cpu_usage"]["percent"] <= 100
            report["checks"].append({"real_snapshot": True, "cpu_sample": True})
            stop()
            report["checks"].append({"graceful_exit_code": 0})
            report["checks"].append({"start_after_exit": start("restart")})

            start_metrics = metrics(service.pid)
            deadline = time.monotonic() + args.soak_seconds
            while time.monotonic() < deadline:
                assert service.poll() is None, "service exited during soak"
                time.sleep(min(5, max(0, deadline - time.monotonic())))
                if time.monotonic() < deadline:
                    call("GetIdentity")
            end_metrics = metrics(service.pid)
            elapsed = end_metrics["at"] - start_metrics["at"]
            cpu_ticks = end_metrics["cpu_ticks"] - start_metrics["cpu_ticks"]
            hz = os.sysconf("SC_CLK_TCK")
            report["soak"] = {"elapsed_seconds": round(elapsed, 3), "idle_cpu_percent": round(cpu_ticks * 100 / (elapsed * hz), 4),
                              "start_rss_kib": start_metrics["rss_kib"], "end_rss_kib": end_metrics["rss_kib"]}
            service.kill()
            assert service.wait(timeout=5) == -signal.SIGKILL
            service = None
            report["checks"].append({"forced_kill": True, "restart": start("recovery")})
            stop()
            report["checks"].append({"graceful_after_recovery": True})
            config.write_text("cpu_sample_window_ms = 0\n")
            invalid = subprocess.run([binary, "validate-config", "--config", str(config)], capture_output=True, text=True)
            assert invalid.returncode == 2
            report["checks"].append({"invalid_config_exit_code": invalid.returncode})
            report["identity"] = identity
            report["result"] = "PASS"
        except Exception as error:
            report["result"] = "FAIL"
            report["error"] = repr(error)
        finally:
            if service is not None and service.poll() is None:
                service.kill()
                service.wait()
            bus.terminate()
            bus.wait(timeout=5)
    report_path = Path(args.report)
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0 if report["result"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
