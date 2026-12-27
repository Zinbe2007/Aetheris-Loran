# Aetheris Wayland 会话

本目录是 Aetheris 的 Wayland 会话入口，已由 CMake/PKGBUILD 安装为正式
`wayland-sessions` 登录项。旧 `../aetheris-session`（X11 + Openbox）仅保留作历史/
诊断参考，不安装、不作为产品入口。

- `aetheris-wayland-session`：会话脚本，启动 labwc + Aetheris Shell。
- `labwc/rc.xml`：Aetheris 专用 labwc 配置（Shell 无装饰/全屏、单工作区、无 Xwayland persistence）。
- `aetheris.desktop`：安装到 `/usr/share/wayland-sessions/` 的登录项。

## 运行

```bash
# 独立 Wayland（登录管理器 / 裸机 TTY；需要 /dev/dri）
./session/wayland/aetheris-wayland-session

# 在现有 Wayland 桌面中嵌套验证；必须使用独立的 runtime dir，
# 避免覆盖父合成器的 wayland-0。
AETHERIS_WAYLAND_RUNTIME_DIR="$PWD/.spike/run-session" \
  ./session/wayland/aetheris-wayland-session --windowed
```

## Renderer 策略（D-02）

默认：`renderer=auto`、`fallback=off`。

| 接口 | 值 | 优先级 |
|---|---|---|
| `AETHERIS_WLR_RENDERER` | `auto` / `gles2` / `pixman` / `vulkan` | 最高 |
| `WLR_RENDERER` | 同上 | 次高（兼容，记录 deprecated） |
| 用户配置 `renderer=` | 同上 | 中 |
| 系统配置 `renderer=` | 同上 | 低 |
| 未设置 | `auto` | 默认 |

- `auto` 与未设置等价：不设置 `WLR_RENDERER`，由 wlroots 自行选择；nested 与
  standalone 语义一致，不再使用旧的 `/dev/dri/renderD128` 启发式。
- `gles2` / `pixman` / `vulkan` 是显式选择；显式 pixman 失败不会尝试其它 renderer。
- `vulkan` 为实验性支持；不要求 VMSVGA 成功。

### opt-in fallback（B）

```bash
AETHERIS_WLR_RENDERER=auto \
AETHERIS_WLR_RENDERER_FALLBACK=pixman \
  aetheris-wayland-session
```

- 只有 `fallback=pixman` 时，硬件 renderer 启动失败才允许重试一次 pixman。
- 默认 `off`，不静默切换，不无限重试。
- 日志会记录原始请求、失败摘要、最终 renderer，并明确 `software=true`。
- 显式 `pixman` 失败不会重试。

### 配置文件

```text
/etc/aetheris/wayland-session.conf          # 系统
~/.config/aetheris/wayland-session.conf     # 用户（XDG_CONFIG_HOME 优先）
```

```ini
renderer=auto
renderer_fallback=off
```

- 环境变量优先级最高；desktop 文件不硬编码 renderer。
- 配置错误、未知键、重复键、非法值或不安全权限均在启动 labwc 前 exit 2。
- 系统配置必须 root 拥有且不可被 group/world 写入；用户配置必须归当前用户所有。
- 不复用 shell：仅严格 `key=value`，不支持 include/变量展开/命令替换。

### 日志标记

```text
[Aetheris Wayland] mode=nested|standalone
[Aetheris Wayland] renderer_request=... source=...
[Aetheris Wayland] renderer_fallback=... source=...
[Aetheris Wayland] labwc_attempt=1 result=started|failed
[Aetheris Wayland] labwc_attempt=2 result=started|failed
[Aetheris Wayland] renderer_effective=... software=... fallback=...
```

## 契约

- `QT_QPA_PLATFORM=wayland`，不自动回退 `xcb`。
- `DISPLAY`、`XAUTHORITY`、`XMODIFIERS`、`FCITX_X11_USE_CLIENT_SIDE_UI` 在会话内被清除。
- 不主动启动 Xwayland；不启动 Openbox/Xorg；不允许 `WLR_BACKENDS=x11`。
- Fcitx5 绑定当前 Wayland 会话；失败路径有界清理。
- 启动前清理本会话 stale `wayland-0`/`.lock`；**绝不删除嵌套父合成器的 socket**。
- 嵌套模式必须使用独立的 `AETHERIS_WAYLAND_RUNTIME_DIR`；否则明确报错退出。

## 已知边界

- `pixman` 是 labwc/wlroots 的软件合成；Qt Quick/WebEngine 仍有自己的 EGL/llvmpipe
  路径。验收必须同时检查真实 Shell 页面，不能只看 socket。
- 物理 GPU/EGL/4K、Vulkan 成功、运行期 labwc 崩溃恢复不在 D-02 范围。
- 无 `/dev/dri` 时 standalone 无法创建 DRM 输出；应使用嵌套/headless 测试或明确报错。
- labwc 没有 Openbox 的 `layer=below`；Shell 的“底层”依赖客户端全屏 + 焦点顺序。
- 无 DBus/IPC：外部窗口枚举/激活需 `wlr-foreign-toplevel-management`/`xdg-activation`。
