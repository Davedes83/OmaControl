#!/usr/bin/python3
"""OmaControl engine: the one background process behind the bar and the window.

It samples the system, keeps the history and pushes updates over a private
Unix socket, so nothing in the interface polls or launches helper scripts.

  engine.py             run in the background (exits if one is already running)
  engine.py --service   same, but waits for its turn (systemd service)
  engine.py --once      one sample as JSON on stdout, stored in the history
  engine.py --privacy   who is using the camera, microphone or location (JSON)

Clients send one word per line: "window 1|0", "card 1|0", "refresh",
"changed", "enforce", "report", "detail <seconds>", "range <from> <to> <metric>". None of them can act on
the system beyond re-applying the user's own rules.
"""
import collections
import fcntl
import json
import os
import queue
import re
import selectors
import signal
import socket
import sqlite3
import subprocess
import sys
import threading
import time

# Same guarantees as bootstrap.sh, for when Python is started directly.
os.umask(0o077)
os.environ["PATH"] = "/usr/bin:/bin"
os.environ["LC_ALL"] = "C"
for _v in ("LD_PRELOAD", "LD_AUDIT", "LD_LIBRARY_PATH", "PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP"):
    os.environ.pop(_v, None)

import omc_insights  # noqa: E402
from omc_feed import Feed, parse_pacman, slim, update_message  # noqa: E402
from omc_net import NetUse  # noqa: E402
from omc_sample import NCORES, SELF_APP, TICKS, Sampler, clean, read, slurp  # noqa: E402
from omc_store import Store, ensure_base  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
DATA_DIR = os.environ.get("OMCONTROL_DATA_DIR") or os.path.join(
    os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share"), "omcontrol")
DB = os.environ.get("OMCONTROL_DB") or os.path.join(DATA_DIR, "history.db")
RUN_DIR = os.environ.get("OMCONTROL_RUN_DIR") or os.path.join(
    os.environ.get("XDG_RUNTIME_DIR") or DATA_DIR, "omcontrol")
SOCK = os.path.join(RUN_DIR, "engine.sock")
MAX_BUFFER = 8 * 1024 * 1024
# Small tools come and go constantly; they are neither "new apps" nor "closed".
NOISE = re.compile(
    r"^(sh|bash|zsh|dash|fish|ps|pgrep|grep|awk|gawk|sed|sleep|cat|head|tail|true|false|tee|sort|uniq|comm|cut|tr|wc"
    r"|notify-send|omarchy-notific.*|xargs|find|rm|cp|mv|mkdir|dirname|basename|logout|timeout|omcontrol.*|sd_notify"
    r"|systemd-udevd|\(udev-worker\)|\(sd-.*\)|\(.*\)|\[.*\]|kworker.*|pactl|ss|busctl|flatpak|pacman|git|env|setpriv"
    r"|nvidia-smi|readlink|stat|date|ls|which|id|uname|hostname|jq|flock|mktemp|sudo)$")
LIVE_SKIP = ("sensors", "fans", "cores", "kernel", "os_pretty")


def run_out(args, timeout=10, stdin=None, env=None):
    try:
        return subprocess.run(args, input=stdin, capture_output=True, text=True, timeout=timeout,
                              check=False, env=dict(os.environ, **(env or {}))).stdout or ""
    except (OSError, subprocess.SubprocessError, UnicodeDecodeError):
        return ""


# ---- privacy: camera, microphone, location --------------------------------
def camera_holders(procs=None):
    nodes = set()
    in_use = False
    for d in sorted(os.listdir("/sys/class/video4linux")) if os.path.isdir("/sys/class/video4linux") else []:
        nodes.add("/dev/" + d)
        refs = read("/sys/class/video4linux/%s/device/driver/module/refcnt" % d)
        # An open camera holds its driver. Unknown count (built-in driver) means look.
        in_use = in_use or not refs.isdigit() or int(refs) > 0
    if not nodes or not in_use:
        return []
    out = []
    for ent in os.listdir("/proc"):
        if not ent.isdigit():
            continue
        try:
            for fd in os.listdir("/proc/%s/fd" % ent):
                try:
                    if os.readlink("/proc/%s/fd/%s" % (ent, fd)) in nodes:
                        exe = os.path.basename(os.readlink("/proc/%s/exe" % ent))
                        out.append(("camera", int(ent), exe or "unknown"))
                        break
                except OSError:
                    continue
        except OSError:
            continue
    return out


def mic_users():
    out = run_out(["pactl", "list", "source-outputs"], 5)
    if "Source Output #" not in out:
        return []
    # A ".monitor" source is the speaker output (visualisers, screen
    # recorders), not the microphone.
    monitors = {ln.split("\t")[0] for ln in run_out(["pactl", "list", "short", "sources"], 5).splitlines()
                if len(ln.split("\t")) > 1 and ln.split("\t")[1].endswith(".monitor")}
    found = []
    for block in out.split("Source Output #")[1:]:
        src = re.search(r"^\s*Source:\s*(\d+)", block, re.M)
        pid = re.search(r'application\.process\.id = "(\d+)"', block)
        name = re.search(r'application\.name = "([^"]*)"', block)
        if pid and name and not (src and src.group(1) in monitors):
            found.append(("microphone", int(pid.group(1)), clean(name.group(1)).replace("|", " ")))
    return found


def location_users():
    # Only asked when GeoClue already runs, so this never starts it.
    if not os.path.isdir("/sys/fs/cgroup/system.slice/geoclue.service"):
        return []
    geo = "org.freedesktop.GeoClue2"
    out = []
    for path in run_out(["busctl", "--system", "--list", "tree", geo], 5).split():
        if not re.match(r"^/org/freedesktop/GeoClue2/Client/\d+$", path):
            continue

        def prop(name, p=path):
            return run_out(["busctl", "--system", "get-property", geo, p, geo + ".Client", name], 5).strip()
        if prop("Active") == "b true":
            out.append(("location", 0, prop("DesktopId")[2:].strip().strip('"') or "unknown"))
    return out


def read_drives():
    """Drive health from UDisks (it asks the drive with the rights we lack)."""
    raw = run_out(["busctl", "--system", "--json=short", "call", "org.freedesktop.UDisks2",
                   "/org/freedesktop/UDisks2", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"], 10)
    try:
        objs = json.loads(raw)["data"][0]
    except (ValueError, KeyError, IndexError):
        return []
    out = []
    for path, ifs in objs.items():
        drv = ifs.get("org.freedesktop.UDisks2.Drive")
        if not drv:
            continue
        g = lambda i, k, d=0: ifs.get("org.freedesktop.UDisks2." + i, {}).get(k, {}).get("data", d)  # noqa: E731,B023
        if g("Drive", "Removable", False) or not g("Drive", "Size"):
            continue
        ata, nvme = "org.freedesktop.UDisks2.Drive.Ata" in ifs, "org.freedesktop.UDisks2.NVMe.Controller" in ifs
        e = {"model": clean(g("Drive", "Model", "")), "size_gb": round(g("Drive", "Size") / 1e9),
             "kind": "NVMe SSD" if nvme else ("Hard drive" if g("Drive", "RotationRate") > 0 else "SSD"),
             "known": False, "failing": False, "temp": 0, "hours": 0, "bad_sectors": 0, "wear_pct": -1}
        if ata and g("Drive.Ata", "SmartSupported", False) and g("Drive.Ata", "SmartUpdated"):
            e.update(known=True, failing=bool(g("Drive.Ata", "SmartFailing", False)),
                     temp=max(0, round(g("Drive.Ata", "SmartTemperature") - 273.15)),
                     hours=g("Drive.Ata", "SmartPowerOnSeconds") // 3600,
                     bad_sectors=max(0, g("Drive.Ata", "SmartNumBadSectors")))
        elif nvme and g("NVMe.Controller", "SmartUpdated"):
            warn = [w for w in g("NVMe.Controller", "SmartCriticalWarning", []) if w not in ("temperature",)]
            e.update(known=True, failing=bool(warn),
                     temp=max(0, round(g("NVMe.Controller", "SmartTemperature") - 273.15)),
                     hours=g("NVMe.Controller", "SmartPowerOnHours"))
            attrs = run_out(["busctl", "--system", "--json=short", "call", "org.freedesktop.UDisks2", path,
                             "org.freedesktop.UDisks2.NVMe.Controller", "SmartGetAttributes", "a{sv}", "0"], 5)
            try:
                used = json.loads(attrs)["data"][0].get("percent_used", {}).get("data")
                e["wear_pct"] = int(used) if used is not None else -1
            except (ValueError, KeyError, IndexError, TypeError):
                pass
        out.append(e)
    return out


class Client:
    def __init__(self, sock):
        self.sock = sock
        self.inbuf = b""
        self.out = bytearray()
        self.window = self.card = False
        self.snap_ts = 0        # newest per-minute snapshot this client has


class Engine:
    def __init__(self):
        self.store = Store(DB)
        self.sampler = Sampler()
        self.feed = Feed(self.store, DATA_DIR)
        self.sel = selectors.DefaultSelector()
        self.clients = {}
        self.jobs = queue.Queue()
        self.done = queue.Queue()
        self.stop = False
        self.live = {}
        self.groups = []
        self.net = {}           # KB/s per process right now
        self.net_kb = {}        # KB per process in this minute
        self.net_use = NetUse()
        self.net_at = -1e9
        self.net_ready = False
        self.minute = {"n": 0}
        self.minutes = collections.deque(maxlen=90)
        self.app_minutes = collections.deque(maxlen=60)
        self.cur_minute = int(time.time()) // 60
        self.minute_t = time.monotonic()
        self.last_flush = 0.0
        self.last_store = 0
        self.insights = []
        self.baseline = None
        self.baseline_at = -1e9
        self.drives = []
        self.devices = self._load_devices()
        self.mic = [d for d in self.devices if d[0] == "microphone"]
        self.cam = self.loc = []
        self.mic_dirty = True
        self.mic_at = -1e9
        self.slow_at = -1e9
        self.slow_dirty = True
        self.db_version = None
        self.unread = (0, "dim")
        self.unread_sig = None
        self.enforce_at = 0.0
        self.rules_sig = None
        self.pending = set()
        self.seen_apps = self._lines("apps_seen")
        self.cand = self._lines("apps_cand")
        self.first_run = not self.seen_apps
        self.last_names = None
        self.sleep_gap = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
        self.code_sig = self._code_sig()
        self.pactl = None
        self.pactl_at = -1e9
        self.fails = 0

    # ---- small file helpers ----
    @staticmethod
    def _lines(name):
        try:
            with open(os.path.join(DATA_DIR, name), encoding="utf-8", errors="replace") as f:
                return {ln.rstrip("\n") for ln in f if ln.strip()}
        except OSError:
            return set()

    @staticmethod
    def _write(name, text):
        path = os.path.join(DATA_DIR, name)
        tmp = "%s.new" % path
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(text)
            os.replace(tmp, path)
        except OSError:
            pass

    @staticmethod
    def _load_devices():
        out = []
        try:
            with open(os.path.join(DATA_DIR, "privacy_state.json"), encoding="utf-8") as f:
                for ln in f:
                    p = ln.rstrip("\n").split("|")
                    if len(p) == 3 and p[1].isdigit():
                        out.append((p[0], int(p[1]), p[2]))
        except OSError:
            pass
        return out

    @staticmethod
    def _code_sig():
        sig = []
        for f in sorted(os.listdir(HERE)):
            if f.endswith(".py"):
                try:
                    sig.append((f, os.stat(os.path.join(HERE, f)).st_mtime_ns))
                except OSError:
                    pass
        return sig

    # ---- slow work runs on one helper thread ----
    def job(self, name, fn, *args):
        if name in self.pending:
            return False
        self.pending.add(name)
        self.jobs.put((name, fn, args))
        return True

    def _worker(self):
        while True:
            name, fn, args = self.jobs.get()
            if fn is None:
                return
            try:
                res = fn(*args)
            except Exception as e:  # noqa: BLE001 - one bad helper must not end the engine
                sys.stderr.write("engine: %s: %s\n" % (name, e))
                res = None
            self.done.put((name, res))
            try:
                self.wake_w.send(b"x")
            except OSError:
                pass

    def write_events(self, lines):
        """Events that may raise a pop-up go through the one writer that knows
        the user's alert settings."""
        if lines:
            run_out(["/usr/bin/python3", os.path.join(HERE, "sql-ins.py")], 20, "\n".join(lines) + "\n",
                    {"OMCONTROL_DB": DB})

    # ---- new and closed apps ----
    def track_apps(self, now):
        names = {}
        for p in self.sampler.procs.values():
            if not p.kernel and p.app != SELF_APP and not NOISE.match(p.name):
                names.setdefault(p.name.strip(), p.pid)
        fresh = set(names) - self.seen_apps
        ready = fresh & self.cand      # seen on two ticks: not a one-off command
        self.cand = fresh - ready
        if ready:
            self.seen_apps |= ready
            self._write("apps_seen", "".join(n + "\n" for n in sorted(self.seen_apps)[-4000:]))
            # Installing the monitor is not a reason to announce every program.
            if self.first_run:
                self.job("meta", self._resolve, {n: names[n] for n in ready}, None)
            else:
                self.jobs.put(("launch", self._resolve, ({n: names[n] for n in ready}, now)))
        return names

    def _resolve(self, names, announce):
        """Look up who makes each app, then (for new ones) log the launch."""
        run_out(["/usr/bin/python3", os.path.join(HERE, "app-meta.py")], 30,
                "".join("%d %s\n" % (pid, n) for n, pid in names.items()), {"OMCONTROL_DB": DB})
        if announce is None:
            return
        con = sqlite3.connect(DB, timeout=3)
        lines = []
        try:
            for n in sorted(names):
                row = con.execute("SELECT publisher, verified FROM app_meta WHERE name=?", (n,)).fetchone()
                if row is None or row[0] in ("", None, "Unknown"):
                    kind, known = "unknown_app", 0
                elif row[1]:
                    kind, known = "app_launch", 1
                else:
                    kind, known = "unsigned_launch", 1
                lines.append("event\t%d\t%s\t%s\t\tApp started: %s\t%d" % (announce, kind, n, n, known))
        finally:
            con.close()
        self.write_events(lines)

    # ---- privacy ----
    def track_privacy(self, now, mono):
        self.cam = camera_holders()
        if self.pactl is None and mono - self.pactl_at > 30:
            self._subscribe(mono)
        # Events tell us when recording starts; without them look every 15 s.
        if self.mic_dirty or (self.pactl is None and mono - self.mic_at > 15):
            if self.job("mic", mic_users):
                self.mic_dirty, self.mic_at = False, mono
        if os.path.isdir("/sys/fs/cgroup/system.slice/geoclue.service"):
            self.job("location", location_users)
        else:
            self.loc = []
        cur = sorted(set(self.cam + self.mic + self.loc))
        old = sorted(set(self.devices))
        if cur == old:
            return
        lines = ["privacy\t%d\t%s\t%s\t%s\t%d" % (now, act, d[0], d[2], d[1])
                 for act, ds in (("start", [d for d in cur if d not in old]),
                                 ("stop", [d for d in old if d not in cur])) for d in ds]
        self.devices = cur
        self._write("privacy_state.json", "".join("%s|%d|%s\n" % d for d in cur))
        self.jobs.put(("events", self.write_events, (lines,)))

    def _subscribe(self, mono):
        self.pactl_at = mono
        try:
            self.pactl = subprocess.Popen(
                ["setpriv", "--pdeathsig", "TERM", "pactl", "subscribe"], stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        except OSError:
            return
        os.set_blocking(self.pactl.stdout.fileno(), False)
        self.sel.register(self.pactl.stdout, selectors.EVENT_READ, "pactl")
        self.mic_dirty = True

    def _pactl_event(self):
        try:
            data = os.read(self.pactl.stdout.fileno(), 65536)
        except BlockingIOError:
            return
        if not data:
            self.sel.unregister(self.pactl.stdout)
            self.pactl.stdout.close()
            self.pactl.wait()
            self.pactl = None
        elif b"source-output" in data:
            self.mic_dirty = True

    def track_net(self, mono, watching):
        if self.feed.metrics_prefs.get().get("perProcNet", True) in (False, 0):
            self.net, self.net_use.prev, self.net_ready = {}, None, False
        elif mono - self.net_at >= (4 if watching else 55) and self.job("net", self.net_use.read):
            self.net_at = mono

    # ---- the user's disable rules ----
    def enforce(self, mono, force=False):
        rules = self.feed.enabled_rules()
        sig = self.feed.rules.sig
        changed, self.rules_sig = sig != self.rules_sig, sig
        want = force or changed
        if not want and rules:
            wanted = {r["pattern"] for r in rules if r.get("kind", "app") == "app"}
            want = any(p.name in wanted or (p.exe and os.path.basename(p.exe) in wanted)
                       for p in self.sampler.procs.values())
            want = want or (any(r.get("kind") == "service" for r in rules) and mono - self.enforce_at > 300)
        if want and (force or mono - self.enforce_at > 3):
            self.enforce_at = mono
            self.job("enforce", run_out, ["/bin/sh", os.path.join(HERE, "enforce.sh")], 30)

    # ---- system milestones for the timeline ----
    def milestones(self, now):
        boot = now - int(time.clock_gettime(time.CLOCK_BOOTTIME))
        last = self.store.get("boot")
        if last is None or abs(int(last) - boot) > 90:
            self.store.put("boot", boot)
            if last is not None:
                self.store.add_event(boot, "system_boot", "Computer started")
                self.slow_dirty = True
        self.job("updates", self._updates, self.store.get("pacman_pos"))

    @staticmethod
    def _updates(pos):
        path = "/var/log/pacman.log"
        try:
            size = os.path.getsize(path)
        except OSError:
            return None
        start = int(pos or 0)
        if start == size:
            return None
        if start > size or pos is None:
            start = max(0, size - 400000)
        with open(path, "rb") as f:
            f.seek(start)
            data = f.read(4000000)
        # Stop at the last finished transaction; the rest is read next time.
        end = data.rfind(b"transaction completed")
        if end < 0:
            return None
        end = data.find(b"\n", end) + 1 or len(data)
        return start + end, parse_pacman(data[:end].decode(errors="replace").splitlines())

    def check_sleep(self, now):
        gap = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
        slept = gap - self.sleep_gap
        self.sleep_gap = gap
        if slept > 60:
            self.store.add_event(now, "system_resume", "Woke up after %s asleep" % omc_insights.minutes(slept / 60))
            self.slow_dirty = True
            self.minute = {"n": 0}

    # ---- once a minute ----
    def add_to_minute(self, d):
        m = self.minute
        m["n"] += 1
        for k, v in (("cpu", d["cpu_pct"]), ("mem", d["mem_used_mb"]), ("gpu", d["gpu_pct"]),
                     ("ctemp", d["cpu_temp"]), ("gtemp", d["gpu_temp"]), ("disk_r", d["disk_r"]),
                     ("disk_w", d["disk_w"]), ("rx", d["net_rx_kbs"]), ("tx", d["net_tx_kbs"]),
                     ("freq", d["cpu_hz_mhz"]), ("psi_cpu", d["psi_cpu"]), ("psi_mem", d["psi_mem"]),
                     ("psi_io", d["psi_io"]), ("bat_w", d["battery"]["power_w"])):
            m[k] = m.get(k, 0) + v
            m[k + "_max"] = max(m.get(k + "_max", 0), v)

    def end_minute(self, now, mono):
        m, d, n = self.minute, self.live, max(1, self.minute["n"])
        self.minute = {"n": 0}
        ts = self.cur_minute * 60
        self.cur_minute = now // 60
        span, self.minute_t = max(1.0, mono - self.minute_t), mono
        if m["n"] == 0:
            return
        avg = lambda k, r=1: round(m.get(k, 0) / n, r)  # noqa: E731
        total_mb = d["mem_total_mb"] or 1
        bat = d["battery"]
        row = {"ts": ts, "cpu": avg("cpu"), "cpu_max": m["cpu_max"], "mem": round(m["mem"] / n * 100 / total_mb, 1),
               "mem_used_mb": round(m["mem"] / n), "swap_mb": d["swap_used_mb"], "gpu": avg("gpu"),
               "gpu_max": m["gpu_max"], "ctemp": avg("ctemp") or None, "ctemp_max": m["ctemp_max"],
               "gtemp": avg("gtemp") or None, "procs": d["proc_count"], "disk_r": avg("disk_r"),
               "disk_w": avg("disk_w"), "rx": avg("rx"), "tx": avg("tx"), "load1": d["load_1"],
               "freq": round(m["freq"] / n), "psi_cpu": avg("psi_cpu", 2), "psi_mem": avg("psi_mem", 2),
               "psi_io": avg("psi_io", 2), "bat_pct": bat["percent"] if bat["present"] else None,
               "bat_w": avg("bat_w") if bat["present"] else None, "bat_state": bat["status"] or None,
               "throttle_ms": d["throttle_ms"], "fan": max([f["rpm"] for f in d["fans"]], default=None)}

        # Who did the work in this minute, per process and per app.
        usage = self.sampler.minute_usage()
        capacity = span * TICKS * NCORES
        busy = sum(u for _p, u, _io in usage) or 1
        drain = row["bat_w"] / 60 if bat["present"] and bat["status"] == "Discharging" else 0
        apps, snap = {}, []
        groups = {g["name"]: g for g in self.sampler.groups(1000)}
        for p, ticks, io_kb in usage:
            name = clean(p.app)
            a = apps.setdefault(name, {"app": name, "cpu_s": 0.0, "mem_mb": groups.get(name, {}).get("rss_mb", 0),
                                       "io_kb": 0.0, "net_kb": 0.0, "batt_wh": 0.0, "ticks": 0})
            a["cpu_s"] += ticks / TICKS
            a["ticks"] += ticks
            a["io_kb"] += io_kb
            a["batt_wh"] += drain * ticks / busy
            kr, kt = self.net_kb.get(p.pid, (0, 0))
            nr, nt = round(kr / span, 1), round(kt / span, 1)
            a["net_kb"] += kr + kt
            snap.append((ticks * 100 / capacity, p, io_kb / span, nr, nt))
        per_app = {k: (a["ticks"] * 100 / capacity, a["mem_mb"]) for k, a in apps.items()}
        self.app_minutes.append({"ts": ts, "cpu": row["cpu"], "mem": row["mem"], "ctemp": row["ctemp"] or 0,
                                 "throttle_ms": row["throttle_ms"], "apps": per_app})
        for a in apps.values():
            a["cpu_s"] = round(a["cpu_s"], 2)
        keep = sorted(apps.values(), key=lambda a: (-a["cpu_s"], -a["mem_mb"]))[:40]
        keep += sorted((a for a in apps.values() if a not in keep), key=lambda a: -a["mem_mb"])[:10]

        snap.sort(key=lambda s: (-s[0], -s[1].rss_kb))
        chosen = snap[:20]
        ids = {s[1].pid for s in chosen}
        for order in (lambda s: -s[1].rss_kb, lambda s: -(s[3] + s[4]), lambda s: -s[2]):
            for s in sorted(snap[20:], key=order)[:8]:
                if s[1].pid not in ids:
                    ids.add(s[1].pid)
                    chosen.append(s)
        with_net = self.feed.metrics_prefs.get().get("perProcNet", True) not in (False, 0)
        rows = []
        for pct, p, io, nr, nt in chosen:
            r = self.sampler.row(p, total_mb * 1024)
            r.pop("swap", None)
            r.pop("io_ok", None)
            r.update(cpu=round(pct, 2), io_kbs=round(io, 1))
            if with_net:
                r["nr"], r["nt"] = nr, nt
            rows.append(r)
        self.minutes.append({"ts": ts, "procs": rows})
        self.store.flush()
        self.store.add_minute(row, rows, keep)

        self.net_kb = {}
        self.closed_apps(ts)
        self.lookup_names(now)
        if self.cur_minute % 60 == 7:
            self.store.prune(now)
        if self.cur_minute % 5 == 0:
            self.milestones(now)
        if self.cur_minute % 60 == 9:
            self.job("drives", read_drives)
        self.slow_dirty = True
        self.health(now)

    def closed_apps(self, ts):
        names = {p.name.strip() for p in self.sampler.procs.values()
                 if not p.kernel and p.app != SELF_APP and not NOISE.match(p.name)}
        if self.last_names is not None:
            gone = sorted(self.last_names - names)[:40]
            if gone:
                self.jobs.put(("events", self.write_events,
                               (["event\t%d\tapp_exit\t%s\t\tApp closed: %s\t1" % (ts, n, n) for n in gone],)))
        self.last_names = names

    def lookup_names(self, now):
        """Fill in publisher details for running programs we don't know yet."""
        want = {}
        for p in self.sampler.procs.values():
            if p.kernel or p.app == SELF_APP or NOISE.match(p.name):
                continue
            m = self.feed.meta.get(p.name.lower())
            if m is None or (m["source"] == "unknown" and m["updated"] < now - 86400):
                want.setdefault(p.name, p.pid)
        if want:
            self.job("meta", self._resolve, dict(list(want.items())[:60]), None)

    def health(self, now):
        """Read by `omcontrol status`."""
        try:
            tmp = DB + ".health.json.new"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump({"last_ok_ts": now, "last_fail_ts": 0, "failures": self.fails, "sleep": 2, "ts": now,
                           "engine_cpu_core_pct": self.live["self"]["cpu_core_pct"]}, f)
            os.replace(tmp, DB + ".health.json")
        except OSError:
            pass

    full, top = False, []

    # ---- one tick ----
    def tick(self):
        now, mono = int(time.time()), time.monotonic()
        watching = any(c.window for c in self.clients.values())
        looking = watching or any(c.card for c in self.clients.values())
        self.check_sleep(now)
        # The window's numbers move every second, its lists every two.
        self.full = not (watching and self.full and mono - self.sampler.scan_t < 1.6)
        d = self.live = self.sampler.tick(watching, self.full)
        self.add_to_minute(d)
        if now - self.last_store >= 5:
            self.last_store = now
            self.store.add_raw(d)
        if mono - self.last_flush > 10:
            self.last_flush = mono
            self.store.flush()
        th, profile = self.feed.thresholds()
        if self.full:
            self.track_apps(now)
            self.enforce(mono)
        self.track_privacy(now, mono)
        self.track_net(mono, watching)
        if d["cpu_pct"] >= th["cpu_pct"]:
            self.store.spike(now, "cpu_spike", "CPU peaked at %d%%" % round(d["cpu_pct"]))
        mem = d["mem_used_mb"] * 100 / (d["mem_total_mb"] or 1)
        if mem >= th["mem_pct"]:
            self.store.spike(now, "mem_spike", "Memory peaked at %d%%" % round(mem))
        if now // 60 != self.cur_minute:
            self.end_minute(now, mono)

        if mono - self.baseline_at > 600:
            self.baseline_at = mono
            self.baseline = self.store.baseline(now)
        self.insights = omc_insights.analyze(d, list(self.app_minutes), self.baseline, th, self.drives,
                                             os.path.isdir("/usr/lib/modules/" + d["kernel"])
                                             or not os.path.isdir("/usr/lib/modules"))
        if not self.clients:
            return
        version = self.store.con.execute("PRAGMA data_version").fetchone()[0]
        sig = (version, self.feed.prefs.get() and self.feed.prefs.sig, self.feed.last_read(), self.store.con.total_changes)
        if sig != self.unread_sig:
            if self.unread_sig and (sig[0] != self.unread_sig[0] or sig[1:3] != self.unread_sig[1:3]):
                self.slow_dirty = True     # another process wrote: events or settings changed
            self.unread_sig = sig
            self.unread = self.feed.unread()

        groups = self.sampler.groups(200 if watching else 40) if looking and self.full else None
        if not self.full:
            top = self.top
        elif groups is None:
            acc = {}
            for p in self.sampler.procs.values():
                acc[p.app] = acc.get(p.app, 0) + p.cpu
            top = [{"name": clean(n), "cpu": round(c, 1)} for n, c in sorted(acc.items(), key=lambda kv: -kv[1])[:3]]
        else:
            top = [{"name": g["name"], "cpu": round(g["cpu"], 1), "rss_mb": g["rss_mb"]} for g in groups[:5]]
        self.top = top
        live = {k: v for k, v in d.items() if k not in LIVE_SKIP}
        live.update(alert_profile=profile, alert_thresholds=th, unread=self.unread[0], unread_color=self.unread[1],
                    devices=[{"device": a, "pid": b, "name": clean(c)} for a, b, c in self.devices],
                    top=top, insights=self.insights)
        self.send({"t": "live", "d": live})
        if watching:
            self.push_window(groups, th, now)
            if self.slow_dirty or mono - self.slow_at > 60:
                self.push_slow(now)

    def push_window(self, groups, th, now):
        d = self.live
        lists = {}
        if groups is not None:
            sparks = {}
            for m in self.app_minutes:
                for g in groups:
                    sparks.setdefault(g["name"], []).append(round(m["apps"].get(g["name"], (0, 0))[0], 1))
            self.groups = groups
            lists = {"apps": self.feed.lists(self.sampler, groups, self.devices,
                                             self.net if self.net_ready else None, sparks),
                     "alerts": self.feed.alerts.update(d, groups, th, self.feed.known)}
        self.send({"t": "window", "d": {
            **lists,
            "cores": d["cores"], "sensors": d["sensors"], "fans": d["fans"], "drives": self.drives,
            "point": {"ts": now // 10 * 10, "cpu": d["cpu_pct"],
                      "mem_pct": round(d["mem_used_mb"] * 100 / (d["mem_total_mb"] or 1), 1), "gpu": d["gpu_pct"],
                      "procs": d["proc_count"], "disk": d["disk_io"], "rx": d["net_rx_kbs"], "tx": d["net_tx_kbs"],
                      "ctemp": d["cpu_temp"], "gtemp": d["gpu_temp"]}}}, "window")

    def slow(self, now):
        out = self.store.history(now)
        prefs = self.feed.prefs.get() or {"enabled": True, "types": {}}
        th, profile = self.feed.thresholds()
        running = {g["name"].lower() for g in self.groups}
        out.update(catalog=self.feed.catalog(running), events=self.feed.events(),
                   alert_prefs=prefs, alert_profile=profile, alert_thresholds=th, disabled=self.feed.disabled(),
                   protected=self.feed.protected, host=self.live["host"], kernel=self.live["kernel"],
                   os_pretty=self.live["os_pretty"], baseline=self.baseline)
        return out

    def push_slow(self, now):
        self.slow_dirty, self.slow_at = False, time.monotonic()
        self.send({"t": "slow", "d": self.slow(now)}, "window")
        for c in [c for c in self.clients.values() if c.window]:
            new = [slim(m) for m in self.minutes if m["ts"] > c.snap_ts]
            if new:
                c.snap_ts = new[-1]["ts"]
                self.send({"t": "snaps", "d": new}, to=c)

    # ---- talking to the bar and window ----
    def send(self, msg, only=None, to=None):
        data = None
        for c in ([to] if to else list(self.clients.values())):
            if only and not getattr(c, only):
                continue
            if data is None:
                data = json.dumps(msg, separators=(",", ":"), ensure_ascii=False).encode() + b"\n"
            c.out += data
            if len(c.out) > MAX_BUFFER:
                self.drop(c)
            else:
                self.pump(c)

    def pump(self, c):
        try:
            while c.out:
                del c.out[:c.sock.send(c.out)]
        except BlockingIOError:
            pass
        except OSError:
            self.drop(c)
            return
        self.sel.modify(c.sock, selectors.EVENT_READ | (selectors.EVENT_WRITE if c.out else 0), c)

    def drop(self, c):
        if self.clients.pop(c.sock.fileno(), None):
            self.sel.unregister(c.sock)
            c.sock.close()

    def accept(self):
        try:
            s, _ = self.server.accept()
        except OSError:
            return
        uid = int.from_bytes(s.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)[4:8], sys.byteorder)
        if uid != os.getuid() or len(self.clients) >= 32:
            s.close()
            return
        s.setblocking(False)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1 << 20)
        c = Client(s)
        self.clients[s.fileno()] = c
        self.sel.register(s, selectors.EVENT_READ, c)
        self.unread_sig = None
        self.soon()

    def receive(self, c):
        try:
            data = c.sock.recv(4096)
        except BlockingIOError:
            return
        except OSError:
            data = b""
        if not data:
            self.drop(c)
            return
        c.inbuf += data
        if len(c.inbuf) > 4096:
            self.drop(c)
            return
        *lines, c.inbuf = c.inbuf.split(b"\n")
        for ln in lines:
            self.command(c, ln.decode(errors="replace").split())

    def command(self, c, w):
        if not w:
            return
        if w[0] in ("window", "card") and len(w) == 2:
            setattr(c, w[0], w[1] == "1")
            if w[1] == "1":
                c.snap_ts = 0
                self.slow_dirty = True
                self.soon()
        elif w[0] == "refresh":
            self.soon()
        elif w[0] == "changed":
            self.slow_dirty = True
            self.unread_sig = None
            self.soon()
        elif w[0] == "enforce":
            self.enforce(time.monotonic(), force=True)
        elif w[0] == "report":
            self.store.flush()
            self.send({"t": "report", "d": self.store.report(int(time.time()))}, to=c)
        elif w[0] == "range" and len(w) == 4 and w[1].isdigit() and w[2].isdigit():
            t1, t2 = int(w[1]), int(w[2])
            self.store.flush()
            self.send({"t": "range", "d": {"t1": t1, "t2": t2, "metric": w[3][:8], "hours": True,
                                           "rows": self.store.range_apps(t1, t2, w[3])}}, to=c)
        elif w[0] == "detail" and len(w) == 2 and w[1].isdigit():
            secs = max(3600, min(90 * 86400, int(w[1])))
            self.send({"t": "detail", "d": {"secs": secs, "rows": self.store.detail_series(int(time.time()), secs)}}, to=c)

    def soon(self):
        # A reading needs a little time between two ticks to mean anything.
        self.next = min(self.next, max(time.monotonic(), self.sampler.prev_t + 0.3))

    def finished(self):
        while True:
            try:
                name, res = self.done.get_nowait()
            except queue.Empty:
                return
            self.pending.discard(name)
            if name in ("meta", "launch"):
                self.feed.load_meta()
                self.first_run = False
                self.slow_dirty = True
            elif name == "mic" and res is not None:
                self.mic = res
            elif name == "location" and res is not None:
                self.loc = res
            elif name == "drives" and res is not None:
                self.drives = res
            elif name == "net" and res is not None:
                use, span = res
                self.net = {p: (round(a / span, 1), round(b / span, 1)) for p, (a, b) in use.items()} if span else {}
                self.net_ready = span > 0
                for p, (a, b) in use.items():
                    r, t = self.net_kb.get(p, (0.0, 0.0))
                    self.net_kb[p] = (r + a, t + b)
            elif name == "updates" and res:
                self.store.put("pacman_pos", res[0])
                for ts, pkgs in res[1]:
                    if ts > time.time() - 30 * 86400:
                        self.store.add_event(ts, "system_update", update_message(pkgs))
                self.slow_dirty = True
            elif name == "enforce":
                try:
                    killed = json.loads(res or "{}").get("killed", [])
                except ValueError:
                    killed = []
                self.send({"t": "enforced", "d": {"killed": killed}})
            elif name == "events":
                self.slow_dirty = True

    def interval(self):
        if any(c.window or c.card for c in self.clients.values()):
            return 1.0
        # Slower while nothing happens, slower still on battery.
        calm = self.live.get("cpu_pct", 100) < 15
        if calm and self.live["battery"]["status"] == "Discharging":
            return 5.0
        return 3.0 if calm else 2.0

    def serve(self):
        with open("/proc/self/comm", "w", encoding="utf-8") as f:
            f.write("omcontrol")
        try:
            os.unlink(SOCK)
        except OSError:
            pass
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(SOCK)
        self.server.listen(8)
        self.server.setblocking(False)
        wake_r, self.wake_w = socket.socketpair()
        wake_r.setblocking(False)
        self.wake_w.setblocking(False)
        self.sel.register(self.server, selectors.EVENT_READ, "server")
        self.sel.register(wake_r, selectors.EVENT_READ, "wake")
        signal.signal(signal.SIGTERM, lambda *_: setattr(self, "stop", True))
        signal.signal(signal.SIGINT, lambda *_: setattr(self, "stop", True))
        signal.set_wakeup_fd(self.wake_w.fileno(), warn_on_full_buffer=False)
        threading.Thread(target=self._worker, daemon=True).start()

        self.minutes.extend(self.saved_minutes())
        self.store.prune(int(time.time()))
        self.sampler.tick()                 # starting point for the rates
        self.sampler.minute_usage()
        self.next = time.monotonic() + 0.5
        self.live = {"battery": {"status": ""}}
        self.job("drives", read_drives)
        self.milestones(int(time.time()))
        code_at = time.monotonic()
        while not self.stop:
            for key, ev in self.sel.select(max(0, self.next - time.monotonic())):
                if key.data == "server":
                    self.accept()
                elif key.data == "wake":
                    try:
                        wake_r.recv(4096)
                    except BlockingIOError:
                        pass
                elif key.data == "pactl":
                    self._pactl_event()
                else:
                    c = key.data
                    if ev & selectors.EVENT_WRITE:
                        self.pump(c)
                    if ev & selectors.EVENT_READ and c.sock.fileno() in self.clients:
                        self.receive(c)
            self.finished()
            mono = time.monotonic()
            if mono < self.next or self.stop:
                continue
            try:
                self.tick()
                self.fails = 0
            except sqlite3.Error as e:      # disk full, locked for long, ...
                self.fails += 1
                sys.stderr.write("engine: %s\n" % e)
                if self.fails > 20:
                    return 1
            self.next = max(time.monotonic(), mono + self.interval() * min(8, 1 + self.fails))
            if mono - code_at > 30:
                code_at = mono
                if self._code_sig() != self.code_sig:   # the plugin was updated
                    self.close()
                    os.execv(sys.executable, [sys.executable, "-E", "-s", os.path.abspath(__file__), *sys.argv[1:]])
        self.close()
        return 0

    def saved_minutes(self):
        out = []
        for ts, raw in self.store.con.execute(
                "SELECT ts, procs FROM proc_history WHERE ts > ? ORDER BY ts DESC LIMIT 90", (int(time.time()) - 5400,)):
            try:
                out.append({"ts": ts, "procs": json.loads(raw)})
            except ValueError:
                pass
        return reversed(out)

    def close(self):
        try:
            self.store.flush()
        except sqlite3.Error:
            pass
        self.sampler.gpu.nvml and self.sampler.gpu.nvml.stop()
        if self.pactl:
            self.pactl.terminate()
        for c in list(self.clients.values()):
            self.drop(c)
        self.server.close()
        try:
            os.unlink(SOCK)
        except OSError:
            pass


def once():
    store = Store(DB)
    s = Sampler()
    s.tick()
    time.sleep(0.25)
    d = s.tick(True)
    store.add_raw(d)
    store.flush()
    feed = Feed(store, DATA_DIR)
    th, profile = feed.thresholds()
    d.update(alert_profile=profile, alert_thresholds=th,
             processes=[s.row(p, d["mem_total_mb"] * 1024) for p in s.top()])
    print(json.dumps(d))
    return 0


def main():
    os.makedirs(DATA_DIR, exist_ok=True)
    if "--privacy" in sys.argv:
        print(json.dumps({"devices": [{"device": a, "pid": b, "name": clean(c)}
                                      for a, b, c in camera_holders() + mic_users() + location_users()]}))
        return 0
    if "--once" not in sys.argv:
        os.makedirs(RUN_DIR, mode=0o700, exist_ok=True)
        lock = os.open(os.path.join(RUN_DIR, "engine.lock"), os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if "--service" not in sys.argv:
                    return 0
                time.sleep(10)
    ok, why = ensure_base(DB, DATA_DIR)
    if not ok:
        sys.stderr.write((why or "history database can't be opened") + "\n")
        return 1
    if "--once" in sys.argv:
        return once()
    return Engine().serve()


if __name__ == "__main__":
    sys.exit(main())
