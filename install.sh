#!/usr/bin/env bash
# =============================================================================
# Aetheris 观澜 · Loran — One-Click Interactive Installer (Arch Linux x86_64)
# =============================================================================
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/Zinbe2007/Aetheris-Loran/main/install.sh | bash
#
# Offline / local package:
#   bash install.sh --local ./aetheris-loran-1.1.0-1-x86_64.pkg.tar.zst
#
# Options:
#   --local <path>        Install from a local .pkg.tar.zst package
#   --lang <zh|en>        Set installer & initial Aetheris language
#   --user <username>     Target desktop user for SDDM autologin & configs
#   --skip-deps           Skip installing pacman dependencies
#   --skip-silent-boot    Skip Plymouth / silent boot configuration
#   --no-sddm             Do not configure or enable SDDM autologin
#   --yes, -y             Non-interactive mode (accept defaults)
#   --help, -h            Show this help message
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

readonly REPO_OWNER="Zinbe2007"
readonly REPO_NAME="Aetheris-Loran"
readonly GITHUB_API_LATEST="https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/releases/latest"
readonly FALLBACK_PKG_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/releases"

# Core runtime dependencies aligned with packaging/arch/PKGBUILD + sddm
readonly CORE_DEPS=(
    qt6-base
    qt6-declarative
    qt6-multimedia
    qt6-multimedia-ffmpeg
    qt6-webengine
    qt6-webchannel
    qt6-svg
    qt6-wayland
    mpv
    ffmpeg
    libpulse
    pipewire-pulse
    wireplumber
    networkmanager
    dbus
    polkit
    udisks2
    desktop-file-utils
    labwc
    wayland
    layer-shell-qt
    sddm
    weston
    qt5-quickcontrols
    qt5-graphicaleffects
    qt5-svg
    wlr-randr
    xdg-utils
    hicolor-icon-theme
    adwaita-cursors
    fcitx5
    fcitx5-chinese-addons
    fcitx5-qt
    fcitx5-gtk
    libsodium
    acl
    curl
    ca-certificates
    coreutils
)

# Runtime state
UI_LANG=""
CLI_LANG=""
LOCAL_PKG=""
CLI_USER=""
SKIP_DEPS=0
SKIP_SILENT_BOOT=0
CONFIGURE_SDDM=1
NON_INTERACTIVE=0
INSTALL_MODE="full"   # full | custom
PKG_SOURCE="github"   # github | local

IS_NATIVE_TTY=0
USE_UTF8_BOX=1
HAS_TTY_IO=0

SUDO=""
TARGET_USER=""
TARGET_GROUP=""
TARGET_HOME=""
TARGET_UID=""
DISTRO_ID=""
DISTRO_NAME=""

GPU_SUMMARY=""
GPU_TYPE="unknown"    # intel | amd | nvidia | vm | mixed | unknown
IS_VM=0
VM_TYPE=""
GPU_RECOMMENDED_DEPS=()
INSTALL_GPU_DEPS=1

BOOTLOADER_NAME="unknown"
OTHER_DM=""
SWITCH_DM=0

TMP_DIR=""
DOWNLOADED_PKG=""
DOWNLOADED_SUM=""
PKG_PATH=""
PKG_NAME=""
PKG_VERSION=""
RELEASE_TAG=""

# Optional components state (indices 0..6)
# 0: plymouth
# 1: noto-fonts-cjk
# 2: chromium
# 3: xdg-desktop-portal-wlr
# 4: ffmpegthumbnailer
# 5: hello-plugin (built-in reference plugin)
# 6: local .aethplug file(s)
OPT_SEL=(1 0 0 0 0 0 0)
LOCAL_AETHPLUG_PATHS=()

# Post-install summary tracking
SILENT_BOOT_STATUS="skipped"
SDDM_STATUS="skipped"
FONTCONFIG_STATUS="skipped"
LANG_CONFIG_STATUS="skipped"
SYS_SERVICES_STATUS=()
USER_SERVICES_STATUS=()
PLUGINS_STATUS=()
POWER_READY_NOTE=""

# ANSI colors (disabled when stdout is not a tty or NO_COLOR is set)
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_BLUE=$'\033[38;5;39m'
    C_CYAN=$'\033[36m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
else
    C_RESET=""
    C_BOLD=""
    C_DIM=""
    C_BLUE=""
    C_CYAN=""
    C_GREEN=""
    C_YELLOW=""
    C_RED=""
fi

# -----------------------------------------------------------------------------
# Cleanup & signal handling
# -----------------------------------------------------------------------------
cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" ]]; then
        rm -rf "${TMP_DIR}" 2>/dev/null || true
    fi
}

on_interrupt() {
    printf '\n' >&2
    if [[ "${UI_LANG}" == "zh" ]]; then
        printf '%s[中断]%s 已收到终止信号 (Ctrl+C)，正在清理临时文件并退出。\n' "${C_YELLOW}" "${C_RESET}" >&2
    else
        printf '%s[ABORT]%s Interrupted (Ctrl+C). Cleaning up temporary files and exiting.\n' "${C_YELLOW}" "${C_RESET}" >&2
    fi
    cleanup
    exit 130
}

trap on_interrupt INT TERM
trap cleanup EXIT

# -----------------------------------------------------------------------------
# Localization & formatting helpers
# -----------------------------------------------------------------------------
join_by() {
    local sep="$1"
    shift
    local out="" item
    for item in "$@"; do
        [[ -z "${item}" ]] && continue
        if [[ -z "${out}" ]]; then
            out="${item}"
        else
            out+="${sep}${item}"
        fi
    done
    printf '%s' "${out}"
}

msg() {
    local zh="$1" en="$2"
    if [[ "${UI_LANG}" == "zh" ]]; then
        printf '%s' "${zh}"
    else
        printf '%s' "${en}"
    fi
}

log_info() { printf '%s[INFO]%s %s\n' "${C_BLUE}" "${C_RESET}" "$*"; }
log_ok()   { printf '%s[ OK ]%s %s\n' "${C_GREEN}" "${C_RESET}" "$*"; }
log_warn() { printf '%s[WARN]%s %s\n' "${C_YELLOW}" "${C_RESET}" "$*" >&2; }
log_err()  { printf '%s[FAIL]%s %s\n' "${C_RED}" "${C_RESET}" "$*" >&2; }

die() {
    log_err "$*"
    exit 1
}

# -----------------------------------------------------------------------------
# Box-drawing helpers (BT-panel inspired, TTY-safe)
# -----------------------------------------------------------------------------
repeat_char() {
    local ch="$1" count="$2" out="" i
    for (( i = 0; i < count; i++ )); do
        out+="${ch}"
    done
    printf '%s' "${out}"
}

print_rule() {
    local width=68
    if [[ "${USE_UTF8_BOX}" -eq 1 ]]; then
        printf '%s%s%s\n' "${C_BLUE}" "$(repeat_char "─" "${width}")" "${C_RESET}"
    else
        printf '%s%s%s\n' "${C_BLUE}" "$(repeat_char "-" "${width}")" "${C_RESET}"
    fi
}

print_banner() {
    local title="$1" subtitle="$2"
    local inner=66
    local hline tl tr bl br vl
    if [[ "${USE_UTF8_BOX}" -eq 1 ]]; then
        hline="$(repeat_char "─" "${inner}")"
        tl="╭"; tr="╮"; bl="╰"; br="╯"; vl="│"
    else
        hline="$(repeat_char "-" "${inner}")"
        tl="+"; tr="+"; bl="+"; br="+"; vl="|"
    fi
    printf '\n%s%s%s%s%s\n' "${C_BLUE}${C_BOLD}" "${tl}" "${hline}" "${tr}" "${C_RESET}"
    printf '%s%s%s  %s%s%s\n' "${C_BLUE}${C_BOLD}" "${vl}" "${C_RESET}" "${C_BOLD}" "${title}" "${C_RESET}"
    if [[ -n "${subtitle}" ]]; then
        printf '%s%s%s  %s%s%s\n' "${C_BLUE}${C_BOLD}" "${vl}" "${C_RESET}" "${C_DIM}" "${subtitle}" "${C_RESET}"
    fi
    printf '%s%s%s%s%s\n\n' "${C_BLUE}${C_BOLD}" "${bl}" "${hline}" "${br}" "${C_RESET}"
}

print_step() {
    local num="$1" title="$2"
    printf '\n%s[%s]%s %s%s%s\n' "${C_CYAN}${C_BOLD}" "${num}" "${C_RESET}" "${C_BOLD}" "${title}" "${C_RESET}"
    print_rule
}

# -----------------------------------------------------------------------------
# Interactive input bound to /dev/tty (works under `curl ... | bash`)
# -----------------------------------------------------------------------------
init_tty_io() {
    if [[ -r /dev/tty && -w /dev/tty ]]; then
        HAS_TTY_IO=1
    else
        HAS_TTY_IO=0
    fi
}

