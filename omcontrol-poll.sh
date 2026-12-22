#!/bin/sh
# OmaControl background service: keeps the history filled even when the
# Omarchy shell isn't running. Managed by the omcontrol-collect systemd
# --user service. Only one engine runs at a time, so if the bar already
# started one this waits and takes over when it ends.
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SELF_DIR/backend/bootstrap.sh"
exec /usr/bin/python3 -E -s "$SELF_DIR/backend/engine.py" --service
