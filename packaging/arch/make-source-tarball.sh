#!/usr/bin/env bash
# =============================================================================
# Aetheris P0-L — 生成可复现源码 tarball
# =============================================================================
# 从当前 HEAD 生成 git archive tarball，供 release PKGBUILD 使用。
# 注意：只包含已提交文件；未提交的本地改动不会进入 tarball。
#
# 用法：
#   packaging/arch/make-source-tarball.sh [输出目录]
#
# 输出：
#   <dir>/aetheris-loran-<pkgver>.tar.gz
#   <dir>/aetheris-loran-<pkgver>.tar.gz.sha256
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR}"
PKGVER="$(sed -n 's/^pkgver=//p' "$SCRIPT_DIR/PKGBUILD")"

[ -n "$PKGVER" ] || { echo "无法从 PKGBUILD 读取 pkgver" >&2; exit 1; }
mkdir -p "$OUT_DIR"

if [ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]; then
    echo "【警告】工作区有未提交改动；tarball 只包含 HEAD，不包含这些改动。" >&2
    git -C "$REPO_ROOT" status --short >&2
fi

COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"
ARCHIVE="$OUT_DIR/aetheris-loran-$PKGVER.tar.gz"

git -C "$REPO_ROOT" archive \
    --format=tar.gz \
    --prefix="aetheris-loran-$PKGVER/" \
    -o "$ARCHIVE" \
    "$COMMIT"

sha256sum "$ARCHIVE" | tee "$ARCHIVE.sha256"
echo
echo "commit: $COMMIT"
echo "tarball: $ARCHIVE"
echo "下一步（release PKGBUILD）：source=(\"aetheris-loran-$PKGVER.tar.gz\")"
