import QtQuick
import qs.Commons
import qs.Commons as Commons

// "Why is my PC slow?": what stands out now, how that compares with normal,
// and what the last seven days looked like.
Item {
  id: page
  property var app
  readonly property var r: app.report
  readonly property var base: app.sample.baseline || null
  readonly property var recent: {
    var h = app.hist.history_1h || [], n = 0, c = 0, m = 0, t = 0
    for (var i = Math.max(0, h.length - 60); i < h.length; i++) { n++; c += h[i].cpu || 0; m += h[i].mem_pct || 0; t += h[i].ctemp || 0 }
    return n ? { cpu: c / n, mem: m / n, ctemp: t / n } : null
  }
  function n(v, dec) { return Commons.I18n.formatNumber(Number(v) || 0, dec || 0) }
  function when(ts, f) { return new Date(ts * 1000).toLocaleString(Qt.locale(Commons.I18n.formatLocale), f) }
  Timer { interval: 60000; running: true; repeat: true; onTriggered: page.app.ask("report") }

  component Label: Text {
    textFormat: Text.PlainText
    color: page.app.dim1
    font.family: page.app.contentFontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }
  component Ranking: Panel {
    id: rank
    property var rows: []
    property var format: function(row) { return page.n(row.share) + "%" }
    property string empty: page.app.tr("week.collecting")
    // Leaves out what is too small to matter. Memory has sizes, not shares.
    readonly property var shown: rows.filter(function(x) { return x.v > 0 && (x.share >= 0.5 || !x.share) })
    readonly property real best: rows.length ? Math.max(0.0001, rows[0].v) : 1
    app: page.app
    spacing: Style.space(4)
    Repeater {
      model: rank.shown.slice(0, 5)
      delegate: Meter {
        width: parent.width
        app: page.app
        icon: modelData.app
        label: modelData.app
        value: rank.format(modelData)
        fraction: modelData.v / rank.best
      }
    }
    Label { visible: !rank.shown.length; width: parent.width; text: rank.empty; color: page.app.dim2 }
  }

  // The page fits the window. Cards that need more than their share scroll.
  readonly property real gap: Style.space(10)
  readonly property real rowMin: Style.space(120)
  readonly property real freeH: Math.max(rowMin * 3, height - weekTitle.height - tiles.height - gap * 4)
  readonly property var rowH: share([Math.max(nowCard.implicitHeight, normalCard.implicitHeight),
                                     Math.max(rankCpu.implicitHeight, rankMem.implicitHeight, rankLast.implicitHeight),
                                     Style.space(168)], freeH)
  // Small rows get what they need, the others split the rest. Spare room is
  // spread evenly so the page always ends at the bottom.
  function share(want, total) {
    var out = [0, 0, 0], left = total
    var order = [0, 1, 2].sort(function(a, b) { return want[a] - want[b] })
    for (var i = 0; i < 3; i++) {
      out[order[i]] = Math.min(want[order[i]], left / (3 - i))
      left -= out[order[i]]
    }
    return out.map(function(h) { return Math.floor(h + left / 3) })
  }

  Flickable {
    id: flick
    anchors.fill: parent
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    contentWidth: width
    contentHeight: Math.max(height, col.implicitHeight)
    interactive: contentHeight > height + 1   // only on a very small screen
    Column {
      id: col
      width: flick.width
      spacing: Style.space(10)

      Row {
        width: parent.width
        spacing: Style.space(10)

        // ---- right now
        Panel {
          id: nowCard
          app: page.app
          width: (parent.width - parent.spacing) * 0.6
          height: page.rowH[0]
          title: page.app.tr("insights.now")
          Repeater {
            model: (page.app.live.insights || []).length
            delegate: Rectangle {
              required property int index
              readonly property var i: page.app.live.insights[index] || ({})
              readonly property color tint: page.app.levelColor(i.level)
              width: parent.width
              height: texts.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: page.app.softColor(tint, iMa.containsMouse && iMa.enabled ? 0.16 : 0.09)
              border.width: 1
              border.color: page.app.softColor(tint, 0.28)
              Text {
                x: Style.space(14)
                anchors.verticalCenter: parent.verticalCenter
                text: page.app.levelIcon(parent.i.level)
                color: parent.tint
                font.family: page.app.contentFontFamily
                font.pixelSize: Style.font.title
              }
              Column {
                id: texts
                x: Style.space(48)
                width: parent.width - x - Style.space(34)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)
                Label { width: parent.width; text: page.app.insightTitle(parent.parent.i); color: page.app.fg; font.pixelSize: Style.font.body; font.bold: true }
                Label { width: parent.width; visible: text !== ""; text: page.app.insightDetail(parent.parent.i) }
              }
              Text {
                visible: iMa.enabled
                anchors.right: parent.right
                anchors.rightMargin: Style.space(14)
                anchors.verticalCenter: parent.verticalCenter
                text: "\uf054"
                color: iMa.containsMouse ? page.app.fg : page.app.dim2
                font.family: page.app.contentFontFamily
                font.pixelSize: Style.font.caption
              }
              MouseArea {
                id: iMa
                enabled: !!parent.i.metric
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: page.app.openInsight(parent.i)
              }
            }
          }
        }

        // ---- compared with normal
        Panel {
          id: normalCard
          app: page.app
          width: (parent.width - parent.spacing) * 0.4
          height: page.rowH[0]
          spacing: Style.space(4)
          title: page.app.tr("insights.normal")
          Repeater {
            model: page.base && page.recent ? [
              { k: "cpu", l: page.app.tr("metric.cpu"), u: "%", max: 100 },
              { k: "mem", l: page.app.tr("metric.mem"), u: "%", max: 100 },
              { k: "ctemp", l: page.app.tr("hw.temp"), u: "°C", max: 105 }
            ].filter(function(x) { return page.base[x.k] > 0 }) : []
            delegate: Item {
              readonly property real v: page.recent ? page.recent[modelData.k] : 0
              readonly property real usual: page.base ? page.base[modelData.k] : 0
              readonly property real diff: Math.round(v) - Math.round(usual)
              width: parent.width
              height: Style.space(46)
              Label { text: modelData.l; color: page.app.fg }
              Label {
                anchors.right: parent.right
                text: Math.abs(parent.diff) < 3 ? page.app.tr("normal.same") : page.app.tr(parent.diff > 0 ? "normal.above" : "normal.below", [page.n(Math.abs(parent.diff)) + modelData.u])
                color: parent.diff >= 12 ? page.app.warn : page.app.dim1
                font.bold: true
              }
              Rectangle {
                id: track
                y: Style.space(20)
                width: parent.width
                height: Style.space(6)
                radius: height / 2
                color: page.app.softColor(page.app.fg, 0.08)
                Rectangle { height: parent.height; radius: height / 2; width: parent.width * Math.min(1, track.parent.v / modelData.max); color: track.parent.diff >= 12 ? page.app.warn : page.app.accent }
                // Where it usually is.
                Rectangle { x: parent.width * Math.min(1, track.parent.usual / modelData.max) - 1; y: -Style.space(3); width: 2; height: parent.height + Style.space(6); color: page.app.fg }
              }
              Label { y: Style.space(30); text: page.app.tr("normal.line", [page.n(parent.v) + modelData.u, page.n(parent.usual) + modelData.u]); color: page.app.dim2; font.pixelSize: Style.font.caption * 0.92 }
            }
          }
          Label {
            width: parent.width
            text: page.base ? page.app.tr(page.base.weekday >= 0 ? "normal.basis.weekday" : "normal.basis.days", [page.base.days]) : page.app.tr("normal.learning")
            color: page.app.dim2
          }
        }
      }

      // ---- the week
      Item {
        id: weekTitle
        width: parent.width
        height: Style.space(24)
        Label { anchors.verticalCenter: parent.verticalCenter; text: page.app.tr("week.title"); color: page.app.fg; font.pixelSize: Style.font.subtitle; font.bold: true }
        Label {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          visible: !!page.r && page.r.since * 1000 > Date.now() - 6.5 * 86400000
          text: page.r ? page.app.tr("week.since", [page.when(page.r.since, "ddd d MMM HH:mm")]) : ""
          color: page.app.dim2
        }
      }
      Row {
        id: tiles
        width: parent.width
        spacing: Style.space(10)
        Repeater {
          model: {
            if (!page.r) return []
            var a = page.r.now, b = page.r.before, cmp = b.minutes > 1000
            var vs = function(x, y, u, d) { return !cmp ? "" : page.app.tr("week.before", [page.n(y, d) + u]) }
            return [
              { l: page.app.tr("week.cpu"), v: page.n(a.cpu) + "%", s: vs(a.cpu, b.cpu, "%") },
              { l: page.app.tr("week.mem"), v: page.n(a.mem) + "%", s: vs(a.mem, b.mem, "%") },
              { l: page.app.tr("week.hottest"), v: page.n(a.ctemp_max) + "°C", s: vs(a.ctemp_max, b.ctemp_max, "°C") },
              { l: page.app.tr("hw.down"), v: page.n(a.rx_gb, 1) + " GB", s: vs(a.rx_gb, b.rx_gb, " GB", 1) },
              { l: page.app.tr("week.written"), v: page.n(a.write_gb) + " GB", s: vs(a.write_gb, b.write_gb, " GB") },
              { l: page.app.tr("week.on"), v: page.n(a.minutes / 60) + " h", s: vs(0, b.minutes / 60, " h") }
            ]
          }
          delegate: Panel {
            app: page.app
            width: (col.width - Style.space(10) * 5) / 6
            Label { width: parent.width; text: modelData.l; color: page.app.dim2; elide: Text.ElideRight; wrapMode: Text.NoWrap }
            Label { text: modelData.v; color: page.app.fg; font.pixelSize: Style.font.title; font.bold: true }
            Label { width: parent.width; visible: text !== ""; text: modelData.s; color: page.app.dim2; elide: Text.ElideRight; wrapMode: Text.NoWrap }
          }
        }
      }
      Row {
        width: parent.width
        spacing: Style.space(10)
        readonly property real third: (width - spacing * 2) / 3
        Ranking { id: rankCpu; width: parent.third; height: page.rowH[1]; title: page.app.tr("week.top.cpu"); rows: page.r ? page.r.cpu : [] }
        Ranking { id: rankMem; width: parent.third; height: page.rowH[1]; title: page.app.tr("week.top.mem"); rows: page.r ? page.r.mem : []; format: function(x) { return page.n(x.v, 1) + " GB" } }
        Ranking {
          id: rankLast
          width: parent.third
          height: page.rowH[1]
          readonly property bool onBattery: !!page.r && page.r.battery_minutes >= 10
          title: page.app.tr(onBattery ? "week.top.battery" : "week.top.net")
          rows: !page.r ? [] : onBattery ? page.r.battery : page.r.net
          format: onBattery ? function(x) { return page.n(x.share) + "%" }
                            : function(x) { return x.v >= 0.1 ? page.n(x.v, 1) + " GB" : x.v * 1024 >= 1 ? page.n(x.v * 1024) + " MB" : page.n(x.v * 1048576) + " KB" }
        }
      }
      Row {
        width: parent.width
        spacing: Style.space(10)

        // How busy each hour was.
        Panel {
          id: hoursCard
          app: page.app
          width: (parent.width - parent.spacing) * 0.6
          height: page.rowH[2]
          title: page.app.tr("week.hours")
          Item {
            id: heat
            width: parent.width
            readonly property real labelW: Style.space(44)
            readonly property real cw: (width - labelW) / 24
            readonly property real ch: Math.max(Style.space(12), Math.floor((hoursCard.room - Style.space(18)) / 7))
            readonly property var days: {
              var d = new Date(); d.setHours(0, 0, 0, 0)
              var out = []
              for (var i = 6; i >= 0; i--) { var x = new Date(d); x.setDate(d.getDate() - i); out.push(x.getTime() / 1000) }
              return out
            }
            readonly property var cells: page.r ? page.r.heat : []
            property var over: null
            height: ch * 7 + Style.space(18)
            Repeater {
              model: heat.days
              delegate: Label { y: index * heat.ch + Style.space(1); text: page.when(modelData, "ddd"); color: page.app.dim2 }
            }
            Repeater {
              model: 7 * 24
              delegate: Rectangle {
                x: heat.labelW + (index % 24) * heat.cw
                y: Math.floor(index / 24) * heat.ch
                width: heat.cw - 2; height: heat.ch - 2; radius: 3
                color: page.app.softColor(page.app.fg, 0.04)
              }
            }
            Repeater {
              model: heat.cells
              delegate: Rectangle {
                readonly property int row: { for (var i = 0; i < 7; i++) if (Math.abs(heat.days[i] - modelData[0]) < 7200) return i; return -1 }
                visible: row >= 0
                x: heat.labelW + modelData[1] * heat.cw
                y: row * heat.ch
                width: heat.cw - 2; height: heat.ch - 2; radius: 3
                color: page.app.softColor(page.app.accent, 0.12 + 0.88 * Math.min(1, modelData[2] / 60))
                border.width: cellMa.containsMouse ? 1 : 0
                border.color: page.app.fg
                MouseArea { id: cellMa; anchors.fill: parent; hoverEnabled: true; onEntered: heat.over = modelData; onExited: heat.over = null }
              }
            }
            Repeater {
              model: [0, 6, 12, 18]
              delegate: Label { x: heat.labelW + modelData * heat.cw; y: heat.ch * 7 + Style.space(2); text: (modelData < 10 ? "0" : "") + modelData + ":00"; color: page.app.dim2 }
            }
            Label {
              anchors.right: parent.right
              y: heat.ch * 7 + Style.space(2)
              visible: heat.over !== null
              text: heat.over ? page.when(heat.over[0], "ddd") + " " + heat.over[1] + ":00  ·  " + page.app.tr("metric.cpu") + " " + page.n(heat.over[2]) + "%" : ""
              color: page.app.fg
            }
          }
        }

        // Hottest moments and what happened to the system.
        Panel {
          app: page.app
          id: momentsCard
          width: (parent.width - parent.spacing) * 0.4
          height: page.rowH[2]
          title: page.app.tr("week.moments")
          Repeater {
            model: {
              var out = []
              var hot = page.r ? page.r.hottest : []
              for (var i = 0; i < Math.min(2, hot.length); i++)
                out.push({ ts: hot[i].ts, icon: "\uf2c9", color: page.app.warn,
                           text: hot[i].app ? page.app.tr("moment.hot.app", [page.n(hot[i].temp) + "°C", hot[i].app]) : page.app.tr("moment.hot", [page.n(hot[i].temp) + "°C"]) })
              var ev = page.app.sample.events || [], since = Date.now() / 1000 - 7 * 86400
              for (var j = 0; j < ev.length && out.length < 30; j++)
                if ((ev[j].kind || "").indexOf("system_") === 0 && ev[j].ts > since)
                  out.push({ ts: ev[j].ts, icon: page.app.eventIcon(ev[j].kind), color: page.app.eventColor(ev[j].kind), text: ev[j].msg })
              out.sort(function(a, b) { return b.ts - a.ts })
              return out
            }
            delegate: Item {
              width: parent.width
              height: mText.implicitHeight + Style.space(4)
              Text { text: modelData.icon; color: modelData.color; font.family: page.app.contentFontFamily; font.pixelSize: Style.font.caption }
              Label { x: Style.space(22); width: Style.space(76); text: page.when(modelData.ts, "ddd HH:mm"); color: page.app.dim2; font.features: ({ "tnum": 1 }) }
              Label { id: mText; x: Style.space(100); width: parent.width - x; text: modelData.text; color: page.app.fg }
            }
          }
        }
      }
    }
  }
}