prompt_read() {
    local prompt_text="$1"
    local __out_var="$2"
    local default_val="${3:-}"
    local input=""

    if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        printf -v "${__out_var}" '%s' "${default_val}"
        return 0
    fi

    if [[ "${HAS_TTY_IO}" -eq 0 ]]; then
        die "$(msg \
            "当前环境无法打开交互终端 (/dev/tty)。请在终端中直接运行，或添加 --yes 使用默认配置。" \
            "Cannot open interactive terminal (/dev/tty). Run in a real terminal or pass --yes for defaults.")"
    fi

    printf '%s' "${prompt_text}" > /dev/tty
    if ! IFS= read -r input < /dev/tty; then
        printf '\n' > /dev/tty
        die "$(msg "读取用户输入失败或已到达 EOF。" "Failed to read input (EOF).")"
    fi
    input="${input//$'\r'/}"
    # Trim leading/trailing spaces
    input="${input#"${input%%[![:space:]]*}"}"
    input="${input%"${input##*[![:space:]]}"}"
    if [[ -z "${input}" ]]; then
        input="${default_val}"
    fi
    printf -v "${__out_var}" '%s' "${input}"
}

confirm_yn() {
    local prompt_text="$1"
    local default_yn="${2:-y}"
    local answer="" hint=""

    if [[ "${default_yn}" == "y" ]]; then
        hint="[Y/n]"
    else
        hint="[y/N]"
    fi

    if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        [[ "${default_yn}" == "y" ]]
        return
    fi

    while true; do
        prompt_read "${prompt_text} ${hint}: " answer "${default_yn}"
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *)
                printf '%s\n' "$(msg "请输入 y 或 n。" "Please enter y or n.")" > /dev/tty
                ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# Usage & CLI parsing
# -----------------------------------------------------------------------------
show_help() {
    cat <<EOF
Aetheris Loran Interactive Installer (Arch Linux x86_64)

Usage:
  curl -fsSL https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/main/install.sh | bash
  bash install.sh [OPTIONS]

Options:
  --local <path>        Install from a local .pkg.tar.zst package
  --lang <zh|en>        Force installer and initial Aetheris language (zh or en)
  --user <username>     Target desktop user for SDDM autologin and user services
  --skip-deps           Skip pacman -S --needed dependency installation
  --skip-silent-boot    Skip Plymouth & silent boot/shutdown configuration
  --no-sddm             Do not configure or enable SDDM autologin
  --yes, -y             Non-interactive mode (accept safe defaults)
  --help, -h            Show this help message
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --local)
                [[ $# -ge 2 ]] || die "--local requires a file path."
                LOCAL_PKG="$2"
                PKG_SOURCE="local"
                shift 2
                ;;
            --local=*)
                LOCAL_PKG="${1#*=}"
                PKG_SOURCE="local"
                shift
                ;;
            --lang)
                [[ $# -ge 2 ]] || die "--lang requires 'zh' or 'en'."
                CLI_LANG="${2,,}"
                shift 2
                ;;
            --lang=*)
                CLI_LANG="${1#*=}"
                CLI_LANG="${CLI_LANG,,}"
                shift
                ;;
            --user)
                [[ $# -ge 2 ]] || die "--user requires a username."
                CLI_USER="$2"
                shift 2
                ;;
            --user=*)
                CLI_USER="${1#*=}"
                shift
                ;;
            --skip-deps)
                SKIP_DEPS=1
                shift
                ;;
            --skip-silent-boot)
                SKIP_SILENT_BOOT=1
                OPT_SEL[0]=0
                shift
                ;;
            --no-sddm)
                CONFIGURE_SDDM=0
                shift
                ;;
            -y|--yes)
                NON_INTERACTIVE=1
                shift
                ;;
            -h|--help)
                show_help
                exit 0
                ;;
            *)
                die "Unknown option: $1 (use --help for usage)"
                ;;
        esac
    done

    if [[ -n "${CLI_LANG}" && "${CLI_LANG}" != "zh" && "${CLI_LANG}" != "en" ]]; then
        die "Invalid --lang value '${CLI_LANG}'. Allowed: zh, en"
    fi

    if [[ -n "${LOCAL_PKG}" ]]; then
        if [[ "${LOCAL_PKG}" == "~/"* ]]; then
            LOCAL_PKG="${HOME}/${LOCAL_PKG#~/}"
        fi
        [[ -f "${LOCAL_PKG}" ]] || die "Local package not found: ${LOCAL_PKG}"
        [[ -r "${LOCAL_PKG}" ]] || die "Local package is not readable: ${LOCAL_PKG}"
        [[ "${LOCAL_PKG}" == *.pkg.tar.zst ]] || die "Local package must end with .pkg.tar.zst: ${LOCAL_PKG}"
    fi
}

# -----------------------------------------------------------------------------
# Step 1: Terminal detection & language selection
# -----------------------------------------------------------------------------
detect_terminal_and_utf8() {
    local tty_path=""
    if [[ -t 0 ]]; then
        tty_path="$(tty 2>/dev/null || true)"
    elif [[ -r /dev/tty ]]; then
        tty_path="$(tty </dev/tty 2>/dev/null || true)"
    fi

    # Native Linux virtual console (no CJK glyph rendering by default)
    if [[ "${TERM:-}" == "linux" ]] \
        || [[ "${tty_path}" =~ ^/dev/tty[0-9]+$ ]] \
        || [[ "${tty_path}" =~ ^/dev/vc/[0-9]+$ ]]; then
        IS_NATIVE_TTY=1
        USE_UTF8_BOX=0
    fi

    # Check locale UTF-8 capability
    local active_locale="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
    if [[ -n "${active_locale}" && ! "${active_locale,,}" =~ utf-?8 ]]; then
        USE_UTF8_BOX=0
        if [[ "${IS_NATIVE_TTY}" -eq 0 ]]; then
            # Non-UTF-8 locale may garble CJK characters
            IS_NATIVE_TTY=1
        fi
    fi
}

choose_language() {
    if [[ -n "${CLI_LANG}" ]]; then
        UI_LANG="${CLI_LANG}"
    elif [[ "${IS_NATIVE_TTY}" -eq 1 ]]; then
        UI_LANG="en"
    elif [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        local active_locale="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
        if [[ "${active_locale,,}" =~ ^zh_ ]]; then
            UI_LANG="zh"
        else
            UI_LANG="en"
        fi
    else
        # Graphical terminal / SSH with UTF-8: show bilingual selector first
        UI_LANG="en"
        print_banner "Aetheris Loran  ·  Installer / 安装向导" "Arch Linux x86_64  |  Wayland Shell  |  https://github.com/${REPO_OWNER}/${REPO_NAME}"
        printf '  请选择安装与初始系统语言 / Select installer & initial language:\n\n'
        printf '    %s1.%s 简体中文 (zh_CN)\n' "${C_CYAN}${C_BOLD}" "${C_RESET}"
        printf '    %s2.%s English  (en_US)\n\n' "${C_CYAN}${C_BOLD}" "${C_RESET}"
        local choice=""
        while true; do
            prompt_read "  Enter choice [1-2] (default 1): " choice "1"
            case "${choice}" in
                1|zh|zh_CN|zh-CN) UI_LANG="zh"; break ;;
                2|en|en_US|en-US) UI_LANG="en"; break ;;
                *) printf '  Invalid choice. Enter 1 or 2.\n' > /dev/tty ;;
            esac
        done
    fi

    # Default noto-fonts-cjk to checked when Chinese is selected
    if [[ "${UI_LANG}" == "zh" ]]; then
        OPT_SEL[1]=1
    fi

    if [[ "${UI_LANG}" == "zh" ]]; then
        print_banner "Aetheris 观澜 · Loran 一键交互式安装" "面向大屏的原生 Wayland 外壳  |  开机 -> 登录 -> 使用 -> 关机全链路配置"
    else
        print_banner "Aetheris Loran — One-Click Interactive Installer" "Native Wayland 10-Foot Shell  |  Full Boot -> Login -> Use -> Shutdown Setup"
    fi

    if [[ "${IS_NATIVE_TTY}" -eq 1 && -z "${CLI_LANG}" ]]; then
        log_info "Detected native TTY / non-UTF-8 console; defaulted to English menu (pass --lang zh to force Chinese)."
    fi
}

# -----------------------------------------------------------------------------
# Step 2: Environment, privileges, GPU/VM, and bootloader detection
# -----------------------------------------------------------------------------
check_os_and_arch() {
    print_step "1/6" "$(msg "环境与硬件检测" "System & Hardware Detection")"

    local arch
    arch="$(uname -m)"
    if [[ "${arch}" != "x86_64" ]]; then
        die "$(msg \
            "不支持的 CPU 架构: ${arch}。Aetheris-Loran 当前仅支持 Arch Linux x86_64。" \
            "Unsupported CPU architecture: ${arch}. Aetheris-Loran currently only supports Arch Linux x86_64.")"
    fi
    log_ok "$(msg "CPU 架构: ${arch}" "Architecture: ${arch}")"

    if [[ ! -r /etc/os-release ]]; then
        die "$(msg \
            "无法读取 /etc/os-release，无法确认发行版。" \
            "Cannot read /etc/os-release to verify Linux distribution.")"
    fi

    local os_id="" os_like="" os_pretty=""
    os_id="$(awk -F= '/^ID=/{gsub(/"/,"",$2); print tolower($2)}' /etc/os-release | head -n1)"
    os_like="$(awk -F= '/^ID_LIKE=/{gsub(/"/,"",$2); print tolower($2)}' /etc/os-release | head -n1)"
    os_pretty="$(awk -F= '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,""); gsub(/^"|"$/,""); print}' /etc/os-release | head -n1)"
    DISTRO_ID="${os_id}"
    DISTRO_NAME="${os_pretty:-${os_id}}"

    local is_arch=0
    case "${os_id}" in
        arch|endeavouros|manjaro|cachyos|garuda|arcolinux|artix|blackarch|archcraft|archarm)
            is_arch=1
            ;;
    esac
    if [[ "${is_arch}" -eq 0 && " ${os_like} " == *" arch "* ]]; then
        is_arch=1
    fi
    if [[ "${is_arch}" -eq 0 ]]; then
        die "$(msg \
            "检测到非 Arch 系发行版: ${DISTRO_NAME}。本安装脚本仅支持 Arch Linux / EndeavourOS 等 Arch 系发行版。" \
            "Unsupported distribution: ${DISTRO_NAME}. This installer supports Arch Linux and Arch-based distros only.")"
    fi
    command -v pacman >/dev/null 2>&1 || die "$(msg "未找到 pacman 命令。" "pacman command not found.")"
    log_ok "$(msg "发行版: ${DISTRO_NAME}" "Distribution: ${DISTRO_NAME}")"
}

resolve_user_metadata() {
    local uname_val="$1"
    local entry
    entry="$(getent passwd "${uname_val}" || true)"
    [[ -n "${entry}" ]] || return 1
    TARGET_USER="${uname_val}"
    TARGET_UID="$(printf '%s' "${entry}" | cut -d: -f3)"
    TARGET_HOME="$(printf '%s' "${entry}" | cut -d: -f6)"
    TARGET_GROUP="$(id -gn "${uname_val}" 2>/dev/null || printf '%s' "${uname_val}")"
    return 0
}

