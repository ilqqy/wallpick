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
    property string selectedUrl: !selectedItem ? ""
        : selectedNeedsFetch ? (service.previewCache[selectedItem.key] || "")
        : (selectedItem.preview || selectedItem.url)
    property string displayUrl: ""
    property string displayedUrl: ""
    property string previewError: ""
    readonly property bool previewReady: heroImage.status === Image.Ready && displayUrl === selectedUrl && !!selectedUrl
    property string fetchMode: "randomanime"
    readonly property string fetchSourceKey: sourceForCommand(fetchMode) || "anime"
    readonly property string fetchSourceName: commandLabel(fetchMode) || "Anime"
    // The gallery shows search results instead of a folder until a source
    // card or "Back" is chosen.
    property bool showingResults: false
    property string sourceBeforeResults: "recent"
    property string searchedText: ""
    property bool focusResults: false
    readonly property string resultsSourceName: sourceLabel(service.resultsSource)
    readonly property string resultsSubject: service.resultsWords && service.resultsWords.length
        ? "“" + service.resultsWords.join(" ") + "”" : "top wallpapers"
    readonly property string resultsCaption: !showingResults || gallery.count === 0 ? ""
        : resultsSubject + " · " + resultsSourceName + " · " + gallery.count + (service.resultsMore ? "+" : "")
          + (gallery.count === 1 ? " result" : " results")
          + (service.searching ? " · loading more…" : service.searchError ? " · could not load more" : "")
    readonly property var galleryItems: showingResults ? resultItems(service.results, service.resultsSource)
                                                       : sourceItems(sourceKey)
    readonly property string busyOperation: service && service.busy ? String(service.operation || "") : ""
    readonly property string busyLabel: busyOperation === "" ? ""
        : busyOperation === "Apply" ? "Applying wallpaper…"
        : service.operationSource === "workshop" && busyOperation.endsWith("Result")
            ? "Downloading from Steam Workshop…"
        : busyOperation === "ApplyResult" ? "Downloading and applying…"
        : busyOperation === "Favorite" ? "Saving to favorites…"
        : busyOperation === "FavoriteResult" ? "Downloading to favorites…"
        : commandLabel(busyOperation) ? "Fetching a random " + commandLabel(busyOperation) + " wallpaper…"
        : "Working…"
    readonly property string heroPlaceholder: previewError ? previewError
        : !gallery.selectedItem ? (showingResults
            ? (service.searching ? "Searching " + resultsSourceName + "…"
               : service.searchError || "No " + resultsSourceName + " results for " + resultsSubject + ". Try other tags.")
            : service.scanning ? "Loading your wallpapers…" : "Choose a collection or search for a wallpaper")
        : heroImage.status === Image.Loading && !displayedUrl && !(selectedRemote && heroThumb.status === Image.Ready) ? "Loading preview…"
        : ""
    // Logical screen size; the popup shrinks on short or scaled outputs so the
    // action row never ends up off-screen.
    readonly property int screenWidth: screen ? screen.width : 1920
    readonly property int screenHeight: screen ? screen.height : 1080
    // Popup and content margins (40) plus header, sources, actions and gaps (322).
    readonly property int chromeHeight: 362
    // Tall enough for a full-width 16:9 preview above a full-height gallery.
    readonly property int preferredHeight: Math.ceil(chromeHeight + (implicitWidth - 48) * 9 / 16 + 8 + 220)
    property bool opened: false
    signal requestClose()

    visible: opened
    implicitWidth: Math.min(910, screenWidth - margins.right - 18)
    implicitHeight: Math.min(preferredHeight, screenHeight - margins.top - 12)
    color: "transparent"
    anchors.top: true
    anchors.right: true
    margins.top: 30
    margins.right: 18
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "wallpick"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: visible ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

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
            return local ? Object.assign({}, result, { remote: false, path: local.path, preview: local.url, applied: local.applied })
                         : Object.assign({}, result, { remote: true, path: "", applied: false })
        })
    }
    function leaveResults() {
        if (!showingResults) return
        showingResults = false
        focusResults = false
        service.clearSearch()
    }
    // viaKeyboard decides whether the gallery shows its focus ring after the switch.
    function chooseSource(key, viaKeyboard) {
        if (!AppConfig.sourceInfo.some(info => info.key === key))
            return
        leaveResults()
        sourceKey = key
        const info = AppConfig.sourceInfo.find(source => source.key === key)
        if (info.command) fetchMode = info.command
        gallery.pointerFocus = !viaKeyboard
        gallery.forceActiveFocus()
    }
    function closeResults(viaKeyboard) { chooseSource(sourceBeforeResults, viaKeyboard) }
    function selectIndex(index) { gallery.goTo(index) }
    function words() {
        return query.text.trim() ? query.text.trim().split(/\s+/) : []
    }
    // Lists matching wallpapers in the gallery; nothing is applied until the
    // user picks one and presses Apply.
    function search() {
        const key = fetchSourceKey
        if (!showingResults) sourceBeforeResults = sourceKey
        if (!service.search(key, words())) return
        searchedText = query.text.trim()
        focusResults = true
        showingResults = true
        sourceKey = key
        gallery.lastPath = ""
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
    // Random stays a separate, explicit action: it downloads and applies at once.
    function fetch(command) {
        if (!service.busy) {
            fetchMode = command
            service.random(command, words())
        }
    }
    function randomFromSource(key, viaKeyboard) {
        const info = AppConfig.sourceInfo.find(source => source.key === key)
        if (!info || service.busy) return
        if (info.command) {
            fetch(info.command)
            return
        }
        if (!sourceItems(key).length) return
        chooseSource(key, viaKeyboard)
        Qt.callLater(() => {
            const count = gallery.items.length
            if (!count) return
            // Prefer a different image when the collection has a choice.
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
        if (selectedPath && !previewReady) return
        if (selectedPath && (!gallery.selectedItem.applied || service.currentUncertain))
            service.favoriteSelected(selectedPath)
        else if (service.catalog.current && !service.currentUncertain)
            service.favoriteCurrent()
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
            const key = window.sourceForCommand(operation)
            if (key) {
                // Reveal the random wallpaper in its folder, out of any search.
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
            if (!success || !window.focusResults) return
            window.focusResults = false
            // Enter → arrows → Enter: move on to the results unless the user
            // has already started typing a different search.
            if (gallery.count && (!query.activeFocus || query.text.trim() === window.searchedText)) {
                gallery.pointerFocus = !query.activeFocus
                gallery.forceActiveFocus()
            }
        }
        // Success feedback is transient; errors stay until the next action.
        function onMessageChanged() {
            if (window.service.message) messageTimer.restart()
        }
    }

    Timer {
        id: messageTimer
        interval: 4000
        onTriggered: if (!window.service.busy) window.service.message = ""
    }

    onOpenedChanged: {
        if (opened) {
            service.refresh()
            Qt.callLater(() => keyScope.forceActiveFocus())
        }
    }
    // Remote previews are megabytes, so they wait until browsing pauses; the
    // cached card thumbnail stands in meanwhile.
    onSelectedUrlChanged: {
        if (selectedRemote) {
            remotePreviewDelay.restart()
        } else {
            remotePreviewDelay.stop()
            Qt.callLater(() => transitionTo(selectedUrl))
        }
    }

    // Two fetched results in a row both start with an empty URL, so the
    // selection itself has to restart the wait.
    onSelectedItemChanged: {
        if (selectedNeedsFetch) {
            previewError = ""
            remotePreviewDelay.restart()
        }
    }

    Timer {
        id: remotePreviewDelay
        interval: 160
        onTriggered: {
            // The previous image must not linger under a result whose preview
            // is still on its way; transitionTo("") leaves the blurred thumbnail.
            window.transitionTo(window.selectedUrl)
            if (window.selectedNeedsFetch && !window.selectedUrl)
                window.service.fetchPreview(window.selectedItem)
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

    Rectangle {
        id: glassShell
        anchors.fill: parent
        radius: 21
        color: Theme.background
        border.color: Theme.edge
        border.width: 1
    }

    Rectangle {
        anchors { left: glassShell.left; right: glassShell.right; top: glassShell.top; margins: 2 }
        height: 130
        radius: 20
        gradient: Gradient {
            GradientStop { position: 0; color: Theme.glow }
            GradientStop { position: 1; color: Theme.alpha(Theme.glow, 0) }
        }
    }

    Rectangle {
        x: 28; y: 1; width: window.width - 56; height: 1
        color: Theme.sheen
    }

    FocusScope {
        id: keyScope
        anchors.fill: parent
        focus: true
        Keys.onEscapePressed: window.requestClose()
        Keys.onLeftPressed: event => { if (!query.activeFocus) gallery.goTo(gallery.activeIndex - 1); else event.accepted = false }
        Keys.onRightPressed: event => { if (!query.activeFocus) gallery.goTo(gallery.activeIndex + 1); else event.accepted = false }
        Keys.onReturnPressed: event => { if (!query.activeFocus) window.apply(); else event.accepted = false }
        Keys.onEnterPressed: event => { if (!query.activeFocus) window.apply(); else event.accepted = false }
        Keys.onPressed: event => {
            if (query.activeFocus) return
            if (event.key === Qt.Key_F) { window.favorite(); event.accepted = true }
            else if (event.key === Qt.Key_R) { window.randomFromSource(window.sourceKey, true); event.accepted = true }
        }

        Item {
            id: content
            // Header, sources and actions keep their size; the preview and the
            // gallery share whatever height the screen leaves. The gallery
            // gives way first so the preview can stay 16:9 at full width.
            readonly property real mediaHeight: height - header.height - sources.height - bottom.height - 43
            readonly property real heroFullHeight: (width - 8) * 9 / 16 + 8
            anchors.fill: parent
            anchors.margins: 20

            Item {
                id: header
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 63
                InkBleedTitle { id: title; x: 20; y: -2; text: "Wallpick"; opened: window.opened }
                QuietButton {
                    id: closeButton
                    anchors.right: parent.right
                    y: Math.round(title.y + title.capCenterY - height / 2)
                    width: 30; height: 30; radius: 15
                    text: "×"
                    Accessible.name: "Close"
                    onClicked: window.requestClose()
                }
            }

            Rectangle {
                id: hero
                anchors.top: header.bottom
                anchors.topMargin: 10
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: sources.top
                anchors.bottomMargin: 13
                // The image area is 16:9, like the desktop it previews; on very
                // short screens it narrows rather than distorting the crop.
                width: Math.min(parent.width, Math.round((height - 8) * 16 / 9 + 8))
                radius: 16
                color: Theme.well
                border.color: Theme.edge
                Accessible.role: Accessible.Graphic
                Accessible.name: gallery.selectedItem && !window.previewError ? "Preview of " + gallery.selectedItem.name : window.heroPlaceholder

                RoundedClip {
                    anchors.fill: parent
                    anchors.margins: 4
                    radius: hero.radius - 4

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
                        NumberAnimation on opacity { id: fadeOld; from: 1; to: 0; duration: 260; easing.type: Easing.OutCubic; running: false }
                    }
                    // A search result's card thumbnail, softened, holds the
                    // frame until the full preview arrives. It is the same
                    // request as the gallery card, so it comes from the cache.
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
                        Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : 260; easing.type: Easing.OutCubic } }
                    }
                    Rectangle {
                        anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
                        height: 54
                        gradient: Gradient {
                            GradientStop { position: 0; color: Theme.alpha(Theme.shade, 0) }
                            GradientStop { position: 1; color: Theme.shade }
                        }
                    }
                    Rectangle {
                        anchors.left: parent.left
                        anchors.bottom: parent.bottom
                        height: 2
                        width: parent.width * heroImage.progress
                        color: Theme.accent
                        opacity: window.selectedRemote && heroImage.status === Image.Loading ? 0.8 : 0
                        Behavior on opacity { NumberAnimation { duration: AppConfig.reducedMotion ? 0 : Theme.normal; easing.type: Easing.OutCubic } }
                    }
                }
                Text {
                    anchors.centerIn: parent
                    width: parent.width - 48
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    visible: text !== ""
                    text: window.heroPlaceholder
                    color: Theme.muted
                    font.pixelSize: 15
                }
                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.top: parent.top
                    anchors.topMargin: 15
                    width: 124; height: 70; radius: 8
                    color: Theme.field
                    border.color: Theme.edge
                    // Without an image there is nothing meaningful to badge.
                    visible: !!service.catalog.current && currentThumb.status !== Image.Error
                    Accessible.role: Accessible.Graphic
                    Accessible.name: service.currentUncertain ? "Last known desktop wallpaper" : "Current desktop wallpaper"

                    RoundedClip {
                        anchors.fill: parent
                        anchors.margins: 2
                        radius: 6

                        Image {
                            id: currentThumb
                            anchors.fill: parent
                            source: service.catalog.current ? service.catalog.current.url : ""
                            sourceSize.width: 240
                            sourceSize.height: 140
                            asynchronous: true
                            fillMode: Image.PreserveAspectCrop
                        }
                        Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 20; color: Theme.scrim }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 3
                            text: service.currentUncertain ? "LAST KNOWN" : "CURRENT"
                            color: Theme.foreground
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.4
                        }
                    }
                }
            }

            Row {
                id: sources
                anchors.bottom: gallery.top
                anchors.bottomMargin: 12
                anchors.left: parent.left
                width: parent.width
                height: 111
                spacing: 9
                // Source tooltips open downwards over the gallery's top edge.
                z: 2
                Repeater {
                    model: AppConfig.sourceInfo
                    delegate: FolderSourceCard {
                        width: (sources.width - (AppConfig.sourceInfo.length - 1) * sources.spacing) / AppConfig.sourceInfo.length
                        height: 105
                        title: modelData.label
                        hint: modelData.hint
                        count: window.sourceCount(modelData.key)
                        previews: window.sourceItems(modelData.key)
                        selected: window.sourceKey === modelData.key
                        remote: !!modelData.command
                        randomEnabled: !service.busy && (!!modelData.command || window.sourceCount(modelData.key) > 0)
                        onClicked: window.chooseSource(modelData.key, keyboardActivation)
                        onRandomClicked: window.randomFromSource(modelData.key, keyboardActivation)
                    }
                }
            }

            DriftWallpaperSlider {
                id: gallery
                active: window.opened
                loading: window.showingResults ? service.searching : service.scanning
                loadingText: window.showingResults ? "Searching " + window.resultsSourceName + "…" : "Loading wallpapers…"
                emptyText: window.showingResults ? (service.searchError || "No results") : "No wallpapers in this collection"
                anchors.bottom: bottom.top
                anchors.bottomMargin: 8
                anchors.left: parent.left
                anchors.right: parent.right
                height: Math.round(Math.max(170, Math.min(220, content.mediaHeight - content.heroFullHeight)))
                items: window.galleryItems
            }

            // Shares the gallery's bottom row with its centred arrow chips.
            Item {
                id: resultsBar
                anchors.left: gallery.left
                anchors.right: gallery.right
                anchors.bottom: gallery.bottom
                height: 28
                visible: window.showingResults

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width / 2 - 66
                    elide: Text.ElideRight
                    text: window.resultsCaption
                    color: Theme.muted
                    font.pixelSize: 12
                }
                QuietButton {
                    id: backButton
                    anchors.right: parent.right
                    width: Math.min(implicitWidth, parent.width / 2 - 66)
                    height: 28
                    radius: 7
                    text: "Back to " + window.sourceLabel(window.sourceBeforeResults)
                    Accessible.description: "Leave the search results"
                    onClicked: window.closeResults(!pointerFocus)
                }
            }

            Item {
                id: bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 105

                Rectangle {
                    id: searchBox
                    anchors.left: parent.left
                    anchors.right: randomButton.left
                    anchors.rightMargin: 9
                    anchors.top: parent.top
                    height: 43
                    radius: 11
                    color: Theme.field
                    border.color: query.activeFocus ? Theme.focusEdge : Theme.border
                    border.width: 1
                    Rectangle {
                        x: 14; y: 1; width: parent.width - 28; height: 1
                        color: Theme.sheen
                    }
                    // The whole field, padding included, focuses the input.
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.IBeamCursor
                        onPressed: query.forceActiveFocus()
                    }
                    TextInput {
                        id: query
                        anchors { left: parent.left; right: searchButton.left; top: parent.top; bottom: parent.bottom; leftMargin: 15; rightMargin: 12 }
                        verticalAlignment: TextInput.AlignVCenter
                        color: Theme.foreground
                        selectionColor: Theme.accent
                        selectedTextColor: Theme.selectionText
                        font.pixelSize: 13
                        clip: true
                        activeFocusOnTab: true
                        Accessible.role: Accessible.EditableText
                        Accessible.name: placeholder.text
                        Accessible.description: "Press Enter to list matching wallpapers"
                        onAccepted: window.search()
                    }
                    Text {
                        id: placeholder
                        anchors.fill: query
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        // Wallhaven and the Workshop search titles and descriptions, not tags.
                        text: "Search " + window.fetchSourceName + (["randomwall", "randomworkshop"].includes(window.fetchMode) ? "" : " tags")
                        color: Theme.dim
                        font.pixelSize: 13
                        visible: !query.text && !query.preeditText
                    }
                    QuietButton {
                        id: searchButton
                        anchors.right: parent.right
                        anchors.rightMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        width: 136; height: 35; radius: 8
                        text: window.showingResults && service.searching && !service.results.length ? "Searching…" : "Search " + window.fetchSourceName
                        Accessible.name: "Search " + window.fetchSourceName
                        Accessible.description: "List matching wallpapers without applying one"
                        onClicked: window.search()
                    }
                }

                // Kept apart from search: it downloads and applies at once.
                QuietButton {
                    id: randomButton
                    anchors.right: parent.right
                    anchors.top: parent.top
                    width: 112
                    height: 43
                    radius: 11
                    icon: Component { ShuffleIcon {} }
                    text: window.busyOperation.startsWith("random") ? "Fetching…" : "Random"
                    enabled: !service.busy
                    Accessible.name: "Random " + window.fetchSourceName
                    Accessible.description: "Download and apply a random " + window.fetchSourceName + " wallpaper matching the tags"
                    onClicked: window.fetch(window.fetchMode)
                }

                QuietButton {
                    id: favoriteButton
                    anchors.right: applyButton.left
                    anchors.rightMargin: 9
                    anchors.bottom: parent.bottom
                    width: 127
                    height: 43
                    radius: 12
                    text: "♡  Favorite"
                    enabled: !service.busy && (window.selectedRemote || (window.selectedPath ? window.previewReady
                                                                                            : (!!service.catalog.current && !service.currentUncertain)))
                    Accessible.name: "Favorite"
                    Accessible.description: "Save the selected wallpaper to favorites"
                    onClicked: window.favorite()
                }
                GlassApplyButton {
                    id: applyButton
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    width: 171
                    height: 43
                    text: window.busyOperation === "Apply" || window.busyOperation === "ApplyResult" ? "Applying…" : "Apply wallpaper"
                    enabled: !service.busy && (window.selectedRemote || (!!window.selectedPath && window.previewReady))
                    reducedMotion: AppConfig.reducedMotion
                    onClicked: window.apply()
                }
                Item {
                    anchors.left: parent.left
                    anchors.right: favoriteButton.left
                    anchors.rightMargin: 12
                    anchors.verticalCenter: applyButton.verticalCenter
                    height: 31

                    Rectangle {
                        id: activityDot
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        width: 6; height: 6; radius: 3
                        color: Theme.accent
                        visible: !!service.busy
                        SequentialAnimation on opacity {
                            running: activityDot.visible && window.opened && !AppConfig.reducedMotion
                            loops: Animation.Infinite
                            NumberAnimation { from: 1; to: 0.25; duration: 650; easing.type: Easing.InOutSine }
                            NumberAnimation { from: 0.25; to: 1; duration: 650; easing.type: Easing.InOutSine }
                        }
                    }
                    Text {
                        anchors.left: activityDot.visible ? activityDot.right : parent.left
                        anchors.leftMargin: activityDot.visible ? 9 : 0
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        color: service.busy ? Theme.muted : service.error ? Theme.danger : service.message ? Theme.success : Theme.muted
                        text: window.busyLabel || service.error || service.message || ""
                        font.pixelSize: 12
                        Accessible.role: service.error ? Accessible.AlertMessage : Accessible.StaticText
                        Accessible.name: text
                    }
                }
            }
        }
    }
}
