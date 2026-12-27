#!/usr/bin/env python3
"""
Aetheris 观澜 · Loran - MVP 1.0 全量自动化集成验收测试总入口 (run_all_tests.py)
"""

import os
import sys
import subprocess
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)

TEST_SUITES = [
    ("verify_resolutions.py", "多分辨率适配与 10-Foot 连续等比缩放规范"),
    ("test_lifecycle.py", "原生应用发现扫描与生命周期进程状态管理"),
    ("test_drawer.py", "全屏应用抽屉网格视图、分类筛选与流转闭环"),
    ("test_navigation.py", "全域空间焦点漫游防死锁与 Gamepad 手柄映射"),
    ("test_settings_and_system.py", "10-Foot 系统设置、全局系统菜单、音量悬浮与电源控制"),
    ("test_home_system_entry.py", "Home Dock 非空/权限可达性/TopBar 设置入口"),
    ("test_system_management_panels.py", "系统管理中心面板打开/关闭与输入路由"),
    ("test_system_service", "真实操作系统服务接入 (PipeWire wpctl / NetworkManager / logind DBus)"),
    ("test_gamepad.py", "真实 Gamepad 与 udev 席位安全权限规则核验"),
    ("test_cpack_deb.py", "CPack 与 DEB 安装包部署及隔离环境全自包含验证（Debian/Ubuntu）"),
    ("test_arch_package.py", "Arch 原生 PKGBUILD 与 pacman 包完整性验证（Arch）"),
    ("test_wayland_session.py", "P0-L Wayland 会话/打包静态契约（无 X11 回退）"),
    ("test_phase0_lifecycle.py", "Phase 0 退出生命周期：播放中退出 / 切页退出 / 无残留进程"),
    ("test_phase1_no_fake_defaults.py", "Phase 1 假功能回归守卫：默认假片单 / 假评分 / 假天气 / 假网络值"),
    ("test_phase1_notifications.py", "Phase 1 全局通知队列 / 级别 / FIFO 与统一功能状态模型"),
    ("test_weather_unconfigured.py", "Phase 1 天气未配置守卫：空坐标不得伪造 (0,0) 天气"),
    ("test_phase1_media_library.py", "Phase 1 媒体库真实性：真实扫描 + NFO 元数据 + 空状态"),
    ("test_phase1_system_services.py", "Phase 1 系统服务真实性：音频/网络/显示/APT 更新/诊断"),
    ("test_package_manager", "Phase 2 包管理器适配层：pacman/apt/dnf/zypper 探测与命令构造"),
    ("test_system_admin", "驱动管理器/软件源管理器：硬件检测、配置校验、备份回滚"),
    ("test_phase2_single_instance.py", "Phase 2 单实例锁与第二实例激活转发"),
    ("test_phase2_media_stress.py", "Phase 2 媒体扫描压力与 GUI 心跳响应"),
    ("test_phase2_browser_freeze.py", "Phase 2 WebEngine 后台标签真实 Frozen/Active"),
    ("test_phase2_perf_baseline.py", "Phase 2 性能基线：RSS/CPU/线程/FD/冷启动阈值"),
    ("test_phase2_page_cycle.py", "Phase 2 连续页面切换 120 次稳态内存/线程/FD 增长"),

    ("test_system_apps_interface.py", "系统软件统一接口 (影视、本地音乐、文件管理与 ShellInterface)"),
    ("test_media_player_and_shell_preview.py", "媒体库播放器、TMDB刮削、分集切片与 Shell 联动预览全功能"),
    ("test_focus_recovery.py", "外部应用返回后焦点精准恢复与手柄防死锁专项"),
    ("test_focus_manager.py", "统一 FocusManager 状态机、历史恢复、弹窗陷阱与动态视图专项"),
    ("test_ten_foot_remote.py", "10-foot 遥控器全页面操作、弹窗焦点接管与覆盖层返回专项"),
    ("test_power_menu.py", "全局系统菜单/电源入口、二次确认、执行去抖与能力位呈现专项"),
    ("test_controller_action_bar.py", "底部控制器提示栏：手柄/遥控器/键鼠切换与页面操作联动专项"),
    ("test_webdav_entry.py", "文件应用 WebDAV 网络位置入口、面板焦点与关闭恢复专项"),
    ("test_file_focus.py", "文件应用安全弹出确认、空目录与切页焦点钳制专项"),
    ("test_web_navigation_engine", "WebView 空间焦点 / 输入映射 / 滚动策略 / 返回优先级核心算法"),
    ("test_web_runtime.py", "WebView 运行时集成：真实 WebEngine、遥控器导航、输入法与返回链"),
    ("test_browser_core", "Aetheris Browser 数据层：用户隔离 / 历史 / 收藏 / 最近关闭 / 标签模型"),
    ("test_media_orchestrator", "系统媒体调度中心：Provider 注册 / 音频焦点互斥 / 抢占记录 / 混音策略 / 退出清理"),
    ("test_media_orchestrator_app.py", "系统媒体调度中心实机接线：QML 注入、三类 Provider 注册与退出清理"),
    ("test_browser.py", "Aetheris Browser 系统浏览器：真实 Chromium、标签页、下载、隐私、会话与手柄"),
    ("test_browser_stability.py", "Aetheris Browser 导航与 WebView 生命周期：复用 / 历史 / 加载中返回 / 长时间稳定性")
]

