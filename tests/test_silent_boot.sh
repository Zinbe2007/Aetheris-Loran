#!/usr/bin/env bash
# Automated sandbox tests for packaging/boot/aetheris-silent-boot.
# Covers:
#   1. systemd-boot Type #1 entries (fallback preserved, idempotency, user-added param merge, restore)
#   2. systemd-boot UKI (/etc/kernel/cmdline + mkinitcpio rebuild, user-added hook/param merge, restore)
#   3. GRUB (single/double quotes, timeout/style hidden, grub-mkconfig, loglevel replacement & restore)
#   4. Unknown bootloader (safe skip, exit 0)
#   5. Rollback on grub-mkconfig failure (apply)
#   6. Rollback on mkinitcpio -P failure (apply + restore keeps backup)
#   7. Plymouth theme fallback to bgrt when aetheris theme missing
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BIN="${REPO_ROOT}/packaging/boot/aetheris-silent-boot"
TMP_BASE="$(mktemp -d)"
trap 'rm -rf "$TMP_BASE"' EXIT

pass_count=0
fail_count=0

assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [ "$actual" != "$expected" ]; then
        printf '[FAIL] %s\n  expected: %q\n  actual:   %q\n' "$msg" "$expected" "$actual" >&2
        fail_count=$((fail_count + 1))
        return 1
    fi
    pass_count=$((pass_count + 1))
}

assert_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        printf '[FAIL] %s\n  missing: %q\n  in:      %q\n' "$msg" "$needle" "$haystack" >&2
        fail_count=$((fail_count + 1))
        return 1
    fi
    pass_count=$((pass_count + 1))
}

assert_not_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        printf '[FAIL] %s\n  unexpected: %q\n  in:         %q\n' "$msg" "$needle" "$haystack" >&2
        fail_count=$((fail_count + 1))
        return 1
    fi
    pass_count=$((pass_count + 1))
}

make_mocks() {
    local root="$1" mockdir="$2"
    mkdir -p "$mockdir"
    cat > "${mockdir}/grub-mkconfig" <<EOF
#!/usr/bin/env bash
if [ "\${MOCK_GRUB_FAIL:-0}" = "1" ]; then
    echo "mock grub-mkconfig failed" >&2
    exit 1
fi
args="\$*"
out=""
while [ "\$#" -gt 0 ]; do
    if [ "\$1" = "-o" ]; then out="\$2"; shift 2; else shift; fi
done
printf '# generated grub.cfg\n' > "\$out"
cat "${root}/etc/default/grub" >> "\$out"
echo "grub-mkconfig \$args" >> "${mockdir}/calls.log"
EOF
    cat > "${mockdir}/mkinitcpio" <<EOF
#!/usr/bin/env bash
if [ "\${MOCK_MKINITCPIO_FAIL:-0}" = "1" ]; then
    echo "mock mkinitcpio failed" >&2
    exit 1
fi
echo "mkinitcpio \$*" >> "${mockdir}/calls.log"
EOF
    cat > "${mockdir}/plymouth-set-default-theme" <<EOF
#!/usr/bin/env bash
conf="${root}/etc/plymouth/plymouthd.conf"
if [ "\$#" -eq 0 ]; then
    if [ -f "\$conf" ]; then
        awk -F= '/^Theme=/{print \$2; exit}' "\$conf"
    else
        echo "details"
    fi
    exit 0
fi
mkdir -p "\$(dirname "\$conf")"
printf '[Daemon]\nTheme=%s\n' "\$1" > "\$conf"
echo "plymouth-set-default-theme \$*" >> "${mockdir}/calls.log"
EOF
    chmod +x "${mockdir}/grub-mkconfig" "${mockdir}/mkinitcpio" "${mockdir}/plymouth-set-default-theme"
}

run_tool() {
    local root="$1" mockdir="$2" sub="$3"
    AETHERIS_BOOT_ROOT="$root" \
    AETHERIS_GRUB_MKCONFIG_CMD="${mockdir}/grub-mkconfig" \
    AETHERIS_MKINITCPIO_CMD="${mockdir}/mkinitcpio" \
    AETHERIS_PLYMOUTH_SET_THEME_CMD="${mockdir}/plymouth-set-default-theme" \
    "$BIN" "$sub"
}

