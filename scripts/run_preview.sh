#!/usr/bin/env bash
# ==============================================================================
# Aetheris 观澜 · Loran - 10-Foot UI 原型启动脚本
# ==============================================================================

set -e

# 定位脚本所在目录与项目根目录
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
QML_FILE="${PROJECT_ROOT}/Main.qml"
LOG_FILE="${PROJECT_ROOT}/preview.log"

echo "=================================================="
echo "    Aetheris 观澜 · Loran - 大屏交互原型启动器    "
echo "=================================================="

# 1. 寻找 Qt6 QML 运行工具
QML_BIN=""
if [ -x "/usr/lib/qt6/bin/qml" ]; then
    QML_BIN="/usr/lib/qt6/bin/qml"
elif command -v qml6 >/dev/null 2>&1; then
    QML_BIN="$(command -v qml6)"
elif command -v qml >/dev/null 2>&1; then
    QML_BIN="$(command -v qml)"
fi

if [ -z "$QML_BIN" ]; then
    echo "【错误】未找到 Qt 6 的 QML 运行工具！" >&2
    echo "请确认是否已安装 qt6-declarative-dev-tools。" >&2
    exit 1
fi

echo "-> 使用 QML 引擎: ${QML_BIN}"
echo "-> 加载原型文件: ${QML_FILE}"
echo "-> 实时日志记录: ${LOG_FILE}"
echo "--------------------------------------------------"
echo "【操作指南】"
echo "  - 使用键盘左右箭头键 [←] [→] 切换卡片焦点"
echo "  - 按下 [Enter] 或 [Space] 激活卡片动作"
echo "  - 按下 [Esc] 键直接安全退出"
echo "  - 也可以直接用鼠标点击测试"
echo "=================================================="

# 2. 检查显示服务环境
if [ -z "$DISPLAY" ] && [ -z "$WAYLAND_DISPLAY" ]; then
    echo "【提示】当前终端未检测到图形显示环境变量 (DISPLAY / WAYLAND_DISPLAY)。"
    echo "若在 SSH 或纯控制台运行，请确保在拥有桌面环境的终端窗口（例如 VS Code 集成终端）中启动。"
fi

# 3. 启动并输出日志（同时在屏幕显示和写入日志文件）
"${QML_BIN}" "${QML_FILE}" 2>&1 | tee "${LOG_FILE}"

echo ""
echo "-> 原型已正常退出。最新日志已保存在: ${LOG_FILE}"

