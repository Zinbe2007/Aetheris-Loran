#pragma once

#include <QHash>
#include <QList>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include "media_provider.h"

// =============================================================================
// Aetheris 观澜 · Loran - 系统级媒体调度中心 (SystemMediaOrchestrator)
// =============================================================================
// 系统唯一媒体仲裁者。职责：
//   1. Provider 注册 / 注销 / 生命周期监管；
//   2. 全局音频焦点分配、回收与单活动会话互斥；
//   3. 播放、暂停、恢复、停止、切歌、跳转指令统一路由；
//   4. 抢占记录（原始状态 + 位置）与“未经用户授权不得自动恢复”；
//   5. 后台播放任务、当前媒体会话与系统控制接口；
//   6. 退出清理、Provider 异常销毁与孤儿会话收敛。
//
// 默认策略为 exclusive（单一活动音频会话）。混音必须显式切换 focusPolicy
// 为 "mixing"，作为可配置能力而非默认行为。
// =============================================================================

class SystemMediaOrchestrator : public QObject
{
    Q_OBJECT

    Q_PROPERTY(QString focusPolicy READ focusPolicy WRITE setFocusPolicy NOTIFY focusPolicyChanged)
    Q_PROPERTY(bool mixingEnabled READ mixingEnabled WRITE setMixingEnabled NOTIFY focusPolicyChanged)
    Q_PROPERTY(QString activeProviderId READ activeProviderId NOTIFY activeProviderChanged)
    Q_PROPERTY(QString currentProviderId READ currentProviderId NOTIFY currentProviderChanged)
    Q_PROPERTY(QVariantMap currentSession READ currentSession NOTIFY currentSessionChanged)
    Q_PROPERTY(QVariantList providers READ providers NOTIFY providersChanged)
    Q_PROPERTY(int providerCount READ providerCount NOTIFY providersChanged)
    Q_PROPERTY(QVariantList preemptions READ preemptions NOTIFY preemptionsChanged)
    Q_PROPERTY(QVariantList backgroundTasks READ backgroundTasks NOTIFY backgroundTasksChanged)
    Q_PROPERTY(int backgroundTaskCount READ backgroundTaskCount NOTIFY backgroundTasksChanged)
    Q_PROPERTY(int focusGeneration READ focusGeneration NOTIFY focusChanged)
    Q_PROPERTY(bool hasActiveFocus READ hasActiveFocus NOTIFY activeProviderChanged)
    Q_PROPERTY(QString lastPreemptedProviderId READ lastPreemptedProviderId NOTIFY preemptionsChanged)

public:
    explicit SystemMediaOrchestrator(QObject *parent = nullptr);
    ~SystemMediaOrchestrator() override;

    static SystemMediaOrchestrator *instance();

    // ---- Provider 注册 ------------------------------------------------------
    bool registerProvider(MediaProvider *provider);
    Q_INVOKABLE bool registerProvider(QObject *provider, const QVariantMap &descriptor = QVariantMap());
    Q_INVOKABLE void unregisterProvider(const QString &providerId);
    Q_INVOKABLE bool isRegistered(const QString &providerId) const;
    Q_INVOKABLE QVariantMap providerInfo(const QString &providerId) const;
    Q_INVOKABLE void reportProviderStateChanged(const QString &providerId);

    // ---- 焦点与会话 ---------------------------------------------------------
    Q_INVOKABLE bool notifyUserPlaybackIntent(const QString &providerId);
    Q_INVOKABLE bool requestPlayback(const QString &providerId);
    Q_INVOKABLE bool requestFocus(const QString &providerId);
    Q_INVOKABLE void releaseFocus(const QString &providerId);

    // ---- 统一播控指令（providerId 为空时作用于 currentProviderId） ---------
    Q_INVOKABLE bool play(const QString &providerId = QString());
    Q_INVOKABLE bool pause(const QString &providerId = QString());
    Q_INVOKABLE bool togglePlayPause(const QString &providerId = QString());
    Q_INVOKABLE bool stop(const QString &providerId = QString());
    Q_INVOKABLE bool next(const QString &providerId = QString());
    Q_INVOKABLE bool previous(const QString &providerId = QString());
    Q_INVOKABLE bool seekMs(const QString &providerId, qint64 positionMs);
    Q_INVOKABLE bool seekByMs(const QString &providerId, qint64 deltaMs);