# ---------------------------------------------------------------------------
# Case 1: systemd-boot Type #1 entries + fallback + idempotency + diff-merge
# ---------------------------------------------------------------------------
printf '=== Case 1: systemd-boot entries ===\n'
R="${TMP_BASE}/c1"; M="${TMP_BASE}/c1-mock"
mkdir -p "$R/boot/loader/entries" "$R/etc/plymouth" "$R/usr/share/plymouth/themes/aetheris" "$R/usr/lib/initcpio/install"
touch "$R/usr/share/plymouth/themes/aetheris/aetheris.plymouth" "$R/usr/lib/initcpio/install/plymouth"
printf 'timeout 5\n#console-mode keep\ndefault arch.conf\n' > "$R/boot/loader/loader.conf"
printf 'title Arch Linux\nlinux /vmlinuz-linux\noptions root=UUID=123 rw\n' > "$R/boot/loader/entries/arch.conf"
printf 'title Arch Linux (fallback)\nlinux /vmlinuz-linux\noptions root=UUID=123 rw\n' > "$R/boot/loader/entries/arch-fallback.conf"
printf 'HOOKS=(base systemd autodetect modconf block filesystems fsck)\n' > "$R/etc/mkinitcpio.conf"
printf '[Daemon]\nTheme=spinner\n' > "$R/etc/plymouth/plymouthd.conf"
make_mocks "$R" "$M"

orig_loader="$(cat "$R/boot/loader/loader.conf")"
orig_entry="$(cat "$R/boot/loader/entries/arch.conf")"
orig_fallback="$(cat "$R/boot/loader/entries/arch-fallback.conf")"
orig_mkinit="$(cat "$R/etc/mkinitcpio.conf")"

run_tool "$R" "$M" apply >/dev/null
assert_contains "$(cat "$R/boot/loader/loader.conf")" "timeout 0" "c1 loader timeout 0"
assert_contains "$(cat "$R/boot/loader/loader.conf")" "console-mode keep" "c1 loader console-mode keep"
assert_contains "$(cat "$R/boot/loader/entries/arch.conf")" "quiet splash loglevel=3 rd.systemd.show_status=auto rd.udev.log_level=3 vt.global_cursor_default=0" "c1 entry params added"
assert_eq "$(cat "$R/boot/loader/entries/arch-fallback.conf")" "$orig_fallback" "c1 fallback entry untouched"
assert_eq "$(cat "$R/etc/mkinitcpio.conf")" "HOOKS=(base systemd plymouth autodetect modconf block filesystems fsck)" "c1 plymouth after systemd"
assert_contains "$(cat "$R/etc/plymouth/plymouthd.conf")" "Theme=aetheris" "c1 theme aetheris"

backup_sha_1="$(sha256sum "$R/var/lib/aetheris/boot-backup/sha256sums.txt" | awk '{print $1}')"
# Repeat apply (upgrade idempotency)
run_tool "$R" "$M" apply >/dev/null
backup_sha_2="$(sha256sum "$R/var/lib/aetheris/boot-backup/sha256sums.txt" | awk '{print $1}')"
assert_eq "$backup_sha_2" "$backup_sha_1" "c1 backup immutable across repeat apply"
# Verify no duplicate params
quiet_count="$(grep -o '\bquiet\b' "$R/boot/loader/entries/arch.conf" | wc -l | tr -d ' ')"
assert_eq "$quiet_count" "1" "c1 no duplicate quiet param"
plymouth_count="$(grep -o '\bplymouth\b' "$R/etc/mkinitcpio.conf" | wc -l | tr -d ' ')"
assert_eq "$plymouth_count" "1" "c1 no duplicate plymouth hook"

