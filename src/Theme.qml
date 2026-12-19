pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// The palette follows pywal and updates live whenever wal rewrites
// colors.json. Surfaces stay neutral smoked glass in the Apple macOS spirit;
// the wallpaper accent is reserved for focus, active controls, and Apply.
Singleton {
    id: root

    property var wal: ({})

    readonly property string fontFamily: "Inter"
    readonly property string displayFontFamily: "Inter Display"

    function walColor(section, key, fallback) {
        const group = wal && wal[section]
        const value = group && group[key]
        return typeof value === "string" && /^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(value) ? value : fallback
    }
    function reloadPalette() {
        try {
            const parsed = JSON.parse(colorsFile.text())
            if (parsed && typeof parsed === "object") wal = parsed
        } catch (error) {
            // wal rewrites the file in place; keep the last complete palette.
        }
    }
    function mix(a, b, t) {
        return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
    }
    function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }
    // Smoked neutral surface gently tinted toward the wallpaper accent.
    function tone(t, a) { return alpha(mix(surfaceBase, tint, t), a === undefined ? 1 : a) }
    function over(top, bottom) {
        return Qt.rgba(top.r * top.a + bottom.r * (1 - top.a), top.g * top.a + bottom.g * (1 - top.a),
                       top.b * top.a + bottom.b * (1 - top.a), 1)
    }
    function luminance(c) {
        const channel = v => v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }
    function contrast(a, b) {
        const x = luminance(a), y = luminance(b)
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
    }
    // Pushes c away from the surface until text reaches the WCAG ratio.
    function readable(c, surface, ratio) {
        const extreme = luminance(surface) > 0.18 ? Qt.rgba(0, 0, 0, 1) : Qt.rgba(1, 1, 1, 1)
        let result = alpha(c, 1)
        for (let t = 0.1; contrast(result, surface) < ratio && t < 1.05; t += 0.1)
            result = mix(c, extreme, Math.min(t, 1))
        return result
    }

    FileView {
        id: colorsFile
        path: AppConfig.walColorsPath
        preload: true
        blockLoading: true
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.reloadPalette()
    }

    Component.onCompleted: reloadPalette()

    readonly property color base: walColor("special", "background", "#111317")
    readonly property color surfaceBase: mix(base, Qt.rgba(0.08, 0.09, 0.11, 1), 0.35)
    readonly property color foreground: walColor("special", "foreground", "#f5f5f7")
    // Same accent slot as the rest of the desktop's Quickshell widgets.
    readonly property color accent: walColor("colors", "color5", "#5e9eff")
    // Keep chrome calm and neutral so the wallpaper provides the colour.
    readonly property color tint: accent.hslSaturation > 0
        ? Qt.hsla(accent.hslHue, accent.hslSaturation * 0.38, Math.min(0.62, Math.max(0.32, accent.hslLightness)), 1) : accent
    readonly property color warm: walColor("colors", "color1", "#d8b38a")

    // Worst case for text: the translucent popup over a bright desktop.
    readonly property color brightBackdrop: over(background, Qt.rgba(1, 1, 1, 1))

    readonly property color background: alpha(surfaceBase, 0.80)
    readonly property color panel: alpha(Qt.rgba(1, 1, 1, 1), 0.065)
    readonly property color panelRaised: alpha(Qt.rgba(1, 1, 1, 1), 0.115)
    readonly property color panelPressed: alpha(Qt.rgba(1, 1, 1, 1), 0.045)
    readonly property color segmentTrack: alpha(Qt.rgba(0, 0, 0, 1), 0.28)
    readonly property color segmentActive: alpha(Qt.rgba(1, 1, 1, 1), 0.14)
    readonly property color field: alpha(Qt.rgba(0, 0, 0, 1), 0.26)
    readonly property color fieldFocus: alpha(Qt.rgba(0, 0, 0, 1), 0.34)
    readonly property color well: alpha(Qt.rgba(0, 0, 0, 1), 0.36)
    readonly property color stage: "transparent"
    readonly property color fade: alpha(surfaceBase, 0.88)
    readonly property color cardBase: tone(0.08, 0.96)
    readonly property color popover: alpha(surfaceBase, 0.94)
    readonly property color pill: alpha(Qt.rgba(0.06, 0.07, 0.09, 1), 0.72)
    readonly property color pillHover: alpha(Qt.rgba(0.12, 0.14, 0.18, 1), 0.82)
    readonly property color scrim: alpha(Qt.rgba(0, 0, 0, 1), 0.62)
    readonly property color shade: alpha(Qt.rgba(0, 0, 0, 1), 0.56)
    readonly property color glow: alpha(Qt.rgba(1, 1, 1, 1), 0.05)

    // Hairline Apple-style specular strokes.
    readonly property color border: alpha(Qt.rgba(1, 1, 1, 1), 0.09)
    readonly property color edge: alpha(Qt.rgba(1, 1, 1, 1), 0.13)
    readonly property color sheen: alpha(Qt.rgba(1, 1, 1, 1), 0.18)
    readonly property color sheenStrong: alpha(Qt.rgba(1, 1, 1, 1), 0.28)
    readonly property color selectedEdge: alpha(mix(accent, Qt.rgba(1, 1, 1, 1), 0.45), 0.92)
    readonly property color focusEdge: alpha(mix(accent, Qt.rgba(1, 1, 1, 1), 0.35), 0.72)

    readonly property color folder: tone(0.12)
    readonly property color folderSelected: tone(0.22)
    readonly property color folderGlow: tone(0.4)
    readonly property color pocket: tone(0.18)
    readonly property color pocketSelected: tone(0.28)
    readonly property color sheet: tone(0.26)
    readonly property color control: panel
    readonly property color controlHover: panelRaised
    readonly property color controlPressed: panelPressed

    readonly property color muted: readable(alpha(foreground, 0.68), brightBackdrop, 4.5)
    readonly property color dim: readable(alpha(foreground, 0.52), over(field, brightBackdrop), 4.5)
    readonly property color subtle: alpha(foreground, 0.44)
    readonly property color danger: "#ff8a80"
    readonly property color success: "#6ee7b7"
    readonly property color selectionText: readable(base, accent, 4.5)

    // Luminous macOS-style primary accent fill with crisp white label.
    readonly property color primaryAccent: accent.hslSaturation > 0.12
        ? Qt.hsla(accent.hslHue, Math.min(0.84, Math.max(0.48, accent.hslSaturation)),
                  Math.min(0.46, Math.max(0.36, accent.hslLightness)), 1)
        : Qt.rgba(0.04, 0.46, 0.96, 1)
    readonly property color primaryGlassTop: alpha(mix(primaryAccent, Qt.rgba(1, 1, 1, 1), 0.16), 0.96)
    readonly property color primaryGlassMiddle: alpha(primaryAccent, 0.96)
    readonly property color primaryGlassBottom: alpha(mix(primaryAccent, Qt.rgba(0, 0, 0, 1), 0.16), 0.98)
    readonly property color primaryGlassEdge: alpha(mix(primaryAccent, Qt.rgba(1, 1, 1, 1), 0.34), 0.58)
    readonly property color primaryGlassEdgeHover: alpha(mix(primaryAccent, Qt.rgba(1, 1, 1, 1), 0.54), 0.80)
    readonly property color primaryGlassSheen: alpha(Qt.rgba(1, 1, 1, 1), 0.24)
    readonly property color primaryGlassLine: alpha(Qt.rgba(1, 1, 1, 1), 0.42)
    readonly property color primaryGlassFloor: alpha(Qt.rgba(0, 0, 0, 1), 0.24)
    readonly property color primaryGlassText: contrast(Qt.rgba(1, 1, 1, 1), primaryAccent) >= 3.8
        ? Qt.rgba(1, 1, 1, 1)
        : readable(Qt.rgba(1, 1, 1, 1), primaryAccent, 4.5)

    readonly property int focusWidth: 2
    readonly property int radius: 22
    readonly property int fast: 150
    readonly property int normal: 240
}
