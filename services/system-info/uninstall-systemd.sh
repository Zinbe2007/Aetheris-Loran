#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} != --apply ]]; then
  echo "Usage: $0 --apply (root required; removes only Phase 3 files)" >&2
  exit 2
fi
if [[ $EUID -ne 0 ]]; then
  echo "--apply requires root; files are not removed" >&2
  exit 2
fi

if command -v pacman >/dev/null 2>&1 && pacman -Qo /usr/bin/aetheris-system-info >/dev/null 2>&1; then
    echo "refusing --apply: aetheris-system-info is owned by an Arch package; use pacman downgrade/removal" >&2
    exit 2
fi

systemctl disable --now aetheris-system-info.service
rm -f -- \
  /usr/lib/systemd/system/aetheris-system-info.service \
  /usr/lib/systemd/system-preset/90-aetheris-system-info.preset \
  /usr/share/dbus-1/system.d/io.aetheris.SystemInfo1.conf \
  /usr/share/dbus-1/system-services/io.aetheris.SystemInfo1.service \
  /usr/lib/sysusers.d/aetheris-system-info.conf \
  /etc/aetheris/system-info.toml \
  /usr/share/man/man8/aetheris-system-info.8 \
  /usr/bin/aetheris-system-info
systemctl daemon-reload
echo "Rust service removed; existing Aetheris Shell and C++ services were not changed"
