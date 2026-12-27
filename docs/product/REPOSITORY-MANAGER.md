# Aetheris 软件源管理器（Repository Manager）

> 版本：0.9 · 观澜 · Loran  
> 实现位置：`src/system/system_admin_ops.*`、`src/system/system_admin_service.*`、`qml/components/RepositoryManagerPanel.qml`  
> 权限：仅户主可修改；签名验证永远不关闭。

---

## 1. 目标

在电视遥控器上完成 Arch Linux 软件源管理，而不是暴露一个 URL 编辑框：

- 查看真实仓库、镜像、同步时间与数据库锁；
- 真实测速（HTTP 状态 + 实际下载速度 + 镜像数据库时间），不是只 ping；
- 更换/恢复镜像、同步数据库；
- 添加/禁用/删除第三方仓库，显式信任、保持签名验证；
- 所有写操作带备份、格式校验、失败回滚与并发锁。

---

## 2. 数据来源

| 数据 | 来源 |
|---|---|
| 仓库列表 / SigLevel / Include | `SystemAdminOps::parseRepositories('/etc/pacman.conf')` |
| 镜像列表 | `mirrorlist` 的 `Server =` 行；官方仓库的 `Include` 会展开为实际镜像 |
| 当前镜像 | mirrorlist 顺序第一个（active） |
| 数据库 | `/var/lib/pacman/sync/*.db` 数量与最新 mtime |
| 锁 | `/var/lib/pacman/db.lck` |
| 密钥环 | `/etc/pacman.d/gnupg` 是否存在 |
| 配置格式 | `pacman-conf -c <临时配置> -l`（真实 pacman 解析器） |
| 镜像质量 | Shell 内 `QNetworkAccessManager` 下载 `core.db`，记录 HTTP、耗时、字节数、Last-Modified |

不会把 `ping` 延迟当作镜像速度；不会读取或展示伪造的同步时间。

---

## 3. 仓库模型

每个仓库包含：名称、启用/禁用、官方/第三方、SigLevel、Server 数量、Include、原始文本。

- `core`、`extra`、`multilib` 被标记为**受保护仓库**：禁止禁用、禁止删除；否则会直接破坏系统。
- 第三方仓库可禁用（配置块逐行加 `#AETHERIS-OFF# ` 前缀，可无损恢复）与删除。
- 禁用/启用采用可逆前缀，不破坏原始注释与 `Include`。

---

## 4. 镜像管理

- **测速**：并发下载各镜像的 `core.db`，9 秒超时；状态 `ok`（≥80 KB/s）、`slow`（<80 KB/s）、`failed`、`untested`。
- **应用镜像**：daemon 备份 `mirrorlist` → 写入受控 `Server = <url>/$repo/os/$arch` → 立即 `pacman -Sy`；同步失败自动恢复原 mirrorlist。
- **恢复默认**：优先恢复首次操作前保存的 `initial-mirrorlist.conf`；否则恢复最近备份。
- 地址只接受 `http(s)`，拒绝空格、命令替换、非 http(s) scheme、超长 URL。

---

## 5. 第三方仓库

添加必须同时满足：

1. 名称匹配 `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`；
2. URL 合法；
3. 用户显式勾选“信任”（QML 确认层）；
4. `SigLevel` 包含 `Required`，且不含 `Never` / `TrustAll`。

写入前备份 `pacman.conf`，写入后用 `pacman-conf` 校验；失败自动回滚。  
**不会自动导入未知 GPG 密钥**；需要新密钥时，界面明确提示由户主在终端确认指纹后手动导入。

---

## 6. 操作与并发安全

`system.admin.jobStart` 的方法：

| op | 行为 |
|---|---|
| `repo.sync` | `pacman -Sy --noconfirm` |
| `repo.mirror` | 写 mirrorlist + `pacman -Sy`，失败回滚 |
| `repo.add` | 追加仓库块 + 校验 + 备份 |
| `repo.enable/disable` | 可逆前缀切换 + 校验 |
| `repo.remove` | 删除第三方仓库块 + 校验 |
| `repo.restore` | 恢复 pacman.conf 初始/最近备份 |
| `repo.restoreMirror` | 恢复 mirrorlist 初始/最近备份 |

保护：

- 只有 `admin` 角色可执行；daemon 独立校验，不依赖 UI 隐藏。
- `QLockFile('/run/aetheris-system-admin.lock')` 串行化所有系统管理任务。
- 启动 pacman 前检查 `/var/lib/pacman/db.lck`，存在则返回 `pacman_busy`，不删除锁。
- 所有文件写入使用 `QSaveFile` 原子提交。
- 配置校验在 `/etc` 同目录生成临时文件，保证 `Include` 相对路径语义一致，校验后删除。
- 操作前后写审计日志。

---

## 7. UI 与交互

设置 → 系统管理 → 软件源 → “打开”。

- 左侧：仓库（`[core]` 等）+ 镜像主机，显示启用状态、官方/第三方、镜像数量、测速状态/速度。
- 右侧：详情（SigLevel、Server 数、HTTP、速度、Last-Modified、本地同步时间）与操作列表。
- 操作：同步数据库、测试全部镜像、恢复默认镜像、恢复默认软件源、添加第三方仓库；选中第三方仓库后出现启用/禁用/删除；选中镜像后出现“应用镜像”。
- 遥控器：↑↓ 选择、→/A 进入操作、A 执行、← 返回、B 关闭；危险操作二次确认。
- 测试全部镜像时显示“测速中”，完成后更新每行状态。
- 添加仓库复用设置页的文本输入面板（户主输入名称/地址）与信任确认，避免 QML 直接拼命令。

---

## 8. 失败与回滚

| 场景 | 行为 |
|---|---|
| 地址无效 | 服务端拒绝，返回 `invalid_url` |
| 签名级别不安全 | 拒绝，返回 `unsafe_signature` |
| 重复仓库 | 拒绝，返回 `duplicate` |
| pacman 被锁定 | 拒绝，返回 `pacman_busy`，不删锁 |
| 写后配置校验失败 | 恢复最近备份，返回 `invalid_config` |
| 镜像同步失败 | 恢复 mirrorlist 并保留错误日志 |
| householdd 未运行 | Shell 明确报“系统管理服务不可用”，不执行任何本地提权 |

备份位置：`/var/lib/aetheris/system-backups/`，包含 `initial-*`、时间戳 `.bak` 与任务日志。

---

## 9. 验收与证据

- `build/test_system_admin`：配置解析、镜像解析、添加/禁用/启用/删除、核心仓库保护、签名拒绝、未信任拒绝、镜像写入/恢复、`pacman-conf` 校验全部 PASS。
- `tests/test_system_management_panels.py`：面板与输入路由 PASS。
- 运行时探测：`repos=5 mirrors=35`（本机真实 EndeavourOS 配置）。
- 截图：`tests/screenshots/repository_manager_screenshot.png`（1920×1080，真实仓库与镜像）。

**端到端验证**：已在 `Aetheris-BootVM-clean` 中执行真实镜像测速与 `pacman -Sy`（`core downloading… extra downloading…`，本地同步时间更新）。证据：[镜像测速](../qa/aetheris-0.9-vm-demo-evidence/05-repository-mirror-test.png) · [pacman -Sy](../qa/aetheris-0.9-vm-demo-evidence/06-pacman-sync-result.png)。开发主机未修改 `/etc/pacman.conf`。
