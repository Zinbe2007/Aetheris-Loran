// =============================================================================
// Aetheris 观澜 · Loran - 应用库展示过滤回归测试
// =============================================================================
// 目标：
// 1. 开发/调试/终端/系统管理/外部播放器不得出现在应用库；
// 2. 被隐藏的条目仍必须能通过 desktop id 解析，保证 launchDesktopId() 与
//    文件关联不被破坏；
// 3. 可见条目必须仍可通过 getAppInfo() 找到。
// 不依赖图形会话，可在干净 VM/CI 中运行。
// =============================================================================

#include "../src/app_manager.h"

#include <QCoreApplication>
#include <QDebug>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QSet>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QTimer>

#include <cstdio>

namespace {

bool hasCategory(const QString &categories, const QString &token)
{
    const QStringList parts = categories.split(QLatin1Char(';'), Qt::SkipEmptyParts);
    for (const QString &part : parts) {
        if (part.trimmed().compare(token, Qt::CaseInsensitive) == 0)
            return true;
    }
    return false;
}

QString desktopPath(const QString &desktopId)
{
    const QStringList roots = {
        QStringLiteral("/usr/share/applications/"),
        QStringLiteral("/var/lib/flatpak/exports/share/applications/"),
        QStringLiteral("/var/lib/snapd/desktop/applications/")
    };
    for (const QString &root : roots) {
        const QString path = root + desktopId;
        if (QFile::exists(path))
            return path;
    }
    return QString();
}

} // namespace

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);
    std::fprintf(stderr, "[TEST] app_library start\n");

    const bool fixtures = qEnvironmentVariableIsSet("AETHERIS_TEST_APP_FIXTURES");
    const QString probeId = QStringLiteral("aetheris-hidden-probe.desktop");
    const QString probePath = QDir::homePath()
            + QStringLiteral("/.local/share/applications/") + probeId;
    if (fixtures) {
        QDir().mkpath(QFileInfo(probePath).absolutePath());
        QFile probe(probePath);
        if (probe.open(QIODevice::WriteOnly | QIODevice::Truncate | QIODevice::Text)) {
            probe.write("[Desktop Entry]\nType=Application\n"
                        "Name=Aetheris Hidden Probe\nExec=/bin/sleep 5\n"
                        "Categories=Development;IDE;\n");
            probe.close();
        }
    }

    AppManager manager;
    const QVariantList visible = manager.installedApps();
    QSet<QString> visibleIds;
    for (const QVariant &value : visible)
        visibleIds.insert(value.toMap().value(QStringLiteral("appId")).toString());

    int failures = 0;
    const QStringList forbiddenCategories = {
        QStringLiteral("Development"),
        QStringLiteral("Debugger"),
        QStringLiteral("IDE"),
        QStringLiteral("TerminalEmulator"),
        QStringLiteral("TextEditor"),
        QStringLiteral("Monitor"),
        QStringLiteral("Filesystem"),
        QStringLiteral("Settings"),
        QStringLiteral("PackageManager"),
        QStringLiteral("Emulator"),
        QStringLiteral("Network"),
        QStringLiteral("System")
    };

    for (const QVariant &value : visible) {
        const QVariantMap entry = value.toMap();
        const QString appId = entry.value(QStringLiteral("appId")).toString();
        const QString categories = entry.value(QStringLiteral("categories")).toString();
        const QString exec = entry.value(QStringLiteral("exec")).toString();

        if (appId == QStringLiteral("aetheris.desktop")
                || appId == QStringLiteral("aetheris-loran.desktop")
                || appId == QStringLiteral("qv4l2.desktop")
                || appId == QStringLiteral("qvidcap.desktop")) {
            qCritical() << "[FAIL] forbidden entry visible:" << appId;
            ++failures;
        }

        const bool extensionVisible = hasCategory(categories, QStringLiteral("Game"))
                || hasCategory(categories, QStringLiteral("Education"))
                || appId == QStringLiteral("kodi.desktop")
                || appId == QStringLiteral("org.xbmc.kodi.desktop")
                || appId == QStringLiteral("org.kde.kdeconnect.app.desktop");

        if (!extensionVisible) {
            for (const QString &token : forbiddenCategories) {
                if (hasCategory(categories, token)) {
                    qCritical() << "[FAIL] hidden category visible:" << appId << token;
                    ++failures;
                }
            }

            if (hasCategory(categories, QStringLiteral("AudioVideo"))
                    && appId != QStringLiteral("mpv.desktop")) {
                qCritical() << "[FAIL] duplicate external player visible:" << appId;
                ++failures;
            }
        }

        if (manager.getAppInfo(appId).isEmpty()) {
            qCritical() << "[FAIL] visible entry has no launch mapping:" << appId;
            ++failures;
        }

        if (exec.trimmed().isEmpty()) {
            qCritical() << "[FAIL] visible entry has empty exec:" << appId;
            ++failures;
        }
    }

    // 合成 desktop 文件夹具：验证扩展应用不会被分类规则误隐藏。
    if (fixtures) {
        const QStringList expectedVisible = {
            QStringLiteral("kodi.desktop"),
            QStringLiteral("steam.desktop"),
            QStringLiteral("scratch.desktop"),
            QStringLiteral("org.kde.kdeconnect.app.desktop")
        };
        for (const QString &desktopId : expectedVisible) {
            if (!visibleIds.contains(desktopId)) {
                qCritical() << "[FAIL] extension wrongly hidden:" << desktopId;
                ++failures;
            } else {
                qInfo() << "[PASS] extension visible:" << desktopId;
            }
        }
        const QStringList expectedHidden = {
            QStringLiteral("hidden-ide.desktop"),
            QStringLiteral("kdeconnect-sms.desktop")
        };
        for (const QString &desktopId : expectedHidden) {
            if (visibleIds.contains(desktopId)) {
                qCritical() << "[FAIL] desktop/system entry wrongly visible:" << desktopId;
                ++failures;
            } else {
                qInfo() << "[PASS] desktop/system entry hidden:" << desktopId;
            }
        }
    }

    // 被隐藏的条目仍要能被 launchDesktopId() 找到，并能真实拉起进程。
    if (fixtures && !manager.getAppInfo(probeId).isEmpty()) {
        bool started = false;
        QEventLoop loop;
        QObject::connect(&manager, &AppManager::appStarted,
                         &loop, [&started, &loop](const QString &, const QString &) {
            started = true;
            loop.quit();
        });
        QTimer::singleShot(3000, &loop, &QEventLoop::quit);
        const bool launched = manager.launchDesktopId(probeId);
        if (!started)
            loop.exec();
        if (!launched || !started) {
            std::fprintf(stderr, "[FAIL] hidden entry failed to launch via launchDesktopId\n");
            ++failures;
        } else {
            std::fprintf(stderr, "[PASS] hidden entry launched via launchDesktopId\n");
        }
        manager.terminateCurrentApp();
    }

    // 被隐藏的条目仍要能被 launchDesktopId()/getAppInfo() 找到。
    const QStringList hiddenIds = {
        QStringLiteral("aetheris.desktop"),
        QStringLiteral("qv4l2.desktop"),
        QStringLiteral("qvidcap.desktop")
    };
    for (const QString &desktopId : hiddenIds) {
        if (desktopPath(desktopId).isEmpty())
            continue;
        if (manager.getAppInfo(desktopId).isEmpty()) {
            qCritical() << "[FAIL] hidden entry lost launch mapping:" << desktopId;
            ++failures;
        } else {
            qInfo() << "[PASS] hidden entry remains launchable:" << desktopId;
        }
    }

    if (manager.totalAppsCount() != int(visible.size()) + manager.hiddenAppsCount()) {
        std::fprintf(stderr, "[FAIL] total=%d != visible=%d + hidden=%d\n",
                     manager.totalAppsCount(), int(visible.size()), manager.hiddenAppsCount());
        ++failures;
    }
    std::fprintf(stderr, "[RESULT] visible=%d hidden=%d total=%d failures=%d\n",
                 int(visible.size()), manager.hiddenAppsCount(),
                 manager.totalAppsCount(), failures);
    qInfo() << "[RESULT] visible=" << visible.size()
            << "hidden=" << manager.hiddenAppsCount()
            << "failures=" << failures;

    if (fixtures)
        QFile::remove(probePath);

    return failures == 0 ? 0 : 1;
}
