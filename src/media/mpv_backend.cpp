#include "mpv_backend.h"
#include <QDebug>

MpvBackend &MpvBackend::instance()
{
    static MpvBackend s_instance;
    return s_instance;
}

MpvBackend::MpvBackend()
{
    loadLibrary();
}

MpvBackend::~MpvBackend()
{
    if (m_library.isLoaded()) {
        m_library.unload();
    }
}

void MpvBackend::loadLibrary()
{
    m_library.setFileName(QStringLiteral("libmpv.so.2"));
    if (!m_library.load()) {
        m_library.setFileName(QStringLiteral("libmpv.so"));
        m_library.load();
    }

    if (m_library.isLoaded()) {
        m_fnCreate = reinterpret_cast<FnMpvCreate>(m_library.resolve("mpv_create"));
        m_fnInitialize = reinterpret_cast<FnMpvInitialize>(m_library.resolve("mpv_initialize"));
        m_fnDestroy = reinterpret_cast<FnMpvDestroy>(m_library.resolve("mpv_destroy"));
        m_fnSetOptionString = reinterpret_cast<FnMpvSetOptionString>(m_library.resolve("mpv_set_option_string"));
        m_fnCommandString = reinterpret_cast<FnMpvCommandString>(m_library.resolve("mpv_command_string"));
        m_fnGetPropertyString = reinterpret_cast<FnMpvGetPropertyString>(m_library.resolve("mpv_get_property_string"));
        m_fnFree = reinterpret_cast<FnMpvFree>(m_library.resolve("mpv_free"));
        m_fnRequestLogMessages = reinterpret_cast<FnMpvRequestLogMessages>(m_library.resolve("mpv_request_log_messages"));
        m_fnWaitEvent = reinterpret_cast<FnMpvWaitEvent>(m_library.resolve("mpv_wait_event"));

        if (m_fnCreate && m_fnInitialize && m_fnDestroy &&
            m_fnSetOptionString && m_fnCommandString) {
            m_loaded = true;
            qInfo() << "[MpvBackend] 成功加载 libmpv 统一底层库与核心符号表";
        } else {
            qWarning() << "[MpvBackend] libmpv 核心符号解析不完整，回退到离线模拟模式";
            m_loaded = false;
        }
    } else {
        qWarning() << "[MpvBackend] 未检测到系统 libmpv.so.2 / libmpv.so 共享库";
        m_loaded = false;
    }
}

void *MpvBackend::create()
{
    return m_fnCreate ? m_fnCreate() : nullptr;
}

int MpvBackend::initialize(void *handle)
{
    return (m_fnInitialize && handle) ? m_fnInitialize(handle) : -1;
}

void MpvBackend::destroy(void *handle)
{
    if (m_fnDestroy && handle) {
        m_fnDestroy(handle);
    }
}

int MpvBackend::setOptionString(void *handle, const char *name, const char *data)
{
    return (m_fnSetOptionString && handle) ? m_fnSetOptionString(handle, name, data) : -1;
}

int MpvBackend::commandString(void *handle, const char *args)
{
    return (m_fnCommandString && handle) ? m_fnCommandString(handle, args) : -1;
}

char *MpvBackend::getPropertyString(void *handle, const char *name)
{
    return (m_fnGetPropertyString && handle) ? m_fnGetPropertyString(handle, name) : nullptr;
}

void MpvBackend::freeString(void *data)
{
    if (m_fnFree && data) {
        m_fnFree(data);
    }
}

int MpvBackend::requestLogMessages(void *handle, const char *min_level)
{
    return (m_fnRequestLogMessages && handle) ? m_fnRequestLogMessages(handle, min_level) : -1;
}

void *MpvBackend::waitEvent(void *handle, double timeout)
{
    return (m_fnWaitEvent && handle) ? m_fnWaitEvent(handle, timeout) : nullptr;
}

