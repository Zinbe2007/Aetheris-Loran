#include "cli_test_runner.h"
#include "src/gamepad_manager.h"
#include "src/media/media_engine.h"

#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickWindow>
#include <QImage>
#include <QFile>
#include <QFileInfo>
#include <QDir>
#include <QTimer>
#include <QMetaObject>
#include <QStandardPaths>
#include <QDebug>
#include <QDateTime>
#include <QElapsedTimer>
#include <memory>
#include <functional>
#include <QQuickItem>

namespace CliTestRunner {

static void saveScreenshot(const QImage &img, const QString &filename)
{
    QString dir = QDir(QStringLiteral("tests/screenshots")).exists() ? QStringLiteral("tests/screenshots/") : QStringLiteral("");
    QString path = dir + filename;
    img.save(path);
    qInfo() << "[SCREENSHOT] SAVED TO" << path;
}

static qint64 readSelfStatusField(const QString &key)
{
    QFile file(QStringLiteral("/proc/self/status"));
    if (!file.open(QIODevice::ReadOnly)) return 0;
    for (const QByteArray &line : file.readAll().split('\n')) {
        if (line.startsWith(key.toUtf8() + ":")) {
            const QList<QByteArray> parts = line.mid(key.size() + 1).simplified().split(' ');
            return parts.isEmpty() ? 0 : parts.first().toLongLong();
        }
    }
    return 0;
}

static int countSelfFds()
{
    QDir dir(QStringLiteral("/proc/self/fd"));
    return dir.entryList(QDir::NoDotAndDotDot | QDir::AllEntries).size();
}

void setupIfRequested(QGuiApplication &app, QQmlApplicationEngine &engine, GamepadManager &gamepadManager, MediaEngine &mediaEngine)
{
    // 系统媒体调度中心实机接线验收：确认 QML 上下文可访问、三类内置 Provider
    // 已注册、默认策略为 exclusive，且统一播控入口可被调用。
    if (app.arguments().contains(QStringLiteral("--test-media-orchestrator"))) {
        QTimer::singleShot(1800, [&]() {
            QObject *orchestrator = engine.rootContext()
                    ->contextProperty(QStringLiteral("NativeMediaOrchestrator")).value<QObject *>();
            if (!orchestrator) {
                qCritical() << "[TEST-MEDIA-ORCH] FAIL: NativeMediaOrchestrator 未注入 QML 上下文";
                app.exit(2);
                return;
            }

            const QString policy = orchestrator->property("focusPolicy").toString();
            const int providerCount = orchestrator->property("providerCount").toInt();
            const QVariantList providers = orchestrator->property("providers").toList();
            QStringList ids;
            for (const QVariant &entry : providers)
                ids.append(entry.toMap().value(QStringLiteral("providerId")).toString());
            ids.sort();

            // 真实桌面可能还注册了第三方 MPRIS Provider（例如
            // plasma-browser-integration）。验收只要求三个内建 Provider 全部
            // 存在、数量不少于 3，且策略仍为 exclusive；多余的真实 Provider
            // 不应被误判为失败。
            const QStringList required{QStringLiteral("browser.web"),
                                       QStringLiteral("music.local"),
                                       QStringLiteral("video.library")};
            bool hasAllRequired = true;
            for (const QString &id : required) {
                if (!ids.contains(id))
                    hasAllRequired = false;
            }
            const bool ok = policy == QStringLiteral("exclusive")
                    && providerCount >= required.size()
                    && hasAllRequired;
            qInfo() << "[TEST-MEDIA-ORCH] policy=" << policy
                    << "count=" << providerCount
                    << "providers=" << ids.join(QLatin1Char(','))
                    << "result=" << (ok ? "PASS" : "FAIL");
            app.exit(ok ? 0 : 3);
        });
    }

    if (app.arguments().contains(QStringLiteral("--test-bluetooth"))) {
        QObject *service = engine.rootContext()
                ->contextProperty(QStringLiteral("NativeSystemService")).value<QObject *>();
        if (!service) {
            qCritical() << "[TEST-BLUETOOTH] NativeSystemService unavailable";
            app.exit(2);
            return;
        }
        QTimer::singleShot(400, [service]() {
            QMetaObject::invokeMethod(service, "scanBluetoothDevices");
        });
        QTimer::singleShot(14000, [&, service]() {
            const QVariantList devices = service->property("bluetoothDevices").toList();
            qInfo() << "[TEST-BLUETOOTH] available=" << service->property("bluetoothAvailable").toBool()
                    << "devices=" << devices.size();
            for (const QVariant &d : devices) {
                const QVariantMap m = d.toMap();
                qInfo() << "[TEST-BLUETOOTH] device=" << m.value(QStringLiteral("name")).toString()
                        << "address=" << m.value(QStringLiteral("address")).toString()
                        << "connected=" << m.value(QStringLiteral("connected")).toBool();
            }
            app.exit(0);
        });
    }

    if (app.arguments().contains(QStringLiteral("--test-system-services"))) {
        auto *poll = new QTimer(&app);
        poll->setInterval(400);
        auto *deadline = new QTimer(&app);
        deadline->setSingleShot(true);
        deadline->setInterval(30000);
        QObject *service = engine.rootContext()
                ->contextProperty(QStringLiteral("NativeSystemService")).value<QObject *>();
        if (!service) {
            qCritical() << "[TEST-SYSTEM-SERVICES] NativeSystemService unavailable";
            app.exit(2);
            return;
        }
        QObject::connect(deadline, &QTimer::timeout, &app, [&]() {
            qCritical() << "[TEST-SYSTEM-SERVICES] TIMEOUT";
            app.exit(4);
        });
        QObject::connect(poll, &QTimer::timeout, &app, [&, poll, deadline, service]() {
            const QVariantMap update = service->property("updateInfo").toMap();
            const QVariantList logs = service->property("diagnosticLogs").toList();
            const QString server = update.value(QStringLiteral("serverStatus")).toString();
            if (logs.isEmpty() || server.isEmpty() || server.contains(QStringLiteral("正在")))
                return;
            poll->stop();
            deadline->stop();
            const QVariantList outputs = service->property("audioOutputDevices").toList();
            const QVariantList inputs = service->property("audioInputDevices").toList();
            qInfo() << "[TEST-SYSTEM-SERVICES] audioBackend=" << service->property("audioBackend").toString()
                    << "outputs=" << outputs.size() << "inputs=" << inputs.size()
                    << "micVolume=" << service->property("micVolume").toInt()
                    << "micMuted=" << service->property("isMicMuted").toBool();
            qInfo() << "[TEST-SYSTEM-SERVICES] network=" << service->property("networkName").toString()
                    << "ip=" << service->property("ipAddress").toString()
                    << "gateway=" << service->property("gateway").toString()
                    << "dns=" << service->property("dnsServer").toString()
                    << "wired=" << service->property("wiredDetails").toMap();
            qInfo() << "[TEST-SYSTEM-SERVICES] display=" << service->property("displayConnector").toString()
                    << "mode=" << service->property("currentResolution").toString()
                    << "refresh=" << service->property("refreshRate").toInt()
                    << "modes=" << service->property("availableResolutions").toList().size();
            qInfo() << "[TEST-SYSTEM-SERVICES] bluetoothAvailable=" << service->property("bluetoothAvailable").toBool()
                    << "storageDevices=" << service->property("storageDevices").toList().size();
            qInfo() << "[TEST-SYSTEM-SERVICES] updateServer=" << server
                    << "hasUpdate=" << update.value(QStringLiteral("hasUpdate")).toBool()
                    << "packages=" << update.value(QStringLiteral("pendingCount")).toInt()
                    << "latest=" << update.value(QStringLiteral("latestVersion")).toString()
                    << "packageManager=" << update.value(QStringLiteral("packageManager")).toString();
            for (const QVariant &line : logs)
                qInfo() << "[TEST-SYSTEM-SERVICES] diag=" << line.toString();
            app.exit(0);
        });
        deadline->start();
        poll->start();
        QTimer::singleShot(400, [service]() {
            QMetaObject::invokeMethod(service, "refreshAllStatus");
            QMetaObject::invokeMethod(service, "checkSystemUpdates");
            QMetaObject::invokeMethod(service, "refreshDiagnostics");
        });
    }

    if (app.arguments().contains(QStringLiteral("--test-page-cycle"))) {
        QStringList views = qEnvironmentVariable("AETHERIS_PAGE_VIEWS")
            .split(',', Qt::SkipEmptyParts);
        if (views.isEmpty()) {
            views = { QStringLiteral("home"), QStringLiteral("media"), QStringLiteral("music"),
                      QStringLiteral("files"), QStringLiteral("drawer"), QStringLiteral("settings") };
        }
        auto *baselineRss = new qint64(0);
        auto *baselineThreads = new qint64(0);
        auto *baselineFds = new qint64(0);
        const int cycleLimit = qEnvironmentVariableIsSet("AETHERIS_PAGE_CYCLES")
            ? qMax(6, qEnvironmentVariableIntValue("AETHERIS_PAGE_CYCLES")) : 60;
        auto *step = new int(0);
        auto *timer = new QTimer(&app);
        timer->setInterval(220);
        QObject::connect(timer, &QTimer::timeout, &app, [&, step, timer, baselineRss, baselineThreads, baselineFds, views, cycleLimit]() {
            QObject *root = engine.rootObjects().value(0);
            if (!root || *step >= cycleLimit + 60) {
                timer->stop();
                const qint64 rss = readSelfStatusField(QStringLiteral("VmRSS"));
                const qint64 threads = readSelfStatusField(QStringLiteral("Threads"));
                const int fds = countSelfFds();
                const qint64 growthKb = rss - *baselineRss;
                qInfo() << "[TEST-PAGE-CYCLE] cycles=" << cycleLimit
                        << "rss_before_kb=" << *baselineRss << "rss_after_kb=" << rss
                        << "growth_kb=" << growthKb
                        << "threads_before=" << *baselineThreads << "threads_after=" << threads
                        << "fds_before=" << *baselineFds << "fds_after=" << fds;
                const bool ok = growthKb < 120 * 1024 && threads < 200 && fds < 400;
                qInfo() << "[TEST-PAGE-CYCLE] result=" << (ok ? "PASS" : "FAIL");
                app.exit(ok ? 0 : 6);
                return;
            }
            if (*step == 60) {
                // 页面首次加载会产生一次性 QML 缓存分配；基线从预热后开始，
                // 这样测到的是持续切换的稳态增长，而不是首次实例化。
                *baselineRss = readSelfStatusField(QStringLiteral("VmRSS"));
                *baselineThreads = readSelfStatusField(QStringLiteral("Threads"));
                *baselineFds = countSelfFds();
            }
            if (*step % 60 == 0)
                qInfo() << "[TEST-PAGE-CYCLE] progress step=" << *step
                        << "rss_kb=" << readSelfStatusField(QStringLiteral("VmRSS"));
            const QString view = views.at((*step) % views.size());
            QVariantMap params;
            QVariantMap options;
            QMetaObject::invokeMethod(root, "navigateToView",
                                      Q_ARG(QVariant, QVariant(view)),
                                      Q_ARG(QVariant, QVariant(params)),
                                      Q_ARG(QVariant, QVariant(options)));
            ++(*step);
        });
        timer->start();
    }

    if (app.arguments().contains(QStringLiteral("--test-browser-freeze"))) {
        QTimer::singleShot(800, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root)
                QMetaObject::invokeMethod(root, "openBrowser",
                                          Q_ARG(QVariant, QVariant(QStringLiteral("https://example.com"))));
        });
        QTimer::singleShot(2600, [&]() {
            QObject *browser = engine.rootContext()
                    ->contextProperty(QStringLiteral("NativeBrowserService")).value<QObject *>();
            if (!browser) return;
            QMetaObject::invokeMethod(browser, "openTab",
                                      Q_ARG(QString, QStringLiteral("https://example.com")),
                                      Q_ARG(bool, false));
            QMetaObject::invokeMethod(browser, "openTab",
                                      Q_ARG(QString, QStringLiteral("https://example.com")),
                                      Q_ARG(bool, true));
        });
        QTimer::singleShot(8000, [&]() {
            QObject *root = engine.rootObjects().value(0);
            int total = 0, frozen = 0, active = 0;
            std::function<void(QQuickItem *)> visit = [&](QQuickItem *item) {
                if (!item) return;
                const QVariant lifecycle = item->property("webLifecycleState");
                if (lifecycle.isValid()) {
                    ++total;
                    const bool suspended = item->property("suspended").toBool();
                    const bool shouldFreeze = item->property("shouldFreeze").toBool();
                    const bool audible = item->property("recentlyAudible").toBool();
                    const int state = lifecycle.toInt();
                    qInfo() << "[TEST-BROWSER-FREEZE] suspended=" << suspended
                            << "shouldFreeze=" << shouldFreeze
                            << "audible=" << audible
                            << "lifecycle=" << state;
                    if (suspended && state == 1) ++frozen;
                    if (!suspended && state == 0) ++active;
                }
                for (QQuickItem *child : item->childItems())
                    visit(child);
            };
            if (auto *window = qobject_cast<QQuickWindow *>(root))
                visit(window->contentItem());
            const bool ok = total >= 2 && frozen >= 1 && active >= 1;
            qInfo() << "[TEST-BROWSER-FREEZE] total=" << total
                    << "frozen=" << frozen << "active=" << active
                    << "result=" << (ok ? "PASS" : "FAIL");
            app.exit(ok ? 0 : 5);
        });
    }

    if (app.arguments().contains(QStringLiteral("--test-media-cancel"))) {
        auto *deadline = new QTimer(&app);
        deadline->setSingleShot(true);
        deadline->setInterval(8000);
        QObject::connect(deadline, &QTimer::timeout, &app, [&]() {
            qCritical() << "[TEST-MEDIA-CANCEL] TIMEOUT";
            app.exit(4);
        });
        QObject::connect(&mediaEngine, &MediaEngine::scanCancelled, &app, [&, deadline]() {
            deadline->stop();
            qInfo() << "[TEST-MEDIA-CANCEL] result=PASS";
            app.exit(0);
        });
        deadline->start();
        QTimer::singleShot(200, [&]() {
            mediaEngine.scanAll();
            mediaEngine.cancelScan();
        });
    }

    if (app.arguments().contains(QStringLiteral("--test-media-library"))) {
        auto scanObserved = std::make_shared<bool>(false);
        auto *heartbeat = new QTimer(&app);
        heartbeat->setInterval(50);
        auto *lastBeat = new qint64(QDateTime::currentMSecsSinceEpoch());
        auto *maxGap = new qint64(0);
        QObject::connect(heartbeat, &QTimer::timeout, &app, [lastBeat, maxGap]() {
            const qint64 now = QDateTime::currentMSecsSinceEpoch();
            *maxGap = qMax(*maxGap, now - *lastBeat);
            *lastBeat = now;
        });
        auto *deadline = new QTimer(&app);
        deadline->setSingleShot(true);
        deadline->setInterval(25000);
        QObject::connect(deadline, &QTimer::timeout, &app, [&]() {
            qCritical() << "[TEST-MEDIA-LIBRARY] TIMEOUT";
            app.exit(4);
        });
        QObject::connect(&mediaEngine, &MediaEngine::mediaListChanged, &app,
                         [&, scanObserved, deadline, heartbeat, maxGap]() {
            *scanObserved = true;
            deadline->stop();
            heartbeat->stop();
            const QVariantList items = mediaEngine.mediaList();
            qInfo() << "[TEST-MEDIA-LIBRARY] ui_max_gap_ms=" << *maxGap;
            qInfo() << "[TEST-MEDIA-LIBRARY] count=" << items.size();
            for (const QVariant &entry : items) {
                const QVariantMap item = entry.toMap();
                qInfo() << "[TEST-MEDIA-LIBRARY] title=" << item.value(QStringLiteral("title")).toString()
                        << "rating=" << item.value(QStringLiteral("rating")).toDouble()
                        << "source=" << item.value(QStringLiteral("ratingSource")).toString()
                        << "path=" << item.value(QStringLiteral("filePath")).toString();
            }
            app.exit(0);
        });
        // 先让 QML 首帧与初始页面实例化完成，再开始测量“扫描期间”的 UI 心跳。
        // 冷启动耗时由 perf baseline 单独覆盖；混在一起会把首帧渲染误判为
        // 媒体扫描阻塞 GUI（Qt 6.12/Arch 冷启动约 0.8–1.1s）。
        QTimer::singleShot(1500, &app, [&, heartbeat, lastBeat, maxGap, deadline]() {
            *lastBeat = QDateTime::currentMSecsSinceEpoch();
            *maxGap = 0;
            heartbeat->start();
            deadline->start();
            mediaEngine.scanAll();
        });
    }

    if (app.arguments().contains(QStringLiteral("--test-system-admin"))) {
        QTimer::singleShot(2200, &app, [&app, &engine]() {
            QObject *svc = engine.rootContext()
                    ->contextProperty(QStringLiteral("NativeSystemAdmin")).value<QObject *>();
            if (!svc) {
                qCritical() << "[TEST-SYSADMIN] NativeSystemAdmin missing";
                app.exit(2);
                return;
            }
            QMetaObject::invokeMethod(svc, "refresh");
            QTimer::singleShot(3500, &app, [&app, svc]() {
                const QVariantList devices = svc->property("devices").toList();
                const QVariantList repos = svc->property("repositories").toList();
                const QVariantList mirrors = svc->property("mirrors").toList();
                const QString platform = svc->property("platform").toString();
                const QString secureBoot = svc->property("secureBoot").toString();
                const QString adminSvc = svc->property("adminServiceAvailable").toBool()
                        ? QStringLiteral("yes") : QStringLiteral("no");
                int recommended = 0;
                for (const QVariant &value : devices) {
                    const QVariantList options = value.toMap()
                            .value(QStringLiteral("options")).toList();
                    for (const QVariant &optionValue : options) {
                        const QVariantMap option = optionValue.toMap();
                        if (option.value(QStringLiteral("recommended")).toBool()
                            && !option.value(QStringLiteral("installed")).toBool())
                            ++recommended;
                    }
                }
                qInfo() << "[TEST-SYSADMIN] devices=" << devices.size()
                        << "repos=" << repos.size()
                        << "mirrors=" << mirrors.size()
                        << "recommended=" << recommended
                        << "platform=" << platform
                        << "secureBoot=" << secureBoot
                        << "adminServiceAvailable=" << adminSvc;
                const bool ok = !devices.isEmpty() && !repos.isEmpty();
                app.exit(ok ? 0 : 3);
            });
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-driver-manager"))
        || app.arguments().contains(QStringLiteral("--screenshot-repository-manager"))) {
        const bool driver = app.arguments().contains(QStringLiteral("--screenshot-driver-manager"));
        QTimer::singleShot(1800, &app, [&app, &engine, driver]() {
            QObject *root = engine.rootObjects().value(0);
            if (!root) { app.exit(2); return; }
            QMetaObject::invokeMethod(root, "showSettings");
            QTimer::singleShot(900, &app, [&app, &engine, root, driver]() {
                QObject *settings = root->property("settingsPage").value<QObject *>();
                if (!settings) { app.exit(2); return; }
                QMetaObject::invokeMethod(settings,
                                          driver ? "openDriverPanel" : "openRepositoryPanel");
                QTimer::singleShot(2600, &app, [&app, &engine, driver]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow *>(engine.rootObjects().value(0));
                    if (win) {
                        const QImage img = win->grabWindow();
                        saveScreenshot(img, driver ? QStringLiteral("driver_manager_screenshot.png")
                                                   : QStringLiteral("repository_manager_screenshot.png"));
                    }
                    app.quit();
                });
            });
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-home"))) {
        const int delay = qEnvironmentVariableIsSet("AETHERIS_SCREENSHOT_DELAY_MS")
            ? qEnvironmentVariableIntValue("AETHERIS_SCREENSHOT_DELAY_MS") : 1200;
        QTimer::singleShot(delay, [&]() {
            QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
            if (win) {
                QImage img = win->grabWindow();
                saveScreenshot(img, QStringLiteral("home_cxx_screenshot.png"));
            }
            app.quit();
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-home-index1"))) {
        QTimer::singleShot(1000, [&]() {
            gamepadManager.simulateButton("RIGHT");
            QTimer::singleShot(600, [&]() {
                QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                if (win) {
                    QImage img = win->grabWindow();
                    saveScreenshot(img, QStringLiteral("home_index1_screenshot.png"));
                }
                app.quit();
            });
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-media"))) {
        QTimer::singleShot(1200, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                QMetaObject::invokeMethod(root, "showMediaCenter");
                QTimer::singleShot(800, [&]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                    if (win) {
                        QImage img = win->grabWindow();
                        saveScreenshot(img, QStringLiteral("media_cxx_screenshot.png"));
                    }
                    app.quit();
                });
            }
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-player"))) {
        QTimer::singleShot(1200, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                QMetaObject::invokeMethod(root, "showPlayer");
                QTimer::singleShot(800, [&]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                    if (win) {
                        QImage img = win->grabWindow();
                        saveScreenshot(img, QStringLiteral("player_cxx_screenshot.png"));
                    }
                    app.quit();
                });
            }
        });
    }

    // 开发者验证：直接使用桌面示例视频走真实 libmpv 播放链路并截取播放器画面
    if (app.arguments().contains(QStringLiteral("--screenshot-player-demo"))) {
        QTimer::singleShot(1200, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (!root)
                return;

            QVariantMap demoItem;
            demoItem[QStringLiteral("title")] = QStringLiteral("桌面示例视频");
            demoItem[QStringLiteral("description")] = QStringLiteral("Aetheris libmpv OpenGL 播放链路验证");
            demoItem[QStringLiteral("filePath")] = QStandardPaths::writableLocation(QStandardPaths::DesktopLocation)
                    + QStringLiteral("/33937818850-1-192.mp4");
            demoItem[QStringLiteral("poster")] = QStringLiteral("qrc:/Aetheris/assets/wallpapers/default_wallpaper.jpg");
            demoItem[QStringLiteral("resolution")] = QStringLiteral("960×720");
            demoItem[QStringLiteral("audio")] = QStringLiteral("AAC 立体声");
            demoItem[QStringLiteral("durationSec")] = 133;
            demoItem[QStringLiteral("watchedSec")] = 0;

            QObject *mediaServiceObject = root->property("mediaService").value<QObject *>();
            if (mediaServiceObject) {
                QMetaObject::invokeMethod(mediaServiceObject, "playMedia",
                                          Q_ARG(QVariant, QVariant::fromValue(demoItem)));
            }

            QTimer::singleShot(3800, [&]() {
                // 暂停以获得稳定可信的验证截图，避免 GL 抓帧与视频刷新竞态
                mediaEngine.togglePlayPause();

                QObject *rootObject = engine.rootObjects().value(0);
                if (rootObject) {
                    QObject *playerObject = rootObject->property("videoPlayerPage").value<QObject *>();
                    if (playerObject)
                        QMetaObject::invokeMethod(playerObject, "wakeOsd");
                }

                QTimer::singleShot(2000, [&]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                    if (win) {
                        QImage img = win->grabWindow();
                        saveScreenshot(img, QStringLiteral("player_demo_screenshot.png"));
                    }
                    app.quit();
                });
            });
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-settings-media"))) {
        QTimer::singleShot(1000, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                QMetaObject::invokeMethod(root, "showSettings");
                QTimer::singleShot(400, [&, root]() {
                    gamepadManager.simulateButton("DOWN");
                    gamepadManager.simulateButton("DOWN");
                    gamepadManager.simulateButton("DOWN");
                    QTimer::singleShot(800, [&]() {
                        QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                        if (win) {
                            QImage img = win->grabWindow();
                            saveScreenshot(img, QStringLiteral("settings_media_screenshot.png"));
                        }
                        app.quit();
                    });
                });
            }
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-drawer"))) {
        QTimer::singleShot(1200, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                QMetaObject::invokeMethod(root, "showDrawer");
                QTimer::singleShot(800, [&]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                    if (win) {
                        QImage img = win->grabWindow();
                        saveScreenshot(img, QStringLiteral("drawer_cxx_screenshot.png"));
                    }
                    app.quit();
                });
            }
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-drawer-scroll"))) {
        QTimer::singleShot(1000, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                QMetaObject::invokeMethod(root, "showDrawer");
                QTimer::singleShot(500, [&, root]() {
                    for (int i = 0; i < 4; ++i) {
                        gamepadManager.simulateButton("DOWN");
                    }
                    QTimer::singleShot(700, [&]() {
                        QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                        if (win) {
                            QImage img = win->grabWindow();
                            saveScreenshot(img, QStringLiteral("drawer_scrolled_screenshot.png"));
                        }
                        app.quit();
                    });
                });
            }
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-music"))) {
        QTimer::singleShot(1200, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                QMetaObject::invokeMethod(root, "showMusic");
                QTimer::singleShot(1000, [&]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                    if (win) {
                        QImage img = win->grabWindow();
                        saveScreenshot(img, QStringLiteral("music_local_screenshot.png"));
                    }
                    app.quit();
                });
            }
        });
    }

    if (app.arguments().contains(QStringLiteral("--screenshot-image"))) {
        QTimer::singleShot(1200, [&]() {
            QObject *root = engine.rootObjects().value(0);
            if (root) {
                const QString samplePath = QDir(QStringLiteral("assets/wallpapers/default_wallpaper.jpg")).exists()
                    ? QFileInfo(QStringLiteral("assets/wallpapers/default_wallpaper.jpg")).absoluteFilePath()
                    : QStringLiteral("qrc:/Aetheris/assets/wallpapers/default_wallpaper.jpg");
                QMetaObject::invokeMethod(root, "showImageViewer",
                                          Q_ARG(QVariant, QVariant::fromValue(samplePath)),
                                          Q_ARG(QVariant, QVariant::fromValue(QVariantList())));
                QTimer::singleShot(1000, [&]() {
                    QQuickWindow *win = qobject_cast<QQuickWindow*>(engine.rootObjects().value(0));
                    if (win) {
                        QImage img = win->grabWindow();
                        saveScreenshot(img, QStringLiteral("image_viewer_screenshot.png"));
                    }
                    app.quit();
                });
            }
        });
    }
}

} // namespace CliTestRunner

