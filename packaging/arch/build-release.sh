#!/usr/bin/env bash
# Build an immutable-source Arch package from HEAD. Extra arguments go to makepkg.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="${1:-$REPO_ROOT/dist/release-1.1.0}"
if [ "$#" -gt 0 ]; then shift; fi
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

"$REPO_ROOT/packaging/arch/make-source-tarball.sh" "$OUT_DIR"
PKGVER="$(sed -n 's/^pkgver=//p' "$SCRIPT_DIR/PKGBUILD.release")"
ARCHIVE="$OUT_DIR/aetheris-loran-$PKGVER.tar.gz"
cp "$SCRIPT_DIR/PKGBUILD.release" "$OUT_DIR/PKGBUILD"
cp "$SCRIPT_DIR/aetheris-loran.install" "$SCRIPT_DIR/README.md" "$OUT_DIR/"

python3 - "$OUT_DIR/PKGBUILD" "$ARCHIVE" <<'PY'
import hashlib
from pathlib import Path
import sys
pkgbuild, archive = map(Path, sys.argv[1:])
text = pkgbuild.read_text()
if "sha256sums=('SKIP')" not in text:
    raise SystemExit("release PKGBUILD must contain the SKIP placeholder")
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
pkgbuild.write_text(text.replace("sha256sums=('SKIP')", f"sha256sums=('{digest}')"))
PY

cd "$OUT_DIR"
export AETHERIS_GIT_COMMIT="${AETHERIS_GIT_COMMIT:-$(git -C "$REPO_ROOT" rev-parse HEAD)}"
makepkg -f "$@"
sha256sum ./*.pkg.tar.zst > SHA256SUMS
printf '\nArtifacts: %s\n' "$OUT_DIR"
cat SHA256SUMS