setup_privileges_and_target_user() {
    if [[ "${EUID}" -eq 0 ]]; then
        SUDO=""
        log_warn "$(msg \
            "当前以 root 身份运行；建议平时使用普通用户配合 sudo 执行。" \
            "Running as root; running as a regular user with sudo is recommended.")"
    else
        command -v sudo >/dev/null 2>&1 || die "$(msg \
            "当前为非 root 用户且未安装 sudo，请先安装 sudo 或切换管理员账户。" \
            "sudo is not installed. Please install sudo or run as a privileged user.")"
        SUDO="sudo"
        log_info "$(msg "正在验证 sudo 权限..." "Verifying sudo privileges...")"
        if ! sudo -v; then
            die "$(msg "sudo 权限验证失败，无法继续安装。" "Failed to acquire sudo privileges.")"
        fi
        log_ok "$(msg "当前用户: ${USER} (sudo 可用)" "Current user: ${USER} (sudo ready)")"
    fi

    # Determine target desktop user for SDDM autologin, settings.ini, and user services
    local candidate=""
    if [[ -n "${CLI_USER}" ]]; then
        candidate="${CLI_USER}"
    elif [[ "${EUID}" -ne 0 ]]; then
        candidate="${USER}"
    elif [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        candidate="${SUDO_USER}"
    fi

    if [[ -n "${candidate}" ]]; then
        if ! resolve_user_metadata "${candidate}"; then
            if [[ -n "${CLI_USER}" ]]; then
                die "$(msg "指定的目标用户不存在: ${candidate}" "Specified target user does not exist: ${candidate}")"
            fi
            candidate=""
        fi
    fi

    if [[ -z "${candidate}" ]]; then
        # Running as raw root without SUDO_USER: find existing regular users or offer creating 'aetheris'
        local regular_users=() u
        while IFS=: read -r u _ uid _ _ _ _; do
            if [[ "${uid}" -ge 1000 && "${uid}" -lt 65534 && "${u}" != "nobody" ]]; then
                regular_users+=("${u}")
            fi
        done < /etc/passwd

        if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
            if [[ "${#regular_users[@]}" -gt 0 ]]; then
                resolve_user_metadata "${regular_users[0]}"
            else
                create_aetheris_user
            fi
        else
            printf '\n%s\n' "$(msg \
                "请选择用于 Aetheris 自动登录与用户配置的桌面账户：" \
                "Select the desktop user for Aetheris autologin and user settings:")" > /dev/tty
            local idx=1
            for u in "${regular_users[@]}"; do
                printf '  %d. %s\n' "${idx}" "${u}" > /dev/tty
                idx=$((idx + 1))
            done
            printf '  %d. %s\n' "${idx}" "$(msg "新建专用用户 aetheris（推荐纯净电视/盒子环境）" "Create dedicated user 'aetheris' (recommended for kiosk/TV)")" > /dev/tty
            local choice=""
            while true; do
                prompt_read "$(msg "输入编号或用户名" "Enter number or username") [1-${idx}] (default 1): " choice "1"
                if [[ "${choice}" =~ ^[0-9]+$ && "${choice}" -ge 1 && "${choice}" -le "${idx}" ]]; then
                    if [[ "${choice}" -eq "${idx}" ]]; then
                        create_aetheris_user
                        break
                    else
                        resolve_user_metadata "${regular_users[$((choice - 1))]}"
                        break
                    fi
                elif resolve_user_metadata "${choice}"; then
                    break
                else
                    printf '%s\n' "$(msg "无效输入或用户不存在，请重试。" "Invalid selection or user does not exist.")" > /dev/tty
                fi
            done
        fi
    fi

    log_ok "$(msg \
        "目标桌面用户: ${TARGET_USER} (UID=${TARGET_UID}, HOME=${TARGET_HOME})" \
        "Target desktop user: ${TARGET_USER} (UID=${TARGET_UID}, HOME=${TARGET_HOME})")"
}

create_aetheris_user() {
    if ! resolve_user_metadata "aetheris"; then
        log_info "$(msg "正在创建专用桌面用户 aetheris..." "Creating dedicated desktop user 'aetheris'...")"
        ${SUDO} useradd -m -G wheel,video,audio,input,network,storage -s /bin/bash aetheris
        # Lock password by default only for autologin? Leave unlocked prompt if interactive
        if [[ "${NON_INTERACTIVE}" -eq 0 ]]; then
            if confirm_yn "$(msg "是否为新建用户 aetheris 设置密码？(建议设置以便使用 sudo/SSH)" "Set a password for new user 'aetheris'? (recommended for sudo/SSH)")" "y"; then
                ${SUDO} passwd aetheris || log_warn "$(msg "密码未设置，可稍后执行 sudo passwd aetheris。" "Password not set; run 'sudo passwd aetheris' later.")"
            fi
        fi
        resolve_user_metadata "aetheris" || die "$(msg "创建用户 aetheris 失败。" "Failed to create user 'aetheris'.")"
    fi
}

detect_gpu_and_virt() {
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        local virt
        virt="$(systemd-detect-virt --vm 2>/dev/null || true)"
        if [[ -n "${virt}" && "${virt}" != "none" ]]; then
            IS_VM=1
            VM_TYPE="${virt}"
        fi
    fi

    local has_intel=0 has_amd=0 has_nvidia=0 has_vm_gpu=0
    local vf vendor
    for vf in /sys/class/drm/card*/device/vendor; do
        [[ -r "${vf}" ]] || continue
        vendor="$(tr '[:upper:]' '[:lower:]' < "${vf}" 2>/dev/null || true)"
        case "${vendor}" in
            0x8086) has_intel=1 ;;
            0x1002) has_amd=1 ;;
            0x10de) has_nvidia=1 ;;
            0x15ad|0x1234|0x1af4|0x1b36|0x80ee) has_vm_gpu=1; IS_VM=1 ;;
        esac
    done

    # Also check lspci if available (handles systems before DRM driver load)
    if command -v lspci >/dev/null 2>&1; then
        local pci_gpu
        pci_gpu="$(lspci -nn 2>/dev/null | grep -iE 'vga|3d|display' || true)"
        if [[ -n "${pci_gpu}" ]]; then
            [[ "${pci_gpu,,}" =~ intel ]] && has_intel=1
            [[ "${pci_gpu,,}" =~ (amd|ati|radeon) ]] && has_amd=1
            [[ "${pci_gpu,,}" =~ nvidia ]] && has_nvidia=1
            [[ "${pci_gpu,,}" =~ (vmware|virtualbox|vbox|qxl|virtio|bochs|hyper-v) ]] && { has_vm_gpu=1; IS_VM=1; }
        fi
    fi

    GPU_RECOMMENDED_DEPS=()
    local labels=()
    if [[ "${has_vm_gpu}" -eq 1 || "${IS_VM}" -eq 1 ]]; then
        labels+=("VM (${VM_TYPE:-virtual GPU})")
        GPU_RECOMMENDED_DEPS+=(mesa)
    fi
    if [[ "${has_intel}" -eq 1 ]]; then
        labels+=("Intel")
        GPU_RECOMMENDED_DEPS+=(mesa vulkan-intel intel-media-driver)
    fi
    if [[ "${has_amd}" -eq 1 ]]; then
        labels+=("AMD")
        GPU_RECOMMENDED_DEPS+=(mesa vulkan-radeon)
    fi
    if [[ "${has_nvidia}" -eq 1 ]]; then
        labels+=("NVIDIA")
        if pacman -Qq nvidia nvidia-dkms nvidia-open nvidia-open-dkms >/dev/null 2>&1; then
            GPU_RECOMMENDED_DEPS+=(nvidia-utils)
            log_info "$(msg \
                "检测到 NVIDIA 显卡且已安装专有驱动；将确保安装 nvidia-utils。" \
                "Detected NVIDIA GPU with proprietary driver installed; will ensure nvidia-utils is present.")"
        else
            GPU_RECOMMENDED_DEPS+=(mesa)
            log_warn "$(msg \
                "检测到 NVIDIA 显卡但未检测到专有驱动包；暂不自动安装内核驱动模块，建议使用 nouveau/mesa 或按需手动安装 nvidia/nvidia-open。" \
                "Detected NVIDIA GPU without proprietary driver; skipping automatic kernel module install. Using mesa/nouveau unless you install nvidia/nvidia-open manually.")"
        fi
    fi

    # Deduplicate GPU_RECOMMENDED_DEPS
    local dedup=() p exists d
    for p in "${GPU_RECOMMENDED_DEPS[@]:-}"; do
        [[ -z "${p}" ]] && continue
        exists=0
        for d in "${dedup[@]:-}"; do
            [[ "${d}" == "${p}" ]] && { exists=1; break; }
        done
        [[ "${exists}" -eq 0 ]] && dedup+=("${p}")
    done
    GPU_RECOMMENDED_DEPS=("${dedup[@]:-}")

    if [[ "${#labels[@]}" -eq 0 ]]; then
        GPU_TYPE="unknown"
        GPU_SUMMARY="$(msg "未识别 (使用通用 mesa)" "Unknown (generic mesa)")"
        GPU_RECOMMENDED_DEPS=(mesa)
    elif [[ "${#labels[@]}" -gt 1 ]]; then
        GPU_TYPE="mixed"
        GPU_SUMMARY="$(join_by ", " "${labels[@]}")"
    else
        GPU_SUMMARY="${labels[0]}"
        if [[ "${has_vm_gpu}" -eq 1 || "${IS_VM}" -eq 1 ]]; then
            GPU_TYPE="vm"
        elif [[ "${has_intel}" -eq 1 ]]; then
            GPU_TYPE="intel"
        elif [[ "${has_amd}" -eq 1 ]]; then
            GPU_TYPE="amd"
        elif [[ "${has_nvidia}" -eq 1 ]]; then
            GPU_TYPE="nvidia"
        fi
    fi

    log_ok "$(msg "显卡/环境: ${GPU_SUMMARY}" "GPU / Environment: ${GPU_SUMMARY}")"
    if [[ "${IS_VM}" -eq 1 ]]; then
        log_info "$(msg \
            "虚拟机提示: 会话脚本会自动启用软件光标回退 (WLR_NO_HARDWARE_CURSORS=1)，无需额外手动配置。" \
            "VM notice: Aetheris session automatically enables software cursor fallback (WLR_NO_HARDWARE_CURSORS=1).")"
    fi
    if [[ "${#GPU_RECOMMENDED_DEPS[@]}" -gt 0 ]]; then
        log_info "$(msg \
            "建议补充基础图形驱动: $(join_by " " "${GPU_RECOMMENDED_DEPS[@]}")" \
            "Recommended graphics packages: $(join_by " " "${GPU_RECOMMENDED_DEPS[@]}")")"
    fi
}

detect_bootloader_and_dm() {
    if [[ -f /boot/loader/loader.conf || -f /efi/loader/loader.conf || -f /boot/efi/loader/loader.conf ]]; then
        BOOTLOADER_NAME="systemd-boot"
    elif [[ -f /etc/default/grub ]]; then
        BOOTLOADER_NAME="grub"
    else
        BOOTLOADER_NAME="unknown"
    fi
    log_ok "$(msg "引导器检测: ${BOOTLOADER_NAME}" "Bootloader: ${BOOTLOADER_NAME}")"

    if [[ -L /etc/systemd/system/display-manager.service ]]; then
        local dm_target
        dm_target="$(basename "$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null || true)")"
        if [[ -n "${dm_target}" && "${dm_target}" != "sddm.service" ]]; then
            OTHER_DM="${dm_target}"
            log_warn "$(msg \
                "检测到当前已启用的登录管理器: ${OTHER_DM}" \
                "Detected existing enabled display manager: ${OTHER_DM}")"
        fi
    fi
}

