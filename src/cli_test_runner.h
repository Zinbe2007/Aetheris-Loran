#pragma once

class QGuiApplication;
class QQmlApplicationEngine;
class GamepadManager;
class MediaEngine;

// =============================================================================
// Aetheris 观澜 · Loran - CLI 自动化验收与测试套件执行器
// =============================================================================
// 职责：
// 1. 将原 main.cpp 中近千行测试/截图辅助逻辑解耦；
// 2. 检查命令行中是否传入 --test-* 或 --screenshot-* 参数；
// 3. 组织生命周期、手柄按键模拟、焦点追踪与自动化截屏逻辑。
// =============================================================================
namespace CliTestRunner {
    void setupIfRequested(QGuiApplication &app, QQmlApplicationEngine &engine, GamepadManager &gamepadManager, MediaEngine &mediaEngine);
}
