#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>

// =============================================================================
// Aetheris 观澜 · Loran - 网页事件桥 (WebPageBridge)
// =============================================================================
// 通过 QWebChannel 暴露给网页适配脚本，只承载“状态/事件”两个单向通道：
//   * 网页 → 原生：焦点变化、临时界面开关、编辑态变化、滚动边界、媒体状态；
//   * 原生不接受任意脚本执行请求，也不回传任何用户输入内容；
//   * 消息体做大小限制与 JSON 校验，异常消息直接丢弃并记录。
// =============================================================================

class WebPageBridge : public QObject
{
    Q_OBJECT

public:
    explicit WebPageBridge(QObject *parent = nullptr);

    Q_INVOKABLE void reportState(const QString &json);
    Q_INVOKABLE void reportEvent(const QString &name, const QString &payload);
    Q_INVOKABLE void reportError(const QString &message);

signals:
    void stateReceived(const QVariantMap &state);
    void eventReceived(const QString &name, const QVariantMap &payload);
    void pageError(const QString &message);

private:
    static constexpr int kMaxPayloadBytes = 256 * 1024;
    bool payloadTooLarge(const QString &payload) const;
};