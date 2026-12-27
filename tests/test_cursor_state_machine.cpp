#include "src/app_manager.h"
#include "src/gamepad_manager.h"
#include "src/input_mode_controller.h"

#include <QCursor>
#include <QDateTime>
#include <QGuiApplication>
#include <QSignalSpy>
#include <QTest>
#include <QThread>

class CursorStateMachineTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase()
    {
        qputenv("AETHERIS_DISABLE_INPUT_DAEMON", "1");
        qputenv("AETHERIS_DISABLE_LAYER_SHELL", "1");
    }

    void thirdPartyToTaskSwitcherHidesCursor()
    {
        AppManager appMgr;
        GamepadManager gpMgr;
        InputModeController ctrl(&appMgr, &gpMgr);
        ctrl.startMonitoring();

        // Enter third-party app -> cursor owned by external app (visible, no BlankCursor override).
        ctrl.simulateExternalApp(QStringLiteral("firefox"), QStringLiteral("Firefox"));
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("external_app"));
        QVERIFY(ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() == nullptr);

        // 1) Third-party app -> TaskSwitcher: cursor must be hidden immediately.
        ctrl.setTaskSwitcherOpen(true);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("hidden"));
        QVERIFY(!ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() != nullptr);
        QCOMPARE(QGuiApplication::overrideCursor()->shape(), Qt::BlankCursor);
    }

    void thirdPartyToHomeHidesCursor()
    {
        AppManager appMgr;
        GamepadManager gpMgr;
        InputModeController ctrl(&appMgr, &gpMgr);
        ctrl.startMonitoring();

        ctrl.simulateExternalApp(QStringLiteral("vlc"), QStringLiteral("VLC"));
        QVERIFY(ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() == nullptr);

        // 2) Third-party app -> Home: cursor hidden immediately, external app cleared.
        ctrl.returnToShell();
        QVERIFY(!ctrl.hasExternalApp());
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("hidden"));
        QVERIFY(!ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() != nullptr);
        QCOMPARE(QGuiApplication::overrideCursor()->shape(), Qt::BlankCursor);
    }

    void taskSwitcherToHomeDismissesOverlayWithoutFlashingApp()
    {
        AppManager appMgr;
        GamepadManager gpMgr;
        InputModeController ctrl(&appMgr, &gpMgr);
        ctrl.startMonitoring();

        ctrl.simulateExternalApp(QStringLiteral("chromium"), QStringLiteral("Chromium"));
        ctrl.setTaskSwitcherOpen(true);
        QVERIFY(ctrl.taskSwitcherOpen());
        QVERIFY(!ctrl.cursorVisible());

        QSignalSpy dismissedSpy(&ctrl, &InputModeController::shellOverlaysDismissed);
        QSignalSpy lowerSpy(&ctrl, &InputModeController::lowerShellRequested);

        // 3) TaskSwitcher -> Home: closes overlay cleanly, never re-activates external app, cursor stays hidden.
        ctrl.returnToShell();
        QVERIFY(!ctrl.taskSwitcherOpen());
        QVERIFY(!ctrl.hasExternalApp());
        QCOMPARE(dismissedSpy.count(), 1);
        QCOMPARE(lowerSpy.count(), 0);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("hidden"));
        QVERIFY(!ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() != nullptr);
        QCOMPARE(QGuiApplication::overrideCursor()->shape(), Qt::BlankCursor);
    }

    void syntheticEnterSuppressedAndRealMoveWakesCursor()
    {
        AppManager appMgr;
        GamepadManager gpMgr;
        InputModeController ctrl(&appMgr, &gpMgr);
        ctrl.startMonitoring();

        ctrl.simulateExternalApp(QStringLiteral("mpv"), QStringLiteral("mpv"));
        ctrl.setTaskSwitcherOpen(true);
        QVERIFY(!ctrl.cursorVisible());

        // Compositor emits synthetic Enter + near-zero move right after overlay maps.
        ctrl.notePointerEnter(500, 500);
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        QVERIFY(ctrl.shouldSuppressSyntheticMouseMove(500, 500, now));
        QVERIFY(ctrl.shouldSuppressSyntheticMouseMove(503, 501, now + 50));
        ctrl.handleRealPointerMotion(500, 500);
        QVERIFY(!ctrl.cursorVisible());

        // Wait past transition suppression window (260ms) and jitter window (500ms).
        QTest::qWait(320);
        // Real physical mouse movement wakes cursor and restores overrideCursor.
        ctrl.handleRealPointerMotion(560, 540);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("visible_mouse"));
        QVERIFY(ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() == nullptr);

        // 4) Controller takeover immediately re-hides cursor.
        gpMgr.simulateButton(QStringLiteral("RIGHT"));
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("hidden"));
        QVERIFY(!ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() != nullptr);
        QCOMPARE(QGuiApplication::overrideCursor()->shape(), Qt::BlankCursor);
    }

    void joystickFallbackKeepsCursorAndExternalAppRestoresCursor()
    {
        AppManager appMgr;
        GamepadManager gpMgr;
        InputModeController ctrl(&appMgr, &gpMgr);
        ctrl.startMonitoring();

        // Explicit joystick fallback mode keeps cursor visible in Shell.
        ctrl.setJoystickCursorFallback(true);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("visible_fallback"));
        QVERIFY(ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() == nullptr);

        ctrl.setTaskSwitcherOpen(true);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("visible_fallback"));
        QVERIFY(ctrl.cursorVisible());

        gpMgr.simulateButton(QStringLiteral("LEFT"));
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("visible_fallback"));
        QVERIFY(ctrl.cursorVisible());

        // Disable fallback -> cursor immediately hides.
        ctrl.setJoystickCursorFallback(false);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("hidden"));
        QVERIFY(!ctrl.cursorVisible());

        // Return to external app (TaskSwitcher closed while external app active) -> cursor restored.
        ctrl.simulateExternalApp(QStringLiteral("kitty"), QStringLiteral("Kitty"));
        ctrl.setTaskSwitcherOpen(false);
        QCOMPARE(ctrl.cursorVisibilityState(), QStringLiteral("external_app"));
        QVERIFY(ctrl.cursorVisible());
        QVERIFY(QGuiApplication::overrideCursor() == nullptr);
    }
};

QTEST_MAIN(CursorStateMachineTest)
#include "test_cursor_state_machine.moc"