# User adds custom kernel param & custom hook after Aetheris install
sed -i '/^options /s/$/ intel_iommu=on/' "$R/boot/loader/entries/arch.conf"
sed -i 's/fsck)/lvm2 fsck)/' "$R/etc/mkinitcpio.conf"
run_tool "$R" "$M" restore >/dev/null
assert_eq "$(cat "$R/boot/loader/loader.conf")" "$orig_loader" "c1 loader.conf restored byte-for-byte"
assert_eq "$(cat "$R/boot/loader/entries/arch.conf")" "${orig_entry} intel_iommu=on" "c1 user kernel param preserved on restore"
assert_eq "$(cat "$R/etc/mkinitcpio.conf")" "HOOKS=(base systemd autodetect modconf block filesystems lvm2 fsck)" "c1 user hook preserved and plymouth removed"
assert_contains "$(cat "$R/etc/plymouth/plymouthd.conf")" "Theme=spinner" "c1 theme restored to spinner"
assert_eq "$( [ -d "$R/var/lib/aetheris/boot-backup" ] && echo exists || echo gone )" "gone" "c1 backup cleaned after restore"

# ---------------------------------------------------------------------------
# Case 2: systemd-boot UKI + bgrt fallback + multi-line HOOKS + plymouth conf absent
# ---------------------------------------------------------------------------
printf '=== Case 2: systemd-boot UKI + bgrt fallback ===\n'
R="${TMP_BASE}/c2"; M="${TMP_BASE}/c2-mock"
mkdir -p "$R/boot/loader/entries" "$R/boot/EFI/Linux" "$R/etc/kernel" "$R/usr/share/plymouth/themes/bgrt" "$R/usr/lib/initcpio/install"
touch "$R/boot/EFI/Linux/arch-linux.efi" "$R/usr/share/plymouth/themes/bgrt/bgrt.plymouth" "$R/usr/lib/initcpio/install/plymouth"
printf 'timeout 3\n#console-mode keep\n' > "$R/boot/loader/loader.conf"
printf 'root=PARTUUID=94e156b4 zswap.enabled=0 rw rootfstype=ext4\n' > "$R/etc/kernel/cmdline"
cat > "$R/etc/mkinitcpio.conf" <<'EOF'
# HOOKS=(commented out should be ignored)
HOOKS=(
    base
    udev
    autodetect
    filesystems
    fsck
)
EOF
make_mocks "$R" "$M"

orig_c2_cmd="$(cat "$R/etc/kernel/cmdline")"
run_tool "$R" "$M" apply >/dev/null
assert_contains "$(cat "$R/etc/kernel/cmdline")" "quiet splash loglevel=3" "c2 uki cmdline updated"
assert_contains "$(cat "$R/etc/mkinitcpio.conf")" "HOOKS=(base udev plymouth autodetect filesystems fsck)" "c2 plymouth after udev (multiline)"
assert_contains "$(cat "$R/etc/plymouth/plymouthd.conf")" "Theme=bgrt" "c2 bgrt fallback selected"
assert_contains "$(cat "$M/calls.log")" "mkinitcpio -P" "c2 mkinitcpio -P invoked"

run_tool "$R" "$M" restore >/dev/null
assert_eq "$(cat "$R/etc/kernel/cmdline")" "$orig_c2_cmd" "c2 uki cmdline restored"
assert_not_contains "$(cat "$R/etc/mkinitcpio.conf")" "plymouth" "c2 plymouth hook removed"
assert_eq "$( [ -f "$R/etc/plymouth/plymouthd.conf" ] && echo exists || echo gone )" "gone" "c2 created plymouthd.conf removed"

# ---------------------------------------------------------------------------
# Case 3: GRUB + loglevel override + user param preservation + rollback
# ---------------------------------------------------------------------------
printf '=== Case 3: GRUB ===\n'
R="${TMP_BASE}/c3"; M="${TMP_BASE}/c3-mock"
mkdir -p "$R/etc/default" "$R/boot/grub" "$R/etc/plymouth" "$R/usr/share/plymouth/themes/aetheris" "$R/usr/lib/initcpio/install"
touch "$R/usr/share/plymouth/themes/aetheris/aetheris.plymouth" "$R/usr/lib/initcpio/install/plymouth"
cat > "$R/etc/default/grub" <<'EOF'
GRUB_DEFAULT=0
GRUB_TIMEOUT=5
#GRUB_TIMEOUT_STYLE=menu
GRUB_CMDLINE_LINUX_DEFAULT="loglevel=4 nvidia_drm.modeset=1"
EOF
printf '# orig grub.cfg\n' > "$R/boot/grub/grub.cfg"
printf 'HOOKS=(base udev plymouth autodetect filesystems fsck)\n' > "$R/etc/mkinitcpio.conf"
printf '[Daemon]\nTheme=fade-in\n' > "$R/etc/plymouth/plymouthd.conf"
make_mocks "$R" "$M"

