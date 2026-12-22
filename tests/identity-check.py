#!/usr/bin/python3
"""The plugin ID must never change, whatever the plugin is called.

The Omarchy marketplace stores hearts, copies and views against the ID and
treats it as permanent. Installs, bar layouts, key bindings and saved history
depend on it too. A new display name is fine; a new ID is a new plugin.
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ID = "davedes.omcontrol"


def text(name):
    with open(os.path.join(ROOT, name), encoding="utf-8") as f:
        return f.read()


bad = []
if json.loads(text("manifest.json")).get("id") != ID:
    bad.append("manifest.json: id must stay " + ID)
for name, want in (
    ("BarWidget.qml", 'moduleName: "%s"' % ID),
    ("BarWidget.qml", 'target: "%s"' % ID),
    ("BarWidget.qml", '"/.local/share")) + "/omcontrol"'),
    ("AppWindow.qml", '"/.local/share")) + "/omcontrol"'),
    ("backend/engine.py", '"~/.local/share"), "omcontrol")'),
    ("backend/bootstrap.sh", "/.local/share}/omcontrol}"),
    ("omcontrol", "call %s openApp" % ID),
    ("systemd/omcontrol-collect.service", "plugins/%s/" % ID),
):
    if want not in text(name):
        bad.append("%s: expected %s" % (name, want))
print("\n".join(bad) if bad else "ok - plugin ID and data folder unchanged")
sys.exit(bool(bad))
