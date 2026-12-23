import QtQuick
import Quickshell.Io
import ".."

Item {
    id: service
    visible: false

    property var catalog: ({ sources: {}, current: null, appliedPath: "" })
    property bool scanning: false
    property bool busy: false
    property string operation: ""
    property string message: ""
    property string error: ""
    property string actionOutput: ""
    property string actionError: ""
    property string selectedForAction: ""
    // The source a result action works on; Workshop downloads take minutes.
    property string operationSource: ""
    property bool currentUncertain: false
    property var lastKnownImage: null
    property bool hasSeenCurrent: false
    property bool refreshPending: false

    // Search lists remote wallpapers; nothing is downloaded until one is
    // applied or favorited. It runs beside actions and never sets busy.
    property var results: []
    property string resultsSource: ""
    property var resultsWords: []
    property int resultsPage: 0
    property bool resultsMore: false
    // The list is a random draw (Random) rather than the best matches (Search).
    property bool shuffled: false
    // Pages in a row that added nothing. Filters can empty a page while later
    // ones still match, but a run of empty pages ends the list.
    property int emptyPages: 0
    readonly property int maxEmptyPages: 5
    property bool searching: false
    property string searchError: ""
    property var searchRequest: null
    property var pendingSearch: null
    // Cards up to here have been seen; results that arrive later go after them.
    property int keepResults: 0

    // Tag completions for the words typed so far.
    property var suggestions: []
    property var suggestRequest: null
    property var pendingSuggest: null
    property string suggestOutput: ""

    // The last action replaced the wallpaper and its message offers Undo.
    property bool undoable: false

    // Hero previews of results Qt cannot load directly (previewFetch), cached
    // locally by the backend: result key -> local file URL.
    property var previewCache: ({})
    property var previewRequest: null
    property var pendingPreview: null
    property string previewOutput: ""

    property string lastScan: ""
    readonly property bool makingThumbs: thumbProcess.running

    signal actionFinished(string operation, bool success)
    signal searchFinished(bool success)
    signal previewFailed(string key)

    function refresh() {
        if (scanProcess.running) {
            refreshPending = true
            return
        }
        refreshPending = false
        scanning = true
        scanProcess.exec([AppConfig.pythonCommand, AppConfig.backendPath, "scan"])
    }

    function run(command, args, label, selectedPath, source) {
        if (busy)
            return false
        busy = true
        error = ""
        message = ""
        undoable = false
        operation = label
        operationSource = source || ""
        selectedForAction = selectedPath || ""
        actionOutput = ""
        actionError = ""
        // steamcmd updates itself on first use and videos are large.
        const limit = operationSource === "workshop" ? "600s" : "180s"
        const argv = ["timeout", "--signal=TERM", "--kill-after=5s", limit,
                      AppConfig.pythonCommand, AppConfig.actionsPath, command, "--"]
        for (let i = 0; i < args.length; ++i)
            argv.push(args[i])
        actionProcess.exec(argv)
        return true
    }

    function apply(path) {
        if (!path)
            return false
        return run("apply", [path], "Apply", path)
    }

    function random(command, words) {
        if (["randomanime", "randomwall", "randomgooner", "randomworkshop"].indexOf(command) < 0)
            return false
        return run(command, words, command, "", command === "randomworkshop" ? "workshop" : "")
    }

    function undo() {
        return run("undo", [], "Undo", "")
    }

    function suggest(source, words) {
        const request = { source: source, words: words }
        // Only the latest text matters; an older lookup is dropped.
        if (suggestProcess.running) {
            pendingSuggest = request
            suggestProcess.running = false
            return
        }
        pendingSuggest = null
        suggestRequest = request
        suggestOutput = ""
        suggestProcess.exec(["timeout", "--signal=TERM", "--kill-after=5s", "15s",
                             AppConfig.pythonCommand, AppConfig.actionsPath, "suggest", "--", source].concat(words))
    }

    function clearSuggestions() {
        pendingSuggest = null
        suggestRequest = null
        if (suggestProcess.running) suggestProcess.running = false
        if (suggestions.length) suggestions = []
    }

    function search(source, words, random) {
        if (!["anime", "general", "gooner", "workshop"].includes(source))
            return false
        // Another draw keeps the current pictures until the new ones arrive.
        if (!random || !shuffled || resultsSource !== source) results = []
        shuffled = !!random
        resultsSource = source
        resultsWords = words
        resultsPage = 0
        resultsMore = false
        emptyPages = 0
        searchError = ""
        startSearch({ source: source, words: words, page: 1, shuffled: shuffled })
        return true
    }

    function searchMore() {
        if (searching || !resultsMore || !resultsSource)
            return false
        startSearch({ source: resultsSource, words: resultsWords, page: resultsPage + 1, shuffled: shuffled })
        return true
    }

    function clearSearch() {
        pendingSearch = null
        searchRequest = null
        searching = false
        if (searchProcess.running) searchProcess.running = false
        results = []
        shuffled = false
        resultsSource = ""
        resultsWords = []
        resultsPage = 0
        resultsMore = false
        searchError = ""
    }

    function startSearch(request) {
        searching = true
        // A newer search replaces one in flight; its output is discarded.
        if (searchProcess.running) {
            pendingSearch = request
            searchProcess.running = false
            return
        }
        pendingSearch = null
        searchRequest = request
        const argv = ["timeout", "--signal=TERM", "--kill-after=5s", "90s",
                      AppConfig.pythonCommand, AppConfig.actionsPath, request.shuffled ? "shuffle" : "search", "--",
                      request.source, String(request.page)]
        for (const word of request.words)
            argv.push(word)
        searchProcess.exec(argv)
    }

    // The backend prints a list as soon as the first board answers, then the
    // full one, then the hero previews it cached meanwhile.
    function receiveSearch(line) {
        const request = searchRequest
        if (!request || pendingSearch) return
        let parsed = null
        try { parsed = JSON.parse(line) } catch (exception) { return }
        if (parsed.previews) {
            previewCache = Object.assign({}, previewCache, parsed.previews)
            return
        }
        if (!Array.isArray(parsed.results)) return
        // Pages can overlap when the source changes between requests.
        const kept = request.page > 1 ? results : request.shown ? results.slice(0, keepResults) : []
        const seen = new Set(kept.map(result => result.key))
        const added = parsed.results.filter(result => !seen.has(result.key) && seen.add(result.key))
        results = kept.concat(added)
        request.shown = true
        searchError = ""
        if (!parsed.partial) {
            request.finished = true
            searching = false
            resultsPage = request.page
            emptyPages = results.length > (request.page > 1 ? kept.length : 0) ? 0 : emptyPages + 1
            resultsMore = !!parsed.more && emptyPages < maxEmptyPages
        }
        searchFinished(true)
    }

    function fetchPreview(result) {
        if (!result || !result.previewFetch || !result.preview || previewCache[result.key])
            return
        if (previewRequest && previewRequest.key === result.key && !pendingPreview)
            return
        // Only the latest selection matters; an older download is dropped.
        if (previewProcess.running) {
            pendingPreview = result
            previewProcess.running = false
            return
        }
        pendingPreview = null
        previewRequest = result
        previewOutput = ""
        previewProcess.exec(["timeout", "--signal=TERM", "--kill-after=5s", "60s",
                             AppConfig.pythonCommand, AppConfig.actionsPath, "preview", "--",
                             result.source, result.id, result.preview])
    }

    function applyResult(result) {
        if (!result || !result.remote)
            return false
        return run("apply-result", [result.source, result.id, result.full], "ApplyResult", "", result.source)
    }

    function favoriteResult(result) {
        if (!result || !result.remote)
            return false
        return run("favorite-result", [result.source, result.id, result.full], "FavoriteResult", "", result.source)
    }

    function favoriteSelected(path) { return editFavorites("favorite-selected", "Favorite", path) }
    function unfavoriteSelected(path) { return editFavorites("unfavorite-selected", "Unfavorite", path) }

    function editFavorites(command, label, path) {
        if (!path || busy)
            return false
        busy = true
        error = ""
        message = ""
        undoable = false
        operation = label
        operationSource = ""
        selectedForAction = path
        actionOutput = ""
        actionError = ""
        actionProcess.exec([AppConfig.pythonCommand, AppConfig.backendPath, command, path])
        return true
    }

    Process {
        id: scanProcess
        stdout: StdioCollector {
            onStreamFinished: {
                // Nothing changed on disk: keep the gallery as it is.
                if (text && text === service.lastScan && !service.currentUncertain) {
                    if (service.error.startsWith("Could not scan")) service.error = ""
                    service.scanning = false
                    return
                }
                try {
                    const parsed = JSON.parse(text)
                    if (parsed.current) {
                        service.hasSeenCurrent = true
                        service.currentUncertain = false
                        let known = null
                        if (parsed.appliedPath) {
                            for (const key of ["favorites", "anime", "general", "gooner", "workshop"]) {
                                const match = parsed.sources[key].items.find(item => item.path === parsed.appliedPath)
                                if (match) { known = match; break }
                            }
                        }
                        service.lastKnownImage = known
                    } else if (service.currentUncertain && service.lastKnownImage) {
                        parsed.current = Object.assign({}, service.lastKnownImage, { stale: true })
                    }
                    service.catalog = parsed
                    service.lastScan = text
                    if (parsed.missingThumbs && !thumbProcess.running)
                        thumbProcess.exec([AppConfig.pythonCommand, AppConfig.backendPath, "thumbs"])
                    if (service.error.startsWith("Could not scan")) service.error = ""
                } catch (exception) {
                    service.error = "Could not read wallpaper folders"
                    console.warn("wallpick scan:", exception, text)
                }
                service.scanning = false
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim())
                    console.warn("wallpick scan:", text.trim())
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                service.scanning = false
                service.error = "Could not scan wallpaper folders"
            }
            if (service.refreshPending) Qt.callLater(service.refresh)
        }
    }

    Process {
        id: thumbProcess
        stdout: StdioCollector {
            onStreamFinished: {
                let made = 0
                try { made = JSON.parse(text).made } catch (exception) { made = 0 }
                if (made > 0) service.refresh()
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim())
                    console.warn("wallpick thumbs:", text.trim())
            }
        }
    }

    Process {
        id: searchProcess
        stdout: SplitParser { onRead: line => service.receiveSearch(line) }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim())
                    console.warn("wallpick search:", text.trim())
            }
        }
        onExited: (exitCode, exitStatus) => {
            const request = service.searchRequest
            service.searchRequest = null
            if (service.pendingSearch) {
                Qt.callLater(() => { if (service.pendingSearch) service.startSearch(service.pendingSearch) })
                return
            }
            // Cleared while running, or complete before its previews were cached.
            if (!request || request.finished)
                return
            service.searching = false
            if (request.shown) {
                // Some boards answered; keep what they listed.
                service.resultsPage = request.page
                service.searchFinished(true)
                return
            }
            if (request.page === 1) service.results = []
            service.searchError = exitCode === 124 ? "The search timed out. Please try again."
                                : "Search failed. Check the network or try other tags."
            service.searchFinished(false)
        }
    }

    Process {
        id: previewProcess
        stdout: StdioCollector { onStreamFinished: service.previewOutput = text }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim())
                    console.warn("wallpick preview:", text.trim())
            }
        }
        onExited: (exitCode, exitStatus) => {
            const request = service.previewRequest
            service.previewRequest = null
            if (service.pendingPreview) {
                const next = service.pendingPreview
                Qt.callLater(() => { if (service.pendingPreview === next) service.fetchPreview(next) })
                return
            }
            if (!request)
                return
            let parsed = null
            if (exitCode === 0) {
                try { parsed = JSON.parse(service.previewOutput) } catch (exception) { parsed = null }
            }
            if (!parsed || !parsed.url) {
                service.previewFailed(request.key)
                return
            }
            const cache = Object.assign({}, service.previewCache)
            cache[request.key] = parsed.url
            service.previewCache = cache
        }
    }

    Process {
        id: suggestProcess
        stdout: StdioCollector { onStreamFinished: service.suggestOutput = text }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim())
                    console.warn("wallpick suggest:", text.trim())
            }
        }
        onExited: (exitCode, exitStatus) => {
            const request = service.suggestRequest
            service.suggestRequest = null
            if (service.pendingSuggest) {
                const next = service.pendingSuggest
                Qt.callLater(() => { if (service.pendingSuggest === next) service.suggest(next.source, next.words) })
                return
            }
            if (!request)
                return
            let parsed = null
            if (exitCode === 0) {
                try { parsed = JSON.parse(service.suggestOutput) } catch (exception) { parsed = null }
            }
            // Completions are a convenience; a failed lookup just shows none.
            service.suggestions = parsed && Array.isArray(parsed.suggestions) ? parsed.suggestions : []
        }
    }

    Process {
        id: actionProcess
        stdout: StdioCollector { onStreamFinished: service.actionOutput = text }
        stderr: StdioCollector { onStreamFinished: service.actionError = text }
        onExited: (exitCode, exitStatus) => {
            const completedOperation = service.operation
            service.busy = false
            if (exitCode !== 0 && completedOperation.startsWith("random") && service.hasSeenCurrent)
                service.currentUncertain = true
            if (exitCode === 0) {
                let outcome = null
                try { outcome = JSON.parse(service.actionOutput) } catch (exception) { outcome = null }
                service.undoable = completedOperation === "Apply" || completedOperation === "ApplyResult"
                                   || completedOperation.startsWith("random")
                service.message = outcome && outcome.existing ? "Already in favorites" :
                                  completedOperation === "Unfavorite" ? "Removed from favorites" :
                                  completedOperation === "Undo" ? "Previous wallpaper restored" :
                                  completedOperation === "Apply" || completedOperation === "ApplyResult" ? "Wallpaper applied" :
                                  completedOperation === "Favorite" || completedOperation === "FavoriteResult" ? "Added to favorites" :
                                  "Random wallpaper fetched and applied"
                service.error = ""
            } else if (exitCode === 3) {
                // Something only the user can fix, such as signing in to Steam;
                // the backend's own sentence says what to do.
                const lines = service.actionError.trim().split("\n").filter(line => line.startsWith("wallpick: "))
                service.error = lines.length ? lines[lines.length - 1].slice(10) : "This action needs your attention."
            } else {
                service.error = exitCode === 124 ? "The request timed out. Please try again." :
                                completedOperation === "Apply" ? "Could not apply this wallpaper." :
                                completedOperation === "Favorite" ? "Could not save this favorite." :
                                completedOperation === "Unfavorite" ? "Could not remove this favorite." :
                                completedOperation === "Undo" ? "Could not restore the previous wallpaper." :
                                completedOperation === "ApplyResult" ? "Could not download this wallpaper." :
                                completedOperation === "FavoriteResult" ? "Could not download this favorite." :
                                "Could not fetch a wallpaper. Try other tags or try again."
                console.warn("wallpick", completedOperation, "failed:", service.actionError, service.actionOutput)
            }
            service.refresh()
            service.actionFinished(completedOperation, exitCode === 0)
        }
    }
}