# -----------------------------------------------------------------------------
# Step 3: Installation source, VM-parity mode, and optional components menu
# -----------------------------------------------------------------------------
choose_source_and_mode() {
    print_step "2/6" "$(msg "安装模式与软件包来源" "Install Mode & Package Source")"

    if [[ "${PKG_SOURCE}" == "local" ]]; then
        log_info "$(msg "使用离线本地包: ${LOCAL_PKG}" "Using local package: ${LOCAL_PKG}")"
    elif [[ "${NON_INTERACTIVE}" -eq 0 ]]; then
        printf '  %s1.%s %s\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
            "$(msg "从 GitHub Releases 自动拉取最新版本（推荐）" "Download latest release from GitHub Releases (recommended)")"
        printf '  %s2.%s %s\n\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
            "$(msg "使用本地 .pkg.tar.zst 离线安装包" "Install from a local .pkg.tar.zst package")"
        local src_choice=""
        while true; do
            prompt_read "$(msg "请选择来源 [1-2] (默认 1): " "Select package source [1-2] (default 1): ")" src_choice "1"
            case "${src_choice}" in
                1) PKG_SOURCE="github"; break ;;
                2)
                    PKG_SOURCE="local"
                    prompt_read "$(msg "请输入本地 .pkg.tar.zst 文件路径: " "Enter path to local .pkg.tar.zst file: ")" LOCAL_PKG ""
                    if [[ -n "${LOCAL_PKG}" ]]; then
                        break
                    fi
                    printf '%s\n' "$(msg "路径不能为空。" "Path cannot be empty.")" > /dev/tty
                    ;;
                *)
                    printf '%s\n' "$(msg "请输入 1 或 2。" "Please enter 1 or 2.")" > /dev/tty
                    ;;
            esac
        done
    fi

    if [[ "${PKG_SOURCE}" == "local" ]]; then
        # Expand leading ~ safely
        if [[ "${LOCAL_PKG}" == "~/"* ]]; then
            LOCAL_PKG="${TARGET_HOME:-$HOME}/${LOCAL_PKG#~/}"
        fi
        [[ -f "${LOCAL_PKG}" ]] || die "$(msg "本地安装包不存在: ${LOCAL_PKG}" "Local package not found: ${LOCAL_PKG}")"
        [[ -r "${LOCAL_PKG}" ]] || die "$(msg "本地安装包不可读: ${LOCAL_PKG}" "Local package is not readable: ${LOCAL_PKG}")"
        [[ "${LOCAL_PKG}" == *.pkg.tar.zst ]] || die "$(msg \
            "本地文件扩展名必须为 .pkg.tar.zst: ${LOCAL_PKG}" \
            "Local package must end with .pkg.tar.zst: ${LOCAL_PKG}")"
    fi

    # Install mode (default: full VM-parity experience)
    if [[ "${SKIP_SILENT_BOOT}" -eq 1 || "${CONFIGURE_SDDM}" -eq 0 ]]; then
        INSTALL_MODE="custom"
    elif [[ "${NON_INTERACTIVE}" -eq 0 ]]; then
        printf '\n  %s1.%s %s\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
            "$(msg "完整体验（与虚拟机一致：静默开/关机动画 + SDDM 自动登录 + 全部系统/用户服务）[推荐]" "Full VM-parity experience (Plymouth silent boot/shutdown + SDDM autologin + all services) [recommended]")"
        printf '  %s2.%s %s\n\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
            "$(msg "自定义模式（手动选择是否启用静默启动与 SDDM 登录接管）" "Custom mode (choose whether to enable silent boot and SDDM autologin)")"
        local mode_choice=""
        while true; do
            prompt_read "$(msg "请选择模式 [1-2] (默认 1): " "Select mode [1-2] (default 1): ")" mode_choice "1"
            case "${mode_choice}" in
                1)
                    INSTALL_MODE="full"
                    SKIP_SILENT_BOOT=0
                    CONFIGURE_SDDM=1
                    OPT_SEL[0]=1
                    break
                    ;;
                2)
                    INSTALL_MODE="custom"
                    if confirm_yn "$(msg "是否启用 Plymouth 静默开机/关机动画？" "Enable Plymouth silent boot/shutdown animation?")" "y"; then
                        SKIP_SILENT_BOOT=0
                        OPT_SEL[0]=1
                    else
                        SKIP_SILENT_BOOT=1
                        OPT_SEL[0]=0
                    fi
                    if confirm_yn "$(msg "是否配置并启用 SDDM 自动登录到 Aetheris？" "Configure and enable SDDM autologin to Aetheris?")" "y"; then
                        CONFIGURE_SDDM=1
                    else
                        CONFIGURE_SDDM=0
                    fi
                    break
                    ;;
                *)
                    printf '%s\n' "$(msg "请输入 1 或 2。" "Please enter 1 or 2.")" > /dev/tty
                    ;;
            esac
        done
    fi

    # Handle conflicting display manager switch
    if [[ "${CONFIGURE_SDDM}" -eq 1 && -n "${OTHER_DM}" ]]; then
        if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
            SWITCH_DM=1
            log_warn "$(msg \
                "自动模式: 将在下一次启动时将默认登录管理器从 ${OTHER_DM} 切换为 sddm.service。" \
                "Unattended mode: will switch default display manager from ${OTHER_DM} to sddm.service on next boot.")"
        elif confirm_yn "$(msg \
            "是否将默认登录管理器从 ${OTHER_DM} 切换为 sddm.service？（不会立刻终止当前桌面会话）" \
            "Switch default display manager from ${OTHER_DM} to sddm.service? (will not kill current session)")" "y"; then
            SWITCH_DM=1
        else
            SWITCH_DM=0
            CONFIGURE_SDDM=0
            log_info "$(msg "已保留现有登录管理器 ${OTHER_DM}，跳过 SDDM 启用。" "Keeping existing display manager ${OTHER_DM}; skipping SDDM enable.")"
        fi
    fi
}

opt_label() {
    local idx="$1"
    case "${idx}" in
        0) msg "plymouth              - 开机 Logo 与静默开/关机动画（VM 一致性必选）" "plymouth              - Silent boot/shutdown animation (VM parity)" ;;
        1) msg "noto-fonts-cjk        - 中文界面字体回退（MiSans 补充）" "noto-fonts-cjk        - CJK fallback fonts (complements MiSans)" ;;
        2) msg "chromium              - 浏览器与未来在线音乐插件运行时" "chromium              - External browser / future online plugin runtime" ;;
        3) msg "xdg-desktop-portal-wlr - labwc 截图与录屏 portal" "xdg-desktop-portal-wlr - Screen capture & portal support for labwc" ;;
        4) msg "ffmpegthumbnailer     - 视频缩略图生成" "ffmpegthumbnailer     - Video thumbnail generation" ;;
        5) msg "hello-plugin          - 内置参考示例插件（安装后自动批准并启用）" "hello-plugin          - Built-in reference plugin (approve & enable)" ;;
        6) msg "本地 .aethplug 插件   - 导入额外的外部 .aethplug 插件包路径" "Local .aethplug       - Import external .aethplug plugin package(s)" ;;
    esac
}

choose_optional_components() {
    print_step "3/6" "$(msg "可选组件与插件勾选" "Optional Components & Plugins")"

    if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        log_info "$(msg "非交互模式: 使用默认选项。" "Non-interactive mode: using default selections.")"
        return 0
    fi

    printf '%s\n' "$(msg \
        "提示: 仓库当前默认不含多用户/在线音乐/Waydroid 插件，以下为实际可用的可选组件与内置插件。" \
        "Note: Multi-user/online-music/Waydroid plugins are not bundled in this repo yet; listed items are available now.")"
    printf '\n'

    local input="" i mark
    while true; do
        for (( i = 0; i < 7; i++ )); do
            if [[ "${OPT_SEL[$i]}" -eq 1 ]]; then
                mark="${C_GREEN}[x]${C_RESET}"
            else
                mark="${C_DIM}[ ]${C_RESET}"
            fi
            printf '  %s %d) %s\n' "${mark}" "$((i + 1))" "$(opt_label "${i}")"
        done
        if [[ "${OPT_SEL[6]}" -eq 1 && "${#LOCAL_AETHPLUG_PATHS[@]}" -gt 0 ]]; then
            printf '      %s-> %s%s\n' "${C_DIM}" "$(join_by ", " "${LOCAL_AETHPLUG_PATHS[@]}")" "${C_RESET}"
        fi
        printf '\n'
        prompt_read "$(msg \
            "输入编号切换 (如 '2 3')，[a]全选 [n]清空 [s]仅装核心，直接回车确认: " \
            "Toggle numbers (e.g. '2 3'), [a]ll, [n]one, [s]kip (core only), Enter to confirm: ")" input ""

        if [[ -z "${input}" ]]; then
            break
        fi

        case "${input,,}" in
            a|all)
                for (( i = 0; i < 6; i++ )); do OPT_SEL[$i]=1; done
                SKIP_SILENT_BOOT=0
                ;;
            n|none)
                for (( i = 0; i < 7; i++ )); do OPT_SEL[$i]=0; done
                LOCAL_AETHPLUG_PATHS=()
                SKIP_SILENT_BOOT=1
                ;;
            s|skip)
                for (( i = 0; i < 7; i++ )); do OPT_SEL[$i]=0; done
                LOCAL_AETHPLUG_PATHS=()
                SKIP_SILENT_BOOT=1
                log_info "$(msg "已跳过所有可选组件与插件（仅安装核心本体）。" "Skipped all optional components and plugins (core only).")"
                break
                ;;
            *)
                # Normalize commas to spaces
                local cleaned="${input//,/ }" token
                local -a tokens=()
                set -f
                IFS=' ' read -r -a tokens <<< "${cleaned}" || true
                set +f
                for token in "${tokens[@]:-}"; do
                    if [[ "${token}" =~ ^[1-7]$ ]]; then
                        local idx=$((token - 1))
                        if [[ "${OPT_SEL[$idx]}" -eq 1 ]]; then
                            OPT_SEL[$idx]=0
                            [[ "${idx}" -eq 0 ]] && SKIP_SILENT_BOOT=1
                            [[ "${idx}" -eq 6 ]] && LOCAL_AETHPLUG_PATHS=()
                        else
                            OPT_SEL[$idx]=1
                            if [[ "${idx}" -eq 0 ]]; then
                                SKIP_SILENT_BOOT=0
                            elif [[ "${idx}" -eq 6 ]]; then
                                local raw_paths=""
                                prompt_read "$(msg \
                                    "输入 .aethplug 文件路径（多个用逗号分隔）: " \
                                    "Enter .aethplug file path(s) (comma-separated): ")" raw_paths ""
                                LOCAL_AETHPLUG_PATHS=()
                                local p_item
                                local -a split_paths=()
                                IFS=',' read -r -a split_paths <<< "${raw_paths}" || true
                                for p_item in "${split_paths[@]:-}"; do
                                    p_item="${p_item#"${p_item%%[![:space:]]*}"}"
                                    p_item="${p_item%"${p_item##*[![:space:]]}"}"
                                    [[ -z "${p_item}" ]] && continue
                                    [[ "${p_item}" == "~/"* ]] && p_item="${TARGET_HOME}/${p_item#~/}"
                                    if [[ -f "${p_item}" ]]; then
                                        LOCAL_AETHPLUG_PATHS+=("${p_item}")
                                    else
                                        log_warn "$(msg "文件不存在，已忽略: ${p_item}" "File not found, ignored: ${p_item}")"
                                    fi
                                done
                                if [[ "${#LOCAL_AETHPLUG_PATHS[@]}" -eq 0 ]]; then
                                    OPT_SEL[6]=0
                                fi
                            fi
                        fi
                    else
                        printf '%s\n' "$(msg "忽略无效输入: ${token}" "Ignored invalid input: ${token}")" > /dev/tty
                    fi
                done
                ;;
        esac
        printf '\n'
    done

    # Confirm GPU extra driver packages
    if [[ "${SKIP_DEPS}" -eq 0 && "${#GPU_RECOMMENDED_DEPS[@]}" -gt 0 ]]; then
        local gpu_deps_str
        gpu_deps_str="$(join_by " " "${GPU_RECOMMENDED_DEPS[@]}")"
        if confirm_yn "$(msg \
            "是否同时安装对应显卡基础驱动 (${gpu_deps_str})？" \
            "Install recommended graphics driver packages (${gpu_deps_str})?")" "y"; then
            INSTALL_GPU_DEPS=1
        else
            INSTALL_GPU_DEPS=0
        fi
    fi
}

