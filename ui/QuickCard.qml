import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The card that drops out of the bar: how things are, the main numbers and
// who is busy. One click away from the full window.
PopupCard {
  id: card
  property var widget                 // BarWidget root
  readonly property var d: widget.lastData || ({})
  readonly property var bat: d.battery || ({})
  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: mix(fg, Commons.Color.popups.background, light ? 0.18 : 0.32)
  readonly property bool light: Commons.Color.popups.background.hslLightness > 0.55
  readonly property color ok: light ? "#1A7F37" : widget.tintedOk()
  readonly property color warn: light ? "#9A6700" : "#D29922"
  function mix(a, b, t) { return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1) }
  function soft(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }
  function level(l) { return l === "critical" ? Commons.Color.urgent : l === "warn" ? card.warn : l === "info" ? Commons.Color.accent : card.ok }
  function n(v, dec) { return Commons.I18n.formatNumber(Number(v) || 0, dec || 0) }
  // The latest readings, collected all along so the lines are there on opening.
  property var trail: []
  onDChanged: if (d.ts) card.trail = card.trail.concat([{ cpu: d.cpu_pct, mem: card.memPct, gpu: d.gpu_pct || 0 }]).slice(-60)
  readonly property real memPct: d.mem_total_mb > 0 ? d.mem_used_mb * 100 / d.mem_total_mb : 0

  contentWidth: card.fittedContentWidth(Style.space(360))
  contentHeight: card.fittedContentHeight(col.implicitHeight)

  component T: Text {
    textFormat: Text.PlainText
    color: card.fg
    font.family: card.widget.barFontFamily
    font.pixelSize: Style.font.caption
    elide: Text.ElideRight
  }
  component Gauge: Item {
    id: gauge
    property string label: ""
    property real value: 0
    property string side: ""
    property string key: ""
    property color tint: value >= 90 ? Commons.Color.urgent : Commons.Color.accent
    property string page: "cpu"
    width: parent.width
    height: Style.space(40)
    Rectangle { anchors.fill: parent; anchors.leftMargin: -Style.space(6); anchors.rightMargin: -Style.space(6); radius: Style.cornerRadius; color: gMa.containsMouse ? card.soft(card.fg, 0.06) : "transparent" }
    T { y: Style.space(4); width: Style.space(84); text: gauge.label; color: card.dim }
    T { x: Style.space(90); y: Style.space(1); text: card.n(gauge.value) + "%"; font.pixelSize: Style.font.subtitle; font.bold: true; font.features: ({ "tnum": 1 }) }
    T { x: Style.space(140); y: Style.space(4); width: (spark.visible ? spark.x - Style.space(8) : parent.width) - x; text: gauge.side; color: card.dim; font.features: ({ "tnum": 1 }) }
    Canvas {
      id: spark
      visible: gauge.key !== ""
      anchors.right: parent.right
      width: Style.space(84)
      height: Style.space(22)
      property var pts: card.trail
      onPtsChanged: requestPaint()
      onPaint: {
        var c = getContext("2d")
        c.reset()
        if (pts.length < 2) return
        c.beginPath()
        for (var i = 0; i < pts.length; i++) {
          var x = width - (pts.length - 1 - i) * width / 59, y = height - 1 - Math.min(100, pts[i][gauge.key]) / 100 * (height - 3)
          i ? c.lineTo(x, y) : c.moveTo(x, y)
        }
        c.strokeStyle = gauge.tint
        c.lineWidth = 1.5
        c.lineJoin = "round"
        c.stroke()
      }
    }
    Rectangle {
      y: Style.space(27)
      width: parent.width
      height: Style.space(4)
      radius: height / 2
      color: card.soft(card.fg, 0.09)
      Rectangle {
        height: parent.height
        radius: height / 2
        width: gauge.value > 0 ? Math.max(height, parent.width * Math.min(1, gauge.value / 100)) : 0
        color: gauge.tint
        Behavior on width { NumberAnimation { duration: Style.duration(280); easing.type: Easing.OutCubic } }
      }
    }
    MouseArea { id: gMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.widget.openPage(gauge.page) }
  }

  Column {
    id: col
    width: parent ? parent.width : 0
    spacing: Style.space(6)

    // How things are
    Rectangle {
      id: health
      readonly property var first: (card.d.insights || [])[0] || null
      width: parent.width
      height: healthCol.implicitHeight + Style.space(18)
      radius: Style.cornerRadius
      color: card.soft(card.level(first ? first.level : "ok"), healthMa.containsMouse ? 0.2 : 0.12)
      T {
        id: healthIcon
        x: Style.space(12)
        anchors.verticalCenter: parent.verticalCenter
        text: !health.first || health.first.level === "ok" ? "\uf058" : health.first.level === "info" ? "\uf05a" : "\uf071"
        color: card.level(health.first ? health.first.level : "ok")
        font.pixelSize: Style.font.subtitle
      }
      Column {
        id: healthCol
        x: Style.space(38)
        width: parent.width - x - Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: 1
        T { width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; text: health.first ? card.widget.insightTitle(health.first) : card.widget.tr("card.waiting"); font.pixelSize: Style.font.body; font.bold: true }
        T { width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; visible: text !== ""; text: health.first ? card.widget.insightDetail(health.first) : ""; color: card.dim }
      }
      MouseArea { id: healthMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.widget.openTab(5) }
    }
    // Who is watching or listening
    Repeater {
      model: card.widget.privacyDevices
      delegate: T { width: col.width; text: "\uf071  " + card.widget.tr("card.privacy", [modelData.name, card.widget.tr("device." + modelData.device)]); color: Commons.Color.urgent; font.bold: true }
    }

    Gauge { label: card.widget.tr("metric.cpu"); value: card.d.cpu_pct || 0; key: "cpu"; page: "cpu"; side: Model.fmtTemp(card.d.cpu_temp) }
    Gauge { label: card.widget.tr("metric.mem"); value: card.memPct; key: "mem"; page: "mem"; side: Model.fmtMem(card.d.mem_used_mb) }
    Gauge { visible: !!card.d.gpu_name; label: card.widget.tr("metric.gpu"); value: card.d.gpu_pct || 0; key: "gpu"; page: "gpu"; side: card.d.gpu_asleep ? card.widget.tr("hw.asleep") : Model.fmtTemp(card.d.gpu_temp) }
    Gauge { label: card.widget.tr("hw.storage"); value: card.d.disk_pct || 0; page: "storage"; side: "\u2193 " + Model.fmtRate(card.d.disk_r) + "  \u2191 " + Model.fmtRate(card.d.disk_w) }
    Gauge {
      visible: card.bat.present > 0
      label: card.widget.tr("hw.battery")
      value: card.bat.percent || 0
      tint: value <= 15 ? Commons.Color.urgent : card.ok
      page: "battery"
      side: (card.bat.power_w > 0 ? card.n(card.bat.power_w, 1) + " W" : "")
          + (card.bat.minutes_left > 0 ? "  " + card.widget.tr("time.hm", [Math.floor(card.bat.minutes_left / 60), card.bat.minutes_left % 60]) : "")
    }
    Item {
      width: parent.width
      height: Style.space(22)
      T { anchors.verticalCenter: parent.verticalCenter; text: card.widget.tr("metric.net"); color: card.dim }
      T {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: "\u2193 " + Model.fmtRate(card.d.net_rx_kbs) + "   \u2191 " + Model.fmtRate(card.d.net_tx_kbs)
        font.features: ({ "tnum": 1 })
      }
    }

    Rectangle { width: parent.width; height: 1; color: card.soft(card.fg, 0.1) }
    T { text: card.widget.tr("card.busy").toUpperCase(); color: card.dim; font.bold: true; font.letterSpacing: 1; topPadding: Style.space(2) }
    Repeater {
      model: 4
      delegate: Item {
        readonly property var a: (card.d.top || [])[index] || null
        visible: a !== null
        width: col.width
        height: Style.space(24)
        T { anchors.verticalCenter: parent.verticalCenter; width: parent.width - Style.space(130); text: parent.a ? parent.a.name : "" }
        T { anchors.right: parent.right; anchors.rightMargin: Style.space(58); anchors.verticalCenter: parent.verticalCenter; text: parent.a && parent.a.rss_mb ? Model.fmtMem(parent.a.rss_mb) : ""; color: card.dim; font.features: ({ "tnum": 1 }) }
        T { anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; text: parent.a ? card.n(parent.a.cpu, 1) + "%" : ""; font.bold: true; font.features: ({ "tnum": 1 }) }
      }
    }

    Rectangle {
      width: parent.width
      height: Style.space(36)
      radius: Style.cornerRadius
      color: openMa.containsMouse ? card.soft(Commons.Color.accent, 0.28) : card.soft(Commons.Color.accent, 0.16)
      border.width: 1
      border.color: card.soft(Commons.Color.accent, 0.5)
      T { anchors.centerIn: parent; text: card.widget.tr("card.open"); font.pixelSize: Style.font.body; font.bold: true }
      MouseArea { id: openMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.widget.openTab(0) }
    }
  }
}
