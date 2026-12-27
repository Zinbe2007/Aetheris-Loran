#pragma once

#include <QObject>
#include <QVariantList>
#include <QHash>

// =============================================================================
// Aetheris 观澜 · Loran - 第三方组件与许可证注册表
// =============================================================================
// 数据由 licenses/generate_notices.py 从实际依赖生成，安装为资源文件。
// UI 只读取这里的数据；不允许页面手写“看起来像真的”的许可证列表。
// =============================================================================

class LicenseRegistry : public QObject
{
    Q_OBJECT

    Q_PROPERTY(QVariantList components READ components NOTIFY ready)
    Q_PROPERTY(QVariantList fontNotices READ fontNotices NOTIFY ready)
    Q_PROPERTY(bool available READ available NOTIFY ready)
    Q_PROPERTY(QString generatedAt READ generatedAt NOTIFY ready)

public:
    explicit LicenseRegistry(QObject *parent = nullptr);

    QVariantList components() const { return m_components; }
    QVariantList fontNotices() const { return m_fontNotices; }
    bool available() const { return m_available; }
    QString generatedAt() const { return m_generatedAt; }

    Q_INVOKABLE QString licenseText(const QString &licenseId);
    Q_INVOKABLE QString categoryLabel(const QString &category) const;

signals:
    void ready();

private:
    void load();
    static QString resourcePath(const QString &relative);

    QVariantList m_components;
    QVariantList m_fontNotices;
    QHash<QString, QString> m_textCache;
    bool m_available = false;
    QString m_generatedAt;
};
