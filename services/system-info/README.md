# Aetheris Rust System Information Service

只读、无特权、跨语言的第一个 Aetheris Rust 系统服务。生产数据直接来自 Linux，
不使用模拟数据。Phase 4 起由 `aetheris-loran` 正式 Arch 包安装，Shell 的系统设置页
通过 QtDBus 异步读取本服务；C++ `SystemService` 的音频、网络、电源和外设职责不变。

## 构建

依赖：Rust stable（Workspace MSRV 1.89）、C/C++ 编译器、binutils、`pkg-config`。
本服务不链接 Qt。

```bash
cargo build --release --locked
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --all-targets --locked
cargo test --release --workspace --all-targets --locked
```

`Cargo.lock` 必须随可执行程序一起保留。构建通过 `build.rs` 用 `cc`/`ar` 编译一个
只包含 `statvfs(3)` 的小型 C shim，Rust 侧没有裸指针网络/文件解析逻辑。

## 运行

```bash
# 一次真实采集；stdout 为 JSON，诊断写 stderr
target/release/aetheris-system-info dump

# 前台服务（默认 system bus）
target/release/aetheris-system-info serve

# 隔离总线测试
dbus-daemon --session --print-address=1 --fork
target/release/aetheris-system-info serve --bus-address 'unix:path=...'

# 配置检查
target/release/aetheris-system-info validate-config --config services/system-info/packaging/config/system-info.toml
```

D-Bus：`io.aetheris.SystemInfo1`，对象 `/io/aetheris/SystemInfo1`，接口同名。
完整 JSON 契约、权限和错误策略见
[`AETHERIS-RUST-SERVICE-DESIGN.md`](../../docs/architecture/AETHERIS-RUST-SERVICE-DESIGN.md)。

```bash
busctl --system call io.aetheris.SystemInfo1 /io/aetheris/SystemInfo1 \
  io.aetheris.SystemInfo1 GetIdentity
busctl --system call io.aetheris.SystemInfo1 /io/aetheris/SystemInfo1 \
  io.aetheris.SystemInfo1 GetSnapshot false
# CPU 使用率采样（耗时受配置上限约束）
busctl --system call io.aetheris.SystemInfo1 /io/aetheris/SystemInfo1 \
  io.aetheris.SystemInfo1 GetSnapshot true
```

## 安装（staging）

```bash
bash services/system-info/install-systemd.sh --stage /tmp/aetheris-rust-stage
```

脚本只安装本服务文件，不启用宿主服务，不改 CMake 安装树。独立 staging 清单：

- `/usr/bin/aetheris-system-info`
- `/usr/lib/systemd/system/aetheris-system-info.service`
- `/usr/lib/systemd/system-preset/90-aetheris-system-info.preset`
- `/usr/share/dbus-1/system.d/io.aetheris.SystemInfo1.conf`
- `/usr/share/dbus-1/system-services/io.aetheris.SystemInfo1.service`
- `/usr/lib/sysusers.d/aetheris-system-info.conf`
- `/etc/aetheris/system-info.toml`
- `/usr/share/man/man8/aetheris-system-info.8`

已纳入正式软件包时，优先使用包管理器安装/升级/卸载；下面的独立脚本只用于未纳入
包管理的开发或救援场景：

```bash
sudo bash services/system-info/install-systemd.sh --apply
systemctl status aetheris-system-info.service
journalctl -u aetheris-system-info.service
```

## 回滚

```bash
sudo pacman -U /path/to/aetheris-loran-PREVIOUS-PKGREL-x86_64.pkg.tar.zst
```

正式包回滚应降级到不含 Rust 服务的上一版本；pacman 会移除新增文件并执行旧包钩子。
独立 `uninstall-systemd.sh --apply` 会检测 pacman 归属并拒绝删除包管理文件，只允许
清理非包管理安装。服务账户按 Arch sysusers 惯例保留，避免 UID 复用；服务本身不创建
持久数据。若未来加入持久状态，必须先扩展回滚策略并单独评审。

## 验证

```bash
python3 services/system-info/validate-service.py \
  --binary target/release/aetheris-system-info \
  --soak-seconds 300 --report /tmp/aetheris-system-info-validation.json
```

脚本启动真实私有 `dbus-daemon` 与真实服务进程，检查启动、真实快照、CPU 采样、
SIGTERM、强制终止后重新启动、错误配置退出码、RSS 与空闲 CPU，默认长稳 5 分钟。
Qt/QML 集成验证见 [`AETHERIS-RUST-INTEGRATION-VALIDATION.md`](../../docs/testing/AETHERIS-RUST-INTEGRATION-VALIDATION.md)。
进程级验证**不**代替 systemd 自动恢复、真实重启和目标硬件验收。
