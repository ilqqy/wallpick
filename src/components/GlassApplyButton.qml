import QtQuick
import ".."

FocusScope {
    id: root
    property string text: "Apply"
    property bool reducedMotion: AppConfig.reducedMotion
    property bool pointerFocus: false
    readonly property bool focusVisible: activeFocus && !pointerFocus
    signal clicked()

    width: 112
    height: 36
    activeFocusOnTab: enabled
    opacity: enabled ? 1 : 0.38
    scale: pointer.pressed && enabled ? 0.98 : 1
    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.onPressAction: if (enabled) clicked()
    onActiveFocusChanged: if (!activeFocus) pointerFocus = false

    Behavior on opacity { NumberAnimation { duration: root.reducedMotion ? 0 : Theme.fast; easing.type: Easing.OutQuad } }
    Behavior on scale { NumberAnimation { duration: root.reducedMotion ? 0 : 80; easing.type: Easing.OutQuad } }

    Rectangle {
        anchors.fill: parent
        radius: 9
        color: pointer.pressed ? Theme.primaryPressed
             : pointer.containsMouse ? Theme.primaryHover
             : Theme.primaryFill
        Behavior on color { ColorAnimation { duration: root.reducedMotion ? 0 : Theme.fast } }
    }

    Text {
        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.width - 20)
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        text: root.text
        color: Theme.primaryText
        font.family: Theme.fontFamily
        font.pixelSize: 13
        font.weight: Font.DemiBold
        renderType: Text.NativeRendering
    }

    Rectangle {
        anchors.fill: parent
        anchors.margins: -3
        radius: 12
        color: "transparent"
        border.width: Theme.focusWidth
        border.color: Theme.focusEdge
        visible: root.focusVisible
    }

    MouseArea {
        id: pointer
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        enabled: root.enabled
        onClicked: {
            root.pointerFocus = true
            root.forceActiveFocus()
            root.clicked()
        }
    }

    Keys.onReturnPressed: event => { if (enabled) clicked(); event.accepted = true }
    Keys.onEnterPressed: event => { if (enabled) clicked(); event.accepted = true }
    Keys.onSpacePressed: event => { if (enabled) clicked(); event.accepted = true }
}