orig_grub="$(cat "$R/etc/default/grub")"
run_tool "$R" "$M" apply >/dev/null
assert_contains "$(cat "$R/etc/default/grub")" "GRUB_TIMEOUT=0" "c3 timeout 0"
assert_contains "$(cat "$R/etc/default/grub")" "GRUB_TIMEOUT_STYLE=hidden" "c3 timeout_style hidden"
assert_contains "$(cat "$R/etc/default/grub")" "loglevel=3" "c3 loglevel replaced to 3"
assert_contains "$(cat "$R/etc/default/grub")" "nvidia_drm.modeset=1" "c3 existing param kept"
assert_contains "$(cat "$M/calls.log")" "grub-mkconfig -o" "c3 grub-mkconfig ran"

# Simulate user appending custom param after install
sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT="\([^"]*\)"/GRUB_CMDLINE_LINUX_DEFAULT="\1 amdgpu.ppfeaturemask=0xffffffff"/' "$R/etc/default/grub"
run_tool "$R" "$M" restore >/dev/null
assert_contains "$(cat "$R/etc/default/grub")" "GRUB_TIMEOUT=5" "c3 timeout restored to 5"
assert_contains "$(cat "$R/etc/default/grub")" "#GRUB_TIMEOUT_STYLE=menu" "c3 commented timeout_style restored"
assert_contains "$(cat "$R/etc/default/grub")" 'GRUB_CMDLINE_LINUX_DEFAULT="loglevel=4 nvidia_drm.modeset=1 amdgpu.ppfeaturemask=0xffffffff"' "c3 loglevel reverted & user param preserved"
# Existing plymouth hook MUST NOT be removed
assert_contains "$(cat "$R/etc/mkinitcpio.conf")" "plymouth" "c3 pre-existing plymouth hook preserved"
assert_contains "$(cat "$R/etc/plymouth/plymouthd.conf")" "Theme=fade-in" "c3 theme restored"

# ---------------------------------------------------------------------------
# Case 4: Unknown bootloader safe skip
# ---------------------------------------------------------------------------
printf '=== Case 4: Unknown bootloader ===\n'
R="${TMP_BASE}/c4"; M="${TMP_BASE}/c4-mock"
mkdir -p "$R/etc"
make_mocks "$R" "$M"
run_tool "$R" "$M" apply >/dev/null
assert_eq "$(cat "$R/var/lib/aetheris/boot-backup/metadata.env" | grep '^BOOTLOADER=')" "BOOTLOADER=unknown" "c4 unknown detected cleanly"
run_tool "$R" "$M" restore >/dev/null
assert_eq "$( [ -d "$R/var/lib/aetheris/boot-backup" ] && echo exists || echo gone )" "gone" "c4 clean restore"

# ---------------------------------------------------------------------------
# Case 5: Rollback on grub-mkconfig failure
# ---------------------------------------------------------------------------
printf '=== Case 5: Rollback on grub-mkconfig failure ===\n'
R="${TMP_BASE}/c5"; M="${TMP_BASE}/c5-mock"
mkdir -p "$R/etc/default" "$R/boot/grub"
printf 'GRUB_TIMEOUT=5\nGRUB_CMDLINE_LINUX_DEFAULT="rw"\n' > "$R/etc/default/grub"
printf '# original grub cfg\n' > "$R/boot/grub/grub.cfg"
make_mocks "$R" "$M"
orig_c5_grub="$(cat "$R/etc/default/grub")"

if MOCK_GRUB_FAIL=1 run_tool "$R" "$M" apply >/dev/null 2>&1; then
    printf '[FAIL] c5 expected apply to fail when grub-mkconfig fails\n' >&2
    fail_count=$((fail_count + 1))
