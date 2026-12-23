import QtQuick
import ".."

// Tag completions for the search field, in the style of the source menu.
Rectangle {
    id: root
    property var items: []
    property bool open: false
    property int currentIndex: -1
    signal chosen(var item)

    function move(step) {
        const count = items.length
        if (!count) return
        // From the field itself, Down enters at the top and Up at the bottom.
        if (currentIndex < 0) currentIndex = step > 0 ? 0 : count - 1
        else currentIndex = Math.max(0, Math.min(count - 1, currentIndex + step))
    }
    function compact(count) {
        return count >= 1000 ? Math.round(count / 1000) + "k" : String(count)
    }

    onItemsChanged: currentIndex = -1
    onOpenChanged: if (!open) currentIndex = -1

    width: 300
    height: column.implicitHeight + 10
    radius: 11
    color: Theme.popover
    border.color: Theme.edge
    border.width: 1
    visible: opacity > 0
    opacity: open ? 1 : 0
    Accessible.role: Accessible.List
    Accessible.name: "Tag suggestions"
    Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast; easing.type: Easing.OutCubic } }

    Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 5
        spacing: 2

        Repeater {
            model: root.items
            delegate: Rectangle {
                width: column.width
                height: 28
                radius: 7
                color: index === root.currentIndex ? Theme.panelRaised : "transparent"
                Accessible.role: Accessible.ListItem
                Accessible.name: modelData.name

                Text {
                    anchors.left: parent.left
                    anchors.right: postCount.left
                    anchors.leftMargin: 9
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    text: modelData.name
                    textFormat: Text.PlainText
                    color: Theme.foreground
                    font.family: Theme.fontFamily
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    renderType: Text.NativeRendering
                }
                Text {
                    id: postCount
                    anchors.right: parent.right
                    anchors.rightMargin: 9
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.compact(modelData.count)
                    color: Theme.muted
                    font.family: Theme.fontFamily
                    font.pixelSize: 11
                    renderType: Text.NativeRendering
                }
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: root.currentIndex = index
                    onClicked: root.chosen(modelData)
                }
            }
        }
    }
}
