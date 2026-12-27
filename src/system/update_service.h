#pragma once

#include <QObject>
#include <QProcess>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantMap>

// =============================================================================
// Aetheris 观澜 · Loran - 本地更新转发桥 (UpdateService)
// =============================================================================
// 全部包校验、SHA-256、版本对比、轻量快照与 `pacman -U --needed` 独立事务均在
// 纯 Rust 服务 `aetheris-update` 内完成。本类仅负责异步调用 CLI 与轮询只读状态文件。
// =============================================================================

class UpdateService : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool available READ available NOTIFY availableChanged)
    Q_PROPERTY(QString currentVersion READ currentVersion NOTIFY currentVersionChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(bool preflighting READ preflighting NOTIFY preflightingChanged)
    Q_PROPERTY(QVariantMap preflight READ preflight NOTIFY preflightChanged)
    Q_PROPERTY(QString jobState READ jobState NOTIFY jobChanged)
    Q_PROPERTY(int jobProgress READ jobProgress NOTIFY jobChanged)
    Q_PROPERTY(QString jobMessage READ jobMessage NOTIFY jobChanged)
    Q_PROPERTY(QString jobError READ jobError NOTIFY jobChanged)
    Q_PROPERTY(QStringList jobLogTail READ jobLogTail NOTIFY jobChanged)
    Q_PROPERTY(bool restartRecommended READ restartRecommended NOTIFY jobChanged)
    Q_PROPERTY(bool isNoopUpToDate READ isNoopUpToDate NOTIFY jobChanged)
    Q_PROPERTY(QString snapshotDir READ snapshotDir NOTIFY jobChanged)

public:
    explicit UpdateService(QObject *parent = nullptr);
    ~UpdateService() override;

    bool available() const { return m_available; }
    QString currentVersion() const { return m_currentVersion; }
    bool busy() const;
    bool preflighting() const { return m_preflighting; }
    QVariantMap preflight() const { return m_preflight; }
    QString jobState() const { return m_jobState; }
    int jobProgress() const { return m_jobProgress; }
    QString jobMessage() const { return m_jobMessage; }
    QString jobError() const { return m_jobError; }
    QStringList jobLogTail() const { return m_jobLogTail; }
    bool restartRecommended() const { return m_restartRecommended; }
    bool isNoopUpToDate() const { return m_isNoopUpToDate; }
    QString snapshotDir() const { return m_snapshotDir; }

    Q_INVOKABLE void refreshVersion();
    Q_INVOKABLE void inspectLocalPackage(const QString &path);
    Q_INVOKABLE void startLocalUpdate(const QString &path, bool allowDowngrade = false);
    Q_INVOKABLE void clearSelection();
    Q_INVOKABLE void restartSession();

signals:
    void availableChanged();
    void currentVersionChanged();
    void busyChanged();
    void preflightingChanged();
    void preflightChanged();
    void jobChanged();
    void updateFinished(bool ok, const QString &message);

private:
    QString locateBinary() const;
    void pollJobStatus();
    void applyJobJson(const QVariantMap &map);
    void failJob(const QString &errorMessage);
    void setJobState(const QString &state);

    QString m_binaryPath;
    bool m_available = false;
    QString m_currentVersion;
    bool m_preflighting = false;
    bool m_authorizing = false;
    QVariantMap m_preflight;

    QString m_jobId;
    QString m_jobState = QStringLiteral("idle");
    int m_jobProgress = 0;
    QString m_jobMessage;
    QString m_jobError;
    QStringList m_jobLogTail;
    bool m_restartRecommended = false;
    bool m_isNoopUpToDate = false;
    QString m_snapshotDir;

    QProcess *m_preflightProc = nullptr;
    QProcess *m_applyProc = nullptr;
    QProcess *m_pollProc = nullptr;
    QTimer *m_pollTimer = nullptr;
    int m_pollMissCount = 0;
};
