#!/bin/sh
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SELF_DIR/bootstrap.sh"
# OmaControl app-action — quick actions on a running app (by process name).
# Usage: app-action.sh <action> <name>
#   kill    -> SIGTERM all processes of this name (one-off)
#   killall -> SIGKILL all processes of this name (one-off)
#   stop    -> SIGSTOP (suspend)
#   cont    -> SIGCONT (resume)
#   fast    -> renice -5 (priority boost)
#   slow    -> renice +5 (priority drop)
#   disable -> persistent rule: kill now + enforce kill-on-launch from now on
#   enable  -> remove the persistent disable rule

DATA_DIR="${OMCONTROL_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/omcontrol}"
RULES_FILE="${OMCONTROL_RULES:-$DATA_DIR/rules.json}"
DB="${OMCONTROL_DB:-$DATA_DIR/history.db}"
mkdir -p "$DATA_DIR"

ACTION="$1"
NAME="$2"
[ -n "$ACTION" ] && [ -n "$NAME" ] || {
  echo "usage: app-action.sh <kill|killall|stop|cont|fast|slow|disable|enable> <name>" >&2
  exit 1
}

log_event() {
  type="$1" msg="$2" now=""
  [ -f "$DB" ] || return 0
  now=$(date +%s)
  # Publisher is resolved from app_meta inside sql-ins.py (bound params).
  printf 'event\t%s\t%s\t%s\t\t%s\t0\n' "$now" "$type" "$NAME" "$msg" |
    OMCONTROL_DB="$DB" python3 "$(dirname "$0")/sql-ins.py" 2>/dev/null
}

# Read-modify-write of rules.json, serialized with flock (a double-click or a
# GUI action racing enforce.sh/poll would otherwise clobber a concurrent write)
# and written atomically (tmp + rename).
rules_set_state() {
  {
    flock 9 || return 1
    python3 - "$RULES_FILE" "$NAME" "$1" <<'PY'
import json, os, sys
path, name, on = sys.argv[1], sys.argv[2], sys.argv[3] == "on"
try:
    with open(path) as f:
        data = json.load(f)
except Exception:
    data = {"rules": []}
if not isinstance(data, dict) or "rules" not in data:
    data = {"rules": []}
rules = [r for r in data["rules"] if not (r.get("kind") == "app" and r.get("pattern") == name)]
if on:
    rules.append({"kind": "app", "pattern": name, "name": name, "action": "disable", "enabled": True})
data["rules"] = rules
os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
os.replace(tmp, path)
print("ok")
PY
  } 9>"$RULES_FILE.lock"
}

# Refuse anything on the protected list (compositor, the bar, interpreters,
# session plumbing). "enable" stays allowed so a legacy rule can be removed.
. "$SELF_DIR/protected.sh"
case "$ACTION" in
  enable) ;;
  *)
    if is_protected_name "$NAME"; then
      echo "refused: $NAME is a protected system process" >&2
      exit 3
    fi
    ;;
esac

# Signal targets: matching pids minus pid 1, our own ancestors and anything
# whose comm/exe is protected (a pattern can collide with a protected binary).
target_pids() {
  sh "$SELF_DIR/match-pids.sh" "$NAME" | filter_protected_pids | tr '\n' ' '
}

# send <signal> <event-type> <message>: log only if at least one pid was signalled.
send() {
  sig="$1" type="$2" msg="$3"
  PIDS=$(target_pids)
  # Nothing running is not an error (idempotent), but nothing is logged either.
  [ -n "${PIDS% }" ] || {
    echo "no running process named $NAME" >&2
    return 0
  }
  # shellcheck disable=SC2086
  if kill "-$sig" $PIDS 2>/dev/null; then
    log_event "$type" "$msg"
    return 0
  fi
  echo "failed to signal $NAME" >&2
  return 1
}

# renice <delta> <type> <ok-msg>: lowering a nice value (a boost) needs root
# (CAP_SYS_NICE); report that instead of claiming success.
do_renice() {
  delta="$1" type="$2" msg="$3"
  PIDS=$(target_pids)
  # Nothing running is not an error (idempotent), but nothing is logged either.
  [ -n "${PIDS% }" ] || {
    echo "no running process named $NAME" >&2
    return 0
  }
  # shellcheck disable=SC2086
  if renice -n "$delta" -p $PIDS >/dev/null 2>&1; then
    log_event "$type" "$msg"
    return 0
  fi
  log_event "user_priority" "Priority change for $NAME failed (raising priority needs root)"
  echo "renice failed for $NAME (raising priority needs root)" >&2
  return 1
}

case "$ACTION" in
  kill) send TERM user_kill "Terminated $NAME" ;;
  killall) send KILL user_kill "Force-killed $NAME" ;;
  stop) send STOP user_pause "Paused $NAME" ;;
  cont) send CONT user_resume "Resumed $NAME" ;;
  fast) do_renice -5 user_priority "Priority boost applied to $NAME" ;;
  slow) do_renice 5 user_priority "Priority drop applied to $NAME" ;;
  disable)
    rules_set_state on >/dev/null || {
      echo "could not write $RULES_FILE" >&2
      exit 1
    }
    PIDS=$(target_pids)
    # shellcheck disable=SC2086
    [ -n "${PIDS% }" ] && kill -KILL $PIDS 2>/dev/null
    log_event "user_disable" "Disabled $NAME (blocked from launching)"
    ;;
  enable)
    rules_set_state off >/dev/null || {
      echo "could not write $RULES_FILE" >&2
      exit 1
    }
    log_event "user_enable" "Re-enabled $NAME"
    ;;
  *)
    echo "unknown action: $ACTION" >&2
    exit 1
    ;;
esac