selected_opt_names() {
    local names=()
    [[ "${OPT_SEL[0]}" -eq 1 ]] && names+=("plymouth")
    [[ "${OPT_SEL[1]}" -eq 1 ]] && names+=("noto-fonts-cjk")
    [[ "${OPT_SEL[2]}" -eq 1 ]] && names+=("chromium")
    [[ "${OPT_SEL[3]}" -eq 1 ]] && names+=("xdg-desktop-portal-wlr")
    [[ "${OPT_SEL[4]}" -eq 1 ]] && names+=("ffmpegthumbnailer")
    [[ "${OPT_SEL[5]}" -eq 1 ]] && names+=("hello-plugin")
    [[ "${OPT_SEL[6]}" -eq 1 && "${#LOCAL_AETHPLUG_PATHS[@]}" -gt 0 ]] && names+=("local:.aethplug(${#LOCAL_AETHPLUG_PATHS[@]})")
    if [[ "${#names[@]}" -eq 0 ]]; then
        msg "无（仅核心本体）" "None (core only)"
    else
        join_by " " "${names[@]}"
    fi
}

show_plan_and_confirm() {
    printf '\n'
    print_rule
    printf '  %s%s%s\n' "${C_BOLD}" "$(msg "安装计划确认" "Installation Plan Summary")" "${C_RESET}"
    print_rule
    printf '  %-20s %s\n' "$(msg "默认语言:" "Language:")" "$([[ "${UI_LANG}" == "zh" ]] && echo "简体中文 (zh_CN)" || echo "English (en_US)")"
    printf '  %-20s %s\n' "$(msg "目标桌面用户:" "Desktop User:")" "${TARGET_USER}"
    printf '  %-20s %s\n' "$(msg "安装包来源:" "Package Source:")" "$([[ "${PKG_SOURCE}" == "local" ]] && echo "${LOCAL_PKG}" || echo "GitHub Releases (latest)")"
    printf '  %-20s %s\n' "$(msg "显卡/环境:" "GPU / Env:")" "${GPU_SUMMARY}"
    printf '  %-20s %s\n' "$(msg "静默开/关机动画:" "Silent Boot:")" "$([[ "${SKIP_SILENT_BOOT}" -eq 0 && "${OPT_SEL[0]}" -eq 1 ]] && msg "启用 (Plymouth: aetheris)" "Enabled (Plymouth: aetheris)" || msg "跳过" "Skipped")"
    printf '  %-20s %s\n' "$(msg "SDDM 自动登录:" "SDDM Autologin:")" "$([[ "${CONFIGURE_SDDM}" -eq 1 ]] && msg "启用 (User=${TARGET_USER})" "Enabled (User=${TARGET_USER})" || msg "跳过" "Skipped")"
    printf '  %-20s %s\n' "$(msg "可选组件与插件:" "Optional/Plugins:")" "$(selected_opt_names)"
    print_rule
    printf '\n'

    if ! confirm_yn "$(msg "确认开始安装并应用上述配置？" "Proceed with installation using the plan above?")" "y"; then
        log_info "$(msg "用户已取消安装，未修改系统。" "Installation cancelled by user. No changes were made.")"
        exit 0
    fi
}

# -----------------------------------------------------------------------------
# Step 4: Install dependencies (pacman -S --needed)
# -----------------------------------------------------------------------------
install_dependencies() {
    print_step "4/6" "$(msg "安装系统依赖与可选组件" "Installing Dependencies")"

    if [[ "${SKIP_DEPS}" -eq 1 ]]; then
        log_warn "$(msg "已指定 --skip-deps，跳过 pacman 依赖安装。" "Skipping dependency installation (--skip-deps).")"
        return 0
    fi

    local pkgs=("${CORE_DEPS[@]}")
    [[ "${OPT_SEL[0]}" -eq 1 ]] && pkgs+=(plymouth)
    [[ "${OPT_SEL[1]}" -eq 1 ]] && pkgs+=(noto-fonts-cjk)
    [[ "${OPT_SEL[2]}" -eq 1 ]] && pkgs+=(chromium)
    [[ "${OPT_SEL[3]}" -eq 1 ]] && pkgs+=(xdg-desktop-portal-wlr)
    [[ "${OPT_SEL[4]}" -eq 1 ]] && pkgs+=(ffmpegthumbnailer)
    if [[ "${INSTALL_GPU_DEPS}" -eq 1 && "${#GPU_RECOMMENDED_DEPS[@]}" -gt 0 ]]; then
        pkgs+=("${GPU_RECOMMENDED_DEPS[@]}")
    fi

    # Deduplicate package list
    local uniq_pkgs=() p exists u
    for p in "${pkgs[@]}"; do
        exists=0
        for u in "${uniq_pkgs[@]:-}"; do
            [[ "${u}" == "${p}" ]] && { exists=1; break; }
        done
        [[ "${exists}" -eq 0 ]] && uniq_pkgs+=("${p}")
    done

    log_info "$(msg \
        "正在执行 pacman -Syu --needed（共 ${#uniq_pkgs[@]} 个包，已安装的包会自动跳过）..." \
        "Running pacman -Syu --needed (${#uniq_pkgs[@]} packages; already-installed packages will be skipped)...")"

    if ! ${SUDO} pacman -Syu --needed --noconfirm "${uniq_pkgs[@]}"; then
        die "$(msg \
            "依赖安装失败！请检查网络连接、Arch 镜像源配置或 pacman 锁文件后重试。" \
            "Dependency installation failed! Check network, mirrors, or pacman lock and retry.")"
    fi
    log_ok "$(msg "系统依赖已就绪。" "System dependencies are ready.")"
}

# -----------------------------------------------------------------------------
# Step 5: Fetch, verify, and install main package
# -----------------------------------------------------------------------------
parse_release_json() {
    local json_file="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "${json_file}" <<'PY'
import json, re, sys
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
tag = str(data.get("tag_name") or "")
assets = data.get("assets") or []

pkg_asset = None
for a in assets:
    name = str(a.get("name") or "")
    if re.fullmatch(r"aetheris-loran-.*-x86_64\.pkg\.tar\.zst", name):
        pkg_asset = a
        break

if not pkg_asset:
    print(f"TAG\t{tag}")
    sys.exit(0)

pkg_name = str(pkg_asset.get("name") or "")
pkg_url = str(pkg_asset.get("browser_download_url") or "")

sum_name = ""
sum_url = ""
for target in (pkg_name + ".sha256", "SHA256SUMS", "sha256sums.txt"):
    for a in assets:
        if str(a.get("name") or "") == target:
            sum_name = target
            sum_url = str(a.get("browser_download_url") or "")
            break
    if sum_url:
        break

if not sum_url:
    for a in assets:
        name = str(a.get("name") or "")
        if name.endswith(".sha256") and pkg_name in name:
            sum_name = name
            sum_url = str(a.get("browser_download_url") or "")
            break

print(f"TAG\t{tag}")
print(f"PKG\t{pkg_name}\t{pkg_url}")
if sum_url:
    print(f"SUM\t{sum_name}\t{sum_url}")
PY
    elif command -v jq >/dev/null 2>&1; then
        local tag pkg_line sum_line
        tag="$(jq -r '.tag_name // ""' "${json_file}")"
        printf 'TAG\t%s\n' "${tag}"
        pkg_line="$(jq -r '.assets[]? | select(.name | test("^aetheris-loran-.*-x86_64\\.pkg\\.tar\\.zst$")) | "PKG\t\(.name)\t\(.browser_download_url)"' "${json_file}" | head -n1)"
        if [[ -n "${pkg_line}" ]]; then
            printf '%s\n' "${pkg_line}"
            local pname
            pname="$(printf '%s' "${pkg_line}" | cut -f2)"
            sum_line="$(jq -r --arg p "${pname}.sha256" '.assets[]? | select(.name == $p or .name == "SHA256SUMS" or .name == "sha256sums.txt") | "SUM\t\(.name)\t\(.browser_download_url)"' "${json_file}" | head -n1)"
            [[ -n "${sum_line}" ]] && printf '%s\n' "${sum_line}"
        fi
    else
        die "$(msg \
            "解析 GitHub Release JSON 需要 python3 或 jq，请先安装其中之一 (sudo pacman -S python)。" \
            "python3 or jq is required to parse GitHub Release metadata. Install one (sudo pacman -S python).")"
    fi
}

