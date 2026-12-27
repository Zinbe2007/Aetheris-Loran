import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 输入引擎降级桩 (InputEngineStub)
// =============================================================================
// 仅在无 C++ 后端的 QML 热预览 / 单元测试环境中使用。
// 它明确报告引擎不可用，不生成任何虚假候选词；面板会进入英文/数字直输模式。
// =============================================================================

QtObject {
    id: stub

    property bool available: false
    property bool starting: false
    property bool sessionActive: false
    property bool chineseMode: false
    property bool chineseAvailable: false
    property bool clientSideCandidates: false
    property string preedit: ""
    property var candidates: []
    property int candidateIndex: 0
    property bool hasPrevPage: false
    property bool hasNextPage: false
    property string currentInputMethod: ""
    property string currentInputMethodLabel: ""
    property string statusText: "输入引擎未运行"
    property string statusDetail: "当前为 QML 预览环境，未注入 Fcitx 5 原生输入引擎。"
    property string lastError: "未注入 Fcitx 5 输入引擎"

    signal commitText(string text)
    signal deleteSurroundingText(int offset, int count)
    signal forwardKey(int sym, int state)
    signal engineError(string message)
    signal availabilityChanged()
    signal stateChanged()
    signal inputMethodChanged()
    signal statusChanged()

    function initialize() {}
    function beginSession() { return false }
    function endSession() {}
    function processKey(key, text, modifiers, autoRepeat) { return false }
    function processKeyEx(key, text, modifiers, isRelease, autoRepeat) { return false }
    function selectCandidate(index) {}
    function previousPage() {}
    function nextPage() {}
    function reset() {}
    function toggleLanguage() {}
    function setChineseMode(enabled) {}
    function refreshInputMethodState() {}
    function setStatusDetail(detail) {}
    function setSensitiveMode(sensitive) {}
}