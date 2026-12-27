#pragma once

#include <QObject>
#include <QProcess>
#include <QString>
#include <QStringList>
#include <QVariantList>

// =============================================================================
// Aetheris 观澜 · Loran - 终端转发桥 (TerminalSession)
// =============================================================================
// 全部 PTY、会话生命周期、UTF-8 流式解码、ANSI/VT100 解析与回滚缓冲均位于
// 纯 Rust 守护进程 `aetheris-terminal-daemon`（零 Qt/QML 依赖）。
// 本类仅负责按需拉起/销毁该守护进程，并将 JSON Lines 快照转发给 QML。
// =============================================================================

class TerminalSession : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool running READ running NOTIFY runningChanged)
    Q_PROPERTY(int childPid READ childPid NOTIFY runningChanged)
    Q_PROPERTY(QString currentUser READ currentUser NOTIFY runningChanged)
    Q_PROPERTY(QString title READ title NOTIFY snapshotUpdated)
    Q_PROPERTY(int cols READ cols NOTIFY snapshotUpdated)
    Q_PROPERTY(int rows READ rows NOTIFY snapshotUpdated)
    Q_PROPERTY(int cursorRow READ cursorRow NOTIFY snapshotUpdated)
    Q_PROPERTY(int cursorCol READ cursorCol NOTIFY snapshotUpdated)
    Q_PROPERTY(bool cursorVisible READ cursorVisible NOTIFY snapshotUpdated)
    Q_PROPERTY(int scrollOffset READ scrollOffset NOTIFY snapshotUpdated)
    Q_PROPERTY(int maxScroll READ maxScroll NOTIFY snapshotUpdated)
    Q_PROPERTY(bool altScreen READ altScreen NOTIFY snapshotUpdated)
    Q_PROPERTY(QVariantList lines READ lines NOTIFY snapshotUpdated)
    Q_PROPERTY(QStringList plainLines READ plainLines NOTIFY snapshotUpdated)
    Q_PROPERTY(QString lastError READ lastError NOTIFY errorOccurred)

public:
    explicit TerminalSession(QObject *parent = nullptr);
    ~TerminalSession() override;

    bool running() const { return m_running; }
    int childPid() const { return m_childPid; }
    QString currentUser() const { return m_currentUser; }
    QString title() const { return m_title; }
    int cols() const { return m_cols; }
    int rows() const { return m_rows; }
    int cursorRow() const { return m_cursorRow; }
    int cursorCol() const { return m_cursorCol; }
    bool cursorVisible() const { return m_cursorVisible; }
    int scrollOffset() const { return m_scrollOffset; }
    int maxScroll() const { return m_maxScroll; }
    bool altScreen() const { return m_altScreen; }
    QVariantList lines() const { return m_lines; }
    QStringList plainLines() const { return m_plainLines; }
    QString lastError() const { return m_lastError; }

    Q_INVOKABLE bool start(int cols = 96, int rows = 28, const QString &cwd = QString());
    Q_INVOKABLE void stop();
    Q_INVOKABLE void sendText(const QString &text);
    Q_INVOKABLE void sendKey(const QString &keyName);
    Q_INVOKABLE void sendSignal(const QString &sigName);
    Q_INVOKABLE void resize(int cols, int rows);
    Q_INVOKABLE void scrollBy(int delta);
    Q_INVOKABLE void scrollToBottom();
    Q_INVOKABLE void requestSnapshot();

signals:
    void runningChanged();
    void snapshotUpdated();
    void sessionExited(int exitCode);
    void errorOccurred(const QString &message);

private:
    QString locateDaemonBinary() const;
    void sendCommand(const QJsonObject &cmd);
    void onReadyRead();
    void onDaemonFinished(int exitCode, QProcess::ExitStatus status);
    void handleMessage(const QJsonObject &obj);

    QProcess *m_daemon = nullptr;
    QByteArray m_readBuffer;
    bool m_stopping = false;
    bool m_running = false;
    int m_childPid = -1;
    QString m_currentUser;
    QString m_title = QStringLiteral("终端");
    int m_cols = 96;
    int m_rows = 28;
    int m_cursorRow = 0;
    int m_cursorCol = 0;
    bool m_cursorVisible = true;
    int m_scrollOffset = 0;
    int m_maxScroll = 0;
    bool m_altScreen = false;
    QVariantList m_lines;
    QStringList m_plainLines;
    QString m_lastError;
};
