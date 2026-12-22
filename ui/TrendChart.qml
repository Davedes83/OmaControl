import QtQuick
import qs.Commons
import qs.Commons as Commons

// Small time chart for the Hardware pages: one or two lines, a readout under
// the pointer, and gaps where the computer was off or asleep.
Item {
  id: chart
  property var app
  // [{ label, color, rows: [{ts, ...}], key }]
  property var series: []
  property real maxValue: -1       // -1 fits the data
  property var format: function(v) { return String(Math.round(v)) }
  property int secs: 3600
  property real hoverX: -1
  implicitHeight: Style.space(150)
  height: implicitHeight

  readonly property real endTs: {
    var e = 0
    for (var i = 0; i < series.length; i++) {
      var r = series[i].rows
      if (r && r.length) e = Math.max(e, r[r.length - 1].ts)
    }
    return e
  }
  readonly property real startTs: {
    var first = chart.endTs
    for (var i = 0; i < series.length; i++) {
      var r = series[i].rows || []
      if (r.length) first = Math.min(first, Math.max(r[0].ts, chart.endTs - chart.secs))
    }
    return first
  }
  readonly property real peak: {
    if (chart.maxValue > 0) return chart.maxValue
    var m = 0
    for (var i = 0; i < series.length; i++) {
      var r = series[i].rows || []
      for (var j = 0; j < r.length; j++) {
        var v = Number(r[j][series[i].key]) || 0
        if (r[j].ts >= chart.startTs && v > m) m = v
      }
    }
    return m > 0 ? m * 1.15 : 1
  }
  function nearest(rows, ts) {
    var best = null, bd = 1e18
    for (var i = 0; i < rows.length; i++) {
      var d = Math.abs(rows[i].ts - ts)
      if (d < bd) { bd = d; best = rows[i] }
    }
    return best
  }
  onSeriesChanged: canvas.requestPaint()
  onPeakChanged: canvas.requestPaint()
  onHoverXChanged: canvas.requestPaint()

  Canvas {
    id: canvas
    anchors.fill: parent
    anchors.topMargin: Style.space(20)
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var a = chart.app, w = width, h = height - Style.space(16)
      var span = Math.max(1, chart.endTs - chart.startTs)
      ctx.font = Math.round(Style.font.caption * 0.9) + "px \"" + a.contentFontFamily + "\""
      for (var g = 0; g <= 2; g++) {
        var y = Math.round(h - h * g / 2) + 0.5
        ctx.strokeStyle = a.softColor(a.fg, g === 0 ? 0.16 : 0.07)
        ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke()
        if (g > 0 && chart.endTs) {
          ctx.fillStyle = a.dim2
          ctx.textAlign = "right"
          ctx.fillText(chart.format(chart.peak * g / 2), w - 2, y + Style.space(11))
        }
      }
      if (!chart.endTs) return
      ctx.fillStyle = a.dim2
      for (var t = 0; t <= 4; t++) {
        ctx.textAlign = t === 0 ? "left" : t === 4 ? "right" : "center"
        ctx.fillText(chart.stamp(chart.startTs + span * t / 4, span), w * t / 4, h + Style.space(13))
      }
      for (var s = chart.series.length - 1; s >= 0; s--) {
        var se = chart.series[s], rows = se.rows || [], run = []
        // A gap much longer than the usual step means there is no data.
        var steps = []
        for (var q = 1; q < rows.length; q++) steps.push(rows[q].ts - rows[q - 1].ts)
        steps.sort(function(x, y) { return x - y })
        var gap = steps.length ? Math.max(180, steps[Math.floor(steps.length / 2)] * 3) : 1e9
        function flush() {
          if (run.length > 1) {
            ctx.beginPath()
            ctx.moveTo(run[0][0], h)
            for (var i = 0; i < run.length; i++) ctx.lineTo(run[i][0], run[i][1])
            ctx.lineTo(run[run.length - 1][0], h)
            ctx.closePath()
            var gr = ctx.createLinearGradient(0, 0, 0, h)
            gr.addColorStop(0, a.softColor(se.color, s === 0 ? 0.26 : 0.10))
            gr.addColorStop(1, a.softColor(se.color, 0))
            ctx.fillStyle = gr
            ctx.fill()
            ctx.beginPath()
            for (var k = 0; k < run.length; k++) k ? ctx.lineTo(run[k][0], run[k][1]) : ctx.moveTo(run[k][0], run[k][1])
            ctx.strokeStyle = se.color
            ctx.lineWidth = 1.5
            ctx.lineJoin = "round"
            ctx.stroke()
          }
          run = []
        }
        var prev = 0
        for (var j = 0; j < rows.length; j++) {
          if (rows[j].ts < chart.startTs) continue
          var raw = rows[j][se.key]
          if (raw === undefined || raw === null || (prev && rows[j].ts - prev > gap)) flush()
          if (raw === undefined || raw === null) continue
          prev = rows[j].ts
          run.push([(rows[j].ts - chart.startTs) / span * w, h - Math.min(1, Math.max(0, raw / chart.peak)) * (h - 2)])
        }
        flush()
      }
      if (chart.hoverX >= 0) {
        ctx.strokeStyle = a.softColor(a.fg, 0.35)
        ctx.lineWidth = 1
        ctx.beginPath(); ctx.moveTo(Math.round(chart.hoverX) + 0.5, 0); ctx.lineTo(Math.round(chart.hoverX) + 0.5, h); ctx.stroke()
      }
    }
  }
  function stamp(ts, span) {
    var loc = Qt.locale(Commons.I18n.formatLocale)
    return new Date(ts * 1000).toLocaleString(loc, span > 172800 ? "d MMM" : span > 72000 ? "ddd HH:mm" : "HH:mm")
  }

  // Legend; shows the values under the pointer while hovering.
  Row {
    spacing: Style.space(14)
    readonly property real ts: chart.hoverX >= 0
      ? chart.startTs + (chart.endTs - chart.startTs) * chart.hoverX / Math.max(1, chart.width) : -1
    id: legend
    Repeater {
      model: chart.series.length
      delegate: Row {
        required property int index
        readonly property var se: chart.series[index] || ({ rows: [], label: "", key: "", color: "transparent" })
        readonly property var at: legend.ts >= 0 ? chart.nearest(se.rows || [], legend.ts)
                                                 : (se.rows || [])[(se.rows || []).length - 1]
        spacing: Style.space(5)
        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(8); height: width; radius: width / 2
          color: parent.se.color
        }
        Text {
          textFormat: Text.PlainText
          text: parent.se.label + "  " + (parent.at && parent.at[parent.se.key] !== undefined ? chart.format(Number(parent.at[parent.se.key])) : "–")
          color: chart.app.dim1
          font.family: chart.app.contentFontFamily
          font.pixelSize: Style.font.caption
          font.features: { "tnum": 1 }
        }
      }
    }
    Text {
      visible: legend.ts >= 0
      text: visible ? new Date(legend.ts * 1000).toLocaleString(Qt.locale(Commons.I18n.formatLocale), "ddd d MMM HH:mm") : ""
      color: chart.app.fg
      font.family: chart.app.contentFontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }
  }
  MouseArea {
    anchors.fill: canvas
    hoverEnabled: true
    acceptedButtons: Qt.NoButton
    onPositionChanged: function(m) { chart.hoverX = m.x }
    onExited: chart.hoverX = -1
  }
  Text {
    anchors.centerIn: parent
    visible: chart.endTs === 0
    text: chart.app.tr("chart.empty")
    color: chart.app.dim2
    font.family: chart.app.contentFontFamily
    font.pixelSize: Style.font.caption
  }
}
