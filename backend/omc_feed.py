#!/usr/bin/python3
"""OmaControl window feed: app lists, alerts and events for the app window.

The engine keeps the readings; this module adds what the window needs on top
(publisher, permissions, disabled state) and works out the active alerts.
"""
import json
import os
import re

from omc_prefs import DEVICE_TO_SENS, KIND_TO_SENS, alert_profile, resolve_thresholds
from omc_sample import SELF_APP, clean

HERE = os.path.dirname(os.path.abspath(__file__))
UNREAD_COLORS = {
    "App Exit": "dim", "New App Launch": "green", "Mic or Cam Access": "danger",
    "Location Tracking": "danger", "Unsigned App Launch": "danger", "New Suspicious App": "danger",
    "Service Change": "accent", "New Service Launch": "accent", "App Update": "accent",
}
PRIORITY = ["danger", "green", "accent", "dim"]
PRIV_KIND = {"camera": "cam_access", "microphone": "mic_access", "location": "location_access"}


def norm(n):
    return (n or "unknown").lower()


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def protected_names():
    try:
        with open(os.path.join(HERE, "protected-names.txt"), encoding="utf-8") as f:
            return [ln.strip() for ln in f if ln.strip() and not ln.lstrip().startswith("#")]
    except OSError:
        return []


class Watched:
    """A JSON file re-read only when it changes on disk."""
    def __init__(self, path, default):
        self.path, self.default = path, default
        self.sig, self.value = None, default

    def get(self):
        try:
            st = os.stat(self.path)
            sig = (st.st_mtime_ns, st.st_size, st.st_ino)
        except OSError:
            sig = ()
        if sig != self.sig:
            self.sig = sig
            v = load_json(self.path, self.default) if sig else self.default
            self.value = v if isinstance(v, type(self.default)) else self.default
        return self.value


class AlertTracker:
    """Resource alerts with hysteresis: two of the last three readings must be
    over the limit, and an alert stays up for `hold` seconds after it ends."""
    def __init__(self):
        self.state = {}

    def _one(self, out, now, hold, kind, firing, severity, msg, priv=False):
        st = self.state.setdefault(kind, {"on": False, "hits": [], "since": 0, "last": 0, "msg": ""})
        st["hits"] = (st["hits"] + [bool(firing)])[-3:]
        if firing and sum(st["hits"]) >= 2:
            if not st["on"]:
                st["on"], st["since"] = True, now
            st["last"], st["msg"] = now, msg
        elif st["on"] and not 0 <= now - st["last"] < hold:
            st["on"] = False
        if st["on"]:
            out.append({"kind": kind, "severity": severity, "msg": st["msg"], "ts": st["since"], "priv": priv})

    def update(self, d, groups, th, known):
        out, now, hold = [], d["ts"], th["hold"]
        mem = d["mem_used_mb"] * 100 / (d["mem_total_mb"] or 1)

        def one(*a, **k):
            self._one(out, now, hold, *a, **k)
        one("memory", mem >= th["mem_pct"], "critical", "Memory at %d%%" % round(mem))
        one("cpu", d["cpu_pct"] >= th["cpu_pct"], "critical", "CPU at %d%%" % round(d["cpu_pct"]))
        one("gpu", d["gpu_pct"] >= th["gpu_pct"], "warning", "GPU at %d%%" % round(d["gpu_pct"]))
        one("cpu_temp", d["cpu_temp"] >= th["cpu_temp"], "warning", "CPU temperature at %d°C" % d["cpu_temp"])
        one("gpu_temp", d["gpu_temp"] >= th["gpu_temp"], "warning", "GPU temperature at %d°C" % d["gpu_temp"])
        for kind, field, limit, sev, one_msg, many in (
                ("proc_cpu", "cpu", th["proc_cpu_pct"], "critical", "%s is using %s%% CPU",
                 "%d apps are using a lot of CPU"),
                ("proc_mem", "mem", th["proc_mem_pct"], "info", "%s is using %s%% of memory",
                 "%d apps are using a lot of memory")):
            hot = sorted((g for g in groups if g[field] >= limit), key=lambda g: -g[field])
            msg = ""
            if len(hot) == 1:
                name = hot[0]["name"] if known(hot[0]["name"]) else "An app"
                msg = one_msg % (name, round(hot[0][field]))
            elif hot:
                msg = many % len(hot)
            one(kind, bool(hot), sev, msg, priv=True)
        return out


