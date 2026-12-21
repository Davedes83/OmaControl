#!/bin/sh
# protected.sh — sourced helpers that stop OmaControl from acting on processes
# the desktop session (or OmaControl itself) depends on. See protected-names.txt.
#
#   is_protected_name <name>   -> 0 if <name> is on the protected list
#   filter_protected_pids      -> stdin pids, stdout only the pids that are safe
#                                 to signal (drops pid 1, this script's own
#                                 ancestors, and any pid whose comm or exe
#                                 basename is protected)
#   protected_names_json       -> the list as a JSON array (for the UI)

# SELF_DIR is the backend directory (set by every script before sourcing).
OMC_PROTECTED_FILE="${OMC_PROTECTED_FILE:-${SELF_DIR:-$(dirname -- "$0")}/protected-names.txt}"

_omc_protected_list() {
  grep -v '^[[:space:]]*#' "$OMC_PROTECTED_FILE" 2>/dev/null | sed 's/[[:space:]]*$//' | grep -v '^$'
}

is_protected_name() {
  [ -n "$1" ] || return 1
  _omc_protected_list | grep -Fixq -- "$1"
}

# Every ancestor of this shell (the bar's quickshell, the systemd --user
# manager, the user's terminal) is off limits regardless of its name.
_omc_ancestor_pids() {
  p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null; do
    echo "$p"
    p=$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/$p/status" 2>/dev/null)
  done
  echo 1
}

filter_protected_pids() {
  _anc=$(_omc_ancestor_pids)
  _names=$(_omc_protected_list)
  while IFS= read -r pid; do
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    [ "$pid" -le 1 ] && continue
    printf '%s\n' "$_anc" | grep -qx -- "$pid" && continue
    comm=""
    IFS= read -r comm <"/proc/$pid/comm" 2>/dev/null
    exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
    if [ -n "$comm" ] && printf '%s\n' "$_names" | grep -Fixq -- "$comm"; then continue; fi
    if [ -n "$exe" ] && printf '%s\n' "$_names" | grep -Fixq -- "${exe##*/}"; then continue; fi
    echo "$pid"
  done
}

protected_names_json() {
  _omc_protected_list | sed 's/\\/\\\\/g; s/"/\\"/g; s/.*/"&"/' | paste -sd, - | sed 's/^/[/; s/$/]/'
}
