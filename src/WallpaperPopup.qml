import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import "components"
import "."

PanelWindow {
    id: window
    property var service
    property string sourceKey: "recent"
    readonly property var selectedItem: gallery.selectedItem
    // Search results that are not downloaded yet have no local path.
    readonly property bool selectedRemote: !!selectedItem && !!selectedItem.remote
    property string selectedPath: selectedItem && !selectedItem.remote ? selectedItem.path : ""
    // Some boards' previews only load through the backend's local cache; until
    // it has one, the blurred card thumbnail stands in.
    readonly property bool selectedNeedsFetch: selectedRemote && !!selectedItem.previewFetch
    property string selectedUrl: previewUrl(selectedItem)
    property string displayUrl: ""
    property string displayedUrl: ""
    property string previewError: ""
    property int warmIndex: 0
    readonly property bool previewReady: heroImage.status === Image.Ready && displayUrl === selectedUrl && !!selectedUrl
    property string fetchMode: "randomanime"
    property bool sourceMenuOpen: false
    property int menuIndex: 0
    readonly property var libraryTabs: AppConfig.sourceInfo.filter(source => !source.command)
    readonly property var searchSources: AppConfig.sourceInfo.filter(source => !!source.command)
    readonly property string fetchSourceKey: sourceForCommand(fetchMode) || "anime"
    readonly property string fetchSourceName: commandLabel(fetchMode) || "Anime"
    // The gallery shows search results instead of a folder until a source
    // tab or "Back" is chosen.
    property bool showingResults: false
    property string sourceBeforeResults: "recent"
    property string searchedText: ""
    property alias queryText: query.text
    property bool focusResults: false
    readonly property var galleryItems: showingResults ? resultItems(service.results, service.resultsSource)
                                                       : sourceItems(sourceKey)
    readonly property string busyOperation: service && service.busy ? String(service.operation || "") : ""
    readonly property string busyLabel: busyOperation === "" ? ""
        : busyOperation === "Apply" ? "Applying…"
        : busyOperation === "ApplyResult" || busyOperation === "FavoriteResult" ? "Downloading…"
        : busyOperation === "Favorite" ? "Saving…"
        : busyOperation === "Unfavorite" ? "Removing…"
        : busyOperation === "Undo" ? "Restoring…"
        : "Fetching…"
    readonly property string heroPlaceholder: previewError ? previewError
        : !gallery.selectedItem ? (showingResults
            ? (service.searching ? "Searching…" : service.searchError || "No results\n" + noResultsHint())
            : service.scanning ? "Loading…" : "No wallpapers")
        : heroImage.status === Image.Loading && !displayedUrl && !(selectedRemote && heroThumb.status === Image.Ready) ? "Loading…"
        : ""
    // Logical screen size; the popup shrinks cleanly on shorter screens.
    readonly property int screenWidth: screen ? screen.width : 1920
    readonly property int screenHeight: screen ? screen.height : 1080
    // Compact Apple sheet: margins (32) + top bar (34) + filmstrip (94) + toolbar (82) + gaps (44).
    readonly property int chromeHeight: 286
    readonly property int preferredHeight: Math.ceil(chromeHeight + (implicitWidth - 32) * 9 / 16)
    readonly property bool selectedFavorite: !!selectedPath && !!selectedItem.favorite
    readonly property bool suggestionsOpen: opened && query.activeFocus && service.suggestions.length > 0
    property bool opened: false
    signal requestClose()

    visible: opened
    implicitWidth: Math.min(760, screenWidth - margins.right - 18)
    implicitHeight: Math.min(preferredHeight, screenHeight - margins.top - 16)
    color: "transparent"
    anchors.top: true
    anchors.right: true
    margins.top: 30
    margins.right: 18
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "wallpick"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: visible ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    function previewUrl(item) {
        return !item ? "" : item.remote && item.previewFetch ? (service.previewCache[item.key] || "")
             : (item.preview || item.url)
    }
    function sourceItems(key) {
        const data = service && service.catalog && service.catalog.sources ? service.catalog.sources[key] : null
        return data ? data.items : []
    }
    function sourceCount(key) { return sourceItems(key).length }
    function commandLabel(command) {
        const info = AppConfig.sourceInfo.find(source => source.command && source.command === command)
        return info ? info.label : ""
    }
    function sourceLabel(key) {
        const info = AppConfig.sourceInfo.find(source => source.key === key)
        return info ? info.label : ""
    }
    function sourceForCommand(command) {
        const info = AppConfig.sourceInfo.find(source => source.command && source.command === command)
        return info ? info.key : ""
    }
    // Results that were downloaded before (by name) behave like local files:
    // no second download, a full-quality preview, and the current marker.
    function resultItems(results, source) {
        const saved = {}
        for (const item of sourceItems(source))
            if (!item.remote) saved[item.name.replace(/\.[^.]*$/, "")] = item
        return results.map(result => {
            const local = saved[result.stem]
            return local ? Object.assign({}, result, { remote: false, path: local.path, preview: local.url,
                                                       applied: local.applied, favorite: local.favorite })
                         : Object.assign({}, result, { remote: true, path: "", applied: false, favorite: false })
        })
    }
    function leaveResults() {
        if (!showingResults) return
        showingResults = false
        focusResults = false
        service.clearSearch()
    }
    function chooseSource(key, viaKeyboard) {
        if (!AppConfig.sourceInfo.some(info => info.key === key))
            return
        sourceMenuOpen = false
        leaveResults()
        sourceKey = key
        warmIndex = 0
        const info = AppConfig.sourceInfo.find(source => source.key === key)
        if (info.command) fetchMode = info.command
        gallery.pointerFocus = !viaKeyboard
        gallery.forceActiveFocus()
    }
    function selectSearchSource(command) {
        const info = AppConfig.sourceInfo.find(source => source.command === command)
        if (!info) return
        sourceMenuOpen = false
        fetchMode = command
        if (showingResults) {
            search(service.shuffled)
        } else {
            query.forceActiveFocus()
        }
    }
    function toggleSourceMenu() {
        menuIndex = Math.max(0, searchSources.findIndex(source => source.command === fetchMode))
        sourceMenuOpen = !sourceMenuOpen
    }
    function moveInSourceMenu(step) {
        if (!sourceMenuOpen) toggleSourceMenu()
        else menuIndex = Math.max(0, Math.min(searchSources.length - 1, menuIndex + step))
    }
    function activateSourceMenu() {
        if (sourceMenuOpen) selectSearchSource(searchSources[menuIndex].command)
        else toggleSourceMenu()
    }
    function noResultsHint() {
        const booru = fetchSourceKey === "anime" || fetchSourceKey === "gooner"
        if (fetchSourceKey !== "workshop" && /[^\u0000-\u024f]/.test(searchedText))
            return "Try Latin letters, such as “madoka”"
        if (booru && searchedText.split(/\s+/).length > 2)
            return "Try fewer tags"
        return booru ? "Check the spelling or try Non-anime" : "Try other words or another source"
    }
    // Only boards with tags can complete them, and only at the end of the text.
    function requestSuggestions() {
        const typed = words()
        const last = typed.length ? typed[typed.length - 1].replace(/^-/, "") : ""
        if ((fetchSourceKey === "anime" || fetchSourceKey === "gooner") && last.length >= 2
                && !/\s$/.test(query.text) && query.cursorPosition === query.text.length)
            service.suggest(fetchSourceKey, typed)
        else
            service.clearSuggestions()
    }
    function closeSuggestions() {
        suggestDelay.stop()
        service.clearSuggestions()
    }
    function acceptSuggestion(item) {
        const typed = words()
        const sign = typed.length && typed[typed.length - 1].startsWith("-") ? "-" : ""
        typed.splice(Math.max(0, typed.length - item.replace), item.replace, sign + item.name)
        closeSuggestions()
        query.text = typed.join(" ") + " "
        query.cursorPosition = query.text.length
        query.forceActiveFocus()
    }
    // Letter shortcuts follow the Latin letter, or the physical key when the
    // active layout (such as Russian) types something else there. X11/Wayland
    // key codes: F 41, R 27, Z 52, / 61.
    function shortcutFor(key, scanCode) {
        if (key === Qt.Key_F || key === Qt.Key_R || key === Qt.Key_Z || key === Qt.Key_Slash) return key
        const nonLatin = key > 0xff && key < 0x01000000
        if (nonLatin && scanCode === 41) return Qt.Key_F
        if (nonLatin && scanCode === 27) return Qt.Key_R
        if (nonLatin && scanCode === 52) return Qt.Key_Z
        if (key === Qt.Key_Period && scanCode === 61) return Qt.Key_Slash
        return 0
    }
    function closeResults(viaKeyboard) { chooseSource(sourceBeforeResults, viaKeyboard) }
    function selectIndex(index) { gallery.goTo(index) }
    function words() {
        return query.text.trim() ? query.text.trim().split(/\s+/) : []
    }
    // "random" lists a random draw of the matches; nothing is applied either way.
    function search(random) {
        const key = fetchSourceKey
        closeSuggestions()
        if (!showingResults) sourceBeforeResults = sourceKey
        if (!service.search(key, words(), !!random)) return
        searchedText = query.text.trim()
        focusResults = true
        showingResults = true
        sourceKey = key
        gallery.lastPath = ""
        warmIndex = 0
    }
    function searchFor(key, text) {
        const info = AppConfig.sourceInfo.find(source => source.key === key)
        if (!info || !info.command) return
        fetchMode = info.command
        query.text = text
        search()
    }
    function loadMoreIfNeeded() {
        if (showingResults && service.resultsMore && !service.searching && gallery.count - gallery.activeIndex <= 5)
            service.searchMore()
    }
    function randomFromSource(key, viaKeyboard) {
        const info = AppConfig.sourceInfo.find(source => source.key === key)
        if (!info) return
        if (info.command) {
            fetchMode = info.command
            search(true)
            return
        }
        if (!sourceItems(key).length) return
        chooseSource(key, viaKeyboard)
        Qt.callLater(() => {
            const count = gallery.items.length
            if (!count) return
            let next = Math.floor(Math.random() * Math.max(1, count - 1))
            if (count > 1 && next >= gallery.activeIndex) next++
            gallery.goTo(next)
            service.error = ""
            service.message = ""
        })
    }
    function apply() {
        if (service.busy) return
        if (selectedRemote)
            service.applyResult(selectedItem)
        else if (selectedPath && previewReady)
            service.apply(selectedPath)
    }
    function favorite() {
        if (service.busy) return
        if (selectedRemote) {
            service.favoriteResult(selectedItem)
            return
        }
        if (!selectedPath || !previewReady) return
        if (selectedFavorite) service.unfavoriteSelected(selectedPath)
        else service.favoriteSelected(selectedPath)
    }
    function transitionTo(url) {
        if (displayUrl === url) return
        previewError = ""
        fadeOld.stop()
        if (displayedUrl && displayedUrl !== url && !AppConfig.reducedMotion) {
            oldImage.source = displayedUrl
            oldImage.opacity = 1
        }
        displayUrl = url
        if (!url) { oldImage.opacity = 0; displayedUrl = "" }
    }

    Connections {
        target: window.service
        function onActionFinished(operation, success) {
            if (!success) return
            if (operation === "Unfavorite" && window.sourceKey === "favorites" && !window.showingResults
                    && window.selectedPath === window.service.selectedForAction) {
                // The card is about to disappear; stay beside it, not at the start.
                const neighbor = gallery.items[gallery.activeIndex + 1] || gallery.items[gallery.activeIndex - 1]
                if (neighbor) gallery.lastPath = gallery.keyOf(neighbor)
            }
            const key = window.sourceForCommand(operation)
            if (key) {
                window.leaveResults()
                window.sourceKey = key
                gallery.lastPath = ""
                window.fetchMode = operation
            }
        }
        function onPreviewFailed(key) {
            if (window.selectedNeedsFetch && window.selectedItem.key === key)
                window.previewError = "The full preview could not be loaded"
        }
        function onSearchFinished(success) {
            if (!success) return
            // A page can come back nearly empty; keep going until the strip is full.
            Qt.callLater(window.loadMoreIfNeeded)
            if (!window.focusResults || (!gallery.count && window.service.resultsMore)) return
            window.focusResults = false
            if (gallery.count && (!query.activeFocus || query.text.trim() === window.searchedText)) {
                gallery.pointerFocus = !query.activeFocus
                gallery.forceActiveFocus()
            }
        }
        function onMessageChanged() {
            if (window.service.message) messageTimer.restart()
        }
    }

    Timer {
        id: messageTimer
        // Undo needs time to be noticed and reached.
        interval: window.service.undoable ? 8000 : 4000
        onTriggered: if (!window.service.busy) window.service.message = ""
    }

    onOpenedChanged: {
        if (opened) {
            sourceMenuOpen = false
            if (service) service.refresh()
            Qt.callLater(() => keyScope.forceActiveFocus())
        } else {
            sourceMenuOpen = false
            closeSuggestions()
        }
    }
    onSelectedUrlChanged: {
        // Cached local files (including pre-cached Danbooru previews) transition immediately.
        if (selectedRemote && !selectedUrl.startsWith("file://")) {
            remotePreviewDelay.restart()
        } else {
            remotePreviewDelay.stop()
            Qt.callLater(() => transitionTo(selectedUrl))
        }
    }
    onSelectedItemChanged: {
        if (selectedNeedsFetch) {
            previewError = ""
            remotePreviewDelay.restart()
        }
    }

    Timer {
        id: remotePreviewDelay
        interval: 60
        onTriggered: {
            window.transitionTo(window.selectedUrl)
            if (window.selectedNeedsFetch && !window.selectedUrl)
                window.service.fetchPreview(window.selectedItem)
        }
    }

    Binding { target: window.service; property: "keepResults"; value: gallery.activeIndex + 6 }
    // The selection loads first; its neighbours follow once it is on screen.
    onPreviewReadyChanged: if (previewReady) warmIndex = gallery.activeIndex

    // Warm Qt's image cache for neighbouring previews: slow hosts, large local files.
    // Qt drops a large image as soon as nothing shows it, so each slot keeps its
    // item while it is within one step back and two ahead of the last picture shown;
    // the hero then takes the picture over instead of downloading it again.
    Repeater {
        model: window.opened ? 4 : 0
        delegate: Image {
            readonly property var neighbor: {
                const first = window.warmIndex - 1
                const idx = first + ((index - first) % 4 + 4) % 4
                return idx >= 0 && idx < window.galleryItems.length ? window.galleryItems[idx] : null
            }
            visible: false
            asynchronous: true
            sourceSize.width: 1600
            sourceSize.height: 900
            // Part of Qt's cache key: it must match heroImage or the hero
            // downloads the same picture again.
            fillMode: Image.PreserveAspectCrop
            source: window.previewUrl(neighbor)
        }
    }

    Connections {
        target: gallery
        function onActiveIndexChanged() { window.loadMoreIfNeeded() }
    }

    HyprlandFocusGrab {
        windows: [window]
        active: window.opened && !!Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")
        onCleared: window.requestClose()
    }

    // Clean dark translucent window sheet.
    Rectangle {
        id: glassShell
        anchors.fill: parent
        radius: Theme.radius
        color: Theme.background
        border.color: Theme.border
        border.width: 1
    }

    FocusScope {
        id: keyScope
        anchors.fill: parent
        focus: true
        Keys.onEscapePressed: {
            if (window.sourceMenuOpen) window.sourceMenuOpen = false
            else window.requestClose()
        }
        Keys.onLeftPressed: event => { if (!query.activeFocus) gallery.goTo(gallery.activeIndex - 1); else event.accepted = false }
        Keys.onRightPressed: event => { if (!query.activeFocus) gallery.goTo(gallery.activeIndex + 1); else event.accepted = false }
        Keys.onReturnPressed: event => { if (!query.activeFocus) window.apply(); else event.accepted = false }
        Keys.onEnterPressed: event => { if (!query.activeFocus) window.apply(); else event.accepted = false }
        Keys.onPressed: event => {
            if (query.activeFocus) return
            const key = window.shortcutFor(event.key, event.nativeScanCode)
            if (key === Qt.Key_F) { window.favorite(); event.accepted = true }
            else if (key === Qt.Key_R) { window.randomFromSource(window.sourceKey, true); event.accepted = true }
            else if (key === Qt.Key_Z) { window.service.undo(); event.accepted = true }
            else if (key === Qt.Key_Slash) { query.forceActiveFocus(); event.accepted = true }
        }

        Item {
            id: content
            anchors.fill: parent
            anchors.margins: 16

            // Compact macOS top bar: centered 2-tab library switcher + close button.
            Item {
                id: topBar
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 34

                SegmentedControl {
                    id: sourceTabs
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(228, parent.width - 80)
                    height: 32
                    model: window.libraryTabs
                    currentKey: window.showingResults ? "" : window.sourceKey
                    onActivated: (key, viaKeyboard) => window.chooseSource(key, viaKeyboard)
                }

                QuietButton {
                    id: closeButton
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 32; height: 32; radius: 16
                    fontSize: 15
                    text: "×"
                    Accessible.name: "Close"
                    onClicked: window.requestClose()
                }
            }

            // Frameless 16:9 media stage with floating glass overlays.
            Item {
                id: hero
                anchors.top: topBar.bottom
                anchors.topMargin: 12
                anchors.bottom: gallery.top
                anchors.bottomMargin: 10
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, Math.round(height * 16 / 9))
                Accessible.role: Accessible.Graphic
                Accessible.name: gallery.selectedItem && !window.previewError ? "Preview of " + gallery.selectedItem.name : window.heroPlaceholder

                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: Theme.well
                }

                RoundedClip {
                    anchors.fill: parent
                    radius: 14

                    Image {
                        id: heroImage
                        anchors.fill: parent
                        source: window.displayUrl
                        sourceSize.width: 1600
                        sourceSize.height: 900
                        asynchronous: true
                        retainWhileLoading: true
                        fillMode: Image.PreserveAspectCrop
                        visible: status !== Image.Error && !!window.displayUrl
                        onStatusChanged: {
                            if (status === Image.Ready) {
                                window.displayedUrl = source.toString()
                                if (oldImage.opacity > 0) fadeOld.restart()
                            } else if (status === Image.Error) {
                                oldImage.opacity = 0
                                window.previewError = window.selectedRemote ? "The full preview could not be loaded"
                                                                            : "This image could not be loaded"
                            }
                        }
                    }
                    Image {
                        id: oldImage
                        anchors.fill: parent
                        sourceSize.width: 1600
                        sourceSize.height: 900
                        asynchronous: true
                        fillMode: Image.PreserveAspectCrop
                        opacity: 0
                        visible: opacity > 0 && status === Image.Ready
                        NumberAnimation on opacity { id: fadeOld; from: 1; to: 0; duration: 220; easing.type: Easing.OutCubic; running: false }
                    }
                    Image {
                        id: heroThumb
                        anchors.fill: parent
                        source: window.selectedRemote ? window.selectedItem.url : ""
                        sourceSize.width: 540
                        sourceSize.height: 310
                        asynchronous: true
                        fillMode: Image.PreserveAspectCrop
                        opacity: window.selectedRemote && !window.previewReady ? 1 : 0
                        visible: opacity > 0 && status === Image.Ready
                        layer.enabled: visible && GraphicsInfo.api !== GraphicsInfo.Software
                        layer.effect: MultiEffect {
                            autoPaddingEnabled: false
                            blurEnabled: true
                            blurMax: 32
                            blur: 0.5
                        }
                        Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : 220; easing.type: Easing.OutCubic } }
                    }

                    // Top floating back pill when viewing search results.
                    Rectangle {
                        id: backPill
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.margins: 12
                        width: backLabel.implicitWidth + 20
                        height: 28
                        radius: 14
                        color: backArea.containsMouse ? Theme.pillHover : Theme.pill
                        border.color: Theme.edge
                        border.width: 1
                        visible: window.showingResults
                        Accessible.role: Accessible.Button
                        Accessible.name: "Back"
                        Accessible.onPressAction: window.closeResults(true)

                        Text {
                            id: backLabel
                            anchors.centerIn: parent
                            text: "‹  Back"
                            color: Theme.foreground
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            font.weight: Font.Medium
                            renderType: Text.NativeRendering
                        }
                        MouseArea {
                            id: backArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: window.closeResults(false)
                        }
                    }

                    // Bottom-right "Current" pill only when viewing the active desktop wallpaper.
                    Rectangle {
                        id: currentBadge
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.rightMargin: 14
                        anchors.bottomMargin: 13
                        height: 24
                        width: badgeRow.implicitWidth + 16
                        radius: 12
                        color: Theme.pill
                        border.color: Theme.edge
                        border.width: 1
                        visible: !!gallery.selectedItem && !!gallery.selectedItem.applied && !window.heroPlaceholder

                        Row {
                            id: badgeRow
                            anchors.centerIn: parent
                            spacing: 6
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 6; height: 6; radius: 3
                                color: Theme.success
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: service.currentUncertain ? "Last known" : "Current"
                                color: Qt.rgba(1, 1, 1, 0.94)
                                font.family: Theme.fontFamily
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                renderType: Text.NativeRendering
                            }
                        }
                    }

                    // Bottom-left size pill, in the same style.
                    Rectangle {
                        anchors.left: parent.left
                        anchors.bottom: parent.bottom
                        anchors.leftMargin: 14
                        anchors.bottomMargin: 13
                        height: 24
                        width: sizeLabel.implicitWidth + 16
                        radius: 12
                        color: Theme.pill
                        border.color: Theme.edge
                        border.width: 1
                        visible: !!gallery.selectedItem && gallery.selectedItem.width > 0 && !window.heroPlaceholder

                        Text {
                            id: sizeLabel
                            anchors.centerIn: parent
                            text: gallery.selectedItem ? gallery.selectedItem.width + "×" + gallery.selectedItem.height : ""
                            color: Qt.rgba(1, 1, 1, 0.94)
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            renderType: Text.NativeRendering
                        }
                    }

                    // Hairline remote-preview loading bar.
                    Rectangle {
                        anchors.left: parent.left
                        anchors.bottom: parent.bottom
                        height: 2
                        width: parent.width * heroImage.progress
                        color: Theme.primaryAccent
                        opacity: window.selectedRemote && heroImage.status === Image.Loading ? 0.9 : 0
                        Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.normal; easing.type: Easing.OutCubic } }
                    }
                }

                // Subtle Apple glass hairline border over the media edge.
                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: "transparent"
                    border.color: Theme.edge
                    border.width: 1
                }

                Text {
                    anchors.centerIn: parent
                    width: parent.width - 48
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    lineHeight: 1.35
                    visible: text !== ""
                    text: window.heroPlaceholder
                    color: Theme.muted
                    font.family: Theme.fontFamily
                    font.pixelSize: 14
                    font.weight: Font.Medium
                    renderType: Text.NativeRendering
                }
            }

            // Borderless 16:9 filmstrip gallery.
            DriftWallpaperSlider {
                id: gallery
                active: window.opened
                loading: window.showingResults ? service.searching : service.scanning
                showPlaceholder: false
                loadingText: window.showingResults ? "Searching…" : "Loading…"
                emptyText: window.showingResults ? (service.searchError || "No results") : "No wallpapers"
                anchors.bottom: bottom.top
                anchors.bottomMargin: 12
                anchors.left: parent.left
                anchors.right: parent.right
                height: 94
                items: window.galleryItems
            }

            // Unified compact toolbar: Spotlight search row + actions row.
            Item {
                id: bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 82

                Rectangle {
                    id: searchBox
                    anchors.left: parent.left
                    anchors.right: randomButton.left
                    anchors.rightMargin: 8
                    anchors.top: parent.top
                    height: 36
                    radius: 10
                    color: query.activeFocus ? Theme.fieldFocus : Theme.field
                    border.color: query.activeFocus || window.sourceMenuOpen ? Theme.focusEdge : Theme.border
                    border.width: 1
                    Behavior on color { ColorAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast } }
                    Behavior on border.color { ColorAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast } }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.IBeamCursor
                        onPressed: {
                            window.sourceMenuOpen = false
                            query.forceActiveFocus()
                        }
                    }

                    // Inline macOS pop-up source picker inside the search bar.
                    FocusScope {
                        id: sourcePicker
                        property bool pointerFocus: false
                        readonly property bool focusVisible: activeFocus && !pointerFocus
                        anchors.left: parent.left
                        anchors.leftMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        width: pickerRow.implicitWidth + 18
                        height: 28
                        activeFocusOnTab: true
                        Accessible.role: Accessible.ComboBox
                        Accessible.name: "Search source: " + window.fetchSourceName
                        Accessible.onPressAction: { forceActiveFocus(); window.toggleSourceMenu() }
                        onActiveFocusChanged: if (!activeFocus) { pointerFocus = false; window.sourceMenuOpen = false }
                        Keys.onReturnPressed: event => { window.activateSourceMenu(); event.accepted = true }
                        Keys.onEnterPressed: event => { window.activateSourceMenu(); event.accepted = true }
                        Keys.onSpacePressed: event => { window.activateSourceMenu(); event.accepted = true }
                        Keys.onUpPressed: event => { window.moveInSourceMenu(-1); event.accepted = true }
                        Keys.onDownPressed: event => { window.moveInSourceMenu(1); event.accepted = true }
                        // The gallery stays still while the menu is open.
                        Keys.onLeftPressed: event => { event.accepted = window.sourceMenuOpen }
                        Keys.onRightPressed: event => { event.accepted = window.sourceMenuOpen }

                        Rectangle {
                            anchors.fill: parent
                            radius: 7
                            color: pickerArea.pressed ? Theme.panelPressed
                                 : (pickerArea.containsMouse || window.sourceMenuOpen) ? Theme.panelRaised
                                 : Theme.panel
                            border.color: sourcePicker.focusVisible ? Theme.focusEdge : "transparent"
                            border.width: sourcePicker.focusVisible ? Theme.focusWidth : 0
                            Behavior on color { ColorAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast } }
                        }

                        Row {
                            id: pickerRow
                            anchors.centerIn: parent
                            spacing: 5
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: window.fetchSourceName
                                color: Theme.foreground
                                font.family: Theme.fontFamily
                                font.pixelSize: 12
                                font.weight: Font.Medium
                                renderType: Text.NativeRendering
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "▾"
                                color: Theme.muted
                                font.family: Theme.fontFamily
                                font.pixelSize: 10
                            }
                        }

                        MouseArea {
                            id: pickerArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                sourcePicker.pointerFocus = true
                                sourcePicker.forceActiveFocus()
                                window.toggleSourceMenu()
                            }
                        }
                    }

                    // Minimal macOS-style magnifying glass glyph.
                    Item {
                        id: searchIcon
                        anchors.left: sourcePicker.right
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        width: 14; height: 14
                        opacity: query.activeFocus ? 0.9 : 0.55

                        Rectangle {
                            x: 1; y: 1; width: 9; height: 9; radius: 4.5
                            color: "transparent"
                            border.color: Theme.foreground
                            border.width: 1.5
                        }
                        Rectangle {
                            x: 9.5; y: 8.5; width: 4.5; height: 1.5; radius: 0.75
                            color: Theme.foreground
                            rotation: 45
                            transformOrigin: Item.Left
                        }
                    }

                    TextInput {
                        id: query
                        anchors {
                            left: searchIcon.right
                            right: clearButton.visible ? clearButton.left : searchButton.left
                            top: parent.top
                            bottom: parent.bottom
                            leftMargin: 8
                            rightMargin: 8
                        }
                        verticalAlignment: TextInput.AlignVCenter
                        color: Theme.foreground
                        selectionColor: Theme.primaryAccent
                        selectedTextColor: Theme.primaryGlassText
                        font.family: Theme.fontFamily
                        font.pixelSize: 13
                        clip: true
                        activeFocusOnTab: true
                        Accessible.role: Accessible.EditableText
                        Accessible.name: placeholder.text
                        Accessible.description: "Press Enter to list matching wallpapers"
                        onAccepted: window.search()
                        // Only typing asks for completions, not accepting one.
                        onTextEdited: suggestDelay.restart()
                        Keys.onUpPressed: event => { if (window.suggestionsOpen) tagSuggestions.move(-1); else event.accepted = false }
                        Keys.onDownPressed: event => { if (window.suggestionsOpen) tagSuggestions.move(1); else event.accepted = false }
                        Keys.onTabPressed: event => {
                            if (window.suggestionsOpen) window.acceptSuggestion(service.suggestions[Math.max(0, tagSuggestions.currentIndex)])
                            else event.accepted = false
                        }
                        Keys.onReturnPressed: event => {
                            if (window.suggestionsOpen && tagSuggestions.currentIndex >= 0) window.acceptSuggestion(service.suggestions[tagSuggestions.currentIndex])
                            else event.accepted = false
                        }
                        Keys.onEscapePressed: event => { if (window.suggestionsOpen) window.closeSuggestions(); else event.accepted = false }

                        Timer {
                            id: suggestDelay
                            interval: 180
                            onTriggered: window.requestSuggestions()
                        }
                    }

                    Text {
                        id: placeholder
                        anchors.fill: query
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        text: "Search"
                        color: Theme.dim
                        font.family: Theme.fontFamily
                        font.pixelSize: 13
                        visible: !query.text && !query.preeditText
                        renderType: Text.NativeRendering
                    }

                    Rectangle {
                        id: clearButton
                        anchors.right: searchButton.left
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: 18; height: 18; radius: 9
                        color: clearArea.containsMouse ? Theme.panelRaised : Theme.panel
                        visible: query.text !== ""

                        Text {
                            anchors.centerIn: parent
                            anchors.verticalCenterOffset: -0.5
                            text: "×"
                            color: Theme.muted
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            font.weight: Font.Medium
                        }
                        MouseArea {
                            id: clearArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: { window.closeSuggestions(); query.text = ""; query.forceActiveFocus() }
                        }
                    }

                    QuietButton {
                        id: searchButton
                        anchors.right: parent.right
                        anchors.rightMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(88, implicitWidth)
                        height: 28
                        radius: 7
                        fontSize: 12
                        text: "Search"
                        Accessible.name: "Search " + window.fetchSourceName
                        Accessible.description: "List matching wallpapers without applying one"
                        onClicked: window.search()
                    }
                }

                QuietButton {
                    id: randomButton
                    anchors.right: parent.right
                    anchors.top: parent.top
                    width: 100
                    height: 36
                    radius: 10
                    icon: Component { ShuffleIcon {} }
                    text: window.showingResults && service.shuffled && service.searching && !service.resultsPage ? "Fetching…" : "Random"
                    Accessible.name: "Random " + window.fetchSourceName
                    Accessible.description: "Show random " + window.fetchSourceName + " wallpapers without applying one"
                    onClicked: window.search(true)
                }

                // Bottom row: status/shortcuts on left, Favorite + Apply on right.
                Item {
                    anchors.left: parent.left
                    anchors.right: favoriteButton.left
                    anchors.rightMargin: 12
                    anchors.verticalCenter: applyButton.verticalCenter
                    height: 28

                    Rectangle {
                        id: activityDot
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        width: 6; height: 6; radius: 3
                        color: Theme.primaryAccent
                        visible: !!service.busy
                        SequentialAnimation on opacity {
                            running: activityDot.visible && window.opened && !AppConfig.reducedMotion
                            loops: Animation.Infinite
                            NumberAnimation { from: 1; to: 0.25; duration: 650; easing.type: Easing.InOutSine }
                            NumberAnimation { from: 0.25; to: 1; duration: 650; easing.type: Easing.InOutSine }
                        }
                    }
                    Text {
                        id: statusText
                        anchors.left: activityDot.visible ? activityDot.right : parent.left
                        anchors.leftMargin: activityDot.visible ? 8 : 2
                        width: Math.min(implicitWidth, parent.width - x - (undoButton.visible ? undoButton.width + 10 : 0))
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        font.family: Theme.fontFamily
                        font.pixelSize: 11
                        renderType: Text.NativeRendering
                        color: service.busy ? Theme.muted
                             : service.error ? Theme.danger
                             : service.message ? Theme.success
                             : Theme.muted
                        text: window.busyLabel || service.error || service.message || ""
                        Accessible.role: service.error ? Accessible.AlertMessage : Accessible.StaticText
                        Accessible.name: text
                    }
                    QuietButton {
                        id: undoButton
                        anchors.left: statusText.right
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        height: 24
                        radius: 7
                        fontSize: 11
                        text: "Undo"
                        visible: service.undoable && !service.busy && !!service.message
                        Accessible.description: "Restore the previous wallpaper"
                        onClicked: service.undo()
                    }
                }

                QuietButton {
                    id: favoriteButton
                    anchors.right: applyButton.left
                    anchors.rightMargin: 8
                    anchors.bottom: parent.bottom
                    width: 104
                    height: 36
                    radius: 10
                    text: window.selectedFavorite ? "♥ Favorite" : "♡ Favorite"
                    enabled: !service.busy && (window.selectedRemote || (!!window.selectedPath && window.previewReady))
                    Accessible.name: window.selectedFavorite ? "Remove from favorites" : "Favorite"
                    onClicked: window.favorite()
                }

                GlassApplyButton {
                    id: applyButton
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    width: 112
                    height: 36
                    text: window.busyOperation === "Apply" || window.busyOperation === "ApplyResult" ? "Applying…" : "Apply"
                    enabled: !service.busy && (window.selectedRemote || (!!window.selectedPath && window.previewReady))
                    reducedMotion: AppConfig.reducedMotion
                    onClicked: window.apply()
                }
            }

            // Dismiss backdrop when the source menu popover is open.
            MouseArea {
                anchors.fill: parent
                z: 40
                visible: window.sourceMenuOpen || window.suggestionsOpen
                onPressed: { window.sourceMenuOpen = false; window.closeSuggestions() }
            }

            TagSuggestions {
                id: tagSuggestions
                z: 50
                anchors.left: bottom.left
                anchors.leftMargin: 76
                anchors.bottom: bottom.top
                anchors.bottomMargin: 6
                items: service.suggestions
                open: window.suggestionsOpen
                onChosen: item => window.acceptSuggestion(item)
            }

            // Compact macOS pop-up menu above the source picker pill.
            Rectangle {
                id: sourcePopover
                z: 50
                anchors.left: bottom.left
                anchors.bottom: bottom.top
                anchors.bottomMargin: 6
                width: 152
                height: menuColumn.implicitHeight + 10
                radius: 11
                color: Theme.popover
                border.color: Theme.edge
                border.width: 1
                visible: opacity > 0
                opacity: window.sourceMenuOpen ? 1 : 0
                scale: window.sourceMenuOpen ? 1 : 0.96
                transformOrigin: Item.BottomLeft
                Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.fast; easing.type: Easing.OutCubic } }

                Column {
                    id: menuColumn
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 5
                    spacing: 2

                    Repeater {
                        model: window.searchSources
                        delegate: Rectangle {
                            id: menuItem
                            readonly property bool active: modelData.command === window.fetchMode
                            width: menuColumn.width
                            height: 30
                            radius: 7
                            color: index === window.menuIndex ? Theme.panelRaised
                                 : active ? Theme.panel : "transparent"
                            Behavior on color { ColorAnimation { duration: AppConfig.reducedMotion ? 0 : 100 } }

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: 9
                                anchors.rightMargin: 9
                                spacing: 7

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 12
                                    text: menuItem.active ? "✓" : ""
                                    color: Theme.primaryAccent
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 12
                                    font.weight: Font.Bold
                                }

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 19
                                    elide: Text.ElideRight
                                    text: modelData.label
                                    color: Theme.foreground
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 12
                                    font.weight: menuItem.active ? Font.DemiBold : Font.Medium
                                    renderType: Text.NativeRendering
                                }
                            }

                            MouseArea {
                                id: itemArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: window.menuIndex = index
                                onClicked: window.selectSearchSource(modelData.command)
                            }
                        }
                    }
                }
            }
        }
    }
}