class Feed:
    def __init__(self, store, data_dir):
        self.store = store
        self.dir = data_dir
        self.prefs = Watched(os.environ.get("OMCONTROL_ALERT_PREFS") or os.path.join(data_dir, "alert_prefs.json"), {})
        self.rules = Watched(os.environ.get("OMCONTROL_RULES") or os.path.join(data_dir, "rules.json"), {})
        self.metrics_prefs = Watched(os.path.join(data_dir, "metrics_prefs.json"), {})
        self.alerts = AlertTracker()
        self.protected = protected_names()
        self.meta = {}
        self.load_meta()

    def load_meta(self):
        self.meta = {norm(r[0]): {"publisher": r[1] or "Unknown", "verified": int(r[2] or 0),
                                  "source": r[3] or "unknown", "desc": r[4] or "", "exe": r[5] or "",
                                  "pkg": r[6] or "", "updated": r[7] or 0, "name": r[0]}
                     for r in self.store.con.execute(
                         "SELECT name, publisher, verified, source, desc, exe, pkg, updated FROM app_meta")}

    def thresholds(self):
        p = self.prefs.get()
        return resolve_thresholds(p), alert_profile(p)

    def enabled_rules(self):
        return [r for r in self.rules.get().get("rules", [])
                if isinstance(r, dict) and r.get("enabled") and r.get("pattern")
                and r.get("action") in ("disable", "kill")]

    def disabled(self):
        return [r["pattern"] for r in self.enabled_rules()
                if r.get("kind") == "app" and r.get("action") == "disable"]

    def known(self, name):
        return self.meta.get(norm(name), {}).get("publisher", "Unknown") not in ("", "Unknown")

    def perms(self, devices):
        out = {}
        for dev, _pid, name in devices:
            tag = {"microphone": "mic"}.get(dev, dev)
            out.setdefault(norm(name), [])
            if tag not in out[norm(name)]:
                out[norm(name)].append(tag)
        return out

    def info(self, name, perms, disabled, kernel=False):
        if name == SELF_APP:
            m = {"publisher": "This monitor", "verified": 1, "source": "omacontrol",
                 "desc": "OmaControl's own background engine"}
        elif kernel:
            m = {"publisher": "Linux kernel", "verified": 1, "source": "kernel"}
        else:
            m = self.meta.get(norm(name), {})
        return {"publisher": m.get("publisher", "Unknown"), "verified": m.get("verified", 0),
                "source": m.get("source", "unknown"), "desc": m.get("desc", ""), "exe": m.get("exe", ""),
                "pkg": m.get("pkg", ""), "perms": perms.get(norm(name), []), "disabled": norm(name) in disabled}

    def lists(self, sampler, groups, devices, net, sparks):
        """Running apps, each with its processes (for the expandable rows)."""
        perms = self.perms(devices)
        disabled = {norm(x) for x in self.disabled()}
        mem_kb = sampler.last["mem_total_mb"] * 1024 or 1
        apps = []
        for g in groups:
            kernel = all(p.kernel for p in g["ps"])
            a = {k: v for k, v in g.items() if k not in ("ps", "lead")}
            a.update(self.info(g["name"], perms, disabled, kernel))
            for p in g["ps"]:   # a helper process may be the one on the microphone
                for t in perms.get(norm(p.name), []):
                    if t not in a["perms"]:
                        a["perms"] = a["perms"] + [t]
            a["io"] = g["io_kbs"]
            a["instances"] = g["count"]
            a["running"] = True
            a["pids"] = [p.pid for p in g["ps"][:60]]
            if net is not None:
                a["nr"] = round(sum(net.get(p.pid, (0, 0))[0] for p in g["ps"]), 1)
                a["nt"] = round(sum(net.get(p.pid, (0, 0))[1] for p in g["ps"]), 1)
            a["spark"] = sparks.get(g["name"], [])
            procs = []
            if g["count"] > 1:
                for p in g["ps"][:30]:
                    r = sampler.row(p, mem_kb)
                    if net is not None:
                        r["nr"], r["nt"] = net.get(p.pid, (0, 0))
                    procs.append(r)
            a["procs"] = procs
            apps.append(a)
        return apps

    def catalog(self, running):
        perms, disabled = {}, {norm(x) for x in self.disabled()}
        out = []
        for nm, m in sorted(self.meta.items()):
            if m["publisher"] in ("Unknown", "", "Linux kernel"):
                continue
            out.append(dict(self.info(m["name"], perms, disabled), name=m["name"], running=nm in running))
        out.sort(key=lambda x: (not x["running"], x["name"].lower()))
        return out[:200]

    def last_read(self):
        try:
            with open(os.path.join(self.dir, "events_lastread_ts"), encoding="utf-8") as f:
                return int(f.read().strip())
        except (OSError, ValueError):
            return 0

    def events(self):
        out, seen = [], self.last_read()
        con = self.store.con
        cols = "SELECT id, ts, type, app, publisher, msg, read FROM events "
        rows = con.execute(cols + "ORDER BY id DESC LIMIT 200").fetchall()
        # System milestones stay available for the long charts even when newer
        # app events have pushed them out of the latest 200.
        have = {r[0] for r in rows}
        rows += [r for r in con.execute(cols + "WHERE type LIKE 'system_%' ORDER BY id DESC LIMIT 60")
                 if r[0] not in have]
        for i, ts, kind, app, pub, msg, rd in rows:
            out.append({"id": i, "ts": ts, "kind": kind, "app": app or "", "publisher": pub or "",
                        "msg": msg or "", "read": int(rd or 0), "src": "events"})
        for i, ts, action, dev, name, _pid in con.execute(
                "SELECT id, ts, action, device, name, pid FROM privacy_events ORDER BY id DESC LIMIT 60"):
            out.append({"id": i, "ts": ts, "kind": PRIV_KIND.get(dev, "permission"), "app": name or "",
                        "publisher": self.meta.get(norm(name), {}).get("publisher", "Unknown"),
                        "msg": "%s %s using the %s" % (name or "App", "started" if action == "start" else "stopped", dev),
                        "read": 1 if ts <= seen else 0, "src": "privacy"})
        out.sort(key=lambda e: -e["ts"])
        return out[:320]

    def unread(self):
        """Count and colour for the bar badge."""
        prefs = self.prefs.get()
        if prefs.get("enabled") is False:
            return 0, "dim"
        types = prefs.get("types") or {}
        total, top = 0, "dim"
        rows = [(KIND_TO_SENS.get(t), c, None) for t, c in self.store.con.execute(
            "SELECT type, COUNT(*) FROM events WHERE read=0 GROUP BY type")]
        rows += [(DEVICE_TO_SENS.get(dev), c, "danger") for dev, c in self.store.con.execute(
            "SELECT device, COUNT(*) FROM privacy_events WHERE action='start' AND ts > ? GROUP BY device",
            (self.last_read(),))]
        for sens, c, tok in rows:
            if not sens or types.get(sens, "none") == "none":
                continue
            total += c
            tok = tok or UNREAD_COLORS.get(sens, "accent")
            if PRIORITY.index(tok) < PRIORITY.index(top):
                top = tok
        return total, top


