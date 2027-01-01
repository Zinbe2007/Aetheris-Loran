#include "update_service.h"

#include <QCoreApplication>
#include <QDebug>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>

#ifndef AETHERIS_VERSION
#define AETHERIS_VERSION "1.1.0"
#endif

UpdateService::UpdateService(QObject *parent)
    : QObject(parent)
    , m_currentVersion(QStringLiteral(AETHERIS_VERSION))
{
    m_binaryPath = locateBinary();
    m_available = !m_binaryPath.isEmpty();

    m_pollTimer = new QTimer(this);
    m_pollTimer->setInterval(500);
    connect(m_pollTimer, &QTimer::timeout, this, &UpdateService::pollJobStatus);

    if (m_available) {
        refreshVersion();
    }
}

UpdateService::~UpdateService()
{
    if (m_pollTimer) {
        m_pollTimer->stop();
    }
    if (m_preflightProc) {
        m_preflightProc->disconnect(this);
        if (m_preflightProc->state() != QProcess::NotRunning) {
            m_preflightProc->kill();
            m_preflightProc->waitForFinished(300);
        }
    }
    // Intentionally do NOT kill detached worker-exec; m_applyProc only runs pkexec launcher.
    if (m_pollProc) {
        m_pollProc->disconnect(this);
        if (m_pollProc->state() != QProcess::NotRunning) {
            m_pollProc->kill();
            m_pollProc->waitForFinished(300);
        }
    }
}

bool UpdateService::busy() const
{
    return m_authorizing
        || m_jobState == QStringLiteral("authorizing")
        || m_jobState == QStringLiteral("preflighting")
        || m_jobState == QStringLiteral("snapshotting")
        || m_jobState == QStringLiteral("installing");
}

QString UpdateService::locateBinary() const
{
    const QString envBin = qEnvironmentVariable("AETHERIS_UPDATE_BIN").trimmed();
    if (!envBin.isEmpty() && QFileInfo::exists(envBin) && QFileInfo(envBin).isExecutable()) {
        return envBin;
    }
    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList candidates = {
        appDir + QStringLiteral("/aetheris-update"),
        QStandardPaths::findExecutable(QStringLiteral("aetheris-update")),
        appDir + QStringLiteral("/../target/release/aetheris-update"),
        appDir + QStringLiteral("/../target/debug/aetheris-update"),
    };
    for (const QString &path : candidates) {
        if (!path.isEmpty() && QFileInfo::exists(path) && QFileInfo(path).isExecutable()) {
            return path;
        }
    }
    return QString();
}

void UpdateService::refreshVersion()
{
    const QString bin = locateBinary();
    const bool avail = !bin.isEmpty();
    if (bin != m_binaryPath || avail != m_available) {
        m_binaryPath = bin;
        m_available = avail;
        emit availableChanged();
    }
    if (!m_available) {
        return;
    }

    auto *proc = new QProcess(this);
    proc->setProgram(m_binaryPath);
    proc->setArguments({QStringLiteral("version")});
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, proc](int code, QProcess::ExitStatus) {
        if (code == 0) {
            const QJsonDocument doc = QJsonDocument::fromJson(proc->readAllStandardOutput());
            if (doc.isObject()) {
                const QString ver = doc.object().value(QStringLiteral("display_version")).toString().trimmed();
                if (!ver.isEmpty() && ver != m_currentVersion) {
                    m_currentVersion = ver;
                    emit currentVersionChanged();
                }
            }
        }
        proc->deleteLater();
    });
    proc->start();
}

void UpdateService::clearSelection()
{
    if (busy()) {
        return;
    }
    m_preflight.clear();
    emit preflightChanged();
    m_jobError.clear();
    m_jobMessage.clear();
    m_jobProgress = 0;
    m_jobLogTail.clear();
    m_restartRecommended = false;
    m_isNoopUpToDate = false;
    m_snapshotDir.clear();
    setJobState(QStringLiteral("idle"));
    emit jobChanged();
}

