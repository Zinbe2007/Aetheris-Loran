# Aetheris Input v1 — 大屏输入法架构

> 版本：1.0  
> 适用范围：Aetheris 观澜 · Loran Shell（X11 / Qt 6.4 / QML）  
> 引擎：Fcitx 5 + fcitx5-chinese-addons（拼音）  
> 状态：第一版已实现并通过真实引擎验证

---

## 1. 分层结构

```text
┌──────────────────────────────────────────────────────────────┐
│ Shell 页面 / 外部应用                                        │
│  Music 搜索框 · Wi-Fi 密码 · Apple ID 账号 · 其他 TextInput  │
└───────────────────────┬──────────────────────────────────────┘
                        │ InputService.requestInput(field, options)
┌───────────────────────▼──────────────────────────────────────┐
│ Aetheris 输入 UI 层（QML）                                   │
│  AetherisInputPanel                                          │
│   ├─ InputCandidateStrip  真实候选词 / 选中态 / 翻页         │
│   ├─ InputKeyboard        遥控器屏幕键盘                     │
│   ├─ InputKey             10-Foot 焦点高亮                   │
│   └─ 文本注入 / 光标 / 密码屏蔽 / 焦点恢复                    │
└───────────────────────┬──────────────────────────────────────┘
                        │ Q_INVOKABLE + signals
┌───────────────────────▼──────────────────────────────────────┐
│ 输入引擎客户端（C++ / QtDBus）                               │
│  Fcitx5InputEngine                                           │
│   ├─ CreateInputContext / FocusIn / FocusOut / DestroyIC     │
│   ├─ ProcessKeyEvent / SelectCandidate / PrevPage / NextPage │
│   ├─ UpdateClientSideUI / CommitString                       │
│   └─ 服务可用性、降级、日志与错误提示                         │
└───────────────────────┬──────────────────────────────────────┘
                        │ Fcitx 5 官方 D-Bus InputContext 协议
┌───────────────────────▼──────────────────────────────────────┐
│ Fcitx 5 输入引擎                                             │
│  libime 拼音 · 候选词 · 词组 · 标点 · 中英文切换              │
└──────────────────────────────────────────────────────────────┘
```

**关键原则**：UI 不实现拼音算法，引擎不依赖 QML。`AetherisInputPanel` 只通过
`Fcitx5InputEngine` 暴露的按键/候选/提交接口工作；未来更换引擎只需替换 C++ 层。

---

## 2. Fcitx 5 D-Bus 协议接入

### 2.1 服务与对象

| 项目 | 值 |
| :--- | :--- |
| 会话总线服务 | `org.fcitx.Fcitx5` |
| 输入法工厂对象 | `/org/freedesktop/portal/inputmethod` |
| 工厂接口 | `org.fcitx.Fcitx.InputMethod1` |
| 输入上下文接口 | `org.fcitx.Fcitx.InputContext1` |
| 控制器对象 | `/controller`，`org.fcitx.Fcitx.Controller1` |

### 2.2 使用的方法

| 方法 | 用途 |
| :--- | :--- |
| `CreateInputContext(a(ss)) → (oay)` | 创建输入上下文，传入 `program` / `display` |
| `SetCapability(t)` | 声明 Preedit / FormattedPreedit / ClientSideInputPanel |
| `FocusIn()` / `FocusOut()` | 会话焦点 |
| `ProcessKeyEvent(uuubu) → b` | 发送标准按键，返回是否被输入法消费 |
| `SelectCandidate(i)` | 选择候选词 |
| `PrevPage()` / `NextPage()` | 候选翻页 |
| `Reset()` | 清空组合 |
| `DestroyIC()` | 关闭会话时销毁上下文 |
| `SetCurrentIM(s)` | 中英文切换（`pinyin` / `keyboard-us`） |

### 2.3 监听的信号

