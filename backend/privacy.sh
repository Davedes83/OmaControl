#!/bin/sh
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SELF_DIR/bootstrap.sh"
# OmaControl privacy monitor — checks for active webcam/mic/location usage.
# Logs start/stop events into an append-only history for the Privacy tab.
# Outputs JSON: {"devices":[...], "events":[...]}

DATA_DIR="${OMCONTROL_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/omcontrol}"
mkdir -p "$DATA_DIR"
DB="${OMCONTROL_DB:-$DATA_DIR/history.db}"
STATE="$DATA_DIR/privacy_state.json"
LOG="$DATA_DIR/privacy_events.log"
NOW=$(date +%s)

# The bar and the omcontrol service both run this. The state diff below must
# not run twice at once (duplicate start/stop events and pop-ups), so take the
# same kind of flock collect.sh uses. If another run holds it for >5s, still
# report devices but skip logging this tick.
NO_LOG=""
exec 6>"$DATA_DIR/.omc_privacy.lock" 2>/dev/null || NO_LOG=1
[ -n "$NO_LOG" ] || flock -w 5 6 2>/dev/null || NO_LOG=1

# Escape a value for embedding inside a JSON double-quoted string: backslash
# then quote doubling. Control chars are stripped so stray tabs/newlines can
# never break the stdout blob (same helper as collect.sh).
esc() {
  printf '%s' "$1" | tr -d '\000-\037\177' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# --- Ensure DB + events table exist ---
sqlite3 -cmd ".timeout 1500" "$DB" "CREATE TABLE IF NOT EXISTS privacy_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts INTEGER,
  action TEXT,
  device TEXT,
  name TEXT,
  pid INTEGER
); CREATE INDEX IF NOT EXISTS idx_priv_ts ON privacy_events(ts);" 2>/dev/null

# --- Collect current access entries: one per line "device|pid|name" ---
TMP=$(mktemp)
: >"$TMP"

# Webcam via fuser, every V4L2 node (/dev/video0..N, not just the first 3).
for dev in /dev/video*; do
  if [ -c "$dev" ]; then
    PIDS=$(fuser "$dev" 2>/dev/null | tr -s ' ')
    if [ -n "$PIDS" ]; then
      for pid in $PIDS; do
        pid=$(echo "$pid" | tr -d ' ')
        if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
          NAME=$(basename "$(readlink /proc/$pid/exe 2>/dev/null)" 2>/dev/null)
          NAME=${NAME:-unknown}
          echo "camera|$pid|$NAME" >>"$TMP"
        fi
      done
    fi
  fi
done

# Microphone via pactl (active capture streams). The real OS pid lives in
# application.process.id (a Client: line is only a PulseAudio client index).
# Streams recording a ".monitor" source capture speaker output (visualizers,
# screen recorders), not the microphone, so they are skipped.
MONITORS=$(pactl list short sources 2>/dev/null | awk '$2 ~ /\.monitor$/ { printf "%s ", $1 }')
pactl list source-outputs 2>/dev/null | awk -v monitors=" $MONITORS" '
  function flush() {
    if (pid && name && index(monitors, " " src " ") == 0) printf "microphone|%s|%s\n", pid, name
    pid=""; name=""; src=""
  }
  /^Source Output #/ { flush() }
  /^[[:space:]]*Source:/ { src=$2 }
  /application\.process\.id/ { gsub(/^.* = "/, ""); gsub(/"/, "", $0); pid=$0 }
  tolower($0) ~ /application name:/ { sub(/^[^:]*: */, ""); gsub(/"/, "", $0); name=$0 }
  END { flush() }
' >>"$TMP"

# Location: GeoClue (system bus) keeps one /org/freedesktop/GeoClue2/Client/N
# object per app; only clients whose Active property is true are reading the
# location right now. Calling Manager.GetClient (as before) succeeds whenever
# GeoClue is reachable and so said nothing about real use. Only queried when
# geoclue is already running, so this never bus-activates it.
if systemctl is-active --quiet geoclue.service 2>/dev/null; then
  busctl --system --list tree org.freedesktop.GeoClue2 2>/dev/null |
    grep -E '^/org/freedesktop/GeoClue2/Client/[0-9]+$' |
    while IFS= read -r cpath; do
      ACT=$(busctl --system get-property org.freedesktop.GeoClue2 "$cpath" \
        org.freedesktop.GeoClue2.Client Active 2>/dev/null)
      [ "$ACT" = "b true" ] || continue
      DID=$(busctl --system get-property org.freedesktop.GeoClue2 "$cpath" \
        org.freedesktop.GeoClue2.Client DesktopId 2>/dev/null | sed 's/^s "//; s/"$//')
      echo "location|0|${DID:-unknown}"
    done >>"$TMP"
fi

# --- Diff against previous state to log start/stop events ---
sort -u "$TMP" >"$TMP.sorted"
if [ ! -f "$STATE" ]; then
  # First run: seed state, don't log spurious "start" for pre-existing access
  :
else
  # Each line in state file is "device|pid|name"
  sort -u "$STATE" >"$TMP.prev"
fi
# Accumulate start/stop rows and flush through the parameterized writer in one
# transaction (bound params — device/app names were quoted with sed before).
if [ -f "$TMP.prev" ] && [ -z "$NO_LOG" ]; then
  {
    comm -23 "$TMP.sorted" "$TMP.prev" | while IFS='|' read -r dev pid name; do
      printf 'privacy\t%s\tstart\t%s\t%s\t%s\n' "$NOW" "$dev" "$name" "$pid"
    done
    comm -13 "$TMP.sorted" "$TMP.prev" | while IFS='|' read -r dev pid name; do
      printf 'privacy\t%s\tstop\t%s\t%s\t%s\n' "$NOW" "$dev" "$name" "$pid"
    done
  } | OMCONTROL_DB="$DB" python3 "$(dirname "$0")/sql-ins.py" 2>/dev/null
fi
if [ -z "$NO_LOG" ]; then
  sort -u "$TMP.sorted" >"$STATE"
  STATE_SRC="$STATE"
else
  STATE_SRC="$TMP.sorted"
fi

# --- Build JSON output ---
DEVICES=""
while IFS='|' read -r dev pid name; do
  PID_NUM=$(printf '%s' "$pid" | tr -cd '0-9')
  [ -n "$PID_NUM" ] || PID_NUM=0
  ENTRY="{\"pid\":$PID_NUM,\"device\":\"$(esc "$dev")\",\"name\":\"$(esc "$name")\"}"
  if [ -n "$DEVICES" ]; then DEVICES="$DEVICES,"; fi
  DEVICES="$DEVICES$ENTRY"
done <"$STATE_SRC"
rm -f "$TMP" "$TMP.sorted" "$TMP.prev"

EVENTS=$(sqlite3 -cmd ".timeout 1500" "$DB" "
  SELECT '[' || group_concat(json_object('ts', ts, 'action', action, 'device', device, 'name', name, 'pid', pid)) || ']'
  FROM (SELECT ts, action, device, name, pid FROM privacy_events ORDER BY id DESC LIMIT 30);
" 2>/dev/null)
[ -z "$EVENTS" ] && EVENTS="[]"

cat <<ENDJSON
{"devices":[$DEVICES], "events":$EVENTS}
ENDJSON
