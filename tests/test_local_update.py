#!/usr/bin/env python3
"""Isolated safety verification for Aetheris local update (`aetheris-update`).

NEVER touches real /home, /etc, /var/lib/pacman, or /var/lib/aetheris*.
All packages, pacman shims, configs, databases, and sentinels live inside a
temporary directory created with tempfile.TemporaryDirectory().
"""
import hashlib
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "target" / "release" / "aetheris-update"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def make_fake_pkg(
    out_dir: Path,
    filename: str,
    pkgname: str = "aetheris-loran",
    pkgver: str = "1.1.0-1",
    arch: str = "x86_64",
    size: int = 4096,
    backups=("etc/aetheris/aetheris.toml", "etc/aetheris/system-info.toml", "etc/sddm.conf.d/90-aetheris.conf"),
) -> Path:
    stage = out_dir / f"_stage_{filename}"
    stage.mkdir(parents=True, exist_ok=True)
    lines = [
        f"pkgname = {pkgname}",
        f"pkgver = {pkgver}",
        f"pkgdesc = Aetheris test package",
        f"arch = {arch}",
        f"size = {size}",
    ]
    for b in backups:
        lines.append(f"backup = {b}")
    (stage / ".PKGINFO").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (stage / "usr" / "bin").mkdir(parents=True, exist_ok=True)
    (stage / "usr" / "bin" / "appAetherisLoran").write_text("dummy", encoding="utf-8")
    pkg_path = out_dir / filename
    subprocess.run(
        ["tar", "--zstd", "-cf", str(pkg_path), ".PKGINFO", "usr"],
        cwd=stage,
        check=True,
    )
    return pkg_path


