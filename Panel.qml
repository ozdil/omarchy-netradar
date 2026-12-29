import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "qml"

Panel {
  id: root
  moduleName: "ozdil.netradar"
  ipcTarget: "ozdil.netradar"
  manageIpc: false

  // ---- Layout & Theme tokens (zero hardcoded surface/text hex colors)
  readonly property bool vertical: bar ? bar.vertical === true : false
  readonly property int barSize: (bar && bar.barSize > 0) ? bar.barSize : (Style.bar && Style.bar.size ? Style.bar.size : 28)
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color warning: (Commons.Color.warning !== undefined && Commons.Color.warning) ? Commons.Color.warning : Qt.lighter(urgent, 1.2)
  readonly property color popupBg: (Commons.Color.popups && Commons.Color.popups.background) ? Commons.Color.popups.background : Commons.Color.background
  readonly property color badgeInk: Commons.Color.background
  readonly property color textSecondary: Util.alpha(foreground, 0.85)
  readonly property color textTertiary: Util.alpha(foreground, 0.65)
  readonly property color subtleFill: Util.alpha(foreground, 0.06)
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : Util.alpha(foreground, 0.08)
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : Util.alpha(accent, 0.16)
  readonly property string fontFamily: (bar && bar.fontFamily) || Style.font.family

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property string iface: ""
  property string localIp: "127.0.0.1"
  property string gateway: ""
  property int subnetMask: 24
  property int deviceCount: 0
  property var devices: []
  property var filteredDevices: []
  property string searchQuery: ""
  property bool isScanning: false
  property bool hasScanned: false
  property string scanError: ""
  property string copyNotice: ""
  property bool showAboutModal: false

  readonly property string xdgConfigHome: Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") ? (Quickshell.env("HOME") + "/.config") : "")
  readonly property string manifestPath: decodeURIComponent(Qt.resolvedUrl("manifest.json").toString().replace(/^file:\/\//, ""))
  readonly property string manifestFallbackPath: xdgConfigHome ? (xdgConfigHome + "/omarchy/plugins/ozdil.netradar/manifest.json") : ""

  property string pluginName: "NetRadar"
  property string pluginVersion: "1.4.0"
  property string pluginDescription: "Zero-trust local network scanner, ARP/ICMP device radar, ping monitor, and hardened SSH/Web service launcher for Omarchy Linux."
  property string pluginAuthor: "Ozan Özdil (ozdil)"
  property string pluginLicense: "MIT"
  property bool pluginVerified: false

  readonly property string repoUrl: "https://github.com/ozdil/omarchy-netradar"
  readonly property string sponsorUrl: "https://github.com/sponsors/ozdil"
  readonly property string coffeeUrl: "https://buymeacoffee.com/ozdil"

  readonly property color barIconColor: root.isScanning
    ? root.accent
    : (root.deviceCount > 0 ? root.barForeground : Qt.darker(root.barForeground, 1.55))

  function loadManifest(rawJson) {
    try {
      if (!rawJson || String(rawJson).trim() === "") return
      var parsed = JSON.parse(rawJson)
      if (parsed.name) root.pluginName = String(parsed.name)
      if (parsed.version) root.pluginVersion = String(parsed.version)
      if (parsed.description) root.pluginDescription = String(parsed.description)
      if (parsed.author) root.pluginAuthor = String(parsed.author)
      if (parsed.license) root.pluginLicense = String(parsed.license)
      root.pluginVerified = parsed.verified === true
    } catch (e) {}
  }

  property int selectedIndex: 0
  property bool cursorActive: false

  onOpenedChanged: {
    if (root.opened) {
      root.showAboutModal = false
      selectedIndex = 0
      cursorActive = false
      root.scan()
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    }
  }

  function moveCursor(dy) {
    if (root.showAboutModal) return
    var len = root.filteredDevices ? root.filteredDevices.length : 0
    if (len === 0) return
    if (!cursorActive) {
      cursorActive = true
      selectedIndex = 0
      return
    }
    var next = selectedIndex + dy
    if (next < 0) next = 0
    if (next >= len) next = len - 1
    selectedIndex = next
  }

  function activateSelected() {
    if (root.showAboutModal) return
    if (!root.filteredDevices || root.filteredDevices.length === 0) return
    var dev = root.filteredDevices[selectedIndex]
    if (dev && dev.ip) {
      root.ping(dev.ip)
    }
  }

  function resolveEnginePath() {
    return decodeURIComponent(Qt.resolvedUrl("netradar-engine").toString().replace(/^file:\/\//, ""))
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
    // Restrict strictly to loopback, RFC 1918 private, or IPv4 link-local ranges
    if (o0 === 127) return true
    if (o0 === 10) return true
    if (o0 === 172 && o1 >= 16 && o1 <= 31) return true
    if (o0 === 192 && o1 === 168) return true
    if (o0 === 169 && o1 === 254) return true
    return false
  }

  function isValidMac(mac) {
    return typeof mac === "string" && /^([0-9A-Fa-f]{2}[:-]){5}([0-9A-Fa-f]{2})$/.test(mac)
  }

  function openExternalUrl(url) {
    if (typeof url !== "string") return
    if (/[\s\x00-\x1f\x7f-\x9f\xa0\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff\\]/.test(url)) return
    if (!/^https:\/\/[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?(?::[1-9][0-9]{0,4})?(?:[/?#].*)?$/i.test(url)) return
    Qt.openUrlExternally(url)
  }

  function preferredWebPort(dev) {
    if (dev && dev.services && dev.services.length > 0) {
      for (var i = 0; i < dev.services.length; i++) {
        if (dev.services[i].port === 443) return 443
      }
      for (var j = 0; j < dev.services.length; j++) {
        if (dev.services[j].port === 80) return 80
      }
      for (var k = 0; k < dev.services.length; k++) {
        if (dev.services[k].port === 8080) return 8080
      }
    }
    return 80
  }

  function showNotice(msg) {
    root.copyNotice = msg
    copyNoticeTimer.restart()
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

  function toggleTrust(mac, currentTrust) {
    if (!isValidMac(mac)) return
    if (trustProc.running) trustProc.running = false
    var flag = currentTrust ? "--untrust" : "--trust"
    trustProc.command = [root.resolveEnginePath(), flag, mac]
    trustProc.running = true
    root.showNotice((currentTrust ? "Removed trust: " : "Trusted: ") + mac)
  }

  function openWeb(ip, port) {
    var p = Number(port)
    if (!isValidIp(ip) || !Number.isInteger(p) || p < 1 || p > 65535) return
    if (actionProc.running) actionProc.running = false
    actionProc.command = [root.resolveEnginePath(), "--web", ip, String(p)]
    actionProc.running = true
    root.showNotice("Opening web interface: " + ip + ":" + p)
  }

  function openSsh(ip) {
    if (!isValidIp(ip)) return
    if (actionProc.running) actionProc.running = false
    actionProc.command = [root.resolveEnginePath(), "--ssh", ip]
    actionProc.running = true
    root.showNotice("SSH terminal launched: " + ip)
  }

  function copyText(txt, label) {
    var safe = String(txt || "")
    if (safe === "") return
    if (copyProc.running) copyProc.running = false
    copyProc.command = ["wl-copy", "--", safe]
    copyProc.running = true
    root.showNotice(label + " copied: " + safe)
  }

  function filterDevices() {
    var q = root.searchQuery.trim().toLowerCase()
    if (q === "") {
      root.filteredDevices = root.devices.slice()
    } else {
      var list = []
      for (var i = 0; i < root.devices.length; i++) {
        var d = root.devices[i]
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
    if (root.filteredDevices.length === 0) {
      root.selectedIndex = 0
    } else if (root.selectedIndex >= root.filteredDevices.length) {
      root.selectedIndex = root.filteredDevices.length - 1
    }
  }

  onSearchQueryChanged: filterDevices()

  // Scan Subprocess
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
          root.iface = parsed.interface || ""
          root.localIp = parsed.local_ip || "127.0.0.1"
          root.gateway = parsed.gateway || ""
          root.subnetMask = (typeof parsed.subnet_mask === "number") ? parsed.subnet_mask : 24
          root.deviceCount = (typeof parsed.device_count === "number") ? parsed.device_count : 0
          root.devices = Array.isArray(parsed.devices) ? parsed.devices : []
          root.scanError = ""
          scanProc.parsedOk = true
          root.filterDevices()
        } catch (err) {
          scanProc.parsedOk = false
          root.scanError = "Failed to parse scanner output"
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
        root.scanError = scanProc.errText !== "" ? scanProc.errText : ("Scan failed (exit " + exitCode + ")")
      } else if (exitCode === 0 && !scanProc.parsedOk && root.scanError === "") {
        root.scanError = "Scanner returned empty output"
      }
      scanProc.parsedOk = false
    }
  }

  FileView {
    id: manifestWatcher
    path: root.manifestPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.loadManifest(text())
    onLoadFailed: {
      if (root.manifestFallbackPath !== "") {
        manifestFallbackWatcher.reload()
      }
    }
    onFileChanged: reload()
  }

  FileView {
    id: manifestFallbackWatcher
    path: root.manifestFallbackPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.loadManifest(text())
    onFileChanged: reload()
  }

  // Ping Subprocess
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

  // Clipboard copy process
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
    id: trustProc
    running: false
    command: []
    onExited: root.scan()
  }

  Timer {
    id: copyNoticeTimer
    interval: 2500
    running: false
    onTriggered: root.copyNotice = ""
  }

  // Auto-scan every 45s
  Timer {
    id: autoScanTimer
    interval: 45000
    running: true
    repeat: true
    onTriggered: root.scan()
  }

  Component.onCompleted: {
    root.scan()
  }

  Component.onDestruction: {
    if (scanProc.running) scanProc.running = false
    if (pingProc.running) pingProc.running = false
    if (copyProc.running) copyProc.running = false
    if (actionProc.running) actionProc.running = false
    if (trustProc.running) trustProc.running = false
    if (copyNoticeTimer.running) copyNoticeTimer.running = false
    if (autoScanTimer.running) autoScanTimer.running = false
  }

  // Top / Side Bar Icon Button
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰈀"
    foreground: root.barIconColor
    tooltipText: root.scanError !== ""
      ? ("NetRadar: " + root.scanError)
      : ("NetRadar: " + root.deviceCount + " Devices Connected" + (root.iface !== "" ? " (" + root.iface + ")" : ""))
    onPressed: function(b) {
      root.toggle()
    }

    Rectangle {
      visible: root.deviceCount > 0 && !root.vertical
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.margins: 2
      width: Style.space(14)
      height: Style.space(14)
      radius: Style.space(7)
      color: root.accent

      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: root.deviceCount > 99 ? "99+" : root.deviceCount.toString()
        font.family: root.fontFamily
        font.pixelSize: Style.font.micro
        font.bold: true
        color: root.badgeInk
      }
    }

    Rectangle {
      visible: root.deviceCount > 0 && root.vertical
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.margins: Math.max(2, Math.floor(root.barSize * 0.14))
      width: Style.space(6)
      height: Style.space(6)
      radius: Style.space(3)
      color: root.isScanning ? root.warning : root.accent
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(440))
    contentHeight: panel.fittedContentHeight(
      root.showAboutModal ? Math.max(Style.space(340), aboutCol.implicitHeight + Style.space(40)) : panelCol.implicitHeight,
      Style.space(620)
    )

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: searchInput.activeFocus
      onCloseRequested: {
        if (root.showAboutModal) {
          root.showAboutModal = false
        } else {
          root.close()
        }
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) { root.moveCursor(dy) }
      onActivateRequested: root.activateSelected()
      onTextKey: function(t) {
        if (t === "a" || t === "A") {
          root.showAboutModal = !root.showAboutModal
          return
        }
        if (root.showAboutModal) return
        var dev = (root.filteredDevices && root.filteredDevices[root.selectedIndex]) ? root.filteredDevices[root.selectedIndex] : null
        if (t === "r" || t === "R" || t === "s" || t === "S") {
          root.scan()
        } else if (t === "p" || t === "P") {
          root.activateSelected()
        } else if (t === "w" || t === "W") {
          if (dev && dev.ip) {
            root.openWeb(dev.ip, root.preferredWebPort(dev))
          }
        } else if (t === "h" || t === "H") {
          if (dev && dev.ip) {
            root.openSsh(dev.ip)
          }
        } else if (t === "c" || t === "C") {
          if (dev && dev.ip) {
            root.copyText(dev.ip, "IP")
          }
        } else if (t === "t" || t === "T") {
          if (dev && !dev.is_local && dev.mac && dev.mac !== "Self (Host)") {
            root.toggleTrust(dev.mac, Boolean(dev.is_trusted))
          }
        }
      }

      ScrollView {
        id: scrollArea
        anchors.fill: parent
        clip: true
        visible: !root.showAboutModal
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical.policy: panelCol.implicitHeight > height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff

        Column {
          id: panelCol
          width: scrollArea.availableWidth
          spacing: Style.space(12)

          // Header
          RowLayout {
            width: parent.width
            spacing: Style.space(10)

            Text {
              textFormat: Text.PlainText
              text: "󰈀"
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }

            Column {
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              spacing: Style.space(2)

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.pluginName
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
                elide: Text.ElideRight
              }

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.iface !== ""
                  ? (root.deviceCount + " Devices • " + root.iface + " (" + root.localIp + "/" + root.subnetMask + ")")
                  : (root.deviceCount + " Devices")
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtext
                elide: Text.ElideRight
              }
            }

            Button {
              id: aboutBtn
              flat: true
              implicitWidth: Style.space(34)
              implicitHeight: Style.space(34)
              tooltipText: "About & Imprint"
              onClicked: root.showAboutModal = !root.showAboutModal

              background: Rectangle {
                radius: Style.space(8)
                color: aboutBtn.hovered ? root.hoverFill : "transparent"
              }

              contentItem: Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: "󰋽"
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                color: root.showAboutModal ? root.accent : root.textTertiary
              }
            }

            // Scan / Refresh Button
            Button {
              id: refreshBtn
              flat: true
              implicitWidth: Style.space(34)
              implicitHeight: Style.space(34)
              tooltipText: "Scan Network (r)"
              onClicked: root.scan()

              background: Rectangle {
                radius: Style.space(8)
                color: refreshBtn.hovered ? root.hoverFill : "transparent"
              }

              contentItem: Text {
                id: refreshIcon
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: ""
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                color: root.isScanning ? root.accent : root.textTertiary

                NumberAnimation {
                  id: spinAnim
                  target: refreshIcon
                  property: "rotation"
                  running: root.isScanning
                  loops: Animation.Infinite
                  from: 0
                  to: 360
                  duration: 1000
                  onStopped: refreshIcon.rotation = 0
                }
              }
            }
          }

          // Gateway & Subnet Card
          Rectangle {
            width: parent.width
            implicitHeight: Style.space(42)
            radius: Style.space(8)
            color: root.subtleFill
            clip: true

            RowLayout {
              anchors.fill: parent
              anchors.margins: Style.space(10)
              spacing: Style.space(10)

              Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                textFormat: Text.PlainText
                text: "󰈀 Gateway: " + (root.gateway !== "" ? root.gateway : "—")
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                elide: Text.ElideRight
              }

              Rectangle {
                visible: root.isValidIp(root.gateway)
                implicitWidth: gwWebRow.implicitWidth + Style.space(12)
                implicitHeight: Style.space(22)
                radius: Style.space(4)
                color: Util.alpha(root.accent, 0.18)
                border.color: root.accent
                border.width: 1
                clip: true

                RowLayout {
                  id: gwWebRow
                  anchors.centerIn: parent
                  spacing: Style.space(4)
                  Text {
                    textFormat: Text.PlainText
                    text: "󰖟"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.micro
                    color: root.accent
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: "Open Web"
                    font.family: root.fontFamily
                    font.bold: true
                    font.pixelSize: Style.font.micro
                    color: root.foreground
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.openWeb(root.gateway, 80)
                }
              }

              Text {
                textFormat: Text.PlainText
                text: "Local: " + root.localIp
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          // Search Input
          Rectangle {
            width: parent.width
            implicitHeight: Style.space(38)
            radius: Style.space(8)
            color: root.subtleFill
            border.color: searchInput.activeFocus ? root.accent : "transparent"
            border.width: 1
            clip: true

            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                text: ""
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtext
              }

              // TextEdit-based bounded input: unlike TextField/TextInput, it does not
              // read the full foreign clipboard text on every selection change, and
              // paste is routed through a 4 KiB / 1 s bounded wl-paste process.
              BoundedTextInput {
                id: searchInput
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                verticalAlignment: TextEdit.AlignVCenter
                placeholderText: "Search IP, MAC, Hostname or Vendor..."
                placeholderTextColor: root.textTertiary
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtext
                maxLength: 256
                onTextChanged: root.searchQuery = text
              }

              // Clear Button
              Text {
                visible: searchInput.text.length > 0
                textFormat: Text.PlainText
                text: ""
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtext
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

          // Error Banner
          Rectangle {
            visible: root.scanError.length > 0
            width: parent.width
            implicitHeight: errRow.implicitHeight + Style.space(12)
            radius: Style.space(6)
            color: Util.alpha(root.urgent, 0.16)
            border.color: root.urgent
            border.width: 1
            clip: true

            RowLayout {
              id: errRow
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.margins: Style.space(8)
              spacing: Style.space(8)

              Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                textFormat: Text.PlainText
                text: root.scanError
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }

              Button {
                text: "Retry"
                bordered: true
                foreground: root.urgent
                accent: root.urgent
                fontFamily: root.fontFamily
                fontSize: Style.font.micro
                onClicked: root.scan()
              }
            }
          }

          // Copy / Action Notice
          Rectangle {
            visible: root.copyNotice.length > 0
            width: parent.width
            implicitHeight: Style.space(30)
            radius: Style.space(6)
            color: root.accent
            clip: true

            Text {
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              horizontalAlignment: Text.AlignHCenter
              textFormat: Text.PlainText
              text: root.copyNotice
              color: root.badgeInk
              font.family: root.fontFamily
              font.bold: true
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          // Device List
          Repeater {
            model: root.filteredDevices

            delegate: Rectangle {
              id: card
              required property var modelData
              required property int index
              readonly property bool isKeyboardFocused: root.cursorActive && index === root.selectedIndex
              width: panelCol.width
              implicitHeight: cardCol.implicitHeight + Style.space(20)
              radius: Style.space(10)
              clip: true
              color: isKeyboardFocused
                     ? root.selectedFill
                     : (modelData.is_gateway ? Util.alpha(root.accent, 0.10) : (modelData.is_local ? Util.alpha(root.foreground, 0.09) : root.subtleFill))
              border.color: isKeyboardFocused ? root.accent : (modelData.is_gateway ? root.accent : (modelData.is_local ? root.textTertiary : "transparent"))
              border.width: (isKeyboardFocused || modelData.is_gateway || modelData.is_local) ? 1 : 0

              Column {
                id: cardCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(10)
                spacing: Style.space(8)

                // Top row: Category Icon + Title + Vendor + Status
                RowLayout {
                  width: parent.width
                  spacing: Style.space(8)

                  // Category Icon
                  Rectangle {
                    width: Style.space(32)
                    height: Style.space(32)
                    radius: Style.space(16)
                    color: modelData.is_gateway ? root.accent : (modelData.is_local ? root.foreground : Util.alpha(root.foreground, 0.10))

                    Text {
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: modelData.icon || "󰛳"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtext
                      color: (modelData.is_gateway || modelData.is_local) ? root.badgeInk : root.foreground
                    }
                  }

                  // Name & Vendor
                  Column {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: Style.space(2)

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      text: (modelData.alias && modelData.alias.length > 0) ? modelData.alias : ((modelData.hostname && modelData.hostname.length > 0) ? modelData.hostname : (modelData.ip || ""))
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtext
                      font.bold: true
                      color: root.foreground
                      elide: Text.ElideRight
                    }

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      text: modelData.vendor || "Unknown Vendor"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.textTertiary
                      elide: Text.ElideRight
                    }
                  }

                  // Latency Badge
                  Rectangle {
                    visible: modelData.latency_ms !== null && modelData.latency_ms !== undefined
                    implicitWidth: latText.implicitWidth + Style.space(12)
                    implicitHeight: Style.space(22)
                    radius: Style.space(11)
                    color: Util.alpha(root.accent, 0.18)

                    Text {
                      id: latText
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: Number(modelData.latency_ms || 0).toFixed(1) + " ms"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.micro
                      font.bold: true
                      color: root.accent
                    }
                  }

                  // Trust Shield Icon / Toggle Button
                  Rectangle {
                    visible: !modelData.is_local
                    width: Style.space(22)
                    height: Style.space(22)
                    radius: Style.space(4)
                    color: modelData.is_trusted ? Util.alpha(root.accent, 0.16) : "transparent"

                    Text {
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: "󰒢"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: modelData.is_trusted ? root.accent : root.textTertiary
                    }

                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.toggleTrust(modelData.mac, Boolean(modelData.is_trusted))
                    }
                  }

                  // Status Dot
                  Rectangle {
                    width: Style.space(8)
                    height: Style.space(8)
                    radius: Style.space(4)
                    color: modelData.state === "REACHABLE" ? root.accent : root.warning
                  }
                }

                // Bottom row: IP pill & MAC pill (Click to copy)
                RowLayout {
                  width: parent.width
                  spacing: Style.space(8)

                  // IP Pill Button
                  Rectangle {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    implicitHeight: Style.space(26)
                    radius: Style.space(6)
                    color: ipMouse.containsMouse ? root.hoverFill : root.subtleFill
                    clip: true

                    RowLayout {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(8)
                      anchors.rightMargin: Style.space(8)
                      spacing: Style.space(4)
                      Text {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: "IP: " + (modelData.ip || "")
                        font.pixelSize: Style.font.caption
                        font.family: root.fontFamily
                        color: root.foreground
                        elide: Text.ElideRight
                      }
                      Text {
                        textFormat: Text.PlainText
                        text: ""
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.micro
                        color: root.textTertiary
                      }
                    }

                    MouseArea {
                      id: ipMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.copyText(modelData.ip, "IP")
                    }
                  }

                  // MAC Pill Button
                  Rectangle {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    implicitHeight: Style.space(26)
                    radius: Style.space(6)
                    color: macMouse.containsMouse ? root.hoverFill : root.subtleFill
                    clip: true

                    RowLayout {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(8)
                      anchors.rightMargin: Style.space(8)
                      spacing: Style.space(4)
                      Text {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: modelData.mac || ""
                        font.pixelSize: Style.font.micro
                        font.family: root.fontFamily
                        color: root.textSecondary
                        elide: Text.ElideRight
                      }
                      Text {
                        textFormat: Text.PlainText
                        text: ""
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.micro
                        color: root.textTertiary
                      }
                    }

                    MouseArea {
                      id: macMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.copyText(modelData.mac, "MAC")
                    }
                  }
                }
              }
            }
          }

          // Empty / Loading / Error State
          Item {
            visible: root.filteredDevices.length === 0
            width: parent.width
            implicitHeight: Style.space(80)

            Text {
              anchors.centerIn: parent
              width: parent.width - Style.space(24)
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              textFormat: Text.PlainText
              text: {
                if (root.isScanning && root.devices.length === 0) return "Scanning network..."
                if (root.scanError !== "" && root.devices.length === 0) return "Unable to scan network."
                if (root.devices.length === 0 && root.hasScanned) return "No devices found."
                if (root.devices.length === 0) return "Scanning network..."
                return "No devices matching search"
              }
              font.family: root.fontFamily
              color: root.textTertiary
              font.pixelSize: Style.font.subtext
            }
          }

          // Compact Keyboard Hint Footer
          Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: "r scan · p ping · w web · h ssh · c copy · t trust · a about"
            font.family: root.fontFamily
            font.pixelSize: Style.font.micro
            color: root.textTertiary
            elide: Text.ElideRight
          }
        }
      }

      // About & Imprint Modal Overlay
      Rectangle {
        id: aboutOverlay
        anchors.fill: parent
        visible: root.showAboutModal
        color: Util.alpha(root.popupBg, 0.97)
        z: 99
        clip: true

        MouseArea {
          anchors.fill: parent
          // Block underlying clicks
        }

        Flickable {
          id: aboutFlick
          anchors.fill: parent
          anchors.margins: Style.space(16)
          contentWidth: width
          contentHeight: aboutCol.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          flickableDirection: Flickable.VerticalFlick
          interactive: contentHeight > height

          Column {
            id: aboutCol
            width: aboutFlick.width
            spacing: Style.space(12)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                textFormat: Text.PlainText
                text: root.pluginName
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                elide: Text.ElideRight
              }

              Rectangle {
                visible: root.pluginVerified
                implicitWidth: verifBadgeText.implicitWidth + Style.space(8)
                implicitHeight: Style.space(18)
                radius: Style.space(4)
                color: Util.alpha(root.accent, 0.18)
                border.color: root.accent
                border.width: 1

                Text {
                  id: verifBadgeText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: "VERIFIED"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.micro
                  font.bold: true
                  color: root.accent
                }
              }

              Button {
                id: closeAboutBtn
                text: "󰅖"
                tooltipText: "Close"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                onClicked: root.showAboutModal = false
              }
            }

            Text {
              width: parent.width
              wrapMode: Text.WordWrap
              textFormat: Text.PlainText
              text: "Version: " + root.pluginVersion + "\nDeveloper: " + root.pluginAuthor + "\nLicense: " + root.pluginLicense + "\n\n" + root.pluginDescription
              color: root.textSecondary
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              lineHeight: 1.3
            }

            PanelSeparator {
              width: parent.width
              foreground: root.foreground
            }

            Button {
              width: parent.width
              text: "Source code"
              iconText: "󰊤"
              tooltipText: root.repoUrl.replace(/^https:\/\//, "")
              bordered: true
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.openExternalUrl(root.repoUrl)
            }

            Button {
              width: parent.width
              text: "Sponsor on GitHub"
              iconText: "󰋑"
              tooltipText: root.sponsorUrl.replace(/^https:\/\//, "")
              bordered: true
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.openExternalUrl(root.sponsorUrl)
            }

            Button {
              width: parent.width
              text: "Buy Me a Coffee"
              iconText: "󰅶"
              tooltipText: root.coffeeUrl.replace(/^https:\/\//, "")
              bordered: true
              foreground: root.foreground
              accent: root.warning
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.openExternalUrl(root.coffeeUrl)
            }
          }
        }
      }
    }
  }
}
