import QtQuick
import "../theme"

// =============================================================================
// Aetheris 观澜 · Loran - 大屏屏幕键盘 (InputKeyboard)
// =============================================================================
// 职责：
// 1. 渲染字母 / 数字 / 符号三套键位，所有尺寸来自 Theme 缩放令牌；
// 2. 暴露 rows 供输入面板做空间焦点计算，不自行抢焦点；
// 3. 按键只发出语义 action，不直接修改文本。
// =============================================================================

Item {
    id: keyboard

    required property Theme theme
    property bool dark: false
    property bool symbols: false
    property bool shift: false
    property bool chineseMode: false
    property bool chineseAvailable: true
    property bool masked: false
    property int focusRow: 0
    property int focusCol: 0
    property bool focusActive: true

    readonly property real keySpacing: Math.round(6 * theme.uiScale)
    readonly property int rowHeight: Math.round(46 * theme.uiScale)

    signal keyActivated(string label, string action)

    readonly property var rows: buildRows()

    function letterLabel(letter) {
        if (keyboard.shift && letter.length === 1 && letter >= "a" && letter <= "z")
            return letter.toUpperCase()
        return letter
    }

    function buildRows() {
        if (keyboard.symbols) {
            return [
                [
                    { label: "!", action: "char", width: 1.0 },
                    { label: "@", action: "char", width: 1.0 },
                    { label: "#", action: "char", width: 1.0 },
                    { label: "$", action: "char", width: 1.0 },
                    { label: "%", action: "char", width: 1.0 },
                    { label: "^", action: "char", width: 1.0 },
                    { label: "&", action: "char", width: 1.0 },
                    { label: "*", action: "char", width: 1.0 },
                    { label: "(", action: "char", width: 1.0 },
                    { label: ")", action: "char", width: 1.0 }
                ],
                [
                    { label: "-", action: "char", width: 1.0 },
                    { label: "_", action: "char", width: 1.0 },
                    { label: "=", action: "char", width: 1.0 },
                    { label: "+", action: "char", width: 1.0 },
                    { label: "[", action: "char", width: 1.0 },
                    { label: "]", action: "char", width: 1.0 },
                    { label: "{", action: "char", width: 1.0 },
                    { label: "}", action: "char", width: 1.0 },
                    { label: ";", action: "char", width: 1.0 },
                    { label: ":", action: "char", width: 1.0 }
                ],
                [
                    { label: "'", action: "char", width: 1.0 },
                    { label: "\"", action: "char", width: 1.0 },
                    { label: ",", action: "char", width: 1.0 },
                    { label: ".", action: "char", width: 1.0 },
                    { label: "/", action: "char", width: 1.0 },
                    { label: "\\", action: "char", width: 1.0 },
                    { label: "|", action: "char", width: 1.0 },
                    { label: "~", action: "char", width: 1.0 },
                    { label: "`", action: "char", width: 1.0 },
                    { label: "⌫", action: "backspace", width: 1.35 }
                ],
                [
                    { label: "¥", action: "char", width: 1.0 },
                    { label: "€", action: "char", width: 1.0 },
                    { label: "£", action: "char", width: 1.0 },
                    { label: "©", action: "char", width: 1.0 },
                    { label: "®", action: "char", width: 1.0 },
                    { label: "°", action: "char", width: 1.0 },
                    { label: "×", action: "char", width: 1.0 },
                    { label: "÷", action: "char", width: 1.0 },
                    { label: "←", action: "cursorLeft", width: 1.1 },
                    { label: "→", action: "cursorRight", width: 1.1 }
                ],
                bottomRow(true)
            ]
        }

        return [
            [
                { label: "1", action: "char", width: 1.0 },
                { label: "2", action: "char", width: 1.0 },
                { label: "3", action: "char", width: 1.0 },
                { label: "4", action: "char", width: 1.0 },
                { label: "5", action: "char", width: 1.0 },
                { label: "6", action: "char", width: 1.0 },
                { label: "7", action: "char", width: 1.0 },
                { label: "8", action: "char", width: 1.0 },
                { label: "9", action: "char", width: 1.0 },
                { label: "0", action: "char", width: 1.0 }
            ],
            [
                { label: "q", action: "char", width: 1.0 },
                { label: "w", action: "char", width: 1.0 },
                { label: "e", action: "char", width: 1.0 },
                { label: "r", action: "char", width: 1.0 },
                { label: "t", action: "char", width: 1.0 },
                { label: "y", action: "char", width: 1.0 },
                { label: "u", action: "char", width: 1.0 },
                { label: "i", action: "char", width: 1.0 },
                { label: "o", action: "char", width: 1.0 },
                { label: "p", action: "char", width: 1.0 }
            ],
            [
                { label: "a", action: "char", width: 1.0 },
                { label: "s", action: "char", width: 1.0 },
                { label: "d", action: "char", width: 1.0 },
                { label: "f", action: "char", width: 1.0 },
                { label: "g", action: "char", width: 1.0 },
                { label: "h", action: "char", width: 1.0 },
                { label: "j", action: "char", width: 1.0 },
                { label: "k", action: "char", width: 1.0 },
                { label: "l", action: "char", width: 1.0 },
                { label: "⌫", action: "backspace", width: 1.35, hint: "退格" }
            ],
            [
                { label: "⇧", action: "shift", width: 1.2, active: keyboard.shift, hint: "大小写" },
                { label: "z", action: "char", width: 1.0 },
                { label: "x", action: "char", width: 1.0 },
                { label: "c", action: "char", width: 1.0 },
                { label: "v", action: "char", width: 1.0 },
                { label: "b", action: "char", width: 1.0 },
                { label: "n", action: "char", width: 1.0 },
                { label: "m", action: "char", width: 1.0 },
                { label: ",", action: "char", width: 1.0 },
                { label: ".", action: "char", width: 1.0 },
                { label: "?", action: "char", width: 1.0 },
                { label: "!", action: "char", width: 1.0 }
            ],
            bottomRow(false)
        ]
    }

    function bottomRow(symbolMode) {
        var languageLabel = keyboard.masked
            ? "英文"
            : (keyboard.chineseMode ? "中/英" : "英/中")
        var languageHint = keyboard.masked
            ? "密码输入"
            : (keyboard.chineseAvailable
                ? (keyboard.chineseMode ? "当前拼音" : "当前英文")
                : "未检测到拼音")
        var row = []
        if (!keyboard.masked)
            row.push({ label: languageLabel, action: "language", width: 1.5, hint: languageHint })
        row.push({ label: symbolMode ? "字母" : "符号", action: "symbols", width: 1.3 })
        row.push({ label: "空格", action: "space", width: 3.0 })
        row.push({ label: "清除", action: "clear", width: 1.2 })
        row.push({ label: "取消", action: "cancel", width: 1.4 })
        row.push({ label: "完成", action: "accept", width: 1.6, primary: true })
        return row
    }

    function rowLength(row) {
        return (row >= 0 && row < rows.length) ? rows[row].length : 0
    }

    function keyAt(row, col) {
        if (row < 0 || row >= rows.length)
            return null
        var keys = rows[row]
        if (col < 0 || col >= keys.length)
            return null
        return keys[col]
    }

    implicitHeight: layout.implicitHeight
    height: implicitHeight

    Column {
        id: layout
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: keyboard.keySpacing

        Repeater {
            model: keyboard.rows.length

            Row {
                id: keyRow
                required property int index
                readonly property var keys: keyboard.rows[index]

                anchors.horizontalCenter: parent.horizontalCenter
                spacing: keyboard.keySpacing
                height: keyboard.rowHeight

                Repeater {
                    model: keyRow.keys

                    InputKey {
                        required property var modelData
                        required property int index

                        theme: keyboard.theme
                        dark: keyboard.dark
                        label: modelData.action === "char"
                               ? keyboard.letterLabel(modelData.label)
                               : modelData.label
                        hint: modelData.hint || ""
                        widthUnits: modelData.width || 1.0
                        active: modelData.active === true
                        primary: modelData.primary === true
                        focused: keyboard.focusActive
                                 && keyboard.focusRow === keyRow.index
                                 && keyboard.focusCol === index

                        onActivated: {
                            keyboard.focusRow = keyRow.index
                            keyboard.focusCol = index
                            keyboard.keyActivated(modelData.label, modelData.action)
                        }
                    }
                }
            }
        }
    }
}