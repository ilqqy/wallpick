import QtQuick
import ".."

// macOS-style segmented control with a smooth sliding glass pill indicator.
Rectangle {
    id: root
    property var model: []
    property string currentKey: ""
    property bool reducedMotion: AppConfig.reducedMotion
    signal activated(string key, bool viaKeyboard)

    readonly property int activeIndex: {
        for (let i = 0; i < model.length; ++i)
            if (model[i].key === currentKey) return i
        return -1
    }

    implicitHeight: 32
    radius: 10
    color: Theme.segmentTrack
    border.color: Theme.border
    border.width: 1

    // Sliding glass pill behind the active segment.
    Rectangle {
        id: indicator
        readonly property Item targetItem: root.activeIndex >= 0 && segments.count > root.activeIndex ? segments.itemAt(root.activeIndex) : null
        x: targetItem ? row.x + targetItem.x : 3
        y: 3
        width: targetItem ? targetItem.width : 0
        height: root.height - 6
        radius: 7.5
        color: Theme.segmentActive
        border.color: Theme.edge
        border.width: 1
        visible: root.activeIndex >= 0 && !!targetItem

        Rectangle {
            x: 8; y: 1
            width: Math.max(0, parent.width - 16)
            height: 1
            color: Theme.sheen
        }

        Behavior on x {
            NumberAnimation {
                duration: root.reducedMotion ? 0 : 220
                easing.type: Easing.OutCubic
            }
        }
        Behavior on width {
            NumberAnimation {
                duration: root.reducedMotion ? 0 : 220
                easing.type: Easing.OutCubic
            }
        }
    }

    Row {
        id: row
        anchors.fill: parent
        anchors.margins: 3
        spacing: 2

        Repeater {
            id: segments
            model: root.model
            delegate: FocusScope {
                id: tab
                readonly property bool isSelected: modelData.key === root.currentKey
                property bool pointerFocus: false
                readonly property bool focusVisible: activeFocus && !pointerFocus

                width: (row.width - (root.model.length - 1) * row.spacing) / Math.max(1, root.model.length)
                height: row.height
                activeFocusOnTab: true
                Accessible.role: Accessible.PageTab
                Accessible.name: modelData.label
                Accessible.description: modelData.hint || ""
                Accessible.checked: isSelected
                Accessible.onPressAction: root.activated(modelData.key, true)
                onActiveFocusChanged: if (!activeFocus) pointerFocus = false

                Keys.onReturnPressed: event => { root.activated(modelData.key, true); event.accepted = true }
                Keys.onEnterPressed: event => { root.activated(modelData.key, true); event.accepted = true }
                Keys.onSpacePressed: event => { root.activated(modelData.key, true); event.accepted = true }

                Rectangle {
                    anchors.fill: parent
                    radius: 7.5
                    color: tabArea.containsMouse && !tab.isSelected ? Theme.panel : "transparent"
                    border.color: tab.focusVisible ? Theme.focusEdge : "transparent"
                    border.width: tab.focusVisible ? Theme.focusWidth : 0
                    Behavior on color { ColorAnimation { duration: root.reducedMotion ? 0 : Theme.fast } }
                }

                Text {
                    id: label
                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, Math.max(0, parent.width - 10))
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    text: modelData.label
                    color: tab.isSelected ? Theme.foreground : tabArea.containsMouse ? Theme.foreground : Theme.muted
                    font.family: Theme.fontFamily
                    font.pixelSize: 12
                    font.weight: tab.isSelected ? Font.DemiBold : Font.Medium
                    renderType: Text.NativeRendering
                    Behavior on color { ColorAnimation { duration: root.reducedMotion ? 0 : Theme.fast } }
                }

                MouseArea {
                    id: tabArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        tab.pointerFocus = true
                        tab.forceActiveFocus()
                        root.activated(modelData.key, false)
                    }
                }
            }
        }
    }
}