    // ---- 抢占恢复（必须显式用户授权） --------------------------------------
    Q_INVOKABLE bool resumePreempted(const QString &providerId, bool userAuthorized = false);
    Q_INVOKABLE bool resumeLastPreempted(bool userAuthorized = false);
    Q_INVOKABLE void clearPreemptions();

    // ---- 生命周期清理 -------------------------------------------------------
    Q_INVOKABLE void shutdown();
    bool isShuttingDown() const { return m_shuttingDown; }

    QString focusPolicy() const { return m_focusPolicy; }
    void setFocusPolicy(const QString &policy);
    bool mixingEnabled() const { return m_focusPolicy == QStringLiteral("mixing"); }
    void setMixingEnabled(bool enabled);

    QString activeProviderId() const { return m_activeProviderId; }
    QString currentProviderId() const { return m_currentProviderId; }
    QVariantMap currentSession() const;
    QVariantList providers() const;
    int providerCount() const { return m_providers.size(); }
    QVariantList preemptions() const;
    QVariantList backgroundTasks() const;
    int backgroundTaskCount() const { return backgroundTasks().size(); }
    int focusGeneration() const { return m_focusGeneration; }
    bool hasActiveFocus() const { return !m_activeProviderId.isEmpty(); }
    QString lastPreemptedProviderId() const { return m_lastPreemptedProviderId; }

signals:
    void focusPolicyChanged();
    void activeProviderChanged();
    void currentProviderChanged();
    void currentSessionChanged();
    void providersChanged();
    void preemptionsChanged();
    void backgroundTasksChanged();
    void focusChanged(const QString &activeProviderId, const QString &previousProviderId);
    void focusAcquired(const QString &providerId);
    void focusReleased(const QString &providerId);
    void focusDenied(const QString &providerId, const QString &reason);
    void preemptionRecorded(const QVariantMap &record);
    void preemptionRestored(const QString &providerId);
    void providerStateChanged(const QString &providerId, const QString &state);
    void shutdownCompleted();

private:
    struct PreemptionRecord {
        QString providerId;
        QString providerName;
        QString stateBefore;
        qint64 positionMs = 0;
        QString preemptedBy;
        qint64 timestampMs = 0;
        bool restored = false;
    };

    MediaProvider *findProvider(const QString &providerId) const;
    MediaProvider *resolveProvider(const QString &providerId) const;
    QString resolveProviderId(const QString &providerId) const;
    void onProviderStateChanged(MediaProvider *provider);
    void onProviderAboutToBeDestroyed(const QString &providerId);
    void removeProvider(const QString &providerId);

    bool grantFocus(MediaProvider *provider, bool userIntent, bool fromStateChange);
    void preemptFor(MediaProvider *incoming);
    void releaseActiveFocus(const QString &providerId);
    void setCurrentProvider(MediaProvider *provider);
    void updateBackgroundTasks();

    QVariantMap describeProvider(MediaProvider *provider) const;
    QVariantMap sessionFor(MediaProvider *provider) const;
    QVariantMap preemptionToMap(const PreemptionRecord &record) const;

    static SystemMediaOrchestrator *s_instance;

    QHash<QString, QPointer<MediaProvider>> m_providers;
    QStringList m_providerOrder;
    QHash<QString, QPointer<QObject>> m_qmlAdapters;

    QString m_focusPolicy = QStringLiteral("exclusive");
    QString m_activeProviderId;
    QString m_currentProviderId;
    QString m_lastPreemptedProviderId;
    int m_focusGeneration = 0;
    bool m_shuttingDown = false;

    QList<PreemptionRecord> m_preemptions;
    QVariantList m_cachedBackgroundTasks;
};