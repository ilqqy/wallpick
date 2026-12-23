import QtQuick
import Quickshell
import Quickshell.Io
import "."

ShellRoot {
    QtObject {
        id: service
        property var catalog: ({sources: {}, current: null})
        property bool busy: false
        property bool scanning: false
        property bool currentUncertain: false
        property string error: ""
        property string message: ""
        property int applications: 0
        property string command: ""
        property var results: []
        property string resultsSource: ""
        property var resultsWords: []
        property bool resultsMore: false
        property bool searching: false
        property string searchError: ""
        property string searched: ""
        property string resultAction: ""
        property int moreRequests: 0
        property var linked: []
        property var previewCache: ({})
        property var suggestions: []
        property bool undoable: false
        property string selectedForAction: ""
        property string favoriteAction: ""
        property int undone: 0
        function favoriteSelected(path) { favoriteAction = "add:" + path }
        function unfavoriteSelected(path) { favoriteAction = "remove:" + path }
        function undo() { undone++ }
        function suggest(source, words) {}
        function clearSuggestions() { suggestions = [] }
        signal actionFinished(string operation, bool success)
        signal searchFinished(bool success)
        signal previewFailed(string key)
        function fetchPreview(result) {}
        function refresh() {}
        function apply(path) { applications++ }
        function random(command, words) { service.command = command; return true }
        property bool shuffled: false
        property int resultsPage: 0
        property int keepResults: 0
        function search(source, words, random) {
            shuffled = random
            searched = (random ? "random " : "") + source + ":" + words.join(" ")
            resultsSource = source
            resultsWords = words
            results = linked.length ? linked : [
                {key: source + ":1", id: "1", stem: "konachan_1", source: source, name: "Remote one", url: "", preview: "", full: "https://konachan.net/image/1.png"},
                {key: source + ":2", id: "2", stem: "konachan_2", source: source, name: "Saved two", url: "", preview: "", full: "https://konachan.net/image/2.png"}
            ]
            searchFinished(true)
            return true
        }
        function searchMore() { moreRequests++; resultsMore = false; return true }
        function clearSearch() { results = []; resultsSource = "" }
        function applyResult(result) { resultAction = "apply:" + result.key; return true }
        function favoriteResult(result) { resultAction = "favorite:" + result.key; return true }
    }
    WallpaperPopup { id: popup; service: service; Component.onCompleted: opened = true }
    IpcHandler {
        target: "wallpick-preview-test"
        function select(url: string): void {
            service.catalog = {sources: {recent: {exists: true, items: [
                {path: url, url: url, name: "Fixture", source: "recent", applied: false}
            ]}}, current: null}
        }
        function apply(): void { popup.apply() }
        function favorite(): void { popup.favorite() }
        function randomSource(key: string): void { popup.randomFromSource(key) }
        function localCollection(): void {
            service.catalog = {sources: {favorites: {exists: true, items: [
                {path: "one", url: "", name: "One", applied: false},
                {path: "two", url: "", name: "Two", applied: false}
            ]}}, current: null}
            popup.chooseSource("favorites")
            popup.selectIndex(0)
        }
        // "Saved two" was downloaded earlier, so it must be treated as local.
        function searchResults(): void {
            service.catalog = {sources: {anime: {exists: true, items: [
                {path: "/saved/konachan_2.png", url: "", name: "konachan_2.png", applied: true}
            ]}}, current: null}
            popup.searchFor("anime", "bleach -chibi")
        }
        // Results whose previews load over HTTP, with another page to fetch.
        function linkedResults(base: string): void {
            service.linked = [1, 2].map(i => ({key: "general:" + i, id: String(i), stem: "w_" + i, source: "general",
                name: "Linked " + i, url: "", preview: base + "/" + i + ".png", full: base + "/" + i + ".png"}))
            service.resultsMore = true
            popup.searchFor("general", "x")
        }
        // A saved image whose favorite state is given.
        function favoriteState(url: string, favorite: bool): void {
            service.catalog = {sources: {recent: {exists: true, items: [
                {path: "/saved/a.png", url: url, name: "a.png", applied: false, favorite: favorite, width: 1, height: 1}
            ]}}, current: {path: "/current.png"}}
            popup.chooseSource("recent")
        }
        function nothingSelected(): void {
            service.catalog = {sources: {}, current: {path: "/current.png"}}
        }
        function favoriteAction(): string { const action = service.favoriteAction; service.favoriteAction = ""; return action }
        function removeFavorite(): string {
            service.catalog = {sources: {favorites: {exists: true, items: ["a", "b", "c"].map(name =>
                ({path: name, url: "", name: name, applied: false, favorite: true}))}}, current: null}
            popup.chooseSource("favorites")
            popup.selectIndex(1)
            service.selectedForAction = "b"
            service.actionFinished("Unfavorite", true)
            service.catalog = {sources: {favorites: {exists: true, items: ["a", "c"].map(name =>
                ({path: name, url: "", name: name, applied: false, favorite: true}))}}, current: null}
            return popup.selectedPath
        }
        function typed(text: string, name: string, replace: int): string {
            popup.queryText = text
            popup.acceptSuggestion({name: name, count: 1, replace: replace})
            return popup.queryText
        }
        function hint(source: string, text: string): string {
            popup.searchFor(source, text)
            return popup.noResultsHint()
        }
        function moreRequests(): int { return service.moreRequests }
        function shortcut(key: int, scanCode: int): int { return popup.shortcutFor(key, scanCode) }
        function menuMove(step: int): void { popup.moveInSourceMenu(step) }
        function menuActivate(): void { popup.activateSourceMenu() }
        function menuState(): string {
            return JSON.stringify({open: popup.sourceMenuOpen, index: popup.menuIndex, mode: popup.fetchMode})
        }
        function closeResults(): void { popup.closeResults(false) }
        function selectIndex(index: int): void { popup.selectIndex(index) }
        function state(): string {
            const item = popup.selectedItem
            return JSON.stringify({error: popup.previewError, displayed: popup.displayedUrl, ready: popup.previewReady,
                selected: popup.selectedUrl, path: popup.selectedPath, command: service.command,
                applications: service.applications, showing: popup.showingResults, source: popup.sourceKey,
                searched: service.searched, resultAction: service.resultAction, remote: popup.selectedRemote,
                key: item ? item.key || item.path : "", applied: item ? !!item.applied : false})
        }
    }
}
