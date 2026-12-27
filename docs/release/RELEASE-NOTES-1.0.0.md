# Aetheris 观澜 · Loran 1.0.0 发行说明

本版本为 `1.0.0` 正式本地发行版，已完成纯自动化全套门禁与 Arch Linux UEFI 虚拟机（`llvmpipe` 软件渲染）实机级回归、`/dev/uinput` 严苛输入验证、性能漂移与高频浸泡测试，以及 `0.10.0-1 -> 1.0.0-1` 原地升级与干净安装冷启动演练。

## 支持平台

- 支持架构：`x86_64`（Arch Linux，Wayland 会话，合成器 `labwc`）。

## 默认交付范围

- 核心 Shell：`appAetherisLoran`（Wayland 原生，不含 XWayland 会话依赖）
- 纯 Rust 服务与工具：
  - `aetheris-system-info`（只读系统信息 D-Bus 服务）
  - `aetheris-plugin-host`（用户态插件宿主与 `io.aetheris.Plugins1` 接口）
  - `aetheris-music-service`（本地音乐索引与元数据服务，支持崩溃自愈）
  - `aetheris-platform-probe`（纯 Rust 电源待机门禁、显示、渲染器、媒体预检与目录权限探测工具）
  - `aetheris-input-daemon`（纯 Rust evdev 热插拔、设备分类、摇杆死区与连发、按键单源去重及串行原子静音/音量控制队列）
- 内置字体：`MiSans`（Regular / Medium / Demibold / Bold），免费商用非开源字体，完整条款随包安装于 `/usr/share/licenses/aetheris-loran/MiSans-License.txt`，并可在设置页“字体授权”中单独浏览。

## 默认不包含的可选插件与功能

以下组件默认不预装、零默认启用：

- 家庭多用户扩展插件
- 在线音乐插件（默认仅保留本地音乐播放）
- WebDAV 扩展能力（默认不预置连接）
- 开发期示例 mock 插件

## 1.0.0 重点改进

- 纯 Rust 输入与静音队列（`aetheris-input-daemon`）：将 evdev 设备监听、分类、左摇杆死区、按键边沿去重与音频静音/音量串行队列迁入纯 Rust（零 Qt/QML 依赖），根治 `KEY_MUTE` 双路径竞态与偶发漏触，Xbox 手柄销毁重建可快速重连恢复。
- 统一焦点治理：清零 6 个插件弹窗与 `MusicPage.qml` 的全部 `FocusManager` 静态违规，补齐 `MusicPage.qml` 的焦点上下文捕获与恢复契约。
- 双主题对比度与排版：修复 QML `onFocusInk` 信号处理器命名冲突，改用 `focusInkText` / `focusInkTextMuted`，确保深色与暖米白浅色模式下全部高亮按钮文字清晰可读；顶栏时钟右对齐与分辨率实时同步。
- 生命周期与内存优化：主要页面改为按需 `Loader` 懒加载，全屏 `Canvas` 氛围光改为纯 QML 渐变，封面补齐 `sourceSize` 与异步加载。

## 升级与回滚

```bash
# 从 0.10.0-1 原地升级（保留用户配置、音乐目录与插件状态）
sudo pacman -U aetheris-loran-1.0.0-1-x86_64.pkg.tar.zst

# 回滚至 0.10.0-1
sudo pacman -U aetheris-loran-0.10.0-1-x86_64.pkg.tar.zst
```

卸载请使用 `sudo pacman -R aetheris-loran`，避免使用 `pacman -Rsc` 误删共享依赖。

## 已知限制与待实机反馈项（未经物理真机验证）

当前无多余物理测试机，以下项目严格标注为“未经物理真机验证”，将在后续真机环境或用户反馈中持续跟踪：

- `llvmpipe` 以外的物理 GPU（Intel / AMD / NVIDIA）硬件视频解码（VA-API / VDPAU / NVDEC）表现与功耗。
- HDMI-CEC 联动与电源/音量协同控制。
- 物理机 S3 / `s2idle` 休眠挂起与唤醒稳定性（虚拟机下已通过 `aetheris-platform-probe` 主动拦截 `s2idle`）。
- 真实无线网卡（Wi-Fi）扫描、漫游与连接表现（当前已从代码核实扫描为纯异步 `nmcli`，不阻塞输入线程）。
- 实体红外遥控器、蓝牙手柄手感及多品牌大屏显示器的过扫描与色彩表现。
- 补充说明：默认不预装家庭多用户、在线音乐与 WebDAV 插件，需按需另行安装启用。
- MiSans 为小米专有授权字体，可撤销且禁止单独提取或二次改编；设置页已内置完整授权说明。
