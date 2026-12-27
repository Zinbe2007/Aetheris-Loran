# Aetheris 驱动管理器（Driver Manager）

> 版本：0.9 · 观澜 · Loran  
> 实现位置：`src/system/` + `src/household/` + `qml/components/DriverManagerPanel.qml`  
> 权限：仅户主（`admin`）可执行写操作；Shell 不具备 root 权限。

---

## 1. 目标与边界

驱动管理器不是“硬件信息展示页”。它要回答三个问题：

1. 这台机器上到底有什么硬件，当前由哪个内核驱动接管；
2. 当前驱动是否真的加载、版本是什么、是否退化为软件渲染；
3. 对缺失/异常的设备，能安全地安装哪个受控软件包，失败后如何恢复。

不在本模块范围内：自动编译第三方驱动、自动修改内核启动参数、自动导入未知签名密钥、静默安装任意软件包。

---

## 2. 架构

```
DriverManagerPanel.qml (遥控器 UI)
        │ 只读属性 / Q_INVOKABLE
        ▼
SystemAdminService (Shell, 普通用户)
        │  1) 只读采集 HardwareInventory
        │  2) 写操作转交 Unix socket
        ▼
aetheris-householdd (root)
        │  重新检测硬件 + 白名单 + 备份 + 锁
        ▼
SystemAdminJobs ──► pacman / modprobe / mkinitcpio
        │
        └─► /var/lib/aetheris/system-backups/
```

- **QML 不执行任何 shell 命令**，也不接触 root。
- Shell 只负责展示与发起请求；**服务端会重新检测硬件并再次校验包名**，不信任 UI 传入的设备/包。
- 长任务（pacman、modprobe）在 householdd 内异步执行，身份/PIN 请求不会被阻塞。

关键文件：

| 文件 | 作用 |
|---|---|
| `src/system/hardware_inventory.{h,cpp}` | PCI/USB/DRM/ALSA/网络/蓝牙/CPU 检测、模块版本、虚拟化与 Secure Boot |
| `src/system/system_admin_ops.{h,cpp}` | 参数校验、备份/恢复、pacman.conf 校验（被 Shell 与 daemon 共用） |
| `src/system/system_admin_service.{h,cpp}` | Shell 侧只读采集、任务提交、状态轮询、镜像测速 |
| `src/household/system_admin_jobs.{h,cpp}` | root 侧异步任务、锁、pacman、模块加载、驱动配置恢复 |
| `qml/components/DriverManagerPanel.qml` | 设备列表、详情、操作、确认、日志、任务进度 |
| `src/household/household_daemon.cpp` | `system.admin.*` IPC 方法 + 户主校验 + 审计 |

---

## 3. 硬件检测（真实接口）

| 类别 | 数据源 | 说明 |
|---|---|---|
| CPU | `/proc/cpuinfo`、`QThread::idealThreadCount`、`uname` | 型号、线程数、内核 |
| PCI | `/sys/bus/pci/devices/*`、`lspci -D -nn` | vendor/device/class、驱动 symlink、boot_vga |
| GPU / 显示 | 上述 PCI class `0x03xx`、`/dev/dri/renderD*` | 驱动绑定、硬件/软件加速判定 |
| 音频 | `/sys/class/sound/card*` | card id、`snd_hda_intel` / `snd_sof` 等 |
| 网络 | `/sys/class/net/*/device` | 跳过 lo/veth/bridge，只列物理接口 |
| 蓝牙 | `/sys/class/bluetooth/hci*` | 控制器与驱动绑定 |
| USB | `/sys/bus/usb/devices/*` | idVendor/idProduct/product/manufacturer，含接口驱动 |
| 内核模块 | `/proc/modules`、`modinfo -F version/filename/vermagic` | 是否加载、版本、vermagic |
| 虚拟化 | `systemd-detect-virt`、DMI、CPU hypervisor flag、PCI vendor | virtualbox / kvm / vmware / hyperv / none |
| Secure Boot | `/sys/firmware/efi/efivars/SecureBoot-*`、`bootctl status` | enabled / disabled / unsupported / unknown |
| DKMS | `dkms` 可执行文件 | 是否存在 |
| 软件包 | `pacman -Qq`（Debian 环境回退 `dpkg-query`） | 已安装状态，不伪造 |