fetch_release_package() {
    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aetheris-install.XXXXXX")"
    local hdr_file="${TMP_DIR}/release.headers"
    local json_file="${TMP_DIR}/release.json"
    local http_code="" curl_rc=0

    log_info "$(msg \
        "正在查询 GitHub Releases 最新版本..." \
        "Querying latest release from GitHub Releases...")"

    set +e
    http_code="$(curl -sS -L \
        -H "Accept: application/vnd.github+json" \
        -H "User-Agent: Aetheris-Loran-Installer" \
        -D "${hdr_file}" \
        -o "${json_file}" \
        -w '%{http_code}' \
        --connect-timeout 15 \
        --max-time 60 \
        "${GITHUB_API_LATEST}")"
    curl_rc=$?
    set -e

    if [[ "${curl_rc}" -ne 0 ]]; then
        die "$(msg \
            "请求 GitHub API 失败 (curl 退出码 ${curl_rc})。请检查网络/代理或使用 --local <包路径> 离线安装。" \
            "Failed to query GitHub API (curl exit ${curl_rc}). Check network/proxy or use --local <path>.")"
    fi

    if [[ "${http_code}" == "403" || "${http_code}" == "429" ]]; then
        local reset_epoch reset_str=""
        reset_epoch="$(awk 'tolower($1)=="x-ratelimit-reset:"{gsub("\r","",$2); print $2}' "${hdr_file}" | tail -n1)"
        if [[ -n "${reset_epoch}" && "${reset_epoch}" =~ ^[0-9]+$ ]]; then
            reset_str="$(date -d "@${reset_epoch}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "${reset_epoch}")"
        fi
        die "$(msg \
            "GitHub API 触发限流 (HTTP ${http_code})${reset_str:+，预计重置时间: ${reset_str}}。请稍后重试，或手动下载后使用 --local <path> 离线安装 (${FALLBACK_PKG_URL})。" \
            "GitHub API rate limit exceeded (HTTP ${http_code})${reset_str:+; resets around ${reset_str}}. Retry later or download manually and pass --local <path> (${FALLBACK_PKG_URL}).")"
    fi

    if [[ "${http_code}" == "404" ]]; then
        die "$(msg \
            "仓库尚未发布可用 Release (HTTP 404)。请使用本地打包产物配合 --local <path> 安装，或查看 ${FALLBACK_PKG_URL}。" \
            "No published GitHub Release found (HTTP 404). Build locally and pass --local <path>, or visit ${FALLBACK_PKG_URL}.")"
    fi

    if [[ "${http_code}" != "200" ]]; then
        die "$(msg \
            "GitHub API 返回异常状态码 (HTTP ${http_code})。请稍后重试或使用 --local <path>。" \
            "Unexpected GitHub API response (HTTP ${http_code}). Retry later or use --local <path>.")"
    fi

    local parsed
    parsed="$(parse_release_json "${json_file}")"

    local line kind col2 col3 pkg_url="" sum_name="" sum_url=""
    while IFS=$'\t' read -r kind col2 col3; do
        case "${kind}" in
            TAG) RELEASE_TAG="${col2}" ;;
            PKG) PKG_NAME="${col2}"; pkg_url="${col3}" ;;
            SUM) sum_name="${col2}"; sum_url="${col3}" ;;
        esac
    done <<< "${parsed}"

    if [[ -z "${pkg_url}" || -z "${PKG_NAME}" ]]; then
        die "$(msg \
            "最新 Release (${RELEASE_TAG:-unknown}) 中未找到匹配 aetheris-loran-*-x86_64.pkg.tar.zst 的安装包。请使用 --local <path> 安装。" \
            "No aetheris-loran-*-x86_64.pkg.tar.zst asset found in latest release (${RELEASE_TAG:-unknown}). Use --local <path>.")"
    fi

    log_ok "$(msg \
        "发现最新版本: ${RELEASE_TAG:-unknown} (${PKG_NAME})" \
        "Found latest release: ${RELEASE_TAG:-unknown} (${PKG_NAME})")"

    DOWNLOADED_PKG="${TMP_DIR}/${PKG_NAME}"
    log_info "$(msg "正在下载安装包..." "Downloading package...")"
    if ! curl -fL --progress-bar --connect-timeout 15 --retry 2 --retry-delay 2 -o "${DOWNLOADED_PKG}" "${pkg_url}"; then
        die "$(msg \
            "下载安装包失败: ${pkg_url}。请检查网络后重试，或手动下载后使用 --local <path>。" \
            "Failed to download package: ${pkg_url}. Retry or download manually with --local <path>.")"
    fi
    PKG_PATH="${DOWNLOADED_PKG}"

    if [[ -n "${sum_url}" ]]; then
        DOWNLOADED_SUM="${TMP_DIR}/${sum_name}"
        log_info "$(msg "正在下载校验文件 (${sum_name})..." "Downloading checksum file (${sum_name})...")"
        if curl -fsSL --connect-timeout 15 --retry 2 --retry-delay 2 -o "${DOWNLOADED_SUM}" "${sum_url}"; then
            verify_sha256 "${PKG_PATH}" "${DOWNLOADED_SUM}" "${PKG_NAME}"
        else
            log_warn "$(msg \
                "下载校验文件失败: ${sum_name}。" \
                "Failed to download checksum file: ${sum_name}.")"
            if ! confirm_yn "$(msg "是否跳过哈希校验继续安装？（不推荐）" "Skip SHA256 verification and continue? (not recommended)")" "n"; then
                die "$(msg "已中止安装。" "Installation aborted.")"
            fi
        fi
    else
        log_warn "$(msg \
            "该 Release 未提供 .sha256 / SHA256SUMS 校验文件，无法校验下载完整性。" \
            "No .sha256 / SHA256SUMS file found in release; cannot verify package integrity.")"
        if [[ "${NON_INTERACTIVE}" -eq 0 ]]; then
            if ! confirm_yn "$(msg "确认继续安装未经哈希校验的安装包？" "Continue installing unverified package?")" "y"; then
                die "$(msg "已中止安装。" "Installation aborted.")"
            fi
        fi
    fi
}

