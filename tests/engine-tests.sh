#!/bin/sh
# Engine tests: the insight rules, app grouping, history roll-ups and the
# socket protocol, all against a throwaway data directory.
#
# Run via tests/run-tests.sh, or directly: ./tests/engine-tests.sh

set -u

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/.." && pwd)
. "$DIR/lib.sh"

T=$(mktemp -d "${TMPDIR:-/tmp}/omc-engine.XXXXXX")
ENGINE_PID=""
cleanup() {
  [ -n "$ENGINE_PID" ] && kill "$ENGINE_PID" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT INT TERM
export OMCONTROL_DATA_DIR="$T" OMCONTROL_DB="$T/history.db" OMCONTROL_RUN_DIR="$T/run"
export OMC_NVIDIA_SMI="$T/none"

for name in insights grouping privacy_names net disk_rate updates mounts store limits alerts; do
  python3 "$DIR/engine_checks.py" "$ROOT/backend" "$name" >"$T/$name.out" 2>&1
  rc=$?
  check_eq "engine: $name" "0" "$rc"
  [ "$rc" -eq 0 ] || sed 's/^/  # /' "$T/$name.out"
done

python3 "$ROOT/backend/engine.py" 2>"$T/engine.err" &
ENGINE_PID=$!
python3 "$DIR/engine_checks.py" "$ROOT/backend" socket "$T/run/engine.sock" >"$T/socket.out" 2>&1
rc=$?
check_eq "engine: socket sends live, window, history and report" "0" "$rc"
[ "$rc" -eq 0 ] || sed 's/^/  # /' "$T/socket.out" "$T/engine.err"

python3 "$ROOT/backend/engine.py"
check_eq "engine: a second copy exits quietly" "0" "$?"

kill "$ENGINE_PID"
wait "$ENGINE_PID"
check_eq "engine: stops cleanly on SIGTERM" "0" "$?"
ENGINE_PID=""
if [ -e "$T/run/engine.sock" ]; then
  fail "engine: removes its socket"
else
  ok "engine: removes its socket"
fi
check_eq "engine: writes no errors" "" "$(cat "$T/engine.err")"
left=$(find "$T" -maxdepth 1 -name '*.new' | wc -l)
check_eq "engine: leaves no temporary files" "0" "$left"

finish
