import QtQuick
import ".."

FocusScope {
    id: root
    property string text: "Apply Wallpaper"
    property bool reducedMotion: AppConfig.reducedMotion
    property bool pointerFocus: false
    readonly property bool focusVisible: activeFocus && !pointerFocus
    property real hoverAmount: pointer.containsMouse && enabled ? 1 : 0
    property real pressAmount: pointer.pressed && enabled ? 1 : 0
    signal clicked()

    width: 148
    height: 36
    activeFocusOnTab: enabled
    opacity: enabled ? 1 : 0.45
    scale: pressAmount > 0 ? 0.975 : 1
    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.onPressAction: if (enabled) clicked()
    onActiveFocusChanged: if (!activeFocus) pointerFocus = false

    Behavior on opacity { NumberAnimation { duration: root.reducedMotion ? 0 : Theme.fast; easing.type: Easing.OutQuad } }
    Behavior on scale { NumberAnimation { duration: root.reducedMotion ? 0 : 90; easing.type: Easing.OutQuad } }
    Behavior on hoverAmount { NumberAnimation { duration: root.reducedMotion ? 0 : 160; easing.type: Easing.OutCubic } }
    Behavior on pressAmount { NumberAnimation { duration: root.reducedMotion ? 0 : 80; easing.type: Easing.OutQuad } }

    Rectangle {
        id: glass
        anchors.fill: parent
        radius: 10
        border.width: 1
        border.color: root.hoverAmount > 0 ? Theme.primaryGlassEdgeHover : Theme.primaryGlassEdge
        gradient: Gradient {
            GradientStop { position: 0; color: Theme.primaryGlassTop }
            GradientStop { position: 0.55; color: Theme.primaryGlassMiddle }
            GradientStop { position: 1; color: Theme.primaryGlassBottom }
        }

        // Soft top highlight like native macOS accent buttons.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: Math.max(1, parent.radius - 1)
            gradient: Gradient {
                GradientStop { position: 0; color: Theme.primaryGlassSheen }
                GradientStop { position: 0.5; color: Theme.alpha(Theme.primaryGlassSheen, 0) }
            }
            opacity: 0.55 + root.hoverAmount * 0.35
        }
        Rectangle {
            x: 12; y: 1
            width: Math.max(0, parent.width - 24); height: 1
            color: Theme.primaryGlassLine
            opacity: 0.7 + root.hoverAmount * 0.3
        }
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: Theme.alpha(Qt.rgba(0, 0, 0, 1), 0.16)
            opacity: root.pressAmount
        }
    }

    Text {
        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.width - 24)
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        text: root.text
        color: Theme.primaryGlassText
        font.family: Theme.fontFamily
        font.pixelSize: 13
        font.weight: Font.DemiBold
        renderType: Text.NativeRendering
    }

    Rectangle {
        anchors.fill: parent
        anchors.margins: -3
        radius: 13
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
