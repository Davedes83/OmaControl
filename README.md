<a href='https://ko-fi.com/O3N726LJT4' target='_blank'><img height='36' style='border:0px;height:36px;' src='https://storage.ko-fi.com/cdn/kofi5.png?v=6' border='0' alt='Buy Me a Coffee at ko-fi.com' /></a>

<img width="1600" height="1120" alt="OmaControl preview" src="preview.png" />

<img width="1283" height="1003" alt="Activity: stat tiles, history chart, temperature strip and running processes" src="docs/screenshots/activity.png" />
<img width="1283" height="1003" alt="Apps with the app details panel open" src="docs/screenshots/app-details.png" />
<img width="1283" height="1003" alt="Drag across the chart to see which apps used the selected range" src="docs/screenshots/selected-range.png" />
<img width="1283" height="1003" alt="Alerts: per-event notification and chart settings" src="docs/screenshots/alerts.png" />
<img width="1283" height="1003" alt="Settings: bar icon stats, alert sensitivity" src="docs/screenshots/settings.png" />

Like the plugin? ♥️ it on the Omarchy Marketplace to help others find it.

# OmaControl

An Omarchy shell plugin (Quickshell, Hyprland) that turns your top-bar icon into an advanced task manager — live system monitoring, per-app history, process control, and privacy alerts.

## Features

- **Live bar stats** — CPU, temps, RAM, network, and more as a compact, customizable icon
- **App Window** with tabs for Activity (live graphs, 1H/6H/1D), Apps (running processes + trust status), Alerts, Events, and Settings
- **Per-app details** — CPU/mem/GPU/I/O history, provenance, and live socket counts (no root needed)
- **Privacy alerts** — notified when camera, mic, or location get used
- **Process control** — kill, suspend/resume, renice, or permanently disable an app
- **Historical database** — SQLite-backed samples every 2s, downsampled over time
- **Sustained alert hysteresis** — resource alarms must hold across samples and stay latched for a grace window, so the bell doesn't flicker near a threshold
- **Privacy-tier alerts** — process-level spikes are toggleable via the "App Activity" sensitivity, so the window can stop naming specific processes
- **Per-process network attribution** — optional toggle; turning it off hides the per-process net column entirely (instead of showing zeroes)
- **Adaptive sampling + stale indicator** — the bar back-off when idle and warns when fresh data stops arriving
- **Configurable alert sensitivity** — alert thresholds resolve from a single model (mild / medium / severe profiles, with per-metric overrides) shared by the bar, app window, and CLI; switch from the Settings tab or `omcontrol alert-prefs set-profile <mild|medium|severe>`
- **Self-healing config + storage** — a corrupt `alert_prefs.json` / `barstats.json` is quarantined to `<file>.corrupt` (with a warning) instead of silently passing bad state, and alert-prefs writes are atomic; collector health is tracked so `omcontrol status` reports healthy/stale/failed sampling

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

- **Left-click** — open/close the App Window
- **Middle-click** — refresh sample
- **Right-click** — context menu (jump to tab, refresh, enforce rules now)

Disable rules are kill-on-launch: the bar re-checks them every 15 seconds, and
the optional `omcontrol-collect` service keeps doing so while the bar is not
running. Core desktop processes (Hyprland, quickshell, the interpreters
OmaControl runs on, PipeWire, D-Bus, login/auth daemons — see
`backend/protected-names.txt`) can never be killed, suspended or disabled from
OmaControl; old rules naming one of them are ignored and reported.
"Speed up" (raising priority) needs root and reports a failure event otherwise.

The same actions are reachable over IPC, so they can be bound to a key:

```bash
omarchy-shell davedes.omcontrol toggle   # app window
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
- `sqlite3`, `python3`, `nvidia-smi` (optional, for GPU metrics)

## Development / Testing

The test suite exercises the schema migration/repair paths, the collector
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
running OmaControl would log that as genuine camera use, so the check is
skipped unless you opt in:

```bash
OMCONTROL_TEST_CAMERA=1 tests/run-tests.sh
```

CI (`.github/workflows/ci.yml`) runs the suite under `dash`, `bash`, and
`bash --posix`, plus static gates: shellcheck, `shfmt --diff`, Python
`compileall`, JSON validation, and a structural QML/JS bracket-balance check.
`qmllint` runs as an informational step only — it needs the Quickshell module
tree the CI image doesn't ship.

## License

MIT
