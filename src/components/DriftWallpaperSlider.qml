import QtQuick
import ".."

FocusScope {
    id: root
    property var items: []
    property int activeIndex: 0
    property real progress: 0
    property real target: 0
    property real springVelocity: 0
    property bool dragging: false
    property bool reducedMotion: AppConfig.reducedMotion
    property bool active: true
    property bool loading: false
    property string loadingText: "Loading wallpapers…"
    property string emptyText: "No wallpapers in this collection"
    // Off where the surrounding view already shows these texts.
    property bool showPlaceholder: true
    property bool pointerFocus: false
    property real pointerVelocity: 0
    property real moved: 0
    property real startX: 0
    property real base: 0
    property real lastX: 0
    property real lastT: 0
    property real wheelAccumulator: 0
    property real lastWheelT: 0
    property string lastPath: ""
    readonly property bool focusVisible: activeFocus && !pointerFocus
    readonly property int count: items.length
    readonly property int windowSize: 9
    readonly property var selectedItem: items.length > 0 ? items[Math.min(activeIndex, items.length - 1)] : null

    // True 16:9 filmstrip cards sized to the strip height.
    readonly property real cardHeight: Math.max(58, Math.min(84, height - 10))
    readonly property real cardWidth: Math.round(cardHeight * 16 / 9)
    readonly property real cardGap: 10
    readonly property real cardStep: cardWidth + cardGap
    // Keep the strip full edge-to-edge instead of leaving a dead void on index 0 or count - 1.
    readonly property real visibleSpan: stage.width > 0 ? Math.max(1, (stage.width - 12) / cardStep) : 4
    readonly property real viewCenter: count <= visibleSpan
        ? Math.max(0, (count - 1) / 2)
        : clamp(progress, (visibleSpan - 1) / 2, count - 1 - (visibleSpan - 1) / 2)
    readonly property int firstVisibleIndex: Math.max(0, Math.min(Math.max(0, count - windowSize), Math.floor(viewCenter) - 4))
    signal selected(var item)

    activeFocusOnTab: true
    implicitHeight: 94
    Accessible.role: Accessible.List
    Accessible.name: "Wallpapers"
    Accessible.description: selectedItem
        ? selectedItem.name + (selectedItem.applied ? ", current wallpaper" : "") + ", " + (activeIndex + 1) + " of " + count
        : loading ? loadingText : emptyText

    function clamp(v, min, max) { return Math.min(max, Math.max(min, v)) }
    // Search results have no file yet, so they are identified by their key.
    function keyOf(item) { return item ? (item.key || item.path) : "" }
    function goTo(index) {
        if (items.length === 0) return
        const next = clamp(index, 0, items.length - 1)
        activeIndex = next
        target = next
        lastPath = keyOf(items[next])
        if (reducedMotion) progress = next
        selected(items[next])
    }
    function keyboardGoTo(index) {
        pointerFocus = false
        goTo(index)
    }
    function reset() {
        let next = 0
        let found = false
        if (lastPath) {
            for (let i = 0; i < items.length; i++) {
                if (keyOf(items[i]) === lastPath) { next = i; found = true; break }
            }
        }
        // A refresh or an appended page keeps the selected card where it is,
        // so the drift is not interrupted.
        if (!found || next !== activeIndex) {
            progress = next
            springVelocity = 0
        }
        activeIndex = next
        target = next
        const item = items[next] || null
        lastPath = keyOf(item)
        selected(item)
    }
    function cardAt(x, y) {
        let hit = -1
        let hitZ = -Infinity
        for (let i = 0; i < cards.count; ++i) {
            const card = cards.itemAt(i)
            if (!card || !card.visible || !card.wallpaper || card.opacity < 0.05 || card.z <= hitZ) continue
            const p = card.mapFromItem(stageArea, x, y)
            if (p.x >= 0 && p.y >= 0 && p.x <= card.width && p.y <= card.height) {
                hit = card.cardIndex
                hitZ = card.z
            }
        }
        return hit
    }
    // Touchpads deliver many small deltas per gesture; step once per wheel
    // notch (120) or per 64 px of smooth scrolling instead of once per event.
    function wheelBy(wheel) {
        if (count === 0) return false
        const smooth = wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0
        const delta = smooth ? (Math.abs(wheel.pixelDelta.y) >= Math.abs(wheel.pixelDelta.x) ? wheel.pixelDelta.y : wheel.pixelDelta.x)
                             : (Math.abs(wheel.angleDelta.y) >= Math.abs(wheel.angleDelta.x) ? wheel.angleDelta.y : wheel.angleDelta.x)
        if (delta === 0) return true
        const now = Date.now()
        if (now - lastWheelT > 240 || Math.sign(delta) !== Math.sign(wheelAccumulator)) wheelAccumulator = 0
        lastWheelT = now
        wheelAccumulator += delta
        const threshold = smooth ? 64 : 120
        const steps = Math.trunc(wheelAccumulator / threshold)
        if (steps !== 0) {
            wheelAccumulator -= steps * threshold
            goTo(activeIndex - steps)
        }
        return true
    }

    onItemsChanged: reset()
    onActiveFocusChanged: if (!activeFocus) pointerFocus = false
    Keys.onLeftPressed: keyboardGoTo(activeIndex - 1)
    Keys.onRightPressed: keyboardGoTo(activeIndex + 1)
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Home) { keyboardGoTo(0); event.accepted = true }
        else if (event.key === Qt.Key_End) { keyboardGoTo(count - 1); event.accepted = true }
    }

    FrameAnimation {
        running: root.active && root.visible && !root.reducedMotion &&
                 !root.dragging && Math.abs(root.progress - root.target) + Math.abs(root.springVelocity) > 0.001
        onTriggered: {
            const dt = Math.min(frameTime, 1 / 30)
            root.springVelocity += ((root.target - root.progress) * 190 - root.springVelocity * 26) * dt
            root.progress += root.springVelocity * dt
            if (Math.abs(root.progress - root.target) < 0.001 && Math.abs(root.springVelocity) < 0.01) {
                root.progress = root.target
                root.springVelocity = 0
            }
        }
    }

    Item {
        id: stage
        anchors.fill: parent

        Text {
            anchors.centerIn: parent
            width: parent.width - 48
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: root.count > 0 || !root.showPlaceholder ? "" : root.loading ? root.loadingText : root.emptyText
            color: Theme.muted
            font.family: Theme.fontFamily
            font.pixelSize: 12
            renderType: Text.NativeRendering
        }

        RoundedClip {
            anchors.fill: parent
            radius: 10

            Repeater {
                id: cards
                model: root.windowSize
                delegate: Item {
                    id: card
                    readonly property int cardIndex: root.firstVisibleIndex + ((index - root.firstVisibleIndex) % root.windowSize + root.windowSize) % root.windowSize
                    readonly property var wallpaper: root.items[cardIndex] || null
                    readonly property real d: cardIndex - root.viewCenter
                    readonly property real selDist: Math.abs(cardIndex - root.progress)
                    readonly property bool isSelected: cardIndex === root.activeIndex
                    width: root.cardWidth
                    height: root.cardHeight
                    x: stage.width / 2 - width / 2 + d * root.cardStep
                    y: (stage.height - height) / 2
                    scale: root.reducedMotion ? (isSelected ? 1.0 : 0.94)
                                              : 1.0 - Math.min(selDist, 1.0) * 0.065
                    opacity: root.reducedMotion ? 1.0
                                                : 1.0 - Math.min(selDist, 1.0) * 0.26
                    z: isSelected ? 20 : 10
                    visible: !!wallpaper && Math.abs(d) < (root.visibleSpan / 2 + 1.4)

                    Rectangle {
                        id: cardVisual
                        anchors.fill: parent
                        radius: 9
                        color: Theme.cardBase

                        RoundedClip {
                            anchors.fill: parent
                            radius: cardVisual.radius

                            Image {
                                id: thumb
                                anchors.fill: parent
                                source: card.visible && card.wallpaper ? card.wallpaper.thumb || card.wallpaper.url : ""
                                sourceSize.width: 360
                                sourceSize.height: 204
                                asynchronous: true
                                fillMode: Image.PreserveAspectCrop
                                retainWhileLoading: true
                            }
                            Text {
                                anchors.centerIn: parent
                                visible: thumb.status === Image.Error
                                text: "No preview"
                                color: Theme.muted
                                font.family: Theme.fontFamily
                                font.pixelSize: 11
                            }
                            // Active desktop marker: clean tiny dot pill.
                            Rectangle {
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: 6
                                width: 8; height: 8; radius: 4
                                color: Theme.success
                                border.color: Theme.scrim
                                border.width: 1
                                visible: !!card.wallpaper && card.wallpaper.applied
                            }
                        }

                        // Specular hairline frame overlaid on top of the image.
                        Rectangle {
                            anchors.fill: parent
                            radius: cardVisual.radius
                            color: "transparent"
                            border.color: card.isSelected ? Theme.selectedEdge : Theme.edge
                            border.width: card.isSelected ? 2 : 1
                        }
                    }
                }
            }

            // Soft edge fades when items extend beyond the visible rail.
            Rectangle {
                width: 44; height: parent.height
                anchors.left: parent.left
                visible: root.count > root.visibleSpan && root.viewCenter > (root.visibleSpan - 1) / 2 + 0.05
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0; color: Theme.fade }
                    GradientStop { position: 1; color: Theme.alpha(Theme.fade, 0) }
                }
            }
            Rectangle {
                width: 44; height: parent.height
                anchors.right: parent.right
                visible: root.count > root.visibleSpan && root.viewCenter < root.count - 1 - (root.visibleSpan - 1) / 2 - 0.05
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0; color: Theme.alpha(Theme.fade, 0) }
                    GradientStop { position: 1; color: Theme.fade }
                }
            }
        }

        MouseArea {
            id: stageArea
            anchors.fill: parent
            z: 100
            hoverEnabled: true
            cursorShape: root.count === 0 ? Qt.ArrowCursor : root.dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
            onPressed: mouse => {
                if (root.count === 0) { mouse.accepted = false; return }
                root.pointerFocus = true
                root.forceActiveFocus()
                root.dragging = true
                root.startX = mouse.x
                root.base = root.progress
                root.lastX = mouse.x
                root.lastT = Date.now()
                root.pointerVelocity = 0
                root.moved = 0
            }
            onPositionChanged: mouse => {
                if (!root.dragging) return
                const dx = mouse.x - root.startX
                root.moved = Math.max(root.moved, Math.abs(dx))
                const now = Date.now(), dt = now - root.lastT
                if (dt > 0) root.pointerVelocity = (mouse.x - root.lastX) / dt
                root.lastX = mouse.x
                root.lastT = now
                let raw = root.base - dx / root.cardStep
                if (raw < 0) raw *= 0.35
                else if (raw > root.count - 1) raw = root.count - 1 + (raw - root.count + 1) * 0.35
                root.progress = raw
                root.springVelocity = 0
            }
            onReleased: mouse => {
                if (!root.dragging) return
                root.dragging = false
                if (Date.now() - root.lastT > 100) root.pointerVelocity = 0
                if (root.moved < 6) {
                    const hit = root.cardAt(mouse.x, mouse.y)
                    if (hit >= 0) root.goTo(hit)
                    else root.goTo(root.activeIndex)
                    return
                }
                const next = Math.abs(root.pointerVelocity) > 0.35 && root.moved > 12
                           ? (root.pointerVelocity < 0 ? Math.ceil(root.progress) : Math.floor(root.progress))
                           : Math.round(root.progress)
                root.goTo(next)
            }
            onCanceled: { root.dragging = false; root.goTo(Math.round(root.progress)) }
            onWheel: wheel => { wheel.accepted = root.wheelBy(wheel) }
        }

        // Floating glass navigation chevrons on the edges.
        Repeater {
            model: [-1, 1]
            delegate: Rectangle {
                id: navChip
                readonly property bool available: modelData < 0 ? root.activeIndex > 0 : root.activeIndex < root.count - 1
                anchors.verticalCenter: parent.verticalCenter
                x: modelData < 0 ? 6 : parent.width - width - 6
                z: 150
                width: 28; height: 28; radius: 14
                color: chipArea.containsMouse ? Theme.pillHover : Theme.pill
                border.color: Theme.edge
                border.width: 1
                opacity: available && (stageArea.containsMouse || chipArea.containsMouse || root.focusVisible) ? 1 : 0
                visible: opacity > 0
                Behavior on opacity { NumberAnimation { duration: root.reducedMotion ? 0 : Theme.fast } }
                Accessible.role: Accessible.Button
                Accessible.name: modelData < 0 ? "Previous wallpaper" : "Next wallpaper"
                Accessible.onPressAction: if (available) root.goTo(root.activeIndex + modelData)

                Text {
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -1
                    text: modelData < 0 ? "‹" : "›"
                    color: Theme.foreground
                    font.family: Theme.fontFamily
                    font.pixelSize: 18
                    font.weight: Font.Medium
                }
                MouseArea {
                    id: chipArea
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: navChip.available
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.goTo(root.activeIndex + modelData)
                }
            }
        }
    }

    Rectangle {
        anchors.fill: stage
        anchors.margins: -2
        radius: 12
        color: "transparent"
        border.color: Theme.focusEdge
        border.width: Theme.focusWidth
        visible: root.focusVisible
    }
}
