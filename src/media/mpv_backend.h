#pragma once

#include <QLibrary>
#include <QString>

// =============================================================================
// Aetheris 观澜 · Loran - libmpv 统一基础设施底座 (MpvBackend)
// =============================================================================
// 职责：
// 1. 集中管理 libmpv.so.2 底层动态链接库的查找与加载；
// 2. 解析并缓存 libmpv 核心 ABI 符号表，避免在多个媒体控制器中重复解析；
// 3. 提供统一安全的 handle 创建、配置、指令分发与析构接口。
// =============================================================================

class MpvBackend
{
public:
    static MpvBackend &instance();

    bool isLoaded() const { return m_loaded; }

    void *create();
    int initialize(void *handle);
    void destroy(void *handle);
    int setOptionString(void *handle, const char *name, const char *data);
    int commandString(void *handle, const char *args);
    char *getPropertyString(void *handle, const char *name);
    void freeString(void *data);
    int requestLogMessages(void *handle, const char *min_level);
    void *waitEvent(void *handle, double timeout);

    QFunctionPointer resolve(const char *symbol) { return m_library.resolve(symbol); }

private:
    MpvBackend();
    ~MpvBackend();
    MpvBackend(const MpvBackend &) = delete;
    MpvBackend &operator=(const MpvBackend &) = delete;

    void loadLibrary();

    QLibrary m_library;
    bool m_loaded = false;

    typedef void *(*FnMpvCreate)(void);
    typedef int (*FnMpvInitialize)(void *);
    typedef void (*FnMpvDestroy)(void *);
    typedef int (*FnMpvSetOptionString)(void *, const char *, const char *);
    typedef int (*FnMpvCommandString)(void *, const char *);
    typedef char *(*FnMpvGetPropertyString)(void *, const char *);
    typedef void (*FnMpvFree)(void *);
    typedef int (*FnMpvRequestLogMessages)(void *, const char *);
    typedef void *(*FnMpvWaitEvent)(void *, double);

    FnMpvCreate m_fnCreate = nullptr;
    FnMpvInitialize m_fnInitialize = nullptr;
    FnMpvDestroy m_fnDestroy = nullptr;
    FnMpvSetOptionString m_fnSetOptionString = nullptr;
    FnMpvCommandString m_fnCommandString = nullptr;
    FnMpvGetPropertyString m_fnGetPropertyString = nullptr;
    FnMpvFree m_fnFree = nullptr;
    FnMpvRequestLogMessages m_fnRequestLogMessages = nullptr;
    FnMpvWaitEvent m_fnWaitEvent = nullptr;
};

