#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QDBusConnection>
#include <QDBusServiceWatcher>
#include <QTimer>
#include "fcitx5_dbus_types.h"

// =============================================================================
// Aetheris 观澜 · Loran - Fcitx 5 输入引擎客户端 (Fcitx5InputEngine)
// =============================================================================
// 职责：
// 1. 通过 Fcitx 5 官方 D-Bus InputContext 协议创建输入上下文；
// 2. 发送标准按键事件并接收 preedit / candidate / commit 结果；
// 3. 提供候选选择、翻页、中英文切换与重置能力；
// 4. 对引擎未安装、未启动、掉线、X11 候选协议未开启等情况做显式降级。
//
// 本类不实现任何拼音算法，也不模拟键盘事件或剪贴板轮询。
// =============================================================================

class Fcitx5InputEngine : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool available READ available NOTIFY availabilityChanged)
    Q_PROPERTY(bool starting READ starting NOTIFY availabilityChanged)
    Q_PROPERTY(bool sessionActive READ sessionActive NOTIFY stateChanged)
    Q_PROPERTY(bool chineseMode READ chineseMode NOTIFY inputMethodChanged)
    Q_PROPERTY(bool chineseAvailable READ chineseAvailable NOTIFY inputMethodChanged)
    Q_PROPERTY(bool clientSideCandidates READ clientSideCandidates NOTIFY candidatesChanged)
    Q_PROPERTY(QString preedit READ preedit NOTIFY preeditChanged)
    Q_PROPERTY(QVariantList candidates READ candidates NOTIFY candidatesChanged)
    Q_PROPERTY(int candidateIndex READ candidateIndex NOTIFY candidatesChanged)
    Q_PROPERTY(bool hasPrevPage READ hasPrevPage NOTIFY candidatesChanged)
    Q_PROPERTY(bool hasNextPage READ hasNextPage NOTIFY candidatesChanged)
    Q_PROPERTY(QString currentInputMethod READ currentInputMethod NOTIFY inputMethodChanged)
    Q_PROPERTY(QString currentInputMethodLabel READ currentInputMethodLabel NOTIFY inputMethodChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusChanged)
    Q_PROPERTY(QString statusDetail READ statusDetail NOTIFY statusChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY statusChanged)

public:
    explicit Fcitx5InputEngine(QObject *parent = nullptr);
    ~Fcitx5InputEngine() override;

    bool available() const { return m_available; }
    bool starting() const { return m_starting; }
    bool sessionActive() const { return m_sessionActive; }
    bool chineseMode() const { return m_chineseMode; }
    bool chineseAvailable() const { return m_chineseAvailable; }
    bool clientSideCandidates() const { return m_clientSideCandidates; }
    QString preedit() const { return m_preedit; }
    QVariantList candidates() const { return m_candidates; }
    int candidateIndex() const { return m_candidateIndex; }
    bool hasPrevPage() const { return m_hasPrevPage; }
    bool hasNextPage() const { return m_hasNextPage; }
    QString currentInputMethod() const { return m_currentInputMethod; }
    QString currentInputMethodLabel() const { return m_currentInputMethodLabel; }
    QString statusText() const;
    QString statusDetail() const { return m_statusDetail; }
    QString lastError() const { return m_lastError; }

    // 初始化：连接服务观察器，必要时自动拉起 fcitx5（可用 AETHERIS_INPUT_AUTOSTART=0 关闭）。
    Q_INVOKABLE void initialize();

    // 一次输入会话（面板打开/关闭）对应一个独立 InputContext。
    Q_INVOKABLE bool beginSession();
    Q_INVOKABLE void endSession();

    // 标准按键：返回 true 表示被输入法消费（不应再直接写入文本）。
    Q_INVOKABLE bool processKey(int key, const QString &text, int modifiers, bool autoRepeat = false);
    Q_INVOKABLE bool processKeyEx(int key, const QString &text, int modifiers,
                                  bool isRelease, bool autoRepeat = false);

    Q_INVOKABLE void selectCandidate(int index);
    Q_INVOKABLE void previousPage();
    Q_INVOKABLE void nextPage();
    Q_INVOKABLE void reset();
    Q_INVOKABLE void toggleLanguage();
    Q_INVOKABLE void setChineseMode(bool enabled);
    void startChineseRetry();
    Q_INVOKABLE void refreshInputMethodState();
    Q_INVOKABLE void setStatusDetail(const QString &detail);
    Q_INVOKABLE void setSensitiveMode(bool sensitive);

signals:
    void availabilityChanged();
    void stateChanged();
    void preeditChanged();
    void candidatesChanged();
    void inputMethodChanged();
    void statusChanged();
    void commitText(const QString &text);
    void deleteSurroundingText(int offset, uint count);
    void forwardKey(uint sym, uint state);
    void engineError(const QString &message);

private slots:
    void onServiceRegistered(const QString &service);
    void onServiceUnregistered(const QString &service);
    void onCommitString(const QString &text);
    void onUpdateClientSideUI(const QList<FcitxFormattedText> &preedit, int cursor,
                              const QList<FcitxFormattedText> &auxUp,
                              const QList<FcitxFormattedText> &auxDown,
                              const QList<FcitxCandidate> &candidates, int candidateIndex,
                              int layoutHint, bool hasPrevPage, bool hasNextPage);
    void onUpdateFormattedPreedit(const QList<FcitxFormattedText> &preedit, int cursor);
    void onDeleteSurroundingText(int offset, uint count);
    void onForwardKey(uint sym, uint state, bool isRelease);
    void onCurrentInputMethod(const QString &name, const QString &uniqueName,
                              const QString &language);
    void onNotifyFocusOut();

private:
    void refreshAvailability();
    void setAvailable(bool available);
    void setStarting(bool starting);
    void startEngineIfNeeded();
    bool ensureInputContext();
    void destroyInputContext();
    void checkClientSideUiSupport();
    void applyPreedit(const QString &preedit);
    void clearComposition();
    void setLastError(const QString &message);
    void setStatusDetailInternal(const QString &detail);

    static QString textFromList(const QList<FcitxFormattedText> &items);
    static QVariantList candidatesFromList(const QList<FcitxCandidate> &items);
    static uint keysymFor(int key, const QString &text);
    static uint keyStateFor(int modifiers);
    static QString textForKeysym(uint sym);
    static QString normalizePreedit(const QString &text);

    QDBusConnection m_bus;
    QDBusServiceWatcher *m_watcher = nullptr;
    QTimer *m_startTimer = nullptr;
    QTimer *m_imRetryTimer = nullptr;
    int m_imRetryCount = 0;
    bool m_wantChinese = false;

    bool m_initialized = false;
    bool m_available = false;
    bool m_starting = false;
    bool m_sessionActive = false;
    bool m_chineseMode = false;
    bool m_chineseAvailable = false;
    bool m_clientSideCandidates = false;
    int m_startAttempts = 0;

    QString m_icPath;
    QString m_preedit;
    QVariantList m_candidates;
    int m_candidateIndex = 0;
    bool m_hasPrevPage = false;
    bool m_hasNextPage = false;

    QString m_currentInputMethod;
    QString m_currentInputMethodLabel;
    QString m_lastChineseInputMethod = QStringLiteral("pinyin");
    QString m_statusDetail;
    QString m_lastError;
    bool m_sensitive = false;
};