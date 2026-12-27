# Aetheris 观澜 · Loran — 架构决策与环境基线报告 (ADR-001)

## 1. 宿主环境基线核验结果

根据 2026-10-17 实机环境核验，当前宿主系统配置如下：

| 项目 | 核验结果 | 备注 |
| :--- | :--- | :--- |
| **操作系统** | Linux Mint 22.3 (Zena) | 基于 Ubuntu 24.04 LTS (Noble Numbat) |
| **Linux 内核** | 7.0.0-34-generic x86_64 | PREEMPT_DYNAMIC |
| **显示协议** | X11 (DISPLAY=:0, session-type=x11) | 当前会话管理器为 LightDM (VT7/seat0) |
| **当前桌面** | Cinnamon 6.6.9 (X-Cinnamon) | 默认登录会话配置于 `/etc/lightdm/lightdm.conf.d/70-linuxmint.conf` |
| **Qt 框架** | Qt 6.4.2 (`/usr/lib/x86_64-linux-gnu`) | `qt6-base-dev`, `qt6-declarative-dev`, `Qt6::DBus` |
| **音频服务器** | PipeWire 1.0.5 (带有 `pipewire-pulse` 兼容层) | 支持 `wpctl` (WirePlumber) 及 `pactl` (PulseAudio CLI) |
| **网络管理** | NetworkManager 1.46.0 | 系统 DBus 接口 `org.freedesktop.NetworkManager` 及 `nmcli` |
| **电源与会话** | systemd-logind | 系统 DBus 接口 `org.freedesktop.login1` |
| **窗口管理工具** | `wmctrl`, `xprop`, `xwininfo`, `xrandr`, `xset` | 均已安装就绪 |
| **代码基线提交** | Git `main` 分支根提交 `a180385` | 安全快照分支 `backup/mvp-1.0-baseline`，标签 `v1.0.0-mvp` |

---

## 2. 架构决策 1：显示会话方案 (Task 2 前置决策)

### 决策背景
Aetheris 目标是从宿主桌面的一个窗口 Shell，演进为能够在系统登录界面独立选中的 10-foot 大屏家庭终端独立会话。
需评估：**X11 + Openbox** vs **Wayland 合成器 (wlroots/Weston/KWin-wayland)**。

### 评估与论证
1. **宿主现状**：当前系统为纯正 X11 + LightDM 环境，显卡驱动与 X11 链路成熟完备，Openbox、wmctrl、xprop 等 X11 窗口管理生态完备。
2. **Wayland 风险**：宿主环境目前未默认安装 Wayland 合成器，盲目引入 Wayland 合成器或 wlroots 会导致大量外部 X11 传统游戏与桌面程序（XWayland）兼容性、层级控制与全屏抓取复杂化，增加不可控崩溃点。
3. **架构决定**：**第一版独立会话全面采用 X11 + Openbox 架构**。
   - **会话入口**：安装 `/usr/bin/aetheris-session` 启动脚本及 `/usr/share/xsessions/aetheris.desktop` 会话描述文件。
   - **窗口管理策略**：Openbox 后台运行无边框模式，配置 `rc.xml` 确保 Aetheris 主窗口全屏固定底层（Layer: desktop 或 below），外部启动应用自动获得前台焦点（Layer: normal/above）；外部应用退出后，窗口焦点无缝归还 Aetheris。
   - **安全与可恢复性**：在 `aetheris-session` 中设置看门狗与异常捕获循环。若 Shell 意外崩溃，记录日志并提供安全退出回到 LightDM 登录界面的机制，严禁死锁或黑屏。
   - **非破坏性原则**：绝不修改 `/etc/lightdm/` 中的默认会话配置，保留当前 Cinnamon 为系统默认登录桌面。Aetheris 仅作为可选独立会话提供。

---

## 3. 架构决策 2：系统服务接入层设计 (Task 1 架构)

### 3.1 核心设计原则
1. **真实状态驱动 (Ground Truth)**：UI 上显示的音量百分比、静音状态、网络连接名、IP 地址，必须由后台真实服务查询回传驱动，严禁通过 UI 局部变量自欺欺人。
2. **异步非阻塞 (Async Non-blocking)**：所有系统调用（DBus、QProcess）必须采用异步槽或异步 Pending Call，严禁在 UI 线程执行阻塞等待（`waitForFinished`）。
3. **降级与容错**：
   - 音频：优先使用 WirePlumber `wpctl` 原生 PipeWire 接口，若失败自动降级为 `pactl`。
   - 电源：通过 systemd-logind DBus (`org.freedesktop.login1`) 异步请求；严格设置测试桩模式（Test Mock Mode），自动化测试下禁止触发真实关机/重启。
   - 网络：通过 `Qt6::DBus` 监听 `org.freedesktop.NetworkManager` 属性变动，辅以 `nmcli` 获取完整连接详情与 IP。

### 3.2 类结构设计
新增 C++ 类 `SystemService` (`src/system_service.h`, `src/system_service.cpp`)：
- **属性**：
  - `volume` (int, 0-100)
  - `isMuted` (bool)
  - `networkConnected` (bool)
  - `networkType` (QString: "wifi", "ethernet", "none")
  - `networkName` (QString: SSID 或有线网卡名)
  - `ipAddress` (QString)
  - `canPowerOff` (bool)
  - `canReboot` (bool)
  - `canSuspend` (bool)
- **方法 (Q_INVOKABLE)**：
  - `adjustVolume(int delta)` / `setVolume(int level)` / `toggleMute()`
  - `refreshAllStatus()`
  - `requestPowerOff()`
  - `requestReboot()`
  - `requestSuspend()`
  - `setTestMockMode(bool enabled)` (专供自动化测试，防误触发关机)
- **信号**：
  - `volumeChanged(int volume, bool isMuted)`
  - `networkStatusChanged(bool connected, const QString &type, const QString &name, const QString &ip)`
  - `powerActionConfirmed(const QString &action)`
  - `serviceError(const QString &service, const QString &errorMsg)`