| 信号 | 用途 |
| :--- | :--- |
| `UpdateClientSideUI(a(si) i a(si) a(si) a(ss) i i b b)` | preedit + 候选词 + 当前候选 + 翻页状态 |
| `UpdateFormattedPreedit(a(si) i)` | 组合文本（候选不可用时的兜底） |
| `CommitString(s)` | 最终上屏文本 |
| `DeleteSurroundingText(iu)` | 输入法请求删除上下文文本 |
| `ForwardKey(uub)` | 输入法要求客户端处理的按键 |
| `CurrentIM(sss)` | 当前输入法变化 |

### 2.4 X11 关键约束

Fcitx 5 在 X11 下默认把候选列表交给自己的 classic UI。若要让 Aetheris 面板收到
`UpdateClientSideUI`，Fcitx 5 进程必须带：

```bash
FCITX_X11_USE_CLIENT_SIDE_UI=1
```

Aetheris 独立会话脚本 `session/aetheris-session` 已内置该变量；`Fcitx5InputEngine`
会读取 `/proc/<fcitx5-pid>/environ` 做诊断，并在缺失时给出明确提示。若 Fcitx 5
已经在其他环境启动，需要以该变量重启，否则面板只能显示组合文本、收不到候选词。

---

## 3. 输入状态机

```text
IDLE
  │ InputService.requestInput(field, options)
  ▼
OPENING
  ├─ 记录 FocusManager 焦点上下文
  ├─ 创建 Fcitx5 InputContext（非密码场景）
  ├─ 设置 capability
  └─ 面板取得焦点
  ▼
EDITING
  ├─ 实体键盘 / 屏幕键盘 → ProcessKeyEvent
  ├─ UpdateClientSideUI → preedit + candidates
  ├─ D-Pad ↑↓ 在候选与键盘之间移动
  ├─ D-Pad ←→ 在候选/按键之间移动
  ├─ 确认 → SelectCandidate / 按键动作
  ├─ 返回 → 有组合先 Reset，否则取消关闭
  └─ CommitString → target.insert()
  ▼
CLOSING
  ├─ 非密码场景 DestroyIC
  ├─ 执行 accepted / canceled 回调
  ├─ 恢复原焦点上下文
  └─ FocusManager 解除输入面板所有权
  ▼
IDLE
```

### 焦点所有权

`FocusManager` 新增 `inputPanel` 属性：

- 面板 `active` 时，`focusOwnerItem()` 返回面板；
- 焦点自愈逻辑不会把焦点抢回页面；
- 面板关闭后先恢复捕获的页面/输入框上下文，再允许页面自愈；
- 目标输入框被销毁时由面板定时检查并安全关闭。

### 输入目标约定

`InputService.requestInput(field, options)` 的 `field` 需提供：

```qml
property string text
property int cursorPosition
property int selectionStart
property int selectionEnd
function insert(position, text)
function remove(start, end)
function forceActiveFocus()
```

QML `TextInput` 原生满足。Shell 页面将输入框设为 `readOnly: true`，由面板独占输入，
避免“面板 + 原生 TextInput”双写造成重复字符。

---

## 4. 交互策略

### 遥控器 / 手柄

- **向上**：键盘首行 → 候选词区；候选区再向上保持。
- **向下**：候选区 → 键盘首行；键盘内部逐行移动。
- **左右**：候选区切换候选（不立即上屏）；键盘内循环移动。
- **确认**：候选区上屏当前候选；键盘执行按键。
- **返回**：有组合文本时先清组合；无组合时关闭面板，不退出 Shell。
- **焦点高亮**：焦点键使用深色底 + 暖色描边 + 1.045 倍放大；候选焦点使用
  米白/深色反转 + 2.4px 暖色描边。

### 实体键盘

- 面板打开时，所有按键由面板捕获并送入 Fcitx 5；
- 在 Shell 输入框上直接键入时，页面以**紧凑模式**打开面板（只显示组合与候选，
  不强制弹出完整屏幕键盘）；
- `Tab` 在完整键盘与紧凑模式之间切换；
- `Ctrl+Space` 中英文切换；
- 数字键在组合状态下由 Fcitx 5 直接选择对应候选；
- 密码字段不进入 Fcitx 5，仅接受英文/数字直输，界面与日志均不显示明文。