**不根据硬件名称字符串猜驱动。** 状态来自 sysfs 的 driver 绑定、`/proc/modules` 与 `modinfo`。

---

## 4. 状态模型

| 状态 | 含义 |
|---|---|
| `ok` / 运行正常 | 驱动已绑定且模块已加载（或内核内建） |
| `default` / 系统默认驱动 | 驱动已绑定，但模块未出现在 `/proc/modules`（内建） |
| `missing` / 缺少驱动 | 有显示/网络/音频/存储类设备但没有驱动绑定 |
| `not_loaded` / 驱动未加载 | 设备存在，模块可用但未加载 |
| `error` / 驱动异常 | 已绑定但加速能力为软件（如 simpledrm/efifb），或探测失败 |
| `virtual` / 虚拟硬件 | 检测到 VirtualBox/virtio/VMware/QEMU 设备 |
| `unsupported` / 无法识别 | 桥接设备、USB Hub 等无需独立驱动的设备 |

每个设备同时显示：名称、硬件 ID、总线地址、当前驱动/模块、模块版本、是否加载、加速能力、虚拟化平台、推荐操作。

---

## 5. 驱动推荐与白名单

推荐只在**检测到对应硬件**时生成，并检查软件包是否已安装。当前白名单：

```
mesa, vulkan-intel, vulkan-radeon, intel-media-driver, libva-mesa-driver,
nvidia-open-dkms, nvidia-dkms, nvidia-utils,
virtualbox-guest-utils, virtualbox-guest-utils-nox, open-vm-tools,
qemu-guest-agent, spice-vdagent, linux-firmware, sof-firmware,
alsa-ucm-conf, bluez, dkms
```

典型规则：

- Intel 核显：`mesa`、`vulkan-intel`（必需时）；`intel-media-driver` 作为可选硬解。
- AMD GPU：`mesa`、`vulkan-radeon`；`libva-mesa-driver` 可选。
- NVIDIA：`nvidia-open-dkms` / `nvidia-dkms`（二选一，高风险）+ `nvidia-utils`；不会自动改 GRUB/MOK。
- VirtualBox：`virtualbox-guest-utils`，提供 vboxguest/vboxsf/vboxvideo。
- QEMU/KVM：virtio 驱动通常已在内核；只有检测到 QXL 时才建议 `spice-vdagent`，并按需建议 `qemu-guest-agent`。
- 声卡：`alsa-ucm-conf`；Intel SOF 设备才建议 `sof-firmware`。
- 网卡缺驱动：建议 `linux-firmware`，但先要求核对硬件 ID。

**不会无条件推荐“全部驱动”，也不会为了让界面显示 PASS 安装无关包。**

---

## 6. 受控操作与安全

所有写操作经 `system.admin.jobStart`：

1. `requireOwner()`：只有当前会话角色为 `admin` 才允许；
2. 服务端重新调用 `collectInventory()`，确认 `deviceId` 仍存在；
3. 确认 `package` 在白名单中，且确实是该设备的选项；
4. 检查 `/var/lib/pacman/db.lck`，并用 `QLockFile('/run/aetheris-system-admin.lock')` 串行化；
5. 写操作前创建 `/var/lib/aetheris/system-backups/driver-<ts>/manifest.json`，备份 `pacman.conf`、`mkinitcpio.conf`、受控 modprobe 配置；
6. 异步执行 `pacman -S --needed --noconfirm` / `pacman -Rns` / `modprobe`；
7. 任务状态与日志通过 `system.admin.jobStatus` 轮询；失败返回退出码与日志尾部；
8. 审计日志记录 `system.admin.start` / `system.admin.denied` / `system.admin.cancel`。

模块加载/卸载额外规则：

