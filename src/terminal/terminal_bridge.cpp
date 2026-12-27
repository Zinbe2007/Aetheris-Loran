#include "terminal_bridge.h"

#include <QCoreApplication>
#include <QDebug>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>

TerminalSession::TerminalSession(QObject *parent)
    : QObject(parent)
{
}

TerminalSession::~TerminalSession()
{
    stop();
}

QString TerminalSession::locateDaemonBinary() const
{
    const QString envBin = qEnvironmentVariable("AETHERIS_TERMINAL_DAEMON_BIN").trimmed();
    if (!envBin.isEmpty() && QFileInfo::exists(envBin) && QFileInfo(envBin).isExecutable())
        return envBin;

    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList candidates = {
        appDir + QStringLiteral("/aetheris-terminal-daemon"),
        QStandardPaths::findExecutable(QStringLiteral("aetheris-terminal-daemon")),
        appDir + QStringLiteral("/../target/release/aetheris-terminal-daemon"),
        appDir + QStringLiteral("/../target/debug/aetheris-terminal-daemon"),
    };
    for (const QString &path : candidates) {
        if (!path.isEmpty() && QFileInfo::exists(path) && QFileInfo(path).isExecutable())
            return path;
    }
    return QString();
}

bool TerminalSession::start(int cols, int rows, const QString &cwd)
{
    stop();
    m_stopping = false;
    m_lastError.clear();

    const QString binary = locateDaemonBinary();
    if (binary.isEmpty()) {
        m_lastError = QStringLiteral("未找到纯 Rust 终端后端 aetheris-terminal-daemon");
        qWarning() << "[Aetheris Terminal]" << m_lastError;
        emit errorOccurred(m_lastError);
        return false;
    }

    m_daemon = new QProcess(this);
    m_daemon->setProgram(binary);
    m_daemon->setProcessChannelMode(QProcess::SeparateChannels);
    connect(m_daemon, &QProcess::readyReadStandardOutput,
            this, &TerminalSession::onReadyRead);
    connect(m_daemon, &QProcess::readyReadStandardError, this, [this]() {
        const QString err = QString::fromUtf8(m_daemon->readAllStandardError()).trimmed();
        if (!err.isEmpty())
            qInfo().noquote() << "[aetheris-terminal-daemon]" << err;
    });
    connect(m_daemon, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &TerminalSession::onDaemonFinished);

    m_daemon->start();
    if (!m_daemon->waitForStarted(800)) {
        m_lastError = QStringLiteral("启动终端后端失败：%1").arg(m_daemon->errorString());
        qWarning() << "[Aetheris Terminal]" << m_lastError;
        emit errorOccurred(m_lastError);
        m_daemon->deleteLater();
        m_daemon = nullptr;
        return false;
    }

    QJsonObject spawnCmd{
        {QStringLiteral("cmd"), QStringLiteral("spawn")},
        {QStringLiteral("cols"), qMax(10, cols)},
        {QStringLiteral("rows"), qMax(4, rows)},
    };
    if (!cwd.trimmed().isEmpty())
        spawnCmd.insert(QStringLiteral("cwd"), cwd.trimmed());

    sendCommand(spawnCmd);
    return true;
}

void TerminalSession::stop()
{
    if (m_stopping)
        return;
    m_stopping = true;

    if (m_daemon) {
        if (m_daemon->state() == QProcess::Running) {
            sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("shutdown")}});
            m_daemon->closeWriteChannel();
            if (!m_daemon->waitForFinished(700)) {
                m_daemon->terminate();
                if (!m_daemon->waitForFinished(400)) {
                    m_daemon->kill();
                    m_daemon->waitForFinished(300);
                }
            }
        }
        m_daemon->disconnect(this);
        delete m_daemon;
        m_daemon = nullptr;
    }

    m_readBuffer.clear();
    const bool wasRunning = m_running || m_childPid > 0;
    m_running = false;
    m_childPid = -1;
    if (wasRunning)
        emit runningChanged();
}

void TerminalSession::sendCommand(const QJsonObject &cmd)
{
    if (!m_daemon || m_daemon->state() != QProcess::Running)
        return;
    QByteArray line = QJsonDocument(cmd).toJson(QJsonDocument::Compact);
    line.append('\n');
    m_daemon->write(line);
}

void TerminalSession::sendText(const QString &text)
{
    if (text.isEmpty())
        return;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("write")},
        {QStringLiteral("data"), text},
    });
}