SNAP_KEYS = ("pid", "name", "app", "cpu", "mem", "io_kbs", "gpu", "nr", "nt")


def slim(snap):
    """Only what the chart drill-down shows, without the zeros."""
    return {"ts": snap["ts"], "procs": [{k: p[k] for k in SNAP_KEYS if p.get(k)} for p in snap["procs"]]}


def parse_pacman(lines):
    """[(epoch, [packages])] for each finished update in pacman.log lines."""
    import datetime
    out, batch = [], []
    for ln in lines:
        m = re.match(r"\[([^\]]+)\] \[ALPM\] (upgraded (\S+)|transaction (started|completed))", ln)
        if not m:
            continue
        if m.group(3):
            batch.append(clean(m.group(3)))
        elif m.group(4) == "started":
            batch = []
        elif batch:
            try:
                ts = int(datetime.datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S%z").timestamp())
            except ValueError:
                continue
            out.append((ts, batch))
            batch = []
    return out


def update_message(pkgs):
    """Name the packages people recognise first."""
    known = ("linux", "nvidia", "mesa", "omarchy", "hyprland", "systemd", "firefox", "vivaldi", "chromium")
    pkgs = sorted(set(pkgs), key=lambda p: (not p.startswith(known), p))
    head = ", ".join(pkgs[:3])
    more = " and %d more" % (len(pkgs) - 3) if len(pkgs) > 3 else ""
    return "Updated %d package%s: %s%s" % (len(pkgs), "" if len(pkgs) == 1 else "s", head, more)