def main():
    print("=" * 80)
    print("           Aetheris 观澜 · Loran 全量自动化集成验收测试套件            ")
    print("=" * 80)

    total_start = time.time()
    results = []

    for item, description in TEST_SUITES:
        print(f"\n▶ 正在执行测试套件: {item} ({description})...")
        t0 = time.time()

        if item.endswith(".py"):
            target_path = os.path.join(SCRIPT_DIR, item)
            cmd = [sys.executable, target_path]
        elif item.endswith(".js"):
            target_path = os.path.join(SCRIPT_DIR, item)
            cmd = ["node", target_path]
        else:
            target_path = os.path.join(PROJECT_ROOT, "build", item)
            if not os.path.exists(target_path):
                print(f"  -> 【错误】未找到可执行二进制产物: {target_path}，请先执行构建！")
                results.append((item, description, False, 0.0))
                continue
            cmd = [target_path]

        # Qt 6.12 在管道/日志重定向下会丢弃 QML console 输出；所有套件统一
        # 强制保留，否则依赖日志断言的测试会误报失败。
        env = os.environ.copy()
        env.setdefault("QT_ASSUME_STDERR_HAS_CONSOLE", "1")
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, env=env)
        elapsed = time.time() - t0
        passed = (res.returncode == 0)

        # 打印关键输出行
        out_lines = (res.stdout + res.stderr).splitlines()
        for l in out_lines[-8:]:
            print("  " + l)

        status_str = "【通过 PASS】" if passed else "【失败 FAIL】"
        print(f"  -> 套件结果: {status_str} 耗时: {elapsed:.2f}s")
        results.append((item, description, passed, elapsed))

    total_elapsed = time.time() - total_start
    print("\n" + "=" * 80)
    print("                        全量集成验收测试终报                          ")
    print("=" * 80)

    all_passed = True
    for item, description, passed, elapsed in results:
        status_str = "【通过 PASS】" if passed else "【失败 FAIL】"
        if not passed:
            all_passed = False
        print(f"{status_str} | 耗时 {elapsed:5.2f}s | {item:28} | {description}")

    print("=" * 80)
    print(f"总耗时: {total_elapsed:.2f}s")
    if all_passed:
        print("🎉 最终验收结论: 全部测试套件通过! Aetheris Loran 真实系统服务全链路闭环达成!\n")
        return 0
    else:
        print("❌ 最终验收结论: 存在未通过的测试项，请检查日志排查问题。\n")
        return 1

if __name__ == "__main__":
    sys.exit(main())

