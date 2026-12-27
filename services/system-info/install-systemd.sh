#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} != --apply && ${1:-} != --stage ]]; then
  echo "Usage: $0 --stage DIR | --apply" >&2
  exit 2
fi

if [[ $1 == --apply && $EUID -ne 0 ]]; then
  echo "--apply requires root; files are not modified" >&2
  exit 2
fi

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
binary=$(cd -- "$root/../.." && pwd)/target/release/aetheris-system-info
dest=${2:-}
if [[ $1 == --apply ]]; then
  existing=$(find /usr/bin /usr/lib/systemd/system /usr/share/dbus-1 /usr/lib/sysusers.d /etc/aetheris /usr/share/man/man8 -maxdepth 3 -name 'aetheris-system-info*' -o -name 'io.aetheris.SystemInfo1.*' 2>/dev/null || true)
  if [[ -n $existing ]]; then
    echo "refusing --apply: existing Aetheris system-info files found:" >&2
    echo "$existing" >&2
    exit 2
  fi
fi
if [[ $1 == --stage && -z $dest ]]; then
  echo "--stage requires a destination directory" >&2
  exit 2
fi
if [[ $1 == --stage && -e $dest/aetheris-system-info.installed ]]; then
  echo "refusing to reuse a staging root with an install marker" >&2
  exit 2
fi

put() {
  local source=$1 target=$2 mode=${3:-0644}
  [[ -f $source ]] || { echo "missing install input: $source" >&2; return 1; }
  install -Dm"$mode" "$source" "$dest$target"
}

put "$binary" /usr/bin/aetheris-system-info 0755
put "$root/packaging/systemd/aetheris-system-info.service" /usr/lib/systemd/system/aetheris-system-info.service
put "$root/packaging/systemd/90-aetheris-system-info.preset" /usr/lib/systemd/system-preset/90-aetheris-system-info.preset
put "$root/packaging/dbus/io.aetheris.SystemInfo1.conf" /usr/share/dbus-1/system.d/io.aetheris.SystemInfo1.conf
put "$root/packaging/dbus/io.aetheris.SystemInfo1.service" /usr/share/dbus-1/system-services/io.aetheris.SystemInfo1.service
put "$root/packaging/sysusers.d/aetheris-system-info.conf" /usr/lib/sysusers.d/aetheris-system-info.conf
put "$root/packaging/config/system-info.toml" /etc/aetheris/system-info.toml
put "$root/packaging/aetheris-system-info.8" /usr/share/man/man8/aetheris-system-info.8

if [[ $1 == --apply ]]; then
  systemd-sysusers aetheris-system-info.conf
  systemctl daemon-reload
  systemctl enable --now aetheris-system-info.service
  echo "installed; verify with: busctl --system call io.aetheris.SystemInfo1 /io/aetheris/SystemInfo1 io.aetheris.SystemInfo1 GetIdentity"
else
  sha256sum "$dest"/usr/bin/aetheris-system-info "$dest"/usr/lib/systemd/system/aetheris-system-info.service "$dest"/usr/lib/systemd/system-preset/90-aetheris-system-info.preset "$dest"/usr/share/dbus-1/system.d/io.aetheris.SystemInfo1.conf "$dest"/usr/share/dbus-1/system-services/io.aetheris.SystemInfo1.service "$dest"/usr/lib/sysusers.d/aetheris-system-info.conf "$dest"/etc/aetheris/system-info.toml "$dest"/usr/share/man/man8/aetheris-system-info.8 > "$dest/aetheris-system-info.installed"
  echo "staged to $dest; no host service was enabled"
fi
