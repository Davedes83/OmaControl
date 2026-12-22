import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model

// One page per part of the computer, picked from the list on the left.
Item {
  id: page
  property var app
  readonly property var d: app.live
  readonly property var hw: app.hw
  readonly property var bat: d.battery || ({})
  property int secs: 3600
  readonly property string cur: app.hwPage

  function n(v, dec) { return Commons.I18n.formatNumber(Number(v) || 0, dec || 0) }
  function pct(v) { return page.n(v) + "%" }
  function deg(v) { return v > 0 ? page.n(v) + "°C" : "–" }
  function size(mb) { return mb >= 1048576 ? page.n(mb / 1048576, 1) + " TB" : mb >= 1024 ? page.n(mb / 1024, 1) + " GB" : page.n(mb) + " MB" }
  function rate(kbs) { return Model.fmtRate(Number(kbs) || 0) }
  function dur(min) {
    min = Math.round(min)
    var h = Math.floor(min / 60)
    return h > 0 ? page.app.tr("time.hm", [h, min % 60]) : page.app.tr("time.m", [min])
  }
  function heat(v, warm, hot) { return v >= hot ? app.urgent : v >= warm ? app.warn : app.accent }

  readonly property var pages: {
    var out = [
      { id: "cpu", icon: "\uf2db", label: app.tr("metric.cpu"), value: page.pct(d.cpu_pct) },
      { id: "mem", icon: "\uf0c9", label: app.tr("metric.mem"), value: page.pct(app.memPct) }
    ]
    if (d.gpu_name || d.gpu_mem_total_mb) out.push({ id: "gpu", icon: "\uf108", label: app.tr("metric.gpu"), value: d.gpu_asleep ? app.tr("hw.asleep") : page.pct(d.gpu_pct) })
    out.push({ id: "storage", icon: "\uf0a0", label: app.tr("hw.storage"), value: page.pct(d.disk_pct) })
    out.push({ id: "network", icon: "\uf0ac", label: app.tr("metric.net"), value: page.rate((d.net_rx_kbs || 0) + (d.net_tx_kbs || 0)) })
    if (bat.present) out.push({ id: "battery", icon: "\uf240", label: app.tr("hw.battery"), value: page.pct(bat.percent) })
    out.push({ id: "sensors", icon: "\uf2c9", label: app.tr("hw.sensors"), value: page.deg(d.cpu_temp) })
    return out
  }

  // History beyond the main chart series (pressure, swap, battery, speed).
  function load() { app.ask("detail " + page.secs) }
  onSecsChanged: page.load()
  Component.onCompleted: page.load()
  onCurChanged: if (!page.extra.length) page.load()
  Timer { interval: page.extra.length ? 60000 : 5000; running: true; repeat: true; onTriggered: page.load() }
  readonly property var main: app.historyFor(page.secs)
  readonly property var extra: app.detailRows.secs === page.secs ? app.detailRows.rows : []

  function topBy(key, count) {
    var val = function(a) { return key === "net" ? (a.nr || 0) + (a.nt || 0) : a[key] || 0 }
    return app.apps.slice().sort(function(a, b) { return val(b) - val(a) }).slice(0, count)
      .map(function(a) { return { name: a.name, v: val(a) } }).filter(function(a) { return a.v > 0 })
  }

  component Label: Text {
    textFormat: Text.PlainText
    color: page.app.dim1
    font.family: page.app.contentFontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }
  // Facts in a grid: [[label, value], ...]; empty values are left out.
  component Facts: Flow {
    id: facts
    property var rows: []
    property int across: 4
    width: parent ? parent.width : 0
    spacing: Style.space(8)
    Repeater {
      model: facts.rows.filter(function(r) { return r[1] !== "" && r[1] !== undefined })
      delegate: Column {
        width: (facts.width - facts.spacing * (facts.across - 1)) / facts.across - 0.5
        spacing: Style.space(1)
        Label { width: parent.width; text: modelData[0]; color: page.app.dim2; elide: Text.ElideRight; wrapMode: Text.NoWrap }
        Label { width: parent.width; text: modelData[1]; color: page.app.fg; font.pixelSize: Style.font.body; font.bold: true; elide: Text.ElideRight; wrapMode: Text.NoWrap; font.features: ({ "tnum": 1 }) }
      }
    }
  }
  component TopApps: Panel {
    id: tops
    property string key: "cpu"
    property var format: page.pct
    readonly property var rows: page.topBy(tops.key, 6)
    app: page.app
    title: page.app.tr("hw.top")
    Repeater {
      model: 6
      delegate: Meter {
        readonly property var r: tops.rows[index] || null
        visible: r !== null
        width: parent.width
        app: page.app
        icon: r ? r.name : ""
        label: r ? r.name : ""
        value: r ? tops.format(r.v) : ""
        fraction: r && tops.rows[0].v > 0 ? r.v / tops.rows[0].v : 0
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: page.app.showDetails(parent.r.name) }
      }
    }
    Label { visible: tops.rows.length === 0; text: page.app.tr("hw.quiet") }
  }
  component Chart: Panel {
    id: cp
    property alias series: tc.series
    property alias maxValue: tc.maxValue
    property alias format: tc.format
    property alias chartHeight: tc.implicitHeight
    app: page.app
    width: parent ? parent.width : 0
    TrendChart { id: tc; app: page.app; width: parent.width; secs: page.secs }
  }

  // ---- list of pages
  Column {
    id: nav
    width: Style.space(190)
    spacing: Style.space(4)
    Repeater {
      model: page.pages.length
      delegate: Rectangle {
        required property int index
        readonly property var p: page.pages[index] || ({})
        readonly property bool on: page.cur === p.id
        width: nav.width
        height: Style.space(44)
        radius: Style.cornerRadius
        color: on ? page.app.softColor(page.app.accent, 0.14) : navMa.containsMouse ? page.app.softColor(page.app.fg, 0.05) : "transparent"
        border.width: on ? 1 : 0
        border.color: page.app.softColor(page.app.accent, 0.4)
        Text {
          x: Style.space(14)
          width: Style.space(20)
          anchors.verticalCenter: parent.verticalCenter
          text: parent.p.icon || ""
          color: parent.on ? page.app.accent : page.app.dim1
          font.family: page.app.contentFontFamily
          font.pixelSize: Style.font.body
        }
        Label {
          x: Style.space(42)
          anchors.verticalCenter: parent.verticalCenter
          text: parent.p.label || ""
          color: page.app.fg
          font.pixelSize: Style.font.body
          font.bold: parent.on
        }
        Label {
          anchors.right: parent.right
          anchors.rightMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          text: parent.p.value || ""
          font.features: ({ "tnum": 1 })
        }
        MouseArea { id: navMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: page.app.hwPage = parent.p.id }
      }
    }
  }

  // ---- header: what it is, and the time range
  Item {
    id: head
    anchors.left: nav.right
    anchors.leftMargin: Style.space(18)
    anchors.right: parent.right
    height: Style.space(36)
    Label {
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - ranges.width - Style.space(16)
      elide: Text.ElideRight
      wrapMode: Text.NoWrap
      text: page.cur === "cpu" ? page.d.cpu_name || "" : page.cur === "gpu" ? page.d.gpu_name || ""
          : page.cur === "mem" ? page.size(page.d.mem_total_mb) : page.cur === "battery" ? page.bat.model || ""
          : (page.pages.filter(function(p) { return p.id === page.cur })[0] || { label: "" }).label
      color: page.app.fg
      font.pixelSize: Style.font.subtitle
      font.bold: true
    }
    Row {
      id: ranges
      visible: page.cur !== "sensors"
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)
      Repeater {
        model: [[3600, "1h"], [21600, "6h"], [86400, "1d"], [604800, "7d"], [2592000, "30d"]]
        delegate: Rectangle {
          readonly property bool on: page.secs === modelData[0]
          width: Style.space(42)
          height: Style.space(28)
          radius: height / 2
          color: on ? page.app.softColor(page.app.accent, 0.16) : rMa.containsMouse ? page.app.softColor(page.app.fg, 0.07) : page.app.softColor(page.app.fg, 0.035)
          border.width: 1
          border.color: on ? page.app.softColor(page.app.accent, 0.5) : page.app.softColor(page.app.fg, 0.09)
          Label { anchors.centerIn: parent; text: modelData[1]; color: parent.on ? page.app.fg : page.app.dim1; font.bold: parent.on }
          MouseArea { id: rMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: page.secs = modelData[0] }
        }
      }
    }
  }

  Flickable {
    id: flick
    anchors.left: head.left
    anchors.right: parent.right
    anchors.top: head.bottom
    anchors.topMargin: Style.space(10)
    anchors.bottom: parent.bottom
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    contentWidth: width
    contentHeight: body.item ? body.item.implicitHeight : 0
    Loader {
      id: body
      width: flick.width
      sourceComponent: ({ cpu: cpuPage, mem: memPage, gpu: gpuPage, storage: diskPage, network: netPage,
                          battery: batPage, sensors: sensorPage })[page.cur] || cpuPage
      onLoaded: flick.contentY = 0
    }
  }

  // ---- CPU
  Component {
    id: cpuPage
    Column {
      spacing: Style.space(10)
      Chart {
        series: [{ label: page.app.tr("metric.cpu"), color: page.app.accent, rows: page.main, key: "cpu" }]
        maxValue: 100
        format: page.pct
      }
      Row {
        width: parent.width
        spacing: Style.space(10)
        Panel {
          app: page.app
          width: (parent.width - parent.spacing) * 0.58
          title: page.app.tr("hw.cores")
          note: page.app.tr("hw.cores.note", [page.d.cpu_cores || "?", page.d.cpu_threads || "?"])
          Row {
            id: coreRow
            width: parent.width
            height: Style.space(150)
            spacing: Style.space(4)
            Repeater {
              model: (page.hw.cores || []).length
              delegate: Item {
                required property int index
                readonly property real v: (page.hw.cores[index] || { pct: 0 }).pct
                width: (coreRow.width - coreRow.spacing * (page.hw.cores.length - 1)) / page.hw.cores.length
                height: coreRow.height
                Label { anchors.horizontalCenter: parent.horizontalCenter; visible: parent.width > Style.space(20); text: Math.round(parent.v); font.features: ({ "tnum": 1 }) }
                Rectangle {
                  anchors.fill: parent
                  anchors.topMargin: Style.space(18)
                  anchors.bottomMargin: Style.space(18)
                  radius: Style.space(4)
                  color: page.app.softColor(page.app.fg, 0.06)
                  Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    radius: parent.radius
                    height: parent.height * Math.min(1, parent.parent.v / 100)
                    color: page.heat(parent.parent.v, 75, 92)
                    Behavior on height { NumberAnimation { duration: Style.duration(280); easing.type: Easing.OutCubic } }
                  }
                }
                Label { anchors.horizontalCenter: parent.horizontalCenter; anchors.bottom: parent.bottom; visible: parent.width > Style.space(16); text: parent.index; color: page.app.dim2 }
              }
            }
          }
          Facts {
            rows: [
              [page.app.tr("hw.speed"), page.n(page.d.cpu_hz_mhz / 1000, 2) + " GHz"],
              [page.app.tr("hw.temp"), page.deg(page.d.cpu_temp)],
              [page.app.tr("hw.load"), page.n(page.d.load_1, 1) + " · " + page.n(page.d.load_5, 1) + " · " + page.n(page.d.load_15, 1)],
              [page.app.tr("hw.throttled"), page.d.throttle_ms === undefined ? "" : page.n(page.d.throttle_ms / 1000) + " s"]
            ]
          }
          Label { width: parent.width; visible: page.d.throttle_ms !== undefined; text: page.app.tr("hw.throttled.note"); color: page.app.dim2 }
        }
        TopApps { width: (parent.width - parent.spacing) * 0.42; key: "cpu"; format: function(v) { return page.n(v, 1) + "%" } }
      }
      Chart {
        title: page.app.tr("hw.temp")
        chartHeight: Style.space(120)
        series: [{ label: page.app.tr("metric.cpu"), color: page.app.warn, rows: page.main, key: "ctemp" }]
        maxValue: 105
        format: page.deg
      }
    }
  }

  // ---- Memory
  Component {
    id: memPage
    Column {
      spacing: Style.space(10)
      Panel {
        app: page.app
        width: parent.width
        title: page.app.tr("hw.mem.now")
        Rectangle {
          id: bar
          readonly property real total: page.d.mem_total_mb || 1
          width: parent.width
          height: Style.space(22)
          radius: Style.space(6)
          color: page.app.softColor(page.app.fg, 0.06)
          clip: true
          Row {
            anchors.fill: parent
            Rectangle { height: parent.height; width: bar.width * page.d.mem_used_mb / bar.total; color: page.heat(page.app.memPct, 80, 92); radius: bar.radius }
            Rectangle { height: parent.height; width: bar.width * Math.max(0, bar.total - page.d.mem_used_mb - page.d.mem_free_mb) / bar.total; color: page.app.softColor(page.app.accent, 0.3) }
          }
        }
        Facts {
          rows: [
            [page.app.tr("hw.mem.used"), page.size(page.d.mem_used_mb)],
            [page.app.tr("hw.mem.cache"), page.size(page.d.mem_cached_mb)],
            [page.app.tr("hw.mem.free"), page.size(page.d.mem_free_mb)],
            [page.app.tr("hw.mem.avail"), page.size(page.d.mem_avail_mb)],
            [page.app.tr("hw.swap"), page.d.swap_total_mb > 0 ? page.size(page.d.swap_used_mb) + " / " + page.size(page.d.swap_total_mb) : page.app.tr("hw.none")],
            [page.app.tr("hw.zram"), page.d.zram_used_mb > 0 ? page.size(page.d.zram_used_mb) : ""],
            [page.app.tr("hw.mem.shared"), page.size(page.d.mem_shared_mb)],
            [page.app.tr("hw.pressure"), page.n(page.d.psi_mem, 1) + "%"]
          ]
        }
        Label { width: parent.width; text: page.app.tr("hw.mem.note"); color: page.app.dim2 }
      }
      Row {
        width: parent.width
        spacing: Style.space(10)
        Column {
          width: (parent.width - parent.spacing) * 0.58
          spacing: Style.space(10)
          Chart {
            series: [{ label: page.app.tr("metric.mem"), color: page.app.accent, rows: page.main, key: "mem_pct" }]
            maxValue: 100
            format: page.pct
          }
          Chart {
            title: page.app.tr("hw.pressure")
            chartHeight: Style.space(110)
            series: [{ label: page.app.tr("hw.pressure.wait"), color: page.app.warn, rows: page.extra, key: "psi_mem" }]
            format: function(v) { return page.n(v, 1) + "%" }
          }
        }
        TopApps { width: (parent.width - parent.spacing) * 0.42; key: "rss_mb"; format: page.size }
      }
    }
  }

  // ---- GPU
  Component {
    id: gpuPage
    Column {
      spacing: Style.space(10)
      Chart {
        series: [{ label: page.app.tr("metric.gpu"), color: page.app.accent, rows: page.main, key: "gpu" }]
        maxValue: 100
        format: page.pct
      }
      Row {
        width: parent.width
        spacing: Style.space(10)
        Panel {
          app: page.app
          width: (parent.width - parent.spacing) * 0.58
          title: page.app.tr("hw.now")
          Meter {
            visible: page.d.gpu_mem_total_mb > 0
            width: parent.width
            app: page.app
            label: page.app.tr("hw.vram")
            value: page.size(page.d.gpu_mem_mb) + " / " + page.size(page.d.gpu_mem_total_mb)
            fraction: page.d.gpu_mem_mb / (page.d.gpu_mem_total_mb || 1)
          }
          Facts {
            across: 3
            rows: [
              [page.app.tr("hw.temp"), page.deg(page.d.gpu_temp)],
              [page.app.tr("hw.power"), page.d.gpu_power_w > 0 ? page.n(page.d.gpu_power_w, 1) + " W" + (page.d.gpu_power_max_w > 0 ? " / " + page.n(page.d.gpu_power_max_w) + " W" : "") : ""],
              [page.app.tr("hw.speed"), page.d.gpu_clock_mhz > 0 ? page.n(page.d.gpu_clock_mhz) + " MHz" : ""],
              [page.app.tr("hw.fan"), page.d.gpu_fan_pct > 0 ? page.pct(page.d.gpu_fan_pct) : ""],
              [page.app.tr("hw.video"), page.d.gpu_enc_pct !== undefined ? page.pct(page.d.gpu_enc_pct) + " / " + page.pct(page.d.gpu_dec_pct) : ""],
              [page.app.tr("hw.driver"), page.d.gpu_driver || ""]
            ]
          }
          Label { visible: page.d.gpu_asleep === true; width: parent.width; text: page.app.tr("hw.gpu.asleep") }
        }
        TopApps { width: (parent.width - parent.spacing) * 0.42; key: "gpu"; format: page.pct }
      }
      Chart {
        title: page.app.tr("hw.temp")
        chartHeight: Style.space(120)
        series: [{ label: page.app.tr("metric.gpu"), color: page.app.warn, rows: page.main, key: "gtemp" }]
        maxValue: 105
        format: page.deg
      }
    }
  }

  // ---- Storage
  Component {
    id: diskPage
    Column {
      spacing: Style.space(10)
      Chart {
        series: [{ label: page.app.tr("hw.read"), color: page.app.accent, rows: page.extra, key: "disk_r" },
                 { label: page.app.tr("hw.written"), color: page.app.warn, rows: page.extra, key: "disk_w" }]
        format: page.rate
      }
      Row {
        width: parent.width
        spacing: Style.space(10)
        Column {
          width: (parent.width - parent.spacing) * 0.58
          spacing: Style.space(10)
          Panel {
            app: page.app
            width: parent.width
            title: page.app.tr("hw.space")
            Repeater {
              model: (page.d.disks || []).length
              delegate: Column {
                required property int index
                readonly property var k: page.d.disks[index] || ({})
                width: parent.width
                Meter {
                  width: parent.width
                  app: page.app
                  label: (parent.k.mount || "") + "   " + (parent.k.fs || "")
                  value: page.app.tr("hw.space.free", [page.size(parent.k.free_gb * 1024), page.size(parent.k.size_gb * 1024)])
                  fraction: (parent.k.pct || 0) / 100
                  tint: page.heat(parent.k.pct, 85, 95)
                }
                Label { text: page.app.tr("hw.disk.now", [page.rate(parent.k.read_kbs), page.rate(parent.k.write_kbs), page.pct(parent.k.busy_pct)]); color: page.app.dim2; font.features: ({ "tnum": 1 }) }
              }
            }
          }
          Panel {
            app: page.app
            width: parent.width
            title: page.app.tr("hw.health")
            Repeater {
              model: page.hw.drives || []
              delegate: Column {
                width: parent.width
                spacing: Style.space(4)
                Row {
                  spacing: Style.space(8)
                  Label { text: modelData.failing ? "\uf071" : modelData.known ? "\uf058" : "\uf059"; color: modelData.failing ? page.app.urgent : modelData.bad_sectors > 0 ? page.app.warn : modelData.known ? page.app.ok : page.app.dim2 }
                  Label { text: modelData.model; color: page.app.fg; font.bold: true }
                  Label { text: modelData.kind + "  ·  " + page.size(modelData.size_gb * 953.67) }
                }
                Facts {
                  visible: modelData.known
                  rows: [
                    [page.app.tr("hw.condition"), page.app.tr(modelData.failing ? "hw.failing" : modelData.bad_sectors > 0 ? "hw.watch" : "hw.good")],
                    [page.app.tr("hw.temp"), page.deg(modelData.temp)],
                    [page.app.tr("hw.hours"), page.n(modelData.hours) + " h"],
                    modelData.wear_pct >= 0 ? [page.app.tr("hw.wear"), page.pct(modelData.wear_pct)] : [page.app.tr("hw.badsectors"), page.n(modelData.bad_sectors)]
                  ]
                }
                Label { visible: !modelData.known; text: page.app.tr("hw.nosmart") }
              }
            }
            Label { visible: !(page.hw.drives || []).length; width: parent.width; text: page.app.tr("hw.nodrives") }
          }
        }
        TopApps { width: (parent.width - parent.spacing) * 0.42; key: "io_kbs"; format: page.rate }
      }
    }
  }

  // ---- Network
  Component {
    id: netPage
    Column {
      spacing: Style.space(10)
      Chart {
        series: [{ label: page.app.tr("hw.down"), color: page.app.accent, rows: page.main, key: "rx" },
                 { label: page.app.tr("hw.up"), color: page.app.warn, rows: page.main, key: "tx" }]
        format: page.rate
      }
      Row {
        width: parent.width
        spacing: Style.space(10)
        Panel {
          app: page.app
          width: (parent.width - parent.spacing) * 0.58
          title: page.app.tr("hw.interfaces")
          Repeater {
            model: (page.d.nets || []).length
            delegate: Column {
              required property int index
              readonly property var k: page.d.nets[index] || ({})
              width: parent.width
              spacing: Style.space(4)
              Row {
                spacing: Style.space(8)
                Rectangle { anchors.verticalCenter: parent.verticalCenter; width: Style.space(8); height: width; radius: width / 2; color: parent.parent.k.up ? page.app.ok : page.app.dim2 }
                Label { text: parent.parent.k.iface || ""; color: page.app.fg; font.bold: true }
                Label { visible: !parent.parent.k.up; text: page.app.tr("hw.off") }
              }
              Facts {
                visible: parent.k.up === true
                rows: [
                  [page.app.tr("hw.down"), page.rate(parent.k.rx_kbs)], [page.app.tr("hw.up"), page.rate(parent.k.tx_kbs)],
                  [page.app.tr("hw.down.boot"), page.size(parent.k.rx_total / 1048576)],
                  [page.app.tr("hw.up.boot"), page.size(parent.k.tx_total / 1048576)]
                ]
              }
            }
          }
        }
        Column {
          width: (parent.width - parent.spacing) * 0.42
          spacing: Style.space(8)
          TopApps { width: parent.width; key: "net"; format: page.rate }
          Label { width: parent.width; text: page.app.tr("hw.net.note"); color: page.app.dim2 }
        }
      }
    }
  }

  // ---- Battery
  Component {
    id: batPage
    Column {
      id: batCol
      spacing: Style.space(10)
      Component.onCompleted: page.app.ask("report")
      readonly property var used: (page.app.report && page.app.report.battery) || []
      Panel {
        app: page.app
        width: parent.width
        title: page.app.tr("hw.now")
        Meter {
          width: parent.width
          app: page.app
          readonly property string state: page.bat.status || ""
          label: state === "Discharging" ? page.app.tr("hw.bat.discharging") : state === "Charging" ? page.app.tr("hw.bat.charging")
               : state === "Full" ? page.app.tr("hw.bat.full") : page.app.tr("hw.bat.plugged")
          value: page.pct(page.bat.percent)
          fraction: (page.bat.percent || 0) / 100
          tint: page.bat.percent <= 15 ? page.app.urgent : page.app.ok
        }
        Facts {
          rows: [
            [page.app.tr("hw.bat.left"), page.bat.minutes_left > 0 ? page.dur(page.bat.minutes_left) : "–"],
            [page.app.tr("hw.power"), page.bat.power_w > 0 ? page.n(page.bat.power_w, 1) + " W" : "–"],
            [page.app.tr("hw.bat.health"), page.bat.health_pct > 0 ? page.pct(page.bat.health_pct) : ""],
            [page.app.tr("hw.bat.cycles"), page.bat.cycles > 0 ? page.n(page.bat.cycles) : ""],
            [page.app.tr("hw.bat.capacity"), page.bat.full_wh > 0 ? page.n(page.bat.full_wh, 1) + " / " + page.n(page.bat.design_wh, 1) + " Wh" : ""]
          ]
        }
      }
      Chart {
        series: [{ label: page.app.tr("hw.battery"), color: page.app.ok, rows: page.extra, key: "bat" }]
        maxValue: 100
        format: page.pct
      }
      Chart {
        title: page.app.tr("hw.power")
        chartHeight: Style.space(110)
        series: [{ label: page.app.tr("hw.power"), color: page.app.warn, rows: page.extra, key: "batw" }]
        format: function(v) { return page.n(v, 1) + " W" }
      }
      Panel {
        app: page.app
        width: parent.width
        title: page.app.tr("hw.bat.apps")
        Repeater {
          model: batCol.used
          delegate: Meter {
            width: parent.width
            app: page.app
            icon: modelData.app
            label: modelData.app
            value: page.n(modelData.v, 2) + " Wh  ·  " + page.pct(modelData.share)
            fraction: modelData.share / 100
          }
        }
        Label { width: parent.width; text: page.app.tr(batCol.used.length ? "hw.bat.apps.note" : "hw.bat.apps.empty"); color: page.app.dim2 }
      }
    }
  }

  // ---- Sensors
  Component {
    id: sensorPage
    Column {
      spacing: Style.space(10)
      Panel {
        app: page.app
        width: parent.width
        title: page.app.tr("hw.temps")
        Flow {
          id: sensorFlow
          width: parent.width
          spacing: Style.space(18)
          Repeater {
            model: (page.hw.sensors || []).length
            delegate: Meter {
              required property int index
              readonly property var k: page.hw.sensors[index] || ({})
              readonly property real limit: k.max > 0 ? k.max : 100
              width: (sensorFlow.width - sensorFlow.spacing) / 2 - 1
              app: page.app
              label: (k.chip || "") + (k.label ? "  ·  " + k.label : "")
              value: page.deg(k.temp)
              fraction: (k.temp || 0) / limit
              tint: page.heat(k.temp, limit * 0.8, limit * 0.93)
            }
          }
        }
      }
      Panel {
        app: page.app
        width: parent.width
        title: page.app.tr("hw.fans")
        Repeater {
          model: (page.hw.fans || []).length
          delegate: Meter {
            required property int index
            readonly property var k: page.hw.fans[index] || ({})
            width: parent.width
            app: page.app
            label: (k.chip || "") + (k.label ? "  ·  " + k.label : "")
            value: page.n(k.rpm) + " rpm"
            fraction: (k.rpm || 0) / (k.max > 0 ? k.max : 6000)
          }
        }
        Label { visible: !(page.hw.fans || []).length; width: parent.width; text: page.app.tr("hw.nofans") }
      }
    }
  }
}
