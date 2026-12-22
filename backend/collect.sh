#!/bin/sh
# OmaControl one-off sample: prints the current readings as JSON and stores
# them in the history. The background engine (engine.py) does the continuous
# work; this is for scripts, tests and a quick look from a terminal.
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SELF_DIR/bootstrap.sh"
exec /usr/bin/python3 -E -s "$SELF_DIR/engine.py" --once