void TerminalSession::sendKey(const QString &keyName)
{
    const QString k = keyName.trimmed().toUpper();
    if (k == QStringLiteral("ENTER") || k == QStringLiteral("RETURN"))
        sendText(QStringLiteral("\r"));
    else if (k == QStringLiteral("TAB"))
        sendText(QStringLiteral("\t"));
    else if (k == QStringLiteral("ESC") || k == QStringLiteral("ESCAPE"))
        sendText(QStringLiteral("\x1b"));
    else if (k == QStringLiteral("BACKSPACE"))
        sendText(QStringLiteral("\x7f"));
    else if (k == QStringLiteral("UP"))
        sendText(QStringLiteral("\x1b[A"));
    else if (k == QStringLiteral("DOWN"))
        sendText(QStringLiteral("\x1b[B"));
    else if (k == QStringLiteral("RIGHT"))
        sendText(QStringLiteral("\x1b[C"));
    else if (k == QStringLiteral("LEFT"))
        sendText(QStringLiteral("\x1b[D"));
    else if (k == QStringLiteral("CTRL+C"))
        sendText(QStringLiteral("\x03"));
    else if (k == QStringLiteral("CTRL+D"))
        sendText(QStringLiteral("\x04"));
    else if (k == QStringLiteral("CTRL+L"))
        sendText(QStringLiteral("\x0c"));
    else if (k == QStringLiteral("HOME"))
        sendText(QStringLiteral("\x1b[H"));
    else if (k == QStringLiteral("END"))
        sendText(QStringLiteral("\x1b[F"));
}

void TerminalSession::sendSignal(const QString &sigName)
{
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("signal")},
        {QStringLiteral("name"), sigName},
    });
}

void TerminalSession::resize(int cols, int rows)
{
    const int c = qMax(10, cols);
    const int r = qMax(4, rows);
    if (c == m_cols && r == m_rows)
        return;
    m_cols = c;
    m_rows = r;
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("resize")},
        {QStringLiteral("cols"), c},
        {QStringLiteral("rows"), r},
    });
}

void TerminalSession::scrollBy(int delta)
{
    sendCommand(QJsonObject{
        {QStringLiteral("cmd"), QStringLiteral("scroll")},
        {QStringLiteral("delta"), delta},
    });
}

void TerminalSession::scrollToBottom()
{
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("scroll_bottom")}});
}

void TerminalSession::requestSnapshot()
{
    sendCommand(QJsonObject{{QStringLiteral("cmd"), QStringLiteral("snapshot")}});
}

void TerminalSession::onReadyRead()
{
    if (!m_daemon)
        return;
    m_readBuffer.append(m_daemon->readAllStandardOutput());
    int nl = -1;
    while ((nl = m_readBuffer.indexOf('\n')) >= 0) {
        const QByteArray raw = m_readBuffer.left(nl).trimmed();
        m_readBuffer.remove(0, nl + 1);
        if (raw.isEmpty())
            continue;
        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(raw, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject())
            continue;
        handleMessage(doc.object());
    }
}

void TerminalSession::handleMessage(const QJsonObject &obj)
{
    const QString event = obj.value(QStringLiteral("event")).toString();
    if (event == QStringLiteral("ready")) {
        m_running = true;
        m_childPid = obj.value(QStringLiteral("pid")).toInt(-1);
        m_cols = obj.value(QStringLiteral("cols")).toInt(m_cols);
        m_rows = obj.value(QStringLiteral("rows")).toInt(m_rows);
        m_currentUser = obj.value(QStringLiteral("user")).toString();
        emit runningChanged();
        return;
    }

    if (event == QStringLiteral("snapshot")) {
        m_cols = obj.value(QStringLiteral("cols")).toInt(m_cols);
        m_rows = obj.value(QStringLiteral("rows")).toInt(m_rows);
        m_cursorRow = obj.value(QStringLiteral("cursor_row")).toInt(0);
        m_cursorCol = obj.value(QStringLiteral("cursor_col")).toInt(0);
        m_cursorVisible = obj.value(QStringLiteral("cursor_visible")).toBool(true);
        m_title = obj.value(QStringLiteral("title")).toString(QStringLiteral("终端"));
        m_scrollOffset = obj.value(QStringLiteral("scroll_offset")).toInt(0);
        m_maxScroll = obj.value(QStringLiteral("max_scroll")).toInt(0);
        m_altScreen = obj.value(QStringLiteral("alt_screen")).toBool(false);
        m_lines = obj.value(QStringLiteral("lines")).toArray().toVariantList();

        QStringList plains;
        const QJsonArray plainArr = obj.value(QStringLiteral("plain_lines")).toArray();
        plains.reserve(plainArr.size());
        for (const QJsonValue &v : plainArr)
            plains.append(v.toString());
        m_plainLines = plains;

        emit snapshotUpdated();
        return;
    }

    if (event == QStringLiteral("exited")) {
        const int code = obj.value(QStringLiteral("code")).toInt(0);
        m_running = false;
        m_childPid = -1;
        emit runningChanged();
        emit sessionExited(code);
        return;
    }

    if (event == QStringLiteral("error")) {
        m_lastError = obj.value(QStringLiteral("message")).toString();
        emit errorOccurred(m_lastError);
    }
}

void TerminalSession::onDaemonFinished(int exitCode, QProcess::ExitStatus status)
{
    Q_UNUSED(status)
    if (m_stopping)
        return;
    const bool wasRunning = m_running;
    m_running = false;
    m_childPid = -1;
    if (wasRunning) {
        emit runningChanged();
        emit sessionExited(exitCode);
    }
}
