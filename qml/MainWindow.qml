import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import "theme"

Rectangle {
    id: root
    color: Theme.bgBase

    property string iface: "wlan0"
    property string localIp: "127.0.0.1"
    property string gateway: "192.168.1.1"
    property string gatewayMac: ""
    property bool arpSpoofWarning: false
    property int subnetMask: 24
    property int deviceCount: 0
    property int scanDurationMs: 0
    property var devices: []
    property var filteredDevices: []
    property string searchQuery: ""
    property string selectedCategory: "all"
    property bool isScanning: false
    property bool hasScanned: false
    property string scanError: ""
    property string copyNotice: ""

    // Editing Alias state
    property string editingMac: ""
    property string editingText: ""

    // Traffic tracking
    property real rxSpeedKb: 0
    property real txSpeedKb: 0
    property real lastRxBytes: 0
    property real lastTxBytes: 0
    property real lastTrafficTime: 0

    function resolveEnginePath() {
        var envBin = Quickshell.env("NETRADAR_ENGINE_BIN") || ""
        if (envBin.length > 0) {
            return envBin
        }
        var home = Quickshell.env("HOME") || ""
        if (home.length > 0) {
            return home + "/.local/bin/netradar-engine"
        }
        return "netradar-engine"
    }

    function isValidMac(mac) {
        return typeof mac === "string" && /^([0-9A-Fa-f]{2}[:-]){5}([0-9A-Fa-f]{2})$/.test(mac)
    }

    function isValidIp(ip) {
        if (typeof ip !== "string") return false
        if (ip.length === 0 || ip.length > 15 || ip.charAt(0) === "-") return false
        if (!/^(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}$/.test(ip)) return false
        var parts = ip.split(".")
        var o0 = Number(parts[0])
        var o1 = Number(parts[1])
        var o2 = Number(parts[2])
        var o3 = Number(parts[3])
        if (o0 > 255 || o1 > 255 || o2 > 255 || o3 > 255) return false
        if (o0 === 127) return true
        if (o0 === 10) return true
        if (o0 === 172 && o1 >= 16 && o1 <= 31) return true
        if (o0 === 192 && o1 === 168) return true
        if (o0 === 169 && o1 === 254) return true
        return false
    }

    function scan() {
        if (scanProc.running) return
        root.isScanning = true
        root.scanError = ""
        scanProc.errText = ""
        scanProc.command = [root.resolveEnginePath(), "--scan"]
        scanProc.running = true
    }

    function ping(ip) {
        if (!isValidIp(ip)) return
        if (pingProc.running) pingProc.running = false
        pingProc.command = [root.resolveEnginePath(), "--ping", ip]
        pingProc.running = true
    }

    function probe(ip) {
        if (!isValidIp(ip)) return
        if (probeProc.running) probeProc.running = false
        probeProc.command = [root.resolveEnginePath(), "--probe", ip]
        probeProc.running = true
    }

    function toggleTrust(mac, currentTrust) {
        if (!isValidMac(mac)) return
        if (trustProc.running) trustProc.running = false
        var flag = currentTrust ? "--untrust" : "--trust"
        trustProc.command = [root.resolveEnginePath(), flag, mac]
        trustProc.running = true
    }

    property string pendingAliasPayload: ""

    function saveAlias(mac, alias) {
        if (!isValidMac(mac)) return
        var cleanAlias = String(alias || "").replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, "").trim().slice(0, 64)
        if (aliasProc.running) aliasProc.running = false
        root.pendingAliasPayload = cleanAlias
        aliasProc.command = [root.resolveEnginePath(), "--set-alias", mac]
        aliasProc.running = true
        root.editingMac = ""
    }

    function openWeb(ip, port) {
        var p = Number(port)
        if (!isValidIp(ip) || !Number.isInteger(p) || p < 1 || p > 65535) return
        if (actionProc.running) actionProc.running = false
        actionProc.command = [root.resolveEnginePath(), "--web", ip, String(p)]
        actionProc.running = true
        root.copyNotice = I18n.t("opening_web") + ip + ":" + p
        noticeTimer.restart()
    }

    function openSsh(ip) {
        if (!isValidIp(ip)) return
        if (actionProc.running) actionProc.running = false
        actionProc.command = [root.resolveEnginePath(), "--ssh", ip]
        actionProc.running = true
        root.copyNotice = I18n.t("opening_ssh") + ip
        noticeTimer.restart()
    }

    function copyText(txt, label) {
        var safe = String(txt || "")
        if (safe === "") return
        if (copyProc.running) copyProc.running = false
        copyProc.command = ["wl-copy", "--", safe]
        copyProc.running = true
        root.copyNotice = label + " " + I18n.t("copied") + ": " + safe
        noticeTimer.restart()
    }

    function filterDevices() {
        var q = root.searchQuery.trim().toLowerCase()
        var cat = root.selectedCategory
        var list = []
        for (var i = 0; i < root.devices.length; i++) {
            var d = root.devices[i]
            var matchCat = (cat === "all") || (d.category === cat)
            if (!matchCat) continue

            if (q === "") {
                list.push(d)
                continue
            }

            var matchIp = (d.ip || "").toLowerCase().indexOf(q) !== -1
            var matchMac = (d.mac || "").toLowerCase().indexOf(q) !== -1
            var matchHost = (d.hostname || "").toLowerCase().indexOf(q) !== -1
            var matchVendor = (d.vendor || "").toLowerCase().indexOf(q) !== -1
            var matchAlias = (d.alias || "").toLowerCase().indexOf(q) !== -1
            if (matchIp || matchMac || matchHost || matchVendor || matchAlias) {
                list.push(d)
            }
        }
        root.filteredDevices = list
    }

    onSearchQueryChanged: filterDevices()
    onSelectedCategoryChanged: filterDevices()

    // Subprocesses
    Process {
        id: scanProc
        running: false
        command: []
        property string errText: ""
        property bool parsedOk: false

        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var raw = String(text || "").slice(0, 65536)
                if (!raw || raw.trim().length === 0) {
                    scanProc.parsedOk = false
                    return
                }
                try {
                    var parsed = JSON.parse(raw)
                    if (parsed && parsed.error) {
                        root.scanError = String(parsed.error)
                        scanProc.parsedOk = false
                        return
                    }
                    root.iface = parsed.interface || "wlan0"
                    root.localIp = parsed.local_ip || "127.0.0.1"
                    root.gateway = parsed.gateway || "192.168.1.1"
                    root.gatewayMac = parsed.gateway_mac || ""
                    root.arpSpoofWarning = Boolean(parsed.arp_spoof_warning)
                    root.subnetMask = (typeof parsed.subnet_mask === "number") ? parsed.subnet_mask : 24
                    root.deviceCount = (typeof parsed.device_count === "number") ? parsed.device_count : 0
                    root.scanDurationMs = (typeof parsed.scan_duration_ms === "number") ? parsed.scan_duration_ms : 0
                    root.devices = Array.isArray(parsed.devices) ? parsed.devices : []
                    root.scanError = ""
                    scanProc.parsedOk = true
                    root.filterDevices()

                    // Update traffic speeds
                    if (parsed.traffic) {
                        var now = Date.now() / 1000.0
                        if (root.lastTrafficTime > 0) {
                            var dt = now - root.lastTrafficTime
                            if (dt > 0.5) {
                                root.rxSpeedKb = Math.max(0, (parsed.traffic.rx_bytes - root.lastRxBytes) / (dt * 1024.0))
                                root.txSpeedKb = Math.max(0, (parsed.traffic.tx_bytes - root.lastTxBytes) / (dt * 1024.0))
                            }
                        }
                        root.lastRxBytes = parsed.traffic.rx_bytes
                        root.lastTxBytes = parsed.traffic.tx_bytes
                        root.lastTrafficTime = now
                    }

                    // Alert on new unknown devices
                    if (parsed.new_devices_detected > 0) {
                        if (notifyProc.running) notifyProc.running = false
                        notifyProc.command = [
                            "notify-send",
                            "-u", "normal",
                            "-i", "network-wired",
                            "--",
                            "󰈀 NetRadar: New Device",
                            String(parsed.new_devices_detected) + " new device(s) joined the network!"
                        ]
                        notifyProc.running = true
                    }
                } catch (err) {
                    scanProc.parsedOk = false
                    root.scanError = I18n.t("scan_error")
                }
            }
        }

        stderr: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var rawErr = String(text || "").slice(0, 512).trim()
                if (rawErr.length > 0) {
                    scanProc.errText = rawErr
                }
            }
        }

        onExited: function(exitCode) {
            root.isScanning = false
            root.hasScanned = true
            if (exitCode !== 0 && root.scanError === "") {
                root.scanError = scanProc.errText !== "" ? scanProc.errText : I18n.t("scan_error")
            } else if (exitCode === 0 && !scanProc.parsedOk && root.scanError === "") {
                root.scanError = I18n.t("scan_error")
            }
            scanProc.parsedOk = false
        }
    }

    Process {
        id: pingProc
        running: false
        command: []
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var raw = String(text || "").slice(0, 4096)
                if (!raw) return
                try {
                    var res = JSON.parse(raw)
                    if (res.ip && res.latency_ms !== null && res.latency_ms !== undefined && isFinite(Number(res.latency_ms))) {
                        var updated = root.devices.slice()
                        for (var i = 0; i < updated.length; i++) {
                            if (updated[i].ip === res.ip) {
                                var clone = Object.assign({}, updated[i])
                                clone.latency_ms = Number(res.latency_ms)
                                updated[i] = clone
                                root.devices = updated
                                root.filterDevices()
                                break
                            }
                        }
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: probeProc
        running: false
        command: []
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var raw = String(text || "").slice(0, 4096)
                if (!raw) return
                try {
                    var res = JSON.parse(raw)
                    if (res.ip && Array.isArray(res.services)) {
                        var updated = root.devices.slice()
                        for (var i = 0; i < updated.length; i++) {
                            if (updated[i].ip === res.ip) {
                                var clone = Object.assign({}, updated[i])
                                clone.services = res.services
                                updated[i] = clone
                                root.devices = updated
                                root.filterDevices()
                                break
                            }
                        }
                        root.copyNotice = res.ip + ": " + res.services.length + " " + I18n.t("services_found")
                        noticeTimer.restart()
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: trustProc
        running: false
        command: []
        onExited: root.scan()
    }

    Process {
        id: aliasProc
        running: false
        command: []
        stdinEnabled: true
        onStarted: {
            if (root.pendingAliasPayload !== undefined) {
                aliasProc.write(root.pendingAliasPayload + "\n")
                root.pendingAliasPayload = ""
            }
        }
        onExited: {
            root.pendingAliasPayload = ""
            root.scan()
        }
    }

    Process {
        id: copyProc
        running: false
        command: []
    }

    Process {
        id: actionProc
        running: false
        command: []
    }

    Process {
        id: notifyProc
        running: false
        command: []
    }

    Timer {
        id: noticeTimer
        interval: 3000
        running: false
        onTriggered: root.copyNotice = ""
    }

    Component.onCompleted: scan()

    Component.onDestruction: {
        if (scanProc.running) scanProc.running = false
        if (pingProc.running) pingProc.running = false
        if (probeProc.running) probeProc.running = false
        if (trustProc.running) trustProc.running = false
        if (aliasProc.running) aliasProc.running = false
        if (copyProc.running) copyProc.running = false
        if (actionProc.running) actionProc.running = false
        if (notifyProc.running) notifyProc.running = false
        if (noticeTimer.running) noticeTimer.running = false
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 20
        spacing: 14

        // ARP Spoofing Warning Banner (Red Alert)
        Rectangle {
            visible: root.arpSpoofWarning
            Layout.fillWidth: true
            implicitHeight: arpRow.implicitHeight + 20
            radius: Theme.radiusMd
            color: Theme.accentRed

            RowLayout {
                id: arpRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: 10
                spacing: 10
                Text {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    text: " " + I18n.t("arp_warning")
                    font.family: Theme.fontFamily
                    font.bold: true
                    font.pixelSize: 12
                    color: Theme.bgDark
                }
            }
        }

        // Header Bar
        RowLayout {
            Layout.fillWidth: true
            spacing: 14

            Rectangle {
                width: 44
                height: 44
                radius: 12
                color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                border.color: Theme.accent
                border.width: 1

                Text {
                    anchors.centerIn: parent
                    textFormat: Text.PlainText
                    text: "󰈀"
                    font.family: Theme.fontFamily
                    font.pixelSize: 22
                    color: Theme.accent
                }
            }

            Column {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 3

                RowLayout {
                    spacing: 8
                    Text {
                        textFormat: Text.PlainText
                        text: I18n.t("app_title")
                        font.family: Theme.fontFamily
                        font.pixelSize: 18
                        font.bold: true
                        color: Theme.textMain
                    }

                    Rectangle {
                        implicitWidth: devBadge.implicitWidth + 14
                        implicitHeight: 20
                        radius: 10
                        color: Theme.accent

                        Text {
                            id: devBadge
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: root.deviceCount + " " + I18n.t("devices")
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            font.bold: true
                            color: Theme.bgDark
                        }
                    }

                    // Traffic Speed Pill
                    Rectangle {
                        implicitWidth: speedText.implicitWidth + 16
                        implicitHeight: 20
                        radius: 10
                        color: Theme.bgSurface
                        border.color: Theme.border
                        border.width: 1

                        Text {
                            id: speedText
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: "↓ " + root.rxSpeedKb.toFixed(1) + " KB/s  ↑ " + root.txSpeedKb.toFixed(1) + " KB/s"
                            font.pixelSize: 10
                            font.family: Theme.monoFont
                            color: Theme.accentGreen
                        }
                    }
                }

                Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: I18n.t("interface") + ": " + root.iface + " (" + root.localIp + "/" + root.subnetMask + ") • " + I18n.t("gateway") + ": " + root.gateway + " • " + I18n.t("duration") + ": " + root.scanDurationMs + " ms"
                    font.family: Theme.fontFamily
                    font.pixelSize: 12
                    color: Theme.textMuted
                    elide: Text.ElideRight
                }
            }

            // Language Switch Button [ EN | TR ]
            Rectangle {
                implicitWidth: 72
                implicitHeight: 36
                radius: Theme.radiusMd
                color: Theme.bgSurface
                border.color: Theme.border
                border.width: 1

                RowLayout {
                    anchors.centerIn: parent
                    spacing: 4

                    Text {
                        textFormat: Text.PlainText
                        text: "EN"
                        font.family: Theme.fontFamily
                        font.pixelSize: 11
                        font.bold: I18n.lang === "en"
                        color: I18n.lang === "en" ? Theme.accent : Theme.textDim
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: "•"
                        font.pixelSize: 9
                        color: Theme.border
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: "TR"
                        font.family: Theme.fontFamily
                        font.pixelSize: 11
                        font.bold: I18n.lang === "tr"
                        color: I18n.lang === "tr" ? Theme.accent : Theme.textDim
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    hoverEnabled: true
                    onClicked: I18n.toggleLang()
                }
            }

            // Refresh / Scan Button
            Button {
                id: refreshBtn
                implicitWidth: scanBtnRow.implicitWidth + 24
                implicitHeight: 38
                onClicked: root.scan()

                background: Rectangle {
                    radius: Theme.radiusMd
                    color: refreshBtn.hovered ? Theme.accentHover : Theme.accent
                }

                contentItem: RowLayout {
                    id: scanBtnRow
                    anchors.centerIn: parent
                    spacing: 8
                    Text {
                        id: scanSpinIcon
                        textFormat: Text.PlainText
                        text: ""
                        font.family: Theme.fontFamily
                        font.pixelSize: 13
                        color: Theme.bgDark

                        NumberAnimation {
                            id: spinAnim
                            target: scanSpinIcon
                            property: "rotation"
                            running: root.isScanning
                            loops: Animation.Infinite
                            from: 0
                            to: 360
                            duration: 1000
                            onStopped: scanSpinIcon.rotation = 0
                        }
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: root.isScanning ? I18n.t("scanning") : I18n.t("scan_network")
                        font.family: Theme.fontFamily
                        font.pixelSize: 13
                        font.bold: true
                        color: Theme.bgDark
                    }
                }
            }
        }

        // Search & Filter Toolbar
        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            // Search Bar
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 40
                radius: Theme.radiusMd
                color: Theme.bgSurface
                border.color: searchInput.activeFocus ? Theme.accent : Theme.border
                border.width: 1

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 8

                    Text {
                        textFormat: Text.PlainText
                        text: ""
                        font.family: Theme.fontFamily
                        color: Theme.textMuted
                        font.pixelSize: 13
                    }

                    BoundedTextInput {
                        id: searchInput
                        Layout.fillWidth: true
                        placeholderText: I18n.t("search_placeholder")
                        placeholderTextColor: Theme.textDim
                        color: Theme.textMain
                        font.family: Theme.fontFamily
                        font.pixelSize: 13
                        verticalAlignment: TextEdit.AlignVCenter
                        maxLength: 128
                        onTextChanged: root.searchQuery = text
                    }

                    Text {
                        visible: searchInput.text.length > 0
                        textFormat: Text.PlainText
                        text: ""
                        font.family: Theme.fontFamily
                        color: Theme.textMuted
                        font.pixelSize: 12
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                searchInput.text = ""
                                root.searchQuery = ""
                            }
                        }
                    }
                }
            }

            // Category Filter Chips
            RowLayout {
                spacing: 6

                Repeater {
                    model: [
                        { id: "all", labelKey: "cat_all" },
                        { id: "router", labelKey: "cat_router" },
                        { id: "pc", labelKey: "cat_pc" },
                        { id: "phone", labelKey: "cat_phone" },
                        { id: "iot", labelKey: "cat_iot" }
                    ]

                    delegate: Rectangle {
                        implicitWidth: chipText.implicitWidth + 20
                        implicitHeight: 36
                        radius: Theme.radiusSm
                        color: root.selectedCategory === modelData.id ? Theme.accent : (chipMouse.containsMouse ? Theme.bgCardHover : Theme.bgSurface)
                        border.color: root.selectedCategory === modelData.id ? Theme.accent : Theme.border
                        border.width: 1

                        Text {
                            id: chipText
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: I18n.t(modelData.labelKey)
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            font.bold: root.selectedCategory === modelData.id
                            color: root.selectedCategory === modelData.id ? Theme.bgDark : Theme.textMain
                        }

                        MouseArea {
                            id: chipMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.selectedCategory = modelData.id
                        }
                    }
                }
            }
        }

        // Scan Error Banner
        Rectangle {
            visible: root.scanError.length > 0
            Layout.fillWidth: true
            implicitHeight: errBannerRow.implicitHeight + 16
            radius: Theme.radiusSm
            color: Qt.rgba(Theme.accentRed.r, Theme.accentRed.g, Theme.accentRed.b, 0.16)
            border.color: Theme.accentRed
            border.width: 1

            RowLayout {
                id: errBannerRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: 10
                spacing: 10

                Text {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    text: root.scanError
                    color: Theme.accentRed
                    font.family: Theme.fontFamily
                    font.pixelSize: 12
                }

                Button {
                    text: I18n.t("retry")
                    onClicked: root.scan()
                }
            }
        }

        // Copy Notice Banner
        Rectangle {
            visible: root.copyNotice.length > 0
            Layout.fillWidth: true
            implicitHeight: 32
            radius: Theme.radiusSm
            color: Theme.accentGreen
            clip: true

            Text {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: root.copyNotice
                color: Theme.bgDark
                font.family: Theme.fontFamily
                font.bold: true
                font.pixelSize: 12
            }
        }

        // Device Cards Scroll Area
        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ScrollBar.vertical.policy: ScrollBar.AsNeeded

            ListView {
                id: deviceList
                width: parent.width
                spacing: 10
                model: root.filteredDevices

                delegate: Rectangle {
                    id: cardItem
                    width: deviceList.width
                    implicitHeight: cardLayout.implicitHeight + 24
                    radius: Theme.radiusMd
                    color: modelData.is_gateway ? Qt.rgba(0, 0.9, 1, 0.06) : (modelData.is_local ? Qt.rgba(0.65, 0.85, 0.58, 0.06) : (cardHover.containsMouse ? Theme.bgCardHover : Theme.bgCard))
                    border.color: modelData.is_gateway ? Theme.accent : (modelData.is_local ? Theme.accentGreen : (modelData.is_new ? Theme.accentOrange : Theme.border))
                    border.width: 1

                    MouseArea {
                        id: cardHover
                        anchors.fill: parent
                        hoverEnabled: true
                    }

                    ColumnLayout {
                        id: cardLayout
                        anchors.fill: parent
                        anchors.margins: 14
                        spacing: 12

                        // Main Info Row
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 14

                            // Category Icon Avatar
                            Rectangle {
                                width: 44
                                height: 44
                                radius: 22
                                color: modelData.is_gateway ? Theme.accent : (modelData.is_local ? Theme.accentGreen : Qt.rgba(1, 1, 1, 0.08))

                                Text {
                                    anchors.centerIn: parent
                                    textFormat: Text.PlainText
                                    text: modelData.icon || "󰛳"
                                    font.pixelSize: 20
                                    color: (modelData.is_gateway || modelData.is_local) ? Theme.bgDark : Theme.textMain
                                }
                            }

                            // Hostname, Custom Nickname, Vendor, and Badges
                            Column {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                spacing: 4

                                RowLayout {
                                    width: parent.width
                                    spacing: 8

                                    // Display name or Inline Edit Input
                                    Item {
                                        Layout.maximumWidth: root.editingMac === modelData.mac ? 240 : 280
                                        implicitWidth: root.editingMac === modelData.mac ? 220 : nameLabel.implicitWidth
                                        implicitHeight: 24
                                        clip: true

                                        Text {
                                            id: nameLabel
                                            anchors.fill: parent
                                            verticalAlignment: Text.AlignVCenter
                                            visible: root.editingMac !== modelData.mac
                                            textFormat: Text.PlainText
                                            text: (modelData.alias && modelData.alias.length > 0) ? modelData.alias : ((modelData.hostname && modelData.hostname.length > 0) ? modelData.hostname : modelData.ip)
                                            font.family: Theme.fontFamily
                                            font.pixelSize: 14
                                            font.bold: true
                                            color: Theme.textMain
                                            elide: Text.ElideRight
                                        }

                                        BoundedTextInput {
                                            id: editInput
                                            visible: root.editingMac === modelData.mac
                                            anchors.fill: parent
                                            text: root.editingText
                                            color: Theme.textMain
                                            font.family: Theme.fontFamily
                                            font.pixelSize: 13
                                            verticalAlignment: TextEdit.AlignVCenter
                                            leftPadding: 6
                                            rightPadding: 6
                                            maxLength: 64
                                            Rectangle {
                                                z: -1
                                                anchors.fill: parent
                                                color: Theme.bgSurface
                                                border.color: Theme.accent
                                                border.width: 1
                                                radius: Theme.radiusSm
                                            }
                                            onAccepted: {
                                                root.saveAlias(modelData.mac, text)
                                            }
                                        }
                                    }

                                    // Inline Edit / Save Button
                                    Text {
                                        textFormat: Text.PlainText
                                        text: root.editingMac === modelData.mac ? "" : ""
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 12
                                        color: Theme.accent
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (root.editingMac === modelData.mac) {
                                                    root.saveAlias(modelData.mac, editInput.text)
                                                } else {
                                                    root.editingMac = modelData.mac
                                                    root.editingText = modelData.alias || modelData.hostname || ""
                                                }
                                            }
                                        }
                                    }

                                    // Role Badges
                                    Rectangle {
                                        visible: modelData.is_gateway
                                        implicitWidth: gwBadge.implicitWidth + 14
                                        implicitHeight: 20
                                        radius: 4
                                        color: Theme.accent

                                        Text {
                                            id: gwBadge
                                            anchors.centerIn: parent
                                            textFormat: Text.PlainText
                                            text: I18n.t("badge_gateway")
                                            font.pixelSize: 9
                                            font.bold: true
                                            color: Theme.bgDark
                                        }
                                    }

                                    Rectangle {
                                        visible: modelData.is_local
                                        implicitWidth: hostBadge.implicitWidth + 14
                                        implicitHeight: 20
                                        radius: 4
                                        color: Theme.accentGreen

                                        Text {
                                            id: hostBadge
                                            anchors.centerIn: parent
                                            textFormat: Text.PlainText
                                            text: I18n.t("badge_this_pc")
                                            font.pixelSize: 9
                                            font.bold: true
                                            color: Theme.bgDark
                                        }
                                    }

                                    // New / Rogue Device Alert Badge
                                    Rectangle {
                                        visible: modelData.is_new
                                        implicitWidth: newBadge.implicitWidth + 14
                                        implicitHeight: 20
                                        radius: 4
                                        color: Theme.accentOrange

                                        Text {
                                            id: newBadge
                                            anchors.centerIn: parent
                                            textFormat: Text.PlainText
                                            text: I18n.t("badge_new")
                                            font.pixelSize: 9
                                            font.bold: true
                                            color: Theme.bgDark
                                        }
                                    }

                                    Item { Layout.fillWidth: true }
                                }

                                Text {
                                    width: parent.width
                                    textFormat: Text.PlainText
                                    text: modelData.vendor || I18n.t("unknown_vendor")
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 12
                                    color: Theme.textMuted
                                    elide: Text.ElideRight
                                }
                            }

                            // Trust Shield Toggle Button
                            Rectangle {
                                implicitWidth: 32
                                implicitHeight: 32
                                radius: Theme.radiusSm
                                color: modelData.is_trusted ? Qt.rgba(Theme.accentGreen.r, Theme.accentGreen.g, Theme.accentGreen.b, 0.15) : Theme.bgSurface
                                border.color: modelData.is_trusted ? Theme.accentGreen : Theme.border
                                border.width: 1

                                Text {
                                    anchors.centerIn: parent
                                    textFormat: Text.PlainText
                                    text: "󰒢"
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 16
                                    color: modelData.is_trusted ? Theme.accentGreen : Theme.textDim
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.toggleTrust(modelData.mac, Boolean(modelData.is_trusted))
                                }
                            }

                            // IP Address Button (Click to copy)
                            Rectangle {
                                implicitWidth: ipText.implicitWidth + 24
                                implicitHeight: 32
                                radius: Theme.radiusSm
                                clip: true
                                color: ipBtnMouse.containsMouse ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15) : Theme.bgSurface
                                border.color: Theme.border
                                border.width: 1

                                RowLayout {
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        id: ipText
                                        textFormat: Text.PlainText
                                        text: modelData.ip
                                        font.family: Theme.monoFont
                                        font.pixelSize: 12
                                        font.bold: true
                                        color: Theme.textMain
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: ""
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 11
                                        color: Theme.textMuted
                                    }
                                }

                                MouseArea {
                                    id: ipBtnMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.copyText(modelData.ip, "IP")
                                }
                            }

                            // MAC Address Button (Click to copy)
                            Rectangle {
                                implicitWidth: macText.implicitWidth + 20
                                implicitHeight: 32
                                radius: Theme.radiusSm
                                clip: true
                                color: macBtnMouse.containsMouse ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15) : Theme.bgSurface
                                border.color: Theme.border
                                border.width: 1

                                RowLayout {
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        id: macText
                                        textFormat: Text.PlainText
                                        text: modelData.mac
                                        font.family: Theme.monoFont
                                        font.pixelSize: 11
                                        color: Theme.textMuted
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: ""
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 10
                                        color: Theme.textMuted
                                    }
                                }

                                MouseArea {
                                    id: macBtnMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.copyText(modelData.mac, "MAC")
                                }
                            }

                            // Ping / Latency Pill
                            Rectangle {
                                readonly property bool hasLatency: modelData.latency_ms !== null && modelData.latency_ms !== undefined
                                implicitWidth: Math.max(68, latText.implicitWidth + 16)
                                implicitHeight: 32
                                radius: Theme.radiusSm
                                color: hasLatency ? Qt.rgba(Theme.accentGreen.r, Theme.accentGreen.g, Theme.accentGreen.b, 0.15) : Theme.bgSurface
                                border.color: hasLatency ? Theme.accentGreen : Theme.border
                                border.width: 1

                                Text {
                                    id: latText
                                    anchors.centerIn: parent
                                    textFormat: Text.PlainText
                                    text: (modelData.latency_ms !== null && modelData.latency_ms !== undefined) ? (Number(modelData.latency_ms).toFixed(1) + " ms") : I18n.t("btn_ping")
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 11
                                    font.bold: true
                                    color: (modelData.latency_ms !== null && modelData.latency_ms !== undefined) ? Theme.accentGreen : Theme.textMuted
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.ping(modelData.ip)
                                }
                            }

                            // Reachability Dot
                            Rectangle {
                                width: 10
                                height: 10
                                radius: 5
                                color: modelData.state === "REACHABLE" ? Theme.accentGreen : Theme.accentOrange
                            }
                        }

                        // Services & Direct Connect Action Bar (Generous padding & dynamic sizing)
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10

                            // Service scan on-demand button (Fully dynamic with 22px padding)
                            Rectangle {
                                implicitWidth: probeRow.implicitWidth + 24
                                implicitHeight: 28
                                radius: Theme.radiusSm
                                color: probeMouse.containsMouse ? Theme.bgCardHover : Theme.bgSurface
                                border.color: Theme.border
                                border.width: 1

                                RowLayout {
                                    id: probeRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        textFormat: Text.PlainText
                                        text: "󰈀"
                                        font.pixelSize: 12
                                        color: Theme.accent
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: (modelData.services && modelData.services.length > 0) ? I18n.t("btn_services") : I18n.t("btn_scan_ports")
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: Theme.textMain
                                    }
                                }

                                MouseArea {
                                    id: probeMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.probe(modelData.ip)
                                }
                            }

                            // Display detected service badges
                            Repeater {
                                model: modelData.services || []
                                delegate: Rectangle {
                                    implicitWidth: sRow.implicitWidth + 18
                                    implicitHeight: 28
                                    radius: Theme.radiusSm
                                    color: Qt.rgba(0, 0.9, 1, 0.12)
                                    border.color: Theme.accent
                                    border.width: 1

                                    RowLayout {
                                        id: sRow
                                        anchors.centerIn: parent
                                        Text {
                                            textFormat: Text.PlainText
                                            text: modelData.port + " " + modelData.name
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: Theme.accent
                                        }
                                    }
                                }
                            }

                            // Direct Web Access button (if HTTP/HTTPS/WebUI open)
                            Button {
                                visible: {
                                    var s = modelData.services || []
                                    for (var i = 0; i < s.length; i++) {
                                        if (s[i].port === 80 || s[i].port === 443 || s[i].port === 8080) return true
                                    }
                                    return false
                                }
                                implicitWidth: webRow.implicitWidth + 24
                                implicitHeight: 28
                                background: Rectangle {
                                    color: Qt.rgba(0, 0.9, 1, 0.2)
                                    border.color: Theme.accent
                                    border.width: 1
                                    radius: Theme.radiusSm
                                }
                                contentItem: RowLayout {
                                    id: webRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        textFormat: Text.PlainText
                                        text: "󰖟"
                                        font.pixelSize: 12
                                        color: Theme.accent
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: I18n.t("btn_web_ui")
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.textMain
                                    }
                                }
                                onClicked: {
                                    var port = 80
                                    var s = modelData.services || []
                                    for (var i = 0; i < s.length; i++) {
                                        if (s[i].port === 443) { port = 443; break }
                                        if (s[i].port === 80) { port = 80; break }
                                        if (s[i].port === 8080) { port = 8080; break }
                                    }
                                    root.openWeb(modelData.ip, port)
                                }
                            }

                            // Direct SSH Access button (if port 22 open)
                            Button {
                                visible: {
                                    var s = modelData.services || []
                                    for (var i = 0; i < s.length; i++) {
                                        if (s[i].port === 22) return true
                                    }
                                    return false
                                }
                                implicitWidth: sshRow.implicitWidth + 24
                                implicitHeight: 28
                                background: Rectangle {
                                    color: Qt.rgba(0.65, 0.85, 0.58, 0.2)
                                    border.color: Theme.accentGreen
                                    border.width: 1
                                    radius: Theme.radiusSm
                                }
                                contentItem: RowLayout {
                                    id: sshRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        textFormat: Text.PlainText
                                        text: "󰞷"
                                        font.pixelSize: 12
                                        color: Theme.accentGreen
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: I18n.t("btn_ssh")
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.textMain
                                    }
                                }
                                onClicked: root.openSsh(modelData.ip)
                            }
                        }
                    }
                }
                Item {
                    anchors.fill: parent
                    visible: root.filteredDevices.length === 0

                    Text {
                        anchors.centerIn: parent
                        width: parent.width - 40
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        text: {
                            if (root.isScanning && root.devices.length === 0) return I18n.t("scanning")
                            if (root.scanError !== "" && root.devices.length === 0) return I18n.t("scan_error")
                            if (root.devices.length === 0 && root.hasScanned) return I18n.t("no_devices")
                            if (root.devices.length === 0) return I18n.t("scanning")
                            return I18n.t("no_matches")
                        }
                        font.family: Theme.fontFamily
                        font.pixelSize: 13
                        color: Theme.textMuted
                    }
                }
            }
        }

        // Footer Bar
        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: "󰄬 " + I18n.t("footer_security")
                font.family: Theme.fontFamily
                font.pixelSize: 11
                color: Theme.textDim
            }

            Text {
                textFormat: Text.PlainText
                text: "NetRadar v1.4.0 (MIT)"
                font.family: Theme.fontFamily
                font.pixelSize: 11
                color: Theme.textDim
            }
        }
    }
}
