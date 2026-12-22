#!/usr/bin/env python3
"""Every text key used in the QML exists in English, and every translation has
the same keys with the same %1..%9 placeholders."""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
en = json.loads((ROOT / "i18n/en.json").read_text())
bad = []
code = "".join(p.read_text() for p in [ROOT / "AppWindow.qml", ROOT / "BarWidget.qml", *(ROOT / "ui").glob("*.qml")])
for key in set(re.findall(r'(?:\btr|strings\.t)\("([a-z_.]+[a-z_])"[,)]', code)) | set(re.findall(r'"((?:hw|week|keys)\.[a-z_.]+)"', code)):
    if key not in en:
        bad.append("missing in en.json: " + key)
insights = (ROOT / "backend/omc_insights.py").read_text()
for key in re.findall(r'make\("([a-z_]+)"', insights):
    if not key.endswith("_") and "insight." + key not in en:
        bad.append("missing insight text: " + key)
for path in sorted((ROOT / "i18n").glob("*.json")):
    other = json.loads(path.read_text())
    if other.keys() != en.keys():
        bad.append("%s: different keys: %s" % (path.name, sorted(other.keys() ^ en.keys())))
    for k in en.keys() & other.keys():
        if set(re.findall(r"%\d", en[k])) != set(re.findall(r"%\d", other[k])):
            bad.append("%s: placeholders differ in %s" % (path.name, k))
print("\n".join(bad) or "ok - %d texts, %d languages" % (len(en), len(list((ROOT / "i18n").glob("*.json")))))
sys.exit(bool(bad))
