import QtQuick
import "../theme"
import "../components"

// =============================================================================
// Aetheris 观澜 · Loran - 开源软件声明 / 第三方许可证
// =============================================================================
// 数据来自 licenses/notices.json（由构建依赖实际生成）。页面不手写组件清单。
// 遥控器：上下选择组件，右进入许可证正文，上下滚动，左/返回回到列表。
// =============================================================================

FocusScope {
    id: panel

    required property Theme theme
    property var backend: null
    property bool active: false
    property bool fontMode: false
    property int componentIndex: 0
    property string focusArea: "list"

    signal closed()

    readonly property var components: {
        if (!backend) return []
        return fontMode ? (backend.fontNotices || []) : (backend.components || [])
    }
    readonly property var selected: (componentIndex >= 0 && componentIndex < components.length)
                                    ? components[componentIndex] : null
    readonly property string licenseId: selected ? String(selected.licenseId || "") : ""
    readonly property string licenseBody: {
        if (!selected || !backend) return ""
        return backend.licenseText(String(selected.licenseId || ""))
    }

    visible: active
    focus: active
    enabled: active

    function open(componentId) {
        var reqId = String(componentId || "")
        var fonts = (backend && backend.fontNotices) ? backend.fontNotices : []
        var isFont = false
        for (let f = 0; f < fonts.length; ++f) {
            if (reqId !== "" && String(fonts[f].id) === reqId) {
                isFont = true
                break
            }
        }
        fontMode = isFont
        active = true
        focusArea = "list"
        componentIndex = 0
        if (reqId !== "") {
            for (let i = 0; i < components.length; ++i) {
                if (String(components[i].id) === reqId) {
                    componentIndex = i
                    break
                }
            }
        }
        forceActiveFocus()
    }

    function close() {
        active = false
        closed()
    }

    function moveSelection(delta) {
        if (components.length === 0) return
        componentIndex = (componentIndex + delta + components.length) % components.length
        licenseScroll.contentY = 0
    }

    function scrollLicense(delta) {
        var maxY = Math.max(0, licenseScroll.contentHeight - licenseScroll.height)
        licenseScroll.contentY = Math.max(0, Math.min(maxY, licenseScroll.contentY + delta))
    }

    function handleGamepadAction(action) {
        if (!active) return false
        if (action === "up") {
            if (focusArea === "text") scrollLicense(-Math.round(licenseScroll.height * 0.6))
            else moveSelection(-1)
        } else if (action === "down") {
            if (focusArea === "text") scrollLicense(Math.round(licenseScroll.height * 0.6))
            else moveSelection(1)
        } else if (action === "right") {
            if (focusArea === "list") focusArea = "text"
        } else if (action === "left") {
            if (focusArea === "text") focusArea = "list"
        } else if (action === "confirm") {
            focusArea = "text"
        } else if (action === "back") {
            if (focusArea === "text") focusArea = "list"
            else close()
        }
        return true
    }

    function handleBack() {
        if (!active) return false
        if (focusArea === "text") { focusArea = "list"; return true }
        close()
        return true
    }

    Keys.onPressed: function(event) {
        var handled = true
        if (event.key === Qt.Key_Up) handleGamepadAction("up")
        else if (event.key === Qt.Key_Down) handleGamepadAction("down")
        else if (event.key === Qt.Key_Left) handleGamepadAction("left")
        else if (event.key === Qt.Key_Right) handleGamepadAction("right")
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) handleGamepadAction("confirm")
        else if (event.key === Qt.Key_Escape || event.key === Qt.Key_Back) handleBack()
        else handled = false
        if (handled) event.accepted = true
    }

    readonly property color bg: theme.paper
    readonly property color card: theme.paperCard
    readonly property color cardHover: theme.paperHover
    readonly property color ink: theme.ink
    readonly property color inkMuted: theme.inkMuted
    readonly property color accent: theme.accentWarm
    readonly property color line: theme.hairline
    readonly property color focusColor: theme.focusWarm

    Rectangle {
        anchors.fill: parent
        color: panel.bg

        // 顶栏
        Item {
            id: header
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Math.round(78 * theme.uiScale)

            Text {
                anchors.left: parent.left
                anchors.leftMargin: Math.round(36 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                text: panel.fontMode ? "字体授权声明" : "开源软件声明"
                font.family: theme.fontFamily
                font.pixelSize: Math.round(24 * theme.uiScale)
                font.weight: Font.DemiBold
                color: panel.ink
            }
            Text {
                anchors.left: parent.left
                anchors.leftMargin: Math.round(222 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                text: panel.backend ? ("· 共 " + panel.components.length + " 项") : ""
                font.family: theme.fontFamily
                font.pixelSize: Math.round(13 * theme.uiScale)
                color: panel.inkMuted
            }
            Text {
                anchors.right: parent.right
                anchors.rightMargin: Math.round(36 * theme.uiScale)
                anchors.verticalCenter: parent.verticalCenter
                text: panel.backend ? panel.backend.generatedAt : ""
                font.family: theme.fontFamily
                font.pixelSize: Math.round(12 * theme.uiScale)
                color: panel.inkMuted
            }
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: panel.line
            }
        }

        Row {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            anchors.bottom: footer.top
            anchors.margins: Math.round(30 * theme.uiScale)
            spacing: Math.round(20 * theme.uiScale)

            // 组件列表
            Rectangle {
                width: Math.round(parent.width * 0.40)
                height: parent.height
                radius: Math.round(theme.radiusMd * 1.2)
                color: panel.card
                border.width: 1
                border.color: panel.line

                ListView {
                    id: componentList
                    anchors.fill: parent
                    anchors.margins: Math.round(10 * theme.uiScale)
                    clip: true
                    spacing: Math.round(4 * theme.uiScale)
                    model: panel.components
                    currentIndex: panel.componentIndex
                    boundsBehavior: Flickable.StopAtBounds
                    onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

                    delegate: Rectangle {
                        width: componentList.width
                        height: Math.round(62 * theme.uiScale)
                        radius: Math.round(theme.radiusSm)
                        color: panel.focusArea === "list" && index === panel.componentIndex
                               ? panel.cardHover : "transparent"
                        border.width: panel.focusArea === "list" && index === panel.componentIndex
                                      ? Math.round(2 * theme.uiScale) : 0
                        border.color: panel.focusColor

                        Column {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(14 * theme.uiScale)
                            anchors.right: parent.right
                            anchors.rightMargin: Math.round(10 * theme.uiScale)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Math.round(3 * theme.uiScale)
                            Text {
                                width: parent.width
                                text: String(modelData.name || "")
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(14 * theme.uiScale)
                                font.weight: Font.Medium
                                color: panel.ink
                                elide: Text.ElideMiddle
                            }
                            Text {
                                width: parent.width
                                text: String(modelData.version || "") + " · "
                                      + String(modelData.license || "")
                                font.family: theme.fontFamily
                                font.pixelSize: Math.round(12 * theme.uiScale)
                                color: panel.inkMuted
                                elide: Text.ElideRight
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                panel.componentIndex = index
                                panel.focusArea = "text"
                            }
                        }
                    }
                }
            }

            // 详情
            Rectangle {
                width: parent.width - Math.round(parent.width * 0.40) - parent.spacing
                height: parent.height
                radius: Math.round(theme.radiusMd * 1.2)
                color: panel.card
                border.width: 1
                border.color: panel.line

                Column {
                    anchors.fill: parent
                    anchors.margins: Math.round(24 * theme.uiScale)
                    spacing: Math.round(8 * theme.uiScale)

                    Text {
                        width: parent.width
                        text: panel.selected ? String(panel.selected.name || "") : "未选择组件"
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(20 * theme.uiScale)
                        font.weight: Font.DemiBold
                        color: panel.ink
                        elide: Text.ElideRight
                    }
                    Text {
                        width: parent.width
                        text: panel.selected
                              ? ("版本 " + String(panel.selected.version || "—")
                                 + " · " + String(panel.selected.license || ""))
                              : ""
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        color: panel.inkMuted
                    }
                    Text {
                        width: parent.width
                        text: panel.selected
                              ? (String(panel.selected.categoryLabel || "")
                                 + (panel.selected.distributed ? " · 随产品分发" : " · 不由 Aetheris 打包"))
                              : ""
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        color: panel.accent
                    }
                    Text {
                        width: parent.width
                        text: panel.selected ? String(panel.selected.url || "") : ""
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        color: theme.accentSage
                        elide: Text.ElideRight
                    }
                    Text {
                        width: parent.width
                        text: panel.selected ? String(panel.selected.copyright || "") : ""
                        font.family: theme.fontFamily
                        font.pixelSize: Math.round(12 * theme.uiScale)
                        color: panel.inkMuted
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        width: parent.width
                        height: 1
                        color: panel.line
                    }

                    Flickable {
                        id: licenseScroll
                        width: parent.width
                        height: parent.height - Math.round(150 * theme.uiScale)
                        clip: true
                        contentWidth: width
                        contentHeight: licenseTextItem.height
                        boundsBehavior: Flickable.StopAtBounds

                        Text {
                            id: licenseTextItem
                            width: licenseScroll.width
                            text: panel.licenseBody
                            wrapMode: Text.WrapAnywhere
                            font.family: theme.fontFamily
                            font.pixelSize: Math.round(12 * theme.uiScale)
                            lineHeight: 1.45
                            color: panel.focusArea === "text" ? panel.ink : panel.inkMuted
                        }
                    }
                }
            }
        }

        Item {
            id: footer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Math.round(40 * theme.uiScale)
            Text {
                anchors.centerIn: parent
                text: panel.focusArea === "text"
                      ? "上下 滚动许可证   返回 回到列表"
                      : "上下 选择组件   确认/右 阅读许可证   返回 退出"
                font.family: theme.fontFamily
                font.pixelSize: Math.round(12 * theme.uiScale)
                color: panel.inkMuted
            }
        }
    }
}
