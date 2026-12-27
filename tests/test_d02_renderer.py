#!/usr/bin/env python3
"""D-02 renderer policy tests (stub labwc/shell, no GPU).

These tests verify the session script's renderer resolution, configuration
precedence, error handling, stale socket cleanup and one-shot fallback logic.
They are NOT a substitute for the real VMSVGA acceptance run.
"""

import os
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "session" / "wayland" / "aetheris-wayland-session"
FAILURES = []


def check(condition, message):
    if condition:
        print(f"PASS: {message}")
    else:
        print(f"FAIL: {message}")
        FAILURES.append(message)


def write_exec(path: Path, content: str):
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)


def make_parent_socket(directory: Path) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / "wayland-0"
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.bind(str(path))
    sock.close()
    return path


def run_case(name, *, env_extra=None, config=None, config_mode=0o644,
             fail_mode="never", precreate_local=False,
             same_runtime_as_parent=False, expect_rc=0,
             expect_labwc=None, expect_log=None, expect_shell=True,
             expect_parent_socket=True):
    """Run one session case with stub labwc/shell.

    expect_labwc: list of substrings expected in successive labwc records.
    expect_log: list of substrings expected in the session log.
    """
    print(f"\n== {name} ==")
    td = Path(tempfile.mkdtemp(prefix="aetheris-d02-"))
    try:
        home = td / "home"
        config_home = td / "config"
        xdg = td / "xdg"
        parent = td / "parent"
        for path in (home, config_home, xdg):
            path.mkdir(parents=True, exist_ok=True)
        parent_socket = make_parent_socket(parent)
        run = parent if same_runtime_as_parent else (td / "run")
        run.mkdir(parents=True, exist_ok=True)
        if not same_runtime_as_parent:
            os.chmod(run, 0o700)

        record = td / "record.txt"
        count = td / "count.txt"
        stub_labwc = td / "stub-labwc"
        stub_shell = td / "stub-shell"

        write_exec(stub_labwc, """#!/bin/bash
renderer="${WLR_RENDERER-<unset>}"
backends="${WLR_BACKENDS-<unset>}"
display="${WAYLAND_DISPLAY-<unset>}"
stale=0
[ -e "$XDG_RUNTIME_DIR/wayland-0" ] && stale=1
n=$(cat "$STUB_COUNT" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$STUB_COUNT"
printf 'labwc count=%s renderer=%s backends=%s display=%s stale_before=%s\\n' \\
  "$n" "$renderer" "$backends" "$display" "$stale" >> "$STUB_RECORD"
if [ "$STUB_FAIL_MODE" = "always" ]; then
    exit 1
fi
if [ "$STUB_FAIL_MODE" = "first" ] && [ "$n" -eq 1 ]; then
    exit 1
fi
exec python3 -c 'import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1); time.sleep(30)' \\
  "$XDG_RUNTIME_DIR/wayland-0"
""")
        write_exec(stub_shell, """#!/bin/bash
printf 'shell renderer=%s display=%s\\n' "${WLR_RENDERER-<unset>}" "${WAYLAND_DISPLAY-<unset>}" >> "$STUB_RECORD"
exit 0
""")

        if config is not None:
            cfgdir = config_home / "aetheris"
            cfgdir.mkdir(parents=True, exist_ok=True)
            cfg = cfgdir / "wayland-session.conf"
            cfg.write_text(config, encoding="utf-8")
            cfg.chmod(config_mode)

        if precreate_local:
            make_parent_socket(run)
            (run / "wayland-0.lock").write_text("stale", encoding="utf-8")

        env = os.environ.copy()
        env.update({
            "HOME": str(home),
            "XDG_CONFIG_HOME": str(config_home),
            "XDG_RUNTIME_DIR": str(xdg),
            "AETHERIS_WAYLAND_RUNTIME_DIR": str(run),
            "AETHERIS_WAYLAND_NESTED": "1",
            "WAYLAND_DISPLAY": str(parent_socket),
            "AETHERIS_LABWC_BIN": str(stub_labwc),
            "AETHERIS_SHELL_BIN": str(stub_shell),
            "AETHERIS_SKIP_FCITX5": "1",
            "STUB_RECORD": str(record),
            "STUB_COUNT": str(count),
            "STUB_FAIL_MODE": fail_mode,
        })
        env.pop("AETHERIS_WLR_RENDERER", None)
        env.pop("AETHERIS_WLR_RENDERER_FALLBACK", None)
        env.pop("WLR_RENDERER", None)
        if env_extra:
            env.update(env_extra)

        proc = subprocess.run(
            [str(SCRIPT), "--fullscreen"],
            env=env, cwd=str(ROOT), stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, timeout=40,
        )
        output = proc.stdout
        print(output.strip()[-1200:])
        check(proc.returncode == expect_rc,
              f"exit code {proc.returncode} == {expect_rc}")
        if expect_labwc is not None:
            lines = [ln for ln in output.splitlines() if "labwc_attempt=" in ln]
            records = [ln for ln in record.read_text(encoding="utf-8").splitlines()
                       if ln.startswith("labwc ")] if record.exists() else []
            check(len(records) == len(expect_labwc),
                  f"labwc attempt count {len(records)} == {len(expect_labwc)}")
            for i, expected in enumerate(expect_labwc):
                actual = records[i] if i < len(records) else ""
                check(expected in actual,
                      f"labwc attempt {i + 1} contains {expected!r}")
            _ = lines
        if expect_log:
            log_path = home / ".cache" / "aetheris" / "wayland-session.log"
            log_text = log_path.read_text(encoding="utf-8", errors="replace") \
                if log_path.exists() else ""
            for expected in expect_log:
                check(expected in log_text,
                      f"session log contains {expected!r}")
        if expect_shell:
            shells = [ln for ln in record.read_text(encoding="utf-8").splitlines()
                      if ln.startswith("shell ")] if record.exists() else []
            check(bool(shells), "stub Shell executed")
        else:
            shells = [ln for ln in record.read_text(encoding="utf-8").splitlines()
                      if ln.startswith("shell ")] if record.exists() else []
            check(not shells, "stub Shell not executed")
        if expect_parent_socket:
            check(parent_socket.exists(), "parent Wayland socket preserved")

        # Any stub labwc left behind is a cleanup failure.
        pgrep = subprocess.run(["pgrep", "-f", str(td)],
                               stdout=subprocess.PIPE, text=True)
        if pgrep.stdout.strip():
            subprocess.run(["pkill", "-f", str(td)], stdout=subprocess.DEVNULL)
            check(False, "no stub labwc/shell process leaked")
        else:
            check(True, "no stub labwc/shell process leaked")
    finally:
        shutil.rmtree(td, ignore_errors=True)


