pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property string homeDir: Quickshell.env("HOME") || ""
    readonly property string stateBaseDir: Quickshell.env("XDG_STATE_HOME") || (homeDir !== "" ? (homeDir + "/.local/state") : "")
    readonly property string omarchyStateDir: stateBaseDir !== "" ? (stateBaseDir + "/omarchy/current") : ""

    property string themeName: "default"
    property bool isDarkTheme: true

    // Dynamic Palette
    property color bgDark: "#0d0e15"
    property color bgBase: "#12131c"
    property color bgSurface: "#181926"
    property color bgCard: "#1f2030"
    property color bgCardHover: "#282a3f"
    property color border: "#2e3046"
    property color borderLight: "#3f4260"

    property color textMain: "#cad3f5"
    property color textMuted: "#8087a2"
    property color textDim: "#5b6078"

    property color accent: "#00e5ff"       // Radar Neon Cyan
    property color accentHover: "#33ebff"
    property color accentGreen: "#a6da95"  // Online / Reachable
    property color accentOrange: "#f5a97f" // Stale / Delay
    property color accentRed: "#ed8796"    // Rogue / Alert
    property color accentPurple: "#c6a0f6"
    property color accentYellow: "#eed49f"

    // Typography (single font family per Omarchy standard)
    readonly property string fontFamily: "JetBrainsMono Nerd Font"
    readonly property string monoFont: "JetBrainsMono Nerd Font"
    readonly property string iconFont: "JetBrainsMono Nerd Font"

    // Spacing
    readonly property int radiusSm: 6
    readonly property int radiusMd: 10
    readonly property int radiusLg: 14

    property string lastLoadedRaw: ""

    function safeColor(value, fallbackHex) {
        if (!value || typeof value !== "string") return Qt.color(fallbackHex)
        try {
            var c = Qt.color(value.trim())
            if (c && isFinite(c.r) && isFinite(c.g) && isFinite(c.b)) {
                return c
            }
        } catch (e) {}
        return Qt.color(fallbackHex)
    }

    function loadColors(raw) {
        if (!raw || raw.trim().length === 0 || raw === lastLoadedRaw) return
        lastLoadedRaw = raw

        var dict = {}
        var lines = String(raw).split("\n")
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i].trim()
            if (!line || line.charAt(0) === '#') continue
            var match = line.match(/^([A-Za-z0-9_-]+)\s*=\s*["']?([^"'\r\n]+?)["']?\s*(?:#.*)?$/)
            if (match) {
                dict[match[1].toLowerCase()] = match[2].trim()
            }
        }

        var rawBase = dict["background"] || dict["bg"] || ""
        if (dict["mode"]) {
            root.isDarkTheme = (String(dict["mode"]).toLowerCase() !== "light")
        } else if (rawBase !== "") {
            var probeCol = safeColor(rawBase, "#12131c")
            var lum = 0.2126 * probeCol.r + 0.7152 * probeCol.g + 0.0722 * probeCol.b
            root.isDarkTheme = (lum < 0.5)
        } else {
            root.isDarkTheme = true
        }

        var baseCol = safeColor(rawBase, root.isDarkTheme ? "#12131c" : "#f0f2f5")
        var fgCol = safeColor(dict["foreground"] || dict["fg"] || "", root.isDarkTheme ? "#cad3f5" : "#181926")
        var accCol = safeColor(dict["accent"] || dict["color4"] || dict["color6"] || "", "#00e5ff")
        var selStr = dict["selection"] || dict["selection_background"] || ""
        var mutStr = dict["muted"] || dict["color8"] || ""

        var hasSel = selStr !== ""
        var selCol = hasSel ? safeColor(selStr, root.isDarkTheme ? "#1f2030" : "#e2e6ec") : baseCol
        var hasMut = mutStr !== ""
        var mutCol = hasMut ? safeColor(mutStr, root.isDarkTheme ? "#8087a2" : "#5b6078") : fgCol

        root.bgBase = baseCol

        if (root.isDarkTheme) {
            root.bgDark = dict["dark_background"] ? safeColor(dict["dark_background"], "#0d0e15") : Qt.darker(baseCol, 1.3)
            root.bgSurface = dict["lighter_background"]
                ? safeColor(dict["lighter_background"], "#181926")
                : (hasSel ? selCol : Qt.lighter(baseCol, 1.35))
            root.bgCard = (hasSel && selCol.toString() !== baseCol.toString()) ? selCol : Qt.lighter(baseCol, 1.6)
            root.bgCardHover = Qt.lighter(root.bgCard, 1.2)
            root.border = hasMut ? mutCol : Qt.rgba(fgCol.r, fgCol.g, fgCol.b, 0.18)
            root.borderLight = Qt.rgba(accCol.r, accCol.g, accCol.b, 0.4)
            root.textMain = dict["bright_foreground"] ? safeColor(dict["bright_foreground"], fgCol.toString()) : fgCol
            root.textMuted = dict["light_foreground"]
                ? safeColor(dict["light_foreground"], fgCol.toString())
                : (hasMut ? mutCol : Qt.rgba(fgCol.r, fgCol.g, fgCol.b, 0.7))
            root.textDim = dict["dark_foreground"]
                ? safeColor(dict["dark_foreground"], fgCol.toString())
                : (dict["color8"] ? safeColor(dict["color8"], fgCol.toString()) : Qt.rgba(fgCol.r, fgCol.g, fgCol.b, 0.45))
        } else {
            root.bgDark = Qt.darker(baseCol, 1.08)
            root.bgSurface = Qt.lighter(baseCol, 1.03)
            root.bgCard = Qt.darker(baseCol, 1.05)
            root.bgCardHover = Qt.darker(root.bgCard, 1.06)
            root.border = hasMut ? mutCol : Qt.rgba(fgCol.r, fgCol.g, fgCol.b, 0.18)
            root.borderLight = Qt.rgba(accCol.r, accCol.g, accCol.b, 0.4)
            root.textMain = dict["bright_foreground"] ? safeColor(dict["bright_foreground"], fgCol.toString()) : fgCol
            root.textMuted = dict["light_foreground"]
                ? safeColor(dict["light_foreground"], fgCol.toString())
                : (hasMut ? mutCol : Qt.rgba(fgCol.r, fgCol.g, fgCol.b, 0.7))
            root.textDim = Qt.rgba(fgCol.r, fgCol.g, fgCol.b, 0.45)
        }

        root.accent = accCol
        root.accentHover = Qt.lighter(accCol, 1.15)
        root.accentGreen = safeColor(dict["bright_green"] || dict["green"] || "", "#a6da95")
        root.accentOrange = safeColor(dict["orange"] || "", "#f5a97f")
        root.accentRed = safeColor(dict["red"] || "", "#ed8796")
        root.accentPurple = safeColor(dict["purple"] || "", "#c6a0f6")
        root.accentYellow = safeColor(dict["yellow"] || "", "#eed49f")
    }

    property FileView colorsFile: FileView {
        id: colorsFile
        path: root.omarchyStateDir !== "" ? (root.omarchyStateDir + "/theme/colors.toml") : ""
        watchChanges: true
        printErrors: false
        onLoaded: root.loadColors(text())
        onFileChanged: reload()
    }

    property FileView themeNameFile: FileView {
        id: themeNameFile
        path: root.omarchyStateDir !== "" ? (root.omarchyStateDir + "/theme.name") : ""
        watchChanges: true
        printErrors: false
        onLoaded: {
            var n = String(text() || "").trim()
            if (n.length > 0 && n !== root.themeName) {
                root.themeName = n
                root.lastLoadedRaw = ""
                colorsFile.reload()
            }
        }
        onFileChanged: {
            reload()
            root.lastLoadedRaw = ""
            colorsFile.reload()
        }
    }
}