- 模块名必须匹配 `^[A-Za-z0-9_]{1,64}$`；
- 存储、输入、USB 核心、`virtio_*` 等关键模块列入保护名单，拒绝卸载；
- 卸载前读取 `/sys/module/<m>/refcnt`，正在使用则拒绝。

驱动配置恢复：`driver.restore` 读取最近一次 `manifest.json`，原子恢复其中的配置；**不会自动卸载已安装的驱动包**，重启需求会明确返回。

---

## 7. UI 与遥控器交互

- 设置 → 系统管理 → 驱动管理 → “打开”。
- 左侧设备列表（显示/网络/音频/存储/USB/蓝牙/处理器），右侧详情与操作。
- 方向键：列表 ↑↓ 选择，→/A 进入操作；操作区 ↑↓ 选择，A 执行，← 返回列表；B 关闭。
- 安装/卸载/恢复前有确认层；高风险操作使用危险色。
- 任务执行中显示最近日志；失败弹出完整错误与日志尾部。
- 驱动日志调用 `journalctl -k`，不可用时回退 `dmesg`，再不可用则明确说明。
- 所有身份（非户主）不会看到可执行按钮；服务端仍会拒绝。

---

## 8. 虚拟机与 Guest 工具

管理器先检测虚拟化平台，再决定建议：

- **VirtualBox**：检查 `vboxguest`、`vboxsf`、`vboxvideo` 与 `virtualbox-guest-utils`；共享目录只在确有需求时建议 `vboxsf`。
- **QEMU/KVM**：检查 virtio-gpu/net/blk/pci、`qemu-guest-agent`；SPICE/QXL 只在检测到 QXL 时建议 `spice-vdagent`。
- **VMware**：`open-vm-tools`。
- 3D 加速：只有真实 GPU 驱动才标记“硬件加速”；虚拟 GPU（vmwgfx/vboxvideo/virtio_gpu/qxl）标记为“虚拟显示（3D 取决于 VM 设置）”，不伪造 3D。

### 实机验收（Aetheris-BootVM-clean）

- VirtualBox 7.2.22，VMSVGA（`15ad:0405`），1 vCPU / 4 GB / 3D 关闭。
- 驱动管理器正确识别为 `virtualbox`，推荐 `virtualbox-guest-utils`，而不是 `open-vm-tools`。
- 通过 UI 真实安装 `virtualbox-guest-utils 7.2.22-2`；`vboxguest`/`vboxsf` 加载，`vboxservice` active，`VBoxControl` 返回 7.2.22。
- 冷重启后 Guest 服务与 Shell 自动恢复。
- 3D 加速如实显示“不可用/虚拟显示”，未伪造。

证据：[Guest Additions 安装完成](../qa/aetheris-0.9-vm-demo-evidence/04-guest-additions-installed.png) · [驱动管理器](../qa/aetheris-0.9-vm-demo-evidence/03-driver-manager-virtualbox.png)。

---

## 9. 验收与证据

- `build/test_system_admin`：128 项 PASS，覆盖包名/模块/URL/SigLevel 校验、核心仓库保护、驱动白名单、真实硬件采集。
- `tests/test_system_management_panels.py`：面板打开/关闭、方向键路由、离开设置自动关闭，全部 PASS。
- 截图：`tests/screenshots/driver_manager_screenshot.png`（1920×1080，真实本机硬件）。
- 运行时探测：`--test-system-admin` 输出 `devices=35 repos=5 mirrors=35 platform=none secureBoot=disabled`。

**端到端验证**：已在 `Aetheris-BootVM-clean` 中通过 UI 真实安装 VirtualBox Guest Additions；开发主机未执行系统写入。

---

## 10. 回滚

- 配置：`/var/lib/aetheris/system-backups/driver-*/manifest.json`；UI “恢复上次驱动配置” 或 `driver.restore`。
- 软件包：`pacman -Rns <package>`（管理器中同样受控）。
- 系统级：保留安装前的 Arch 包列表与内核版本在 manifest 中；如无法启动，可在 TTY/救援环境按 manifest 恢复。
