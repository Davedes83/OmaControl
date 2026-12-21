#!/bin/sh
# Regression tests for the audit findings against commit 373d682:
#   * privacy.sh / process-info.sh / enforce.sh built JSON by interpolating
#     process/app names raw, so a name containing a quote or backslash made
#     the whole payload unparseable (privacy warning silently vanished).
#   * event-context.sh picked the oldest metrics row in the ±5 min window
#     (ORDER BY ts ASC) instead of the nearest one.
#   * omcontrol prune failed on a fresh database because privacy_events
#     was only created lazily by privacy.sh, never by the standard schema.
#   * omcontrol app kill|stop|... refused to run without the Omarchy shell,
#     even though those actions never talk to it.
#   * omcontrol <unknown command> exited 0 via usage().
#
# Run via tests/run-tests.sh, or directly: ./tests/regression-tests.sh

set -u

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/.." && pwd)
. "$DIR/lib.sh"
. "$ROOT/backend/schema.sh"

T=$(mktemp -d "${TMPDIR:-/tmp}/omc-regression.XXXXXX")
SLEEPER_PID=""
cleanup() {
  if [ -n "$SLEEPER_PID" ]; then
    kill -9 "$SLEEPER_PID" 2>/dev/null
  fi
  rm -rf "$T"
}
trap cleanup EXIT INT TERM

# Copy the python3 binary under an arbitrary (possibly quote-bearing) name:
# /proc/<pid>/exe then reports that basename, which is how a real hostile
# process name reaches privacy.sh/enforce.sh.
make_evil_bin() {
  cp "$(readlink -f "$(command -v python3)")" "$1"
}

# ------------------------------------------------------- event-context ---
# Rows at 700 (cpu 11), 1000 (cpu 99) and 1300 (cpu 55): the event at 1000
# must report 99, the one at 1200 must report the nearer 1300 row (55).
mkdir -p "$T/ctx"
CTXDB="$T/ctx/h.db"
sqlite3 "$CTXDB" <<'SQL'
CREATE TABLE metrics (
  ts INTEGER PRIMARY KEY, cpu_pct REAL, mem_used_mb INTEGER,
  mem_total_mb INTEGER, gpu_pct REAL, gpu_mem_mb INTEGER, gpu_temp INTEGER,
  cpu_temp INTEGER, proc_count INTEGER
);
CREATE TABLE app_meta (
  name TEXT PRIMARY KEY, exe TEXT, pkg TEXT, publisher TEXT,
  desc TEXT, verified INTEGER DEFAULT 0, source TEXT DEFAULT 'unknown',
  first_seen INTEGER, updated INTEGER
);
CREATE TABLE events (
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER, type TEXT, app TEXT,
  publisher TEXT, msg TEXT, read INTEGER DEFAULT 0
);
INSERT INTO metrics VALUES
  (700, 11, 100, 1000, 0, 0, 0, 0, 10),
  (1000, 99, 100, 1000, 0, 0, 0, 0, 10),
  (1300, 55, 100, 1000, 0, 0, 0, 0, 10);
SQL

run_ctx() {
  OMCONTROL_DATA_DIR="$T/ctx" OMCONTROL_DB="$CTXDB" \
    run_interp "$ROOT/backend/event-context.sh" "$1" myapp cpu_spike
}

run_ctx 1000 >"$T/ctx/out1000.json"
python3 - "$T/ctx/out1000.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["state"]["cpu"] == 99, d
PY
check_eq "event-context: event ts reports its own metrics row" "0" "$?"

run_ctx 1200 >"$T/ctx/out1200.json"
python3 - "$T/ctx/out1200.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["state"]["cpu"] == 55, d
PY
check_eq "event-context: nearer future row wins over farther past row" "0" "$?"

run_ctx 5000 >"$T/ctx/out5000.json"
python3 - "$T/ctx/out5000.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert "state" not in d, d
PY
check_eq "event-context: no metrics within ±5 min means no state" "0" "$?"

# ------------------------------------------------------- process-info ----
run_interp "$ROOT/backend/process-info.sh" 'a"b\c' >"$T/pi.json"
python3 - "$T/pi.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["name"] == 'a"b\\c', d
PY
check_eq "process-info: quote/backslash name stays valid JSON" "0" "$?"

# ------------------------------------------------------------- prune -----
# Fresh schema must carry privacy_events, and prune/events clear must not
# fail on an older database where the table was never created.
mkdir -p "$T/prune"
PDB="$T/prune/h.db"
schema_repair "$PDB" "$T/prune"
check_eq "schema: fresh DB has privacy_events table" \
  "1" "$(sqlite3 "$PDB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='privacy_events';" 2>/dev/null)"