def main():
    print("=== D-02 renderer policy tests (stub, no GPU) ===")
    if not SCRIPT.exists():
        print(f"FAIL: missing {SCRIPT}")
        return 1

    run_case(
        "explicit pixman",
        env_extra={"AETHERIS_WLR_RENDERER": "pixman"},
        expect_rc=0,
        expect_labwc=["renderer=pixman"],
        expect_log=["renderer_request=pixman", "software=true"],
    )
    run_case(
        "explicit gles2",
        env_extra={"AETHERIS_WLR_RENDERER": "gles2"},
        expect_rc=0,
        expect_labwc=["renderer=gles2"],
        expect_log=["renderer_request=gles2", "software=false"],
    )
    run_case(
        "auto/unset",
        expect_rc=0,
        expect_labwc=["renderer=<unset>"],
        expect_log=["renderer_request=auto", "renderer_effective=auto"],
    )
    run_case(
        "AETHERIS overrides WLR_RENDERER",
        env_extra={"AETHERIS_WLR_RENDERER": "pixman",
                   "WLR_RENDERER": "gles2"},
        expect_rc=0,
        expect_labwc=["renderer=pixman"],
        expect_log=["WLR_RENDERER is set but ignored"],
    )
    run_case(
        "legacy WLR_RENDERER",
        env_extra={"WLR_RENDERER": "pixman"},
        expect_rc=0,
        expect_labwc=["renderer=pixman"],
        expect_log=["source=env:WLR_RENDERER"],
    )
    run_case(
        "user config renderer",
        config="renderer=gles2\nrenderer_fallback=off\n",
        expect_rc=0,
        expect_labwc=["renderer=gles2"],
        expect_log=["source=config:"],
    )
    run_case(
        "env overrides user config",
        config="renderer=gles2\n",
        env_extra={"AETHERIS_WLR_RENDERER": "pixman"},
        expect_rc=0,
        expect_labwc=["renderer=pixman"],
    )
    run_case(
        "invalid renderer",
        env_extra={"AETHERIS_WLR_RENDERER": "bogus"},
        expect_rc=2, expect_labwc=[], expect_log=["invalid renderer"],
        expect_shell=False,
    )
    run_case(
        "empty renderer",
        env_extra={"AETHERIS_WLR_RENDERER": ""},
        expect_rc=2, expect_labwc=[], expect_log=["empty renderer"],
        expect_shell=False,
    )
    run_case(
        "invalid fallback",
        env_extra={"AETHERIS_WLR_RENDERER": "auto",
                   "AETHERIS_WLR_RENDERER_FALLBACK": "gles2"},
        expect_rc=2, expect_labwc=[], expect_log=["invalid fallback"],
        expect_shell=False,
    )
    run_case(
        "unknown config key",
        config="renderer=auto\nbogus_key=1\n",
        expect_rc=2, expect_labwc=[], expect_log=["unknown key"],
        expect_shell=False,
    )
    run_case(
        "duplicate config key",
        config="renderer=auto\nrenderer=pixman\n",
        expect_rc=2, expect_labwc=[], expect_log=["duplicate key"],
        expect_shell=False,
    )
    run_case(
        "unsafe config permissions",
        config="renderer=auto\n",
        config_mode=0o666,
        expect_rc=2, expect_labwc=[], expect_log=["group/world writable"],
        expect_shell=False,
    )
    run_case(
        "fallback off: first failure is final",
        fail_mode="always",
        expect_rc=1,
        expect_labwc=["renderer=<unset>"],
        expect_log=["labwc_attempt=1 result=failed"],
        expect_shell=False,
    )
    run_case(
        "fallback pixman: one retry",
        env_extra={"AETHERIS_WLR_RENDERER_FALLBACK": "pixman"},
        fail_mode="first",
        expect_rc=0,
        expect_labwc=["renderer=<unset>", "renderer=pixman"],
        expect_log=["WARN: GPU renderer failed", "labwc_attempt=2",
                    "software=true", "fallback=true"],
    )
    run_case(
        "explicit pixman failure does not retry",
        env_extra={"AETHERIS_WLR_RENDERER": "pixman",
                   "AETHERIS_WLR_RENDERER_FALLBACK": "pixman"},
        fail_mode="always",
        expect_rc=1,
        expect_labwc=["renderer=pixman"],
        expect_shell=False,
    )
    run_case(
        "stale socket/lock are removed",
        env_extra={"AETHERIS_WLR_RENDERER": "pixman"},
        precreate_local=True,
        expect_rc=0,
        expect_labwc=["renderer=pixman"],
        expect_log=["removed stale socket/lock"],
    )
    run_case(
        "nested parent socket is never deleted when runtime dirs collide",
        same_runtime_as_parent=True,
        expect_rc=1, expect_labwc=[], expect_log=["parent socket equals local"],
        expect_shell=False,
    )

    print("\n" + "-" * 70)
    if FAILURES:
        print(f"RESULT: FAIL ({len(FAILURES)} failures)")
        return 1
    print("RESULT: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