### 屏幕键盘

- 字母、数字、符号三套键位；
- `中/英`、`符号`、`空格`、`清除`、`取消`、`完成`；
- 所有尺寸来自 `Theme` 的 `uiScale`、`radius*`、`spacing*` 令牌；
- 不使用固定屏幕坐标，按 Row/Column 与焦点索引布局。

---

## 5. 外部应用兼容

外部应用**不**由 Aetheris 面板控制。它们继续使用 Fcitx 5 的标准前端：

- Qt 应用：`QT_IM_MODULE=fcitx5` + `fcitx5-frontend-qt6`；
- GTK 应用：`GTK_IM_MODULE=fcitx5` + `fcitx5-frontend-gtk3`；
- XIM 应用：`XMODIFIERS=@im=fcitx`（需要 `libxcb-imdkit`）。

这样第三方应用保留 Linux 标准输入法能力，Aetheris 不越权接管其输入框。
若后续需要让外部应用也显示 Aetheris 候选 UI，应使用 Fcitx 5 的 **Kimpanel**
协议作为下一阶段扩展，而不是模拟按键或剪贴板。

---

## 6. 降级与安全

| 场景 | 行为 |
| :--- | :--- |
| `fcitx5` 未安装 | 面板显示“输入引擎未运行”，英文/数字直输可用，Shell 不崩溃 |
| 服务启动中 | 显示“正在启动 Fcitx 5…”，避免静默丢键 |
| 服务掉线 | 监听 `QDBusServiceWatcher`，销毁旧 IC，进入直输降级 |
| X11 未启用客户端候选 | 引擎诊断并提示重启参数；面板仍可显示 preedit/直输 |
| 候选为空 | 显示“正在等待候选词…”或“可继续输入英文/数字”，不伪造候选 |
| 目标输入框销毁 | 定时检查并安全关闭面板，恢复页面焦点 |
| 密码 / 敏感字段 | 绕过引擎、屏蔽明文与候选、日志只记录字符数 |
| 账号字段 | 面板注入，C++/QML 日志均不记录提交内容 |

---

## 7. 文件映射

| 文件 | 职责 |
| :--- | :--- |
| `src/input/fcitx5_input_engine.h/.cpp` | Fcitx 5 D-Bus 客户端、按键、候选、提交、降级 |
| `src/input/fcitx5_dbus_types.h` | `a(ss)` / `a(si)` 复合类型注册 |
| `qml/components/AetherisInputPanel.qml` | 面板状态机、布局、焦点、文本注入 |
| `qml/components/InputCandidateStrip.qml` | 候选词条与滚动 |
| `qml/components/InputKeyboard.qml` | 键盘布局与焦点行/列 |
| `qml/components/InputKey.qml` | 单键视觉与鼠标点击 |
| `qml/components/AetherisTextField.qml` | 可选输入框包装（点击/首键接入） |
| `qml/services/InputService.qml` | Shell 页面统一调用入口 |
| `qml/components/InputEngineStub.qml` | QML 预览环境的显式降级桩 |
| `session/aetheris-session` | 设置 IM 环境变量并启动 Fcitx 5 |
| `scripts/setup-input-engine.sh` | 正式环境安装/配置 Fcitx 5 |
| `tests/test_input_method.py` | 真实 Fcitx 5 + 真实二进制集成验收 |
| `tests/fixtures/ExternalImeProbe.qml` | 外部 Qt 进程标准输入法协议探针 |

---

## 8. 下一阶段建议

1. **Kimpanel 客户端**：让外部应用也使用 Aetheris 候选面板，同时保留标准协议。
2. **输入法偏好持久化**：记住用户上次的中英文模式、键盘显隐和候选页大小。
3. **多语言**：在 Fcitx 5 已有多语言引擎基础上增加引擎选择器，不重写输入算法。
4. **词库/云输入**：通过 Fcitx 5 addon 扩展，不在 Shell 内实现。
5. **无障碍**：为低视力用户增加焦点朗读与更大字号档位。