#!/usr/bin/env bash
# =============================================================================
# Aetheris 观澜 · Loran - Fcitx 5 大屏输入引擎安装配置脚本
# =============================================================================
# 用途：
#   1. 安装 Fcitx 5、中文拼音引擎与 Qt/GTK 前端；
#   2. 为当前用户写入 Fcitx 5 拼音 profile（已存在则不覆盖）；
#   3. 写入 Aetheris 会话所需的输入法环境变量与桌面自启动项；
#   4. 打印验证命令。
#
# 注意：
#   Ubuntu 的 fcitx5 与 fcitx(4) 包存在 Conflicts 关系。执行本脚本会替换系统
#   当前 Fcitx 4 输入法。请确认后再继续，并在安装后注销/重新登录。
# =============================================================================

set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    TARGET_USER="${SUDO_USER:-root}"
else
    TARGET_USER="$(id -un)"
fi

TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6 || true)"
if [ -z "$TARGET_HOME" ] || [ ! -d "$TARGET_HOME" ]; then
    echo "【错误】无法确定用户 $TARGET_USER 的家目录。" >&2
    exit 1
fi

echo "======================================================================"
echo " Aetheris Input · Fcitx 5 安装与配置"
echo " 目标用户: $TARGET_USER"
echo " 家目录:   $TARGET_HOME"
echo "======================================================================"
echo "即将安装/更新：fcitx5, fcitx5-chinese-addons, fcitx5-frontend-qt6,"
echo "                fcitx5-frontend-gtk3, fcitx5-config-qt"
echo "注意：这会替换系统现有的 Fcitx 4；安装后需要注销并重新登录。"
read -r -p "继续？输入 yes 执行: " CONFIRM
if [ "$CONFIRM" != "yes" ]; then
    echo "已取消。"
    exit 0
fi

if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
fi

$SUDO apt-get update
$SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y \
    fcitx5 fcitx5-chinese-addons fcitx5-frontend-qt6 \
    fcitx5-frontend-gtk3 fcitx5-config-qt

# -----------------------------------------------------------------------------
# 1. Fcitx 5 拼音 profile（不覆盖用户已有配置）
# -----------------------------------------------------------------------------
FCITX_CONFIG_DIR="$TARGET_HOME/.config/fcitx5"
mkdir -p "$FCITX_CONFIG_DIR"
if [ ! -f "$FCITX_CONFIG_DIR/profile" ]; then
    cat > "$FCITX_CONFIG_DIR/profile" <<'EOF'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=pinyin
Layout=

[GroupOrder]
0=Default
EOF
    chown -R "$TARGET_USER":"$TARGET_USER" "$FCITX_CONFIG_DIR"
    echo "已写入 $FCITX_CONFIG_DIR/profile"
else
    echo "保留现有 Fcitx 5 profile: $FCITX_CONFIG_DIR/profile"
fi

# -----------------------------------------------------------------------------
# 2. Aetheris 输入法环境变量（systemd 用户会话 / 图形登录均生效）
# -----------------------------------------------------------------------------
ENV_DIR="$TARGET_HOME/.config/environment.d"
mkdir -p "$ENV_DIR"
cat > "$ENV_DIR/aetheris-input.conf" <<'EOF'
# Aetheris 大屏输入法会话契约
QT_IM_MODULE=fcitx5
GTK_IM_MODULE=fcitx5
XMODIFIERS=@im=fcitx
SDL_IM_MODULE=fcitx
FCITX_X11_USE_CLIENT_SIDE_UI=1
EOF
chown -R "$TARGET_USER":"$TARGET_USER" "$ENV_DIR"

# -----------------------------------------------------------------------------
# 3. 桌面模式自启动（Aetheris 独立会话脚本也会自行拉起 Fcitx 5）
# -----------------------------------------------------------------------------
AUTOSTART_DIR="$TARGET_HOME/.config/autostart"
mkdir -p "$AUTOSTART_DIR"
cat > "$AUTOSTART_DIR/fcitx5.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Fcitx 5
Comment=Aetheris 大屏输入法引擎
Exec=env FCITX_X11_USE_CLIENT_SIDE_UI=1 fcitx5 -d
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
chown -R "$TARGET_USER":"$TARGET_USER" "$AUTOSTART_DIR"

echo "======================================================================"
echo "安装完成。请注销并重新登录，然后执行以下验证："
echo "  fcitx5-diagnose | head -60"
echo "  fcitx5-remote -o          # 输出 2 表示中文输入已激活"
echo "  qdbus org.fcitx.Fcitx5 /controller org.fcitx.Fcitx.Controller1.CurrentInputMethod"
echo ""
echo "Aetheris 独立会话已内置："
echo "  export FCITX_X11_USE_CLIENT_SIDE_UI=1"
echo "  fcitx5 -D &"
echo "如果 Fcitx 5 在 Aetheris 启动前已运行，请确认其环境包含"
echo "FCITX_X11_USE_CLIENT_SIDE_UI=1，否则输入面板只能收到组合文本、收不到候选词。"
echo "======================================================================"