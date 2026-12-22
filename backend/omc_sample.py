#!/usr/bin/python3
"""OmaControl system sampler: reads /proc and /sys directly.

One Sampler lives for as long as the engine runs. Rates (CPU, disk, network)
are the real change between two ticks, so nothing sleeps to measure and no
helper program is launched.
"""
import glob
import os
import re
import socket
import time

from omc_gpu import Gpu, num, read

TICKS = os.sysconf("SC_CLK_TCK")
PAGE_KB = os.sysconf("SC_PAGE_SIZE") // 1024
NCORES = os.cpu_count() or 1
MY_UID = os.getuid()
VIRTUAL_NET = re.compile(r"^(lo$|docker|br-|virbr|veth|vboxnet|vmnet|tap|podman|cni)")
# Folders shared by many programs: living in the same one says nothing about
# two processes belonging to the same app.
GENERIC_DIRS = {"/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/usr/lib",
                "/usr/lib64", "/usr/libexec", "/usr/lib/systemd", ""}
# Interpreters and shells run unrelated programs, so a shared binary is not
# enough to call parent and child one app.
RUNNERS = re.compile(r"^(python[\d.]*|node|bash|sh|dash|zsh|fish|perl|ruby|java|electron\d*"
                     r"|systemd|env|sudo|su|bwrap|busybox)$")
SELF_APP = "OmaControl"


