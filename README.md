<a href='https://ko-fi.com/O3N726LJT4' target='_blank'><img height='36' style='border:0px;height:36px;' src='https://storage.ko-fi.com/cdn/kofi5.png?v=6' border='0' alt='Buy Me a Coffee at ko-fi.com' /></a>

<img width="1600" height="1120" alt="Omasense: why is my PC slow? One click on your bar gives you the answer" src="preview.png" />

Like the plugin? ♥️ it on the Omarchy Marketplace to help others find it.

# Omasense

**See what your computer is doing, and why it is slow.**

> Omasense was called **OmaControl** until version 2.1. It is the same plugin: your settings, history and shortcuts carry over. The plugin ID (`davedes.omcontrol`) and the `omcontrol` command keep their old names, so nothing you set up breaks.

An Omarchy shell plugin (Quickshell, Hyprland) that turns your top-bar icon into an advanced task manager — live system monitoring, per-app history, process control, and privacy alerts.

## Features

- **Quick view from the bar**: click the icon for a small card with CPU, memory, GPU, storage, battery and the busiest apps; the full window is one click further
- **Why is my PC slow?** One sentence at the top says what stands out right now, such as an app hogging the CPU, a CPU held back by heat or a full disk. Insights compares now with what is normal for this time of day, and sums up the last 7 days
- **History for 30 days**: CPU, memory, GPU, disk and network, with app launches, updates, sleep and spikes marked on the chart. Drag across it to see which apps used that stretch
- **Hardware pages**: every CPU thread and time lost to heat, memory with cache, swap and pressure, GPU, disk space and drive health, network per connection, battery health and use per app, all temperature sensors and fans your computer reports
- **Apps, not process soup**: all of a program's processes are one row that expands
- **Compact mode**: just one chart, with a picker for which
- **Keyboard control**: `/` searches, arrows move and expand, `1` to `7` switch tabs, `Enter` opens, `Esc` goes back, `?` lists the keys
- **Privacy alerts** when the camera, microphone or location is used
- **Process control**: end, suspend, resume, change priority, or keep an app from running
- **Alerts you can tune**: mild, medium or severe, per event type, with your own limits from the CLI
- **Languages**: newer screens in English, Spanish, German and French; older ones are still English only
- **Self-healing settings and storage**: a damaged settings file is set aside as `<file>.corrupt` and replaced instead of breaking the app

### What it costs

One background program does all the measuring by reading `/proc` and `/sys`
directly. On an i7-9750H with about 390 processes it used under 1% of one CPU
core with only the bar showing, 3 to 5% with the window open, and about 55 MB of
memory (drawing the window comes on top, in the shell). Settings shows what it
is using on your computer.

### How much it stores

Everything has an age limit, and the history as a whole has a hard one:

| What | Kept for |
| --- | --- |
| Detailed readings (every 5 seconds) | 7 days |
| One average per minute, and app totals per hour | 60 days |
| Which processes were running, per minute | 1 day |
| Events | 30 days, at most 5,000 |

A computer that is on day and night for two months ends up at roughly 50 MB.
If the data ever passes 75 MB, the oldest goes first. Freed space is given back
to the disk. The file is `~/.local/share/omcontrol/history.db`.

### Good to know

- Network use per app covers TCP only. Browsers also use QUIC, which shows up in the totals but not per app.
- Battery use per app is an estimate, based on how much CPU each app used.
- Drive health comes from `udisks2`; fans only show if your computer reports them to Linux.

## Screenshots

**Quick view**, one click on the bar icon

<img width="420" height="618" alt="Quick view: health sentence, main readings and busiest apps" src="docs/screenshots/quick-view.png" />

**Activity**

<img width="1283" height="1003" alt="Activity: stat tiles, history chart, temperature strip and running apps" src="docs/screenshots/activity.png" />

**Insights**

<img width="1283" height="1003" alt="Insights: what stands out now, compared with normal, and the last 7 days" src="docs/screenshots/insights.png" />

**Hardware**

<img width="1283" height="1003" alt="Hardware: CPU history, load per thread, busiest apps and temperature" src="docs/screenshots/hardware.png" />

<details>
<summary>More screenshots</summary>

**App details**

<img width="1283" height="1003" alt="Apps with the app details panel open" src="docs/screenshots/app-details.png" />

**Drag across the chart** to see what used that stretch

