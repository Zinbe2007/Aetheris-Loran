#!/usr/bin/env python3
"""Static package contract; set AETHERIS_PACKAGE to inspect a built artifact."""
import os
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PackageContract(unittest.TestCase):
    def test_version_and_dependencies(self):
        cmake = (ROOT / "CMakeLists.txt").read_text()
        cargo = (ROOT / "Cargo.toml").read_text()
        pkgbuild = (ROOT / "packaging/arch/PKGBUILD").read_text()
        self.assertIn("VERSION 1.1.0", cmake)
        self.assertIn('AETHERIS_VERSION_STRING "1.1.0"', cmake)
        self.assertIn('version = "1.1.0"', cargo)
        self.assertIn("pkgver=1.1.0", pkgbuild)
        self.assertIn("pkgrel=1", pkgbuild)
        self.assertIn("AETHERIS_PLATFORM_PROBE_BINARY", pkgbuild)
        self.assertIn("AETHERIS_INPUT_DAEMON_BINARY", pkgbuild)
        self.assertNotIn("'nodejs'", pkgbuild)
        for forbidden in ("'openbox'", "'xorg-xwayland'", "'wmctrl'", "'xdotool'"):
            self.assertNotIn(forbidden, pkgbuild)
        self.assertNotIn("/home/", pkgbuild)

    def test_plugin_payload_is_wired(self):
        cmake = (ROOT / "CMakeLists.txt").read_text()
        self.assertIn("AETHERIS_PLUGIN_HOST_BINARY", cmake)
        self.assertIn("AETHERIS_HELLO_PLUGIN_BINARY", cmake)
        self.assertIn("plugin-sdk", cmake)
        self.assertNotIn("install(DIRECTORY backend", cmake)

    def test_hooks_do_not_mutate_boot_or_online_update(self):
        hook = (ROOT / "packaging/arch/aetheris-loran.install").read_text()
        self.assertNotIn("grub", hook.lower())
        self.assertNotIn("curl", hook.lower())
        self.assertNotIn("wget", hook.lower())

    @unittest.skipUnless(os.environ.get("AETHERIS_PACKAGE"), "set AETHERIS_PACKAGE to inspect artifact")
    def test_built_archive_contract(self):
        package = Path(os.environ["AETHERIS_PACKAGE"])
        self.assertTrue(package.is_file())
        listing = subprocess.check_output(["tar", "--zstd", "-tf", str(package)], text=True)
        for required in (
            "usr/bin/appAetherisLoran",
            "usr/bin/aetheris-plugin-host",
            "usr/bin/aetheris-platform-probe",
            "usr/bin/aetheris-input-daemon",
            "usr/lib/aetheris/plugins/hello-plugin/manifest.toml",
            "usr/share/aetheris/plugin-sdk/Cargo.toml",
            "usr/share/wayland-sessions/aetheris.desktop",
            "etc/aetheris/aetheris.toml",
        ):
            self.assertIn(required, listing)
        self.assertNotIn("node_modules", listing)
        self.assertNotRegex(listing, r"(^|/)target/")
        self.assertNotRegex(listing, r"(^|/)\.git/")
        metadata = subprocess.check_output(["pacman", "-Qip", str(package)], text=True)
        self.assertIn("1.1.0-1", metadata)


if __name__ == "__main__":
    unittest.main()