def slurp(path):
    """Raw bytes of a small kernel file, or b'' (far cheaper than open())."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC)
    except OSError:
        return b""
    try:
        return os.read(fd, 65536)
    except OSError:
        return b""
    finally:
        os.close(fd)


class Proc:
    __slots__ = ("pid", "ppid", "name", "start", "ticks", "rss_kb", "cpu", "exe", "app",
                 "kernel", "io", "io_kbs", "gpu", "gpu_mem", "min_ticks", "min_io", "shared_kb",
                 "uid", "io_at")

    def __init__(self, pid):
        self.pid = pid
        self.exe = self.app = None
        self.cpu = self.io_kbs = self.gpu = 0.0
        self.gpu_mem = self.shared_kb = self.rss_kb = 0
        self.io = self.min_io = None
        self.min_ticks = None
        self.uid = -1
        self.io_at = 0.0


class Sampler:
    def __init__(self):
        self.gpu = Gpu()
        self.procs = {}
        self.prev_stat = {}
        self.prev_disk = {}
        self.prev_net = {}
        self.net_ema = {}
        self.prev_t = 0.0
        self.mounts = []
        self.mounts_at = -1e9
        self.temp_path = None
        self.hw_at = -1e9
        self.hw = {"sensors": [], "fans": []}
        self.thr_at = -1e9
        self.throttle = 0
        self.throttle_ms = 0
        self.bat_ema = 0.0
        self.bat = None
        self.bat_at = self.gpu_at = -1e9
        self.gpu_last = {}
        self.gpu_procs_at = -1e9
        self.own_cpu = None
        self.identity = self._identity()
        self.last = {}

    # ---- fixed facts ------------------------------------------------------
    scan_t = 0

    def _identity(self):
        info = slurp("/proc/cpuinfo").decode(errors="replace")

        def field(name):
            m = re.search(r"^%s\s*:\s*(.*)$" % name, info, re.M)
            return m.group(1).strip() if m else ""
        osr = read("/etc/os-release")
        m = re.search(r'^PRETTY_NAME="?([^"\n]*)', osr, re.M)
        return {
            "cpu_name": field("model name") or field("Hardware") or os.uname().machine,
            "cpu_threads": int(num(field("siblings"))) or NCORES,
            "cpu_cores": int(num(field("cpu cores"))) or NCORES,
            "cpu_max_mhz": int(num(read("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq")) // 1000),
            "host": socket.gethostname(),
            "kernel": os.uname().release,
            "os_pretty": m.group(1) if m else "Linux",
        }

    # ---- processes --------------------------------------------------------
    def _scan(self, dt):
        old = self.procs
        now = {}
        first = not old
        for ent in os.listdir("/proc"):
            if not ("1" <= ent[0] <= "9"):
                continue
            raw = slurp("/proc/" + ent + "/stat")
            end = raw.rfind(b")")
            if end < 0:
                continue
            f = raw[end + 2:].split(b" ", 22)
            if len(f) < 22:
                continue
            pid = int(ent)
            start = int(f[19])
            p = old.get(pid)
            ticks = int(f[11]) + int(f[12])
            if p is None or p.start != start:
                p = Proc(pid)
                p.start = start
                p.ppid = int(f[1])
                p.kernel = pid == 2 or p.ppid == 2
                p.ticks = ticks
                # Born since the last tick: everything it used is new.
                p.cpu = 0.0 if first else ticks * 100.0 / TICKS / dt / NCORES
                p.min_ticks = ticks if first else 0
            else:
                p.cpu = max(0, ticks - p.ticks) * 100.0 / TICKS / dt / NCORES
                p.ticks = ticks
                p.ppid = int(f[1])
            name = raw[raw.find(b"(") + 1:end].decode(errors="replace")
            if getattr(p, "name", None) != name:
                p.name = name
                p.exe = None     # exec() replaced the program
                p.app = None
            p.rss_kb = max(0, int(f[21])) * PAGE_KB
            now[pid] = p
        self.procs = now
        for p in now.values():
            if p.app is None:
                self._app_of(p, 0)

    def _app_of(self, p, depth):
        """Name of the app a process belongs to: the topmost ancestor that is
        recognisably the same program (same binary, or same private folder)."""
        if p.app is not None:
            return p.app
        if p.kernel:
            p.app = p.name
            return p.app
        if p.pid == os.getpid():
            p.app = SELF_APP
            return p.app
        if p.exe is None:
            try:
                p.exe = os.readlink("/proc/%d/exe" % p.pid).removesuffix(" (deleted)")
            except OSError:
                p.exe = ""
        p.app = p.name
        parent = self.procs.get(p.ppid)
        if parent is None or depth > 40 or parent.pid <= 2:
            return p.app
        papp = self._app_of(parent, depth + 1)
        if papp == SELF_APP:
            p.app = papp
            return p.app
        folder = os.path.dirname(p.exe)
        same = (p.name == parent.name and not RUNNERS.match(p.name)) or (
            p.exe and parent.exe and (
                (p.exe == parent.exe and not RUNNERS.match(os.path.basename(p.exe)))
                or (folder == os.path.dirname(parent.exe) and folder not in GENERIC_DIRS)))
        if same:
            p.app = papp
        return p.app

    def is_ours(self, p):
        return p.app == SELF_APP

    def _io(self, p, dt=None):
        raw = slurp("/proc/%d/io" % p.pid)
        total = None
        if raw:
            total = 0
            for line in raw.splitlines():
                if line.startswith((b"read_bytes:", b"write_bytes:")):
                    total += int(line.split()[1])
        if dt:
            # Not every process is read on every tick, so the time since this
            # one was last read counts, not the length of the tick.
            now = time.monotonic()
            p.io_kbs = (max(0, total - p.io) / 1024 / max(0.05, now - p.io_at)
                        if total is not None and p.io is not None else 0.0)
            p.io, p.io_at = total, now
        return total

    def _shared(self, p):
        f = slurp("/proc/%d/statm" % p.pid).split()
        p.shared_kb = int(f[2]) * PAGE_KB if len(f) > 2 else 0

    def top(self, n_cpu=20, n_rss=10):
        ps = list(self.procs.values())
        a = sorted(ps, key=lambda p: (-p.cpu, -p.rss_kb))[:n_cpu]
        seen = {p.pid for p in a}
        for p in sorted(ps, key=lambda p: -p.rss_kb)[:n_rss]:
            if p.pid not in seen:
                a.append(p)
        return a

    def row(self, p, mem_kb):
        return {"pid": p.pid, "cpu": round(p.cpu, 2),
                "mem": round(p.rss_kb * 100 / mem_kb, 1) if mem_kb else 0,
                "rss_mb": round(p.rss_kb / 1024, 1), "swap": 0.0,
                "io_kbs": round(p.io_kbs, 1), "gpu_mem": p.gpu_mem,
                "gpu": round(p.gpu, 1), "name": clean(p.name), "app": clean(p.app),
                "io_ok": p.io is not None}

    def groups(self, limit=40):
        """Every process folded into its app. Memory counts shared pages once:
        private pages of each process plus the largest shared part."""
        mem_kb = self.last.get("mem_total_mb", 0) * 1024 or 1
        acc = {}
        for p in self.procs.values():
            if p.kernel and p.cpu <= 0:
                continue
            g = acc.get(p.app)
            if g is None:
                g = acc[p.app] = {"cpu": 0.0, "priv": 0, "shared": 0, "io": 0.0, "gpu": 0.0, "ps": []}
            if not p.kernel:
                self._shared(p)
            g["cpu"] += p.cpu
            g["priv"] += max(0, p.rss_kb - p.shared_kb)
            g["shared"] = max(g["shared"], p.shared_kb)
            g["io"] += p.io_kbs
            g["gpu"] += p.gpu
            g["ps"].append(p)
        out = []
        for name, g in acc.items():
            kb = g["priv"] + g["shared"]
            g["ps"].sort(key=lambda p: (-p.cpu, -p.rss_kb))
            lead = min(g["ps"], key=lambda p: (p.name != name, p.start))
            out.append({"name": clean(name), "lead": clean(lead.name), "cpu": round(g["cpu"], 2),
                        "mem": round(kb * 100 / mem_kb, 1),
                        "rss_mb": round(kb / 1024, 1), "io_kbs": round(g["io"], 1),
                        "gpu": round(min(100, g["gpu"]), 1), "count": len(g["ps"]),
                        "io_ok": any(p.io is not None for p in g["ps"]), "pid": lead.pid, "ps": g["ps"]})
        out.sort(key=lambda a: (-a["cpu"], -a["rss_mb"]))
        if len(out) <= limit:
            return out
        head = out[:limit]
        rest = sorted(out[limit:], key=lambda a: -a["rss_mb"])[:10]
        return head + rest

    def minute_usage(self):
        """Per-process CPU ticks and I/O since the previous call (once a minute)."""
        out = []
        for p in self.procs.values():
            used = p.ticks - (p.min_ticks or 0)
            p.min_ticks = p.ticks
            io_kb = 0.0
            if not p.kernel:
                total = self._io(p)
                if total is not None:
                    if p.min_io is not None:
                        io_kb = max(0, total - p.min_io) / 1024
                    p.min_io = total
            out.append((p, max(0, used), io_kb))
        return out

    # ---- whole-system values ---------------------------------------------
    def _cpu(self):
        cores, total = [], 0.0
        for line in slurp("/proc/stat").split(b"\n"):
            if not line.startswith(b"cpu"):
                break
            f = line.split()
            v = [int(x) for x in f[1:9]]
            idle, tot = v[3] + v[4], sum(v)
            pi, pt = self.prev_stat.get(f[0], (idle, tot))
            self.prev_stat[f[0]] = (idle, tot)
            pct = (1 - (idle - pi) / (tot - pt)) * 100 if tot > pt else 0.0
            pct = round(min(100.0, max(0.0, pct)), 1)
            if f[0] == b"cpu":
                total = pct
            else:
                cores.append({"id": int(f[0][3:]), "pct": pct})
        return total, cores

    def _mem(self):
        m = {}
        for line in slurp("/proc/meminfo").split(b"\n"):
            k, _, v = line.partition(b":")
            if v:
                m[k.decode()] = int(v.split()[0])
        g = lambda k: m.get(k, 0)  # noqa: E731
        avail = g("MemAvailable")
        out = {
            "mem_total_mb": g("MemTotal") // 1024, "mem_avail_mb": avail // 1024,
            "mem_used_mb": (g("MemTotal") - avail) // 1024, "mem_free_mb": g("MemFree") // 1024,
            "mem_cached_mb": (g("Cached") + g("SReclaimable") - g("Shmem")) // 1024,
            "mem_buffers_mb": g("Buffers") // 1024, "mem_shared_mb": g("Shmem") // 1024,
            "mem_dirty_mb": g("Dirty") // 1024,
            "swap_total_mb": g("SwapTotal") // 1024,
            "swap_used_mb": (g("SwapTotal") - g("SwapFree")) // 1024,
        }
        zram = 0
        for z in glob.glob("/sys/block/zram*/mm_stat"):
            f = slurp(z).split()
            if len(f) > 2:
                zram += int(f[2]) // 1048576
        out["zram_used_mb"] = zram
        return out

    def _pressure(self):
        out = {}
        for k in ("cpu", "memory", "io"):
            m = re.search(rb"some avg10=([\d.]+) avg60=([\d.]+)", slurp("/proc/pressure/" + k))
            out["psi_" + {"memory": "mem"}.get(k, k)] = float(m.group(1)) if m else 0.0
        return out

    def _find_temp(self):
        for hw in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
            if read(hw + "/name") not in ("coretemp", "k10temp", "zenpower"):
                continue
            for lbl in sorted(glob.glob(hw + "/temp*_label")):
                if re.match(r"Package|Tctl$|Tdie$", read(lbl)):
                    return lbl[:-6] + "_input"
            if os.path.exists(hw + "/temp1_input"):
                return hw + "/temp1_input"
        fallback = [None, None]
        for z in sorted(glob.glob("/sys/class/thermal/thermal_zone*")):
            if not read(z + "/temp").lstrip("-").isdigit():
                continue
            kind = read(z + "/type")
            if kind == "x86_pkg_temp":
                return z + "/temp"
            if re.search("cpu|soc", kind, re.I):
                fallback[0] = fallback[0] or z + "/temp"
            fallback[1] = fallback[1] or z + "/temp"
        return fallback[0] or fallback[1] or ""

    def _cpu_temp(self):
        if self.temp_path is None:
            self.temp_path = self._find_temp()
        raw = slurp(self.temp_path).strip() if self.temp_path else b""
        if not raw.isdigit():
            self.temp_path = None   # sensor vanished (module reload): look again
            return 0
        return int(raw) // 1000

    def _freq(self, every):
        cpus = range(NCORES) if every else (0,)
        vals = [num(slurp("/sys/devices/system/cpu/cpu%d/cpufreq/scaling_cur_freq" % c).decode())
                for c in cpus]
        vals = [v / 1000 for v in vals if v]
        if not vals:
            m = re.search(rb"^cpu MHz\s*:\s*([\d.]+)", slurp("/proc/cpuinfo"), re.M)
            return int(float(m.group(1))) if m else 0
        return int(sum(vals) / len(vals))

    def _disks(self, dt, mono):
        cur = {}
        for line in slurp("/proc/diskstats").decode().splitlines():
            f = line.split()
            if len(f) > 12:
                cur[f[2]] = (int(f[5]), int(f[9]), int(f[12]))
        rate = {}
        for dev, (r, w, busy) in cur.items():
            pr, pw, pb = self.prev_disk.get(dev, (r, w, busy))
            rate[dev] = (max(0, r - pr) / 2 / dt, max(0, w - pw) / 2 / dt,
                         min(100.0, max(0, busy - pb) / 10 / dt))
        self.prev_disk = cur
        if mono - self.mounts_at > 30:
            self.mounts_at = mono
            self.mounts = self._read_mounts()
        disks, tr, tw = [], 0.0, 0.0
        for m in self.mounts:
            r, w, busy = rate.get(m["dev"], (0.0, 0.0, 0.0))
            tr += r
            tw += w
            disks.append(dict(m, read_kbs=round(r, 1), write_kbs=round(w, 1), busy_pct=round(busy, 1)))
        if not disks:
            for dev, (r, w, _b) in rate.items():
                if not re.match(r"(loop|dm-|ram|zram|sr)|.*\d+p\d+$|sd[a-z]+\d+$", dev):
                    tr += r
                    tw += w
        return {"disks": disks, "disk_pct": int(max([d["pct"] for d in disks], default=0)),
                "disk_io": round(tr + tw, 1), "disk_r": round(tr, 1), "disk_w": round(tw, 1)}

    @staticmethod
    def _read_mounts():
        """One entry per real block device. Only /dev-backed filesystems are
        asked for their size, so network mounts can't hang the engine and
        efivarfs (a slow firmware call that made USB audio drop out) is never
        touched."""
        best = {}
        for line in slurp("/proc/self/mounts").decode(errors="replace").splitlines():
            f = line.split(" ")
            if len(f) < 3 or not f[0].startswith("/dev/") or f[0].startswith("/dev/loop"):
                continue
            mount = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), f[1])
            dev = os.path.basename(os.path.realpath(f[0]))
            if dev not in best or len(mount) < len(best[dev][0]):
                best[dev] = (mount, f[2])
        out = []
        for dev, (mount, fs) in best.items():
            try:
                s = os.statvfs(mount)
            except OSError:
                continue
            total, free = s.f_blocks * s.f_frsize, s.f_bfree * s.f_frsize
            avail = s.f_bavail * s.f_frsize
            if total <= 0:
                continue
            used = total - free
            out.append({"dev": dev, "mount": mount, "fs": fs,
                        "size_gb": round(total / 2**30, 1), "used_gb": round(used / 2**30, 1),
                        "free_gb": round(avail / 2**30, 1),
                        "pct": round(used * 100 / (used + avail), 1) if used + avail else 0.0})
        out.sort(key=lambda d: (d["mount"] != "/", d["mount"]))
        return out

    def _net(self, dt):
        nets, trx, ttx = [], 0, 0
        for line in slurp("/proc/net/dev").decode().splitlines()[2:]:
            name, _, rest = line.partition(":")
            name = name.strip()
            if VIRTUAL_NET.match(name.lower()):
                continue
            f = rest.split()
            rx, tx = int(f[0]), int(f[8])
            trx += rx
            ttx += tx
            prx, ptx = self.prev_net.get(name, (rx, tx))
            self.prev_net[name] = (rx, tx)
            er, et = self.net_ema.get(name, (0.0, 0.0))
            er = 0.5 * max(0, rx - prx) / 1024 / dt + 0.5 * er
            et = 0.5 * max(0, tx - ptx) / 1024 / dt + 0.5 * et
            er, et = (0.0 if er < 0.05 else er), (0.0 if et < 0.05 else et)
            self.net_ema[name] = (er, et)
            nets.append({"iface": name, "rx_kbs": round(er, 1), "tx_kbs": round(et, 1),
                         "rx_total": rx, "tx_total": tx,
                         "up": read("/sys/class/net/%s/operstate" % name) != "down"})
        return {"nets": nets, "net_rx_bytes": trx, "net_tx_bytes": ttx,
                "net_rx_kbs": round(sum(n["rx_kbs"] for n in nets), 1),
                "net_tx_kbs": round(sum(n["tx_kbs"] for n in nets), 1)}

    def _battery(self):
        out = {"present": 0, "percent": 0, "status": "", "power_w": 0, "model": "",
               "health_pct": 0, "cycles": 0, "full_wh": 0, "design_wh": 0, "minutes_left": 0}
        for path in sorted(glob.glob("/sys/class/power_supply/*/uevent")):
            u = dict(ln.split("=", 1) for ln in slurp(path).decode(errors="replace").splitlines() if "=" in ln)
            g = lambda k: num(u.get("POWER_SUPPLY_" + k, ""))  # noqa: E731,B023
            # SCOPE=Device is a mouse or headset, not this computer's battery.
            if u.get("POWER_SUPPLY_TYPE") != "Battery" or u.get("POWER_SUPPLY_SCOPE") == "Device":
                continue
            volts = (g("VOLTAGE_NOW") or g("VOLTAGE_MIN_DESIGN")) / 1e6
            nominal = (g("VOLTAGE_MIN_DESIGN") or g("VOLTAGE_NOW")) / 1e6
            now = g("ENERGY_NOW") / 1e6 or g("CHARGE_NOW") / 1e6 * nominal
            full = g("ENERGY_FULL") / 1e6 or g("CHARGE_FULL") / 1e6 * nominal
            design = g("ENERGY_FULL_DESIGN") / 1e6 or g("CHARGE_FULL_DESIGN") / 1e6 * nominal
            power = g("POWER_NOW") / 1e6 or abs(g("CURRENT_NOW")) / 1e6 * volts
            status = u.get("POWER_SUPPLY_STATUS", "")
            self.bat_ema = power if not self.bat_ema else 0.2 * power + 0.8 * self.bat_ema
            left = 0
            if self.bat_ema > 0.5:
                if status == "Discharging":
                    left = now / self.bat_ema * 60
                elif status == "Charging" and full > now:
                    left = (full - now) / self.bat_ema * 60
            if status not in ("Discharging", "Charging"):
                self.bat_ema = 0.0
            out.update({"present": 1, "percent": int(g("CAPACITY")), "status": status,
                        "power_w": round(power, 1), "model": u.get("POWER_SUPPLY_MODEL_NAME", "").strip(),
                        "health_pct": round(min(100, full * 100 / design)) if design else 0,
                        "cycles": int(g("CYCLE_COUNT")), "full_wh": round(full, 1),
                        "design_wh": round(design, 1), "minutes_left": int(min(left, 6000))})
            break
        return out

    def _throttle(self, mono):
        """How often and how long the CPU slowed itself down for heat."""
        if mono - self.thr_at > 10:
            self.thr_at = mono
            n = ms = 0
            for d in glob.glob("/sys/devices/system/cpu/cpu[0-9]*/thermal_throttle"):
                n = max(n, int(num(read(d + "/package_throttle_count"))))
                ms = max(ms, int(num(read(d + "/package_throttle_total_time_ms"))))
            self.throttle, self.throttle_ms = n, ms
        return {"throttle_count": self.throttle, "throttle_ms": self.throttle_ms}

    def _hardware(self, mono, detail):
        if mono - self.hw_at < (4 if detail else 60):
            return self.hw
        self.hw_at = mono
        sensors, fans = [], []
        for hw in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
            chip = read(hw + "/name")
            for t in sorted(glob.glob(hw + "/temp*_input"), key=lambda s: (len(s), s)):
                v = num(read(t), -1)
                if v <= 0 or v > 150000:
                    continue
                sensors.append({"chip": chip, "label": clean(read(t[:-6] + "_label") or ""),
                                "temp": round(v / 1000), "max": round(num(read(t[:-6] + "_crit")) / 1000)})
            for t in sorted(glob.glob(hw + "/fan*_input")):
                fans.append({"chip": chip, "label": clean(read(t[:-6] + "_label") or os.path.basename(t)[:-6]),
                             "rpm": int(num(read(t)))})
        self.hw = {"sensors": sensors[:40], "fans": fans[:12]}
        return self.hw

    def _own_cost(self, dt):
        """The engine's own CPU use (helpers included), as % of one core."""
        t = os.times()
        used = t.user + t.system + t.children_user + t.children_system
        pct = 0.0 if self.own_cpu is None else max(0.0, used - self.own_cpu) * 100 / dt
        self.own_cpu = used
        f = slurp("/proc/self/statm").split()
        return {"cpu_core_pct": round(pct, 2), "rss_mb": round(int(f[1]) * PAGE_KB / 1024, 1)}

    # ---- one tick ---------------------------------------------------------
    def tick(self, detail=False, procs=True):
        """One reading. With procs=False only the totals are read, which is a
        fraction of the work: walking every process is most of the cost."""
        mono = time.monotonic()
        dt = max(0.05, mono - self.prev_t) if self.prev_t else 1.0
        self.prev_t = mono
        if procs:
            scan_dt = max(0.05, mono - self.scan_t) if self.scan_t else 1.0
            self.scan_t = mono
            self._scan(scan_dt)
        cpu, cores = self._cpu()
        load = slurp("/proc/loadavg").split()
        d = dict(self.identity)
        d.update(self._mem())
        d.update(self._pressure())
        d.update(self._disks(dt, mono))
        d.update(self._net(dt))
        # The battery controller and the graphics driver are slow to answer
        # (15 ms and more each), so they are asked less often in the background.
        if mono - self.gpu_at >= (1.8 if detail else 5):
            self.gpu_at, self.gpu_last = mono, self.gpu.sample(detail)
        d.update(self.gpu_last)
        if self.bat is None or mono - self.bat_at >= (5 if detail else 15):
            self.bat_at, self.bat = mono, self._battery()
        d.update(self._throttle(mono))
        d.update(self._hardware(mono, detail))
        if procs and mono - self.gpu_procs_at > (4 if detail else 50):
            self.gpu_procs_at = mono
            total = d["gpu_mem_total_mb"]
            per = self.gpu.processes()
            for p in self.procs.values():
                g = per.get(p.pid)
                p.gpu_mem = g[0] if g else 0
                # Real load when the driver reports it, else share of memory.
                p.gpu = 0.0 if not g else (g[1] if g[1] is not None
                                           else (g[0] * 100 / total if total else 0.0))
        d.update({
            "cpu_pct": cpu, "cores": cores, "cpu_temp": self._cpu_temp(),
            "cpu_hz_mhz": self._freq(detail),
            "load_1": float(load[0]), "load_5": float(load[1]), "load_15": float(load[2]),
            "uptime_s": int(float(slurp("/proc/uptime").split()[0])),
            "battery": self.bat, "proc_count": len(self.procs),
            "ts": int(time.time()), "self": self._own_cost(dt),
        })
        self.last = d
        if not procs:
            return d
        # With the window open every app shows its disk use, not just the top.
        for p in (self.procs.values() if detail else self.top()):
            if not p.kernel:
                self._io(p, scan_dt)
        return d


def clean(s):
    """Names go to the UI as plain text: no control characters or markup."""
    return re.sub(r"[<>\x00-\x1f\x7f]", " ", s or "").strip()


if __name__ == "__main__":
    s = Sampler()
    s.tick()
    time.sleep(1)
    r = s.tick(True)
    print({k: v for k, v in r.items() if k != "cores"})
    for g in s.groups(12):
        print(g["name"], g["cpu"], g["rss_mb"], g["count"], {p.name for p in g["ps"]})