else
    pass_count=$((pass_count + 1))
fi
assert_eq "$(cat "$R/etc/default/grub")" "$orig_c5_grub" "c5 /etc/default/grub rolled back"
assert_eq "$(cat "$R/boot/grub/grub.cfg")" "# original grub cfg" "c5 grub.cfg rolled back"
assert_eq "$( [ -d "$R/var/lib/aetheris/boot-backup" ] && echo exists || echo gone )" "gone" "c5 uncommitted backup removed on rollback"

# ---------------------------------------------------------------------------
# Case 6: Rollback on mkinitcpio -P failure (apply & restore)
# ---------------------------------------------------------------------------
printf '=== Case 6: Rollback on mkinitcpio failure ===\n'
R="${TMP_BASE}/c6"; M="${TMP_BASE}/c6-mock"
mkdir -p "$R/boot/loader/entries" "$R/boot/EFI/Linux" "$R/etc/kernel" "$R/etc/plymouth" "$R/usr/share/plymouth/themes/aetheris" "$R/usr/lib/initcpio/install"
touch "$R/boot/EFI/Linux/arch-linux.efi" "$R/usr/share/plymouth/themes/aetheris/aetheris.plymouth" "$R/usr/lib/initcpio/install/plymouth"
printf 'timeout 3\n' > "$R/boot/loader/loader.conf"
printf 'root=UUID=abc rw\n' > "$R/etc/kernel/cmdline"
printf 'HOOKS=(base udev autodetect filesystems fsck)\n' > "$R/etc/mkinitcpio.conf"
printf '[Daemon]\nTheme=spinner\n' > "$R/etc/plymouth/plymouthd.conf"
make_mocks "$R" "$M"

orig_c6_loader="$(cat "$R/boot/loader/loader.conf")"
orig_c6_cmd="$(cat "$R/etc/kernel/cmdline")"
orig_c6_hooks="$(cat "$R/etc/mkinitcpio.conf")"
orig_c6_ply="$(cat "$R/etc/plymouth/plymouthd.conf")"

if MOCK_MKINITCPIO_FAIL=1 run_tool "$R" "$M" apply >/dev/null 2>&1; then
    printf '[FAIL] c6 apply should fail when mkinitcpio fails\n' >&2
    fail_count=$((fail_count + 1))
else
    pass_count=$((pass_count + 1))
fi
assert_eq "$(cat "$R/boot/loader/loader.conf")" "$orig_c6_loader" "c6 apply rollback loader.conf"
assert_eq "$(cat "$R/etc/kernel/cmdline")" "$orig_c6_cmd" "c6 apply rollback cmdline"
assert_eq "$(cat "$R/etc/mkinitcpio.conf")" "$orig_c6_hooks" "c6 apply rollback mkinitcpio.conf"
assert_contains "$(cat "$R/etc/plymouth/plymouthd.conf")" "Theme=spinner" "c6 apply rollback plymouth theme"
assert_eq "$( [ -d "$R/var/lib/aetheris/boot-backup" ] && echo exists || echo gone )" "gone" "c6 apply rollback cleans uncommitted backup"

# Now apply cleanly, then simulate mkinitcpio failure during restore
run_tool "$R" "$M" apply >/dev/null
applied_hooks="$(cat "$R/etc/mkinitcpio.conf")"
if MOCK_MKINITCPIO_FAIL=1 run_tool "$R" "$M" restore >/dev/null 2>&1; then
    printf '[FAIL] c6 restore should fail when mkinitcpio fails\n' >&2
    fail_count=$((fail_count + 1))
else
    pass_count=$((pass_count + 1))
fi
assert_eq "$(cat "$R/etc/mkinitcpio.conf")" "$applied_hooks" "c6 restore rollback preserves pre-restore HOOKS"
assert_eq "$( [ -f "$R/var/lib/aetheris/boot-backup/backup.complete" ] && echo exists || echo gone )" "exists" "c6 restore rollback keeps backup intact"

