import QtQuick
import ".."

FocusScope {
    id: root
    property string text: ""
    property bool selected: false
    property real radius: 9
    property int fontSize: 12
    property Component icon: null
    property bool pointerFocus: false
    readonly property bool focusVisible: activeFocus && !pointerFocus
    readonly property real iconSpace: iconLoader.active ? iconLoader.width + (text ? content.spacing : 0) : 0
    signal clicked()

    implicitWidth: (text ? label.implicitWidth : 0) + iconSpace + (text ? 26 : 16)
    implicitHeight: 36
    activeFocusOnTab: enabled
    opacity: enabled ? 1 : 0.4
    scale: pointer.pressed && enabled ? 0.98 : 1
    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.onPressAction: if (enabled) clicked()
    onActiveFocusChanged: if (!activeFocus) pointerFocus = false
    Keys.onReturnPressed: event => { if (enabled) clicked(); event.accepted = true }
    Keys.onEnterPressed: event => { if (enabled) clicked(); event.accepted = true }
    Keys.onSpacePressed: event => { if (enabled) clicked(); event.accepted = true }

    Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast; easing.type: Easing.OutCubic } }
    Behavior on scale { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : 80; easing.type: Easing.OutQuad } }

    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: pointer.pressed ? Theme.panelPressed : pointer.containsMouse ? Theme.panelRaised : Theme.panel
        border.color: root.focusVisible ? Theme.focusEdge : root.selected ? Theme.selectedEdge : "transparent"
        border.width: root.focusVisible ? Theme.focusWidth : root.selected ? 1 : 0
        Behavior on color { ColorAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast } }
    }

    Row {
        id: content
        anchors.centerIn: parent
        spacing: 6
        Loader {
            id: iconLoader
            anchors.verticalCenter: parent.verticalCenter
            active: root.icon !== null
            visible: active
            sourceComponent: root.icon
        }
        Text {
            id: label
            visible: root.text !== ""
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, Math.max(0, root.width - 16 - root.iconSpace))
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: root.text
            color: Theme.foreground
            font.family: Theme.fontFamily
            font.pixelSize: root.fontSize
            font.weight: Font.Medium
            renderType: Text.NativeRendering
        }
    }

    MouseArea {
        id: pointer
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: {
            root.pointerFocus = true
            root.forceActiveFocus()
            root.clicked()
        }
    }
}