void UpdateService::inspectLocalPackage(const QString &path)
{
    if (busy()) {
        return;
    }
    const QString trimmed = path.trimmed();
    if (trimmed.isEmpty()) {
        return;
    }

    m_binaryPath = locateBinary();
    if (m_binaryPath.isEmpty()) {
        m_available = false;
        emit availableChanged();
        m_preflight = {
            {QStringLiteral("ok"), false},
            {QStringLiteral("can_apply"), false},
            {QStringLiteral("error_code"), QStringLiteral("SERVICE_MISSING")},
            {QStringLiteral("error_message"), QStringLiteral("未找到本地更新服务 aetheris-update")},
        };
        emit preflightChanged();
        return;
    }
    if (!m_available) {
        m_available = true;
        emit availableChanged();
    }

    if (m_preflightProc) {
        m_preflightProc->disconnect(this);
        if (m_preflightProc->state() != QProcess::NotRunning) {
            m_preflightProc->kill();
            m_preflightProc->waitForFinished(200);
        }
        m_preflightProc->deleteLater();
        m_preflightProc = nullptr;
    }

    m_preflighting = true;
    emit preflightingChanged();
    m_jobError.clear();
    m_jobMessage.clear();
    m_restartRecommended = false;
    m_isNoopUpToDate = false;
    setJobState(QStringLiteral("idle"));
    emit jobChanged();

    m_preflightProc = new QProcess(this);
    m_preflightProc->setProgram(m_binaryPath);
    m_preflightProc->setArguments({QStringLiteral("preflight"), QStringLiteral("--path"), trimmed});
    connect(m_preflightProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this](int, QProcess::ExitStatus) {
        const QByteArray raw = m_preflightProc->readAllStandardOutput();
        const QByteArray errRaw = m_preflightProc->readAllStandardError();
        m_preflightProc->deleteLater();
        m_preflightProc = nullptr;
        m_preflighting = false;
        emit preflightingChanged();

        QJsonParseError perr;
        const QJsonDocument doc = QJsonDocument::fromJson(raw, &perr);
        if (perr.error == QJsonParseError::NoError && doc.isObject()) {
            m_preflight = doc.object().toVariantMap();
        } else {
            const QString fallback = QString::fromUtf8(errRaw).trimmed();
            m_preflight = {
                {QStringLiteral("ok"), false},
                {QStringLiteral("can_apply"), false},
                {QStringLiteral("error_code"), QStringLiteral("PREFLIGHT_ERROR")},
                {QStringLiteral("error_message"),
                 fallback.isEmpty() ? QStringLiteral("无法解析更新包预检结果") : fallback},
            };
        }
        emit preflightChanged();
    });
    m_preflightProc->start();
}

void UpdateService::startLocalUpdate(const QString &path, bool allowDowngrade)
{
    if (busy()) {
        return;
    }
    const QString trimmed = path.trimmed();
    if (trimmed.isEmpty()) {
        failJob(QStringLiteral("请先选择有效的本地更新包"));
        return;
    }
    m_binaryPath = locateBinary();
    if (m_binaryPath.isEmpty()) {
        failJob(QStringLiteral("未找到本地更新服务 aetheris-update"));
        return;
    }

    m_authorizing = true;
    m_jobId.clear();
    m_jobError.clear();
    m_jobProgress = 5;
    m_jobMessage = QStringLiteral("等待管理员授权以启动独立本地更新事务...");
    m_jobLogTail.clear();
    m_restartRecommended = false;
    m_isNoopUpToDate = false;
    m_snapshotDir.clear();
    m_pollMissCount = 0;
    setJobState(QStringLiteral("authorizing"));
    emit busyChanged();
    emit jobChanged();

    QStringList args = {
        QStringLiteral("apply"),
        QStringLiteral("--path"),
        trimmed,
    };
    if (allowDowngrade) {
        args.append(QStringLiteral("--allow-downgrade"));
    }

    if (m_applyProc) {
        m_applyProc->disconnect(this);
        m_applyProc->deleteLater();
        m_applyProc = nullptr;
    }

    m_applyProc = new QProcess(this);
    m_applyProc->setProgram(m_binaryPath);
    m_applyProc->setArguments(args);
    connect(m_applyProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this](int code, QProcess::ExitStatus status) {
        const QByteArray raw = m_applyProc->readAllStandardOutput();
        const QByteArray errRaw = m_applyProc->readAllStandardError();
        m_applyProc->deleteLater();
        m_applyProc = nullptr;
        m_authorizing = false;

        QJsonParseError perr;
        const QJsonDocument doc = QJsonDocument::fromJson(raw, &perr);
        const QJsonObject obj = (perr.error == QJsonParseError::NoError && doc.isObject())
            ? doc.object() : QJsonObject();

        if (status != QProcess::NormalExit || code != 0 || obj.value(QStringLiteral("ok")).toBool() == false) {
            QString msg = obj.value(QStringLiteral("error_message")).toString().trimmed();
            if (msg.isEmpty()) {
                msg = QString::fromUtf8(errRaw).trimmed();
            }
            if (msg.isEmpty()) {
                msg = QStringLiteral("未能启动本地更新（授权已取消或预检未通过）");
            }
            failJob(msg);
            return;
        }

        const QString jobId = obj.value(QStringLiteral("job_id")).toString().trimmed();
        if (jobId.isEmpty()) {
            failJob(QStringLiteral("更新服务未返回有效任务 ID"));
            return;
        }
        m_jobId = jobId;
        m_jobProgress = 10;
        m_jobMessage = QStringLiteral("独立更新事务已启动，正在跟踪进度...");
        setJobState(QStringLiteral("preflighting"));
        emit busyChanged();
        emit jobChanged();

        m_pollTimer->start();
        pollJobStatus();
    });
    m_applyProc->start();
}

