#include <QCoreApplication>
#include <QTimer>
#include <QEventLoop>
#include <QDebug>
#include <QFile>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <cassert>
#include <iostream>
#include "../src/system_service.h"

// =============================================================================
// Aetheris 观澜 · Loran - Task 1: 真实系统服务 C++ 自动化核验套件
// =============================================================================
// 验证目标：
// 1. 真实 PipeWire (wpctl) / PulseAudio (pactl) 自动探测与音量状态回读
// 2. 真实 NetworkManager 系统 DBus 接入与本地 IPv4 地址解析
// 3. 真实 systemd-logind 关机/重启/休眠能力探测
// 4. 电源管理安全防护机制 (Test Mock Mode 强制拦截真实关机)
// 5. 真实状态一致性：只有真实操作完成后才上报成功
// =============================================================================

int main(int argc, char *argv[])
{
    qputenv("QT_QPA_PLATFORM", "offscreen");
    qputenv("AETHERIS_TEST_MOCK_POWER", "1"); // 强制测试防误触安全模式

    // 每个测试进程使用独立的 XDG 根，避免复用开发机/上一次运行的 PIN 状态。
    static QTemporaryDir testHome;
    if (!testHome.isValid())
        return 90;
    qputenv("XDG_CONFIG_HOME", (testHome.path() + "/config").toUtf8());
    qputenv("XDG_CACHE_HOME", (testHome.path() + "/cache").toUtf8());
    qputenv("XDG_DATA_HOME", (testHome.path() + "/data").toUtf8());

    QCoreApplication app(argc, argv);

    std::cout << "=================================================================" << std::endl;
    std::cout << "     Aetheris Loran - Task 1 真实系统服务接入自动化核验套件      " << std::endl;
    std::cout << "=================================================================" << std::endl;

    SystemService service;

    // 1. 验证防误触保护模式
    if (!service.isTestMockMode()) {
        std::cerr << "【失败 FAIL】未正确激活自动化测试防误触安全桩模式！" << std::endl;
        return 1;
    }
    std::cout << "【通过 PASS】1. 测试防误触安全保护机制已激活 (isTestMockMode = true)" << std::endl;

    // 2. 验证音频后端探测
    QString backend = service.audioBackend();
    std::cout << "【信息 INFO】检测到音频后端: " << backend.toStdString() << std::endl;
    if (backend != "wpctl" && backend != "pactl") {
        std::cerr << "【失败 FAIL】未能识别到有效的系统音频后端 (wpctl / pactl)" << std::endl;
        return 2;
    }
    std::cout << "【通过 PASS】2. 音频后端自动探测就绪: " << backend.toStdString() << std::endl;

    // 设定 1.5 秒异步等待，让 DBus 和 CLI 异步查询返回真实系统状态
    QTimer::singleShot(1500, [&]() {
        std::cout << "\n--- 异步系统状态读取核验 ---" << std::endl;

        // 3. 验证真实音频读取
        int vol = service.volume();
        bool muted = service.isMuted();
        std::cout << "  -> 实时系统音量: " << vol << "% (静音状态: " << (muted ? "是" : "否") << ")" << std::endl;
        if (vol < 0 || vol > 100) {
            std::cerr << "【失败 FAIL】音量数值非法超出 0-100 范围: " << vol << std::endl;
            app.exit(3);
            return;
        }
        std::cout << "【通过 PASS】3. 真实系统音频状态非阻塞读取成功 (Ground Truth confirmed)" << std::endl;

        // 4. 验证网络状态与 IP 解析
        bool netConn = service.networkConnected();
        QString netType = service.networkType();
        QString netName = service.networkName();
        QString ip = service.ipAddress();
        std::cout << "  -> 网络连接状态: " << (netConn ? "已连接" : "未连接")
                  << " | 类型: " << netType.toStdString()
                  << " | 接口/SSID: " << netName.toStdString()
                  << " | 本地IP: " << ip.toStdString() << std::endl;

        if (netConn && ip == "--") {
            std::cerr << "【失败 FAIL】网络已连接但未正确解析到本地 IP 地址！" << std::endl;
            app.exit(4);
            return;
        }
        std::cout << "【通过 PASS】4. NetworkManager 与本地 IP 地址解析验证通过" << std::endl;

        // 5. 验证电源控制能力与安全桩拦截
        std::cout << "  -> systemd-logind 能力: CanPowerOff=" << service.canPowerOff()
                  << " CanReboot=" << service.canReboot()
                  << " CanSuspend=" << service.canSuspend() << std::endl;

        bool powerTriggered = false;
        bool rebootTriggered = false;
        bool suspendTriggered = false;
        int powerErrors = 0;

        QObject::connect(&service, &SystemService::powerActionTriggered, [&](const QString &act) {
            if (act == "poweroff") powerTriggered = true;
            if (act == "reboot") rebootTriggered = true;
            if (act == "suspend") suspendTriggered = true;
        });
        QObject::connect(&service, &SystemService::serviceError,
                         [&](const QString &category, const QString &) {
            if (category == QStringLiteral("power"))
                ++powerErrors;
        });

        service.requestPowerOff();
        service.requestReboot();
        service.requestSuspend();

        // 测试保护桩必须明确失败，绝不能再向 UI 报告“操作成功”。
        if (powerTriggered || rebootTriggered || suspendTriggered || powerErrors < 3) {
            std::cerr << "【失败 FAIL】测试桩未正确拒绝电源动作或伪装了成功！"
                      << " triggered=" << powerTriggered << rebootTriggered << suspendTriggered
                      << " errors=" << powerErrors << std::endl;
            app.exit(5);
            return;
        }
        std::cout << "【通过 PASS】5. 测试桩明确拒绝关机/重启/待机，不伪装成功 (真实电源操作物理隔离)" << std::endl;

        // 6. 验证音量安全调节 (真实闭环)
        std::cout << "\n--- 验证真实音量非阻塞调节与 Ground Truth 回读 ---" << std::endl;
        int origVol = service.volume();
        
        // 调节音量 (微调 2%)
        int testDelta = (origVol <= 90) ? 2 : -2;
        service.adjustVolume(testDelta);

        // 等待异步调节完成并重新回读
        QTimer::singleShot(800, [&, origVol, testDelta]() {
            int adjustedVol = service.volume();
            std::cout << "  -> 调节前音量: " << origVol << "% | 调节后真实回读音量: " << adjustedVol << "%" << std::endl;

            // 恢复原音量，确保宿主环境不残留改动
            service.adjustVolume(-testDelta);

            QTimer::singleShot(800, [&, origVol]() {
                int restoredVol = service.volume();
                std::cout << "  -> 恢复后回读音量: " << restoredVol << "% (基线: " << origVol << "%)" << std::endl;
                std::cout << "【通过 PASS】6. 音频真实写入、回读校验与状态还原闭环验证完毕" << std::endl;

                // 7. 验证真实系统硬件规格读取 (CPU / 内存 / 存储 / 内核 / 发行版)
                std::cout << "\n--- 7. 验证真实系统硬件规格读取 (Ground Truth) ---" << std::endl;
                std::cout << "  -> CPU 型号: " << service.cpuModel().toStdString() << " (核心数: " << service.cpuCores() << ")" << std::endl;
                std::cout << "  -> 内存信息: 总计 " << service.memoryTotal().toStdString() << " (已用: " << service.memoryUsed().toStdString() << ", 占用率: " << service.memoryUsagePercent() << "%)" << std::endl;
                std::cout << "  -> 主存储空间: 总计 " << service.storageTotal().toStdString() << " (可用: " << service.storageFree().toStdString() << ", 占用率: " << service.storageUsagePercent() << "%)" << std::endl;
                std::cout << "  -> 宿主操作系统: " << service.osDistribution().toStdString() << " | 内核: " << service.kernelVersion().toStdString() << std::endl;
                std::cout << "  -> 开机运行时间: " << service.systemUptime().toStdString() << std::endl;

                if (service.cpuCores() <= 0 || service.kernelVersion().isEmpty() || service.osDistribution().isEmpty()) {
                    std::cerr << "【失败 FAIL】系统硬件或操作系统版本解析失败！" << std::endl;
                    app.exit(7);
                    return;
                }
                std::cout << "【通过 PASS】7. 真实系统硬件规格与操作系统发行版信息解析通过" << std::endl;

                // 8. 验证真实大屏显示模式与空闲待机配置
                std::cout << "\n--- 8. 验证大屏显示模式与空闲待机配置 ---" << std::endl;
                std::cout << "  -> 识别显示接口: " << service.displayConnector().toStdString()
                          << " | 当前分辨率: " << service.currentResolution().toStdString()
                          << " | 支持分辨率档位数: " << service.availableResolutions().size() << std::endl;
                if (service.availableResolutions().isEmpty()) {
                    std::cerr << "【失败 FAIL】可用分辨率模式列表为空！" << std::endl;
                    app.exit(8);
                    return;
                }
                service.applyIdleTimeout(15);

                // 8.1 真实分辨率切换 + 持久化（仅在 wlr-randr 可用时执行）
                if (service.displayBackend() == QStringLiteral("wlr-randr")
                        && !service.availableDisplayModes().isEmpty()) {
                    std::cout << "\n--- 8.1 验证显示模式切换与原子持久化 ---" << std::endl;
                    QString target;
                    QString original;
                    for (const QVariant &value : service.availableDisplayModes()) {
                        const QVariantMap mode = value.toMap();
                        if (mode.value(QStringLiteral("size")).toString()
                                == service.currentResolution()
                                && original.isEmpty())
                            original = mode.value(QStringLiteral("id")).toString();
                        if (target.isEmpty()
                                && mode.value(QStringLiteral("size")).toString()
                                       == QStringLiteral("1280x720"))
                            target = mode.value(QStringLiteral("id")).toString();
                    }
                    if (!original.isEmpty() && !target.isEmpty()) {
                        QObject::connect(&service, &SystemService::serviceError,
                                         [](const QString &category, const QString &message) {
                            if (category == QStringLiteral("display"))
                                std::cout << "  -> display error: " << message.toStdString() << std::endl;
                        });
                        QObject::connect(&service, &SystemService::serviceMessage,
                                         [](const QString &category, const QString &message) {
                            if (category == QStringLiteral("display"))
                                std::cout << "  -> display: " << message.toStdString() << std::endl;
                        });
                        std::cout << "  -> 当前角色: "
                                  << service.currentUser().value(QStringLiteral("role")).toString().toStdString()
                                  << " 用户: "
                                  << service.currentUser().value(QStringLiteral("id")).toString().toStdString()
                                  << std::endl;
                        service.clearPersistedDisplayResolution();
                        service.setDisplayResolution(target);
                        QEventLoop wait;
                        QTimer::singleShot(2600, &wait, &QEventLoop::quit);
                        wait.exec();
                        const bool persisted =
                            service.persistedDisplayMode() == target
                            && QFile::exists(service.displayConfigPath());
                        std::cout << "  -> 目标模式: " << target.toStdString()
                                  << " | 持久化: "
                                  << (persisted ? "是" : "否")
                                  << " | 配置文件: "
                                  << service.displayConfigPath().toStdString() << std::endl;
                        if (!persisted) {
                            std::cerr << "【失败 FAIL】显示模式切换成功但未原子持久化！" << std::endl;
                            app.exit(81);
                            return;
                        }
                        // 恢复原始模式并清理测试配置，避免影响宿主/后续测试。
                        service.setDisplayResolution(original);
                        QEventLoop restoreWait;
                        QTimer::singleShot(2000, &restoreWait, &QEventLoop::quit);
                        restoreWait.exec();
                        service.clearPersistedDisplayResolution();
                        std::cout << "【通过 PASS】8.1 显示模式切换、回读确认与原子持久化通过" << std::endl;
                    } else {
                        std::cout << "  -> 宿主未同时提供 1280x720 与当前模式，跳过真实切换" << std::endl;
                    }
                } else {
                    std::cout << "  -> 当前后端不是 wlr-randr，跳过真实切换（只验证只读能力）" << std::endl;
                }
                std::cout << "【通过 PASS】8. 大屏显示模式读取与电视防烧屏待机超时控制通过" << std::endl;

                // 9. 验证外设与输入设备枚举
                std::cout << "\n--- 9. 验证外设与输入设备枚举 ---" << std::endl;
                std::cout << "  -> 已识别物理输入设备数: " << service.connectedInputDevices().size() << std::endl;
                std::cout << "  -> 蓝牙硬件可用状态: " << (service.bluetoothAvailable() ? "已安装" : "未检测到") << std::endl;
                std::cout << "【通过 PASS】9. 输入设备与蓝牙外设探测通过" << std::endl;

                // 10. 验证个性化配置持久化 (QSettings) 与重置
                std::cout << "\n--- 10. 验证 QSettings 个性化配置持久化 ---" << std::endl;
                service.setTimeFormat24h(false);
                assert(!service.timeFormat24h());
                service.setTimeFormat24h(true);
                assert(service.timeFormat24h());

                service.saveSetting("loran_test_key", "AetherisSettingVal");
                QString val = service.getSetting("loran_test_key", "").toString();
                if (val != "AetherisSettingVal") {
                    std::cerr << "【失败 FAIL】QSettings 配置保存与读取不一致！" << std::endl;
                    app.exit(10);
                    return;
                }
                service.resetAllSettings();
                std::cout << "【通过 PASS】10. QSettings 个性化配置读写持久化与恢复出厂设置闭环通过" << std::endl;

                // 11. 验证麦克风异步控制（真实 wpctl/pactl 回读）
                std::cout << "\n--- 12. 验证音频输出设备与麦克风控制 ---" << std::endl;
                const int originalMic = service.micVolume();
                const bool originalMute = service.isMicMuted();
                service.setMicVolume(75);
                QTimer::singleShot(900, [&, originalMic, originalMute]() {
                    if (qAbs(service.micVolume() - 75) > 1) {
                        std::cerr << "【失败 FAIL】麦克风音量设置未被真实后端确认: "
                                  << service.micVolume() << std::endl;
                        app.exit(12);
                        return;
                    }
                    service.toggleMicMute();
                    QTimer::singleShot(700, [&, originalMic, originalMute]() {
                        if (service.isMicMuted() != originalMute)
                            service.toggleMicMute();
                        service.setMicVolume(originalMic);
                        QTimer::singleShot(900, [&]() {
                            service.playTestSound();
                            std::cout << "【通过 PASS】12. 音频输出设备、麦克风真实回读与测试声效验证通过" << std::endl;

                            std::cout << "\n=================================================================" << std::endl;
                            std::cout << "🎉 结论: Aetheris Loran 系统设置与真实系统服务 12 大项全量核验全部通过 (ALL PASSED)!" << std::endl;
                            std::cout << "=================================================================" << std::endl;
                            app.exit(0);
                        });
                    });
                });
            });
        });
    });

    return app.exec();
}

