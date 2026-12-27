# Aetheris 观澜 · Loran — 代码与架构设计规范 (CODE_STYLE.md)

为了保证 Aetheris 项目长期可维护、持续扩展并便于多人协作，所有新提交的代码与架构调整必须严格遵循本规范。

---

## 1. C++ 编码规范 (C++17 / Qt 6)

### 1.1 头文件与声明
- 统一使用 `#pragma once` 作为头文件保护符，禁止使用老式 `#ifndef __HEADER_H__`。
- 头文件包含顺序：
  1. 当前类对应的同名头文件（实现文件中）；
  2. Aetheris 内部头文件（如 `#include "src/system_service.h"`）；
  3. Qt 框架头文件（如 `#include <QProcess>`）；
  4. C++ 标准库头文件（如 `#include <memory>`）；
  5. 系统与第三方头文件（如 `#include <unistd.h>`）。
- 头文件中尽量使用前置声明（`class QGuiApplication;`），避免在头文件中包含大型无关头文件。

### 1.2 内存管理与生命周期
- 具有父子树形生命周期的对象继承自 `QObject`，并在实例化时明确指定父指针：`new QProcess(this)`。
- 对于异步或脱离树生命周期的对象，严禁裸指针悬挂：
  - 启动一次性异步 `QProcess` 时，必须显式绑定异常释放逻辑：
    ```cpp
    auto proc = new QProcess(this);
    connect(proc, &QProcess::errorOccurred, proc, &QObject::deleteLater);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [proc](int, QProcess::ExitStatus) { proc->deleteLater(); });
    ```
  - 不属于 QObject 树的动态内存优先使用 `std::unique_ptr` 或 `std::shared_ptr`。
  - 指向可能随时销毁的 QObject 弱引用必须使用 `QPointer<T>`。

### 1.3 字符串与常量
- 静态字符串优先使用 `QStringLiteral("...")`，避免运行时无谓的 UTF-8 编码分配与堆开辟。
- 单字符比较统一使用 `QLatin1Char('/')`，拉丁常量字符串使用 `QLatin1String("...")`。
- 严禁代码中出现未命名的魔法数字；超时时间、重试次数等必须声明为 `constexpr` 或命名常量。

### 1.4 日志与错误处理
- 统一使用 Qt 结构化日志宏：
  - 正常业务状态流转：`qInfo() << "[模块名] ...";`
  - 降级或预期内的警告：`qWarning() << "[模块名] ...";`
  - 致命或严重错误拦截：`qCritical() << "[模块名] ...";`
- 日志前缀必须带上方括号模块标识，如 `[MpvBackend]`, `[SystemService]`, `[FocusManager]`。

---

## 2. QML 与 JavaScript 编码规范

### 2.1 声明顺序与结构
每个 QML 文件与组件内遵循自顶向下的统一顺序：
1. `id` 属性；
2. 信号（`signal`）；
3. 暴露属性（`property`）；
4. 样式与尺寸锚定（`anchors.*`, `width`, `height`, `implicitWidth` 等）；
5. 焦点与可见性（`focus`, `visible`, `opacity`）；
6. 内部信号响应处理（`onPropertyChanged` 等）；
7. 子元素结构（视觉层次从底到顶）；
8. 辅助函数（`function`）。

### 2.2 响应式属性绑定 vs 命令式赋值
- 优先使用声明式绑定：`visible: rootWindow.currentView === "home"`。
- 严禁在属性绑定内部再次修改该属性自身，防止触发致命的 `Binding loop detected` 循环警告。
- 跨对象通信必须使用带有显式 `target` 的 `Connections`：
  ```qml
  Connections {
      target: systemService
      function onVolumeChanged() { ... }
  }
  ```

### 2.3 10-Foot 连续等比设计系统规范
- 页面所有坐标、边距、字号严禁直接写死硬编码绝对像素（如 `width: 300`）。
- 必须基于 `theme.scale` 或 `theme.uiScale` 进行等比缩放计算：
  - 水平距离与宽度：`theme.scale.w(24)`
  - 垂直距离与高度：`theme.scale.h(16)`
  - 统一字号：`Math.round(14 * theme.uiScale)`
- 保证系统在 720p、1080p、2K 与 4K 电视大屏下呈现像素级精准缩放。

### 2.4 全域焦点原则
- 严禁在页面或组件顶层静态声明 `focus: true`（这会导致后台不可见的页面劫持当前焦点）。
- 焦点的激活、快照、恢复必须完全通过 `FocusManager` 进行统筹。
- 页面必须提供明确的默认焦点槽位与返回响应函数（`handleBack()`）。

---

## 3. 架构约束与审查检查表 (Architecture Checklist)

重构与新增功能合并前，必须逐项检查：
- [ ] 是否在 C++ 中逆向查找 QML 内部对象？（严禁，必须通过属性注入或信号）
- [ ] 是否在 QML 中直接编写大型业务算法？（复杂算法必须下沉至 C++ 领域层）
- [ ] 外部进程调用是否具备失败时的释放防线（`deleteLater`）？
- [ ] 跨模块跳转是否通过 `ShellInterface`，是否存在已知的模块间循环引用？
- [ ] 新增命令行测试参数是否解耦至 `CliTestRunner`，保持 `main.cpp` 轻量简洁？
- [ ] 是否破坏了已有的自动化测试套件（运行 `python3 tests/run_all_tests.py` 全绿）？