void UpdateService::pollJobStatus()
{
    if (m_jobId.isEmpty() || m_binaryPath.isEmpty()) {
        m_pollTimer->stop();
        return;
    }
    if (m_pollProc && m_pollProc->state() != QProcess::NotRunning) {
        return;
    }
    if (m_pollProc) {
        m_pollProc->deleteLater();
    }
    m_pollProc = new QProcess(this);
    m_pollProc->setProgram(m_binaryPath);
    m_pollProc->setArguments({QStringLiteral("status"), QStringLiteral("--job-id"), m_jobId});
    connect(m_pollProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this](int code, QProcess::ExitStatus) {
        const QByteArray raw = m_pollProc->readAllStandardOutput();
        m_pollProc->deleteLater();
        m_pollProc = nullptr;
        if (code != 0) {
            if (++m_pollMissCount >= 12) {
                failJob(QStringLiteral("无法读取更新任务状态"));
            }
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(raw);
        if (!doc.isObject()) {
            return;
        }
        const QVariantMap map = doc.object().toVariantMap();
        const QString state = map.value(QStringLiteral("state")).toString();
        if (state == QStringLiteral("idle")) {
            if (++m_pollMissCount >= 12) {
                failJob(QStringLiteral("更新任务状态文件未就绪，请检查系统日志"));
            }
            return;
        }
        m_pollMissCount = 0;
        applyJobJson(map);
    });
    m_pollProc->start();
}

void UpdateService::applyJobJson(const QVariantMap &map)
{
    const QString state = map.value(QStringLiteral("state")).toString();
    bool progOk = false;
    const int nextProg = map.value(QStringLiteral("progress")).toInt(&progOk);
    if (progOk) {
        m_jobProgress = nextProg;
    }
    m_jobMessage = map.value(QStringLiteral("message")).toString();
    m_jobError = map.value(QStringLiteral("error_message")).toString();
    m_restartRecommended = map.value(QStringLiteral("restart_recommended")).toBool();
    m_isNoopUpToDate = map.value(QStringLiteral("is_noop_up_to_date")).toBool();
    m_snapshotDir = map.value(QStringLiteral("snapshot_dir")).toString();

    QStringList logs;
    const QVariantList rawLogs = map.value(QStringLiteral("log_tail")).toList();
    for (const QVariant &v : rawLogs) {
        logs.append(v.toString());
    }
    m_jobLogTail = logs;

    const bool wasBusy = busy();
    setJobState(state);
    if (busy() != wasBusy) {
        emit busyChanged();
    }
    emit jobChanged();

    if (state == QStringLiteral("succeeded")) {
        m_pollTimer->stop();
        refreshVersion();
        emit updateFinished(true, m_jobMessage);
    } else if (state == QStringLiteral("failed")) {
        m_pollTimer->stop();
        emit updateFinished(false, m_jobError.isEmpty() ? m_jobMessage : m_jobError);
    }
}

void UpdateService::failJob(const QString &errorMessage)
{
    m_pollTimer->stop();
    m_authorizing = false;
    m_jobError = errorMessage;
    m_jobMessage = errorMessage;
    m_restartRecommended = false;
    setJobState(QStringLiteral("failed"));
    emit busyChanged();
    emit jobChanged();
    emit updateFinished(false, errorMessage);
}

void UpdateService::setJobState(const QString &state)
{
    if (m_jobState == state) {
        return;
    }
    m_jobState = state;
}

void UpdateService::restartSession()
{
    qInfo() << "[UpdateService] 用户请求重启 Aetheris 会话以加载新版本";
    QCoreApplication::quit();
}
