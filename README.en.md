<div align="center">

<img src="assets/icons/aetheris.svg" alt="Aetheris Loran Logo" width="96" height="96" />

# Aetheris · Loran

Native Wayland 10-foot interactive shell for large displays

[![Version](https://img.shields.io/badge/version-1.1.0-0851F3?style=flat-square)](CHANGELOG.md)
[![License](https://img.shields.io/badge/license-GPL--3.0--or--later-2ea44f?style=flat-square)](licenses/texts/GPL-3.0.txt)
[![Platform](https://img.shields.io/badge/Arch%20Linux-x86__64-1793d1?style=flat-square&logo=archlinux&logoColor=white)](docs/install.md)
[![Session](https://img.shields.io/badge/Wayland-labwc-222222?style=flat-square)](session/wayland/README.md)
[![Qt](https://img.shields.io/badge/Qt-6-41CD52?style=flat-square&logo=qt&logoColor=white)](CMakeLists.txt)
[![Rust](https://img.shields.io/badge/Rust-1.89%2B-DEA584?style=flat-square&logo=rust&logoColor=black)](Cargo.toml)

<p>
  <a href="README.md">简体中文</a> ·
  <strong>English</strong>
</p>

<p>
  <a href="docs/install.md">Install & Packaging</a> ·
  <a href="docs/architecture.md">Architecture</a> ·
  <a href="THIRD_PARTY_NOTICES.md">Third-Party Notices</a> ·
  <a href="docs/plugins/README.md">Plugins</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

</div>

---

## Preview

![Aetheris Loran Home](docs/assets/home-preview.png)

<details>
<summary>Settings & Plugin Manager</summary>

<br />

![Personalization and Plugins](docs/assets/settings-plugins.png)

</details>

---

## Quick Start

Target platform: **Arch Linux `x86_64`** (and Arch-based distributions such as EndeavourOS, CachyOS, and Manjaro).

### One-Click Interactive Installer (Recommended)

Sets up the full boot -> SDDM autologin -> Wayland session -> shutdown flow out of the box:

```bash
curl -fsSL https://raw.githubusercontent.com/Zinbe2007/Aetheris-Loran/main/install.sh | bash
```

What `install.sh` handles automatically:
- **Terminal & language detection**: Uses an English menu automatically on native Linux TTYs (no tofu/box glyphs). On UTF-8 graphical terminals or SSH, prompts for `1. 简体中文` / `2. English` and writes the initial language to `~/.config/aetheris/settings.ini`.
- **Environment & GPU detection**: Checks Arch-based distro, `x86_64` architecture, user/`sudo` privileges, bootloader (`systemd-boot` / `GRUB`), and GPU/VM type (Intel / AMD / NVIDIA / VMware·QEMU·VirtualBox), installing core dependencies with `pacman -Syu --needed`.
- **Optional components & plugins menu**: Pure Bash multi-select checklist (no `whiptail`/`dialog` dependency) with `plymouth` (silent boot & shutdown animation, installed before `pacman -U`), `noto-fonts-cjk`, `chromium`, `xdg-desktop-portal-wlr`, `ffmpegthumbnailer`, the built-in reference `hello-plugin`, and local `.aethplug` package import.
- **GitHub Releases download & verification**: Fetches the latest `aetheris-loran-*-x86_64.pkg.tar.zst` and matching `.sha256` / `SHA256SUMS` from GitHub Releases, verifies the SHA256 digest in a temp directory, installs with `pacman -U` (preserving `/etc/aetheris/*` and `$HOME` data), and cleans up temporary files. Handles `curl` failures, GitHub API rate limits (HTTP 403/429), and `Ctrl+C` cleanly.
- **Full boot-to-shutdown parity**: Verifies/applies reversible Plymouth silent boot/shutdown (`aetheris-silent-boot`), configures `/etc/sddm.conf.d/90-aetheris.conf` autologin for the chosen desktop user, symlinks `99-aetheris-zh-cn.conf` into `/etc/fonts/conf.d/`, and enables system and user systemd services (`aetheris-device-init`, `aetheris-system-info`, `NetworkManager`, `sddm`, `aetheris-plugin-host`, `aetheris-music-service`, `pipewire`, `pipewire-pulse`, `wireplumber`).

### Offline / Local Package Installation

```bash
bash install.sh --local ./aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst
```

Useful flags (`bash install.sh --help`):

| Flag | Description |
| --- | --- |
| `--local <path>` | Install from a local `.pkg.tar.zst` archive (auto-verifies sibling `.sha256` / `SHA256SUMS` if present) |
| `--lang <zh\|en>` | Force installer and initial system language |
| `--user <name>` | Target desktop user for SDDM autologin, settings, and user services |
| `--skip-deps` | Skip `pacman -Syu --needed` dependency installation |
| `--skip-silent-boot` | Skip Plymouth and silent boot/shutdown configuration |
| `--no-sddm` | Do not configure or enable SDDM autologin |
| `--yes`, `-y` | Non-interactive mode accepting defaults |

### Uninstall

```bash
sudo pacman -R aetheris-loran
```

> [!WARNING]
> Do not run `pacman -Rsc aetheris-loran`, as it may remove shared system dependencies.

---

## Manual Build & Packaging

See [docs/install.md](docs/install.md) for full dependency tables, Cargo + CMake/Ninja build steps, and Arch packaging instructions (`packaging/arch/PKGBUILD` and `packaging/arch/build-release.sh`).

## License

- **Source code**: [`GPL-3.0-or-later`](licenses/texts/GPL-3.0.txt) (see [`licenses/texts/Aetheris.txt`](licenses/texts/Aetheris.txt)).
- **Third-party notices & MiSans font license**: See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [`licenses/texts/MiSans.txt`](licenses/texts/MiSans.txt).
