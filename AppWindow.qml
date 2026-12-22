import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
// Unqualified import keeps Style/Border/Util available by name; the aliased
// import is required for Commons.Color.* because QtQuick's Color value type
// shadows the bare Color identifier on Qt 6.12 / Omarchy 4.5+.
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "ui"

// OmaControl standalone app window (theme-aware). Shown via IPC openApp/closeApp.
//
// Tabs: Activity (live metric pills, zoomable history graph with hover tooltip +
// click-to-drill, mini range selector, process list with search + sparklines),
// Apps (grouped by name with quick-action menus: terminate/suspend/resume/renice),
// Alerts (threshold + runaway-process buckets with dismiss), Events (new-app and
// spike feed with unread dots). Plus a compact/expand mode.
//
// Text safety: every Text item bound to a string that did not originate in this
// file — /proc cmdlines, binary and cwd paths, usernames, systemd unit names,
// .desktop names and descriptions, alert and event text — sets
// `textFormat: Text.PlainText`. Qt's default is AutoText, so an untrusted
// argument containing an <img src="https://…"> tag becomes a network request
// that hands the viewer's IP address and viewing time to whoever wrote that
// argument; another local user controls their own process command lines. No
// label here needs rich text, so PlainText costs nothing visually. Keep new
// untrusted bindings on PlainText.