verify_sha256() {
    local pkg_file="$1"
    local sum_file="$2"
    local pkg_basename="$3"
    local expected="" actual=""

    # Support both multi-line SHA256SUMS and single bare hash files
    expected="$(awk -v target="${pkg_basename}" '
        {
            gsub(/\r/, "")
            h = $1
            f = $2
            sub(/^\*/, "", f)
            sub(/^.*\//, "", f)
            if (f == target && h ~ /^[0-9a-fA-F]{64}$/) { print tolower(h); exit }
        }
    ' "${sum_file}")"

    if [[ -z "${expected}" ]]; then
        expected="$(awk '
            {
                gsub(/\r/, "")
                if (NF == 1 && $1 ~ /^[0-9a-fA-F]{64}$/) { print tolower($1); exit }
                if (NF >= 1 && $1 ~ /^[0-9a-fA-F]{64}$/) { print tolower($1); exit }
            }
        ' "${sum_file}")"
    fi

    if [[ -z "${expected}" ]]; then
        log_warn "$(msg \
            "校验文件 ${sum_file} 中未找到 ${pkg_basename} 对应的有效 SHA256 值。" \
            "No valid SHA256 entry for ${pkg_basename} found in ${sum_file}.")"
        return 0
    fi

    actual="$(sha256sum "${pkg_file}" | awk '{print tolower($1)}')"
    if [[ "${expected}" != "${actual}" ]]; then
        die "$(msg \
            "SHA256 校验失败！预期: ${expected}，实际: ${actual}。安装包可能已损坏或被篡改，已中止安装。" \
            "SHA256 mismatch! Expected: ${expected}, Got: ${actual}. Aborting installation.")"
    fi
    log_ok "$(msg "SHA256 校验通过: ${actual:0:16}..." "SHA256 verified: ${actual:0:16}...")"
}

install_main_package() {
    print_step "5/6" "$(msg "获取并安装 Aetheris 主包" "Fetching & Installing Aetheris Package")"

    if [[ "${PKG_SOURCE}" == "local" ]]; then
        PKG_PATH="$(readlink -f "${LOCAL_PKG}")"
        PKG_NAME="$(basename "${PKG_PATH}")"
        local pkg_dir
        pkg_dir="$(dirname "${PKG_PATH}")"
        if [[ -f "${PKG_PATH}.sha256" ]]; then
            verify_sha256 "${PKG_PATH}" "${PKG_PATH}.sha256" "${PKG_NAME}"
        elif [[ -f "${pkg_dir}/SHA256SUMS" ]]; then
            verify_sha256 "${PKG_PATH}" "${pkg_dir}/SHA256SUMS" "${PKG_NAME}"
        fi
    else
        fetch_release_package
    fi

    local skip_boot_env=0
    if [[ "${SKIP_SILENT_BOOT}" -eq 1 || "${OPT_SEL[0]}" -eq 0 ]]; then
        skip_boot_env=1
    fi

    log_info "$(msg \
        "正在执行 pacman -U 部署 ${PKG_NAME}（将保留 /etc/aetheris/* 与 \$HOME 已有数据）..." \
        "Installing ${PKG_NAME} with pacman -U (preserving /etc/aetheris/* and \$HOME data)...")"

    local env_args=("AETHERIS_SKIP_SILENT_BOOT=${skip_boot_env}")
    if [[ -n "${SUDO}" ]]; then
        if ! sudo env "${env_args[@]}" pacman -U --needed --noconfirm "${PKG_PATH}"; then
            die "$(msg \
                "主包安装失败 (pacman -U)。请查看上方错误信息。" \
                "Failed to install package with pacman -U. Check output above.")"
        fi
    else
        if ! env "${env_args[@]}" pacman -U --needed --noconfirm "${PKG_PATH}"; then
            die "$(msg \
                "主包安装失败 (pacman -U)。请查看上方错误信息。" \
                "Failed to install package with pacman -U. Check output above.")"
        fi
    fi

    PKG_VERSION="$(pacman -Q aetheris-loran 2>/dev/null || echo "${PKG_NAME}")"
    log_ok "$(msg "已安装: ${PKG_VERSION}" "Installed: ${PKG_VERSION}")"
}

# -----------------------------------------------------------------------------
# Step 6: VM-parity post-install configuration
# -----------------------------------------------------------------------------
ensure_silent_boot() {
    if [[ "${SKIP_SILENT_BOOT}" -eq 1 || "${OPT_SEL[0]}" -eq 0 ]]; then
        SILENT_BOOT_STATUS="$(msg "已跳过" "Skipped")"
        return 0
    fi

    if [[ ! -x /usr/lib/aetheris/aetheris-silent-boot ]]; then
        SILENT_BOOT_STATUS="$(msg "未找到 aetheris-silent-boot" "aetheris-silent-boot missing")"
        log_warn "${SILENT_BOOT_STATUS}"
        return 0
    fi

    if ! command -v plymouth-set-default-theme >/dev/null 2>&1; then
        SILENT_BOOT_STATUS="$(msg "缺少 plymouth，已跳过" "plymouth not installed; skipped")"
        log_warn "${SILENT_BOOT_STATUS}"
        return 0
    fi

    local status_out=""
    status_out="$(${SUDO} /usr/lib/aetheris/aetheris-silent-boot status 2>/dev/null || true)"
    if printf '%s' "${status_out}" | grep -qE '^Backup:[[:space:]]+PRESENT' \
        && printf '%s' "${status_out}" | grep -qE '^Checksums:[[:space:]]+OK' \
        && ! printf '%s' "${status_out}" | grep -qE '^Plymouth:[[:space:]]+not installed'; then
        SILENT_BOOT_STATUS="$(msg "已生效 (Plymouth: aetheris，备份已创建)" "Applied (Plymouth: aetheris, backup saved)")"
        log_ok "${SILENT_BOOT_STATUS}"
        return 0
    fi

    log_info "$(msg "正在核验并应用静默开/关机动画 (aetheris-silent-boot apply)..." "Applying silent boot/shutdown animation (aetheris-silent-boot apply)...")"
    if ${SUDO} /usr/lib/aetheris/aetheris-silent-boot apply; then
        SILENT_BOOT_STATUS="$(msg "已生效 (Plymouth: aetheris，备份位于 /var/lib/aetheris/boot-backup/)" "Applied (Plymouth: aetheris, backup at /var/lib/aetheris/boot-backup/)")"
        log_ok "${SILENT_BOOT_STATUS}"
    else
        SILENT_BOOT_STATUS="$(msg "应用未完成（已自动回滚，请检查引导器日志）" "Not applied (rolled back automatically; check bootloader logs)")"
        log_warn "${SILENT_BOOT_STATUS}"
    fi
}

configure_sddm_autologin() {
    if [[ "${CONFIGURE_SDDM}" -eq 0 ]]; then
        SDDM_STATUS="$(msg "已跳过" "Skipped")"
        return 0
    fi

    local sddm_conf="/etc/sddm.conf.d/90-aetheris.conf"
    local tmp_conf="${TMP_DIR:-/tmp}/90-aetheris.conf"
    mkdir -p "$(dirname "${tmp_conf}")"

    cat > "${tmp_conf}" <<EOF
# Aetheris 观澜 · Loran — SDDM 会话策略 (configured by install.sh)
[Autologin]
User=${TARGET_USER}
Session=aetheris
Relogin=true

[General]
DisplayServer=x11
Numlock=none

[Theme]
Current=aetheris
ThemeDir=/usr/share/sddm/themes
EOF

    ${SUDO} install -Dm0644 "${tmp_conf}" "${sddm_conf}"
    rm -f "${tmp_conf}"

    if command -v systemctl >/dev/null 2>&1; then
        if [[ "${SWITCH_DM}" -eq 1 && -n "${OTHER_DM}" ]]; then
            ${SUDO} systemctl disable "${OTHER_DM}" >/dev/null 2>&1 || true
            log_info "$(msg "已禁用原登录管理器: ${OTHER_DM}" "Disabled previous display manager: ${OTHER_DM}")"
        fi
        if ${SUDO} systemctl enable sddm.service >/dev/null 2>&1; then
            SDDM_STATUS="$(msg "已启用 (自动登录用户: ${TARGET_USER})" "Enabled (autologin user: ${TARGET_USER})")"
            log_ok "${SDDM_STATUS}"
        else
            SDDM_STATUS="$(msg "配置已写入，但 systemctl enable sddm 失败" "Config written, but systemctl enable sddm failed")"
            log_warn "${SDDM_STATUS}"
        fi
    else
        SDDM_STATUS="$(msg "配置已写入 (${sddm_conf})" "Config written (${sddm_conf})")"
    fi
}

ensure_fontconfig_link() {
    local src="/usr/share/aetheris/fontconfig/99-aetheris-zh-cn.conf"
    local dst="/etc/fonts/conf.d/99-aetheris-zh-cn.conf"

    if [[ ! -f "${src}" ]]; then
        FONTCONFIG_STATUS="$(msg "未找到字体规则文件" "Fontconfig rule missing")"
        return 0
    fi

    if [[ ! -e "${dst}" && ! -L "${dst}" ]]; then
        ${SUDO} mkdir -p /etc/fonts/conf.d
        ${SUDO} ln -s "${src}" "${dst}"
        command -v fc-cache >/dev/null 2>&1 && ${SUDO} fc-cache -f >/dev/null 2>&1 || true
        FONTCONFIG_STATUS="$(msg "已链接并刷新缓存 (MiSans + Noto CJK)" "Linked & cache refreshed (MiSans + Noto CJK)")"
    else
        FONTCONFIG_STATUS="$(msg "已存在，保留现有配置" "Already present (preserved)")"
    fi
    log_ok "$(msg "字体配置: ${FONTCONFIG_STATUS}" "Fontconfig: ${FONTCONFIG_STATUS}")"
}

write_initial_language() {
    local locale_val="zh_CN"
    [[ "${UI_LANG}" == "en" ]] && locale_val="en_US"

    local cfg_dir="${TARGET_HOME}/.config/aetheris"
    local cfg_file="${cfg_dir}/settings.ini"

    ${SUDO} mkdir -p "${cfg_dir}"
    ${SUDO} chown "${TARGET_USER}:${TARGET_GROUP}" "${cfg_dir}"

    if command -v python3 >/dev/null 2>&1; then
        ${SUDO} python3 - "${cfg_file}" "${locale_val}" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
lang = sys.argv[2]

if path.exists():
    lines = path.read_text(encoding="utf-8").splitlines()
else:
    lines = []

out = []
in_general = False
saw_general = False
wrote_lang = False

for line in lines:
    stripped = line.strip()
    if stripped.startswith("[") and stripped.endswith("]"):
        if in_general and not wrote_lang:
            out.append(f"language={lang}")
            wrote_lang = True
        in_general = (stripped == "[General]")
        if in_general:
            saw_general = True
        out.append(line)
        continue
    if in_general and stripped.startswith("language="):
        out.append(f"language={lang}")
        wrote_lang = True
        continue
    out.append(line)

if in_general and not wrote_lang:
    out.append(f"language={lang}")
    wrote_lang = True

if not saw_general:
    if out and out[-1] != "":
        out.append("")
    out.append("[General]")
    out.append(f"language={lang}")

path.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
    else
        local tmp_ini="${TMP_DIR:-/tmp}/aetheris-settings.ini"
        if ${SUDO} test -f "${cfg_file}"; then
            ${SUDO} awk -v val="${locale_val}" '
                /^\[General\]$/ { in_g=1; saw_g=1; print; next }
                /^\[.*\]$/ {
                    if (in_g && !wrote) { print "language=" val; wrote=1 }
                    in_g=0; print; next
                }
                in_g && /^language=/ { print "language=" val; wrote=1; next }
                { print }
                END {
                    if (in_g && !wrote) { print "language=" val }
                    else if (!saw_g) { print "\n[General]\nlanguage=" val }
                }
            ' "${cfg_file}" > "${tmp_ini}"
        else
            printf '[General]\nlanguage=%s\n' "${locale_val}" > "${tmp_ini}"
        fi
        ${SUDO} cp -f "${tmp_ini}" "${cfg_file}"
        rm -f "${tmp_ini}"
    fi

    ${SUDO} chown "${TARGET_USER}:${TARGET_GROUP}" "${cfg_file}"
    ${SUDO} chmod 0600 "${cfg_file}"
    LANG_CONFIG_STATUS="${locale_val} -> ${cfg_file}"
    log_ok "$(msg "已写入初始系统语言: ${LANG_CONFIG_STATUS}" "Initial system language saved: ${LANG_CONFIG_STATUS}")"
}

run_as_target_user() {
    local xdg_rt="/run/user/${TARGET_UID}"
    local env_vars=(
        "HOME=${TARGET_HOME}"
        "USER=${TARGET_USER}"
        "LOGNAME=${TARGET_USER}"
        "XDG_CONFIG_HOME=${TARGET_HOME}/.config"
        "XDG_DATA_HOME=${TARGET_HOME}/.local/share"
        "XDG_CACHE_HOME=${TARGET_HOME}/.cache"
        "XDG_RUNTIME_DIR=${xdg_rt}"
    )
    if [[ -S "${xdg_rt}/bus" ]]; then
        env_vars+=("DBUS_SESSION_BUS_ADDRESS=unix:path=${xdg_rt}/bus")
    fi

    if [[ "$(id -un)" == "${TARGET_USER}" ]]; then
        env "${env_vars[@]}" "$@"
    elif [[ "${EUID}" -eq 0 ]]; then
        if command -v runuser >/dev/null 2>&1; then
            runuser -u "${TARGET_USER}" -- env "${env_vars[@]}" "$@"
        else
            su -s /bin/sh "${TARGET_USER}" -c 'env "$@"' -- _ "${env_vars[@]}" "$@"
        fi
    else
        sudo -u "${TARGET_USER}" env "${env_vars[@]}" "$@"
    fi
}

enable_user_unit_offline_fallback() {
    local unit="$1"
    local unit_src="/usr/lib/systemd/user/${unit}"
    local wants_dir="${TARGET_HOME}/.config/systemd/user/default.target.wants"
    local gs_wants_dir="${TARGET_HOME}/.config/systemd/user/graphical-session.target.wants"
    [[ -f "${unit_src}" ]] || return 1

    ${SUDO} mkdir -p "${wants_dir}" "${gs_wants_dir}"
    ${SUDO} ln -sf "${unit_src}" "${wants_dir}/${unit}"
    ${SUDO} ln -sf "${unit_src}" "${gs_wants_dir}/${unit}"
    ${SUDO} chown -R "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.config/systemd"
    return 0
}

enable_system_and_user_services() {
    if ! command -v systemctl >/dev/null 2>&1; then
        log_warn "$(msg "未找到 systemctl，跳过服务启用。" "systemctl not found; skipping service enablement.")"
        return 0
    fi

    ${SUDO} systemctl daemon-reload >/dev/null 2>&1 || true

    local sys_units=(aetheris-device-init.service aetheris-system-info.service NetworkManager.service)
    local u
    for u in "${sys_units[@]}"; do
        if systemctl list-unit-files "${u}" >/dev/null 2>&1; then
            if ${SUDO} systemctl enable "${u}" >/dev/null 2>&1; then
                SYS_SERVICES_STATUS+=("${u}:enabled")
                # Start safe non-display daemons immediately when running on live systemd
                if [[ "${u}" != "NetworkManager.service" || "$(systemctl is-active "${u}" 2>/dev/null || true)" == "inactive" ]]; then
                    ${SUDO} systemctl start "${u}" >/dev/null 2>&1 || true
                fi
                log_ok "$(msg "系统服务已启用: ${u}" "System service enabled: ${u}")"
            else
                SYS_SERVICES_STATUS+=("${u}:failed")
                log_warn "$(msg "启用系统服务失败: ${u}" "Failed to enable system service: ${u}")"
            fi
        fi
    done

    local user_units=(
        aetheris-plugin-host.service
        aetheris-music-service.service
        pipewire.service
        pipewire-pulse.service
        wireplumber.service
    )
    for u in "${user_units[@]}"; do
        if [[ ! -f "/usr/lib/systemd/user/${u}" ]]; then
            continue
        fi
        if run_as_target_user systemctl --user enable "${u}" >/dev/null 2>&1; then
            USER_SERVICES_STATUS+=("${u}:enabled")
            log_ok "$(msg "用户服务已启用 (${TARGET_USER}): ${u}" "User service enabled (${TARGET_USER}): ${u}")"
        elif enable_user_unit_offline_fallback "${u}"; then
            USER_SERVICES_STATUS+=("${u}:linked")
            log_ok "$(msg "用户服务已离线建立自启链接 (${TARGET_USER}): ${u}" "User service enabled via symlink (${TARGET_USER}): ${u}")"
        else
            USER_SERVICES_STATUS+=("${u}:failed")
            log_warn "$(msg "启用用户服务失败: ${u}" "Failed to enable user service: ${u}")"
        fi
    done

    # Reload user systemd if currently running
    if [[ -S "/run/user/${TARGET_UID}/bus" ]]; then
        run_as_target_user systemctl --user daemon-reload >/dev/null 2>&1 || true
    fi
}

install_selected_plugins() {
    if ! command -v aetheris-plugin-host >/dev/null 2>&1; then
        return 0
    fi

    if [[ "${OPT_SEL[5]}" -eq 1 ]]; then
        if [[ -d /usr/lib/aetheris/plugins/hello-plugin ]]; then
            log_info "$(msg "正在启用内置示例插件 hello-plugin..." "Enabling built-in reference plugin hello-plugin...")"
            if run_as_target_user aetheris-plugin-host install /usr/lib/aetheris/plugins/hello-plugin --approve --enable; then
                PLUGINS_STATUS+=("hello-plugin:enabled")
                log_ok "$(msg "已启用插件: hello-plugin" "Plugin enabled: hello-plugin")"
            else
                PLUGINS_STATUS+=("hello-plugin:failed")
                log_warn "$(msg "启用 hello-plugin 失败，可稍后手动执行。" "Failed to enable hello-plugin; retry manually later.")"
            fi
        fi
    fi

    if [[ "${OPT_SEL[6]}" -eq 1 && "${#LOCAL_AETHPLUG_PATHS[@]}" -gt 0 ]]; then
        local plug_path plug_name
        for plug_path in "${LOCAL_AETHPLUG_PATHS[@]}"; do
            plug_name="$(basename "${plug_path}")"
            log_info "$(msg "正在安装本地插件 ${plug_name}..." "Installing local plugin ${plug_name}...")"
            if run_as_target_user aetheris-plugin-host install "${plug_path}" --approve --enable; then
                PLUGINS_STATUS+=("${plug_name}:enabled")
                log_ok "$(msg "已安装并启用插件: ${plug_name}" "Plugin installed & enabled: ${plug_name}")"
            else
                PLUGINS_STATUS+=("${plug_name}:failed")
                log_warn "$(msg "安装插件失败: ${plug_path}" "Failed to install plugin: ${plug_path}")"
            fi
        done
    fi
}

check_power_readiness() {
    local has_polkit=0 has_dbus=0
    [[ -x /usr/lib/polkit-1/polkitd || -x /usr/bin/pkexec ]] && has_polkit=1
    command -v busctl >/dev/null 2>&1 && has_dbus=1

    if [[ "${has_polkit}" -eq 1 && "${has_dbus}" -eq 1 && "${CONFIGURE_SDDM}" -eq 1 ]]; then
        if [[ "${SKIP_SILENT_BOOT}" -eq 0 && "${OPT_SEL[0]}" -eq 1 ]]; then
            POWER_READY_NOTE="$(msg "就绪（systemd-logind 免密关机/重启 + Plymouth 关机动画）" "Ready (passwordless systemd-logind poweroff/reboot + Plymouth animation)")"
        else
            POWER_READY_NOTE="$(msg "就绪（systemd-logind 免密关机/重启）" "Ready (passwordless systemd-logind poweroff/reboot)")"
        fi
    else
        POWER_READY_NOTE="$(msg "基础就绪（请确保本地 seat 会话、dbus 与 polkit 正常运行）" "Partial (ensure local seat session, dbus, and polkit are active)")"
    fi
}

configure_all() {
    print_step "6/6" "$(msg "收尾配置（与虚拟机全链路对齐）" "Finalizing VM-Parity Configuration")"
    ensure_fontconfig_link
    write_initial_language
    ensure_silent_boot
    configure_sddm_autologin
    enable_system_and_user_services
    install_selected_plugins
    check_power_readiness
}

# -----------------------------------------------------------------------------
# Completion summary & post-install action
# -----------------------------------------------------------------------------
print_completion_summary() {
    local plugins_str sys_str user_str
    if [[ "${#PLUGINS_STATUS[@]}" -eq 0 ]]; then
        plugins_str="$(msg "无（仅核心本体）" "None (core only)")"
    else
        plugins_str="$(join_by ", " "${PLUGINS_STATUS[@]}")"
    fi
    if [[ "${#SYS_SERVICES_STATUS[@]}" -eq 0 ]]; then
        sys_str="none"
    else
        sys_str="$(join_by ", " "${SYS_SERVICES_STATUS[@]}")"
    fi
    if [[ "${#USER_SERVICES_STATUS[@]}" -eq 0 ]]; then
        user_str="none"
    else
        user_str="$(join_by ", " "${USER_SERVICES_STATUS[@]}")"
    fi

    print_banner \
        "$(msg "Aetheris 观澜 · Loran 安装完成" "Aetheris Loran Installation Complete")" \
        "$(msg "重启后将体验与虚拟机一致的开机 -> 自动登录 -> 使用 -> 关机全流程" "Reboot to experience the full boot -> autologin -> use -> shutdown flow")"

    printf '  %-20s %s\n' "$(msg "已装版本:" "Installed:")" "${PKG_VERSION:-unknown}"
    printf '  %-20s %s\n' "$(msg "默认语言:" "Language:")" "${LANG_CONFIG_STATUS}"
    printf '  %-20s %s\n' "$(msg "自动登录 (SDDM):" "SDDM Autologin:")" "${SDDM_STATUS}"
    printf '  %-20s %s\n' "$(msg "静默开/关机:" "Silent Boot:")" "${SILENT_BOOT_STATUS}"
    printf '  %-20s %s\n' "$(msg "字体配置:" "Fontconfig:")" "${FONTCONFIG_STATUS}"
    printf '  %-20s %s\n' "$(msg "关机/重启:" "Power Actions:")" "${POWER_READY_NOTE}"
    printf '  %-20s %s\n' "$(msg "已启用插件:" "Plugins:")" "${plugins_str}"
    printf '  %-20s %s\n' "$(msg "系统服务:" "System Services:")" "${sys_str}"
    printf '  %-20s %s\n' "$(msg "用户服务:" "User Services:")" "${user_str}"
    printf '\n'
    printf '  %s%s%s\n' "${C_DIM}" "$(msg \
        "常用命令: sudo systemctl status aetheris-system-info sddm | dbus-run-session /usr/bin/aetheris-wayland-session" \
        "Useful commands: sudo systemctl status aetheris-system-info sddm | dbus-run-session /usr/bin/aetheris-wayland-session")" "${C_RESET}"
    printf '  %s%s%s\n\n' "${C_DIM}" "$(msg \
        "安全卸载: sudo pacman -R aetheris-loran （切勿使用 pacman -Rsc）" \
        "Uninstall: sudo pacman -R aetheris-loran (avoid pacman -Rsc)")" "${C_RESET}"
}

prompt_post_install_action() {
    if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        log_info "$(msg "非交互模式已完成，未自动重启。请适时执行 sudo reboot。" "Unattended install finished without auto-reboot. Run 'sudo reboot' when ready.")"
        return 0
    fi

    printf '  %s1.%s %s\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
        "$(msg "立即重启系统（推荐，完整体验开机动画与自动登录）" "Reboot now (recommended for full boot animation & autologin)")"
    printf '  %s2.%s %s\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
        "$(msg "立即在当前会话启动 Aetheris Wayland Shell" "Launch Aetheris Wayland Shell now")"
    printf '  %s3.%s %s\n\n' "${C_CYAN}${C_BOLD}" "${C_RESET}" \
        "$(msg "暂不操作，稍后手动重启/启动（默认）" "Exit and reboot/start later (default)")"

    local action=""
    prompt_read "$(msg "请选择 [1-3] (默认 3): " "Select action [1-3] (default 3): ")" action "3"
    case "${action}" in
        1)
            log_info "$(msg "正在重启系统..." "Rebooting system...")"
            ${SUDO} systemctl reboot
            ;;
        2)
            log_info "$(msg "正在启动 Aetheris Wayland 会话..." "Launching Aetheris Wayland session...")"
            if command -v dbus-run-session >/dev/null 2>&1; then
                exec dbus-run-session /usr/bin/aetheris-wayland-session
            else
                exec /usr/bin/aetheris-wayland-session
            fi
            ;;
        *)
            log_info "$(msg "安装已完成。准备好后可执行 sudo reboot 进入 Aetheris。" "Done. Run 'sudo reboot' whenever you are ready to boot into Aetheris.")"
            ;;
    esac
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
main() {
    parse_args "$@"
    init_tty_io
    detect_terminal_and_utf8
    choose_language
    check_os_and_arch
    setup_privileges_and_target_user
    detect_gpu_and_virt
    detect_bootloader_and_dm
    choose_source_and_mode
    choose_optional_components
    show_plan_and_confirm
    install_dependencies
    install_main_package
    configure_all
    print_completion_summary
    prompt_post_install_action
}

main "$@"