# ---------------------------------------------------------------------------
# Case 7: UEFI BGRT logo rule + UKI --splash strip & restore
# ---------------------------------------------------------------------------
printf '=== Case 7: UEFI BGRT logo + preset --splash ===\n'
R="${TMP_BASE}/c7"; M="${TMP_BASE}/c7-mock"
mkdir -p "$R/boot/loader/entries" "$R/boot/EFI/Linux" "$R/etc/kernel" "$R/etc/mkinitcpio.d" \
         "$R/etc/plymouth" "$R/usr/share/plymouth/themes/aetheris" "$R/usr/lib/initcpio/install" \
         "$R/sys/firmware/efi" "$R/sys/firmware/acpi/bgrt"
touch "$R/boot/EFI/Linux/arch-linux.efi" "$R/usr/share/plymouth/themes/aetheris/aetheris.plymouth" \
      "$R/usr/lib/initcpio/install/plymouth"
printf 'FALLBACK_LOGO_PNG_BYTES' > "$R/usr/share/plymouth/themes/aetheris/logo.png"
printf '1\n' > "$R/sys/firmware/acpi/bgrt/status"
python3 - "$R/sys/firmware/acpi/bgrt/image" <<'PY'
import struct, sys
w, h = 4, 4
stride = w * 3
pixel_data = bytes([0, 128, 255] * w * h)
file_size = 54 + len(pixel_data)
hdr = struct.pack("<2sIHHI", b"BM", file_size, 0, 0, 54)
dib = struct.pack("<IiiHHIIiiII", 40, w, h, 1, 24, 0, len(pixel_data), 2835, 2835, 0, 0)
open(sys.argv[1], "wb").write(hdr + dib + pixel_data)
PY
printf 'timeout 3\n' > "$R/boot/loader/loader.conf"
printf 'root=UUID=xyz rw\n' > "$R/etc/kernel/cmdline"
printf 'HOOKS=(base udev autodetect filesystems fsck)\n' > "$R/etc/mkinitcpio.conf"
printf 'default_uki="/boot/EFI/Linux/arch-linux.efi"\ndefault_options="--splash /usr/share/systemd/bootctl/splash-arch.bmp"\n' > "$R/etc/mkinitcpio.d/linux.preset"
printf '[Daemon]\nTheme=bgrt\n' > "$R/etc/plymouth/plymouthd.conf"
make_mocks "$R" "$M"

orig_c7_preset="$(cat "$R/etc/mkinitcpio.d/linux.preset")"
run_tool "$R" "$M" apply >/dev/null
assert_eq "$(grep '^PLYMOUTH_LOGO_MODE=' "$R/var/lib/aetheris/boot-backup/metadata.env")" "PLYMOUTH_LOGO_MODE=uefi-bgrt" "c7 uefi-bgrt mode selected"
assert_eq "$(head -c 4 "$R/usr/share/plymouth/themes/aetheris/active-logo.png" | od -An -tx1 | tr -d ' \n')" "89504e47" "c7 active-logo.png is valid PNG"
assert_not_contains "$(grep -v '^#' "$R/etc/mkinitcpio.d/linux.preset")" "--splash" "c7 preset --splash stripped"

run_tool "$R" "$M" restore >/dev/null
assert_eq "$(cat "$R/etc/mkinitcpio.d/linux.preset")" "$orig_c7_preset" "c7 preset restored byte-for-byte"

# Non-UEFI fallback -> aetheris-vector
rm -rf "$R/sys/firmware/efi"
run_tool "$R" "$M" apply >/dev/null
assert_eq "$(grep '^PLYMOUTH_LOGO_MODE=' "$R/var/lib/aetheris/boot-backup/metadata.env")" "PLYMOUTH_LOGO_MODE=aetheris-vector" "c7 non-uefi falls back to aetheris-vector"
assert_eq "$(cat "$R/usr/share/plymouth/themes/aetheris/active-logo.png")" "FALLBACK_LOGO_PNG_BYTES" "c7 non-uefi uses fallback logo.png"

printf '\nSummary: %d passed, %d failed\n' "$pass_count" "$fail_count"
[ "$fail_count" -eq 0 ]