PanelWindow {
  id: root
  property bool open: false
  property bool compact: false
  property var openMenu: null         // the sort menu that is open, if any

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
  // Text in the chosen language, with %1..%9 filled in from args.
  function tr(key, args) {
    var v = strings.t(key)
    return args === undefined ? v : root.fillIn(v, args)
  }
  function fillIn(text, args) {
    return String(text).replace(/%([1-9])/g, function(m, n) { return args[n - 1] !== undefined ? String(args[n - 1]) : m })
  }
  // Insights arrive in English with a key and their numbers, so they can be
  // shown in any language the catalogs cover.
  function insightTitle(i) {
    var k = "insight." + i.key, v = strings.t(k, "")
    return v ? root.fillIn(v, i.args || []) : (i.title || "")
  }
  function insightDetail(i) {
    var k = "insight." + i.key + ".detail", v = strings.t(k, "")
    return v && i.detail ? root.fillIn(v, i.args || []) : (i.detail || "")
  }
  function levelColor(level) {
    return level === "critical" ? root.urgent : level === "warn" ? root.warn : level === "info" ? root.info : root.ok
  }
  function levelIcon(level) {
    return level === "ok" ? "\uf058" : level === "info" ? "\uf05a" : "\uf071"
  }
  function openHardware(page) {
    root.hwPage = page
    root.activeTab = 6
  }
  // Where an insight leads when it is clicked.
  function openInsight(i) {
    var m = { cpu: "cpu", ctemp: "sensors", mem: "mem", disk: "storage", battery: "battery" }[i.metric]
    if (i.app && root.showDetails(i.app)) return
    if (m) root.openHardware(m)
  }
  property string layerNamespace: "omarchy-omacontrol-app"
  // Bar context property (injected by BarWidget after load). Needed because
  // PanelWindow loaded via Loader doesn't reliably inherit the shell's bar
  // context in Qt 6.12 / Omarchy 4.5+.
  property var bar: null

  visible: open
  anchors { top: true; bottom: true; left: true; right: true }
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore

  // The window covers the whole output (Hyprland does not shrink an overlay
  // surface for the bar's exclusive zone), so the card is centered in the
  // area the bar leaves free instead: whichever edge the bar is on, and the
  // full output when the bar is hidden.
  // Without the bar context (not attached yet) assume the default: a
  // visible horizontal bar of the theme's size.
  readonly property int barInset: root.bar
    ? (root.bar.barHidden ? 0 : (root.bar.barSize || Style.bar.sizeHorizontal))
    : Style.bar.sizeHorizontal
  readonly property string barEdge: root.bar ? (root.bar.position || "top") : "top"
  readonly property int insetTop: root.barEdge === "top" ? root.barInset : 0
  readonly property int insetBottom: root.barEdge === "bottom" ? root.barInset : 0
  readonly property int insetLeft: root.barEdge === "left" ? root.barInset : 0
  readonly property int insetRight: root.barEdge === "right" ? root.barInset : 0
  WlrLayershell.namespace: root.layerNamespace
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: root.open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

  // ---- Theme (follows the running Omarchy theme automatically) ----
  readonly property string contentFontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  readonly property color fg: Commons.Color.foreground
  readonly property color bg: Commons.Color.background
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property color muted: Commons.Color.muted
  readonly property color surface: Commons.Color.popups.background
  readonly property color surfaceBorder: Commons.Color.popups.border
  // Quieter text steps toward the background. Darkening the foreground only
  // works on dark themes: on a light one it made "quiet" text the boldest.
  readonly property color dim1: root.mixColor(fg, surface, root.lightTheme ? 0.12 : 0.28)
  readonly property color dim2: root.mixColor(fg, surface, root.lightTheme ? 0.24 : 0.44)
  readonly property color accentSoft: Qt.rgba(accent.r, accent.g, accent.b, 0.14)

  // ---- Semantic palette -------------------------------------------------
  // Trust / severity / event-kind colors used to be hardcoded hexes (green
  // #3fbf6f, amber #e0a030, Tailwind event hues). They read as pasted-in on
  // some themes. Each role is a fixed hue nudged a fraction toward the live
  // accent so the family feels native to the palette while the per-kind
  // distinctions (verified vs unsigned, launch vs spike vs mic) survive.
  // `soft` fills are the low-alpha chip/tint backgrounds.
  function mixColor(a, b, t) {
    t = Math.max(0, Math.min(1, t))
    return Qt.rgba(a.r + (b.r - a.r) * t,
                   a.g + (b.g - a.g) * t,
                   a.b + (b.b - a.b) * t,
                   a.a + (b.a - a.a) * t)
  }
  // Base role colours are explicit sRGB values (not Qt.hsla) so the result is
  // predictable across Qt builds: ok #3FB950, warn #D29922, info #58A6FF,
  // action #BC8CFF. Each is blended 22% toward the live accent so the family
  // sits in the theme while the per-kind distinctions survive.
  function tinted(hex) {
    var r = parseInt(hex.substr(1, 2), 16) / 255
    var g = parseInt(hex.substr(3, 2), 16) / 255
    var b = parseInt(hex.substr(5, 2), 16) / 255
    return root.mixColor(Qt.rgba(r, g, b, 1), root.accent, 0.22)
  }
  function softColor(c, a) { return Qt.rgba(c.r, c.g, c.b, a === undefined ? 0.16 : a) }

  // Monogram avatar colour (AppControl's circular app icons). No icon pipeline
  // exists in app_meta, so we derive a stable colour per app name from a small
  // set of fixed hues, blended toward the live accent by the same 22% tint rule
  // used for the semantic palette — so avatars always look native to the theme
  // and never appear as pasted-in literals.
  readonly property var avatarHues: ["#3FB950", "#58A6FF", "#D29922", "#BC8CFF", "#E06C9F", "#2AA198", "#8B7FE8", "#C97B3C"]
  function avatarColor(name) {
    var s = String(name || "?")
    var h = 0
    for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) >>> 0
    return root.tinted(root.avatarHues[h % root.avatarHues.length])
  }

  // On a light theme the usual green and amber are too pale to read as text.
  readonly property bool lightTheme: root.surface.r * 0.3 + root.surface.g * 0.59 + root.surface.b * 0.11 > 0.55
  readonly property color ok: root.tinted(root.lightTheme ? "#1A7F37" : "#3FB950")
  readonly property color warn: root.tinted(root.lightTheme ? "#9A6700" : "#D29922")
  readonly property color info: root.tinted(root.lightTheme ? "#0969DA" : "#58A6FF")
  readonly property color action: root.tinted("#BC8CFF")
  readonly property color danger: root.urgent
  readonly property color neutral: root.muted

  readonly property color okSoft: root.softColor(ok)
  readonly property color warnSoft: root.softColor(warn)
  readonly property color infoSoft: root.softColor(info)
  readonly property color dangerSoft: root.softColor(urgent)

  // Readable text color for a filled surface (perceived-luminance test), so
  // a light accent on a light theme still gets dark-on-fill text instead of
  // the white-on-white that a fixed "#FFFFFF" produced.
  readonly property color onAccent: root.onColor(accent)
  function onColor(bg) {
    var lum = 0.2126 * bg.r + 0.7152 * bg.g + 0.0722 * bg.b
    return lum > 0.6 ? Qt.rgba(0.06, 0.06, 0.07, 1) : Qt.rgba(1, 1, 1, 1)
  }

  // Leading geometry of the app/process row text block. Declared once here so the
  // rows and the ColHeader labels can never drift apart when the avatar changes.
  // The name block's *trailing* edge is not a constant: it is anchored to the
  // trust-chip slot, so it always meets the chips at a fixed gap (see below).
  readonly property real rowAvatarSize: Style.space(26)
  // 8 (left pad) + 26 (avatar) + 6 (gap) + 8 (run dot) + 8 (gap)
  readonly property real rowLead: Style.space(8) + rowAvatarSize + Style.space(6) + Style.space(8) + Style.space(8)

  // ---- Activity column vertical budget
  // The Activity page stacks a metric tab row, the history chart, the
  // temperature strip, the mini overview and the process list. The list is a
  // FIXED height showing `procRowsVisible` rows and scrolls for the rest; the
  // chart is the flexible element that absorbs whatever vertical space is left
  // over. That keeps the list from collapsing to one row on short screens and
  // stops the chart from starving it on tall ones.
  readonly property int procRowsVisible: 4
  readonly property real procRowH: Style.space(34)
  readonly property real procRowSpacing: Style.space(2)
  readonly property real procListH: procRowsVisible * (procRowH + procRowSpacing) - procRowSpacing
  // The chrome stacked above the list inside the pane: search/sort row, the
  // "Running processes ..." line, and the column header.
  readonly property real paneHeadH: Style.space(30) + Style.space(4) + Style.space(14) + Style.space(6) + Style.space(18) + Style.space(2)
  readonly property real paneH: paneHeadH + procListH

  // Border specs for the app's card + tooltip surfaces, resolved once from the
  // theme's [popups] / [tooltip] roles so they honor per-theme border styling.
  // 1px and partly transparent: the full-strength theme border at 2px read
  // as a bright outline around the whole card.
  readonly property var cardBorderSpec: Border.flat(Qt.rgba(surfaceBorder.r, surfaceBorder.g, surfaceBorder.b, 0.55), 1)
  readonly property var tipBorderSpec: Border.localOrSurfaceSpec("tooltip", "border", Commons.Color.tooltip.border, Commons.Color.tooltip.border, Style.normalBorderWidth)

  // ---- Data, pushed by backend/engine.py ----
  // Split by how often it changes, so a new reading every second never makes
  // the charts and lists recompute:
  //   live    the current numbers, every second
  //   hw      cores, sensors, fans and drives, every second
  //   apps    running apps with their processes, every second
  //   hist    chart series, one new point every 10 seconds
  //   snaps   which processes were busy, one entry per minute
  //   sample  events, catalog and settings, only when they change
  property var host: null        // the bar widget, which owns the connection
  property var live: ({})
  property var hw: ({ cores: [], sensors: [], fans: [], drives: [] })
  property var apps: []
  property var liveAlerts: []
  property var hist: ({ history_1h: [], history_6h: [], history_1d: [], history_7d: [], history_30d: [] })
  property var snaps: []
  property var report: null
  property var detailRows: ({ secs: 0, rows: [] })
  property var sample: ({ catalog: [], events: [], alert_prefs: {}, alert_profile: "medium",
                          alert_thresholds: {}, disabled: [], protected: [], baseline: null })
  readonly property real memPct: root.live.mem_total_mb > 0 ? root.live.mem_used_mb * 100 / root.live.mem_total_mb : 0
  property string selMetric: "cpu"
  property int chartWindow: 3600

  // Omarchy-style rotating tagline under the title; a new quip every 5s.
  readonly property var subtitles: [
    "Your machine, live",
    "Keeping an eye on your CPU since forever",
    "Every process has a story — here it is",
    "Spikes, apps, and the occasional villain",
    "Sampled every 2 seconds. Yes, really.",
    "Your RAM called. It wants peace.",
    "Somebody downloaded something…",
    "The GPU snores. The charts do not.",
    "Events: where apps get caught red-handed",
    "Kill, disable, repeat.",
    "The charts never lie. Mostly.",
    "Logged on since PID 1"
  ]
  property int subtitleIdx: 0
  readonly property string subtitleText: root.subtitles[root.subtitleIdx % root.subtitles.length]
  // Header status line: host · uptime · freshness of the latest sample.
  property int nowSec: Math.floor(Date.now() / 1000)
  function fmtUptime(sec) {
    sec = Math.max(0, Number(sec) || 0)
    var d = Math.floor(sec / 86400), h = Math.floor(sec % 86400 / 3600), m = Math.floor(sec % 3600 / 60)
    if (d > 0) return d + "d " + h + "h"
    if (h > 0) return h + "h " + m + "m"
    return m + "m"
  }
  readonly property string statusText: {
    // Kept short: the tabs start right after it. nowSec can trail the newest
    // reading by a second, which still counts as live.
    if (!root.live.ts) return "waiting for data"
    var age = root.nowSec - root.live.ts
    if (age > 10) return "last sample " + (age < 60 ? age + "s" : root.fmtUptime(age)) + " ago"
    var parts = [], host = String(root.sample.host || "")
    if (host) parts.push(host.length > 10 ? host.slice(0, 9) + "\u2026" : host)
    if (root.live.uptime_s) parts.push("up " + root.fmtUptime(root.live.uptime_s))
    parts.push("live")
    return parts.join("  \u00b7  ")
  }
  Timer {
    interval: 1000
    running: root.open
    repeat: true
    triggeredOnStart: true
    onTriggered: root.nowSec = Math.floor(Date.now() / 1000)
  }

  // Net and Disk series are KB/s (bytes), matching the pill/popup/tooltip.
  readonly property var chartPtsRaw: root.seriesFor(root.selMetric, root.chartWindow)
  readonly property real chartScale: 1
  readonly property string chartUnit: root.metricUnits[root.selMetric] || ""
  readonly property var chartPts: root.chartPtsRaw

  property int activeTab: 0
  // Left to right as shown; the ids are what `omcontrol app tab N` and
  // keybindings use, so they stay what they always were.
  readonly property var tabs: [
    { id: 0, key: "activity", icon: "\uf201" }, { id: 5, key: "insights", icon: "\uf0eb" },
    { id: 1, key: "apps", icon: "\uf00a" }, { id: 6, key: "hardware", icon: "\uf2db" },
    { id: 3, key: "events", icon: "\uf017" }, { id: 2, key: "alerts", icon: "\uf0f3" },
    { id: 4, key: "settings", icon: "\uf013" }
  ]
  property string search: ""
  property var drillProcs: null
  property real drillTs: 0
  property var rangeSummary: null
  property var filteredProcs: []
  property bool helpOpen: false
  property string hwPage: "cpu"
  onDrillProcsChanged: root.renderList()
  property var filteredApps: []
  property string appSearch: ""
  property string activityFilter: "all"
  property string procSort: "cpu"
  property string appSort: "cpu"
  property bool sortNow: false
  property bool showDisabledOnly: false
  property var dismissedAlerts: []
  property string alertFilter: "all"
  property string eventFilter: "all"
  property string eventSearch: ""
  property var filteredEvents: []
  property int alertsSeenTs: 0
  property int eventSeenTs: 0
  property int alertBadge: 0
  property int eventBadge: 0
  property var alertPrefs: ({ enabled: true, types: {}, charts: {} })
  property string alertProfile: "medium"
  property var alertThresholds: ({})
  property var detailApp: null
  property var eventDetail: null
  property var detailStats: null
  property bool detailStatsBusy: false
  property var detailNet: null
  property bool detailNetBusy: false
  property var procDetail: []
  property bool procDetailBusy: false
  property var eventCtx: null
  property bool eventCtxBusy: false

  property var barPrefs: ({ stats: ["cpu", "cputemp"], mode: "name" })
  property bool barPrefsLoaded: false
  property bool perProcNet: true
  readonly property string dataDir: (Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share")) + "/omcontrol"
  readonly property string barStatsPath: dataDir + "/barstats.json"

  // Hardened spawner: helpers run under a fixed absolute interpreter through
  // the stdio-cap wrapper with a GNU timeout (own process group → group
  // SIGTERM then SIGKILL grace) and an explicit minimal environment, so no
  // inherited PATH/LD_* variable can influence or shadow the tooling.
  readonly property string runnerPath: Qt.resolvedUrl("backend/run-capped.sh").toString().replace("file://", "")
  readonly property string prefsPath: Qt.resolvedUrl("backend/prefs.py").toString().replace("file://", "")
  readonly property int maxOutputBytes: 1048576
  readonly property var trustedEnv: ({
    "PATH": "/usr/bin:/bin",
    "HOME": Quickshell.env("HOME"),
    "OMCONTROL_DATA_DIR": root.dataDir,
    "LC_ALL": "C",
    // pactl (mic detection), systemctl --user (service rules) and
    // notify-send all need the user's runtime dir and session bus. These two
    // values come from the shell's own environment, never from sampled data.
    "XDG_RUNTIME_DIR": Quickshell.env("XDG_RUNTIME_DIR"),
    "DBUS_SESSION_BUS_ADDRESS": Quickshell.env("DBUS_SESSION_BUS_ADDRESS")
  })
  // The reveal action is the one helper that must launch a GUI client, and a
  // GUI client cannot reach the compositor without the session variables that
  // trustedEnv deliberately strips. So it gets a separate, still-explicit
  // environment: trustedEnv plus exactly the display/runtime vars needed, and
  // nothing else. Every value is absolute and comes from the shell's own
  // environment, never from the sampled data or user input.
  readonly property var guiEnv: ({
    "PATH": "/usr/bin:/bin",
    "HOME": Quickshell.env("HOME"),
    "LC_ALL": "C",
    "WAYLAND_DISPLAY": Quickshell.env("WAYLAND_DISPLAY"),
    "DISPLAY": Quickshell.env("DISPLAY"),
    "XDG_RUNTIME_DIR": Quickshell.env("XDG_RUNTIME_DIR"),
    "XDG_DATA_DIRS": Quickshell.env("XDG_DATA_DIRS"),
    "XDG_CURRENT_DESKTOP": Quickshell.env("XDG_CURRENT_DESKTOP"),
    "DBUS_SESSION_BUS_ADDRESS": Quickshell.env("DBUS_SESSION_BUS_ADDRESS")
  })
  function capText(text) {
    return typeof text === "string" && text.length > root.maxOutputBytes
      ? text.slice(0, root.maxOutputBytes) : (text || "")
  }

  readonly property var metricUnits: ({ cpu: "%", mem: "%", gpu: "%", procs: "", disk: "KB/s", net: "KB/s" })
  readonly property var sortOptions: [
    { v: "cpu", label: "CPU" },
    { v: "gpu", label: "GPU" },
    { v: "mem", label: "Memory" },
    { v: "disk", label: "Disk I/O" },
    { v: "net", label: "Net" }
  ]

  // ---- Shared right-hand column model -------------------------------
  // The process/app tables used to hard-code each column's offset from the
  // right edge as a magic number repeated across ColHeader, ProcRow and
  // AppRow (Style.space(40)/112/176/240/312/380/476). Defining the geometry
  // once here keeps the header labels and the data cells in lockstep and makes
  // a column a one-line change. `right` is the inset from the row's right edge
  // (to the column's trailing edge), `width` the column's width.
  //
  // The insets are now derived from one uniform gutter instead of typed in per
  // column: the hand-tuned values left 60-72px voids between most of the numeric
  // columns, which is most of what made the rows look loosely fitted.
  readonly property var procColumns: {
    var gutter = Style.space(16)
    // Right-to-left, starting from the CPU column's trailing padding.
    var defs = [
      { key: "cpu",   label: "CPU",   w: 60 },
      { key: "mem",   label: "MEM",   w: 48 },
      { key: "gpu",   label: "GPU",   w: 48 },
      { key: "disk",  label: "DISK",  w: 56 },
      { key: "net",   label: "NET",   w: 56 },
      { key: "trend", label: "TREND", w: 96 },
      { key: "pid",   label: "PID",   w: 60 }
    ]
    var out = []
    var inset = Style.space(40)
    for (var i = 0; i < defs.length; i++) {
      out.push({ key: defs[i].key, label: defs[i].label,
                 right: inset, width: Style.space(defs[i].w) })
      inset += Style.space(defs[i].w) + gutter
    }
    return out
  }
  function colRight(key) {
    for (var i = 0; i < root.procColumns.length; i++)
      if (root.procColumns[i].key === key) return root.procColumns[i].right
    return 0
  }
  function colWidth(key) {
    for (var i = 0; i < root.procColumns.length; i++)
      if (root.procColumns[i].key === key) return root.procColumns[i].width
    return 0
  }

  // ---- Horizontal fit of a row: name block | trust chips | metric columns
  // The metric columns (PID..CPU) are pinned to the row's right edge as one
  // evenly spaced block, so everything between `rowLead` and the PID column
  // belongs to the name block and the trust-chip slot. The name width used to be
  // a fixed constant (240 for apps, 160 for processes) which, combined with the
  // hand-tuned column insets, left a dead gap between the chips and the PID
  // column. The chip column is now a FIXED-WIDTH slot pinned to the right, and
  // the name block simply fills the space between `rowLead` and that slot — so
  // the row is flush at any card width and the chips stay in a clean column
  // regardless of how many chips a row shows.
  // Declared after procColumns so the insets are guaranteed to exist first.
  readonly property real metricsInset: colRight("pid") + colWidth("pid")
  readonly property real chipGap: Style.space(20)   // slot -> PID column
  readonly property real nameGap: Style.space(20)   // name block -> slot
  // Reserved width of the trust-chip column. Sized to snugly hold the common
  // chip sets (a trust chip on its own, or one plus the "×N" instance counter /
  // a single perm chip) so there is no dead space beside a lone chip, while
  // still absorbing the extra chips a busier row adds. Because it is a
  // constant, every row's first chip starts at the same x — the chips are
  // LEFT-aligned in the slot, which is what keeps the column visually straight
  // regardless of how many chips a given row shows.
  readonly property real chipSlotW: Style.space(140)
  // Inset from the row's RIGHT edge to the chip slot's RIGHT (trailing) edge.
  // The slot's width is added on top of this to get its leading edge, which is
  // what the TRUST header label and the name block's right anchor are computed
  // from — so all three stay locked together.
  readonly property real trustInset: metricsInset + chipGap

  // Shared geometry for the Verified / Unsigned trust badges. The two used to
  // be sized independently (different padding, height, corner radius and — in
  // the process list — different text weight and no icon on Unsigned), which
  // made the unsigned badge read as a visibly smaller, lesser chip. Sizing both
  // from one place guarantees they render identically.
  readonly property real trustChipH: Style.space(16)
  readonly property real trustChipR: Style.space(8)
  // Fixed badge width: enough for the longer of the two labels plus its icon, so
  // Verified and Unsigned are exactly the same size whichever is showing.
  readonly property real trustChipW: Style.space(116)
  readonly property var filteredAlerts: root.computeAlerts()
  readonly property int activeAlertCount: root.filteredAlerts.length

  // History-graph markers: per-kind visibility from the Alerts tab, plus the
  // master toggle as an override. Notifications stay mode-property only.
  readonly property var chartEvents: root.computeChartEvents()

  function computeChartEvents() {
    var alertsOn = root.alertPrefs.enabled !== false
    var ev = root.sample.events || []
    var out = []
    for (var i = 0; i < ev.length; i++) {
      var sys = (ev[i].kind || "").indexOf("system_") === 0
      if (!alertsOn && !sys) continue
      // A week of app starts would hide the line; keep the milestones.
      if (root.chartWindow > 86400 && !sys && (ev[i].kind || "").indexOf("_spike") < 0) continue
      if (!root.chartShown(root.sensitivityForKind(ev[i].kind))) continue
      out.push(ev[i])
    }
    return out
  }

  // The 9 alert sensitivities for the Alerts config tab (display order).
  // "App Activity" is the privacy-sensitive tier: it gates the runtime
  // process-level alerts that reveal which specific process is spiky — set it
  // to "none" to stop the app window from naming processes on screen.
  readonly property var alertTypes: [
    "New App Launch", "Mic or Cam Access", "Service Change", "Unsigned App Launch",
    "Location Tracking", "New Service Launch", "App Update", "New Suspicious App",
    "App Exit", "App Activity"
  ]
  readonly property var alertTypeDesc: ({
    "New App Launch": "An app runs for the first time",
    "Mic or Cam Access": "An app starts using the microphone or camera",
    "Service Change": "A user service is masked, unmasked or restarted",
    "Unsigned App Launch": "An app outside the package repos starts",
    "Location Tracking": "An app starts reading your location",
    "New Service Launch": "A new systemd user service appears",
    "App Update": "An installed app changes version",
    "New Suspicious App": "An unknown binary from an unusual path starts",
    "App Exit": "A running app closes",
    "App Activity": "Sustained CPU, memory or GPU pressure from an app"
  })

  // Compact shows one chart and nothing else, so it always sits on Activity,
  // and anything that needs room brings the full window back.
  readonly property var compactMetrics: ["cpu", "mem", "gpu", "procs", "disk", "net"]
  // Whether the header has room for "Compact" beside the labelled tabs.
  FontMetrics { id: compactFm; font.family: root.contentFontFamily; font.pixelSize: Style.font.body }
  // Measured with the real texts, since some languages need far more room.
  readonly property real tabsW: {
    var t = compactFm.height * 0
    for (var i = 0; i < root.tabs.length; i++) t += Math.ceil(compactFm.advanceWidth(root.tr("tab." + root.tabs[i].key))) + Style.space(41)
    return t
  }
  readonly property real titleW: Style.space(285)
  readonly property bool wideHeader: root.titleW + root.tabsW + Style.space(90) + compactFm.advanceWidth(root.tr("window.compact")) < card.width
  function setCompact(on) {
    if (on) {
      root.activeTab = 0
      root.detailApp = null
      root.eventDetail = null
      root.rangeSummary = null
      root.drillProcs = null
      root.helpOpen = false
    }
    root.compact = on
  }
  // A step much longer than usual means the computer was off, asleep or not
  // being recorded: charts leave it empty instead of drawing a line across.
  function gapFor(pts) {
    var steps = []
    for (var i = 1; i < pts.length; i++) steps.push(pts[i].ts - pts[i - 1].ts)
    if (!steps.length) return 1e9
    steps.sort(function(a, b) { return a - b })
    return Math.max(120, steps[Math.floor(steps.length / 2)] * 3)
  }
  function liveText(key) {
    var r = key === "disk" ? root.fmtRate((root.live.disk_r || 0) + (root.live.disk_w || 0))
          : key === "net" ? root.fmtRate((root.live.net_rx_kbs || 0) + (root.live.net_tx_kbs || 0)) : null
    if (r) return r.v + " " + r.u
    return Commons.I18n.formatNumber(root.liveValue(key), 0) + (key === "procs" ? "" : "%")
  }
  function liveValue(key) {
    switch (key) {
      case "cpu": return root.live.cpu_pct || 0
      case "mem": return root.memPct
      case "gpu": return root.live.gpu_pct || 0
      case "procs": return root.live.proc_count || 0
      case "disk": return root.live.disk_io || 0
      case "ctemp": return root.live.cpu_temp || 0
      case "gtemp": return root.live.gpu_temp || 0
    }
    return 0
  }

  function fmtNet(kbs) {
    kbs = Math.max(0, Number(kbs) || 0)
    if (kbs >= 1048576) return (kbs / 1048576).toFixed(1) + "G"
    if (kbs >= 1024) return (kbs / 1024).toFixed(1) + "M"
    if (kbs >= 1) return Math.round(kbs) + "K"
    return "0"
  }

  function fmtNetFull(kbs) {
    kbs = Math.max(0, Number(kbs) || 0)
    if (kbs >= 1048576) return (kbs / 1048576).toFixed(1) + " GB/s"
    if (kbs >= 1024) return (kbs / 1024).toFixed(1) + " MB/s"
    return Math.round(kbs) + " KB/s"
  }

  // ---- App icons ------------------------------------------------------
  // Resolved the way the shell's own notifications and dock do it: the icon
  // theme first, then a desktop entry's icon via heuristicLookup. Results
  // (including misses) are cached per name so rows never re-resolve.
  property var iconCache: ({})
  function iconUrl(icon) {
    var v = String(icon || "")
    if (!v) return ""
    if (v.charAt(0) === "/") return "file://" + v
    return Quickshell.iconPath(v, true) || ""
  }
  function iconFor(name, pkg, exe) {
    var key = (name || "") + "|" + (pkg || "")
    if (root.iconCache[key] !== undefined) return root.iconCache[key]
    var base = String(exe || "").split("/").pop()
    var cands = [name, pkg, base, String(name || "").replace(/-(bin|wrapped|stable)$/, ""),
                 String(name || "").replace(/^\./, "").replace(/-wrapped$/, "")]
    var found = ""
    for (var i = 0; i < cands.length && !found; i++) {
      var c = String(cands[i] || "")
      if (c.length < 2) continue
      var entry = DesktopEntries.heuristicLookup(c)
      if (entry && entry.icon) found = root.iconUrl(entry.icon)
      if (!found) found = root.iconUrl(c.toLowerCase())
    }
    var cache = root.iconCache
    cache[key] = found
    return found
  }
  // Kernel threads (kworker/…, ksoftirqd, rcu_*) — hidden from Apps by default.
  function isKernelThread(a) {
    if (!a) return false
    if (a.publisher === "Linux kernel") return true
    return /^(kworker|ksoftirqd|kswapd|kcompactd|khugepaged|kthreadd|rcu|migration\/|cpuhp\/|idle_inject|irq\/|watchdog|oom_reaper|kblockd|kdevtmpfs|jbd2\/|kcryptd|dmcrypt)/.test(a.name || "")
  }
  property bool showSystemThreads: false
  property int hiddenSystemCount: 0
  // A known zero is shown as 0; the dash means there is no reading, as for
  // another user's process or a connection the kernel keeps no count of.
  function cellRate(v, known) {
    v = Number(v) || 0
    return v >= 1 ? root.fmtNet(v) : !known ? "\u2013" : v > 0.05 ? "<1K" : "0"
  }
  function cellMem(row) {
    var mb = row.rss_mb !== undefined ? row.rss_mb : (row.mem || 0) * (root.live.mem_total_mb || 0) / 100
    return mb >= 1 ? Model.fmtMemShort(mb) : mb > 0 ? "<1M" : "\u2013"
  }
  // Table cells: a zero reads as a quiet dash instead of a column of "0%".
  function cellColor(v) { return (Number(v) || 0) > 0 ? root.dim1 : root.softColor(root.dim2, 0.55) }

  // KB/s -> { v: "1.2", u: "MB/s" } for the big tile numbers.
  function fmtRate(kbs) {
    kbs = Math.max(0, Number(kbs) || 0)
    if (kbs >= 1048576) return { v: (kbs / 1048576).toFixed(1), u: "GB/s" }
    if (kbs >= 1024) return { v: (kbs / 1024).toFixed(1), u: "MB/s" }
    return { v: String(Math.round(kbs)), u: "KB/s" }
  }
  // Last 15 minutes of a metric, thinned to ~40 points, for tile sparklines.
  function tileSpark(metric) {
    var pts = root.seriesFor(metric, 900)
    var step = Math.max(1, Math.floor(pts.length / 40))
    var out = []
    for (var i = 0; i < pts.length; i += step) out.push(Number(pts[i].v) || 0)
    return out
  }

  function historyFor(windowSecs) {
    return (windowSecs <= 3600 ? root.hist.history_1h
          : windowSecs <= 21600 ? root.hist.history_6h
          : windowSecs <= 86400 ? root.hist.history_1d
          : windowSecs <= 604800 ? root.hist.history_7d
          : root.hist.history_30d) || []
  }

  function seriesFor(metric, windowSecs) {
    var list = root.historyFor(windowSecs)
    var minTs = list.length ? list[list.length - 1].ts - windowSecs : 0
    var pts = []
    for (var i = 0; i < list.length; i++) {
      var h = list[i]
      if (minTs > 0 && h.ts < minTs) continue
      var v
      switch (metric) {
        case "cpu": v = h.cpu; break
        case "mem": v = h.mem_pct; break
        case "gpu": v = h.gpu; break
        case "procs": v = h.procs; break
        case "disk": v = h.disk; break
        case "net": v = (h.rx || 0) + (h.tx || 0); break
        default: v = 0
      }
      pts.push({ ts: h.ts, v: v })
    }
    return pts
  }

  function tempSeriesFor(windowSecs) {
    var list = root.historyFor(windowSecs)
    var minTs = list.length ? list[list.length - 1].ts - windowSecs : 0
    var pts = []
    for (var i = 0; i < list.length; i++) {
      if (minTs > 0 && list[i].ts < minTs) continue
      pts.push({ ts: list[i].ts, ctemp: list[i].ctemp || 0, gtemp: list[i].gtemp || 0 })
    }
    return pts
  }

  function nearestSnap(ts) {
    var snaps = root.snaps
    if (!snaps.length) return null
    var best = null, bd = 1e18
    for (var i = 0; i < snaps.length; i++) {
      var d = Math.abs(snaps[i].ts - ts)
      if (d < bd) { bd = d; best = snaps[i] }
    }
    return (bd <= 150) ? best : null
  }

  function topAt(ts, n) {
    var snap = root.nearestSnap(ts)
    if (!snap || !snap.procs) return []
    var map = {}
    var list = root.apps || []
    for (var i = 0; i < list.length; i++) map[(list[i].name || "").toLowerCase()] = list[i]
    var got = snap.procs.slice()
    var isNet = root.selMetric === "net"
    var isIo = root.selMetric === "disk"
    got.sort(function(a, b) {
      if (isNet) {
        var an = (a.nr || 0) + (a.nt || 0)
        var bn = (b.nr || 0) + (b.nt || 0)
        if (bn !== an) return bn - an
      }
      if (isIo) {
        var ai = (a.io_kbs || 0)
        var bi = (b.io_kbs || 0)
        if (bi !== ai) return bi - ai
      }
      return b.cpu - a.cpu
    })
    var out = []
    for (var j = 0; j < got.length && out.length < n; j++) {
      var e = got[j]
      var en = map[(e.name || "").toLowerCase()] || {}
      var copy = {}
      for (var k in e) copy[k] = e[k]
      copy.verified = en.verified === undefined ? 0 : en.verified
      copy.publisher = en.publisher || "Unknown"
      copy.perms = en.perms || []
      copy.disabled = !!en.disabled
      out.push(copy)
    }
    return out
  }

  function showRangePopup(t1, t2) {
    root.rangeSummary = root.buildRangeSummary(t1, t2)
    root.askRange()
  }
  // The per-minute samples reach back about 90 minutes. For anything older the
  // engine answers from its hourly totals per app.
  function askRange() {
    var rs = root.rangeSummary
    if (rs && !rs.rows.length && rs.metric !== "procs")
      root.ask("range " + Math.floor(rs.t1) + " " + Math.ceil(rs.t2) + " " + rs.metric)
  }
  function onRangeApps(d) {
    var rs = root.rangeSummary
    if (!rs || rs.metric !== d.metric || Math.floor(rs.t1) !== d.t1 || !d.rows.length) return
    var next = {}
    for (var k in rs) next[k] = rs[k]
    next.rows = d.rows
    next.hours = d.hours
    root.rangeSummary = next
  }

  function rangeMetricLabel(m) {
    if (m === "cpu") return "CPU"
    if (m === "mem") return "Memory"
    if (m === "gpu") return "GPU"
    if (m === "procs") return "Processes"
    if (m === "disk") return "Disk"
    if (m === "net") return "Network"
    return m
  }

  function fmtRangePeak(metric, v) {
    if (!isFinite(v) || v < 0) return "–"
    if (metric === "net" || metric === "disk") return Model.fmtRate(v)
    if (metric === "procs") return Math.round(v) + ""
    return (v >= 100 ? Math.round(v) : v.toFixed(1)) + "%"
  }

  function fmtRangeVal(metric, v) {
    if (!isFinite(v) || v < 0) return "–"
    if (metric === "net") return Model.fmtRate(v)
    if (metric === "procs") return Math.round(v) + ""
    if (metric === "disk") return Model.fmtRate(v)
    return (v >= 100 ? Math.round(v) : v.toFixed(1)) + "%"
  }

  // True when a per-minute snapshot actually carries per-app data for the
  // pill metric (net/disk values are absent on older snapshots collected
  // before those fields existed; a snap full of zeroes means nothing to rank).
  function snapHasMetric(sp, metric) {
    if (metric !== "net" && metric !== "disk") return true
    var procs = sp.procs || []
    for (var j = 0; j < procs.length; j++) {
      var e = procs[j]
      if (metric === "net" && ((e.nr || 0) + (e.nt || 0)) > 0) return true
      if (metric === "disk" && (e.io_kbs || 0) > 0) return true
    }
    return false
  }

  // Aggregate everything we know about a dragged time range for the Activity
  // popup: device-level stats from the history series plus per-app averages
  // from the per-minute process snapshots, ranked by the selected pill's metric.
  function buildRangeSummary(t1, t2) {
    if (t2 < t1) { var tt = t1; t1 = t2; t2 = tt }
    var metric = root.selMetric
    var pts = root.chartPtsRaw
    var sum = 0, peak = -1, ppeak = 0, n = 0
    for (var i = 0; i < pts.length; i++) {
      var p = pts[i]
      if (p.ts < t1 || p.ts > t2) continue
      sum += p.v
      n++
      if (p.v > peak) { peak = p.v; ppeak = p.ts }
    }
    var acc = {}
    var snaps = root.snaps || []
    var nsnap = 0, nsnapData = 0
    for (var s = 0; s < snaps.length; s++) {
      var sp = snaps[s]
      if (sp.ts < t1 || sp.ts > t2) continue
      nsnap++
      if (!root.snapHasMetric(sp, metric)) continue
      nsnapData++
      var procs = sp.procs || []
      for (var j = 0; j < procs.length; j++) {
        var e = procs[j]
        var name = e.name || "?"
        var rec = acc[name] || { name: name, s: 0, k: 0, srx: 0, stx: 0 }
        var val
        if (metric === "cpu") val = e.cpu || 0
        else if (metric === "mem") val = e.mem || 0
        else if (metric === "gpu") val = e.gpu || 0
        else if (metric === "disk") val = e.io_kbs || 0
        else if (metric === "net") val = (e.nr || 0) + (e.nt || 0)
        else val = e.cpu || 0
        if ((metric === "net" || metric === "disk") && val <= 0) continue
        rec.s += val
        rec.k++
        rec.srx += (e.nr || 0)
        rec.stx += (e.nt || 0)
        acc[name] = rec
      }
    }
    var list = root.apps || []
    var map = {}
    for (var m = 0; m < list.length; m++) map[(list[m].name || "").toLowerCase()] = list[m]
    var rows = []
    for (var nm in acc) {
      var r = acc[nm]
      var key = metric === "net" ? (r.srx + r.stx) / Math.max(1, r.k) : r.s / Math.max(1, r.k)
      var pi = map[(nm || "").toLowerCase()] || {}
      rows.push({ name: nm, pretty: pi.pretty_name || nm, v: key,
                  srx: r.srx / Math.max(1, r.k), stx: r.stx / Math.max(1, r.k) })
    }
    rows.sort(function(a, b) { return b.v - a.v })
    if (rows.length > 10) rows.length = 10
    return { t1: t1, t2: t2, metric: metric, mlabel: root.rangeMetricLabel(metric),
             nsnap: nsnap, nsnapData: nsnapData, devAvg: n > 0 ? sum / n : 0, devPeak: peak < 0 ? null : peak,
             peakAt: ppeak ? root.fmtTime(ppeak) : "", rows: rows }
  }

  function fmtTime(ts) {
    if (Date.now() / 1000 - ts > 72000) return Qt.formatDateTime(new Date(ts * 1000), "ddd d MMM HH:mm")
    return Qt.formatTime(new Date(ts * 1000), "HH:mm:ss")
  }

  function fmtAgo(ts) {
    var s = Math.max(0, Math.floor(Date.now() / 1000 - ts))
    if (s < 60) return "just now"
    if (s < 3600) return Math.floor(s / 60) + "m ago"
    if (s < 86400) return Math.floor(s / 3600) + "h ago"
    return Math.floor(s / 86400) + "d ago"
  }

  function fmtFullDate(ts) {
    return Qt.formatDateTime(new Date(ts * 1000), "yyyy-MM-dd HH:mm:ss")
  }

  // Semantic color for an event kind, resolved against the live theme. The
  // kind -> role mapping lives in Model.js (pure JS, no Color singleton); the
  // role -> themed color resolution happens here.
  function eventColor(kind) {
    switch (Model.eventRole(kind)) {
      case "ok": return root.ok
      case "danger": return root.urgent
      case "info": return root.info
      case "warn": return root.warn
      case "action": return root.action
      default: return root.neutral
    }
  }
  // Back-compat alias; new paint paths use eventColor().
  function eventTypeColor(kind) { return root.eventColor(kind) }
  // Canvas2D can't alpha-blend a QML color directly, so convert to an
  // "rgba(r,g,b,a)" string. Accepts either a QML color or a "#RRGGBB" hex.
  function hexRgba(col, alpha) {
    if (col && typeof col === "object" && col.r !== undefined)
      return "rgba(" + Math.round(col.r * 255) + ","
          + Math.round(col.g * 255) + ","
          + Math.round(col.b * 255) + "," + alpha + ")"
    var h = String(col || "#888888").replace("#", "")
    if (h.length < 6) h = "888888"
    return "rgba(" + parseInt(h.substring(0, 2), 16) + ","
        + parseInt(h.substring(2, 4), 16) + ","
        + parseInt(h.substring(4, 6), 16) + "," + alpha + ")"
  }
  function eventIcon(kind) { return Model.eventIcon(kind) }
  function eventKindLabel(kind) {
    if (kind === "app_launch" || kind === "new_app") return "Launch"
    if (kind === "app_exit") return "Exit"
    if (kind === "cpu_spike" || kind === "mem_spike") return "Spike"
    if (kind === "mic_access") return "Mic access"
    if (kind === "cam_access") return "Camera access"
    if (kind === "location_access") return "Location access"
    if (kind === "permission") return "Permission"
    if (kind === "publisher_block" || kind === "unsigned_launch" || kind === "unknown_app") return "Security"
    if (kind === "suspicious_app") return "Suspicious app"
    if (kind === "service_change") return "Service change"
    if (kind === "service_launch") return "Service launch"
    if (kind === "app_update") return "App update"
    if (kind === "system_boot") return "Started"
    if (kind === "system_resume") return "Woke up"
    if (kind === "system_update") return "System update"
    if (kind.indexOf("user_") === 0) return "Action"
    if ((kind || "").indexOf("system_") === 0) return "System"
    return (kind || "Event").toUpperCase()
  }

  function eventKindExplain(kind) {
    switch (kind) {
      case "app_launch":
      case "new_app": return "An application was launched. First-seen launches are recorded so you can spot something that started running without you realising."
      case "app_exit": return "A previously-running application exited (left the process list)."
      case "cpu_spike": return "CPU load across all cores went over your alert limit."
      case "mem_spike": return "Memory use went over your alert limit, so little was left free at that moment."
      case "mic_access": return "An application accessed the microphone."
      case "cam_access": return "An application accessed the camera."
      case "location_access": return "An application accessed location data."
      case "permission": return "An application was granted access to a sensitive permission."
      case "publisher_block": return "An executable without a known, verifiable publisher was launched and blocked by your policy."
      case "unsigned_launch": return "A binary that does not come from a verified, signed package was started — it was not in the trusted catalog."
      case "unknown_app": return "A process with no registered package or publisher started. It is not in the app catalog at all, so nothing can be verified about its origin."
      case "suspicious_app": return "This binary matched suspicion heuristics (unusual path, name, or origin) and was flagged."
      case "service_change": return "A system service was started or stopped."
      case "service_launch": return "A system service was launched."
      case "app_update": return "An installed application was updated."
      case "system_boot": return "The computer was started."
      case "system_resume": return "The computer woke up from sleep. The chart has a gap for the time it was asleep."
      case "system_update": return "Packages were updated. Compare the chart before and after if something behaves differently."
      default:
        if (kind.indexOf("user_") === 0) return "A manual action (allow, disable or enable) taken from the OmaControl UI."
        return (kind || "System event") + " was logged by the system monitor."
    }
  }

  // Build a Google query for an event: quoted app name, a symptom/kind term,
  // the publisher (when known), and a "linux" scoping word so the search lands
  // on relevant context rather than generic marketing pages.
  function eventSearchQuery(ev) {
    var kind = ev.kind || ""
    var app = ev.app || ""
    var pub = ev.publisher || ""
    var term = ""
    if (kind === "cpu_spike") term = "high cpu usage"
    else if (kind === "mem_spike") term = "high memory usage"
    else if (kind === "mic_access") term = "microphone access"
    else if (kind === "cam_access") term = "camera access"
    else if (kind === "location_access") term = "location access"
    else if (kind === "publisher_block") term = "unsigned app blocked"
    else if (kind === "unsigned_launch") term = "unsigned app launch"
    else if (kind === "unknown_app") term = "unknown app process"
    else if (kind === "suspicious_app") term = "suspicious app"
    else if (kind === "service_change") term = "system service changed"
    else if (kind === "service_launch") term = "system service launch"
    else if (kind === "app_launch" || kind === "new_app") term = "new application launch"
    else if (kind === "app_exit") term = "application exit"
    else if (kind === "app_update") term = "application update"
    else if (kind.indexOf("user_") !== 0) term = "linux system event"
    var parts = []
    if (app) parts.push('"' + app + '"')
    if (term) parts.push(term)
    if (pub && pub !== "Unknown") parts.push(pub)
    parts.push("linux")
    return parts.join(" ")
  }

  // Open the default browser on a Google search explaining this event. Hyprland
  // leaves the new tab unfocused, so follow up with focus-browser.sh to bring
  // the search window to the foreground.
  function openEventSearch(ev) {
    Qt.openUrlExternally("https://www.google.com/search?q="
        + encodeURIComponent(root.eventSearchQuery(ev || {})))
    root.runBackend("focus-browser.sh", [])
  }

  // Merge the running apps with the known-apps catalog into one inventory,
  // apply the search + activity + disabled filters, and sort.
  function renderApps() {
    var q = root.appSearch.trim().toLowerCase()
    var byName = {}
    var src = root.apps || []
    var cat = root.sample.catalog || []
    var i, a
    for (i = 0; i < src.length; i++) {
      var srcNm = (src[i].name || "").toLowerCase()
      byName[srcNm] = src[i]
      byName[srcNm].running = true
    }
    for (i = 0; i < cat.length; i++) {
      var nm = cat[i].name || ""
      var k = nm.toLowerCase()
      if (byName[k]) {
        byName[k].disabled = cat[i].disabled
      } else {
        byName[k] = { name: nm, cpu: 0, mem: 0, io: 0, gpu: 0, pids: [], spark: [],
                      publisher: cat[i].publisher, verified: cat[i].verified,
                      source: cat[i].source, desc: cat[i].desc,
                      perms: cat[i].perms || [], disabled: cat[i].disabled, running: false,
                      exe: cat[i].exe || "", pkg: cat[i].pkg || "" }
      }
    }
    var out = []
    for (var key in byName) out.push(byName[key])
    if (q !== "") {
      out = out.filter(function(a) {
        return (a.name || "").toLowerCase().indexOf(q) >= 0
            || (a.publisher || "").toLowerCase().indexOf(q) >= 0
      })
    }
    if (root.activityFilter === "running") out = out.filter(function(a) { return a.running })
    if (root.activityFilter === "not") out = out.filter(function(a) { return !a.running })
    if (root.showDisabledOnly) out = out.filter(function(a) { return a.disabled })
    if (!root.showSystemThreads && q === "") {
      var before = out.length
      out = out.filter(function(a) { return !root.isKernelThread(a) })
      root.hiddenSystemCount = before - out.length
    } else {
      root.hiddenSystemCount = 0
    }
    if (!root.sortNow && appHover.hovered && root.appRows.length) root.holdOrder(out, root.appRows)
    else out.sort(function(a, b) {
      if (a.running !== b.running) return a.running ? -1 : 1
      return (root.sortVal(b, root.appSort) || 0) - (root.sortVal(a, root.appSort) || 0) || (a.name < b.name ? -1 : 1)
    })
    root.filteredApps = out.slice(0, 400)
    root.appRows = root.withProcs(root.filteredApps)
    root.fitModel(appRowModel, root.appRows.length)
  }

  function confirmedDisable(name) {
    if (root.isProtected(name)) {
      root.notifyUser("OmaControl", name + " is a protected system process and can't be disabled.")
      return
    }
    // Disabling is persistent and cannot be undone by a restart — always
    // ask for explicit confirmation from the panel level.
    confirmBar.show(name)
  }

  function computeAlerts() {
    var src = root.liveAlerts || []
    var f = root.alertFilter
    var out = []
    for (var i = 0; i < src.length; i++) {
      var a = src[i]
      if (a.priv === true && root.alertMode("App Activity") === "none") continue
      if (f === "critical" && a.severity !== "critical") continue
      if (f === "info" && a.severity !== "info") continue
      if (root.dismissedAlerts.indexOf(a.kind + "|" + a.ts + "|" + a.msg) >= 0) continue
      out.push(a)
    }
    return out
  }

  // Event kinds by filter bucket (spec: superset of entry types).
  function bucketKinds(f) {
    switch (f) {
      case "new_app": return ["app_launch"]
      case "exit": return ["app_exit"]
      case "security": return ["unsigned_launch", "publisher_block", "unknown_app"]
      case "permission": return ["mic_access", "cam_access", "location_access", "permission"]
      case "user": return ["user_kill", "user_disable", "user_enable", "user_pause", "user_resume", "user_priority"]
      case "spike": return ["cpu_spike", "mem_spike"]
      case "system": return ["system_boot", "system_resume", "system_update"]
      default: return null
    }
  }

  function computeEvents() {
    var src = root.sample.events || []
    var kinds = root.bucketKinds(root.eventFilter)
    var q = root.eventSearch.trim().toLowerCase()
    var out = []
    for (var i = 0; i < src.length; i++) {
      var e = src[i]
      if (kinds && kinds.indexOf(e.kind) < 0) continue
      if (q !== "") {
        var hay = ((e.app || "") + " " + (e.publisher || "") + " " + (e.msg || "")).toLowerCase()
        if (hay.indexOf(q) < 0) continue
      }
      out.push(e)
    }
    root.filteredEvents = out.slice(0, 200)
    return root.filteredEvents
  }

  function updateBadges() {
    var alertsOn = root.alertPrefs.enabled !== false
    var alerts = root.liveAlerts || []
    var crit = 0
    for (var i = 0; i < alerts.length; i++) {
      if (alerts[i].severity !== "critical") continue
      if (alerts[i].priv === true && root.alertMode("App Activity") === "none") continue
      crit++
    }
    root.alertBadge = alertsOn ? crit : 0
    var ev = root.sample.events || []
    var unread = 0
    for (var j = 0; j < ev.length; j++) {
      if (!alertsOn || ev[j].read) continue
      var sens = root.sensitivityForKind(ev[j].kind)
      if (sens && root.alertMode(sens) === "none") continue
      unread++
    }
    root.eventBadge = unread
  }

  // Protected system processes (compositor, the bar, interpreters, session
  // plumbing) come from backend/protected-names.txt via the engine. The
  // backend refuses them too; checking here gives the user a clear message.
  function isProtected(name) {
    var list = (root.sample && root.sample.protected) || []
    var n = String(name || "").toLowerCase()
    // The monitor lists itself; ending it from its own window makes no sense.
    return n === "omacontrol" || (n !== "" && list.indexOf(n) >= 0)
  }
  function notifyUser(headline, body) {
    if (!root.bar || !root.bar.run) return
    root.bar.run("omarchy-notification-send --app-name 'OmaControl' -u normal "
      + Util.shellQuote(headline) + (body ? " " + Util.shellQuote(body) : ""))
  }

  function appAction(action, name) {
    if (action !== "enable" && root.isProtected(name)) {
      root.notifyUser("OmaControl", name + " is a protected system process and can't be "
        + (action === "disable" ? "disabled" : "changed") + " from here.")
      return
    }
    // A fresh Process per call: one shared Process silently ignores a second
    // click while the first action is still running.
    var p = oneShotProc.createObject(root, {
      environment: root.trustedEnv,
      command: ["/usr/bin/timeout", "-k", "2", "8", "/bin/sh", root.runnerPath, "/bin/sh",
        Qt.resolvedUrl("backend/app-action.sh").toString().replace("file://", ""),
        action, name]
    })
    if (p) p.running = true
  }

  function loadStats(nm) {
    if (!nm) { root.detailStats = null; return }
    root.detailStatsBusy = true
    statsProc.command = ["/usr/bin/timeout", "-k", "2", "8", "/bin/sh", root.runnerPath, "/bin/sh",
      Qt.resolvedUrl("backend/app-stats.sh").toString().replace("file://", ""), nm]
    statsProc.running = true
  }

  // Open the details panel for a named app by looking it up in the same
  // inventory the Apps list is built from. Setting detailApp triggers
  // onDetailAppChanged, which kicks off the stats/net/process loads — so this
  // is exactly the same path a row click takes. Reachable over IPC so the
  // panel can be opened from a keybinding or script.
  function showDetails(name) {
    if (!name) return false
    var list = (root.apps || []).concat(root.filteredApps || [])
    for (var i = 0; i < list.length; i++) {
      if ((list[i].name || "") === name) {
        root.open = true
        root.detailApp = list[i]
        return true
      }
    }
    return false
  }

  function loadEventContext(ev) {
    root.eventCtx = null
    root.eventCtxBusy = true
    var args = ["/usr/bin/timeout", "-k", "2", "8", "/bin/sh", root.runnerPath, "/bin/sh",
                Qt.resolvedUrl("backend/event-context.sh").toString().replace("file://", ""),
                "" + (ev && ev.ts ? ev.ts : 0), (ev && ev.app) || "", (ev && ev.kind) || ""]
    eventCtxProc.command = args
    eventCtxProc.running = true
  }

  function isBarPref(id) { return (root.barPrefs.stats || []).indexOf(id) >= 0 }
  function barPrefPreview() {
    var list = root.barPrefs.stats || []
    if (root.barPrefs.mode === "none") return "(values only, no names)"
    var out = []
    for (var i = 0; i < list.length; i++) {
      var lead = Model.barStatLabel(list[i])
      if (lead) out.push(lead)
    }
    return out.length ? out.join("  ") : "(no stats selected)"
  }
  function changeBarPrefs(changes) {
    var next = {}
    for (var k in root.barPrefs) next[k] = root.barPrefs[k]
    for (var c in changes) next[c] = changes[c]
    root.barPrefs = next
    root.saveBarPrefs()
  }
  function toggleBarPref(id) {
    var list = (root.barPrefs.stats || []).slice()
    var i = list.indexOf(id)
    if (i >= 0) list.splice(i, 1); else list.push(id)
    root.changeBarPrefs({ stats: list })
  }
  function setBarPrefMode(m) { if (m === "name" || m === "none") root.changeBarPrefs({ mode: m }) }
  function resetBarPrefs() { root.changeBarPrefs({ stats: ["cpu", "cputemp"], mode: "name", barShowBell: true, showBuyButton: true, barClick: "card" }) }
  function setBarShowBell(on) { root.changeBarPrefs({ barShowBell: !!on }) }
  function setShowBuyButton(on) { root.changeBarPrefs({ showBuyButton: !!on }) }
  function setBarClick(v) { root.changeBarPrefs({ barClick: v }) }
  property bool needSetup: false
  signal barPrefsSaved()
  function finishSetup() { root.needSetup = false; root.changeBarPrefs({ setupDone: true }) }
  function openBuyMeACoffee() {
    Qt.openUrlExternally("https://ko-fi.com/davedes")
  }
  function saveBarPrefs() {
    var payload = JSON.stringify(root.barPrefs)
    barPrefsSaveProc.command = ["/usr/bin/timeout", "-k", "2", "5", "/bin/sh", root.runnerPath, "/usr/bin/python3",
                                root.prefsPath, "write"]
    barPrefsSaveProc.pending = payload
    barPrefsSaveProc.running = false
    barPrefsSaveProc.running = true
  }
  function loadBarPrefs() {
    barPrefsLoadProc.command = ["/usr/bin/timeout", "-k", "2", "5", "/bin/sh", root.runnerPath, "/usr/bin/python3",
                                root.prefsPath, "read"]
    barPrefsLoadProc.running = true
  }
  function loadPerProcNet() {
    metricsPrefsLoadProc.command = ["/usr/bin/timeout", "-k", "2", "5", "/bin/sh", root.runnerPath, "/usr/bin/python3",
                                    root.prefsPath, "read", root.dataDir + "/metrics_prefs.json"]
    metricsPrefsLoadProc.running = true
  }
  function setPerProcNet(on) {
    root.perProcNet = !!on
    var payload = JSON.stringify({ perProcNet: root.perProcNet })
    metricsPrefsSaveProc.command = ["/usr/bin/timeout", "-k", "2", "5", "/bin/sh", root.runnerPath, "/usr/bin/python3",
                                    root.prefsPath, "write", root.dataDir + "/metrics_prefs.json"]
    metricsPrefsSaveProc.pending = payload
    metricsPrefsSaveProc.running = false
    metricsPrefsSaveProc.running = true
  }

  function loadNet(nm) {
    if (!nm) { root.detailNet = null; return }
    root.detailNetBusy = true
    netProc.command = ["/usr/bin/timeout", "-k", "2", "8", "/bin/sh", root.runnerPath, "/bin/sh",
      Qt.resolvedUrl("backend/app-net.sh").toString().replace("file://", ""), nm]
    netProc.running = true
  }

  function loadProcDetail(nm) {
    if (!nm) {
      root.procDetail = []
      return
    }
    root.procDetailBusy = true
    procDetailProc.command = ["/usr/bin/timeout", "-k", "2", "8", "/bin/sh", root.runnerPath, "/usr/bin/python3",
      Qt.resolvedUrl("backend/process-detail.sh").toString().replace("file://", ""), nm]
    procDetailProc.running = true
  }

  function pidsFor(name) {
    var arr = root.apps || []
    var out = []
    for (var i = 0; i < arr.length; i++) {
      if (arr[i].name === name && arr[i].pid) out.push(arr[i].pid)
    }
    return out
  }

  // Reveal a path in the desktop file manager.
  // The user-facing goal is "take me to the file location", so we hand the
  // CONTAINING DIRECTORY to the desktop's own handler rather than the binary —
  // a bare ELF has no .desktop association, so xdg-open on the file itself
  // would either do nothing or fall through to a random application.
  //
  // Always `gio open` unless explicitly overridden: gio resolves the
  // inode/directory MIME type properly, whereas xdg-open on a bare directory
  // path mis-routed to the browser on this system. gio picks the user's real
  // default file manager.
  //
  // OMCONTROL_FILE_MANAGER=nautilus|caja forces a specific manager, which
  // additionally gets the nicer "--select the file in its folder" behaviour.
  // (nautilus is installed here but cannot start — "Failed to initialize
  // display server" — so it is never chosen automatically.)
  //
  // Launched via setsid so the opener becomes its own session leader and keeps
  // running after the wrapper exits — without it the file manager is torn down
  // with the Process and no window ever appears. The timeout only bounds
  // gio's own startup, not the manager's lifetime.
  //
  // Only ever called with a path that came from /proc via process-detail.sh —
  // never user input — and it still goes out as an argv vector, so a crafted
  // path cannot smuggle in options the way a shell string would.
  function revealPath(path) {
    if (!path || path.charAt(0) !== "/") return false
    var manager = Quickshell.env("OMCONTROL_FILE_MANAGER") || ""
    var cmd
    if (manager === "nautilus" || manager === "caja") {
      cmd = ["/usr/bin/setsid", "/usr/bin/timeout", "-k", "2", "10",
                            "/usr/bin/" + manager, "--select", path]
    } else {
      var dir = path
      if (path.indexOf("/") > 0) dir = path.slice(0, path.lastIndexOf("/"))
      if (dir === "") dir = "/"
      cmd = ["/usr/bin/setsid", "/usr/bin/timeout", "-k", "2", "10",
                            "/usr/bin/gio", "open", dir]
    }
    var p = oneShotProc.createObject(root, { environment: root.guiEnv, command: cmd })
    if (p) p.running = true
    return !!p
  }

  // Resolve which path to reveal for a process row: the binary if we could
  // read it, otherwise the working directory.
  function procOpenPath(proc) {
    if (!proc) return ""
    if (proc.exe && proc.exe.charAt(0) === "/") return proc.exe
    if (proc.cwd && proc.cwd.charAt(0) === "/") return proc.cwd
    return ""
  }

  // Open the binary of a given pid from the currently loaded process list.
  // Reachable over IPC so a row's target can be opened from a script.
  function openProcPath(pid) {
    var arr = root.procDetail || []
    for (var i = 0; i < arr.length; i++) {
      if (Number(arr[i].pid) === Number(pid)) return root.revealPath(root.procOpenPath(arr[i]))
    }
    return false
  }

  function toggleProcRows() {
    detailsPanel.procOpen = !detailsPanel.procOpen
    if (!detailsPanel.procOpen) detailsPanel.procShowAll = false
    return detailsPanel.procOpen
  }

  function procRowsInfo() {
    return JSON.stringify({ open: detailsPanel.procOpen, n: (root.procDetail || []).length })
  }

  function fmtDur(s) {
    s = Math.max(0, Math.floor(s || 0))
    var d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60)
    if (d > 0) return d + "d " + h + "h"
    if (h > 0) return h + "h " + m + "m"
    if (m > 0) return m + "m " + (s % 60) + "s"
    return s + "s"
  }

  // Disable with confirm; enable is non-destructive so goes straight through.
  function disableApp(name) { root.confirmedDisable(name) }
  function enableApp(name) { root.appAction("enable", name) }

  function dismissAlert(key) {
    var arr = root.dismissedAlerts.slice()
    if (arr.indexOf(key) < 0) arr.push(key)
    root.dismissedAlerts = arr
  }

  // ---- Lists -----------------------------------------------------------
  // The rows live in ListModels that only ever grow or shrink at the end, and
  // each row looks its data up by position. Replacing the model instead would
  // rebuild every row and throw the scroll position away on each update.
  property var procRows: []
  property var appRows: []
  property var expanded: ({})
  property int selRow: -1
  property string actionsFor: ""
  ListModel { id: procRowModel }
  ListModel { id: appRowModel }
  function fitModel(model, n) {
    while (model.count > n) model.remove(model.count - 1)
    while (model.count < n) model.append({ row: model.count })
  }
  function toggleExpanded(name) {
    var e = {}
    for (var k in root.expanded) e[k] = root.expanded[k]
    if (e[name]) delete e[name]; else e[name] = true
    root.expanded = e
    root.renderList()
    root.renderApps()
  }
  // One row per app; an opened app is followed by its processes.
  function withProcs(list) {
    var out = []
    for (var i = 0; i < list.length; i++) {
      out.push(list[i])
      var ps = list[i].procs || []
      if (ps.length > 1 && root.expanded[list[i].name])
        for (var j = 0; j < ps.length; j++) out.push({ child: true, owner: list[i].name, p: ps[j], last: j === ps.length - 1 })
    }
    return out
  }
  // While the pointer is over a list its order is held, so a row never moves
  // away under a click; the numbers keep updating.
  function holdOrder(list, before) {
    var pos = {}
    var n = 0
    for (var i = 0; i < before.length; i++) if (!before[i].child) pos[before[i].name] = n++
    list.sort(function(a, b) {
      var x = pos[a.name] === undefined ? 1e6 : pos[a.name], y = pos[b.name] === undefined ? 1e6 : pos[b.name]
      return x - y
    })
  }

  function renderList() {
    if (root.drillProcs !== null) {
      root.procRows = root.drillProcs
      root.fitModel(procRowModel, root.procRows.length)
      return
    }
    var q = root.search.trim().toLowerCase()
    var out = []
    for (var i = 0; i < root.apps.length; i++) {
      var a = root.apps[i]
      if (q !== "") {
        var hit = (a.name || "").toLowerCase().indexOf(q) >= 0 || (a.publisher || "").toLowerCase().indexOf(q) >= 0
        for (var j = 0; !hit && j < (a.procs || []).length; j++) hit = (a.procs[j].name || "").toLowerCase().indexOf(q) >= 0
        if (!hit) continue
      }
      out.push(a)
    }
    if (!root.sortNow && procHover.hovered && root.procRows.length) root.holdOrder(out, root.procRows)
    else out.sort(function(a, b) { return root.sortVal(b, root.procSort) - root.sortVal(a, root.procSort) })
    root.filteredProcs = out
    root.procRows = root.withProcs(out)
    root.fitModel(procRowModel, root.procRows.length)
  }

  // Live per-process resource value used by the sort dropdowns.
  function sortVal(p, key) {
    switch (key) {
      case "gpu":  return p.gpu || 0
      case "mem":  return p.mem || 0
      case "disk": return p.io_kbs || p.io || 0
      case "net":  return (p.nr || 0) + (p.nt || 0)
      case "cpu":
      default:     return p.cpu || 0
    }
  }

  function onSampleReceived() {
    root.alertProfile = root.sample.alert_profile || "medium"
    root.alertThresholds = root.sample.alert_thresholds || {}
    root.renderApps()
    root.updateBadges()
    root.computeEvents()
  }

  // One message from the engine, already parsed.
  function onEngine(kind, d) {
    if (kind === "live") {
      root.live = d
    } else if (kind === "window") {
      root.hw = { cores: d.cores, sensors: d.sensors, fans: d.fans, drives: d.drives }
      root.addPoint(d.point)
      // The numbers change every second, the lists every two.
      if (d.apps) {
        root.liveAlerts = d.alerts
        root.apps = d.apps
        root.renderList()
        if (root.activeTab === 1) root.renderApps()
        root.updateBadges()
      }
    } else if (kind === "slow") {
      root.hist = { history_1h: d.history_1h, history_6h: d.history_6h, history_1d: d.history_1d,
                    history_7d: d.history_7d, history_30d: d.history_30d }
      // Before the sample: the chart's event list depends on both.
      root.alertPrefs = d.alert_prefs || { enabled: true, types: {}, charts: {} }
      root.sample = d
    } else if (kind === "snaps") {
      var last = root.snaps.length ? root.snaps[root.snaps.length - 1].ts : 0
      root.snaps = root.snaps.concat(d.filter(function(s) { return s.ts > last })).slice(-90)
    } else if (kind === "report") {
      root.report = d
    } else if (kind === "detail") {
      root.detailRows = d
    } else if (kind === "range") {
      root.onRangeApps(d)
    }
  }
  // The newest reading joins the short chart right away; the engine sends the
  // complete series again once a minute.
  function addPoint(p) {
    var h = root.hist.history_1h || []
    if (!p || !h.length || p.ts <= h[h.length - 1].ts) return
    var next = {}
    for (var k in root.hist) next[k] = root.hist[k]
    next.history_1h = h.slice(h.length > 400 ? 1 : 0).concat([p])
    root.hist = next
  }
  readonly property var searchField: root.activeTab === 0 ? searchInput : root.activeTab === 1 ? appSearchInput
                                   : root.activeTab === 3 ? eventSearchInput : null
  function onKey(e) {
    var typing = root.searchField !== null && root.searchField.activeFocus
    if (e.key === Qt.Key_Escape) { root.stepBack(); return true }
    if (root.needSetup) return false
    if (e.key === Qt.Key_Down) return root.moveSel(1)
    if (e.key === Qt.Key_Up) return root.moveSel(-1)
    if (e.key === Qt.Key_PageDown) return root.moveSel(10)
    if (e.key === Qt.Key_PageUp) return root.moveSel(-10)
    if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter) return root.openSel()
    if (typing || (e.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) return false
    if (e.key === Qt.Key_Right || e.key === Qt.Key_Left) return root.expandSel(e.key === Qt.Key_Right)
    if (e.text === "?") { root.setCompact(false); root.helpOpen = !root.helpOpen; return true }
    if (e.text === "/") {
      if (!root.searchField) root.activeTab = 1
      root.setCompact(false)
      root.searchField.forceActiveFocus()
      root.searchField.selectAll()
      return true
    }
    var n = "1234567".indexOf(e.text)
    if (root.compact && e.text !== "" && n >= 0) {
      if (n < root.compactMetrics.length) root.selMetric = root.compactMetrics[n]
      return true
    }
    if (e.text !== "" && n >= 0) { root.activeTab = root.tabs[n].id; return true }
    return false
  }
  // Escape closes whatever is on top, one thing at a time.
  function stepBack() {
    if (root.needSetup) root.finishSetup()
    else if (root.openMenu) root.openMenu.open = false
    else if (root.helpOpen) root.helpOpen = false
    else if (confirmBar.visible) confirmBar.visible = false
    else if (root.eventDetail) root.eventDetail = null
    else if (root.detailApp) root.detailApp = null
    else if (root.rangeSummary) root.rangeSummary = null
    else if (graph.zoomed && root.activeTab === 0) graph.resetView()
    else if (root.searchField && root.searchField.text !== "") root.searchField.text = ""
    else if (root.searchField && root.searchField.activeFocus) card.forceActiveFocus()
    else if (root.drillProcs) root.drillProcs = null
    else root.open = false
  }
  readonly property var selList: root.activeTab === 0 ? root.procRows : root.activeTab === 1 ? root.appRows
                               : root.activeTab === 3 ? root.filteredEvents : []
  function moveSel(by) {
    if (!root.selList.length || root.detailApp || root.eventDetail) return false
    root.selRow = Math.max(0, Math.min(root.selList.length - 1, root.selRow < 0 ? (by > 0 ? 0 : root.selList.length - 1) : root.selRow + by))
    return true
  }
  function openSel() {
    var m = root.selList[root.selRow]
    if (!m || root.detailApp || root.eventDetail) return false
    if (root.activeTab === 3) root.eventDetail = m
    else if (!m.child) root.detailApp = m
    return true
  }
  function expandSel(on) {
    var m = root.selList[root.selRow]
    if (!m || root.activeTab === 3) return false
    var name = m.child ? m.owner : m.name
    if (!!root.expanded[name] !== on) root.toggleExpanded(name)
    return true
  }
  function ask(line) { if (root.host) root.host.send(line) }

  // ---- persistence helpers (events read state + alert prefs) ----
  function runBackend(script, args) {
    var full = ["/usr/bin/timeout", "-k", "2", "8", "/bin/sh", root.runnerPath, "/bin/sh",
                Qt.resolvedUrl("backend/" + script).toString().replace("file://", "")].concat(args)
    // A fresh Process per call (see appAction): focus-browser.sh can run for
    // ~2s and a shared Process would drop every click made meanwhile.
    var p = oneShotProc.createObject(root, { environment: root.guiEnv, command: full })
    if (p) p.running = true
  }
  function markEventRead(id) { root.runBackend("events.sh", ["read", "" + id]) ; missingNsTimer() }
  function markAllEventsRead() { root.runBackend("events.sh", ["read-all"]); missingNsTimer() }
  function clearEvents() { root.runBackend("events.sh", ["clear"]); missingNsTimer() }
  // Delete one event, drop it from the local feed straight away so the list,
  // the Events badge and the popup update without waiting for the next sample.
  function clearEvent(ev) {
    if (!ev || ev.id === undefined) return
    var src = ev.src === "privacy" ? "privacy" : "events"
    root.runBackend("events.sh", [src === "privacy" ? "delete-privacy" : "delete", "" + ev.id])
    var all = root.sample.events || []
    var keep = []
    for (var i = 0; i < all.length; i++) {
      var e = all[i]
      if (e.id === ev.id && (e.src || "events") === src && e.ts === ev.ts) continue
      keep.push(e)
    }
    var s2 = {}
    for (var k in root.sample) s2[k] = root.sample[k]
    s2.events = keep
    root.sample = s2
    root.updateBadges()
    root.computeEvents()
    root.eventDetail = null
    missingNsTimer()
  }
  function setAlertPref(type, mode) { root.runBackend("alert-prefs.sh", ["set", type, mode]) }
  function setAlertsEnabled(on) { root.runBackend("alert-prefs.sh", ["set-enabled", on ? "on" : "off"]) }
  function setAlertProfile(p) {
    root.alertProfile = p
    root.runBackend("alert-prefs.sh", ["set-profile", p])
    root.refreshSoon()
  }
  function setAlertMode(type, mode) {
    var types = {}; var src = root.alertPrefs.types || {}
    for (var k in src) types[k] = src[k]
    types[type] = mode
    root.alertPrefs = ({ "enabled": root.alertPrefs.enabled, "types": types, "charts": root.alertPrefs.charts || {} })
    root.setAlertPref(type, mode)
    root.refreshSoon()
  }

  function setChartToggle(type, on) {
    var charts = {}; var src = root.alertPrefs.charts || {}
    for (var k in src) charts[k] = src[k]
    charts[type] = on
    root.alertPrefs = ({ "enabled": root.alertPrefs.enabled, "types": root.alertPrefs.types || {}, "charts": charts })
    root.runBackend("alert-prefs.sh", ["set-chart", type, on ? "on" : "off"])
    root.refreshSoon()
  }

  // Whether chart markers for an event kind are shown (defaults to shown).
  function chartShown(type) {
    if (!type) return true
    return (root.alertPrefs.charts || {})[type] !== false
  }

  // Normalized per-sensitivity notification mode: "toast" | "notify" | "none".
  // Handles legacy boolean prefs (true meant notify, but toast for new apps).
  function alertMode(type) {
    var v = (root.alertPrefs.types || {})[type]
    if (type === "App Activity" && v === undefined) return "notify"
    if (v === true) return type === "New App Launch" ? "toast" : "notify"
    if (v === false) return "none"
    if (v === "toast" || v === "notify" || v === "none") return v
    return "none"
  }

  // Event kind → alert sensitivity label (bell-badge gating).
  // Every kind the toast funnel knows is mapped so a "none" mode can silence
  // the bell for it; kinds without a mapping always count when alerts are on.
  function sensitivityForKind(kind) {
    var map = {
      "app_launch": "New App Launch",
      "app_exit": "App Exit",
      "mic_access": "Mic or Cam Access", "cam_access": "Mic or Cam Access", "permission": "Mic or Cam Access",
      "location_access": "Location Tracking",
      "unsigned_launch": "Unsigned App Launch", "unknown_app": "Unsigned App Launch", "publisher_block": "Unsigned App Launch",
      "suspicious_app": "New Suspicious App",
      "service_change": "Service Change",
      "service_launch": "New Service Launch",
      "app_update": "App Update"
    }
    return map[kind] || null
  }
  // Settings and event changes are written by short helper scripts; give them a
  // moment, then have the engine read the result.
  function refreshSoon() { refreshTimer.restart() }

  onSampleChanged: root.onSampleReceived()
  onSearchChanged: { root.selRow = -1; root.renderList() }
  onAppSearchChanged: root.renderApps()
  onActivityFilterChanged: root.renderApps()
  onShowDisabledOnlyChanged: root.renderApps()
  onProcSortChanged: { root.sortNow = true; root.renderList(); root.sortNow = false }
  onAppSortChanged: { root.sortNow = true; root.renderApps(); root.sortNow = false; appList.positionViewAtBeginning() }
  onEventSearchChanged: root.computeEvents()
  onEventFilterChanged: root.computeEvents()

  Process {
    id: statsProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.detailStatsBusy = false
        try {
          var parsed = JSON.parse(root.capText(text))
          root.detailStats = parsed && parsed.name ? parsed : null
        } catch (e) { root.detailStats = null }
      }
    }
  }
  Process {
    id: netProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.detailNetBusy = false
        try {
          var parsed = JSON.parse(root.capText(text))
          root.detailNet = parsed ? parsed : null
        } catch (e) { root.detailNet = null }
      }
    }
  }
  Process {
    id: procDetailProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.procDetailBusy = false
        try {
          var parsed = JSON.parse(root.capText(text))
          root.procDetail = (parsed && parsed.pids) ? parsed.pids : []
        } catch (e) { root.procDetail = [] }
      }
    }
  }
  Process {
    id: eventCtxProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.eventCtxBusy = false
        try {
          var parsed = JSON.parse(root.capText(text))
          root.eventCtx = (parsed && parsed.ok) ? parsed : null
        } catch (e) { root.eventCtx = null }
      }
    }
  }
  Process {
    id: barPrefsLoadProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var parsed = JSON.parse(root.capText(text))
          var old = Array.isArray(parsed)
          var p = old ? { stats: parsed } : (parsed || {})
          root.barPrefs = {
            stats: p.stats || ["cpu", "cputemp"], mode: p.mode === "none" ? "none" : "name",
            barShowBell: p.barShowBell !== false, showBuyButton: p.showBuyButton !== false,
            barClick: p.barClick === "window" ? "window" : "card", setupDone: p.setupDone === true
          }
          // Nothing saved yet means a fresh install.
          if (!old && !p.stats && !p.setupDone) root.needSetup = true
        } catch (e) {}
        root.barPrefsLoaded = true
      }
    }
  }
  Process {
    id: barPrefsSaveProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdinEnabled: true
    property string pending: ""
    onStarted: {
      if (barPrefsSaveProc.pending !== "") barPrefsSaveProc.write(barPrefsSaveProc.pending)
      barPrefsSaveProc.stdinEnabled = false
    }
    onExited: function(exitCode, exitStatus) {
      if (barPrefsSaveProc.stdinEnabled === false) barPrefsSaveProc.stdinEnabled = true
      barPrefsSaveProc.pending = ""
      root.barPrefsSaved()
    }
  }
  Process {
    id: metricsPrefsLoadProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var p = JSON.parse(root.capText(text))
          root.perProcNet = p.perProcNet !== false
        } catch (e) {}
      }
    }
  }
  Process {
    id: metricsPrefsSaveProc
    clearEnvironment: true
    environment: root.trustedEnv
    stdinEnabled: true
    property string pending: ""
    onStarted: {
      if (metricsPrefsSaveProc.pending !== "") metricsPrefsSaveProc.write(metricsPrefsSaveProc.pending)
      metricsPrefsSaveProc.stdinEnabled = false
    }
    onExited: function(exitCode, exitStatus) {
      if (metricsPrefsSaveProc.stdinEnabled === false) metricsPrefsSaveProc.stdinEnabled = true
      metricsPrefsSaveProc.pending = ""
    }
  }
  // One-shot helper processes (runBackend / appAction). Each instance
  // destroys itself once its command has exited. runBackend passes guiEnv:
  // some helpers launch a desktop file manager / focus a browser, which
  // needs the Wayland/X/runtime session variables.
  Component {
    id: oneShotProc
    Process {
      id: osp
      clearEnvironment: true
      property bool started: false
      onRunningChanged: {
        if (running) osp.started = true
        else if (osp.started) osp.destroy()
      }
    }
  }
  Timer { id: refreshTimer; interval: 600; onTriggered: root.ask("changed") }
  function missingNsTimer() { refreshTimer.restart() }

  onShowSystemThreadsChanged: root.renderApps()
  onDetailAppChanged: {
    root.loadStats(root.detailApp ? root.detailApp.name : "")
    root.loadNet(root.detailApp ? root.detailApp.name : "")
    root.loadProcDetail(root.detailApp ? root.detailApp.name : "")
  }
  onOpenChanged: {
    root.ask(root.open ? "window 1" : "window 0")
    if (root.open) {
      root.snaps = []
      root.activeTab = 0
      root.drillProcs = null
      root.search = ""
      root.loadBarPrefs()
      card.forceActiveFocus()
    } else {
      root.eventDetail = null
      root.detailApp = null
      root.rangeSummary = null
      root.helpOpen = false
    }
  }
  onActiveTabChanged: {
    if (root.compact && root.activeTab !== 0) root.setCompact(false)
    if (root.activeTab === 2) root.alertsSeenTs = Math.floor(Date.now() / 1000)
    if (root.activeTab === 3) root.eventSeenTs = Math.floor(Date.now() / 1000)
    if (root.activeTab === 1) root.renderApps()
    if (root.activeTab === 4) root.loadPerProcNet()
    if (root.activeTab === 5) root.ask("report")
    root.selRow = -1
    if (root.open) card.forceActiveFocus()
    root.updateBadges()
  }

  // ================================================================ UI
  // Scrim: themed dim wash behind the modal card; outside-click closes.
  Rectangle {
    anchors.fill: parent
    z: 0
    // Darker wash than the menu scrim so the card reads as a raised surface.
    color: Qt.rgba(0, 0, 0, 0.55)
    TapHandler {
      onTapped: root.open = false
    }
  }

  // Soft drop shadow under the card for depth.
  RectangularShadow {
    z: 0.5
    x: card.x
    y: card.y
    width: card.width
    height: card.height
    radius: card.radius
    offset.y: Style.space(14)
    blur: Style.space(56)
    spread: -Style.space(6)
    color: Qt.rgba(0, 0, 0, 0.55)
  }

  BorderSurface {
    id: card
    z: 1
    readonly property real freeW: root.width - root.insetLeft - root.insetRight
    readonly property real freeH: root.height - root.insetTop - root.insetBottom
    width: Math.min(root.compact ? Style.space(860) : Style.space(1100), freeW - Style.space(40))
    // Compact is one chart: a picker for which, a readout and the time range.
    // Same height on every tab, so switching tabs never moves the card.
    height: Math.min(root.compact ? Style.space(340) : Style.space(880), freeH - Style.space(40))
    x: Math.round(root.insetLeft + (freeW - width) / 2)
    y: Math.round(root.insetTop + (freeH - height) / 2)
    radius: Style.cornerRadius
    color: root.surface
    borderSpec: root.cardBorderSpec
    clip: true
    Behavior on height { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
    Behavior on width { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }

    // Consume clicks on the card body so they never reach the scrim. They also
    // take the keyboard back from a search field.
    MouseArea { anchors.fill: parent; onClicked: card.forceActiveFocus() }

    // Keys that a focused search field does not use arrive here as well, so
    // the arrows walk the list while typing.
    focus: true
    Keys.onPressed: function(e) { e.accepted = root.onKey(e) }

    ColumnLayout {
      id: bodyCol
      anchors.fill: parent
      spacing: 0

      // ==================== Top bar (PanelHero)
      Item {
        Layout.fillWidth: true
        Layout.preferredHeight: root.compact ? Style.space(48) : Style.space(64)

        PanelHero {
          id: headerHero
          visible: !root.compact
          anchors.left: parent.left
          anchors.leftMargin: Style.space(18)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(18)
          anchors.verticalCenter: parent.verticalCenter
          title: "OmaControl"
          // Uppercased meta line (letterSpacing comes from PanelHero) carries the
          // rotating tagline, so the header reads with the same rhythm as the
          // first-party Omarchy panels.
          meta: root.statusText
          foreground: root.fg
          fontFamily: root.contentFontFamily
          iconComponent: Component {
            Item {
              width: Style.space(34)
              height: Style.space(34)
              BorderSurface {
                anchors.fill: parent
                radius: Style.cornerRadius
                color: root.accentSoft
                borderSpec: Border.flat(Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.5), 1)
              }
              Text {
                anchors.centerIn: parent
                text: "\uf201"
                color: root.accent
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.title
              }
            }
          }
          trailingControl: Component {
            OMCPill {
              label: "\uf066" + (root.wideHeader ? "  " + root.tr("window.compact") : "")
              active: false
              onChosen: root.setCompact(true)
            }
          }
        }

        // Compact: which chart to show, and the way back to the full window.
        Row {
          visible: root.compact
          anchors.left: parent.left
          anchors.leftMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(4)
          Repeater {
            model: root.compact ? root.compactMetrics : []
            delegate: Rectangle {
              id: cChip
              required property var modelData
              readonly property bool on: root.selMetric === modelData
              width: cRow.implicitWidth + Style.space(20)
              height: Style.space(30)
              radius: height / 2
              color: cChip.on ? root.softColor(root.accent, 0.16) : cMa.containsMouse ? root.softColor(root.fg, 0.07) : "transparent"
              border.width: cChip.on ? 1 : 0
              border.color: root.softColor(root.accent, 0.5)
              Row {
                id: cRow
                anchors.centerIn: parent
                spacing: Style.space(6)
                Text { text: root.tr("metric." + cChip.modelData); color: cChip.on ? root.fg : root.dim1; font.family: root.contentFontFamily; font.pixelSize: Style.font.caption; font.bold: cChip.on }
                Text { text: root.liveText(cChip.modelData); color: cChip.on ? root.accent : root.dim2; font.family: root.contentFontFamily; font.pixelSize: Style.font.caption; font.features: ({ "tnum": 1 }) }
              }
              MouseArea { id: cMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.selMetric = cChip.modelData }
            }
          }
        }
        OMCPill {
          visible: root.compact
          anchors.right: parent.right
          anchors.rightMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          label: "\uf065  " + root.tr("window.expand")
          active: false
          onChosen: root.setCompact(false)
        }

        // Tabs live in the header (desktop-style) instead of a phone-like
        // bottom rail; icon-only when the window is narrow.
        Row {
          visible: !root.compact
          anchors.right: parent.right
          anchors.rightMargin: root.wideHeader ? Style.space(88) + compactFm.advanceWidth(root.tr("window.compact")) : Style.space(66)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          Repeater {
            model: root.tabs
            delegate: HeaderTab {
              required property var modelData
              iconOnly: root.titleW + root.tabsW + Style.space(66) > card.width
              iconText: modelData.icon
              label: root.tr("tab." + modelData.key)
              badge: modelData.id === 2 && root.alertBadge > 0 ? root.alertBadge
                   : modelData.id === 3 && root.eventBadge > 0 ? root.eventBadge : -1
              active: root.activeTab === modelData.id
              onChosen: root.activeTab = modelData.id
            }
          }
        }
      }

      PanelSeparator {
        Layout.fillWidth: true
        Layout.preferredHeight: 1
        foreground: root.fg
      }

      // ==================== Body (pages)
      Item {
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true

        // ---- Activity page
        Item {
          visible: root.activeTab === 0
          anchors.fill: parent
          // Tighter margins in compact: the card is only 224px tall and the
          // 16px inset costs the chart a third of its remaining height.
          anchors.margins: Style.space(root.compact ? 12 : 16)

          Row {
            id: metricRow
            visible: !root.compact
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: rangeRow.left
            anchors.rightMargin: Style.space(16)
            spacing: Style.space(10)
            readonly property real tileW: (width - spacing * 5) / 6
            function pick(m) {
              // A second click on the chosen tile opens its page.
              if (root.selMetric === m) {
                if (m === "procs") root.activeTab = 1
                else root.openHardware({ cpu: "cpu", mem: "mem", gpu: "gpu", disk: "storage", net: "network" }[m])
                return
              }
              root.selMetric = m
              if (root.rangeSummary) root.showRangePopup(root.rangeSummary.t1, root.rangeSummary.t2)
            }

            MetricTile { width: metricRow.tileW; label: root.tr("metric.cpu"); num: root.liveValue("cpu"); decimals: 1; unit: "%"; spark: root.tileSpark("cpu"); active: root.selMetric === "cpu"; onChosen: metricRow.pick("cpu") }
            MetricTile { width: metricRow.tileW; label: root.tr("metric.mem"); num: root.liveValue("mem"); decimals: 0; unit: "%"; spark: root.tileSpark("mem"); active: root.selMetric === "mem"; onChosen: metricRow.pick("mem") }
            MetricTile { width: metricRow.tileW; label: root.tr("metric.gpu"); num: root.liveValue("gpu"); decimals: 0; unit: "%"; spark: root.tileSpark("gpu"); active: root.selMetric === "gpu"; onChosen: metricRow.pick("gpu") }
            MetricTile { width: metricRow.tileW; label: root.tr("metric.procs"); num: root.liveValue("procs"); decimals: 0; unit: ""; spark: root.tileSpark("procs"); active: root.selMetric === "procs"; onChosen: metricRow.pick("procs") }
            MetricTile {
              width: metricRow.tileW; label: root.tr("metric.disk")
              readonly property var r: root.fmtRate((root.live.disk_r || 0) + (root.live.disk_w || 0))
              value: r.v; unit: r.u
              sub: "\u2193 " + root.fmtNet(root.live.disk_r) + "  \u2191 " + root.fmtNet(root.live.disk_w)
              spark: root.tileSpark("disk"); active: root.selMetric === "disk"; onChosen: metricRow.pick("disk")
            }
            MetricTile {
              width: metricRow.tileW; label: root.tr("metric.net")
              readonly property var r: root.fmtRate((root.live.net_rx_kbs || 0) + (root.live.net_tx_kbs || 0))
              value: r.v; unit: r.u
              sub: "\u2193 " + root.fmtNet(root.live.net_rx_kbs) + "  \u2191 " + root.fmtNet(root.live.net_tx_kbs)
              spark: root.tileSpark("net"); active: root.selMetric === "net"; onChosen: metricRow.pick("net")
            }
          }

          Row {
            id: rangeRow
            z: 90
            anchors.top: parent.top
            anchors.topMargin: root.compact ? 0 : Style.space(20)
            anchors.right: parent.right
            spacing: Style.space(6)

            RangePill { seconds: 900; active: root.chartWindow === 900; onChosen: root.chartWindow = 900 }
            RangePill { seconds: 3600; active: root.chartWindow === 3600; onChosen: root.chartWindow = 3600 }
            RangePill { seconds: 21600; active: root.chartWindow === 21600; onChosen: root.chartWindow = 21600 }
            RangePill { seconds: 86400; active: root.chartWindow === 86400; onChosen: root.chartWindow = 86400 }
            RangePill { seconds: 604800; active: root.chartWindow === 604800; onChosen: root.chartWindow = 604800 }
            RangePill { seconds: 2592000; active: root.chartWindow === 2592000; onChosen: root.chartWindow = 2592000 }
          }

          // Short hint with the full gesture list behind a "?" tooltip.
          Item {
            id: homeHint
            visible: !root.compact
            anchors.top: metricRow.bottom
            anchors.topMargin: Style.space(10)
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.space(18)
            z: 95
            // The state of the computer in one sentence.
            Row {
              id: healthLine
              readonly property var first: (root.live.insights || [])[0] || null
              visible: healthLine.first !== null
              anchors.left: parent.left
              anchors.leftMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(8)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: healthLine.first ? root.levelIcon(healthLine.first.level) : ""
                color: healthLine.first ? root.levelColor(healthLine.first.level) : root.ok
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.subtitle
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: healthLine.first ? root.insightTitle(healthLine.first) : ""
                color: root.fg
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }
              Text {
                readonly property int more: (root.live.insights || []).length - 1
                anchors.verticalCenter: parent.verticalCenter
                text: (more > 0 ? root.tr("health.more", [more]) : root.tr("health.open")) + "  \uf054"
                color: healthMa.containsMouse ? root.accent : root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
            }
            MouseArea {
              id: healthMa
              anchors.fill: healthLine
              visible: healthLine.visible
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.activeTab = 5
            }
            Row {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.tr("chart.hint")
                color: root.dim2
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
              Rectangle {
                id: helpDot
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(16); height: width; radius: width / 2
                color: helpMa.containsMouse ? root.softColor(root.accent, 0.2) : root.softColor(root.fg, 0.07)
                border.width: 1
                border.color: root.softColor(root.fg, 0.14)
                Text {
                  anchors.centerIn: parent
                  text: "?"
                  color: root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                MouseArea { id: helpMa; anchors.fill: parent; hoverEnabled: true }
              }
            }
            BorderSurface {
              visible: helpMa.containsMouse
              anchors.right: parent.right
              anchors.top: parent.bottom
              anchors.topMargin: Style.space(6)
              width: helpCol.implicitWidth + Style.space(24)
              height: helpCol.implicitHeight + Style.space(18)
              radius: Style.cornerRadius
              color: Commons.Color.tooltip.background
              borderSpec: root.tipBorderSpec
              Column {
                id: helpCol
                anchors.centerIn: parent
                spacing: Style.space(4)
                Repeater {
                  model: ["Drag a range \u2192 what used it (ranked by the selected tile)",
                          "Scroll \u2192 zoom   \u00b7   drag while zoomed \u2192 pan",
                          "Double-click \u2192 reset zoom",
                          "Click a point \u2192 processes at that moment"]
                  delegate: Text {
                    text: modelData
                    color: Commons.Color.tooltip.text
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
              }
            }
          }

          // Compact: the current reading, large.
          Row {
            visible: root.compact
            anchors.left: parent.left
            anchors.leftMargin: Style.space(4)
            anchors.verticalCenter: rangeRow.verticalCenter
            spacing: Style.space(10)
            Text { id: cBig; text: root.liveText(root.selMetric); color: root.fg; font.family: root.contentFontFamily; font.pixelSize: Style.font.title; font.bold: true; font.features: ({ "tnum": 1 }) }
            Text {
              anchors.baseline: cBig.baseline
              readonly property real t: root.selMetric === "cpu" ? root.live.cpu_temp || 0 : root.selMetric === "gpu" ? root.live.gpu_temp || 0 : 0
              text: t > 0 ? Math.round(t) + "°C"
                  : root.selMetric === "mem" ? Model.fmtMem(root.live.mem_used_mb)
                  : root.selMetric === "disk" ? "\u2193 " + root.fmtNet(root.live.disk_r) + "  \u2191 " + root.fmtNet(root.live.disk_w)
                  : root.selMetric === "net" ? "\u2193 " + root.fmtNet(root.live.net_rx_kbs) + "  \u2191 " + root.fmtNet(root.live.net_tx_kbs) : ""
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.features: ({ "tnum": 1 })
            }
          }

          HistoryGraph {
            id: graph
            anchors.top: root.compact ? rangeRow.bottom : homeHint.bottom
            anchors.topMargin: Style.space(8)
            // Flexible: the chart takes whatever height the fixed-size strips and
            // the fixed-height process list below it leave over. Anchored to
            // tempStrip.top, which is itself anchored downward, so the chain is
            // one-directional and cannot form an anchor loop.
            anchors.bottom: root.compact ? parent.bottom : tempStrip.top
            anchors.bottomMargin: root.compact ? 0 : Style.space(4)
            anchors.left: parent.left
            anchors.right: parent.right
            pts: root.chartPts
            lineColor: root.accent
            events: root.chartEvents
            dangerColor: root.urgent
            dangerThreshold: (root.selMetric === "procs" || root.selMetric === "net" || root.selMetric === "disk") ? -1 : 90
            maxValue: (root.selMetric === "procs" || root.selMetric === "net" || root.selMetric === "disk") ? -1 : 100
            unit: root.chartUnit
            windowSecs: root.chartWindow
            onDrilled: function(ts) {
              // Clicking near an event pin opens the full event-detail popup;
              // anywhere else keeps the process drill-down.
              var evs = root.chartEvents
              var best = null, bd = 60
              for (var i = 0; i < evs.length; i++) {
                var dd = Math.abs(evs[i].ts - ts)
                if (dd < bd) { bd = dd; best = evs[i] }
              }
              if (best) { root.setCompact(false); root.eventDetail = best; return }
              root.drillTs = ts
              root.drillProcs = root.topAt(ts, 20)
              if (!root.drillProcs.length) root.drillProcs = null
              root.setCompact(false)
            }
            onRangeSelected: function(t1, t2) {
              root.setCompact(false)
              root.showRangePopup(t1, t2)
            }
          }

          TemperatureStrip {
            id: tempStrip
            visible: !root.compact
            anchors.bottom: mini.top
            anchors.bottomMargin: Style.space(6)
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.space(46)
            pts: root.tempSeriesFor(root.chartWindow)
            domainStart: graph.domStart
            domainEnd: graph.domEnd
          }

          MiniOverview {
            id: mini
            visible: !root.compact
            anchors.bottom: pane.top
            anchors.bottomMargin: Style.space(8)
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.space(28)
            pts: root.chartPts
            graph: graph
          }

          Item {
            id: pane
            visible: !root.compact
            // Fixed height: exactly `procRowsVisible` rows plus the header chrome.
            // Anchored to the bottom of the column so the chart above absorbs the
            // remaining vertical space.
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: root.paneH

            Row {
              id: paneHeader
              z: 90
              anchors.bottom: paneTitle.top
              anchors.bottomMargin: Style.space(4)
              anchors.left: parent.left
              anchors.right: parent.right
              spacing: Style.space(8)

              Rectangle {
                width: parent.width - (root.drillProcs !== null ? Style.space(112) : 0) - Style.space(166)
                height: Style.space(30)
                radius: Style.space(12)
                color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.12)
                border.width: 1
                border.color: Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.4)
                Text {
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: "\uf002"
                  color: root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
                TextInput {
                  id: searchInput
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(28)
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  clip: true
                  selectByMouse: true
                  text: root.search
                  onTextChanged: root.search = text
                }
              }

              OMCPill {
                visible: root.drillProcs !== null
                width: Style.space(104)
                label: "\uf053  Live"
                active: false
                onChosen: root.drillProcs = null
              }
              SortMenu {
                visible: root.drillProcs === null
                options: root.sortOptions
                value: root.procSort
                onChosen: function(v) { root.procSort = v }
              }
            }

            Text {
              id: paneTitle
              anchors.bottom: procHeader.top
              anchors.bottomMargin: Style.space(6)
              anchors.left: parent.left
              anchors.right: parent.right
              text: root.drillProcs
                  ? (root.selMetric === "net"
                      ? "Network usage at " + root.fmtTime(root.drillTs) + " · ranked by transfer · click the chart elsewhere to change the moment"
                      : root.selMetric === "disk"
                        ? "Disk I/O at " + root.fmtTime(root.drillTs) + " · ranked by I/O · click the chart elsewhere to change the moment"
                        : "Processes at " + root.fmtTime(root.drillTs) + " · click the chart elsewhere to change the moment")
                  : "Running processes"
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }

            ColHeader {
              id: procHeader
              anchors.bottom: procList.top
              anchors.bottomMargin: Style.space(2)
              anchors.left: parent.left
              anchors.right: parent.right
              leftLabel: "PROCESS"
              midLabel: "TRUST"
            }

            ListView {
              id: procList
              anchors.bottom: parent.bottom
              anchors.left: parent.left
              anchors.right: parent.right
              // Fixed to `procRowsVisible` rows — the list no longer stretches to
              // fill leftover space, so it always shows a predictable number of
              // processes and scrolls for the rest.
              height: root.procListH
              clip: true
              spacing: root.procRowSpacing
              model: procRowModel
              currentIndex: root.activeTab === 0 ? root.selRow : -1
              highlight: SelectedRow {}
              highlightMoveDuration: 0
              highlightResizeDuration: 0
              HoverHandler { id: procHover }
              delegate: Item {
                id: procDel
                required property int index
                readonly property var m: root.procRows[index] || ({})
                readonly property bool child: procDel.m.child === true
                readonly property var a: procDel.child ? ({}) : procDel.m
                width: procList.width
                height: procDel.child ? Style.space(26) : root.procRowH
                ProcRow {
                  visible: !procDel.child
                  width: parent.width
                  name: procDel.a.name || ""
                  publisher: procDel.a.publisher || ""
                  desc: procDel.a.desc || ""
                  pid: Number(procDel.a.pid) || 0
                  cpu: procDel.a.cpu || 0
                  mem: procDel.a.mem || 0
                  io: procDel.a.io_kbs || 0
                  gpu: procDel.a.gpu || 0
                  ioKnown: procDel.a.io_ok !== false
                  memText: root.cellMem(procDel.a)
                  net: (procDel.a.nr !== undefined || procDel.a.nt !== undefined)
                      ? ((Number(procDel.a.nr) || 0) + (Number(procDel.a.nt) || 0)) : -1
                  verified: !!procDel.a.verified
                  perms: procDel.a.perms || []
                  instances: Number(procDel.a.instances) || 1
                  disabled: !!procDel.a.disabled
                  sparks: procDel.a.spark || []
                  pkg: procDel.a.pkg || ""
                  exe: procDel.a.exe || ""
                  onDetails: root.detailApp = procDel.a
                }
                Loader {
                  active: procDel.child
                  width: parent.width
                  sourceComponent: ChildRow { m: procDel.m }
                }
              }
            }
          }

          // ---- Dragged-range popup: aggregates the highlighted area for the
          // selected pill (CPU → top CPU apps, MEM → top memory apps, Net →
          // top transfer apps, etc.). Shown when the user drags a range on the
          // history graph; rebuilt live if a pill is switched while open.
          Item {
            id: rangePopup
            visible: root.rangeSummary !== null
            anchors.fill: parent
            z: 150

            MouseArea {
              anchors.fill: parent
              hoverEnabled: false
              onClicked: root.rangeSummary = null
            }

            RectangularShadow {
              anchors.fill: rpCard
              radius: rpCard.radius
              offset.y: Style.space(10)
              blur: Style.space(40)
              spread: -Style.space(4)
              color: Qt.rgba(0, 0, 0, 0.55)
            }

            Rectangle {
              id: rpCard
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(48), Style.space(420))
              height: rpCol.implicitHeight + Style.space(36)
              radius: Style.cornerRadius + Style.space(4)
              color: root.surface
              border.width: 1
              border.color: root.softColor(root.fg, 0.10)
              // Swallow clicks so only clicks outside the card close it.
              MouseArea { anchors.fill: parent }

              readonly property var rs: root.rangeSummary
              readonly property real topV: (rs && rs.rows.length) ? Math.max(0.0001, rs.rows[0].v) : 1

              Column {
                id: rpCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(18)
                spacing: Style.space(12)

                // Header: title + time range, close button.
                Item {
                  width: parent.width
                  height: rpTitle.implicitHeight + rpRange.implicitHeight + Style.space(3)
                  Text {
                    id: rpTitle
                    anchors.left: parent.left
                    anchors.right: rpClose.left
                    anchors.rightMargin: Style.space(8)
                    text: (rpCard.rs ? rpCard.rs.mlabel : "") + " in selected range"
                    color: root.fg
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                    elide: Text.ElideRight
                  }
                  Text {
                    id: rpRange
                    anchors.top: rpTitle.bottom
                    anchors.topMargin: Style.space(3)
                    anchors.left: parent.left
                    text: rpCard.rs
                        ? "\uf017  " + root.fmtTime(rpCard.rs.t1) + " – " + root.fmtTime(rpCard.rs.t2)
                          + "  ·  " + (rpCard.rs.hours ? "hourly totals"
                            : rpCard.rs.nsnap + " minute sample" + (rpCard.rs.nsnap === 1 ? "" : "s"))
                        : ""
                    color: root.dim1
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                    font.features: { "tnum": 1 }
                  }
                  Rectangle {
                    id: rpClose
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.topMargin: -Style.space(4)
                    width: Style.space(26); height: width; radius: width / 2
                    color: rpCloseMa.containsMouse ? root.softColor(root.fg, 0.10) : "transparent"
                    Text {
                      anchors.centerIn: parent
                      text: "\uf00d"
                      color: rpCloseMa.containsMouse ? root.fg : root.dim1
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.body
                    }
                    MouseArea {
                      id: rpCloseMa
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.rangeSummary = null
                    }
                  }
                }

                // Device peak / average tiles.
                Row {
                  id: rpTiles
                  width: parent.width
                  spacing: Style.space(8)
                  visible: !!(rpCard.rs && rpCard.rs.devPeak !== null)
                  Repeater {
                    model: rpCard.rs && rpCard.rs.devPeak !== null ? [
                      { k: "DEVICE PEAK", v: root.fmtRangePeak(rpCard.rs.metric, rpCard.rs.devPeak), sub: rpCard.rs.peakAt ? "at " + rpCard.rs.peakAt : "" },
                      { k: "AVERAGE", v: root.fmtRangeVal(rpCard.rs.metric, rpCard.rs.devAvg), sub: "over the range" }
                    ] : []
                    delegate: Rectangle {
                      width: (rpTiles.width - rpTiles.spacing) / 2
                      height: Style.space(60)
                      radius: Style.cornerRadius
                      color: root.softColor(root.fg, 0.035)
                      border.width: 1
                      border.color: root.softColor(root.fg, 0.07)
                      Column {
                        anchors.left: parent.left
                        anchors.leftMargin: Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(2)
                        Text {
                          text: modelData.k
                          color: root.dim2
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.caption * 0.9
                          font.letterSpacing: 1
                          font.bold: true
                        }
                        Text {
                          text: modelData.v
                          color: root.fg
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.title * 1.1
                          font.bold: true
                          font.features: { "tnum": 1 }
                        }
                        Text {
                          visible: modelData.sub !== ""
                          text: modelData.sub
                          color: root.dim2
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.caption * 0.9
                          font.features: { "tnum": 1 }
                        }
                      }
                    }
                  }
                }

                Text {
                  width: parent.width
                  wrapMode: Text.Wrap
                  visible: !!(rpCard.rs
                           && (rpCard.rs.metric === "net" || rpCard.rs.metric === "disk")
                           && rpCard.rs.nsnapData < rpCard.rs.nsnap)
                  text: rpCard.rs
                      ? "Per-app " + (rpCard.rs.metric === "net" ? "network" : "disk I/O")
                        + " data in " + rpCard.rs.nsnapData + " of " + rpCard.rs.nsnap + " minute sample"
                        + (rpCard.rs.nsnap === 1 ? "" : "s")
                      : ""
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }

                // Ranked apps: icon, name, value, and a bar scaled to the top app.
                Column {
                  width: parent.width
                  spacing: Style.space(2)
                  visible: !!(rpCard.rs && rpCard.rs.rows.length > 0)
                  Item {
                    width: parent.width
                    height: Style.space(20)
                    Text {
                      anchors.left: parent.left
                      anchors.verticalCenter: parent.verticalCenter
                      text: "TOP APPS"
                      color: root.dim2
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.caption * 0.9
                      font.letterSpacing: 1
                      font.bold: true
                    }
                    Text {
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      text: "AVG"
                      color: root.dim2
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.caption * 0.9
                      font.letterSpacing: 1
                      font.bold: true
                    }
                  }
                  Repeater {
                    model: rpCard.rs ? rpCard.rs.rows : []
                    delegate: Item {
                      width: rpCol.width
                      height: Style.space(30)
                      AppIcon {
                        id: rpIcon
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        width: Style.space(20)
                        name: modelData.name || ""
                      }
                      Text {
                        id: rpVal
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: Style.space(4)
                        text: rpCard.rs
                            ? (rpCard.rs.metric === "net"
                                ? (rpCard.rs.hours ? Model.fmtRate(modelData.v) : Model.fmtRateShort(modelData.srx) + "↓  " + Model.fmtRateShort(modelData.stx) + "↑")
                                : root.fmtRangeVal(rpCard.rs.metric, modelData.v))
                            : ""
                        color: index === 0 ? root.fg : root.dim1
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: index === 0
                        font.features: { "tnum": 1 }
                      }
                      Text {
                        anchors.left: rpIcon.right
                        anchors.leftMargin: Style.space(10)
                        anchors.right: rpVal.left
                        anchors.rightMargin: Style.space(8)
                        anchors.top: parent.top
                        anchors.topMargin: Style.space(4)
                        textFormat: Text.PlainText
                        text: modelData.pretty
                        color: root.fg
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                      }
                      // Share bar
                      Rectangle {
                        id: rpTrack
                        anchors.left: rpIcon.right
                        anchors.leftMargin: Style.space(10)
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: Style.space(4)
                        height: Style.space(3)
                        radius: height / 2
                        color: root.softColor(root.fg, 0.06)
                        Rectangle {
                          height: parent.height
                          radius: height / 2
                          width: Math.max(height, parent.width * Math.min(1, modelData.v / rpCard.topV))
                          color: root.accent
                          opacity: index === 0 ? 1 : 0.65
                        }
                      }
                    }
                  }
                }

                Text {
                  width: parent.width
                  wrapMode: Text.Wrap
                  visible: !!(rpCard.rs && rpCard.rs.rows.length === 0)
                  text: rpCard.rs
                      ? (rpCard.rs.nsnap === 0
                          ? "Nothing was recorded per app in this range."
                          : rpCard.rs.nsnapData === 0 && (rpCard.rs.metric === "net" || rpCard.rs.metric === "disk")
                              ? "No per-app " + (rpCard.rs.metric === "net" ? "network" : "disk I/O")
                                + " data in these minutes yet."
                              : "No per-process data for this range.")
                      : ""
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }

                Rectangle { width: parent.width; height: 1; color: root.softColor(root.fg, 0.07) }

                Text {
                  width: parent.width
                  horizontalAlignment: Text.AlignHCenter
                  elide: Text.ElideRight
                  text: "Esc to close  ·  drag again for a new range"
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption * 0.9
                }
              }
            }
          }
        }

        // ---- Apps page
        Item {
          visible: root.activeTab === 1
          anchors.fill: parent
          anchors.margins: Style.space(16)

          Row {
            z: 90
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            spacing: Style.space(8)

            Rectangle {
              width: parent.width - Style.space(516)
              height: Style.space(30)
              radius: Style.space(12)
              color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.12)
              border.width: 1
              border.color: Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.4)
              Text {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                text: "\uf002"
                color: root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
              TextInput {
                id: appSearchInput
                anchors.left: parent.left
                anchors.leftMargin: Style.space(28)
                anchors.right: parent.right
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                color: root.fg
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.body
                clip: true
                selectByMouse: true
                onTextChanged: root.appSearch = text
              }
            }

            SortMenu {
              options: root.sortOptions
              value: root.appSort
              onChosen: function(v) { root.appSort = v }
            }

            OMCPill { label: "Running"; active: root.activityFilter === "running"; onChosen: root.activityFilter = "running" }
            OMCPill { label: "Not running"; active: root.activityFilter === "not"; onChosen: root.activityFilter = "not" }
            OMCPill { label: "All"; active: root.activityFilter === "all"; onChosen: root.activityFilter = "all" }
            OMCPill { label: "Disabled"; active: root.showDisabledOnly; onChosen: root.showDisabledOnly = !root.showDisabledOnly }
          }

          Row {
            id: appsTitle
            anchors.top: parent.top
            anchors.topMargin: Style.space(38)
            anchors.left: parent.left
            spacing: Style.space(6)
            Text {
              text: (root.filteredApps || []).length + " apps"
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
            // Kernel threads are hidden by default; one click brings them back.
            Text {
              visible: root.hiddenSystemCount > 0 || root.showSystemThreads
              text: "\u00b7"
              color: root.dim2
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
            Text {
              visible: root.hiddenSystemCount > 0 || root.showSystemThreads
              text: root.showSystemThreads ? "Hide system threads"
                                           : root.hiddenSystemCount + " system threads hidden \u2014 show"
              color: sysLinkMa.containsMouse ? root.accent : root.softColor(root.accent, 0.8)
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.underline: sysLinkMa.containsMouse
              MouseArea {
                id: sysLinkMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.showSystemThreads = !root.showSystemThreads
              }
            }
          }

          ColHeader {
            id: appHeader
            anchors.top: appsTitle.bottom
            anchors.topMargin: Style.space(6)
            anchors.left: parent.left
            anchors.right: parent.right
            leftLabel: "APP"
            midLabel: "TRUST"
          }

          ListView {
            id: appList
            anchors.top: appHeader.bottom
            anchors.topMargin: Style.space(2)
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            clip: true
            spacing: Style.space(4)
            model: appRowModel
            currentIndex: root.activeTab === 1 ? root.selRow : -1
            highlight: SelectedRow {}
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            HoverHandler { id: appHover }
            delegate: Item {
              id: appDel
              required property int index
              readonly property var m: root.appRows[index] || ({})
              readonly property bool child: appDel.m.child === true
              width: appList.width
              height: appDel.child ? Style.space(26) : appDelRow.implicitHeight
              AppRow {
                id: appDelRow
                visible: !appDel.child
                width: parent.width
                app: appDel.child ? ({}) : appDel.m
                onDetails: root.detailApp = appDel.m
                onKill: function(name) { root.appAction("kill", name) }
                onDisable: function(name) { root.disableApp(name) }
                onEnable: function(name) { root.enableApp(name) }
              }
              Loader {
                active: appDel.child
                width: parent.width
                sourceComponent: ChildRow { m: appDel.m }
              }
            }
          }
        }

        // ---- Alerts page
        // One row per event type: how it notifies (segmented Toast / Notify /
        // Off) and whether it pins a marker on the history chart (switch).
        Item {
          id: alertsPage
          visible: root.activeTab === 2
          anchors.fill: parent
          anchors.margins: Style.space(20)
          readonly property real contentH: alertsHead.height + Style.space(16) + alertsTable.implicitHeight

          Item {
            id: alertsHead
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.space(44)
            Column {
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Text {
                text: "Notifications"
                color: root.fg
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.subtitle
                font.bold: true
              }
              Text {
                text: "Toast pops up now · Notify adds a dot on Events · Off only logs it"
                color: root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
            }
            Row {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(10)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.alertPrefs.enabled !== false ? "All alerts on" : "All alerts off"
                color: root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
              OMCSwitch {
                anchors.verticalCenter: parent.verticalCenter
                checked: root.alertPrefs.enabled !== false
                onToggled: function(on) {
                  root.alertPrefs = ({ "enabled": on, "types": root.alertPrefs.types || {}, "charts": root.alertPrefs.charts || {} })
                  root.setAlertsEnabled(on)
                  root.refreshSoon()
                }
              }
            }
          }

          BorderSurface {
            id: alertsTable
            anchors.top: alertsHead.bottom
            anchors.topMargin: Style.space(16)
            anchors.left: parent.left
            anchors.right: parent.right
            implicitHeight: alertsCol.implicitHeight
            height: implicitHeight
            radius: Style.cornerRadius
            color: root.softColor(root.fg, 0.025)
            borderSpec: Border.flat(root.softColor(root.fg, 0.08), 1)
            opacity: root.alertPrefs.enabled !== false ? 1 : 0.45
            Behavior on opacity { NumberAnimation { duration: Style.duration(150) } }

            Column {
              id: alertsCol
              width: parent.width

              // Column headings
              Item {
                width: parent.width
                height: Style.space(34)
                Text {
                  anchors.left: parent.left; anchors.leftMargin: Style.space(16)
                  anchors.verticalCenter: parent.verticalCenter
                  text: "EVENT"
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 1
                }
                Text {
                  anchors.right: parent.right; anchors.rightMargin: Style.space(16) + Style.space(70) + Style.space(24)
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(246)
                  text: "NOTIFY"
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 1
                }
                Text {
                  anchors.right: parent.right; anchors.rightMargin: Style.space(16)
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(70)
                  horizontalAlignment: Text.AlignRight
                  text: "CHART"
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 1
                }
              }

              Repeater {
                model: root.alertTypes
                delegate: Item {
                  id: alRow
                  width: alertsCol.width
                  height: Style.space(52)
                  property bool hovered: alRowMa.containsMouse
                  Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left; anchors.leftMargin: Style.space(16)
                    anchors.right: parent.right; anchors.rightMargin: Style.space(16)
                    height: 1
                    color: root.softColor(root.fg, 0.06)
                  }
                  Rectangle {
                    anchors.fill: parent
                    color: alRow.hovered ? root.softColor(root.fg, 0.03) : "transparent"
                  }
                  MouseArea { id: alRowMa; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }
                  Column {
                    anchors.left: parent.left; anchors.leftMargin: Style.space(16)
                    anchors.right: alSeg.left; anchors.rightMargin: Style.space(16)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)
                    Text {
                      width: parent.width
                      elide: Text.ElideRight
                      text: modelData
                      color: root.fg
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.body
                    }
                    Text {
                      width: parent.width
                      elide: Text.ElideRight
                      text: root.alertTypeDesc[modelData] || ""
                      color: root.dim2
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                  OMCSegmented {
                    id: alSeg
                    anchors.right: alChart.left
                    anchors.rightMargin: Style.space(24)
                    anchors.verticalCenter: parent.verticalCenter
                    segWidth: Style.space(82)
                    options: [{ key: "toast", label: "Toast" }, { key: "notify", label: "Notify" }, { key: "none", label: "Off" }]
                    value: root.alertMode(modelData)
                    onChosen: function(k) { root.setAlertMode(modelData, k) }
                  }
                  Item {
                    id: alChart
                    anchors.right: parent.right; anchors.rightMargin: Style.space(16)
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(70)
                    height: Style.space(22)
                    OMCSwitch {
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      checked: root.chartShown(modelData)
                      onToggled: function(on) { root.setChartToggle(modelData, on) }
                    }
                  }
                }
              }
            }
          }
        }

        // ---- Events page
        Item {
          visible: root.activeTab === 3
          anchors.fill: parent
          anchors.margins: Style.space(16)

          Row {
            anchors.top: parent.top
            anchors.left: parent.left
            spacing: Style.space(8)
            OMCPill { label: "All"; active: root.eventFilter === "all"; onChosen: root.eventFilter = "all" }
            OMCPill { label: "Launches"; active: root.eventFilter === "new_app"; onChosen: root.eventFilter = "new_app" }
            OMCPill { label: "Exits"; active: root.eventFilter === "exit"; onChosen: root.eventFilter = "exit" }
            OMCPill { label: "Spikes"; active: root.eventFilter === "spike"; onChosen: root.eventFilter = "spike" }
            OMCPill { label: "Permissions"; active: root.eventFilter === "permission"; onChosen: root.eventFilter = "permission" }
            OMCPill { label: "Security"; active: root.eventFilter === "security"; onChosen: root.eventFilter = "security" }
            OMCPill { label: "System"; active: root.eventFilter === "system"; onChosen: root.eventFilter = "system" }
            OMCPill { label: "User"; active: root.eventFilter === "user"; onChosen: root.eventFilter = "user" }
          }

          // List actions sit on the right, unfilled, so they never read as
          // another filter (and size to their text instead of being clipped).
          Row {
            anchors.top: parent.top
            anchors.right: parent.right
            spacing: Style.space(4)
            OMCPill {
              visible: root.eventBadge > 0
              label: "\uf00c  Mark all read"
              active: false
              onChosen: { root.markAllEventsRead(); root.eventBadge = 0; root.computeEvents() }
            }
            OMCPill {
              label: "\uf00d  Clear"
              active: false
              onChosen: { root.clearEvents() }
            }
          }

          Rectangle {
            id: eventSearchBar
            anchors.top: parent.top
            anchors.topMargin: Style.space(38)
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.space(26)
            radius: Style.space(12)
            color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.12)
            border.width: 1
            border.color: Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.4)
            Text {
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: "\uf002"
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
            TextInput {
              id: eventSearchInput
              anchors.left: parent.left
              anchors.leftMargin: Style.space(28)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              color: root.fg
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.body
              clip: true
              selectByMouse: true
              onTextChanged: root.eventSearch = text
            }
          }

          Text {
            id: eventsTitle
            anchors.top: eventSearchBar.bottom
            anchors.topMargin: Style.space(4)
            anchors.left: parent.left
            anchors.right: parent.right
            text: "Persistent history · click any row for full details and actions"
            color: root.dim1
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          ListView {
            id: eventList
            anchors.top: eventsTitle.bottom
            anchors.topMargin: Style.space(6)
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            clip: true
            spacing: Style.space(4)
            model: root.filteredEvents
            currentIndex: root.activeTab === 3 ? root.selRow : -1
            highlight: SelectedRow {}
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            delegate: EventRow {
              width: eventList.width
              event: modelData
              onMarkRead: function(id) { root.markEventRead(id) }
              onKill: function(name) { root.appAction("kill", name) }
              onDisable: function(name) { root.disableApp(name) }
              onEnable: function(name) { root.enableApp(name) }
              onDetails: function(ev) {
                root.eventDetail = ev
                if (!ev.read) root.markEventRead(ev.id)
              }
            }
          }

          Text {
            anchors.fill: eventList
            visible: (root.filteredEvents || []).length === 0
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: "\uf0c3\n\nNo events match — try a different filter or clear the search"
            color: root.dim2
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.body
            lineHeight: 1.4
          }
        }

        // ---- Settings page (bar icon stats)
        Item {
          visible: root.activeTab === 4
          anchors.fill: parent
          anchors.margins: Style.space(16)

          Flickable {
            id: settingsFlick
            anchors.fill: parent
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentHeight: settingsCol.implicitHeight
            interactive: settingsCol.implicitHeight > settingsFlick.height

            Column {
              id: settingsCol
              width: settingsFlick.width
              spacing: Style.space(10)

            PanelSectionHeader {
              text: root.tr("settings.engine").toUpperCase()
              foreground: root.fg
              fontFamily: root.contentFontFamily
            }
            Row {
              spacing: Style.space(20)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                readonly property var me: root.live.self || ({})
                text: root.tr("settings.cost", [Commons.I18n.formatNumber(me.cpu_core_pct || 0, 1), Math.round(me.rss_mb || 0)])
                color: root.fg
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.tr("settings.setup")
                color: setupMa.containsMouse ? root.accent : root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.underline: true
                MouseArea { id: setupMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.needSetup = true }
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.tr("settings.keys")
                color: keysMa.containsMouse ? root.accent : root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.underline: true
                MouseArea { id: keysMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.helpOpen = true }
              }
            }
            Row {
              spacing: Style.space(10)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.tr("settings.click")
                color: root.fg
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
              }
              OMCSegmented {
                anchors.verticalCenter: parent.verticalCenter
                segWidth: Style.space(110)
                options: [{ key: "card", label: root.tr("settings.click.card") }, { key: "window", label: root.tr("settings.click.window") }]
                value: root.barPrefs.barClick || "card"
                onChosen: function(v) { root.setBarClick(v) }
              }
            }
            PanelSeparator { width: parent.width; foreground: root.fg }

            PanelSectionHeader {
              text: "BAR ICON STATS"
              foreground: root.fg
              fontFamily: root.contentFontFamily
            }

            Text {
              width: parent.width
              wrapMode: Text.WordWrap
              text: "Choose which stats appear in the OmaControl bar icon. Selection order matches the bar label order."
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }

            Row {
              spacing: Style.space(6)
              Text {
                text: "Show as:"
                color: root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                anchors.verticalCenter: parent.verticalCenter
              }
              OMCSegmented {
                id: barModeGroup
                anchors.verticalCenter: parent.verticalCenter
                segWidth: Style.space(72)
                options: [{ key: "name", label: "Name" }, { key: "none", label: "None" }]
                value: root.barPrefs.mode === "none" ? "none" : "name"
                onChosen: function(v) { root.setBarPrefMode(v) }
              }
            }

            Rectangle {
              width: parent.width
              height: Style.space(36)
              radius: Style.space(12)
              color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.07)
              Row {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(8)
                Text {
                  text: "Preview:"
                  color: root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  text: "\uf0c8  " + root.barPrefPreview()
                  color: root.accent
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  anchors.verticalCenter: parent.verticalCenter
                  elide: Text.ElideRight
                }
              }
            }

            // Compact toggle chips; a selected chip shows its position in the
            // bar label (selection order = label order).
            Flow {
              width: parent.width
              spacing: Style.space(8)
              Repeater {
                model: Model.barStatsCatalog()
                delegate: Item {
                  id: chip
                  readonly property bool on: root.isBarPref(modelData.id)
                  readonly property int order: ((root.barPrefs.stats || []).indexOf(modelData.id)) + 1
                  width: chipRow.implicitWidth + Style.space(22)
                  height: Style.space(30)
                  Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: chip.on ? root.softColor(root.accent, 0.16)
                         : (tileHover.containsMouse ? root.softColor(root.fg, 0.07) : root.softColor(root.fg, 0.035))
                    border.width: 1
                    border.color: chip.on ? root.softColor(root.accent, 0.5) : root.softColor(root.fg, 0.09)
                    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
                  }
                  Row {
                    id: chipRow
                    anchors.centerIn: parent
                    spacing: Style.space(7)
                    Rectangle {
                      visible: chip.on
                      anchors.verticalCenter: parent.verticalCenter
                      width: Style.space(16); height: width; radius: width / 2
                      color: root.accent
                      Text {
                        anchors.centerIn: parent
                        text: chip.order
                        color: root.onAccent
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                      }
                    }
                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      text: modelData.label
                      color: chip.on ? root.fg : root.dim1
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.caption
                      font.bold: chip.on
                    }
                  }
                  MouseArea {
                    id: tileHover
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleBarPref(modelData.id)
                  }
                }
              }
            }

            Text {
              text: "Reset to default"
              color: resetPrefsArea.containsMouse ? root.urgent : root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.underline: resetPrefsArea.containsMouse
              MouseArea {
                id: resetPrefsArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.resetBarPrefs()
              }
            }

            Rectangle {
              width: parent.width
              height: Style.space(46)
              radius: Style.cornerRadius
              color: root.softColor(root.fg, 0.03)
              border.width: 1
              border.color: root.softColor(root.fg, 0.07)
              Row {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(8)
                Text {
                  text: "\uf0f3"
                  color: root.barPrefs.barShowBell !== false ? root.accent : root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  width: parent.width - Style.space(76)
                  elide: Text.ElideRight
                  text: "Show unread bell badge in the top bar"
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }
                OMCSwitch {
                  anchors.verticalCenter: parent.verticalCenter
                  checked: root.barPrefs.barShowBell !== false
                  onToggled: function(on) { root.setBarShowBell(on) }
                }
              }
            }

            Rectangle {
              width: parent.width
              height: Style.space(46)
              radius: Style.cornerRadius
              color: root.softColor(root.fg, 0.03)
              border.width: 1
              border.color: root.softColor(root.fg, 0.07)
              Row {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(8)
                Text {
                  text: "\uf0ac"
                  color: root.perProcNet ? root.accent : root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  width: parent.width - Style.space(76)
                  elide: Text.ElideRight
                  text: "Per-process network attribution in charts"
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }
                OMCSwitch {
                  anchors.verticalCenter: parent.verticalCenter
                  checked: root.perProcNet
                  onToggled: function(on) { root.setPerProcNet(on) }
                }
              }
            }

            Text {
              width: parent.width
              text: "Saved to barstats.json — the bar icon updates automatically. Stats with no live value are hidden."
              color: root.dim2
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }

            // ---- Alert sensitivity: profile + resolved thresholds, shared
            // with the collector (sustained alerts) and the bar bell.
            PanelSeparator {
              width: parent.width
              foreground: root.fg
            }

            PanelSectionHeader {
              text: "ALERT SENSITIVITY"
              foreground: root.fg
              fontFamily: root.contentFontFamily
            }

            Text {
              width: parent.width
              wrapMode: Text.WordWrap
              text: "A profile sets every resource alert threshold at once (CPU, memory, GPU, temperatures, runaway processes, hysteresis window). Fine-tune any value from the CLI: omcontrol alert-prefs set-threshold <metric> <value>."
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }

            Row {
              spacing: Style.space(6)
              component SensPill: Rectangle {
                id: spp
                property bool active: false
                property string label: ""
                property var action: null
                width: sensPillText.implicitWidth + Style.space(20)
                height: Style.space(28)
                radius: Style.space(12)
                border.width: 1
                border.color: spp.active ? root.accent : root.dim1
                color: (sensPillArea.containsMouse || spp.active) ? root.accentSoft : "transparent"
                Text {
                  id: sensPillText
                  anchors.centerIn: parent
                  text: spp.label
                  color: spp.active ? root.accent : root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                MouseArea {
                  id: sensPillArea
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: if (spp.action) spp.action()
                }
              }
              OMCSegmented {
                segWidth: Style.space(84)
                options: [{ key: "mild", label: "Mild" }, { key: "medium", label: "Medium" }, { key: "severe", label: "Severe" }]
                value: root.alertProfile
                onChosen: function(k) { root.setAlertProfile(k) }
              }
            }

            Flow {
              visible: Object.keys(root.alertThresholds).length > 0
              width: parent.width
              spacing: Style.space(6)
              Repeater {
                model: ["cpu_pct", "mem_pct", "gpu_pct", "cpu_temp", "gpu_temp", "proc_cpu_pct", "proc_mem_pct", "hold"]
                delegate: Rectangle {
                  width: chipText.implicitWidth + Style.space(14)
                  height: Style.space(24)
                  radius: Style.space(12)
                  color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.07)
                  Text {
                    id: chipText
                    anchors.centerIn: parent
                    text: modelData + " " + String(root.alertThresholds[modelData] != null
                        ? Math.round(root.alertThresholds[modelData]) : "--")
                    color: root.dim1
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
              }
            }

            // ---- Support / Buy Me a Coffee (same pattern as the mouse &
            // keybind settings plugin; hidden via the toggle below).
            PanelSeparator {
              width: parent.width
              foreground: root.fg
            }

            PanelSectionHeader {
              text: "SUPPORT"
              foreground: root.fg
              fontFamily: root.contentFontFamily
            }

            Rectangle {
              visible: root.barPrefs.showBuyButton !== false
              width: parent.width
              height: Style.space(50)
              radius: Style.space(12)
              color: donateRowHover.containsMouse ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.14) : Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.07)
              Row {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(8)
                Image {
                  id: kofiImage
                  visible: kofiImage.status !== Image.Error
                  width: 143
                  height: 36
                  anchors.verticalCenter: parent.verticalCenter
                  sourceSize.height: 72
                  fillMode: Image.PreserveAspectFit
                  smooth: true
                  mipmap: true
                  source: "https://storage.ko-fi.com/cdn/kofi5.png?v=6"
                }
                Rectangle {
                  visible: kofiImage.status === Image.Error || kofiImage.status === Image.Null || kofiImage.status === Image.Loading
                  width: 143
                  height: 36
                  radius: Style.space(12)
                  color: "transparent"
                  border.width: 1
                  border.color: root.dim1
                  Text {
                    anchors.centerIn: parent
                    text: "☕ Buy Me a Coffee"
                    color: "#FF813F"
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                }
                Text {
                  width: parent.width - Style.space(180)
                  elide: Text.ElideRight
                  text: "Donate a coffee to support OmaControl"
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
              MouseArea {
                id: donateRowHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openBuyMeACoffee()
              }
            }

            Rectangle {
              width: parent.width
              height: Style.space(46)
              radius: Style.cornerRadius
              color: root.softColor(root.fg, 0.03)
              border.width: 1
              border.color: root.softColor(root.fg, 0.07)
              Row {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(8)
                Text {
                  text: "\uf0f4"
                  color: root.barPrefs.showBuyButton !== false ? root.accent : root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  width: parent.width - Style.space(76)
                  elide: Text.ElideRight
                  text: "Show the Buy Me a Coffee button"
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }
                OMCSwitch {
                  anchors.verticalCenter: parent.verticalCenter
                  checked: root.barPrefs.showBuyButton !== false
                  onToggled: function(on) { root.setShowBuyButton(on) }
                }
              }
            }
            }
          }
        }

        Loader {
          anchors.fill: parent
          anchors.margins: Style.space(16)
          active: root.open && root.activeTab === 5
          sourceComponent: InsightsPage { app: root }
        }
        Loader {
          anchors.fill: parent
          anchors.margins: Style.space(16)
          active: root.open && root.activeTab === 6
          sourceComponent: HardwarePage { app: root }
        }
      }

      PanelSeparator {
        Layout.fillWidth: true
        Layout.preferredHeight: 1
        foreground: root.fg
      }

    }
  }

  // ==================== App Details side panel + Disable confirm (overlays on the card)
  DetailsPanel {
    id: detailsPanel
    visible: root.detailApp != null
    app: root.detailApp
    stats: root.detailStats
    statsBusy: root.detailStatsBusy
    netInfo: root.detailNet
    netBusy: root.detailNetBusy
    z: 60
    // Content-sized rather than stretched top-to-bottom: anchoring both edges
    // left a large dead gap above the buttons whenever the content was shorter
    // than the card (which is most of the time). Now the panel grows to fit its
    // content and is capped by maxPanelHeight; it only scrolls when it hits
    // that cap.
    anchors.top: card.top
    anchors.topMargin: (root.compact ? Style.space(48) : Style.space(64)) + Style.space(16)
    anchors.left: card.left
    anchors.leftMargin: Style.space(16)
    width: Style.space(480)
    maxPanelHeight: card.height - (root.compact ? Style.space(48) : Style.space(64)) - Style.space(32)
    onClose: root.detailApp = null
    onKill: function(name) { root.appAction("kill", name); root.detailApp = null }
    onDisable: function(name) { root.confirmedDisable(name) }
    onEnable: function(name) { root.enableApp(name) }
  }

  Loader {
    z: 70
    anchors.fill: card
    active: root.open && root.helpOpen
    sourceComponent: KeysHelp { app: root }
  }
  Loader {
    z: 71
    anchors.fill: card
    active: root.open && root.needSetup
    sourceComponent: SetupCard { app: root; catalog: Model.barStatsCatalog() }
  }

  ConfirmBar {
    id: confirmBar
    z: 61
    anchors.left: card.left
    anchors.leftMargin: Style.space(16)
    anchors.right: card.right
    anchors.rightMargin: Style.space(16)
    anchors.bottom: card.bottom
    anchors.bottomMargin: root.compact ? Style.space(8) : Style.space(84)
    onYes: function(name) {
      root.appAction("disable", name)
      root.detailApp = null
    }
    onNo: {}
  }

  // ==================== Event details modal (one click from an Events row)
  EventDetailPanel {
    id: eventDetailPanel
    visible: root.eventDetail != null
    event: root.eventDetail
    z: 63
    anchors.fill: card
    onEventChanged: {
      if (root.eventDetail) root.loadEventContext(root.eventDetail)
      else root.eventCtx = null
    }
    onClose: root.eventDetail = null
    onKill: function(name) { root.appAction("kill", name); root.eventDetail = null }
    onDisable: function(name) { root.disableApp(name); root.eventDetail = null }
    onEnable: function(name) { root.enableApp(name); root.eventDetail = null }
  }

  // Shared rounded-pill: used by the Activity MET selectors (label + optional
  // live value), the Apps filter row and the Alerts config chips — one shape
  // everywhere. A BorderSurface so the border tracks the theme, with hover
  // feedback and a luminance-aware label color (white only when the fill is
  // actually dark, so a light accent on a light theme stays legible).
  component OMCPill: BorderSurface {
    id: pill
    property bool active: false
    property string label: ""
    property string value: ""
    property color pillColor: root.accent
    property bool hovered: false
    signal chosen()
    radius: height / 2
    // Uniform height now that the hero sizing is gone.
    height: pill.value === "" ? Style.space(32) : Style.space(46)
    width: pill.value === ""
        ? Math.max(pillLabel.implicitWidth + Style.space(20), Style.space(40))
        : Math.max(Style.space(116),
                   Math.min(Style.space(170),
                            pillValue.implicitWidth + Style.space(24)))
    // AppControl behaviour: a filled pill marks the selection, everything else is
    // bare text with no fill and no border. Only hover earns a faint tint.
    color: pill.active
        ? pill.pillColor
        : (pill.hovered
            ? Qt.rgba(pill.pillColor.r, pill.pillColor.g, pill.pillColor.b, 0.16)
            : "transparent")
    borderSpec: pill.active
        ? Border.flat(pill.pillColor, 1)
        : Border.none()
    Text {
      id: pillLabel
      visible: pill.value === ""
      anchors.centerIn: parent
      text: pill.label
      color: pill.active ? root.onColor(pill.pillColor) : (pill.hovered ? root.fg : root.dim1)
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.subtitle
    }
    Column {
      visible: pill.value !== ""
      anchors.centerIn: parent
      spacing: 1
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: pill.label
        color: pill.active ? root.onColor(pill.pillColor) : (pill.hovered ? root.fg : root.dim1)
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        id: pillValue
        anchors.horizontalCenter: parent.horizontalCenter
        text: pill.value
        color: pill.active ? root.onColor(pill.pillColor) : root.fg
        font.family: root.contentFontFamily
        // Uniform value size. The oversized "hero number" was retired in favour
        // of AppControl's flat, even metric tabs; the live figure is still one
        // hover away on the graph tooltip.
        font.pixelSize: Style.font.subtitle
        font.bold: true
        elide: Text.ElideRight
        width: pill.width - Style.space(16)
        horizontalAlignment: Text.AlignHCenter
      }
    }
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: pill.hovered = true
      onExited: pill.hovered = false
      onClicked: pill.chosen()
    }
  }

  // Chart range chip: same look as the Settings stat chips (outlined pill,
  // soft accent wash + accent outline when selected).
  // "×12": how many processes an app has. Opens the list of them.
  component CountChip: Rectangle {
    id: cc
    property int count: 1
    property string name: ""
    property bool openable: true
    readonly property bool opened: cc.openable && root.expanded[cc.name] === true
    visible: cc.count > 1
    width: visible ? ccText.implicitWidth + Style.space(12) : 0
    height: Style.space(16)
    radius: height / 2
    color: ccMa.containsMouse || cc.opened ? root.softColor(root.accent, 0.18) : root.softColor(root.fg, 0.07)
    Text {
      id: ccText
      anchors.centerIn: parent
      text: (cc.count > 99 ? "99+" : "\u00d7" + cc.count) + (cc.openable ? (cc.opened ? " \uf0d7" : " \uf0da") : "")
      color: ccMa.containsMouse || cc.opened ? root.accent : root.dim1
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: ccMa
      anchors.fill: parent
      anchors.margins: -Style.space(4)
      enabled: cc.openable
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.toggleExpanded(cc.name)
    }
  }

  // The row the arrow keys are on.
  component SelectedRow: Rectangle {
    radius: Style.cornerRadius
    color: root.softColor(root.accent, 0.10)
    border.width: 1
    border.color: root.softColor(root.accent, 0.55)
  }

  // One process under an opened app.
  component ChildRow: Item {
    id: cr
    property var m: ({})
    readonly property var p: cr.m.p || ({})
    height: Style.space(26)
    Rectangle {
      x: root.rowLead - Style.space(6)
      width: 1
      height: cr.m.last ? parent.height / 2 : parent.height + Style.space(4)
      color: root.softColor(root.fg, 0.16)
    }
    Rectangle {
      x: root.rowLead - Style.space(6)
      y: parent.height / 2
      width: Style.space(10)
      height: 1
      color: root.softColor(root.fg, 0.16)
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: root.rowLead + Style.space(12)
      anchors.right: parent.right
      anchors.rightMargin: root.trustInset + Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: cr.p.name || ""
      color: root.dim1
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
    Repeater {
      model: ["pid", "net", "disk", "gpu", "mem", "cpu"]
      delegate: Text {
        readonly property real v: modelData === "net" ? (cr.p.nr || 0) + (cr.p.nt || 0)
                                : modelData === "disk" ? (cr.p.io_kbs || 0) : (cr.p[modelData] || 0)
        anchors.right: parent.right
        anchors.rightMargin: root.colRight(modelData)
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth(modelData)
        horizontalAlignment: Text.AlignHCenter
        text: modelData === "pid" ? String(cr.p.pid || "")
            : modelData === "net" ? root.cellRate(v, cr.p.nr !== undefined)
            : modelData === "disk" ? root.cellRate(v, cr.p.io_ok !== false)
            : modelData === "mem" ? root.cellMem(cr.p)
            : (v >= 0.05 && v < 10 ? v.toFixed(1) : Math.round(v)) + "%"
        color: modelData === "pid" ? root.dim2 : root.cellColor(v >= 0.05 ? 1 : 0)
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        font.features: { "tnum": 1 }
      }
    }
  }

  component RangePill: Item {
    id: rp
    property int seconds: 3600
    property bool active: false
    signal chosen()
    readonly property string label: rp.seconds >= 2592000 ? "30d"
         : rp.seconds >= 604800 ? "7d"
         : rp.seconds >= 86400 ? "1d"
         : rp.seconds >= 21600 ? "6h"
         : rp.seconds >= 3600 ? "1h"
         : "15m"
    width: Math.max(Style.space(38), rpText.implicitWidth + Style.space(18))
    height: Style.space(30)
    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: rp.active ? root.softColor(root.accent, 0.16)
           : (rpMa.containsMouse ? root.softColor(root.fg, 0.07) : root.softColor(root.fg, 0.035))
      border.width: 1
      border.color: rp.active ? root.softColor(root.accent, 0.5) : root.softColor(root.fg, 0.09)
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }
    Text {
      id: rpText
      anchors.centerIn: parent
      text: rp.label
      color: rp.active ? root.fg : root.dim1
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      font.bold: rp.active
    }
    MouseArea {
      id: rpMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: rp.chosen()
    }
  }

  // Sort dropdown for the Activity / Apps lists. Options: [{v, label}].
  // Purely visual — the caller binds `value` and re-renders on change.
  component SortMenu: Item {
    id: sm
    property var options: []
    property string value: ""
    property bool open: false
    property string prefix: "Sort"
    property bool hot: false
    signal chosen(var v)
    width: Style.space(158)
    height: Style.space(30)
    z: 60

    readonly property string cur: (function() {
      for (var i = 0; i < sm.options.length; i++)
        if ((sm.options[i].v || "") === sm.value) return sm.options[i].label
      return ""
    })()

    BorderSurface {
      id: smBtn
      anchors.fill: parent
      radius: Style.cornerRadius
      color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, sm.hot ? 0.2 : 0.12)
      borderSpec: sm.open
          ? Border.flat(root.accent, Style.selectedBorderWidth > 0 ? 1 : Style.hoverBorderWidth)
          : Border.flat(Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, sm.hot ? 0.6 : 0.4), 1)
      Text {
        anchors.left: parent.left
        anchors.leftMargin: Style.space(10)
        anchors.right: parent.right
        anchors.rightMargin: Style.space(18)
        anchors.verticalCenter: parent.verticalCenter
        text: sm.prefix + " \u25bc  " + sm.cur
        color: root.fg
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
      MouseArea {
        id: smArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: sm.hot = true
        onExited: sm.hot = false
        onClicked: sm.open = !sm.open
      }
    }

    onVisibleChanged: if (!visible) sm.open = false
    onOpenChanged: {
      if (sm.open) {
        var at = sm.mapToItem(card, sm.width, sm.height)
        smMenu.x = at.x - smMenu.width
        smMenu.y = at.y + Style.space(4)
        root.openMenu = sm
      } else if (root.openMenu === sm) {
        root.openMenu = null
      }
    }

    // The open menu lives in a layer over the whole card. Hanging out of the
    // toolbar row instead, it was drawn over the list but the clicks on it
    // went to the rows below.
    Item {
      parent: card
      anchors.fill: parent
      z: 90
      visible: sm.open
      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onClicked: sm.open = false
        onWheel: function(w) { w.accepted = true }
      }
    BorderSurface {
      id: smMenu
      width: Style.space(182)
      height: smContent.implicitHeight + Style.space(8)
      color: root.surface
      radius: Style.cornerRadius
      borderSpec: root.cardBorderSpec
      MouseArea { anchors.fill: parent }

      Column {
        id: smContent
        anchors.top: parent.top
        anchors.topMargin: Style.space(4)
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Style.space(2)
        Repeater {
          model: sm.options
          delegate: Rectangle {
            id: smOpt
            width: parent.width
            height: Style.space(26)
            radius: Style.cornerRadius
            color: modelData.v === sm.value
                ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.18)
                : (smOptArea.containsMouse
                    ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.12)
                    : "transparent")
            Text {
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.label
              color: modelData.v === sm.value ? root.accent : root.fg
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
            MouseArea {
              id: smOptArea
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                sm.chosen(modelData.v)
                sm.open = false
              }
            }
          }
        }
      }
    }
    }
  }

  // Header tab: icon + label inline on a pill; accent wash when active.
  component HeaderTab: Item {
    id: ht
    property string iconText: ""
    property string label: ""
    property int badge: -1
    property bool active: false
    property bool iconOnly: false
    signal chosen()
    implicitWidth: htRow.implicitWidth + Style.space(ht.iconOnly ? 18 : 24)
    implicitHeight: Style.space(32)
    width: implicitWidth
    height: implicitHeight
    Rectangle {
      anchors.fill: parent
      radius: Math.min(height / 2, Style.space(10))
      color: ht.active ? root.softColor(root.accent, 0.16)
           : (htMa.containsMouse ? root.softColor(root.fg, 0.06) : "transparent")
      border.width: ht.active ? 1 : 0
      border.color: root.softColor(root.accent, 0.35)
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }
    Row {
      id: htRow
      anchors.centerIn: parent
      spacing: Style.space(7)
      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: ht.iconText
        color: ht.active ? root.accent : (htMa.containsMouse ? root.fg : root.dim1)
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.body
      }
      Text {
        visible: !ht.iconOnly
        anchors.verticalCenter: parent.verticalCenter
        text: ht.label
        color: ht.active ? root.fg : (htMa.containsMouse ? root.fg : root.dim1)
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.body
        font.bold: ht.active
      }
      Rectangle {
        visible: ht.badge >= 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(height, htBadge.implicitWidth + Style.space(8))
        height: Style.space(16)
        radius: height / 2
        color: root.urgent
        Text {
          id: htBadge
          anchors.centerIn: parent
          text: ht.badge
          color: root.onColor(root.urgent)
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }
    }
    MouseArea {
      id: htMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: ht.chosen()
    }
  }

  component NavTab: Rectangle {
    id: nt
    property string iconText: ""
    property string label: ""
    property int badge: -1
    property bool active: false
    // Compact mode drops the text label and renders a square icon-only target,
    // because five 112px labelled tabs are ~590px wide and ~52px tall, which
    // cannot fit inside the 170px-tall compact card without pushing the chart
    // out. Icon-only keeps the rail to ~40px so it sits under the chart.
    property bool iconOnly: false
    signal chosen()
    color: "transparent"
    property bool hovered: false
    // Every tab is the same size and every pill is the same size, so the rail
    // reads as one uniform unit. Previously the pill hugged the label, so
    // "Activity" got a wide pill and "Apps" a narrow one.
    readonly property real pillW: nt.iconOnly ? Style.space(44) : Style.space(112)
    readonly property real pillH: nt.iconOnly ? Style.space(40) : Style.space(52)

    Item {
      id: ntBody
      anchors.centerIn: parent
      width: nt.pillW
      height: nt.pillH

      // Filled pill behind the icon + label for the active tab; a lighter
      // hover-cursor tint takes over when the tab is not the current one.
      Rectangle {
        visible: nt.active || nt.hovered
        anchors.fill: parent
        radius: height / 2
        color: nt.active
            ? root.accentSoft
            : Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.12)
        Behavior on color { ColorAnimation { duration: 60 } }
      }

      Text {
        id: ntIcon
        anchors.horizontalCenter: parent.horizontalCenter
        // Icon-only: centre in the pill. Labelled: sit at the top above the
        // label. Switching anchor modes here (rather than just hiding the text)
        // keeps the icon optically centred instead of leaving it pinned high.
        anchors.verticalCenter: nt.iconOnly ? parent.verticalCenter : undefined
        anchors.top: nt.iconOnly ? undefined : parent.top
        anchors.topMargin: Style.space(9)
        text: nt.iconText
        color: nt.active ? root.accent : (nt.hovered ? root.fg : root.dim1)
        font.family: root.contentFontFamily
        font.pixelSize: nt.iconOnly ? Style.font.subtitle : Style.font.heading
      }

      Rectangle {
        visible: nt.badge >= 0
        width: Style.space(18)
        height: Style.space(18)
        radius: width / 2
        color: root.urgent
        anchors.left: ntIcon.right
        anchors.leftMargin: Style.space(2)
        anchors.top: ntIcon.top
        anchors.topMargin: -Style.space(2)
        Text {
          anchors.centerIn: parent
          text: nt.badge
          color: root.onColor(root.urgent)
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }

      Text {
        id: ntLabel
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(8)
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        visible: !nt.iconOnly
        text: nt.label
        color: nt.active ? root.accent : (nt.hovered ? root.dim1 : root.dim2)
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.body
      }
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: nt.hovered = true
      onExited: nt.hovered = false
      onClicked: nt.chosen()
    }
  }

  // Activity stat tile: label, large value + unit, optional breakdown line and
  // a 15-minute sparkline. Selected = accent outline and a faint accent wash.
  component MetricTile: Item {
    id: mt
    property string label: ""
    property string value: ""
    property string unit: ""
    property string sub: ""
    property var spark: []
    property bool active: false
    // A number glides to its next value instead of jumping.
    property real num: NaN
    property int decimals: 0
    property real shown: 0
    onNumChanged: if (!isNaN(num)) shown = num
    Behavior on shown { NumberAnimation { duration: Style.duration(280); easing.type: Easing.OutCubic } }
    signal chosen()
    height: Style.space(70)
    BorderSurface {
      anchors.fill: parent
      radius: Style.cornerRadius
      color: mt.active ? root.softColor(root.accent, 0.10)
                       : (mtMa.containsMouse ? root.softColor(root.fg, 0.05) : root.softColor(root.fg, 0.03))
      borderSpec: Border.flat(mt.active ? root.softColor(root.accent, 0.55) : root.softColor(root.fg, 0.08), 1)
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }
    Sparkline {
      anchors.right: parent.right
      anchors.rightMargin: Style.space(10)
      anchors.top: parent.top
      anchors.topMargin: Style.space(10)
      width: Math.min(Style.space(56), parent.width * 0.34)
      height: Style.space(18)
      data: mt.spark
      opacity: mt.active ? 1 : 0.55
    }
    Column {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(12)
      anchors.top: parent.top
      anchors.topMargin: Style.space(9)
      spacing: Style.space(1)
      Text {
        text: mt.label.toUpperCase()
        color: mt.active ? root.accent : root.dim2
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 1
      }
      Row {
        spacing: Style.space(3)
        Text {
          text: isNaN(mt.num) ? mt.value : Commons.I18n.formatNumber(mt.shown, mt.decimals)
          color: root.fg
          font.family: root.contentFontFamily
          font.pixelSize: Math.round(Style.font.title * 1.45)
          font.bold: true
          font.features: { "tnum": 1 }
        }
        Text {
          anchors.baseline: parent.children[0].baseline
          visible: mt.unit !== ""
          text: mt.unit
          color: root.dim1
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
      }
      Text {
        visible: mt.sub !== ""
        text: mt.sub
        color: root.dim2
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        font.features: { "tnum": 1 }
      }
    }
    Text {
      visible: mt.active || mtMa.containsMouse
      anchors.right: parent.right
      anchors.rightMargin: Style.space(10)
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(8)
      text: mt.active ? "\uf054" : ""
      color: mtMa.containsMouse ? root.accent : root.dim2
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: mtMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: mt.chosen()
    }
  }

  // ---- Shared premium controls ------------------------------------------
  // On/off switch: a track with a sliding knob, accent when on.
  component OMCSwitch: Item {
    id: sw
    property bool checked: false
    signal toggled(bool on)
    implicitWidth: Style.space(38)
    implicitHeight: Style.space(22)
    width: implicitWidth
    height: implicitHeight
    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: sw.checked ? root.accent : root.softColor(root.fg, swMa.containsMouse ? 0.16 : 0.11)
      border.width: 1
      border.color: sw.checked ? root.accent : root.softColor(root.fg, 0.14)
      Behavior on color { ColorAnimation { duration: Style.duration(140) } }
    }
    Rectangle {
      width: parent.height - Style.space(6)
      height: width
      radius: width / 2
      y: Style.space(3)
      x: sw.checked ? parent.width - width - Style.space(3) : Style.space(3)
      color: sw.checked ? root.onAccent : root.dim1
      Behavior on x { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
    }
    MouseArea {
      id: swMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: sw.toggled(!sw.checked)
    }
  }

  // Segmented control: equal-width segments in one track, the chosen one
  // raised on a sliding accent-tinted thumb.
  component OMCSegmented: Item {
    id: seg
    property var options: []          // [{ key, label }]
    property string value: ""
    property real segWidth: Style.space(80)
    property real segHeight: Style.space(28)
    signal chosen(string key)
    readonly property int selIndex: {
      for (var i = 0; i < seg.options.length; i++) if (seg.options[i].key === seg.value) return i
      return -1
    }
    implicitWidth: seg.options.length * seg.segWidth + Style.space(6)
    implicitHeight: seg.segHeight + Style.space(6)
    width: implicitWidth
    height: implicitHeight
    Rectangle {
      anchors.fill: parent
      radius: Math.min(height / 2, Style.space(10))
      color: root.softColor(root.fg, 0.06)
      border.width: 1
      border.color: root.softColor(root.fg, 0.09)
    }
    Rectangle {
      visible: seg.selIndex >= 0
      x: Style.space(3) + Math.max(0, seg.selIndex) * seg.segWidth
      y: Style.space(3)
      width: seg.segWidth
      height: seg.segHeight
      radius: Math.min(height / 2, Style.space(8))
      color: root.softColor(root.accent, 0.22)
      border.width: 1
      border.color: root.softColor(root.accent, 0.45)
      Behavior on x { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
    }
    Row {
      x: Style.space(3)
      y: Style.space(3)
      Repeater {
        model: seg.options
        delegate: Item {
          width: seg.segWidth
          height: seg.segHeight
          Text {
            anchors.centerIn: parent
            text: modelData.label
            color: index === seg.selIndex ? root.fg : (segMa.containsMouse ? root.dim1 : root.dim2)
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            font.bold: index === seg.selIndex
          }
          MouseArea {
            id: segMa
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: seg.chosen(modelData.key)
          }
        }
      }
    }
  }

  component ActionChip: Item {
    id: chip
    property string label: ""
    property bool danger: false
    property bool hovered: false
    signal chosen()
    property real padX: Style.space(16)
    width: chip.padX + chipText.implicitWidth
    height: Style.space(22)
    BorderSurface {
      anchors.fill: parent
      radius: height / 2
      color: chip.danger
          ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, chip.hovered ? 0.24 : 0.14)
          : Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, chip.hovered ? 0.2 : 0.12)
      borderSpec: chip.danger
          ? Border.flat(Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, chip.hovered ? 0.7 : 0.4), 1)
          : Border.flat(Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, chip.hovered ? 0.45 : 0.25), 1)
    }
    Text {
      id: chipText
      anchors.centerIn: parent
      text: chip.label
      color: chip.danger ? root.urgent : root.fg
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: chip.hovered = true
      onExited: chip.hovered = false
      onClicked: chip.chosen()
    }
  }

  component AppRow: Item {
    id: ar
    property var app: ({})
    // Kept by app name, not by row: rows are reused as the order changes, and
    // an open action strip must never end up on a different app.
    readonly property bool actionsOpen: ar.app.name !== undefined && root.actionsFor === ar.app.name
    property bool hovered: false
    signal kill(string name)
    signal enable(string name)
    signal disable(string name)
    signal details(var app)
    readonly property bool hot: (app.cpu || 0) >= 80
    readonly property var appName: ar.app.name || "unknown"
    readonly property bool unsigned: !ar.app.verified
    readonly property int rowH: Style.space(40)
    // AppControl's secondary line: the publisher (or failing that the app's own
    // description) in muted grey, directly under the bold name. Both fields
    // already arrive in the snapshot via buildInventory(); they were simply
    // never rendered.
    readonly property string arSub: ar.app.publisher || ar.app.desc || ""
    implicitHeight: rowH + (ar.actionsOpen ? Style.space(30) : 0)
    width: parent ? parent.width : 0

    BorderSurface {
      id: arBase
      width: parent.width
      height: ar.rowH
      radius: Style.cornerRadius
      // AppControl-style flat rows: at rest the row is invisible and separation
      // comes from whitespace alone. Tint is reserved for states that carry
      // meaning (hot/disabled) plus hover and the open action row.
      color: ar.hot ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, ar.hovered ? 0.14 : 0.08)
           : (ar.app.disabled ? (ar.hovered ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.10) : "transparent")
                              : (ar.hovered || ar.actionsOpen
                                  ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.11)
                                  : "transparent"))
      borderSpec: ar.app.disabled
          ? Border.flat(Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, ar.hovered ? 0.22 : 0.12), 1)
          : (ar.actionsOpen
              ? Border.flat(Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.35), 1)
              : (ar.hovered
                  ? Border.flat(Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.3), 1)
                  : Border.none()))
      Behavior on color { ColorAnimation { duration: 60 } }

      // Monogram avatar (AppControl's circular app icon). app_meta carries no icon
      // path, so the circle shows the app's initial on a stable per-name colour
      // derived from root.avatarColor(), which blends toward the theme accent.
      AppIcon {
        id: arAvatar
        anchors.left: parent.left
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        name: ar.appName
        pkg: ar.app.pkg || ""
        exe: ar.app.exe || ""
        kernel: root.isKernelThread(ar.app)
      }

      Rectangle {
        id: arRunDot
        anchors.left: arAvatar.right
        anchors.leftMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(8)
        height: Style.space(8)
        radius: Style.space(4)
        color: ar.app.running === false ? root.dim2
             : (ar.hot ? root.urgent : Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.8))
      }

      // Two-tone hierarchy, AppControl-style: bold full-contrast name over a
      // muted secondary line. When there is no publisher/description the block
      // collapses to a single vertically-centred line.
      Column {
        anchors.left: arRunDot.right
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        // Bounded on BOTH sides — left at the row lead, right at the chip slot's
        // leading edge — so a long app name elides instead of running underneath
        // the trust chips.
        anchors.right: arTagSlot.left
        anchors.rightMargin: root.nameGap
        spacing: 1

        Text {
          id: arName
          width: parent.width
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: (ar.hot ? "\uf071  " : "") + ar.appName
          // Name stays in the normal foreground; the run dot + CPU pill carry the
          // load signal so a verified app never reads red.
          color: root.fg
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }
        Text {
          visible: ar.arSub !== ""
          width: parent.width
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: ar.arSub
          color: root.muted
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
      }

      // Fixed-width chip slot pinned to the right edge, with the chips
        // LEFT-aligned inside it, mirroring ProcRow — so the chips form a
        // straight column down the list no matter what each row shows.
        Item {
          id: arTagSlot
          z: 2
          anchors.right: parent.right
          anchors.rightMargin: root.trustInset
          anchors.verticalCenter: parent.verticalCenter
          width: root.chipSlotW
          height: Style.space(16)
          Row {
            id: arTags
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)
        Rectangle {
          visible: ar.app.disabled === true
          // Collapsed while hidden: a Row still reserves space for invisible
          // children, which used to leave a phantom void beside the chip.
          width: ar.app.disabled ? arDisTxt.implicitWidth + Style.space(12) : 0
          height: Style.space(16)
          radius: Style.space(8)
          color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.14)
          Text {
            id: arDisTxt
            anchors.centerIn: parent
            text: "\uf05e  Disabled"
            color: root.dim1
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
        }
        Rectangle {
          visible: !!ar.app.verified
          // Same fixed size as the Unsigned badge below — see trustChipW.
          width: ar.app.verified ? root.trustChipW : 0
          height: root.trustChipH
          radius: root.trustChipR
          // Quiet for the normal case; colour is kept for the exceptions.
          color: "transparent"
          border.width: 0
          Text {
            id: arVerTxt
            anchors.left: parent.left
            anchors.leftMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            text: "\uf00c  Verified"
            color: root.softColor(root.ok, 0.75)
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
        }
        Rectangle {
          visible: ar.unsigned
          // Identical geometry to the Verified badge, so the two states are the
          // same size; only the palette differs.
          width: ar.unsigned ? root.trustChipW : 0
          height: root.trustChipH
          radius: root.trustChipR
          color: root.warnSoft
          border.width: 1
          border.color: Qt.rgba(root.warn.r, root.warn.g, root.warn.b, 0.5)
          Text {
            id: arUnsTxt
            anchors.centerIn: parent
            text: "\uf071  Unsigned"
            color: root.warn
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
        }
        Repeater {
          model: ar.app.perms || []
          delegate: Rectangle {
            width: (modelData === "camera" ? Style.space(44) : (modelData === "mic" ? Style.space(34) : Style.space(58)))
            height: Style.space(16)
            radius: Style.space(8)
            color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.10)
            border.width: 1
            border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.4)
            Text {
              anchors.centerIn: parent
              text: modelData === "camera" ? "\uf030  Cam" : (modelData === "mic" ? "\uf130  Mic" : ("\uf124 " + modelData))
              color: root.urgent
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }
        CountChip { count: ar.app.instances || 1; name: ar.app.name || "" }
        }
      }

      Text {
        id: arPid
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("pid")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("pid")
        horizontalAlignment: Text.AlignHCenter
        text: (function() {
          var p = ar.app.pids || []
          if (p.length === 0) return ""
          if (p.length === 1) return String(p[0])
          return String(p[0])
        })()
        elide: Text.ElideRight
        color: root.dim1
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Sparkline {
        id: arSpark
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("trend")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("trend")
        height: Style.space(14)
        data: ar.app.spark || []
      }
      Text {
        id: arNet
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("net")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("net")
        horizontalAlignment: Text.AlignHCenter
        text: root.cellRate((ar.app.nr || 0) + (ar.app.nt || 0), ar.app.nr !== undefined)
        color: root.cellColor(((ar.app.nr || 0) + (ar.app.nt || 0)) >= 1 ? 1 : 0)
        font.features: { "tnum": 1 }
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        id: arDisk
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("disk")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("disk")
        horizontalAlignment: Text.AlignHCenter
        text: root.cellRate(ar.app.io, !!ar.app.running && ar.app.io_ok !== false)
        color: root.cellColor(Math.round(ar.app.io || 0))
        font.features: { "tnum": 1 }
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        id: arGpu
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("gpu")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("gpu")
        horizontalAlignment: Text.AlignHCenter
        text: ar.app.running ? Math.round(ar.app.gpu || 0) + "%" : "\u2013"
        color: root.cellColor(Math.round(ar.app.gpu || 0))
        font.features: { "tnum": 1 }
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        id: arMem
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("mem")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("mem")
        horizontalAlignment: Text.AlignHCenter
        text: ar.app.running ? root.cellMem(ar.app) : "\u2013"
        color: ar.app.running ? root.dim1 : root.cellColor(0)
        font.features: { "tnum": 1 }
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Rectangle {
        id: arCpu
        anchors.right: parent.right
        anchors.rightMargin: root.colRight("cpu")
        anchors.verticalCenter: parent.verticalCenter
        width: root.colWidth("cpu")
        height: Style.space(16)
        radius: Style.space(8)
        color: ar.hot ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.14)
                      : Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.10)
        Text {
          anchors.centerIn: parent
          text: Math.round(ar.app.cpu || 0) + "%"
          color: ar.hot ? root.urgent : root.fg
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }
      Rectangle {
        id: arMenuAnc
        anchors.right: parent.right
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(24)
        height: Style.space(22)
        radius: Style.space(12)
        color: ar.actionsOpen ? root.accentSoft : "transparent"
        Text {
          anchors.centerIn: parent
          text: ar.actionsOpen ? "\uf078" : "\uf054"
          color: root.dim1
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onEntered: ar.hovered = true
          onExited: ar.hovered = false
          onClicked: root.actionsFor = ar.actionsOpen ? "" : ar.appName
        }
      }
      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: ar.hovered = true
        onExited: ar.hovered = false
        onClicked: root.actionsFor = ar.actionsOpen ? "" : ar.appName
      }
    }

    Row {
      visible: ar.actionsOpen
      anchors.top: arBase.bottom
      anchors.topMargin: Style.space(4)
      anchors.left: parent.left
      anchors.leftMargin: Style.space(10)
      height: Style.space(22)
      spacing: Style.space(6)
      ActionChip { visible: (ar.app.pids || []).length > 0; label: "Terminate"; danger: true; onChosen: ar.kill(ar.appName) }
      ActionChip { label: ar.app.disabled ? "Enable" : "Disable";
        onChosen: ar.app.disabled ? ar.enable(ar.appName) : ar.disable(ar.appName) }
      ActionChip { visible: (ar.app.pids || []).length > 0; label: "Suspend"; onChosen: root.appAction("stop", ar.appName) }
      ActionChip { visible: (ar.app.pids || []).length > 0; label: "Resume"; onChosen: root.appAction("cont", ar.appName) }
      ActionChip { visible: (ar.app.pids || []).length > 0; label: "Slow down"; onChosen: root.appAction("slow", ar.appName) }
      ActionChip { visible: (ar.app.pids || []).length > 0; label: "Speed up"; onChosen: root.appAction("fast", ar.appName) }
      ActionChip { label: "Details"; onChosen: ar.details(ar.app) }
    }
  }

  component AlertRow: Item {
    id: alr
    property var alert: ({})
    property bool hovered: false
    signal dismissed()
    implicitHeight: Style.space(36)
    width: parent ? parent.width : 0
    readonly property color dot: alr.alert.severity === "critical" ? root.urgent
                : (alr.alert.severity === "warning" ? root.accent : root.dim1)

    BorderSurface {
      anchors.fill: parent
      radius: Style.cornerRadius
      // Flat at rest; the severity dot is the colour carrier and the fill is
      // reserved for critical alerts and hover.
      color: alr.dot === root.urgent
          ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, alr.hovered ? 0.13 : 0.07)
          : (alr.hovered ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.11) : "transparent")
      borderSpec: alr.hovered
          ? Border.flat(Qt.rgba(alr.dot.r, alr.dot.g, alr.dot.b, 0.3), 1)
          : Border.none()
      Behavior on color { ColorAnimation { duration: 60 } }
    }
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onEntered: alr.hovered = true
      onExited: alr.hovered = false
    }
    Rectangle {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(12)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(8)
      height: Style.space(8)
      radius: Style.space(4)
      color: alr.dot
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(28)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(44)
      text: { var k = alr.alert.kind || ""; k === "proc" ? "PROC" : k.toUpperCase() }
      color: root.dim1
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(80)
      anchors.right: dismissBtn.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: alr.alert.msg || ""
      color: root.fg
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
    Text {
      anchors.right: dismissBtn.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      text: root.fmtAgo(alr.alert.ts || 0)
      color: root.dim2
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Rectangle {
      id: dismissBtn
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(22)
      height: Style.space(22)
      radius: Style.space(12)
      color: "transparent"
      Text {
        anchors.centerIn: parent
        text: "\uf00d"
        color: root.dim1
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: alr.dismissed()
      }
    }
  }

  component EventRow: Item {
    id: evr
    property var event: ({})
    signal markRead(int id)
    signal kill(string name)
    signal disable(string name)
    signal enable(string name)
    signal details(var event)
    readonly property bool unread: !(event.read)
    readonly property bool actionsOpen: evr.actionOpen
    readonly property bool hasApp: (event.app || "") !== ""
    readonly property string kindLabel: {
      var k = event.kind || ""
      if (k === "app_launch" || k === "new_app") return "Launch"
      if (k === "app_exit") return "Exit"
      if (k === "cpu_spike" || k === "mem_spike") return "Spike"
      if (k === "mic_access") return "Mic"
      if (k === "cam_access") return "Cam"
      if (k === "location_access") return "Loc"
      if (k === "publisher_block" || k === "unsigned_launch" || k === "unknown_app") return "Security"
      if (k.indexOf("user_") === 0) return "Action"
      if (k.indexOf("system_") === 0) return "System"
      return (k || "Event").toUpperCase()
    }
    readonly property color typed: root.eventTypeColor(event.kind || "")
    readonly property string icon: root.eventIcon(event.kind || "")
    property bool actionOpen: false
    property bool hovered: false
    implicitHeight: (evr.actionOpen ? Style.space(60) : Style.space(36))
    width: parent ? parent.width : 0

    BorderSurface {
      anchors.fill: parent
      radius: Style.cornerRadius
      // Flat at rest like AppControl, but an UNREAD event keeps its accent fill —
      // that is a real state ("you haven't seen this yet"), not decoration.
      color: evr.unread
          ? (evr.hovered ? root.mixColor(root.accentSoft, root.accent, 0.12) : root.accentSoft)
          : (evr.hovered ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.11) : "transparent")
      borderSpec: evr.unread || evr.hovered
          ? Border.flat(Qt.rgba(evr.typed.r, evr.typed.g, evr.typed.b, evr.hovered ? 0.32 : 0.18), 1)
          : Border.none()
      Behavior on color { ColorAnimation { duration: 60 } }
    }
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onEntered: evr.hovered = true
      onExited: evr.hovered = false
    }
    Rectangle {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.top: parent.top
      anchors.topMargin: Style.space(6)
      width: Style.space(3)
      height: Style.space(18)
      radius: Style.space(2)
      color: evr.typed
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(18)
      anchors.top: parent.top
      anchors.topMargin: Style.space(5)
      width: Style.space(20)
      height: Style.space(20)
      horizontalAlignment: Text.AlignHCenter
      text: evr.icon
      color: evr.typed
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Rectangle {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(48)
      anchors.top: parent.top
      anchors.topMargin: Style.space(5)
      width: Style.space(56)
      height: Style.space(15)
      radius: Style.space(8)
      color: Qt.rgba(evr.typed.r, evr.typed.g, evr.typed.b, 0.15)
      Text {
        anchors.centerIn: parent
        text: evr.kindLabel
        color: evr.typed
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(112)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(96)
      anchors.top: parent.top
      anchors.topMargin: Style.space(5)
      height: Style.space(20)
      verticalAlignment: Text.AlignVCenter
      textFormat: Text.PlainText
      text: (hasApp ? (event.app + " — ") : "") + (event.msg || "")
      color: root.fg
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      font.bold: evr.unread
      elide: Text.ElideRight
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: Style.space(44)
      anchors.top: parent.top
      anchors.topMargin: Style.space(5)
      height: Style.space(20)
      verticalAlignment: Text.AlignVCenter
      text: root.fmtAgo(event.ts || 0)
      color: root.dim2
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      id: evrChevron
      z: 5
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.top: parent.top
      anchors.topMargin: Style.space(5)
      width: Style.space(26)
      height: Style.space(20)
      horizontalAlignment: Text.AlignHCenter
      verticalAlignment: Text.AlignVCenter
      text: evr.actionOpen ? "\uf077" : "\uf078"
      color: root.dim2
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: evr.actionOpen = !evr.actionOpen
      }
    }
    Row {
      z: 4
      visible: evr.actionOpen
      anchors.top: parent.top
      anchors.topMargin: Style.space(36)
      anchors.left: parent.left
      anchors.leftMargin: Style.space(112)
      spacing: Style.space(6)
      height: Style.space(22)
      ActionChip {
        label: "Details"
        onChosen: evr.details(evr.event)
      }
      ActionChip {
        visible: evr.unread
        label: "Mark read"
        onChosen: evr.markRead(evr.event.id)
      }
      ActionChip {
        visible: evr.hasApp
        label: "Kill"
        danger: true
        onChosen: evr.kill(evr.event.app)
      }
      ActionChip {
        visible: evr.hasApp && evr.event.kind !== "user_disable"
        label: "Disable"
        onChosen: evr.disable(evr.event.app)
      }
      ActionChip {
        visible: evr.hasApp && evr.event.kind === "user_disable"
        label: "Enable"
        onChosen: evr.enable(evr.event.app)
      }
    }
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: evr.details(evr.event)
    }
  }

  component EventDetailPanel: Item {
    id: edp
    property var event: ({})

    // Card sizing: hug the content up to the space the page can spare, then
    // scroll instead of clipping. The body is measured inside the Flickable, so
    // the card grows to fit a tall event and stops at the viewport rather than
    // shearing the last rows off.
    readonly property real cardW: Math.min(parent.width * 0.5, Style.space(420))
    readonly property real cardMaxH: Math.max(Style.space(160), parent.height - Style.space(80))

    // Guarded alias so the hidden panel (event === null) never hits null derefs.
    readonly property var ev: edp.event || {}
    signal close()
    signal kill(string name)
    signal disable(string name)
    signal enable(string name)
    readonly property color typed: root.eventTypeColor(edp.ev.kind || "")
    readonly property bool hasApp: (edp.ev.app || "") !== ""
    readonly property var snapProcs: root.topAt(edp.ev.ts || 0, 8)
    readonly property bool loading: root.eventCtxBusy && !root.eventCtx
    readonly property string verifiedLine: (function() {
      var a = root.eventCtx && root.eventCtx.app
      if (!a) return ""
      var tag = a.verified ? "\uf058 Verified" : "\uf071 Unsigned"
      var pub = (a.publisher && a.publisher !== "Unknown" && a.publisher !== "")
          ? " · " + a.publisher : ""
      return tag + pub
    })()
    readonly property string appDesc: (root.eventCtx && root.eventCtx.app && root.eventCtx.app.desc) || ""
    readonly property var ctxApp: root.eventCtx && root.eventCtx.app
    readonly property bool ctxAppVerified: !!(edp.ctxApp && edp.ctxApp.verified)
    readonly property string ctxAppPublisher: (edp.ctxApp && edp.ctxApp.publisher) || ""
    readonly property string siblingsLine: (function() {
      var c = root.eventCtx
      if (!c) return ""
      var parts = []
      if (edp.hasApp && typeof c.app_count === "number") parts.push(c.app_count + "× this app")
      if (typeof c.kind_count === "number") parts.push(c.kind_count + "× of this kind")
      return parts.length ? "This week: " + parts.join(" · ") : ""
    })()
    readonly property var ctxPills: (function() {
      var s = root.eventCtx && root.eventCtx.state
      if (!s) return []
      var arr = [
        { k: "CPU", v: Math.round(s.cpu) + "%" },
        { k: "MEM", v: (s.mem_pct || 0) + "%" },
        { k: "GPU", v: Math.round(s.gpu) + "%" },
        { k: "PROCS", v: "" + s.procs }
      ]
      if (s.cpu_temp) arr.push({ k: "CPU °C", v: Math.round(s.cpu_temp) + "°" })
      if (s.gpu_temp) arr.push({ k: "GPU °C", v: Math.round(s.gpu_temp) + "°" })
      return arr
    })()

    Rectangle {
      anchors.fill: parent
      color: Commons.Color.menu.scrim
      MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: edp.close()
      }
    }

    RectangularShadow {
      anchors.fill: edpCard
      radius: edpCard.radius
      offset.y: Style.space(10)
      blur: Style.space(40)
      spread: -Style.space(4)
      color: Qt.rgba(0, 0, 0, 0.55)
    }

    BorderSurface {
      id: edpCard
      // Hugs edpFlick's content up to cardMaxH, then scrolls.
      width: edp.cardW
      height: Math.min(edp.cardMaxH, edpFlick.contentHeight + Style.space(44))
      anchors.centerIn: parent
      radius: Style.cornerRadius + Style.space(4)
      color: root.surface
      borderSpec: Border.flat(root.softColor(root.fg, 0.10), 1)
      clip: true
      MouseArea { anchors.fill: parent }

      // Close affordance with a hover state, matching the pill/chip treatment
      // used everywhere else instead of a bare glyph. It sits above the
      // scrolling body: the body overlaps this corner, and underneath it most
      // clicks on the button were taken by the Flickable and lost.
      Rectangle {
        z: 2
        anchors.top: parent.top
        anchors.topMargin: Style.space(8)
        anchors.right: parent.right
        anchors.rightMargin: Style.space(8)
        width: Style.space(30)
        height: Style.space(30)
        radius: width / 2
        color: edpCloseHover.containsMouse
               ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.18) : "transparent"
        Behavior on color { ColorAnimation { duration: 60 } }
        Text {
          anchors.centerIn: parent
          text: "\uf00d"
          color: edpCloseHover.containsMouse ? root.fg : root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.body
        }
        MouseArea {
          id: edpCloseHover
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: edp.close()
        }
      }

      Flickable {
        id: edpFlick
        anchors.fill: parent
        anchors.leftMargin: Style.space(20)
        anchors.rightMargin: Style.space(20)
        anchors.topMargin: Style.space(20)
        anchors.bottomMargin: Style.space(20)
        contentWidth: width
        contentHeight: edpBody.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true

      Column {
        id: edpBody
        width: edpFlick.width
        spacing: Style.space(10)

        Row {
          id: edpHead
          width: edpBody.width
          spacing: Style.space(10)
          Rectangle {
            width: Style.space(40)
            height: Style.space(40)
            radius: Style.cornerRadius + Style.space(2)
            color: root.softColor(edp.typed, 0.16)
            border.width: 1
            border.color: root.softColor(edp.typed, 0.40)
            Text {
              anchors.centerIn: parent
              text: root.eventIcon(edp.ev.kind || "")
              color: edp.typed
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.body
            }
          }
          Column {
            anchors.verticalCenter: parent.verticalCenter
            // Bounded so a long app name elides instead of sliding under the
            // close button (the trailing reserve clears it).
            width: Math.max(Style.space(60), edpHead.width - Style.space(36)
                            - Style.space(10) - Style.space(34))
            Text {
              width: parent.width
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: edp.ev.app || "System"
              color: root.fg
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }
            Text {
              width: parent.width
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: edp.ev.publisher || "Unknown"
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }
        Row {
          spacing: Style.space(8)
          Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            height: Style.space(20)
            width: edpKind.implicitWidth + Style.space(16)
            radius: height / 2
            color: root.softColor(edp.typed, 0.14)
            border.width: 1
            border.color: root.softColor(edp.typed, 0.35)
            Text {
              id: edpKind
              anchors.centerIn: parent
              text: root.eventKindLabel(edp.ev.kind || "")
              color: edp.typed
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            text: "\uf017  " + root.fmtFullDate(edp.ev.ts || 0)
            color: root.dim2
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            font.features: { "tnum": 1 }
          }
        }
        Text {
          width: edpBody.width
          text: root.eventKindExplain(edp.ev.kind || "")
          wrapMode: Text.WordWrap
          color: root.dim1
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
        Text {
          width: edpBody.width
          textFormat: Text.PlainText
          text: edp.ev.msg || ""
          wrapMode: Text.WordWrap
          color: root.fg
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.body
          font.bold: true
        }
        Text {
          visible: edp.loading
          text: "Loading context\u2026"
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.italic: true
        }
        Rectangle {
          visible: edp.hasApp && !edp.loading
          width: edpBody.width
          color: edp.typed.a < 0.05 ? root.surface : Qt.rgba(edp.typed.r, edp.typed.g, edp.typed.b, 0.08)
          radius: Style.space(10)
          border.width: 1
          border.color: Qt.rgba(edp.typed.r, edp.typed.g, edp.typed.b, 0.25)
          Column {
            anchors.fill: parent
            anchors.margins: Style.space(10)
            spacing: Style.space(4)
            Text {
              visible: edp.verifiedLine !== ""
              textFormat: Text.PlainText
              text: edp.verifiedLine
              color: edp.ctxAppVerified ? root.ok : root.warn
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
            Text {
              visible: edp.ctxAppPublisher !== "" && edp.verifiedLine === ""
              textFormat: Text.PlainText
              text: edp.ctxAppPublisher
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
            Text {
              visible: edp.appDesc !== ""
              width: edpBody.width - Style.space(22)
              textFormat: Text.PlainText
              text: edp.appDesc
              wrapMode: Text.WordWrap
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }
        // Six fixed-width pills overflowed the card and clipped their own labels
        // ("CPU TMP"/"GPU TMP"). Flow + label-driven width means they wrap and
        // stay legible at any count.
        Row {
          id: edpPills
          visible: edp.ctxPills.length > 0
          width: edpBody.width
          spacing: Style.space(6)
          Repeater {
            model: edp.ctxPills
            delegate: Rectangle {
              width: (edpPills.width - edpPills.spacing * (edp.ctxPills.length - 1)) / Math.max(1, edp.ctxPills.length)
              height: Style.space(42)
              radius: Style.cornerRadius
              color: root.softColor(root.fg, 0.035)
              border.width: 1
              border.color: root.softColor(root.fg, 0.07)
              Column {
                anchors.centerIn: parent
                spacing: Style.space(1)
                Text {
                  anchors.horizontalCenter: parent.horizontalCenter
                  text: modelData.v
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  font.bold: true
                  font.features: { "tnum": 1 }
                }
                Text {
                  id: edpPillKey
                  font.letterSpacing: 1
                  anchors.horizontalCenter: parent.horizontalCenter
                  text: modelData.k
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }
        }
        Text {
          visible: edp.siblingsLine !== ""
          textFormat: Text.PlainText
          text: edp.siblingsLine
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
        // A hairline rule turns the process list into a labelled block — the same
        // quiet-heading treatment the table headers use elsewhere.
        Column {
          width: edpBody.width
          spacing: Style.space(6)
          Rectangle {
            width: parent.width
            height: 1
            color: root.softColor(root.fg, 0.07)
          }
          Text {
            text: "TOP PROCESSES AT " + root.fmtTime(edp.ev.ts || 0)
            color: root.dim2
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 1
          }
        }
        Text {
          visible: edp.snapProcs.length === 0
          width: edpBody.width
          text: "No minute snapshot captured for this exact moment"
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
        Repeater {
          model: edp.snapProcs
          delegate: Item {
            id: evProc
            readonly property bool isEvApp: (modelData.name || "").toLowerCase() === (edp.ev.app || "").toLowerCase()
            width: edpBody.width - Style.space(2)
            height: Style.space(26)
            AppIcon {
              id: evProcIcon
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(18)
              name: modelData.name || ""
            }
            Text {
              id: evProcCpu
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: (modelData.cpu !== undefined ? (Math.round(modelData.cpu * 10) / 10) + "%" : "")
              color: evProc.isEvApp ? root.accent : root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.features: { "tnum": 1 }
            }
            // One left-aligned label owns the row. This used to pair it with a
            // second Text pinned right ("17% CPU · 3963200") whose raw MB value
            // ran together into an unreadable block of digits; removing it lets
            // the name use the full width and simply elide.
            Text {
              anchors.left: evProcIcon.right
              anchors.leftMargin: Style.space(10)
              anchors.right: evProcCpu.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: modelData.name || "unknown"
              color: evProc.isEvApp ? root.accent : root.fg
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.bold: evProc.isEvApp
              elide: Text.ElideRight
            }
          }
        }
        Rectangle { width: edpBody.width; height: 1; color: root.softColor(root.fg, 0.07) }
        Flow {
          width: edpBody.width
          spacing: Style.space(8)
          ActionChip {
            height: Style.space(28); padX: Style.space(26)
            label: "\uf00c  Clear event"
            onChosen: root.clearEvent(edp.ev)
          }
          ActionChip {
            height: Style.space(28); padX: Style.space(26)
            label: "\uf002  Web search"
            onChosen: root.openEventSearch(edp.ev)
          }
          ActionChip {
            visible: edp.hasApp && edp.ev.kind !== "user_disable"
            height: Style.space(28); padX: Style.space(26)
            label: "\uf05e  Disable"
            onChosen: edp.disable(edp.ev.app)
          }
          ActionChip {
            visible: edp.hasApp && edp.ev.kind === "user_disable"
            height: Style.space(28); padX: Style.space(26)
            label: "\uf00c  Enable"
            onChosen: edp.enable(edp.ev.app)
          }
          ActionChip {
            visible: edp.hasApp
            height: Style.space(28); padX: Style.space(26)
            label: "\uf011  Kill"
            danger: true
            onChosen: edp.kill(edp.ev.app)
          }
        }
      }
      }
    }
  }

  component DetailsPanel: Item {
    id: dp
    property var app: null
    property var stats: null
    property bool statsBusy: false
    property var netInfo: null
    property bool netBusy: false
    property bool procOpen: false
    property bool procShowAll: false
    // The "How to read the values" glossary is reference material, not the
    // reason the user opened the panel, so it starts collapsed.
    property bool legendOpen: false
    // Pid of the row whose binary was last handed to the desktop opener, shown
    // as a brief inline confirmation so a click has visible feedback.
    property int lastRevealed: -1
    Timer {
      id: revealTimer
      interval: 1600
      repeat: false
      onTriggered: dp.lastRevealed = -1
    }
    // Upper bound supplied by the caller (the space between the card's top bar
    // and the bottom nav). The panel grows to fit its content up to this cap
    // and scrolls beyond it, so there is never a dead gap above the buttons.
    property real maxPanelHeight: 0
    signal close()
    signal kill(string name)
    signal disable(string name)
    signal enable(string name)
    width: parent ? parent.width : 0
    implicitHeight: Style.space(300)
    // Header (avatar + name + badges) + description, then the scroll body at its
    // natural height (capped), then the action-chip row and its margins.
    readonly property real bodyH: dpScroll.contentHeight
    height: {
      var head = dpDesc.y + dpDesc.height + Style.space(14)
      var body = dpScroll.contentHeight
      var chips = Style.space(58)
      var want = head + body + chips
      return maxPanelHeight > 0 ? Math.min(want, maxPanelHeight) : want
    }

    function binaryPath() {
      if (!dp.app) return ""
      var parts = []
      if (dp.app.exe) parts.push("\uf120  " + dp.app.exe)
      if (dp.app.pkg) parts.push("\uf187  " + dp.app.pkg)
      return parts.join("     ")
    }
    function statEntries() {
      if (!dp.stats) return []
      var s = dp.stats
      function r(x) { return Math.round(x * 10) / 10 }
      function mem(mb) { return mb >= 1024 ? { v: r(mb / 1024), u: "GB" } : { v: r(mb), u: "MB" } }
      var io = root.fmtRate(s.max_io_kbs || 0)
      var pm = mem(s.max_mem_mb || 0), am = mem(s.avg_mem_mb || 0)
      return [
        { k: "CPU", v: r(s.max_cpu), u: "%", sub: "avg " + r(s.avg_cpu) + " %" },
        { k: "MEMORY", v: pm.v, u: pm.u, sub: "avg " + am.v + " " + am.u },
        { k: "GPU", v: r(s.max_gpu), u: "%", sub: "peak" },
        { k: "DISK I/O", v: io.v, u: io.u, sub: "peak" }
      ]
    }
    function stampLine() {
      if (!dp.stats) return dp.statsBusy ? "Scanning tracked history…" : ""
      function d(ts) { return Qt.formatDate(new Date(ts * 1000), "d MMM yyyy") }
      var a = d(dp.stats.first_ts), b = d(dp.stats.last_ts)
      return "Tracked " + (a === b ? "on " + a : "from " + a + " to " + b) + " · " + dp.stats.samples + " samples"
    }
    function cpuNote() {
      if (!dp.stats) return ""
      var cores = dp.stats.cores || 0
      return (cores > 1 ? "CPU is an average across all " + Math.round(cores)
              + " cores — 100% means one core fully busy" : "CPU is shown per core — 100% = one core fully busy")
    }
    function netLine() {
      if (dp.netInfo) {
        var parts = []
        if (dp.netInfo.established) parts.push(dp.netInfo.established + " tcp connections")
        if (dp.netInfo.listening) parts.push(dp.netInfo.listening + " listening")
        if (dp.netInfo.udp) parts.push(dp.netInfo.udp + " udp")
        return parts.length ? parts.join(" · ") : "No open network sockets"
      }
      return dp.netBusy ? "Scanning network sockets…" : ""
    }
    function procShown() {
      var arr = root.procDetail || []
      if (!arr.length) return []
      return arr.slice(0, dp.procShowAll ? arr.length : 6)
    }
    // Per-app CPU trend, aggregated across every instance of the app by name so
    // a 2-instance python3 reads as one series rather than two ragged ones —
    // the same aggregation the PEAK CPU tile already uses. Built from
    // sample.snaps, which the collector writes once a minute (proc_history is
    // keyed on PROC_TS = PROC_MIN*60) and the engine ships as the newest 90
    // rows, so the window is ~90 minutes at 1-minute resolution.
    //
    // Snapshots where the app was absent are NOT back-filled with 0: the app
    // genuinely wasn't running, and a zero there would read as "idle" when it
    // means "not present". Missing minutes are skipped instead, leaving a gap
    // in the line.
    function trendSeries() {
      var name = dp.app ? dp.app.name : ""
      if (!name) return []
      var snaps = root.snaps || []
      var out = []
      for (var i = 0; i < snaps.length; i++) {
        var procs = snaps[i].procs || []
        var sum = 0, found = false
        for (var j = 0; j < procs.length; j++) {
          if ((procs[j].app || procs[j].name) === name) { sum += procs[j].cpu || 0; found = true }
        }
        if (found) out.push({ ts: snaps[i].ts, v: sum })
      }
      return out
    }
    // Span + peak of the series, for the caption under the chart.
    function trendSummary() {
      var pts = dp.trendSeries()
      if (!pts.length) return ""
      var peak = 0, sum = 0
      for (var i = 0; i < pts.length; i++) {
        if (pts[i].v > peak) peak = pts[i].v
        sum += pts[i].v
      }
      var mins = Math.round((pts[pts.length - 1].ts - pts[0].ts) / 60)
      return Math.round(peak * 10) / 10 + "% peak · "
           + (Math.round((sum / pts.length) * 10) / 10) + "% avg · last "
           + mins + " min"
    }
    function procMore() { return Math.max(0, (root.procDetail || []).length - 6) }
    function statLegend() {
      if (!dp.stats) return []
      var s = dp.stats
      function r(x) { return Math.round(x * 10) / 10 }
      var arr = []
      arr.push({ h: "CPU", d: "peak (large) and average (small); average across all cores — 100% means one core fully busy" })
      arr.push({ h: "MEMORY", d: "largest and average resident RAM footprint" })
      arr.push({ h: "GPU", d: "peak GPU utilization, sampled while it was the top GPU process" })
      arr.push({ h: "DISK I/O", d: "highest disk throughput (read + write)" })
      arr.push({ h: "NET", d: "live TCP/UDP socket count for this app right now" })
      return arr
    }

    RectangularShadow {
      anchors.fill: dpBg
      radius: dpBg.radius
      offset.y: Style.space(8)
      blur: Style.space(32)
      spread: -Style.space(4)
      color: Qt.rgba(0, 0, 0, 0.5)
    }
    Rectangle {
      id: dpBg
      anchors.fill: parent
      radius: Style.cornerRadius + Style.space(4)
      color: root.surface
      border.width: 1
      border.color: root.softColor(root.fg, 0.10)
    }

    // Header: app icon, name + trust, and source / instance chips underneath.
    AppIcon {
      id: dpIcon
      anchors.top: parent.top
      anchors.topMargin: Style.space(18)
      anchors.left: parent.left
      anchors.leftMargin: Style.space(18)
      width: Style.space(44)
      name: (dp.app && dp.app.name) || ""
      pkg: (dp.app && dp.app.pkg) || ""
      exe: (dp.app && dp.app.exe) || ""
    }
    Row {
      id: dpHead
      anchors.top: dpIcon.top
      anchors.topMargin: -Style.space(1)
      anchors.left: dpIcon.right
      anchors.leftMargin: Style.space(12)
      anchors.right: dpCloseBtn.left
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)
      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: (dp.app && dp.app.name) || ""
        color: root.fg
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
        elide: Text.ElideRight
        width: Math.min(implicitWidth, dpHead.width - Style.space(110))
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: !!(dp.app && dp.app.verified)
        text: "\uf00c  Verified"
        color: root.softColor(root.ok, 0.85)
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }
      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        visible: !!(dp.app && !dp.app.verified)
        width: dpUnsText.implicitWidth + Style.space(14); height: Style.space(18); radius: height / 2
        color: root.warnSoft
        border.width: 1
        border.color: root.softColor(root.warn, 0.45)
        Text { id: dpUnsText; anchors.centerIn: parent; text: "\uf071  Unsigned"; color: root.warn; font.family: root.contentFontFamily; font.pixelSize: Style.font.caption }
      }
    }
    Row {
      id: dpMeta
      anchors.top: dpHead.bottom
      anchors.topMargin: Style.space(6)
      anchors.left: dpHead.left
      spacing: Style.space(6)
      Repeater {
        model: {
          if (!dp.app) return []
          var out = [{ t: (dp.app.source || "unknown"), c: root.dim1 }]
          var n = dp.app.instances !== undefined ? dp.app.instances : (dp.app.pids ? dp.app.pids.length : 0)
          out.push({ t: n > 0 ? (n + (n === 1 ? " instance" : " instances")) : "not running", c: n > 0 ? root.dim1 : root.dim2 })
          if (dp.app.disabled) out.push({ t: "disabled", c: root.urgent })
          var perms = dp.app.perms || []
          for (var i = 0; i < perms.length; i++) out.push({ t: perms[i], c: root.urgent })
          return out
        }
        delegate: Rectangle {
          height: Style.space(18)
          width: dpMetaText.implicitWidth + Style.space(14)
          radius: height / 2
          color: root.softColor(modelData.c, 0.10)
          border.width: 1
          border.color: root.softColor(modelData.c, 0.22)
          Text {
            id: dpMetaText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: modelData.t
            color: modelData.c
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
    // Close button, top-right.
    Rectangle {
      id: dpCloseBtn
      anchors.top: parent.top
      anchors.topMargin: Style.space(14)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(14)
      width: Style.space(26); height: width; radius: width / 2
      color: dpCloseMa.containsMouse ? root.softColor(root.fg, 0.10) : "transparent"
      Text {
        anchors.centerIn: parent
        text: "\uf00d"
        color: dpCloseMa.containsMouse ? root.fg : root.dim1
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.body
      }
      MouseArea {
        id: dpCloseMa
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: dp.close()
      }
    }
    Text {
      id: dpDesc
      anchors.top: dpIcon.bottom
      anchors.topMargin: Style.space(14)
      anchors.left: parent.left
      anchors.leftMargin: Style.space(18)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(18)
      textFormat: Text.PlainText
      text: (dp.app && dp.app.desc && dp.app.desc.trim() !== "")
        ? dp.app.desc
        : ((dp.app && dp.app.exe) ? ("Binary: " + dp.app.exe + " — no description available.")
                                  : "No description available for this binary.")
      color: root.fg
      opacity: 0.85
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.body
      wrapMode: Text.WordWrap
      maximumLineCount: 3
      elide: Text.ElideRight
    }
    Flickable {
      id: dpScroll
      anchors.top: dpDesc.bottom
      anchors.topMargin: Style.space(14)
      anchors.left: parent.left
      anchors.leftMargin: Style.space(18)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(18)
      // Sized to its content (bounded by the space left after the header and
      // the action chips) so the panel can hug its content; overflow scrolls.
      height: Math.max(0, Math.min(dpScroll.contentHeight,
                                   dp.height - (dpDesc.y + dpDesc.height + Style.space(14)) - Style.space(60)))
      clip: true
      contentWidth: width
      contentHeight: dpInfo.implicitHeight
      boundsBehavior: Flickable.StopAtBounds

      Column {
        id: dpInfo
        width: dpScroll.width
        spacing: Style.space(12)

      Text {
        width: parent.width
        visible: dp.binaryPath() !== ""
        textFormat: Text.PlainText
        text: dp.binaryPath()
        color: root.dim1
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }

      // Four stat tiles: peak value large, average / qualifier underneath.
      Row {
        id: dpStatsRow
        width: parent.width
        visible: dp.statEntries().length > 0
        spacing: Style.space(8)
        Repeater {
          model: dp.statEntries()
          delegate: Rectangle {
            width: (dpStatsRow.width - dpStatsRow.spacing * 3) / 4
            height: Style.space(64)
            radius: Style.cornerRadius
            color: root.softColor(root.fg, 0.035)
            border.width: 1
            border.color: root.softColor(root.fg, 0.07)
            Column {
              anchors.left: parent.left
              anchors.leftMargin: Style.space(10)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Text {
                text: modelData.k
                color: root.dim2
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption * 0.9
                font.letterSpacing: 1
                font.bold: true
              }
              Row {
                spacing: Style.space(3)
                Text {
                  text: modelData.v
                  color: root.fg
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.title * 1.1
                  font.bold: true
                  font.features: { "tnum": 1 }
                }
                Text {
                  anchors.baseline: parent.children[0].baseline
                  text: modelData.u
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
              }
              Text {
                text: modelData.sub
                color: root.dim2
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption * 0.9
                font.features: { "tnum": 1 }
              }
            }
          }
        }
      }
      Text {
        visible: dp.statsBusy && !dp.stats
        text: "Scanning tracked history…"
        color: root.dim2
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
      }

      // Per-app CPU trend. Sits directly under the stat tiles so the headline
      // numbers read as a summary of the curve below them. Only CPU is charted:
      // across the tracked window cpu is non-zero for every app, while mem/gpu/
      // io have data for only a minority, so charting them would mostly draw a
      // flat zero line and imply "idle" rather than "not collected".
      Rectangle {
        width: parent.width
        height: Style.space(112)
        visible: dp.trendSeries().length >= 2
        radius: Style.cornerRadius
        color: root.softColor(root.fg, 0.035)
        border.width: 1
        border.color: root.softColor(root.fg, 0.07)

        Text {
          id: dpTrendLabel
          anchors.top: parent.top
          anchors.topMargin: Style.space(10)
          anchors.left: parent.left
          anchors.leftMargin: Style.space(12)
          text: "CPU TREND"
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.letterSpacing: 1
          font.bold: true
        }
        Text {
          anchors.top: dpTrendLabel.top
          anchors.right: parent.right
          anchors.rightMargin: Style.space(12)
          text: dp.trendSummary()
          color: root.dim1
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }

        Canvas {
          id: dpTrend
          anchors.top: dpTrendLabel.bottom
          anchors.topMargin: Style.space(8)
          anchors.left: parent.left
          anchors.leftMargin: Style.space(12)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(12)
          anchors.bottom: parent.bottom
          anchors.bottomMargin: Style.space(10)
          // Re-read the series on a timer rather than binding it: trendSeries()
          // is a function over sample.snaps, and function calls are not tracked
          // as dependencies, so a binding would freeze. the engine refreshes
          // every 4s and snaps are minute-aligned, so 1s is ample and cheap
          // (the canvas only repaints when the point count actually changes).
          property int lastCount: -1
          property int lastSpan: -1
          Timer {
            interval: 1000
            repeat: true
            running: dp.app !== null
            onTriggered: {
              var s = dp.trendSeries()
              if (s.length !== dpTrend.lastCount || s.length && s[s.length - 1].ts !== dpTrend.lastSpan) {
                dpTrend.lastCount = s.length
                dpTrend.lastSpan = s.length ? s[s.length - 1].ts : -1
                dpTrend.requestPaint()
              }
            }
          }
          onWidthChanged: requestPaint()
          onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            var pts = dp.trendSeries()
            if (pts.length < 2) return
            var w = width, h = height
            var topPad = 3, bottomPad = 3
            var plotH = Math.max(4, h - topPad - bottomPad)
            // X spans the series' own time range rather than the index, so a
            // minute where the app was absent leaves a proportional gap instead
            // of silently compressing the remaining points together.
            var t0 = pts[0].ts, t1 = pts[pts.length - 1].ts
            var spanT = Math.max(1, t1 - t0)
            // Y is scaled to the data, not to 100: these are per-app averages
            // across cores, so a busy app rarely approaches 100 and a fixed
            // ceiling would flatten every trend into a straight line.
            var mx = 0
            for (var i = 0; i < pts.length; i++) if (pts[i].v > mx) mx = pts[i].v
            var yMax = Math.max(1, mx * 1.15)

            // Baseline, drawn faintly so the plot reads as sitting on a floor.
            ctx.strokeStyle = Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.12)
            ctx.lineWidth = 1
            ctx.beginPath()
            ctx.moveTo(0, topPad + plotH + 0.5)
            ctx.lineTo(w, topPad + plotH + 0.5)
            ctx.stroke()

            var xOf = function(p) { return (p.ts - t0) / spanT * w }
            var yOf = function(p) {
              return topPad + plotH - Math.max(0, Math.min(yMax, p.v)) / yMax * plotH
            }

            // Filled area under the curve, split at gaps so an absent minute is
            // a real break in the fill instead of a straight chord across it.
            // Split the series into runs of consecutive samples. A gap wider than 1.9x the
            // median spacing means the app was missing from that snapshot, which
            // must break BOTH the fill and the stroke — otherwise a chord is
            // drawn straight across a minute the app wasn't running, implying
            // data that was never collected.
            var gaps = []
            for (var gi = 1; gi < pts.length; gi++) gaps.push(pts[gi].ts - pts[gi - 1].ts)
            gaps.sort(function(a, b) { return a - b })
            var medGap = gaps.length ? gaps[Math.floor(gaps.length / 2)] : 60
            var maxGap = Math.max(90, medGap * 2.5)
            var runs = []
            var cur = []
            for (var i = 0; i < pts.length; i++) {
              if (cur.length === 0) { cur.push(pts[i]); continue }
              var gap = pts[i].ts - cur[cur.length - 1].ts
              if (gap > maxGap) { runs.push(cur); cur = [pts[i]] }
              else cur.push(pts[i])
            }
            if (cur.length) runs.push(cur)

            var xOf = function(p) { return (p.ts - t0) / spanT * w }
            var yOf = function(p) {
              return topPad + plotH - Math.max(0, Math.min(yMax, p.v)) / yMax * plotH
            }

            var grad = ctx.createLinearGradient(0, yOf({ v: mx }), 0, topPad + plotH)
            grad.addColorStop(0, Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.30))
            grad.addColorStop(1, Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.0))

            // Filled area under the curve, one closed path per run so the fill
            // never bleeds across a gap.
            for (var r = 0; r < runs.length; r++) {
              var run = runs[r]
              if (run.length < 2) continue
              ctx.beginPath()
              ctx.moveTo(xOf(run[0]), yOf(run[0]))
              for (var a = 1; a < run.length; a++) ctx.lineTo(xOf(run[a]), yOf(run[a]))
              ctx.lineTo(xOf(run[run.length - 1]), topPad + plotH)
              ctx.lineTo(xOf(run[0]), topPad + plotH)
              ctx.closePath()
              ctx.fillStyle = grad
              ctx.fill()
            }

            // Crisp 2px line on top, one stroke per run.
            ctx.strokeStyle = root.accent
            ctx.lineWidth = 1.75
            ctx.lineJoin = "round"
            ctx.lineCap = "round"
            for (var s2 = 0; s2 < runs.length; s2++) {
              var rn = runs[s2]
              if (rn.length < 2) continue
              ctx.beginPath()
              ctx.moveTo(xOf(rn[0]), yOf(rn[0]))
              for (var b = 1; b < rn.length; b++) ctx.lineTo(xOf(rn[b]), yOf(rn[b]))
              ctx.stroke()
            }

            // A lone sample (app seen once, e.g. just started) has no line to
            // draw, so mark it as a dot rather than rendering nothing.
            for (var t2 = 0; t2 < runs.length; t2++) {
              if (runs[t2].length !== 1) continue
              ctx.fillStyle = root.accent
              ctx.beginPath()
              ctx.arc(xOf(runs[t2][0]), yOf(runs[t2][0]), 2.5, 0, Math.PI * 2)
              ctx.fill()
            }

            // Dot on the newest sample, so "where it is now" is unambiguous.
            var last = pts[pts.length - 1]
            ctx.fillStyle = root.accent
            ctx.beginPath()
            ctx.arc(xOf(last), yOf(last), 2.5, 0, Math.PI * 2)
            ctx.fill()

            // Ring on the peak, so a spike is findable without reading the caption.
            if (mx > 0) {
              var pi = 0
              for (var q = 1; q < pts.length; q++) if (pts[q].v > pts[pi].v) pi = q
              ctx.strokeStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.55)
              ctx.lineWidth = 1
              ctx.beginPath()
              ctx.arc(xOf(pts[pi]), yOf(pts[pi]), 3, 0, Math.PI * 2)
              ctx.stroke()
            }
          }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(6)
        Text {
          width: parent.width
          visible: dp.stats !== null
          text: "\uf017  " + dp.stampLine()
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Text {
          width: parent.width
          visible: dp.netLine() !== ""
          text: "\uf0ac  " + dp.netLine()
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Column {
        width: parent.width
        visible: !!dp.app && (root.procDetail.length > 0 || root.procDetailBusy)
        spacing: Style.space(4)

        Rectangle {
          id: procHeader
          width: parent.width
          height: Style.space(32)
          radius: Style.cornerRadius
          color: procHdrMa.containsMouse ? root.softColor(root.fg, 0.06) : root.softColor(root.fg, 0.035)
          border.width: 1
          border.color: root.softColor(root.fg, 0.07)
          MouseArea {
            id: procHdrMa
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            preventStealing: true
            onPressed: {}
            onClicked: {
              dp.procOpen = !dp.procOpen
              if (!dp.procOpen) dp.procShowAll = false
              dpScroll.contentY = Math.max(0, procHeader.mapToItem(dpInfo, 0, 0).y - Style.space(4))
            }
            Text {
              anchors.left: parent.left
              anchors.leftMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              text: (dp.procOpen ? "\uf078   " : "\uf054   ")
                  + "Running processes  ·  " + root.procDetail.length
              color: root.fg
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }

        Text {
          visible: root.procDetailBusy && root.procDetail.length === 0
          text: "Scanning live processes…"
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }

        Repeater {
          visible: dp.procOpen
          model: dp.procOpen ? dp.procShown() : []
          delegate: Rectangle {
            id: dpProcRow
            width: dpInfo.width
            height: Style.space(50)
            radius: Style.cornerRadius
            // Flat at rest like the app rows; only hover adds a tint.
            color: dpProcHover.containsMouse
                   ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.11)
                   : "transparent"
            Behavior on color { ColorAnimation { duration: 60 } }
            MouseArea {
              id: dpProcHover
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.LeftButton
              cursorShape: root.procOpenPath(modelData) !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor
              preventStealing: true
              // Click reveals the binary with the desktop's default handler.
              onClicked: {
                if (root.procOpenPath(modelData) !== "") {
                  root.revealPath(root.procOpenPath(modelData))
                  dp.lastRevealed = modelData.pid
                  revealTimer.restart()
                }
              }
            }

            // Line 1 — identity on the left, the numbers that matter on the
            // right. The previous layout chained seven unconstrained Texts in a
            // Row, so they overflowed the panel and the last one was clipped
            // mid-word (elide does nothing without a constrained width).
            Item {
              anchors.top: parent.top
              anchors.topMargin: Style.space(7)
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              height: Style.space(16)

              Text {
                id: dpPid
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "#" + modelData.pid
                color: root.fg
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
              Rectangle {
                id: dpStateChip
                anchors.left: dpPid.right
                anchors.leftMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(Style.space(44), dpStateText.implicitWidth + Style.space(12))
                height: Style.space(15)
                radius: height / 2
                color: modelData.state === "Z"
                       ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.14)
                       : Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.12)
                Text {
                  id: dpStateText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: modelData.state_label
                  color: modelData.state === "Z" ? root.urgent : root.dim1
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
              }
              Text {
                anchors.left: dpStateChip.right
                anchors.leftMargin: Style.space(6)
                anchors.right: dpMetrics.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: modelData.user
                color: root.dim1
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }
              // Right-aligned figures: uptime · memory · cpu, most action-relevant
              // last. Width is bounded so nothing can spill past the row.
              Row {
                id: dpMetrics
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(8)
                Text {
                  visible: modelData.elapsed_s > 0
                  anchors.verticalCenter: parent.verticalCenter
                  text: "up " + root.fmtDur(modelData.elapsed_s)
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
                Text {
                  visible: modelData.rss_mb > 0
                  anchors.verticalCenter: parent.verticalCenter
                  text: modelData.rss_mb + " MB"
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
                Text {
                  visible: modelData.cpu_s > 0
                  anchors.verticalCenter: parent.verticalCenter
                  text: (modelData.cpu_s >= 10 ? Math.round(modelData.cpu_s) : modelData.cpu_s) + "s cpu"
                  color: root.dim2
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }
            }

            // Line 2 — the full command line, elided against the real row width, with a
            // brief "Opened" confirmation pinned to the right of the same line.
            Item {
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.top: parent.top
              anchors.topMargin: Style.space(27)
              height: Style.space(14)

              Text {
                id: dpProcCmd
                anchors.left: parent.left
                anchors.right: dpReveal.visible ? dpReveal.left : parent.right
                anchors.rightMargin: dpReveal.visible ? Style.space(6) : 0
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: modelData.cmdline
                // Tints and underlines on hover so the row reads as clickable
                // (clicking opens this binary with the desktop default handler).
                color: dpProcHover.containsMouse && root.procOpenPath(modelData) !== ""
                       ? root.accent : root.dim2
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.underline: dpProcHover.containsMouse && root.procOpenPath(modelData) !== ""
                elide: Text.ElideRight
              }

              Text {
                id: dpReveal
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: dp.lastRevealed === modelData.pid
                         && root.procOpenPath(modelData) !== ""
                text: "\uf00c  Opened"
                color: root.ok
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }

            // Line 3 — only the extras that did not fit above (threads, unit).
            Text {
              visible: (modelData.threads > 1 || (modelData.unit !== "" && modelData.unit))
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.top: parent.top
              anchors.topMargin: Style.space(41)
              textFormat: Text.PlainText
              text: {
                var extra = []
                if (modelData.threads > 1) extra.push(modelData.threads + " threads")
                if (modelData.unit) extra.push(modelData.unit)
                return extra.join("   ·   ")
              }
              color: root.dim2
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }
        }

        Rectangle {
          width: parent.width
          height: Style.space(22)
          radius: Style.space(11)
          visible: dp.procOpen && !dp.procShowAll && dp.procMore() > 0
          color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.08)
          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            preventStealing: true
            onClicked: dp.procShowAll = true
            Text {
              anchors.centerIn: parent
              text: "+ " + dp.procMore() + " more instance(s)"
              color: root.dim2
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }
      }

      // Collapsible glossary. Reference material, so it stays out of the way
      // until asked for — it used to occupy roughly half the panel.
      Rectangle {
        width: parent.width
        height: Style.space(32)
        radius: Style.cornerRadius
        visible: dp.statLegend().length > 0
        color: legendHover.containsMouse ? root.softColor(root.fg, 0.06) : root.softColor(root.fg, 0.035)
        border.width: 1
        border.color: root.softColor(root.fg, 0.07)
        Behavior on color { ColorAnimation { duration: 60 } }
        MouseArea {
          id: legendHover
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          preventStealing: true
          onClicked: {
            dp.legendOpen = !dp.legendOpen
            if (!dp.legendOpen) dpScroll.contentY = Math.max(0, legendToggle.mapToItem(dpInfo, 0, 0).y - Style.space(4))
          }
        }
        Row {
          id: legendToggle
          anchors.left: parent.left
          anchors.leftMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(6)
          Text {
            text: dp.legendOpen ? "\uf078 " : "\uf054 "
            color: root.dim1
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            text: "How to read the values"
            color: root.fg
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }
      }
      Repeater {
        model: dp.legendOpen ? dp.statLegend() : []
        delegate: Row {
          width: parent.width
          leftPadding: Style.space(12)
          spacing: Style.space(6)
          Text {
            width: Style.space(82)
            text: modelData.h
            color: root.dim1
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }
          Text {
            width: parent.width - Style.space(88)
            text: modelData.d
            color: root.dim2
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }
      }
    }
  }
    Rectangle {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(52)
      height: 1
      color: root.softColor(root.fg, 0.07)
    }
    Row {
      id: dpChips
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(12)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(16)
      spacing: Style.space(8)
      ActionChip {
        height: Style.space(28); padX: Style.space(26)
        label: (dp.app && dp.app.disabled) ? "\uf00c  Enable" : "\uf05e  Disable"
        onChosen: {
          if (dp.app && dp.app.disabled) dp.enable(dp.app.name)
          else dp.disable(dp.app.name)
        }
      }
      ActionChip {
        visible: !!(dp.app && dp.app.pids && dp.app.pids.length > 0)
        height: Style.space(28); padX: Style.space(26)
        label: "\uf011  Terminate"
        danger: true
        onChosen: { dp.kill(dp.app.name); dp.close() }
      }
    }
  }

  component ConfirmBar: Item {
    id: cb
    property var pending: []
    signal yes(string name)
    signal no()
    width: parent ? parent.width : 0
    implicitHeight: Style.space(0)
    visible: false

    function show(name) {
      cb.pending = [name]
      cb.visible = true
      cb.implicitHeight = Style.space(40)
    }

    Rectangle {
      anchors.fill: parent
      radius: Style.space(12)
      color: Qt.rgba(root.surface.r, root.surface.g, root.surface.b, 0.97)
      border.width: 1
      border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.55)
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      text: "Disable '" + ((cb.pending && cb.pending[0]) || "") + "'? It will be killed now and blocked every time it starts. Use Enable later to undo."
      color: root.fg
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
    Row {
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)
      ActionChip {
        label: "Yes, disable"
        danger: true
        onChosen: {
          var nm = (cb.pending && cb.pending[0]) || ""
          cb.visible = false; cb.implicitHeight = Style.space(0)
          cb.yes(nm)
        }
      }
      ActionChip {
        label: "Cancel"
        onChosen: { cb.visible = false; cb.implicitHeight = Style.space(0); cb.no() }
      }
    }
  }

  component ColHeader: Item {
    id: ch
    property string leftLabel: "PROCESS"
    property string midLabel: "TRUST"
    height: Style.space(16)
    width: parent ? parent.width : 0

    Rectangle {
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      height: 1
      color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.25)
    }
    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      text: ch.leftLabel
      color: root.dim2
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.subtitle
      font.bold: true
    }
    // TRUST is LEFT-aligned to the leading edge of the same chip slot the rows
    // use, so the header sits directly over the chips.
    Text {
      visible: ch.midLabel !== ""
      anchors.left: parent.left
      anchors.leftMargin: Math.max(Style.space(10),
                                   ch.width - root.trustInset - root.chipSlotW)
      anchors.verticalCenter: parent.verticalCenter
      text: ch.midLabel
      color: root.dim2
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.subtitle
      font.bold: true
    }
    // Right columns are generated from the shared `root.procColumns` model, so
    // each label sits exactly over the matching data cell in ProcRow/AppRow.
    Repeater {
      model: root.procColumns
      delegate: Text {
        anchors.right: parent.right
        anchors.rightMargin: modelData.right
        anchors.verticalCenter: parent.verticalCenter
        width: modelData.width
        horizontalAlignment: Text.AlignHCenter
        text: modelData.label
        color: root.dim2
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }
    }
  }

  component ProcRow: Item {
    id: pr
    property string name: ""
    property string publisher: ""
    property string desc: ""
    property int pid: 0
    property real cpu: 0
    property real mem: 0
    property real io: 0
    property real gpu: 0
    property real net: -1
    property bool ioKnown: true
    property string memText: ""
    property bool verified: false
    property var perms: []
    property int instances: 1
    property bool disabled: false
    property var sparks: []
    property string pkg: ""
    property string exe: ""
    property bool critical: cpu > 80
    property bool hovered: false
    // AppControl's secondary line, fed from the same snapshot fields the apps
    // inventory already exposes.
    readonly property string prSub: pr.publisher || pr.desc || ""
    signal details()
    signal kill(string name)
    signal disable(string name)
    signal enable(string name)
    // Tied to root.procRowH so the fixed-height list math stays exact.
    implicitHeight: root.procRowH
    width: parent ? parent.width : 0

    BorderSurface {
      anchors.fill: parent
      radius: Style.cornerRadius
      // Flat at rest (AppControl separates rows with whitespace, not borders);
      // the tint is reserved for the meaningful "running hot" state and hover.
      color: pr.critical
          ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, pr.hovered ? 0.16 : 0.10)
          : (pr.hovered ? Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.11) : "transparent")
      borderSpec: pr.critical
          ? Border.flat(Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.35), 1)
          : (pr.hovered
              ? Border.flat(Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.3), 1)
              : (pr.disabled
                  ? Border.flat(Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, 0.18), 1)
                  : Border.none()))
      Behavior on color { ColorAnimation { duration: 60 } }
    }
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: pr.hovered = true
      onExited: pr.hovered = false
      onClicked: pr.details()
    }
    // Monogram avatar, matching AppRow, so the process list and the app list read
      // as the same family of rows.
      AppIcon {
        id: prAvatar
        anchors.left: parent.left
        anchors.leftMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        name: pr.name
        pkg: pr.pkg
        exe: pr.exe
        kernel: pr.publisher === "Linux kernel"
      }

      // Two-tone hierarchy, AppControl-style: bold name with a muted secondary
      // line beneath it. Bounded on BOTH sides — left at the row lead, right at
      // the chip slot's leading edge — so a long process name elides instead of
      // running underneath the trust chips.
      Column {
        anchors.left: parent.left
        anchors.leftMargin: root.rowLead
        anchors.right: prTagSlot.left
        anchors.rightMargin: root.nameGap
        anchors.verticalCenter: parent.verticalCenter
        spacing: 1

        Text {
          id: prName
          width: parent.width
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: pr.critical ? "\uf071  " + pr.name : pr.name
          // Load is signalled by the row tint and the CPU pill, not the name, so
          // a verified process never reads as "red/untrusted" just for running hot.
          color: root.fg
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.subtitle
          font.bold: pr.critical
        }
        Text {
          visible: pr.prSub !== ""
          width: parent.width
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: pr.prSub
          color: root.muted
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
      }
      // Fixed-width chip slot pinned to the right edge, with the chips
      // LEFT-aligned inside it. Every row's first chip therefore starts at the
      // same x (a clean column) and extra chips ("×4", Cam/Mic) grow rightward
      // into the reserved headroom instead of shifting the whole set left.
      Item {
        id: prTagSlot
        anchors.right: parent.right
        anchors.rightMargin: root.trustInset
        anchors.verticalCenter: parent.verticalCenter
        width: root.chipSlotW
        height: Style.space(16)
        Row {
          id: prTags
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(4)
      Rectangle {
        visible: pr.disabled
        width: pr.disabled ? prDisTxt.implicitWidth + Style.space(10) : 0
        height: Style.space(14)
        radius: Style.space(7)
        color: Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.14)
        Text {
          id: prDisTxt
          anchors.centerIn: parent
          text: "\uf05e Disabled"
          color: root.dim1
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
      }
      Rectangle {
        visible: pr.verified
        width: pr.verified ? root.trustChipW : 0
        height: root.trustChipH
        radius: root.trustChipR
        // Verified is the normal case, so it is quiet: a small check and the
        // word in a muted tone. Colour is kept for the exceptions (Unsigned).
        color: "transparent"
        border.width: 0
        Text {
          id: prVerTxt
          anchors.left: parent.left
          anchors.leftMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          text: "\uf00c  Verified"
          color: root.softColor(root.ok, 0.75)
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
        }
      }
      Rectangle {
        visible: !pr.verified
        // Identical geometry, weight and icon to the Verified badge above; only
        // the palette differs. Unsigned used to be 2px shorter, unbold, tighter
        // and icon-less, which made it look like a different, smaller badge.
        width: !pr.verified ? root.trustChipW : 0
        height: root.trustChipH
        radius: root.trustChipR
        color: root.warnSoft
        border.width: 1
        border.color: Qt.rgba(root.warn.r, root.warn.g, root.warn.b, 0.45)
        Text {
          id: prUnsTxt
          anchors.centerIn: parent
          text: "\uf071  Unsigned"
          color: root.warn
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }
      Repeater {
        model: pr.perms
        delegate: Rectangle {
          width: modelData === "camera" ? Style.space(40) : (modelData === "mic" ? Style.space(30) : Style.space(52))
          height: Style.space(14)
          radius: Style.space(7)
          color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.10)
          border.width: 1
          border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.4)
          Text {
            anchors.centerIn: parent
            text: modelData === "camera" ? "Cam" : (modelData === "mic" ? "Mic" : modelData)
            color: root.urgent
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
      CountChip { count: pr.instances; name: pr.name; openable: root.drillProcs === null }
      }
    }
    Sparkline {
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("trend")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("trend")
      height: Style.space(14)
      data: pr.sparks
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("pid")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("pid")
      horizontalAlignment: Text.AlignHCenter
      text: pr.pid > 0 ? String(pr.pid) : ""
      color: root.dim1
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("net")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("net")
      horizontalAlignment: Text.AlignHCenter
      // Per-process transfer when known; a dash otherwise (the system-wide
      // total repeated on every row said nothing about the process).
      text: root.cellRate(pr.net, pr.net >= 0)
      color: root.cellColor(pr.net >= 1 ? 1 : 0)
      font.features: { "tnum": 1 }
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("disk")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("disk")
      horizontalAlignment: Text.AlignHCenter
      text: root.cellRate(pr.io, pr.ioKnown)
      color: root.cellColor(Math.round(pr.io))
      font.features: { "tnum": 1 }
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("gpu")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("gpu")
      horizontalAlignment: Text.AlignHCenter
      text: Math.round(pr.gpu) + "%"
      color: root.cellColor(Math.round(pr.gpu))
      font.features: { "tnum": 1 }
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("mem")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("mem")
      horizontalAlignment: Text.AlignHCenter
      text: pr.memText
      color: root.dim1
      font.features: { "tnum": 1 }
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
    }
    Rectangle {
      id: prCpu
      anchors.right: parent.right
      anchors.rightMargin: root.colRight("cpu")
      anchors.verticalCenter: parent.verticalCenter
      width: root.colWidth("cpu")
      height: Style.space(16)
      radius: Style.space(8)
      color: pr.critical ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.14)
                         : Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.10)
      Text {
        anchors.centerIn: parent
        text: Math.round(pr.cpu) + "%"
        color: pr.critical ? root.urgent : root.fg
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }
    }
  }

  // App icon from the icon theme / desktop entry; falls back to a neutral
  // monogram tile (kernel threads get a chip glyph) instead of a random hue.
  component AppIcon: Item {
    id: ai
    property string name: ""
    property string pkg: ""
    property string exe: ""
    property bool kernel: false
    width: root.rowAvatarSize
    height: width
    readonly property string src: ai.kernel ? "" : root.iconFor(ai.name, ai.pkg, ai.exe)
    Image {
      id: aiImg
      anchors.fill: parent
      source: ai.src
      fillMode: Image.PreserveAspectFit
      asynchronous: true
      smooth: true
      mipmap: true
      sourceSize.width: Math.round(width * Screen.devicePixelRatio)
      sourceSize.height: Math.round(height * Screen.devicePixelRatio)
      visible: ai.src !== "" && status === Image.Ready
    }
    Rectangle {
      visible: !aiImg.visible
      anchors.fill: parent
      radius: Math.round(width * 0.28)
      color: root.softColor(root.fg, 0.07)
      border.width: 1
      border.color: root.softColor(root.fg, 0.10)
      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: ai.kernel ? "\uf2db" : (ai.name.length > 0 ? ai.name.replace(/^[^A-Za-z0-9]+/, "").charAt(0).toUpperCase() : "?")
        color: root.dim1
        font.family: root.contentFontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
    }
  }

  component Sparkline: Canvas {
    id: spk
    property var data: []
    onDataChanged: requestPaint()
    onWidthChanged: requestPaint()
    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var w = width, h = height
      var maxV = 1
      for (var i = 0; i < data.length; i++) if (data[i] > maxV) maxV = data[i]
      ctx.beginPath()
      for (var j = 0; j < data.length; j++) {
        var x = j * w / Math.max(1, data.length - 1)
        var v = data[j] < 0 ? 0 : data[j] / maxV
        var y = h - v * (h - 2) - 1
        if (j === 0) ctx.moveTo(x, y)
        else ctx.lineTo(x, y)
      }
      // Close the path down to the baseline and fill it with an accent gradient,
      // giving the AppControl-style filled mini-chart, then re-stroke the crisp
      // line on top (the fill pass must not become the outline).
      ctx.lineTo(w, h)
      ctx.lineTo(0, h)
      ctx.closePath()
      var grad = ctx.createLinearGradient(0, 0, 0, h)
      grad.addColorStop(0, Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.28))
      grad.addColorStop(1, Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.0))
      ctx.fillStyle = grad
      ctx.fill()
      // Re-trace just the line (no baseline) for a clean 1px stroke.
      ctx.beginPath()
      for (var k = 0; k < data.length; k++) {
        var lx = k * w / Math.max(1, data.length - 1)
        var lv = data[k] < 0 ? 0 : data[k] / maxV
        var ly = h - lv * (h - 2) - 1
        if (k === 0) ctx.moveTo(lx, ly)
        else ctx.lineTo(lx, ly)
      }
      ctx.strokeStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.85)
      ctx.lineWidth = 1
      ctx.stroke()
    }
  }

  // ---- History graph with time-domain zoom/pan/scrub + hover + drill.
  component HistoryGraph: Canvas {
    id: hg
    property var pts: []
    property var events: []
    property color lineColor: root.accent
    property color dangerColor: root.urgent
    property real dangerThreshold: -1
    property int maxValue: 100
    property string unit: "%"
    property int windowSecs: 3600
    signal drilled(var ts)

    property real viewStart: -1
    property real viewEnd: -1
    readonly property bool zoomed: viewStart >= 0 && viewEnd > viewStart
    readonly property real minZoomSpan: 15

    // ---- Live tail -------------------------------------------------------
    // The time domain ends at the wall clock rather than at the newest sample,
    // so the plot glides instead of jumping once per sample. It is repainted
    // about four times per pixel of movement, which looks continuous; at the
    // screen's full frame rate it would redraw the same picture 60 times a
    // second for nothing.
    property real liveNow: Date.now() / 1000
    Timer {
      interval: Math.max(50, Math.min(5000, hg.windowSecs * 250 / hg.plotW))
      repeat: true
      triggeredOnStart: true
      running: !hg.zoomed && root.open && root.activeTab === 0
      onTriggered: hg.liveNow = Date.now() / 1000
    }

    // Plot padding is shared by drawing and hit-testing. timeAtX() inverts the
    // same mapping onPaint uses, and it used to work off the full width and
    // ignore these 8px pads — a miss of up to ~12 minutes at the right edge of
    // the 24h view, which is exactly where a live graph draws the eye (and where
    // every tooltip and drill-down reads its timestamp from).
    readonly property real leftPad: 8
    readonly property real rightPad: 8
    readonly property real plotW: Math.max(10, width - leftPad - rightPad)

    // How far the live domain may outrun the newest sample. Healthy lag is one
    // poll + roll-cache interval (a few tens of seconds); without a ceiling, a
    // suspended machine or a stalled collector would slide every point off the
    // left edge and the chart would render empty until an hour of fresh data
    // accumulated.
    readonly property real maxLiveGap: Math.max(120, hg.windowSecs / 100)

    onWindowSecsChanged: resetView()
    onPtsChanged: requestPaint()
    onEventsChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    // The domain now advances on its own every frame while live, so these two
    // are the handlers that actually drive the scroll. Without them the plot
    // would only ever repaint when a new sample happened to land.
    onDomStartChanged: requestPaint()
    onDomEndChanged: requestPaint()

    function resetView() { viewStart = -1; viewEnd = -1; requestPaint() }

    function dataStart() { return hg.pts.length ? hg.pts[0].ts : 0 }
    function dataEnd() { return hg.pts.length ? hg.pts[hg.pts.length - 1].ts : 0 }
    // Ends at the wall clock, but never behind the data: if the clock reads
    // earlier than the newest sample (clock skew, a suspended machine) the max()
    // keeps that sample inside the view instead of scrolling it off the right edge.
    // Reading liveNow here is what puts it inside domEnd's binding dependency set,
    // so every heartbeat frame re-evaluates domEnd -> onDomEndChanged ->
    // requestPaint(). That chain is what makes the graph glide.
    // The maxLiveGap ceiling keeps a stalled collector (or a clock jump after
    // resume) from scrolling the whole plot out of view: past the ceiling the
    // domain freezes at dataEnd + maxLiveGap instead of chasing "now".
    function fullEnd() {
      var de = hg.dataEnd()
      if (de <= 0) return hg.liveNow
      return Math.max(de, Math.min(hg.liveNow, de + hg.maxLiveGap))
    }
    function fullStart() {
      var de = hg.fullEnd()
      if (de <= 0) return Math.floor(Date.now() / 1000) - hg.windowSecs
      var fs = de - hg.windowSecs
      var ds = hg.dataStart()
      return ds > fs ? ds : fs
    }
    function domainStart() { return hg.zoomed ? hg.viewStart : hg.fullStart() }
    function domainEnd() { return hg.zoomed ? hg.viewEnd : hg.fullEnd() }

    // Property-backed forms of domainStart()/domainEnd() so external bindings
    // (e.g. the temperature strip) re-evaluate on zoom/pan instead of calling
    // the functions (function calls aren't tracked by the binding engine).
    // These also carry the live scroll out to the temperature strip for free.
    readonly property real domStart: hg.zoomed ? hg.viewStart : hg.fullStart()
    readonly property real domEnd: hg.zoomed ? hg.viewEnd : hg.fullEnd()

    function timeAtX(x) {
      var s = hg.domainStart(), e = hg.domainEnd()
      return s + (e - s) * (x - hg.leftPad) / hg.plotW
    }

    function panBy(seconds) {
      var span = hg.viewEnd - hg.viewStart
      var fs = hg.fullStart(), fe = hg.fullEnd()
      var ns = hg.viewStart + seconds
      if (ns < fs) ns = fs
      if (ns > fe - span) ns = fe - span
      if (ns < fs) ns = fs
      hg.viewStart = ns
      hg.viewEnd = ns + span
      hg.requestPaint()
    }

    function zoomTo(t1, t2) {
      if (t2 < t1) { var t = t1; t1 = t2; t2 = t }
      var span = t2 - t1
      if (span < hg.minZoomSpan) {
        var c = (t1 + t2) / 2
        t1 = c - hg.minZoomSpan / 2
        t2 = c + hg.minZoomSpan / 2
        span = hg.minZoomSpan
      }
      var fs = hg.fullStart(), fe = hg.fullEnd()
      if (t1 < fs) { t1 = fs; t2 = t1 + span }
      if (t2 > fe) { t2 = fe; t1 = t2 - span }
      if (t1 < fs) t1 = fs
      hg.viewStart = t1
      hg.viewEnd = Math.max(t1 + 1, t2)
      hg.requestPaint()
    }

    function wheelZoom(x, up) {
      var fs = hg.fullStart(), fe = hg.fullEnd()
      var fullSpan = fe - fs
      if (fullSpan <= 0) return
      var span = hg.domainEnd() - hg.domainStart()
      var f = up ? 0.75 : 1.3333
      var ns = Math.max(hg.minZoomSpan, Math.min(Math.max(fullSpan, hg.minZoomSpan), span * f))
      var t = hg.timeAtX(x)
      var frac = span > 0 ? (t - hg.domainStart()) / span : 0.5
      var nStart = t - frac * ns
      if (nStart < fs) nStart = fs
      if (nStart > fe - ns) nStart = fe - ns
      if (nStart < fs) nStart = fs
      hg.viewStart = nStart
      hg.viewEnd = nStart + ns
      hg.requestPaint()
    }

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var w = width, h = height
      // topPad only needs to clear the topmost y-axis label. The event markers sit
      // just INSIDE the plot with their guide running continuously down to the
      // curve — an earlier version floated the dot above the top gridline and
      // started the guide below it, which left a visible gap at the axis.
      var topPad = 8, bottomPad = 18
      var leftPad = hg.leftPad, rightPad = hg.rightPad
      var plotW = hg.plotW
      var plotH = Math.max(10, h - bottomPad - topPad)
      // Read the domain ONCE per repaint. onPaint used to call domainStart()
      // inside every point loop, which meant several thousand Date.now() calls
      // per frame at 60Hz, and meant ds / spanT / the axis labels / the event
      // markers could each be taken from a slightly different instant — which
      // quietly breaks the assumption that x is a function of a single span.
      var sT = hg.domainStart(), eT = hg.domainEnd()
      var spanT = Math.max(1, eT - sT)
      var yMax = hg.maxValue > 0 ? hg.maxValue : 10
      if (hg.maxValue < 0) {
        var mx = 0
        for (var i = 0; i < hg.pts.length; i++) if (hg.pts[i].v > mx) mx = hg.pts[i].v
        yMax = Math.max(10, mx * 1.15)
      }

      // Gridlines: hairline dashes, baseline solid; the top label carries the unit.
      ctx.lineWidth = 1
      var steps = 4
      for (var gi = 0; gi <= steps; gi++) {
        var gv = yMax * gi / steps
        var gy = topPad + plotH - gv / yMax * plotH
        ctx.strokeStyle = Qt.rgba(root.dim1.r, root.dim1.g, root.dim1.b, gi === 0 ? 0.16 : 0.07)
        if (ctx.setLineDash) ctx.setLineDash(gi === 0 ? [] : [3, 4])
        ctx.beginPath()
        ctx.moveTo(leftPad, gy + 0.5)
        ctx.lineTo(w - rightPad, gy + 0.5)
        ctx.stroke()
        ctx.fillStyle = Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.9)
        ctx.font = "10px " + root.contentFontFamily
        ctx.textAlign = "right"
        var gl = gv < 10 ? ("" + (gv % 1 !== 0 ? gv.toFixed(1) : Math.round(gv))) : ("" + Math.round(gv))
        if (gi === steps && hg.unit) gl += " " + hg.unit
        // Top label sits just under its line so it is never clipped.
        if (gi > 0) ctx.fillText(gl, w - rightPad - 2, gi === steps ? gy + 11 : gy - 3)
      }
      if (ctx.setLineDash) ctx.setLineDash([])

      ctx.fillStyle = root.dim2
      ctx.textAlign = "center"
      var xTicks = 4
      for (var xi = 0; xi <= xTicks; xi++) {
        var t = sT + spanT * xi / xTicks
        var tx = leftPad + plotW * xi / xTicks
        var label = hg.windowSecs > 86400 && spanT > 172800
            ? Qt.formatDateTime(new Date(t * 1000), "ddd d MMM")
            : hg.windowSecs >= 86400
            ? Qt.formatDateTime(new Date(t * 1000), "dd/MM HH:mm")
            : Qt.formatTime(new Date(t * 1000), "HH:mm")
        // The outer labels line up with the plot's edges, so they stay whole.
        ctx.textAlign = xi === 0 ? "left" : xi === xTicks ? "right" : "center"
        ctx.fillText(label, tx, h - 4)
      }

      if (hg.pts.length < 2) return
      var gapT = root.gapFor(hg.pts)

      // Subtle gradient fill under the curve (own closed path, so the stroke
      // below stays a crisp single line instead of a filled outline).
      ctx.beginPath()
      var fStarted = false
      var lastFillX = leftPad
      for (var fi = 0; fi < hg.pts.length; fi++) {
        var fp = hg.pts[fi]
        var fX = leftPad + (fp.ts - sT) / spanT * plotW
        var fY = topPad + plotH - Math.max(0, Math.min(yMax, fp.v)) / yMax * plotH
        if (fStarted && fp.ts - hg.pts[fi - 1].ts > gapT) {
          ctx.lineTo(lastFillX, topPad + plotH)
          ctx.lineTo(fX, topPad + plotH)
        }
        lastFillX = fX
        if (!fStarted) { ctx.moveTo(fX, fY); fStarted = true }
        else ctx.lineTo(fX, fY)
      }
      // Close at the LAST DATA POINT, not the right edge. The domain now ends at
      // the wall clock, so there is normally a trailing gap between the newest
      // sample and the plot edge; closing at the edge would smear the gradient
      // under that empty gap and make the curve look like it reached "now".
      ctx.lineTo(lastFillX, topPad + plotH)
      ctx.lineTo(leftPad, topPad + plotH)
      ctx.closePath()
      // Gradient spans from the curve's highest point to the baseline, so
      // the fill is visible however low the data sits in the plot.
      var peakV = 0
      for (var pk = 0; pk < hg.pts.length; pk++) if (hg.pts[pk].v > peakV) peakV = hg.pts[pk].v
      var peakY = topPad + plotH - Math.max(0, Math.min(yMax, peakV)) / yMax * plotH
      var grad = ctx.createLinearGradient(0, peakY, 0, topPad + plotH)
      grad.addColorStop(0, Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.34))
      grad.addColorStop(0.6, Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.08))
      grad.addColorStop(1, Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.0))
      ctx.fillStyle = grad
      ctx.fill()

      // Clean single-pixel-width line overlay in accent color.
      ctx.beginPath()
      var started = false
      for (var li = 0; li < hg.pts.length; li++) {
        var lp = hg.pts[li]
        var lX = leftPad + (lp.ts - sT) / spanT * plotW
        var lY = topPad + plotH - Math.max(0, Math.min(yMax, lp.v)) / yMax * plotH
        if (!started || lp.ts - hg.pts[li - 1].ts > gapT) { ctx.moveTo(lX, lY); started = true }
        else ctx.lineTo(lX, lY)
      }
      ctx.strokeStyle = hg.lineColor
      ctx.lineWidth = 1.75
      ctx.lineJoin = "round"
      ctx.lineCap = "round"
      ctx.stroke()

      // Hover crosshair: dashed vertical guide + a ringed dot on the curve at
      // the nearest sample (the value bubble is drawn by the hover tooltip).
      if (hg.hoverPointerX >= leftPad && hg.hoverPointerX <= w - rightPad && hg.dragStart < 0) {
        var hT = sT + (hg.hoverPointerX - leftPad) / plotW * spanT
        var hb = null, hd = 1e18
        for (var hi = 0; hi < hg.pts.length; hi++) {
          var hdd = Math.abs(hg.pts[hi].ts - hT)
          if (hdd < hd) { hd = hdd; hb = hg.pts[hi] }
        }
        if (hb) {
          var hX = leftPad + (hb.ts - sT) / spanT * plotW
          var hY = topPad + plotH - Math.max(0, Math.min(yMax, hb.v)) / yMax * plotH
          ctx.strokeStyle = Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.22)
          ctx.lineWidth = 1
          if (ctx.setLineDash) ctx.setLineDash([2, 3])
          ctx.beginPath()
          ctx.moveTo(Math.round(hX) + 0.5, topPad)
          ctx.lineTo(Math.round(hX) + 0.5, topPad + plotH)
          ctx.stroke()
          if (ctx.setLineDash) ctx.setLineDash([])
          ctx.beginPath()
          ctx.arc(hX, hY, 6, 0, Math.PI * 2)
          ctx.fillStyle = Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.22)
          ctx.fill()
          ctx.beginPath()
          ctx.arc(hX, hY, 3.2, 0, Math.PI * 2)
          ctx.fillStyle = hg.lineColor
          ctx.fill()
          ctx.lineWidth = 1.5
          ctx.strokeStyle = root.surface
          ctx.stroke()
        }
      }

      // Spike highlight: any span whose values cross the danger threshold is
      // re-stroked in the danger color (segments, not a second series).
      if (hg.dangerThreshold > 0) {
        ctx.strokeStyle = hg.dangerColor
        ctx.lineWidth = 2
        var hot = false
        for (var di = 0; di < hg.pts.length; di++) {
          var dpt = hg.pts[di]
          var dX = leftPad + (dpt.ts - sT) / spanT * plotW
          var dY = topPad + plotH - Math.max(0, Math.min(yMax, dpt.v)) / yMax * plotH
          if (dpt.v >= hg.dangerThreshold) {
            if (!hot) { ctx.beginPath(); ctx.moveTo(dX, dY); hot = true }
            else ctx.lineTo(dX, dY)
          } else if (hot) {
            ctx.stroke()
            hot = false
          }
        }
        if (hot) ctx.stroke()
      }

      // Event markers. Previously a hard 8px diamond straddling the top axis
      // plus a 1px guide line at 0.22 alpha — both read as a stray artifact
      // rather than a designed element. Now each event gets:
      //   * a vertical guide that fades out toward the curve (gradient stroke,
      //     strongest at the top where the label sits, gone by the data), and
      //   * a small ringed dot below the axis that reads as a precise, quiet
      //     marker instead of a blunt shape sitting on the line.
      if (hg.events && hg.events.length) {
        for (var pi = 0; pi < hg.events.length; pi++) {
          var ev2 = hg.events[pi]
          if (ev2.ts < sT || ev2.ts > eT) continue
          var pinX = leftPad + (ev2.ts - sT) / spanT * plotW
          var pinVal = -1
          for (var bi2 = 0; bi2 < hg.pts.length; bi2++) {
            if (hg.pts[bi2].ts <= ev2.ts) pinVal = hg.pts[bi2].v
            else {
              if (bi2 > 0 && hg.pts[bi2].ts !== hg.pts[bi2 - 1].ts) {
                var f2 = (ev2.ts - hg.pts[bi2 - 1].ts) / (hg.pts[bi2].ts - hg.pts[bi2 - 1].ts)
                pinVal = hg.pts[bi2 - 1].v + f2 * (hg.pts[bi2].v - hg.pts[bi2 - 1].v)
              } else pinVal = hg.pts[bi2].v
              break
            }
          }
          var pinCol = root.eventTypeColor(ev2.kind || ev2.type || "")
          // Where the guide meets the curve (or the plot floor if the event
          // predates the data).
          var pinBase = pinVal >= 0
              ? topPad + plotH - Math.max(0, Math.min(yMax, pinVal)) / yMax * plotH
              : topPad + plotH - 1
          // Guide starts at the marker itself so the dot and its trail read as one
          // connected mark.
          var pinTop = topPad + 8
          var pinEnd = Math.max(pinTop, pinBase - 4)
          // Gradient guide: opaque-ish at the marker, fading to nothing where
          // it reaches the data, so it guides the eye instead of cutting it.
          var guide = ctx.createLinearGradient(0, pinTop, 0, pinEnd)
          guide.addColorStop(0, root.hexRgba(pinCol, 0.5))
          guide.addColorStop(1, root.hexRgba(pinCol, 0.0))
          ctx.strokeStyle = guide
          ctx.lineWidth = 1.5
          ctx.beginPath()
          ctx.moveTo(pinX, pinTop)
          ctx.lineTo(pinX, pinEnd)
          ctx.stroke()
          // Ringed dot marker at the head of its own guide, inside the plot.
          var mY = topPad + 8
          var mR = 3
          ctx.fillStyle = root.hexRgba(pinCol, 0.95)
          ctx.beginPath()
          ctx.arc(pinX, mY, mR, 0, Math.PI * 2)
          ctx.fill()
          // Soft outer halo for depth, then a crisp surface-coloured centre so
          // the dot reads as a ring rather than a flat blob.
          ctx.strokeStyle = root.hexRgba(pinCol, 0.28)
          ctx.lineWidth = 1
          ctx.beginPath()
          ctx.arc(pinX, mY, mR + 2.5, 0, Math.PI * 2)
          ctx.stroke()
          ctx.fillStyle = root.surface
          ctx.beginPath()
          ctx.arc(pinX, mY, mR - 1.4, 0, Math.PI * 2)
          ctx.fill()
        }
      }

      // Drag-to-select band. Soft vertical gradient with brighter edges rather than
      // a flat fill inside a hard square outline, so the selection reads as a
      // deliberate region instead of a debugging rectangle.
      if (dragStart >= 0 && !hg.zoomed) {
        var bX = Math.min(dragStart, dragCur)
        var bW = Math.abs(dragCur - dragStart)
        if (bW > 0) {
          var band = ctx.createLinearGradient(bX, 0, bX + bW, 0)
          band.addColorStop(0, Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.16))
          band.addColorStop(0.5, Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.07))
          band.addColorStop(1, Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.16))
          ctx.fillStyle = band
          ctx.fillRect(bX, topPad, bW, plotH)
          ctx.strokeStyle = Qt.rgba(hg.lineColor.r, hg.lineColor.g, hg.lineColor.b, 0.45)
          ctx.lineWidth = 1
          ctx.beginPath()
          ctx.moveTo(bX + 0.5, topPad)
          ctx.lineTo(bX + 0.5, topPad + plotH)
          ctx.moveTo(bX + bW - 0.5, topPad)
          ctx.lineTo(bX + bW - 0.5, topPad + plotH)
          ctx.stroke()
        }
      }

    }

    property real dragStart: -1
    property real dragCur: -1
    property bool dragMoved: false
    property real hoverPointerX: -1
    onHoverPointerXChanged: requestPaint()
    signal rangeSelected(real t1, real t2)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton
      cursorShape: Qt.CrossCursor

      onEntered: {
        hg.hoverPointerX = 0
        hg.requestPaint()
      }
      onExited: {
        hg.hoverPointerX = -1
        hg.requestPaint()
        tip.hide()
      }
      onPositionChanged: function(mouse) {
        if (hg.dragStart >= 0) {
          if (hg.zoomed) {
            var movedT = hg.timeAtX(mouse.x)
            var startT = hg.timeAtX(hg.dragStart)
            hg.panBy(movedT - startT)
            hg.dragStart = mouse.x
          } else {
            if (!hg.dragMoved && Math.abs(mouse.x - hg.dragStart) >= 6) hg.dragMoved = true
            hg.dragCur = mouse.x
            hg.requestPaint()
          }
        } else {
          hg.hoverPointerX = mouse.x
          hg.requestPaint()
          tip.showAt(hg.timeAtX(mouse.x), mouse.x, mouse.y)
        }
      }
      onPressed: function(mouse) {
        hg.dragStart = mouse.x
        hg.dragCur = mouse.x
        hg.dragMoved = false
      }
      onReleased: function(mouse) {
        if (hg.dragStart < 0) return
        var startX = hg.dragStart
        hg.dragStart = -1
        hg.dragCur = -1
        if (hg.dragMoved) {
          if (!hg.zoomed) {
            hg.zoomTo(hg.timeAtX(startX), hg.timeAtX(mouse.x))
            hg.rangeSelected(hg.viewStart, hg.viewEnd)
          }
          hg.dragMoved = false
          hg.requestPaint()
        } else {
          if (hg.dataEnd() > 0) {
            hg.drilled(hg.timeAtX(mouse.x))
          }
        }
      }
      onDoubleClicked: hg.resetView()
      onWheel: function(wheel) {
        hg.wheelZoom(wheel.x, wheel.angleDelta.y > 0)
      }
    }

    // Zoomed in: the range on show and a solid button back to the full chart.
    // It sits below the marker lane, above everything painted in the plot.
    Row {
      z: 40
      visible: hg.zoomed
      x: hg.leftPad + Style.space(4)
      y: Style.space(24)
      spacing: Style.space(6)
      Rectangle {
        id: zoomReset
        width: zoomResetText.implicitWidth + Style.space(28)
        height: Style.space(30)
        radius: height / 2
        color: zoomResetMa.containsMouse ? Qt.lighter(root.accent, 1.12) : root.accent
        Text {
          id: zoomResetText
          anchors.centerIn: parent
          text: "\uf0e2  " + root.tr("chart.reset")
          color: root.onAccent
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.body
          font.bold: true
        }
        MouseArea {
          id: zoomResetMa
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onEntered: tip.hide()
          onClicked: hg.resetView()
        }
      }
      Rectangle {
        width: zoomSpan.implicitWidth + Style.space(22)
        height: zoomReset.height
        radius: height / 2
        color: root.surface
        border.width: 1
        border.color: root.softColor(root.accent, 0.55)
        Text {
          id: zoomSpan
          anchors.centerIn: parent
          text: hg.zoomed ? root.fmtTime(hg.viewStart) + " – " + root.fmtTime(hg.viewEnd) : ""
          color: root.fg
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          font.features: { "tnum": 1 }
        }
      }
    }

    // Hover tooltip. Themed via Commons.Color.tooltip.* + a BorderSurface border spec
    // so it matches the running theme (it used to be a hardcoded dark card).
    // Layout follows AppControl: a header row (timestamp left, value right) then
    // a ranked list of the top processes with a dot avatar + name on the left and
    // a bold right-aligned figure, then a muted "N others" overflow line.
    BorderSurface {
      id: tip
      z: 50
      visible: false
      width: Style.space(250)
      implicitHeight: tipCol.implicitHeight + Style.space(16)
      radius: Style.cornerRadius
      color: Commons.Color.tooltip.background
      borderSpec: root.tipBorderSpec
      property var tipRows: []
      property int tipTotal: 0
      Column {
        id: tipCol
        anchors.fill: parent
        anchors.margins: Style.space(10)
        spacing: Style.space(4)
        // Header: timestamp left, bold value right.
        Item {
          width: tip.width - Style.space(20)
          height: Math.max(tipTime.implicitHeight, tipValue.implicitHeight)
          Text {
            id: tipTime
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.rgba(Commons.Color.tooltip.text.r, Commons.Color.tooltip.text.g, Commons.Color.tooltip.text.b, 0.75)
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            id: tipValue
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            color: Commons.Color.tooltip.text
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }
        }
        // Ranked list of top processes at this moment.
        Repeater {
          model: tip.tipRows
          delegate: Item {
            required property var modelData
            width: tip.width - Style.space(20)
            height: Style.space(20)
            Rectangle {
              id: tipDot
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(14)
              height: width
              radius: width / 2
              color: root.avatarColor(modelData.name)
              Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: modelData.name.length > 0 ? modelData.name.charAt(0).toUpperCase() : "?"
                color: root.onColor(root.avatarColor(modelData.name))
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }
            Text {
              anchors.left: tipDot.right
              anchors.leftMargin: Style.space(6)
              anchors.right: tipPct.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: modelData.name
              color: Commons.Color.tooltip.text
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
            Text {
              id: tipPct
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.pctText
              color: Commons.Color.tooltip.text
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }
        Text {
          id: tipMore
          visible: tip.tipTotal > tip.tipRows.length
          width: tip.width - Style.space(20)
          text: tip.tipTotal > tip.tipRows.length
              ? "Click the graph to see " + (tip.tipTotal - tip.tipRows.length) + " others"
              : ""
          color: Qt.rgba(Commons.Color.tooltip.text.r, Commons.Color.tooltip.text.g, Commons.Color.tooltip.text.b, 0.6)
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Text {
          id: tipEvents
          width: tip.width - Style.space(20)
          color: root.info
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          visible: false
        }
      }
      function showAt(ts, x, y) {
        var near = null
        for (var i = 0; i < hg.pts.length; i++) {
          if (hg.pts[i].ts >= ts) { near = hg.pts[i]; break }
        }
        if (!near && hg.pts.length) near = hg.pts[hg.pts.length - 1]
        if (!near) return
        tipTime.text = Qt.formatDateTime(new Date(near.ts * 1000), "HH:mm:ss") + ", " + Qt.formatDate(new Date(near.ts * 1000), "d MMM")
        tipValue.text = (root.selMetric === "disk" || root.selMetric === "net") ? Model.fmtRate(near.v)
                        : Math.round(near.v) + hg.unit
        var top = []
        var total = 0
        var sel = root.nearestSnap(near.ts)
        if (sel && sel.procs) {
          var arr = sel.procs.slice()
          var tipNet = root.selMetric === "net"
          var tipIo = root.selMetric === "disk"
          arr.sort(function(a, b) {
            if (tipNet) {
              var an2 = (a.nr || 0) + (a.nt || 0)
              var bn2 = (b.nr || 0) + (b.nt || 0)
              if (bn2 !== an2) return bn2 - an2
            }
            if (tipIo) {
              var ai2 = (a.io_kbs || 0)
              var bi2 = (b.io_kbs || 0)
              if (bi2 !== ai2) return bi2 - ai2
            }
            return b.cpu - a.cpu
          })
          total = arr.length
          // Build the ranked rows (name + preformatted figure) for the Repeater.
          var rows = []
          for (var k = 0; k < arr.length && k < 4; k++) {
            var p = arr[k]
            rows.push({ name: p.name,
                        pctText: tipNet ? Math.round((p.nr || 0) + (p.nt || 0)) + " KB/s"
                                        : tipIo ? Math.round(p.io_kbs || 0) + " KB/s"
                                                 : Math.round(p.cpu) + "%" })
          }
          top = rows
        }
        tip.tipRows = top
        tip.tipTotal = total
        // Pinned events near this moment (the 3 closest within ±5 min).
        var pins = []
        for (var pi = 0; pi < hg.events.length; pi++) {
          var pe = hg.events[pi]
          var pd = Math.abs(pe.ts - near.ts)
          if (pd > 300) continue
          pins.push({ d: pd, e: pe })
        }
        pins.sort(function(a, b) { return a.d - b.d })
        var ptxt = ""
        for (var q = 0; q < pins.length && q < 3; q++) {
          var pev = pins[q].e
          ptxt += (q > 0 ? "\n" : "") + "◆ " + Qt.formatTime(new Date(pev.ts * 1000), "HH:mm")
              + "  " + (pev.app || pev.msg || pev.kind)
        }
        tipEvents.text = ptxt
        tipEvents.visible = ptxt.length > 0
        tip.visible = true
        tip.parent = hg
        tip.width = Style.space(250)
        var px = x - tip.width / 2
        if (px < 4) px = 4
        if (px > hg.width - tip.width - 4) px = hg.width - tip.width - 4
        tip.x = px
        tip.y = y - tip.height - 22
        if (tip.y < 4) tip.y = y + 12
      }
      function hide() { tip.visible = false }
    }
  }

  // ---- Mini overview: full-history sparkline with a draggable selection band.
  component MiniOverview: Item {
    id: mo
    property var pts: []
    property var graph: null
    // Without this the mini overview's sparkline is frozen whenever new samples
    // arrive — its only repaint triggers were the zoom/pan Connections below, so
    // it updated solely when you happened to scrub. On a live chart that meant the
    // overview never actually tracked the data.
    onPtsChanged: moCan.requestPaint()

    Canvas {
      id: moCan
      anchors.fill: parent
      onWidthChanged: requestPaint()
      onHeightChanged: requestPaint()
      onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        var w = width, h = height
        ctx.fillStyle = Qt.rgba(root.dim2.r, root.dim2.g, root.dim2.b, 0.06)
        ctx.fillRect(0, 0, w, h)
        if (!mo.pts.length) return
        var mx = 0
        for (var i = 0; i < mo.pts.length; i++) if (mo.pts[i].v > mx) mx = mo.pts[i].v
        if (mx <= 0) return
        ctx.beginPath()
        for (var j = 0; j < mo.pts.length; j++) {
          var x = j * w / Math.max(1, mo.pts.length - 1)
          var y = h - 2 - mo.pts[j].v / mx * (h - 4)
          if (j === 0) ctx.moveTo(x, y)
          else ctx.lineTo(x, y)
        }
        ctx.strokeStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.45)
        ctx.lineWidth = 1
        ctx.stroke()

        var g = mo.graph
        if (!g) return
        var fs = g.fullStart(), fe = g.fullEnd()
        var span = Math.max(1, fe - fs)
        var s = g.zoomed ? g.viewStart : fs
        var e = g.zoomed ? g.viewEnd : fe
        var bx = (s - fs) / span * w
        var bw = (e - s) / span * w
        ctx.fillStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.12)
        ctx.fillRect(bx, 0, bw, h)
        ctx.fillStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.85)
        ctx.fillRect(bx, 0, 2, h)
        ctx.fillRect(bx + bw - 2, 0, 2, h)
        ctx.fillRect(bx, h - 3, bw, 3)
      }
    }
    MouseArea {
      id: moMouse
      anchors.fill: parent
      property int grip: 0
      onPressed: function(mouse) {
        var g = mo.graph
        if (!g) return
        var fs = g.fullStart(), fe = g.fullEnd()
        var span = Math.max(1, fe - fs)
        var w = width
        var s = g.zoomed ? g.viewStart : fs
        var e = g.zoomed ? g.viewEnd : fe
        var bx = (s - fs) / span * w
        var bw = (e - s) / span * w
        grip = mouse.x < bx + 8 ? -1 : (mouse.x > bx + bw - 8 ? 1 : 0)
      }
      onPositionChanged: function(mouse) {
        var g = mo.graph
        if (!g || g.dataEnd() <= 0) return
        var fs = g.fullStart(), fe = g.fullEnd()
        var span = Math.max(1, fe - fs)
        var w = width
        var t = fs + span * mouse.x / w
        var s = g.zoomed ? g.viewStart : fs
        var e = g.zoomed ? g.viewEnd : fe
        var d = e - s
        if (grip === -1) {
          g.viewStart = Math.min(t, e - Math.max(10, d))
        } else if (grip === 1) {
          g.viewEnd = Math.max(t, s + Math.max(10, d))
        } else {
          g.viewStart = Math.max(fs, Math.min(fe - d, t - d / 2))
          g.viewEnd = g.viewStart + d
        }
        g.requestPaint()
      }
      onReleased: { grip = 0 }
    }
    Connections {
      target: mo.graph
      function onViewStartChanged() { moCan.requestPaint() }
      function onViewEndChanged() { moCan.requestPaint() }
    }
  }

  // Thin CPU/GPU temperature readout that shares the main graph's time domain,
  // so scrubbing/zooming the chart re-scopes it automatically via graph.domStart/domEnd.
  // CPU / GPU temperature strip under the main chart. Each sensor has its
  // own colour, and a legend chip shows its latest reading so the values are
  // readable at a glance; the scale (min–max) sits on the right.
  component TemperatureStrip: Item {
    id: ts
    property var pts: []
    property real domainStart: -1
    property real domainEnd: -1
    readonly property color cpuColor: root.accent
    readonly property color gpuColor: root.warn
    readonly property var last: ts.pts.length ? ts.pts[ts.pts.length - 1] : null
    readonly property bool hasGpu: {
      for (var i = 0; i < ts.pts.length; i++) if (ts.pts[i].gtemp > 0) return true
      return false
    }
    property real minT: 0
    property real maxT: 0
    onPtsChanged: tsCanvas.requestPaint()
    onDomainStartChanged: tsCanvas.requestPaint()
    onDomainEndChanged: tsCanvas.requestPaint()
    onWidthChanged: tsCanvas.requestPaint()

    Canvas {
      id: tsCanvas
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: parent.height - Style.space(20)
      onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        if (ts.pts.length < 2 || ts.domainEnd <= ts.domainStart) return
        var leftPad = 8, rightPad = 8, topPad = 4, botPad = 4
        var plotW = width - leftPad - rightPad
        var plotH = height - topPad - botPad
        // Scale from the 3rd–100th percentile so a few stray low readings
        // (e.g. a wrong sensor before a fix) can't flatten the whole strip;
        // anything below the floor is drawn on the bottom edge.
        var vals = []
        for (var i = 0; i < ts.pts.length; i++) {
          if (ts.pts[i].ctemp > 0) vals.push(ts.pts[i].ctemp)
          if (ts.pts[i].gtemp > 0) vals.push(ts.pts[i].gtemp)
        }
        if (vals.length < 2) return
        vals.sort(function(a, b) { return a - b })
        var minT = vals[Math.floor(vals.length * 0.03)]
        var maxT = vals[vals.length - 1]
        if (maxT - minT < 4) { var mid = (maxT + minT) / 2; minT = mid - 2; maxT = mid + 2 }
        ts.minT = minT; ts.maxT = maxT
        var spanT = ts.domainEnd - ts.domainStart

        // Faint band behind the plot so the strip reads as its own lane.
        ctx.fillStyle = Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.025)
        ctx.fillRect(0, 0, width, height)

        var gapT = root.gapFor(ts.pts)
        function drawLine(key, color, alphaFill) {
          var xs = [], ys = [], at = []
          for (var i = 0; i < ts.pts.length; i++) {
            var p = ts.pts[i]
            if (!(p[key] > 0)) continue
            at.push(p.ts)
            xs.push(leftPad + (p.ts - ts.domainStart) / spanT * plotW)
            ys.push(topPad + plotH - Math.max(0, p[key] - minT) / (maxT - minT) * plotH)
          }
          if (xs.length < 2) return
          ctx.beginPath()
          ctx.moveTo(xs[0], ys[0])
          for (var j = 1; j < xs.length; j++) {
            if (at[j] - at[j - 1] > gapT) { ctx.lineTo(xs[j - 1], topPad + plotH); ctx.lineTo(xs[j], topPad + plotH) }
            ctx.lineTo(xs[j], ys[j])
          }
          ctx.lineTo(xs[xs.length - 1], topPad + plotH)
          ctx.lineTo(xs[0], topPad + plotH)
          ctx.closePath()
          ctx.fillStyle = Qt.rgba(color.r, color.g, color.b, alphaFill)
          ctx.fill()
          ctx.beginPath()
          ctx.moveTo(xs[0], ys[0])
          for (var k = 1; k < xs.length; k++) at[k] - at[k - 1] > gapT ? ctx.moveTo(xs[k], ys[k]) : ctx.lineTo(xs[k], ys[k])
          ctx.strokeStyle = color
          ctx.lineWidth = 1.5
          ctx.lineJoin = "round"
          ctx.stroke()
          // Dot on the latest reading.
          ctx.fillStyle = color
          ctx.beginPath()
          ctx.arc(xs[xs.length - 1], ys[ys.length - 1], 2.5, 0, Math.PI * 2)
          ctx.fill()
        }
        drawLine("gtemp", ts.gpuColor, 0.06)
        drawLine("ctemp", ts.cpuColor, 0.10)
      }
    }

    // Legend: current CPU / GPU temperature, readable size.
    Item {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.top: parent.top
      visible: ts.last !== null
      height: Style.space(18)
      width: tsLegend.implicitWidth
      Row {
        id: tsLegend
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(14)
        Text {
          anchors.verticalCenter: parent.verticalCenter
          text: "TEMPERATURE"
          color: root.dim2
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.caption * 0.9
          font.letterSpacing: 1
          font.bold: true
        }
        Repeater {
          model: [
            { k: "CPU", v: ts.last ? ts.last.ctemp : 0, c: ts.cpuColor, show: true },
            { k: "GPU", v: ts.last ? ts.last.gtemp : 0, c: ts.gpuColor, show: ts.hasGpu }
          ]
          delegate: Row {
            visible: modelData.show
            spacing: Style.space(5)
            Rectangle {
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(8); height: width; radius: width / 2
              color: modelData.c
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.k
              color: root.dim1
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.v > 0 ? Math.round(modelData.v) + "°C" : "–"
              color: root.fg
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.features: { "tnum": 1 }
            }
          }
        }
      }
    }

    // Scale on the right: range covered by the strip.
    Text {
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.top: parent.top
      height: Style.space(18)
      verticalAlignment: Text.AlignVCenter
      visible: ts.maxT > 0
      text: Math.round(ts.minT) + "–" + Math.round(ts.maxT) + "°C"
      color: root.dim1
      font.family: root.contentFontFamily
      font.pixelSize: Style.font.caption
      font.features: { "tnum": 1 }
    }
  }
}
