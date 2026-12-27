#include "web_page_bridge.h"

#include <QJsonDocument>
#include <QJsonObject>
#include <QVariant>

WebPageBridge::WebPageBridge(QObject *parent)
    : QObject(parent)
{
}

bool WebPageBridge::payloadTooLarge(const QString &payload) const
{
    return payload.size() > kMaxPayloadBytes;
}

void WebPageBridge::reportState(const QString &json)
{
    if (payloadTooLarge(json))
        return;

    QJsonParseError error { };
    const QJsonDocument document = QJsonDocument::fromJson(json.toUtf8(), &error);
    if (error.error != QJsonParseError::NoError || !document.isObject()) {
        emit pageError(QStringLiteral("invalid state payload"));
        return;
    }

    emit stateReceived(document.object().toVariantMap());
}

void WebPageBridge::reportEvent(const QString &name, const QString &payload)
{
    if (name.isEmpty() || payloadTooLarge(payload))
        return;

    QVariantMap map;
    if (!payload.isEmpty()) {
        QJsonParseError error { };
        const QJsonDocument document = QJsonDocument::fromJson(payload.toUtf8(), &error);
        if (error.error == QJsonParseError::NoError && document.isObject())
            map = document.object().toVariantMap();
    }

    emit eventReceived(name, map);
}

void WebPageBridge::reportError(const QString &message)
{
    if (message.isEmpty() || payloadTooLarge(message))
        return;
    emit pageError(message);
}