def write_fake_pacman(shim_path: Path, installed_ver: str, args_log: Path, conflict: bool = False) -> None:
    mode = "conflict" if conflict else "ok"
    script = f"""#!/usr/bin/env bash
set -euo pipefail
echo "$@" >> "{args_log}"
if [[ "${{1:-}}" == "--dbpath" ]]; then
    shift 2
fi
if [[ "${{1:-}}" == "-Q" ]]; then
    echo "aetheris-loran {installed_ver}"
    exit 0
fi
if [[ "{mode}" == "conflict" ]]; then
    echo "error: failed to commit transaction (conflicting files)" >&2
    echo "aetheris-loran: /usr/share/aetheris/untracked.txt exists in filesystem" >&2
    exit 1
fi
echo "loading packages..."
echo "resolving dependencies..."
echo "looking for conflicting packages..."
echo "checking package integrity..."
echo "checking for file conflicts..."
echo "checking available disk space..."
echo ":: Processing package changes..."
echo "upgrading aetheris-loran..."
echo ":: Running post-transaction hooks..."
exit 0
"""
    shim_path.write_text(script, encoding="utf-8")
    shim_path.chmod(shim_path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class LocalUpdateSafetyTests(unittest.TestCase):
    def setUp(self):
        self.assertTrue(BIN.is_file(), f"missing built binary: {BIN}")
        self.tmp = tempfile.TemporaryDirectory(prefix="aetheris-update-test-")
        self.base = Path(self.tmp.name)
        self.root = self.base / "root"
        self.db = self.base / "pacman-db"
        self.state = self.base / "state"
        self.pkg_temp = self.base / "pkg-temp"
        self.pkgs = self.base / "pkgs"
        self.args_log = self.base / "pacman.log"
        for d in (self.root, self.db, self.state, self.pkg_temp, self.pkgs):
            d.mkdir(parents=True, exist_ok=True)

        # Create sentinel user data, plugins, DB, boot backup, and modified /etc files.
        self.sentinels = {
            "home/testuser/.config/aetheris/settings.json": '{"theme":"paper","user":"alice"}\n',
            "home/testuser/.local/share/aetheris/plugins/my-plugin/config.toml": "enabled = true\ntoken = 'keep-me'\n",
            "home/testuser/.local/share/aetheris/library.db": "SQLITE_SENTINEL_DATA_DO_NOT_TOUCH_123456\n",
            "var/lib/aetheris/boot-backup/metadata.env": "BOOTLOADER=systemd-boot\n",
            "etc/aetheris/aetheris.toml": "[plugins]\nrequire_signature = true # user modified\n",
            "etc/aetheris/system-info.toml": "cpu_sample_window_ms = 500 # user modified\n",
            "etc/sddm.conf.d/90-aetheris.conf": "[Autologin]\nUser=alice\nSession=aetheris\n",
        }
        self.sentinel_hashes = {}
        for rel, content in self.sentinels.items():
            p = self.root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content, encoding="utf-8")
            self.sentinel_hashes[rel] = sha256_file(p)

        self.pacman_shim = self.base / "fake-pacman"
        write_fake_pacman(self.pacman_shim, "1.0.0-10", self.args_log, conflict=False)

    def tearDown(self):
        self.tmp.cleanup()

    def env(self):
        e = os.environ.copy()
        e.update({
            "AETHERIS_UPDATE_ROOT_DIR": str(self.root),
            "AETHERIS_UPDATE_DB_PATH": str(self.db),
            "AETHERIS_UPDATE_STATE_DIR": str(self.state),
            "AETHERIS_UPDATE_TEMP_DIR": str(self.pkg_temp),
            "AETHERIS_UPDATE_PACMAN_CMD": str(self.pacman_shim),
            "AETHERIS_UPDATE_SYSTEMD_RUN": "0",
        })
        return e

    def run_cli(self, *args):
        return subprocess.run(
            [str(BIN), *args],
            env=self.env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

    def assert_sentinels_intact(self):
        for rel, expected in self.sentinel_hashes.items():
            p = self.root / rel
            self.assertTrue(p.is_file(), f"sentinel missing: {rel}")
            self.assertEqual(sha256_file(p), expected, f"sentinel mutated: {rel}")

    def wait_job(self, job_id: str, timeout: float = 10.0) -> dict:
        deadline = time.time() + timeout
        last = {}
        while time.time() < deadline:
            p = self.run_cli("status", "--job-id", job_id)
            if p.returncode == 0 and p.stdout.strip():
                last = json.loads(p.stdout)
                if last.get("state") in ("succeeded", "failed"):
                    return last
            time.sleep(0.1)
        self.fail(f"job {job_id} timed out, last={last}")

    def test_valid_upgrade_preserves_sentinels_and_snapshots_etc(self):
        pkg = make_fake_pkg(self.pkgs, "aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst", pkgver="1.1.0-1")
        digest = sha256_file(pkg)
        (self.pkgs / f"{pkg.name}.sha256").write_text(f"{digest}  {pkg.name}\n", encoding="utf-8")

        pre = self.run_cli("preflight", "--path", str(pkg))
        self.assertEqual(pre.returncode, 0, pre.stdout + pre.stderr)
        report = json.loads(pre.stdout)
        self.assertTrue(report["ok"])
        self.assertTrue(report["can_apply"])
        self.assertFalse(report["requires_downgrade_confirm"])
        self.assertEqual(report["checksum"]["status"], "verified")
        self.assertEqual(report["version_relation"], "upgrade")

        app = self.run_cli("apply", "--path", str(pkg), "--job-id", "test-upgrade-01")
        self.assertEqual(app.returncode, 0, app.stdout + app.stderr)
        status = self.wait_job("test-upgrade-01")
        self.assertEqual(status["state"], "succeeded", status)
        self.assertTrue(status["restart_recommended"])

        # Verify lightweight snapshot contains exact /etc backup files.
        snap_dir = Path(status["snapshot_dir"])
        self.assertTrue((snap_dir / "metadata.json").is_file())
        for rel in ("etc/aetheris/aetheris.toml", "etc/aetheris/system-info.toml", "etc/sddm.conf.d/90-aetheris.conf"):
            self.assertEqual(sha256_file(snap_dir / "files" / rel), self.sentinel_hashes[rel])

        # Verify exact safe pacman flags (never -R, --overwrite, --nodeps, --force).
        log_text = self.args_log.read_text(encoding="utf-8")
        self.assertIn("-U --needed --noconfirm", log_text)
        for forbidden in ("-R", "--overwrite", "--nodeps", "--force"):
            self.assertNotIn(forbidden, log_text)

        # Verify staging file cleaned up.
        self.assertFalse((self.state / "staging" / "test-upgrade-01.pkg.tar.zst").exists())
        self.assert_sentinels_intact()

    def test_directory_with_manifest_and_sha256(self):
        pkg_dir = self.base / "update-dir"
        pkg_dir.mkdir()
        pkg = make_fake_pkg(pkg_dir, "aetheris-loran-1.2.0-1-x86_64.pkg.tar.zst", pkgver="1.2.0-1")
        digest = sha256_file(pkg)
        (pkg_dir / "manifest.json").write_text(
            json.dumps({"package": pkg.name, "sha256": digest, "version": "1.2.0-1"}),
            encoding="utf-8",
        )
        pre = self.run_cli("preflight", "--path", str(pkg_dir))
        self.assertEqual(pre.returncode, 0, pre.stdout + pre.stderr)
        report = json.loads(pre.stdout)
        self.assertTrue(report["ok"])
        self.assertEqual(report["checksum"]["status"], "verified")
        self.assertEqual(report["candidate_version"], "1.2.0-1")

    def test_corrupted_archive_rejected(self):
        bad = self.pkgs / "aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst"
        bad.write_bytes(b"not a valid zstd archive")
        pre = self.run_cli("preflight", "--path", str(bad))
        self.assertNotEqual(pre.returncode, 0)
        report = json.loads(pre.stdout)
        self.assertFalse(report["ok"])
        self.assertEqual(report["error_code"], "INVALID_ARCHIVE")
        self.assert_sentinels_intact()

    def test_wrong_package_name_rejected(self):
        pkg = make_fake_pkg(self.pkgs, "evil-pkg-1.0.0-1-x86_64.pkg.tar.zst", pkgname="evil-pkg")
        pre = self.run_cli("preflight", "--path", str(pkg))
        self.assertNotEqual(pre.returncode, 0)
        report = json.loads(pre.stdout)
        self.assertFalse(report["ok"])
        self.assertEqual(report["error_code"], "PACKAGE_NOT_ALLOWED")
        self.assert_sentinels_intact()

    def test_wrong_arch_rejected(self):
        pkg = make_fake_pkg(self.pkgs, "aetheris-loran-1.1.0-1-aarch64.pkg.tar.zst", arch="aarch64")
        pre = self.run_cli("preflight", "--path", str(pkg))
        self.assertNotEqual(pre.returncode, 0)
        report = json.loads(pre.stdout)
        self.assertFalse(report["ok"])
        self.assertEqual(report["error_code"], "ARCH_MISMATCH")
        self.assert_sentinels_intact()

    def test_bad_sha256_rejected(self):
        pkg = make_fake_pkg(self.pkgs, "aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst")
        (self.pkgs / f"{pkg.name}.sha256").write_text("0" * 64 + f"  {pkg.name}\n", encoding="utf-8")
        pre = self.run_cli("preflight", "--path", str(pkg))
        self.assertNotEqual(pre.returncode, 0)
        report = json.loads(pre.stdout)
        self.assertFalse(report["ok"])
        self.assertEqual(report["error_code"], "CHECKSUM_FAILED")
        self.assertEqual(report["checksum"]["status"], "failed")
        self.assert_sentinels_intact()

    def test_downgrade_blocked_without_confirm_and_allowed_with_flag(self):
        pkg = make_fake_pkg(self.pkgs, "aetheris-loran-0.9.0-1-x86_64.pkg.tar.zst", pkgver="0.9.0-1")
        pre = self.run_cli("preflight", "--path", str(pkg))
        self.assertEqual(pre.returncode, 0, pre.stdout + pre.stderr)
        report = json.loads(pre.stdout)
        self.assertTrue(report["requires_downgrade_confirm"])
        self.assertFalse(report["can_apply"])
        self.assertEqual(report["version_relation"], "downgrade")

        blocked = self.run_cli("apply", "--path", str(pkg), "--job-id", "test-dg-blocked")
        self.assertNotEqual(blocked.returncode, 0)
        self.assertEqual(json.loads(blocked.stdout)["error_code"], "DOWNGRADE_BLOCKED")

        allowed = self.run_cli("apply", "--path", str(pkg), "--allow-downgrade", "--job-id", "test-dg-ok")
        self.assertEqual(allowed.returncode, 0, allowed.stdout + allowed.stderr)
        status = self.wait_job("test-dg-ok")
        self.assertEqual(status["state"], "succeeded", status)
        self.assert_sentinels_intact()

    def test_db_lock_rejected(self):
        (self.db / "db.lck").write_text("", encoding="utf-8")
        pkg = make_fake_pkg(self.pkgs, "aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst")
        pre = self.run_cli("preflight", "--path", str(pkg))
        self.assertNotEqual(pre.returncode, 0)
        self.assertEqual(json.loads(pre.stdout)["error_code"], "DATABASE_LOCKED")
        self.assert_sentinels_intact()

    def test_untracked_file_conflict_aborts_cleanly(self):
        write_fake_pacman(self.pacman_shim, "1.0.0-10", self.args_log, conflict=True)
        pkg = make_fake_pkg(self.pkgs, "aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst")
        app = self.run_cli("apply", "--path", str(pkg), "--job-id", "test-conflict-01")
        self.assertEqual(app.returncode, 0, app.stdout + app.stderr)
        status = self.wait_job("test-conflict-01")
        self.assertEqual(status["state"], "failed", status)
        self.assertEqual(status["error_code"], "TRANSACTION_CONFLICT", status)
        self.assert_sentinels_intact()

    def test_pkgbuild_and_install_audit(self):
        for name in ("PKGBUILD", "PKGBUILD.release", "PKGBUILD.p0l-upgrade"):
            text = (ROOT / "packaging" / "arch" / name).read_text(encoding="utf-8")
            self.assertIn("backup=(", text, f"{name} missing backup=()")
            for cfg in ("etc/aetheris/aetheris.toml", "etc/aetheris/system-info.toml", "etc/sddm.conf.d/90-aetheris.conf"):
                self.assertIn(cfg, text, f"{name} backup=() missing {cfg}")

        hook = (ROOT / "packaging" / "arch" / "aetheris-loran.install").read_text(encoding="utf-8")
        for forbidden in ("pacman -R", "--overwrite", "/home/", "rm -rf /", "sqlite"):
            self.assertNotIn(forbidden, hook, f".install contains forbidden pattern: {forbidden}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