OMCONTROL_DATA_DIR="$T/prune" OMCONTROL_DB="$PDB" \
  bash "$ROOT/omcontrol" prune >"$T/prune/prune1.out" 2>&1
check_eq "prune: fresh database exits 0" "0" "$?"

sqlite3 "$PDB" "DROP TABLE privacy_events;" 2>/dev/null
OMCONTROL_DATA_DIR="$T/prune" OMCONTROL_DB="$PDB" \
  bash "$ROOT/omcontrol" prune >"$T/prune/prune2.out" 2>&1
check_eq "prune: database without privacy_events exits 0" "0" "$?"

OMCONTROL_DATA_DIR="$T/prune" OMCONTROL_DB="$PDB" \
  run_interp "$ROOT/backend/events.sh" clear >"$T/prune/clear.out" 2>&1
check_eq "events clear: database without privacy_events exits 0" "0" "$?"

# ----------------------------------------------------- omcontrol CLI -----
bash "$ROOT/omcontrol" frobnicate >"$T/cli.out" 2>&1
check_eq "cli: unknown command exits 1" "1" "$?"

bash "$ROOT/omcontrol" --help >"$T/cli-help.out" 2>&1
check_eq "cli: --help still exits 0" "0" "$?"

mkdir -p "$T/cli"
OMCONTROL_DATA_DIR="$T/cli" OMCONTROL_DB="$T/cli/h.db" \
  bash "$ROOT/omcontrol" app kill definitely-not-running-xyz \
  >"$T/cli/kill.out" 2>&1
check_eq "cli: app kill works without the shell process check" "0" "$?"

# --------------------------------------------------- enforce JSON esc ----
# A TERM-ignoring process whose name contains a quote must still produce
# parseable JSON on the kill path (post-grace SIGKILL set).
mkdir -p "$T/enf"
EVILPROC="$T/enf/evil\"proc"
make_evil_bin "$EVILPROC"
"$EVILPROC" -c 'import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)' &
SLEEPER_PID=$!
sleep 1
cat >"$T/enf/rules.json" <<'EOF'
{"rules":[{"kind":"app","action":"kill","pattern":"evil\"proc","enabled":true}]}
EOF
OMCONTROL_DATA_DIR="$T/enf" OMCONTROL_RULES="$T/enf/rules.json" \
  OMCONTROL_DB="$T/enf/h.db" \
  run_interp "$ROOT/backend/enforce.sh" >"$T/enf/out.json" 2>"$T/enf/err.txt"
ENF_RC=$?
kill -9 "$SLEEPER_PID" 2>/dev/null
SLEEPER_PID=""
check_eq "enforce: kill path exits 0" "0" "$ENF_RC"
python3 - "$T/enf/out.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["killed"] and d["killed"][0]["name"] == 'evil"proc', d
PY
check_eq "enforce: quote-bearing app name stays valid JSON" "0" "$?"

# ---------------------------------------------------- privacy JSON esc ---
# Needs a real camera device for fuser to report our holder process; CI
# runners have none, so this one check self-skips there.
#
# Opt-in only (OMCONTROL_TEST_CAMERA=1): it really opens /dev/video0, and a
# running OmaControl sees that system-wide and logs genuine `evil"cam` camera
# events into the user's own Events list on every local test run.
if [ "${OMCONTROL_TEST_CAMERA:-}" = "1" ] && [ -c /dev/video0 ] && command -v fuser >/dev/null 2>&1; then
  mkdir -p "$T/priv"
  EVILCAM="$T/priv/evil\"cam"
  make_evil_bin "$EVILCAM"
  "$EVILCAM" -c 'import os, time; os.open("/dev/video0", os.O_RDONLY); time.sleep(30)' &
  SLEEPER_PID=$!
  sleep 1
  OMCONTROL_DATA_DIR="$T/priv" OMCONTROL_DB="$T/priv/h.db" \
    run_interp "$ROOT/backend/privacy.sh" >"$T/priv/out.json" 2>"$T/priv/err.txt"
  kill -9 "$SLEEPER_PID" 2>/dev/null
  SLEEPER_PID=""
  python3 - "$T/priv/out.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert any(x["name"] == 'evil"cam' for x in d["devices"]), d
PY
  check_eq "privacy: quote-bearing camera holder stays valid JSON" "0" "$?"
else
  ok "privacy: quote-bearing camera holder stays valid JSON (skipped: set OMCONTROL_TEST_CAMERA=1 with a camera to run it)"
fi

finish
