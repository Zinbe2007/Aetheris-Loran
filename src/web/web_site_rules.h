#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QUrl>
#include <QVariantMap>

// =============================================================================
// Aetheris 观澜 · Loran - 网页兼容规则 (WebSiteRules)
// =============================================================================
// 页面脚本适配必须是“可控、可关闭”的：
//   * 默认使用受控空间导航（managed）；
//   * 可按站点切换为 Chrome 原生存空间导航（native），或完全关闭（off）；
//   * 可按站点关闭适配脚本注入 / 滚动接管 / 媒体键接管；
//   * 配置来自 $XDG_CONFIG_HOME/<App>/web_rules.json，损坏时回退内建安全默认值。
// =============================================================================

class WebSiteRules : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString configPath READ configPath CONSTANT)

public:
    explicit WebSiteRules(QObject *parent = nullptr);

    QString configPath() const;

    Q_INVOKABLE QVariantMap ruleFor(const QUrl &url) const;
    Q_INVOKABLE bool scriptEnabledFor(const QUrl &url) const;
    Q_INVOKABLE QString navigationModeFor(const QUrl &url) const;
    Q_INVOKABLE bool reload();

    // 供单元测试直接注入配置。
    void setRulesForTesting(const QVariantMap &document);

    static bool matches(const QString &pattern, const QUrl &url);

signals:
    void rulesChanged();

private:
    static QVariantMap defaultRule();
    static QVariantMap sanitizeRule(const QVariantMap &raw, const QVariantMap &fallback);
    void applyDocument(const QVariantMap &document);

    QVariantMap m_default;
    QVariantList m_sites;
};