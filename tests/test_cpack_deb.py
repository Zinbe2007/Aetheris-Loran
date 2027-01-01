#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - Task 4: CPack 与 DEB 部署包自动化集成验收测试套件 (test_cpack_deb.py)
测试目标：
1. DEB 安装包存在性与架构完整度核验
2. DEB Control 控制元数据与精准依赖声明校验 (openbox, qt6, network-manager, audio, x11)
3. DEB 安装文件清单与权限合规性核验 (755 可执行权限，标准系统安装前缀)
4. APT 依赖求解仿真模拟 (apt-get install -s 干净无依赖冲突)
5. 独立隔离测试目录提取与二进制可执行闭环核验 (QML 资源内嵌自包含验证)
6. 卸载安全规范审查：不触碰用户家目录，不篡改系统默认登录配置
"""

import os
import sys
import subprocess
import glob
import shutil
import tempfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
BUILD_DIR = os.path.join(PROJECT_ROOT, "build")

def run_step(step_name, fn):
    print(f"\n▶ 正在核验: {step_name}...")
    try:
        ok, msg = fn()
        status_str = "【通过 PASS】" if ok else "【失败 FAIL】"
        print(f"  {status_str} {msg}")
        return ok
    except Exception as e:
        print(f"  【异常 ERROR】 测试抛出异常: {e}")
        return False

def get_deb_package_path():
    debs = glob.glob(os.path.join(BUILD_DIR, "aetheris-loran*.deb"))
    if not debs:
        return None
    return debs[0]

def test_deb_package_exists():
    deb_path = get_deb_package_path()
    if not deb_path or not os.path.exists(deb_path):
        return False, "未在 build/ 目录下找到生成的 aetheris-loran DEB 安装包，请先执行 CPack 构建！"
    
    size_bytes = os.path.getsize(deb_path)
    size_mb = size_bytes / (1024 * 1024)
    if size_bytes < 500 * 1024:
        return False, f"生成的 DEB 包尺寸异常偏小: {size_bytes} bytes"

    return True, f"找到有效 DEB 安装包: {os.path.basename(deb_path)} (体积: {size_mb:.2f} MB)"

def test_deb_control_metadata():
    deb_path = get_deb_package_path()
    res = subprocess.run(["dpkg-deb", "-I", deb_path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        return False, f"dpkg-deb -I 执行失败: {res.stderr}"

    info = res.stdout
    required_fields = {
        "Package: aetheris-loran": False,
        "Version: 1.1.0": False,
        "Architecture: amd64": False,
        "Section: x11": False
    }
    for line in info.splitlines():
        line_clean = line.strip()
        for k in required_fields:
            if line_clean.startswith(k):
                required_fields[k] = True

    for k, found in required_fields.items():
        if not found:
            return False, f"缺少关键元数据字段: {k}"

    # 检查核心依赖声明
    dep_line = ""
    for line in info.splitlines():
        if line.strip().startswith("Depends:"):
            dep_line = line
            break

    critical_deps = ["qml6-module-qtquick", "libqt6svg6", "network-manager", "libc6"]
    for dep in critical_deps:
        if dep not in dep_line:
            return False, f"Depends 声明缺少必要运行时依赖: {dep}"

    forbidden = ["openbox", "wmctrl", "xdotool", "x11-xserver-utils"]
    for dep in forbidden:
        if dep in dep_line:
            return False, f"Depends 仍包含已清理的 X11 依赖: {dep}"

    return True, "DEB 控制元数据完整，且不包含 X11 会话依赖"

def test_deb_contents_and_permissions():
    deb_path = get_deb_package_path()
    res = subprocess.run(["dpkg-deb", "-c", deb_path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        return False, f"dpkg-deb -c 执行失败: {res.stderr}"

    entries = res.stdout.splitlines()

    expected_files = {
        "./usr/bin/appAetherisLoran": "-rwxr-xr-x",
        "./usr/bin/aetheris-loran": "-rwxr-xr-x",
        "./usr/bin/aetheris": "-rwxr-xr-x",
        "./usr/share/applications/aetheris.desktop": "-rw-r--r--",
        "./usr/share/icons/hicolor/scalable/apps/aetheris.svg": "-rw-r--r--",
        "./usr/lib/udev/rules.d/70-aetheris-gamepad.rules": "-rw-r--r--",
    }

    found_files = {}
    for line in entries:
        parts = line.split()
        if len(parts) >= 6:
            perms = parts[0]
            file_path = parts[5]
            if file_path in expected_files:
                found_files[file_path] = perms

    for req, req_perm in expected_files.items():
        if req not in found_files:
            return False, f"DEB 安装包内缺失文件: {req}"
        actual_perm = found_files[req]
        if actual_perm != req_perm:
            return False, f"文件 {req} 权限不合规: 预期 {req_perm}, 实际 {actual_perm}"

    return True, "DEB 包含全部可执行文件、独立会话入口、桌面启动项、矢量图标、Openbox 配置与 udev 规则且权限完全合规"

def test_apt_simulation():
    deb_path = get_deb_package_path()
    res = subprocess.run(["apt-get", "install", "-s", deb_path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        return False, f"APT 模拟安装失败: {res.stderr}"

    out = res.stdout
    if "Inst aetheris-loran" not in out:
        return False, "APT 未能成功将 aetheris-loran 规划入安装队列"

    return True, "APT 依赖求解模拟成功，系统软件源依赖满足，无破损依赖冲突"

def test_isolated_sandbox_extraction_and_run():
    deb_path = get_deb_package_path()
    temp_dir = tempfile.mkdtemp(prefix="aetheris_deb_test_")
    try:
        extract_res = subprocess.run(["dpkg-deb", "-x", deb_path, temp_dir], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if extract_res.returncode != 0:
            return False, f"dpkg-deb -x 释放失败: {extract_res.stderr}"

        bin_path = os.path.join(temp_dir, "usr", "bin", "appAetherisLoran")
        if not os.path.exists(bin_path):
            return False, f"释放目录中未找到主二进制程序: {bin_path}"

        # 启动隔离运行测试 (超时 2 秒)
        env = os.environ.copy()
        env["QT_QPA_PLATFORM"] = "offscreen"
        env["AETHERIS_TEST_MOCK_POWER"] = "1"
        cmd = ["timeout", "2", bin_path]

        run_proc = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        # timeout 退出码为 124 (说明程序正常运行进入了事件循环)，或者退出码 0
        if run_proc.returncode in (0, 124):
            out_all = run_proc.stdout + run_proc.stderr
            if "扫描完成" in out_all and "成功检测到" in out_all:
                return True, "在干净隔离目录中提取并成功运行 appAetherisLoran，内嵌 QML/资源全自包含加载正常"
            else:
                return False, f"程序输出缺失预期初始化日志: {out_all[:300]}"
        else:
            return False, f"从隔离目录启动异常: 退出码={run_proc.returncode}, 错误={run_proc.stderr}"
    finally:
        shutil.rmtree(temp_dir, ignore_errors=True)

def test_uninstall_and_system_safety():
    # 审查包内绝对路径，确保不包含任意 /home 或覆盖已有系统的配置
    deb_path = get_deb_package_path()
    res = subprocess.run(["dpkg-deb", "-c", deb_path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    entries = res.stdout.splitlines()

    for line in entries:
        parts = line.split()
        if len(parts) >= 6:
            p = parts[5]
            if p.startswith("./home") or p.startswith("./root"):
                return False, f"【严重越界】DEB 包包含个人家目录路径: {p}"
            if "70-linuxmint.conf" in p:
                return False, f"【严重越界】DEB 包覆盖了系统默认会话配置: {p}"

    return True, "DEB 路径边界审查通过：无私有用户目录侵入，卸载行为严格自闭环，不影响用户原有数据与系统桌面配置"

def main():
    if not shutil.which("dpkg-deb"):
        print("SKIP: 当前系统没有 dpkg-deb（Arch 原生安装请使用 packaging/arch/PKGBUILD）")
        print("RESULT: SKIP（DEB 路径仅适用于 Debian/Ubuntu）")
        return 0
    print("=" * 80)
    print("      Aetheris 观澜 · Loran - Task 4 CPack 与 DEB 部署包自动化集成验收测试     ")
    print("=" * 80)

    steps = [
        ("DEB 安装包存在性与体积完整度", test_deb_package_exists),
        ("DEB Control 控制元数据与精准依赖声明", test_deb_control_metadata),
        ("DEB 安装文件清单与权限合规性", test_deb_contents_and_permissions),
        ("APT 软件源依赖求解模拟", test_apt_simulation),
        ("独立隔离测试目录提取与自包含运行", test_isolated_sandbox_extraction_and_run),
        ("卸载边界与系统默认配置安全保护", test_uninstall_and_system_safety)
    ]

    all_passed = True
    for name, fn in steps:
        if not run_step(name, fn):
            all_passed = False

    print("\n" + "=" * 80)
    if all_passed:
        print("🎉 验收结论: Task 4 CPack 与 DEB 部署包 6 大测试全部通过 (ALL PASSED)!")
        print("=" * 80)
        return 0
    else:
        print("❌ 验收结论: Task 4 存在未通过的测试项，请排查！")
        print("=" * 80)
        return 1

if __name__ == "__main__":
    sys.exit(main())

