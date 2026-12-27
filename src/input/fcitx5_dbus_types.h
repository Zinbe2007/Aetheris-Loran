#pragma once

#include <QDBusArgument>
#include <QList>
#include <QString>

// =============================================================================
// Fcitx 5 D-Bus 复合类型
// =============================================================================
// Fcitx 5 的 InputContext 协议使用 a(ss)、a(si) 等结构数组。QtDBus 必须为这些
// 结构注册元类型，才能正确编组 CreateInputContext 参数并解组候选词/组合文本。
// =============================================================================

struct FcitxStringPair
{
    QString key;
    QString value;
};

struct FcitxFormattedText
{
    QString text;
    int format = 0;
};

struct FcitxCandidate
{
    QString label;
    QString text;
};

Q_DECLARE_METATYPE(FcitxStringPair)
Q_DECLARE_METATYPE(FcitxFormattedText)
Q_DECLARE_METATYPE(FcitxCandidate)

inline QDBusArgument &operator<<(QDBusArgument &arg, const FcitxStringPair &pair)
{
    arg.beginStructure();
    arg << pair.key << pair.value;
    arg.endStructure();
    return arg;
}

inline const QDBusArgument &operator>>(const QDBusArgument &arg, FcitxStringPair &pair)
{
    arg.beginStructure();
    arg >> pair.key >> pair.value;
    arg.endStructure();
    return arg;
}

inline QDBusArgument &operator<<(QDBusArgument &arg, const FcitxFormattedText &text)
{
    arg.beginStructure();
    arg << text.text << text.format;
    arg.endStructure();
    return arg;
}

inline const QDBusArgument &operator>>(const QDBusArgument &arg, FcitxFormattedText &text)
{
    arg.beginStructure();
    arg >> text.text >> text.format;
    arg.endStructure();
    return arg;
}

inline QDBusArgument &operator<<(QDBusArgument &arg, const FcitxCandidate &candidate)
{
    arg.beginStructure();
    arg << candidate.label << candidate.text;
    arg.endStructure();
    return arg;
}

inline const QDBusArgument &operator>>(const QDBusArgument &arg, FcitxCandidate &candidate)
{
    arg.beginStructure();
    arg >> candidate.label >> candidate.text;
    arg.endStructure();
    return arg;
}

void registerFcitxInputDBusTypes();