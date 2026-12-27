#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>
#include <QVariantList>
#include <QStorageInfo>
#include <QDir>
#include <QFileInfo>
#include <QProcess>
#include <QtDBus/QDBusConnection>
#include <QtDBus/QDBusConnectionInterface>
#include <QtDBus/QDBusInterface>
#include <QtDBus/QDBusReply>
#include <QNetworkInterface>

// =============================================================================
// Aetheris 观澜 · Loran - 系统软件底层桥接服务 (SystemAppsBridge)
// =============================================================================
// 职责：
// 1. 文件底层支撑：QStorageInfo 本地/可移动驱动器感知、目录扫描与元数据解析；
// 2. 影视底层支撑：Linux FreeDesktop MPRIS2 多媒体播放器 D-Bus 标准协议通信；
// 3. Shell 远程 IPC 网关：在 D-Bus 会话总线注册 org.aetheris.Loran.Shell 服务，
//    允许任何外部独立系统软件、守护进程或 CLI 脚本向 Shell 发起视图调度与状态通知。
// =============================================================================

class SystemAppsBridge : public QObject
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.aetheris.Loran.Shell")

    Q_PROPERTY(QVariantList storageDevices READ storageDevices NOTIFY storageDevicesChanged)
    Q_PROPERTY(bool isMprisActive READ isMprisActive NOTIFY mprisStateChanged)

public:
    explicit SystemAppsBridge(QObject *parent = nullptr);
    ~SystemAppsBridge() override;

    QVariantList storageDevices() const;
    bool isMprisActive() const;

    // -------------------------------------------------------------------------
    // 1. 文件接口 (File Interfaces)
    // -------------------------------------------------------------------------
    Q_INVOKABLE QVariantList getStorageDevices();
    Q_INVOKABLE QVariantList getQuickAccessBookmarks();
    Q_INVOKABLE QVariantList scanDirectory(const QString &dirPath, const QString &category = QString());
    Q_INVOKABLE QString homePath() const;
    Q_INVOKABLE bool directoryExists(const QString &path) const;
    Q_INVOKABLE bool directoryReadable(const QString &path) const;
    Q_INVOKABLE bool openPath(const QString &filePath);
    // 轻量 UTF-8 文本预览：只读、限长、返回脱敏错误；不启动终端/办公套件。
    Q_INVOKABLE QVariantMap readTextFile(const QString &filePath, int maxBytes = 262144);
    // 图片浏览器元数据与同目录列表接口（复用 QImageReader，尊重身份隔离）
    Q_INVOKABLE QVariantMap inspectImageFile(const QString &filePath) const;
    Q_INVOKABLE QVariantList listSiblingImages(const QString &filePath) const;
    Q_INVOKABLE bool mountDevice(const QString &devicePath);
    Q_INVOKABLE bool unmountDevice(const QString &mountPath);
    Q_INVOKABLE QString formatFileSize(qint64 bytes) const;

    // -------------------------------------------------------------------------
    // 2. 影视接口 (Media & MPRIS2 Interfaces)
    // -------------------------------------------------------------------------
    Q_INVOKABLE bool sendMprisCommand(const QString &command, const QString &playerName = QString());
    Q_INVOKABLE QVariantMap queryMprisMetadata(const QString &playerName = QString());
    Q_INVOKABLE bool launchMediaPlayer(const QString &mediaPath);

    // -------------------------------------------------------------------------
    // 4. 剪贴板系统接口 (Clipboard Interfaces)
    // -------------------------------------------------------------------------
    Q_INVOKABLE QString getClipboardText() const;
    Q_INVOKABLE void setClipboardText(const QString &text);

    // -------------------------------------------------------------------------
    // 3. Shell D-Bus 远程调用槽函数 (Exposed to D-Bus & QML)
    // -------------------------------------------------------------------------
public slots:
    Q_SCRIPTABLE void OpenView(const QString &viewName);
    Q_SCRIPTABLE void ShowToast(const QString &message);
    Q_SCRIPTABLE void UpdateShelf(const QString &appId, const QString &title, const QString &desc);
    Q_SCRIPTABLE void TriggerAction(const QString &action);

signals:
    void storageDevicesChanged();
    void mprisStateChanged();
    void shellViewRequested(const QString &viewName);
    void shellToastRequested(const QString &message);
    void shellShelfUpdateRequested(const QString &appId, const QString &title, const QString &desc);
    void shellActionTriggered(const QString &action);

private:
    void registerDbusService();
    QString categorizeFile(const QFileInfo &info) const;

    bool m_dbusRegistered = false;
};