<img width="1283" height="1003" alt="The apps that used the CPU most in the selected range" src="docs/screenshots/selected-range.png" />

**Compact mode**

<img width="1003" height="397" alt="Compact mode: one chart with a picker" src="docs/screenshots/compact.png" />

**Alerts**

<img width="1283" height="1003" alt="Alerts: per-event notification and chart settings" src="docs/screenshots/alerts.png" />

**Settings**

<img width="1283" height="1003" alt="Settings: what a click opens, bar icon stats and alert sensitivity" src="docs/screenshots/settings.png" />

</details>

## Installation

```bash
omarchy plugin add https://github.com/Davedes83/OmaControl.git --enable
```

Add the widget to `~/.config/omarchy/shell.json`:

```json
{
  "bar": {
    "layout": {
      "right": [{ "id": "davedes.omcontrol" }]
    }
  }
}
```

```bash
omarchy restart shell
```

### Optional: background history sampler

The bar widget and CLI record while the shell is running. To also fill history
when the shell is closed, enable the hardened user service (fixed `PATH`,
`LC_ALL=C`, strict umask, process-group timeouts on every helper):

```bash
systemctl --user enable --now ~/.config/omarchy/plugins/davedes.omcontrol/systemd/omcontrol-collect.service
```

Verify: `systemctl --user status omcontrol-collect` and `omcontrol status`.

## Usage

- **Left-click** — quick view (or the full window: Settings → Clicking the bar opens)
- **Middle-click** — open/close the full window
- **Right-click** — context menu (jump to tab, refresh, enforce rules now)

Disable rules are kill-on-launch: the engine re-checks them at every reading (every
few seconds), and the optional `omcontrol-collect` service keeps doing so while the bar is not
running. Core desktop processes (Hyprland, quickshell, the interpreters
Omasense runs on, PipeWire, D-Bus, login/auth daemons — see
`backend/protected-names.txt`) can never be killed, suspended or disabled from
Omasense; old rules naming one of them are ignored and reported.
"Speed up" (raising priority) needs root and reports a failure event otherwise.

The same actions are reachable over IPC, so they can be bound to a key:

```bash
omarchy-shell davedes.omcontrol toggle   # app window
omarchy-shell davedes.omcontrol card     # quick view
omarchy-shell davedes.omcontrol menu     # context menu
omarchy-shell davedes.omcontrol refresh  # new sample
```

Also ships a CLI — `omcontrol status [--json]`, `omcontrol top [--history 30m] [--sort peak|cpu|mem|combined] [--json|--csv]`, `omcontrol history [--metric cpu] [--seconds 300] [--json|--csv]`, `omcontrol app kill <name>`, `omcontrol prune [--metrics|--procs|--events]`, `omcontrol vacuum`, and `omcontrol alert-prefs ...` — run `omcontrol --help` for the full list.

## Remove

```bash
omarchy plugin remove davedes.omcontrol
systemctl --user disable --now omcontrol-collect
```

## Requirements

- [Omarchy](https://omarchy.org/) Linux, Hyprland, Quickshell
- `sqlite3`, `python3`; the NVIDIA driver for NVIDIA GPU readings
- Optional: `udisks2` for drive health, `iproute2` (`ss`) for network use per app

## Development / Testing

The test suite exercises the engine, the storage limits, the schema migration/repair paths, the collector
end-to-end, `prefs.py` validation + lock/atomic-rename concurrency, corruption
quarantine for both preference stores, alert-threshold profile/override
resolution, and the enforcement dry-run contract (mocked systemctl) — all
against throwaway state, so the user's real `history.db` is never touched.
Run it under any shell you like:

```bash
tests/run-tests.sh              # default: sh
tests/run-tests.sh dash         # strict POSIX (Debian/Ubuntu default sh)
tests/run-tests.sh bash --posix # bash in POSIX compatibility mode
```

One regression check really opens `/dev/video0` to test camera detection. A
running Omasense would log that as genuine camera use, so the check is
skipped unless you opt in:

```bash
OMCONTROL_TEST_CAMERA=1 tests/run-tests.sh
```

CI (`.github/workflows/ci.yml`) runs the suite under `dash`, `bash`, and
`bash --posix`, plus static gates: shellcheck, `shfmt --diff`, Python
`compileall`, JSON validation, a structural QML/JS bracket-balance check and a translation check.
`qmllint` runs as an informational step only — it needs the Quickshell module
tree the CI image doesn't ship.

## License

MIT
