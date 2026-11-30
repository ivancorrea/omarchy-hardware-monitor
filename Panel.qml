import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// CPU temperature in the bar; CPU, GPU, memory, storage and fans in a panel.
// Readings come straight from /proc and sysfs files found once at load by
// discover.sh, so updating the bar never spawns a process. While the panel is
// open it runs df for disk space, and nvidia-smi only when the NVIDIA GPU is
// already awake, so the monitor never keeps a laptop dGPU out of RTD3.
Panel {
  id: root
  moduleName: "ivancorrea.hardware-monitor"
  ipcTarget: "ivancorrea.hardware-monitor"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property int hotCpu: 85
  readonly property int warmCpu: 70
  readonly property string chipGlyph: ""

  // Sensor files, filled in by discover.sh
  property string cpuTempPath: ""
  property string nvmeTempPath: ""
  property var ramTempPaths: []
  property var fanPaths: []
  property string gpuVendor: ""
  property string gpuPci: ""
  property string gpuHwmon: ""

  // Readings
  property int cpuTemp: -1
  property real cpuUsage: -1
  property real cpuMhz: -1
  property real prevBusy: -1
  property real prevIdle: -1
  property real memTotal: 0
  property real memAvail: 0
  property real swapTotal: 0
  property real swapFree: 0
  property int nvmeTemp: -1
  property var ramTemps: ({})
  property var fanRpms: ({})
  // Filesystems holding / and /home (one entry when they share a device).
  property var disks: []
  property int diskTick: 0
  // "unknown" until power/runtime_status is read; "" when the GPU has no runtime PM.
  property string gpuState: "unknown"
  property var gpu: ({})

  readonly property bool cpuHot: cpuTemp >= hotCpu
  readonly property real memFraction: memTotal > 0 ? (memTotal - memAvail) / memTotal : -1
  readonly property real swapFraction: swapTotal > 0 ? (swapTotal - swapFree) / swapTotal : -1
  readonly property int ramTemp: maxOf(ramTemps)
  readonly property var fanList: valuesOf(fanRpms)
  readonly property bool gpuAwake: gpuPci !== "" && (gpuState === "" || gpuState === "active")
  readonly property bool gpuHasData: gpuAwake && gpu.temp !== undefined
  // AMD sensor files are only opened while they are wanted and the card is awake.
  readonly property bool amdLive: gpuVendor === "amd" && opened && gpuAwake

  function maxOf(map) {
    var best = -1
    for (var k in map) if (map[k] > best) best = map[k]
    return best
  }

  function valuesOf(map) {
    var out = []
    for (var k in map) if (map[k] >= 0) out.push(map[k])
    return out
  }

  function withEntry(map, key, value) {
    var next = Object.assign({}, map)
    next[key] = value
    return next
  }

  function milli(text) {
    var n = parseInt(String(text).trim(), 10)
    return isNaN(n) ? -1 : Math.round(n / 1000)
  }

  function parseDiscovery(raw) {
    var ram = [], fans = []
    var lines = String(raw).split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].match(/^([a-z_]+)=(\/sys\/[A-Za-z0-9_.:\/-]+|nvidia|amd)$/)
      if (!m) continue
      switch (m[1]) {
        case "cpu_temp": cpuTempPath = m[2]; break
        case "nvme_temp": nvmeTempPath = m[2]; break
        case "ram_temp": ram.push(m[2]); break
        case "fan": fans.push(m[2]); break
        case "gpu_vendor": gpuVendor = m[2]; break
        case "gpu_pci": gpuPci = m[2]; break
        case "gpu_hwmon": gpuHwmon = m[2]; break
      }
    }
    ramTempPaths = ram
    fanPaths = fans
    refreshBar()
  }

  function parseStat(text) {
    var m = String(text).match(/^cpu\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)/)
    if (!m) return
    var busy = +m[1] + +m[2] + +m[3] + +m[6] + +m[7] + +m[8]
    var idle = +m[4] + +m[5]
    if (prevBusy >= 0) {
      var db = busy - prevBusy, di = idle - prevIdle
      if (db + di > 0) cpuUsage = Math.max(0, Math.min(1, db / (db + di)))
    }
    prevBusy = busy
    prevIdle = idle
  }

  function parseMeminfo(text) {
    var lines = String(text).split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].match(/^(MemTotal|MemAvailable|SwapTotal|SwapFree):\s+(\d+)/)
      if (!m) continue
      var v = +m[2]
      if (m[1] === "MemTotal") memTotal = v
      else if (m[1] === "MemAvailable") memAvail = v
      else if (m[1] === "SwapTotal") swapTotal = v
      else swapFree = v
    }
  }

  function parseCpuinfo(text) {
    var re = /^cpu MHz\s*:\s*([0-9.]+)/gm, m, sum = 0, n = 0
    while ((m = re.exec(String(text))) !== null) { sum += +m[1]; n++ }
    cpuMhz = n > 0 ? sum / n : -1
  }

  function parseDf(text) {
    var out = [], seen = {}
    var lines = String(text).split("\n")
    for (var i = 1; i < lines.length; i++) {
      var f = lines[i].trim().split(/\s+/)
      if (f.length < 4 || !/^\d+$/.test(f[1]) || !/^\d+$/.test(f[2])) continue
      if (seen[f[0]] || +f[1] <= 0) continue
      seen[f[0]] = true
      out.push({ target: f.slice(3).join(" "), size: +f[1], avail: +f[2] })
    }
    disks = out
  }

  function parseNvidia(text) {
    var f = String(text).trim().split(/\s*,\s*/)
    if (f.length < 5 || !/^\d+$/.test(f[0])) return
    gpu = { temp: +f[0], util: +f[1], memUsed: +f[2] / 1024, memTotal: +f[3] / 1024, power: /^[0-9.]+$/.test(f[4]) ? +f[4] : -1 }
  }

  function refreshBar() {
    if (cpuTempPath !== "") cpuTempFile.reload()
  }

  function refreshPanel() {
    refreshBar()
    statFile.reload()
    memFile.reload()
    cpuinfoFile.reload()
    if (nvmeTempPath !== "") nvmeFile.reload()
    // Disk space changes slowly: on open, then every 10 s.
    if (diskTick % 5 === 0 && !dfProc.running) dfProc.running = true
    diskTick++
    for (var i = 0; i < ramFiles.count; i++) ramFiles.objectAt(i).reload()
    for (var j = 0; j < fanFiles.count; j++) fanFiles.objectAt(j).reload()
    // The GPU is queried from gpuStateFile's onLoaded, once its power state is fresh.
    if (gpuPci !== "") gpuStateFile.reload()
  }

  function queryGpu() {
    if (!opened) return
    if (!gpuAwake) { gpu = ({}); return }
    if (gpuVendor === "nvidia") {
      if (!nvidiaProc.running) nvidiaProc.running = true
    } else if (gpuVendor === "amd") {
      amdTempFile.reload(); amdBusyFile.reload(); amdVramUsedFile.reload(); amdVramTotalFile.reload(); amdPowerFile.reload()
    }
  }

  function num(v, decimals) { return Commons.I18n.formatNumber(v, decimals || 0) }
  function temp(v) { return v === undefined || v < 0 ? "—" : num(v) + "°C" }
  function percent(f) { return f === undefined || f < 0 ? "—" : num(Math.round(f * 100)) + "%" }
  function gib(kb) { return num(kb / 1048576, 1) + " GB" }
  // Disk sizes in decimal units, as drives and file managers show them.
  function bytes(b) { return b >= 1e12 ? num(b / 1e12, 2) + " TB" : num(b / 1e9, b >= 1e11 ? 0 : 1) + " GB" }
  function diskFraction(d) { return d && d.size > 0 ? (d.size - d.avail) / d.size : -1 }

  function tempColor(v, warm, hot) {
    if (v === undefined || v < 0) return root.bar.foreground
    if (v >= hot) return root.bar.urgent
    if (v >= warm) return Qt.tint(root.bar.foreground, Qt.rgba(root.bar.urgent.r, root.bar.urgent.g, root.bar.urgent.b, 0.45))
    return root.bar.foreground
  }

  onOpenedChanged: if (opened) { diskTick = 0; refreshPanel() }

  Process {
    id: discoverProc
    running: true
    command: ["bash", Qt.resolvedUrl("discover.sh").toString().replace("file://", "")]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.parseDiscovery(text) }
  }

  Process {
    id: dfProc
    environment: ({ LC_ALL: "C" })
    command: ["timeout", "3", "df", "-B1", "--output=source,size,avail,target", "/", "/home"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.parseDf(text) }
  }

  Process {
    id: nvidiaProc
    command: ["timeout", "3", "nvidia-smi", "--query-gpu=temperature.gpu,utilization.gpu,memory.used,memory.total,power.draw", "--format=csv,noheader,nounits"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.parseNvidia(text) }
  }

  // Bar: CPU temperature every 5 s. Panel open: everything every 2 s.
  Timer {
    interval: root.opened ? 2000 : 5000
    running: root.cpuTempPath !== "" || root.opened
    repeat: true
    onTriggered: root.opened ? root.refreshPanel() : root.refreshBar()
  }

  FileView { id: cpuTempFile; path: root.cpuTempPath; printErrors: false; onLoaded: root.cpuTemp = root.milli(text()) }
  FileView { id: statFile; path: "/proc/stat"; printErrors: false; onLoaded: root.parseStat(text()) }
  FileView { id: memFile; path: "/proc/meminfo"; printErrors: false; onLoaded: root.parseMeminfo(text()) }
  FileView { id: cpuinfoFile; path: "/proc/cpuinfo"; printErrors: false; onLoaded: root.parseCpuinfo(text()) }
  FileView { id: nvmeFile; path: root.nvmeTempPath; printErrors: false; onLoaded: root.nvmeTemp = root.milli(text()) }
  FileView {
    id: gpuStateFile
    path: root.gpuPci !== "" ? root.gpuPci + "/power/runtime_status" : ""
    printErrors: false
    onLoaded: {
      root.gpuState = text().trim()
      root.queryGpu()
    }
    onLoadFailed: {
      root.gpuState = ""
      root.queryGpu()
    }
  }

  FileView { id: amdTempFile; path: root.amdLive && root.gpuHwmon !== "" ? root.gpuHwmon + "/temp1_input" : ""; printErrors: false; onLoaded: root.gpu = root.withEntry(root.gpu, "temp", root.milli(text())) }
  FileView { id: amdPowerFile; path: root.amdLive && root.gpuHwmon !== "" ? root.gpuHwmon + "/power1_average" : ""; printErrors: false; onLoaded: root.gpu = root.withEntry(root.gpu, "power", parseInt(text(), 10) / 1000000) }
  FileView { id: amdBusyFile; path: root.amdLive ? root.gpuPci + "/gpu_busy_percent" : ""; printErrors: false; onLoaded: root.gpu = root.withEntry(root.gpu, "util", parseInt(text(), 10)) }
  FileView { id: amdVramUsedFile; path: root.amdLive ? root.gpuPci + "/mem_info_vram_used" : ""; printErrors: false; onLoaded: root.gpu = root.withEntry(root.gpu, "memUsed", parseInt(text(), 10) / 1073741824) }
  FileView { id: amdVramTotalFile; path: root.amdLive ? root.gpuPci + "/mem_info_vram_total" : ""; printErrors: false; onLoaded: root.gpu = root.withEntry(root.gpu, "memTotal", parseInt(text(), 10) / 1073741824) }

  Instantiator {
    id: ramFiles
    model: root.ramTempPaths
    delegate: FileView {
      required property string modelData
      path: modelData
      printErrors: false
      onLoaded: root.ramTemps = root.withEntry(root.ramTemps, modelData, root.milli(text()))
    }
  }

  Instantiator {
    id: fanFiles
    model: root.fanPaths
    delegate: FileView {
      required property string modelData
      path: modelData
      printErrors: false
      onLoaded: {
        var rpm = parseInt(text(), 10)
        root.fanRpms = root.withEntry(root.fanRpms, modelData, isNaN(rpm) ? -1 : rpm)
      }
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.chipGlyph
    labelText: !vertical && root.cpuTemp >= 0 ? root.num(root.cpuTemp) + "°" : ""
    slotSize: Style.bar.iconSlot * (!vertical && root.cpuTemp >= 0 ? 2 : 1)
    active: root.cpuHot
    tooltipText: ""
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroTemp.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.chipGlyph
            color: root.tempColor(root.cpuTemp, root.warmCpu, root.hotCpu)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            Behavior on color { ColorAnimation { duration: Style.duration(200) } }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: heroTemp.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              textFormat: Text.PlainText
              text: strings.t("title")
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              textFormat: Text.PlainText
              text: strings.t("subtitle").toUpperCase()
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          Text {
            id: heroTemp
            textFormat: Text.PlainText
            text: root.cpuTemp >= 0 ? root.num(root.cpuTemp) + "°" : "—"
            color: root.tempColor(root.cpuTemp, root.warmCpu, root.hotCpu)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            Behavior on color { ColorAnimation { duration: Style.duration(200) } }
          }
        }

        // ---------- CPU ----------
        PanelSeparator { foreground: root.bar.foreground }
        Section {
          title: strings.t("cpu")
          fraction: root.cpuUsage
          Pair { label: strings.t("usage"); value: root.percent(root.cpuUsage) }
          Pair { label: strings.t("temperature"); value: root.temp(root.cpuTemp); valueColor: root.tempColor(root.cpuTemp, root.warmCpu, root.hotCpu) }
          Pair { visible: root.cpuMhz > 0; label: strings.t("frequency"); value: root.num(root.cpuMhz / 1000, 2) + " GHz" }
        }

        // ---------- GPU ----------
        PanelSeparator { visible: root.gpuPci !== ""; foreground: root.bar.foreground }
        Section {
          visible: root.gpuPci !== ""
          title: root.gpuVendor === "amd" ? strings.t("gpuAmd") : strings.t("gpu")
          fraction: root.gpuHasData && root.gpu.util !== undefined ? root.gpu.util / 100 : -1
          Pair { visible: !root.gpuAwake; label: strings.t("gpuSleeping"); value: "" }
          Pair { visible: root.gpuAwake && !root.gpuHasData; label: strings.t("gpuUnavailable"); value: "" }
          Pair { visible: root.gpuHasData; label: strings.t("usage"); value: root.gpu.util !== undefined ? root.num(root.gpu.util) + "%" : "—" }
          Pair { visible: root.gpuHasData; label: strings.t("temperature"); value: root.temp(root.gpu.temp); valueColor: root.tempColor(root.gpu.temp, 75, 87) }
          Pair {
            visible: root.gpuHasData && root.gpu.memTotal > 0
            label: strings.t("vram")
            value: root.gpu.memTotal > 0 ? root.num(root.gpu.memUsed, 1) + " / " + root.num(root.gpu.memTotal, 1) + " GB" : "—"
          }
          Pair { visible: root.gpuHasData && root.gpu.power >= 0; label: strings.t("power"); value: root.gpu.power >= 0 ? root.num(root.gpu.power, 1) + " W" : "—" }
        }

        // ---------- Memory ----------
        PanelSeparator { foreground: root.bar.foreground }
        Section {
          title: strings.t("memory")
          fraction: root.memFraction
          Pair { label: strings.t("used"); value: root.memFraction >= 0 ? root.gib(root.memTotal - root.memAvail) + " / " + root.gib(root.memTotal) : "—" }
          Pair { visible: root.swapTotal > 0; label: strings.t("swap"); value: root.swapFraction >= 0 ? root.gib(root.swapTotal - root.swapFree) + " / " + root.gib(root.swapTotal) : "—" }
          Pair { visible: root.ramTemp >= 0; label: strings.t("ramTemp"); value: root.temp(root.ramTemp); valueColor: root.tempColor(root.ramTemp, 70, 80) }
        }

        // ---------- Storage ----------
        PanelSeparator { visible: root.nvmeTemp >= 0 || root.disks.length > 0; foreground: root.bar.foreground }
        Section {
          visible: root.nvmeTemp >= 0 || root.disks.length > 0
          title: strings.t("storage")
          fraction: root.diskFraction(root.disks[0])
          Pair {
            visible: root.disks.length > 0
            label: root.disks.length > 1 ? strings.t("usedOn").arg(root.disks[0].target) : strings.t("used")
            value: root.disks.length > 0 ? root.bytes(root.disks[0].size - root.disks[0].avail) + " / " + root.bytes(root.disks[0].size) : "—"
          }
          Pair {
            visible: root.disks.length > 0
            label: strings.t("free")
            value: root.disks.length > 0 ? root.bytes(root.disks[0].avail) + " · " + root.percent(1 - root.diskFraction(root.disks[0])) : "—"
          }
          Repeater {
            model: root.disks.slice(1)
            Pair {
              required property var modelData
              label: strings.t("usedOn").arg(modelData.target)
              value: root.bytes(modelData.size - modelData.avail) + " / " + root.bytes(modelData.size) + " · " + root.percent(root.diskFraction(modelData))
            }
          }
          Pair { visible: root.nvmeTemp >= 0; label: strings.t("nvmeTemp"); value: root.temp(root.nvmeTemp); valueColor: root.tempColor(root.nvmeTemp, 65, 75) }
        }

        // ---------- Fans ----------
        PanelSeparator { visible: root.fanList.length > 0; foreground: root.bar.foreground }
        Section {
          visible: root.fanList.length > 0
          title: strings.t("fans")
          Repeater {
            model: root.fanList
            Pair {
              required property var modelData
              required property int index
              label: strings.t("fan").arg(Commons.I18n.formatNumber(index + 1))
              value: root.num(modelData) + " RPM"
            }
          }
        }
      }
    }
  }

  // A titled block with an optional usage bar and key/value rows.
  component Section: Column {
    property string title: ""
    property real fraction: -1
    default property alias rows: rowsColumn.data

    width: parent.width
    spacing: Style.space(8)

    PanelSectionHeader {
      text: parent.title
      foreground: root.bar.foreground
      fontFamily: root.bar.fontFamily
    }

    Item {
      visible: parent.fraction >= 0
      width: parent.width
      implicitHeight: Style.space(6)
      Rectangle {
        id: track
        anchors.fill: parent
        radius: height / 2
        color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.12)
      }
      Rectangle {
        anchors.left: track.left
        anchors.verticalCenter: track.verticalCenter
        height: track.height
        radius: track.radius
        color: root.bar.foreground
        width: Math.max(track.height, track.width * Math.max(0, Math.min(1, parent.parent.fraction)))
        Behavior on width { NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
      }
    }

    Column {
      id: rowsColumn
      width: parent.width
      spacing: Style.spacing.labelGap
    }
  }

  component Pair: Row {
    property string label: ""
    property string value: ""
    property color valueColor: root.bar.foreground

    width: parent ? parent.width : 0
    spacing: Style.space(8)

    Text {
      id: labelText
      textFormat: Text.PlainText
      text: parent.label
      color: root.bar.foreground
      opacity: 0.6
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Item { width: Math.max(0, parent.width - labelText.implicitWidth - valueText.implicitWidth - parent.spacing * 2); height: 1 }
    Text {
      id: valueText
      textFormat: Text.PlainText
      text: parent.value
      color: parent.valueColor
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
      Behavior on color { ColorAnimation { duration: Style.duration(200) } }
    }
  }
}
