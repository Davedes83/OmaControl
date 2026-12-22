"""Checks run by engine-tests.sh: engine_checks.py BACKEND NAME [ARGS]"""
import json
import os
import socket
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
from omc_prefs import resolve_thresholds  # noqa: E402

TH = resolve_thresholds({})
NOW = {"mem_total_mb": 16000, "mem_used_mb": 6000, "mem_avail_mb": 10000, "cpu_pct": 10, "cpu_temp": 50,
       "psi_mem": 0, "psi_io": 0, "disks": [], "battery": {}}


def mins(n, **over):
    return [dict({"ts": 60 * i, "cpu": 10, "mem": 37, "ctemp": 50, "throttle_ms": 0,
                  "apps": {"firefox": (2, 900)}}, **over) for i in range(n)]


def insights():
    from omc_insights import analyze
    keys = lambda *a, **k: [i["key"] for i in analyze(*a, **k)]  # noqa: E731
    assert keys(NOW, [], None, TH) == ["all_good"]
    assert keys(NOW, mins(20), None, TH) == ["all_good"]
    busy = analyze(NOW, mins(12, apps={"blender": (45, 900)}), None, TH)[0]
    assert (busy["key"], busy["args"]) == ("app_busy", ["blender", "45", "12 min"]), busy
    # A short burst is not worth mentioning.
    assert keys(NOW, mins(10) + mins(3, apps={"x": (90, 10)}), None, TH) == ["all_good"]
    assert keys(dict(NOW, mem_used_mb=15500), mins(5), None, TH)[0] == "mem_low"
    slowed = mins(10)
    for i, m in enumerate(slowed):
        m["throttle_ms"] = i * 6000
    assert "throttled" in keys(NOW, slowed, None, TH)
    assert "hot" in keys(dict(NOW, cpu_temp=97), mins(5, ctemp=97), None, TH)
    full = {"mount": "/", "size_gb": 200, "free_gb": 5, "pct": 97.5}
    assert keys(dict(NOW, disks=[full]), [], None, TH)[0] == "disk_full"
    # 4 TB at 91% still has plenty of room; /boot is meant to be small.
    assert keys(dict(NOW, disks=[dict(full, size_gb=4000, free_gb=360, pct=91),
                                 dict(full, mount="/boot")]), [], None, TH) == ["all_good"]
    assert keys(NOW, [], None, TH, [{"model": "X", "failing": True}])[0] == "drive_failing"
    base = {"cpu": 10, "mem": 20, "ctemp": 45, "days": 4}
    assert "above_mem" in keys(NOW, mins(10, mem=40), base, TH)
    assert "above_mem" not in keys(NOW, mins(10, mem=25), base, TH)
    grow = mins(60)
    for i, m in enumerate(grow):
        m["apps"] = {"leaky": (1, 500 + i * 40)}
    assert "app_growing" in keys(NOW, grow, None, TH)
    assert "restart" in keys(NOW, [], None, TH, kernel_ok=False)
    low = {"status": "Discharging", "minutes_left": 20, "power_w": 15.2}
    assert "bat_low" in keys(dict(NOW, battery=low), [], None, TH)


def grouping():
    from omc_sample import Proc, Sampler
    s = Sampler()
    s.procs = {}

    def add(pid, ppid, name, exe):
        p = Proc(pid)
        p.ppid, p.name, p.exe, p.start, p.kernel = ppid, name, exe, pid, False
        s.procs[pid] = p
    add(900001, 1, "vivaldi-bin", "/opt/vivaldi/vivaldi-bin")
    add(900002, 900001, "vivaldi-bin", "/opt/vivaldi/vivaldi-bin")
    add(900003, 900001, "crashpad", "/opt/vivaldi/crashpad_handler")
    add(900004, 1, "foot", "/usr/bin/foot")
    add(900005, 900004, "bash", "/usr/bin/bash")
    add(900006, 900005, "vim", "/usr/bin/vim")
    add(900007, 900005, "python3", "/usr/bin/python3")
    got = {pid: s._app_of(p, 0) for pid, p in s.procs.items()}
    assert got[900002] == got[900003] == "vivaldi-bin", got
    assert got[900005] == "bash" and got[900006] == "vim", got   # not the terminal's
    # A child of the engine is the monitor's own cost.
    add(os.getpid(), 1, "python3", "/usr/bin/python3")
    add(900009, os.getpid(), "ss", "/usr/bin/ss")
    assert s._app_of(s.procs[900009], 0) == "Omasense"
    # A parent loop (pid reuse) must not hang.
    add(900010, 900011, "a", "/x/a")
    add(900011, 900010, "a", "/x/a")
    s._app_of(s.procs[900010], 0)


def privacy_names():
    import engine
    text = ('Source Output #1\n\tSource: 5\n\t\tapplication.name = "Zoom | \\x"\n'
            '\t\tapplication.process.id = "42"\nSource Output #2\n\tSource: 9\n'
            '\t\tapplication.name = "cava"\n\t\tapplication.process.id = "43"\n')
    engine.run_out = lambda a, *_: "9\tspeakers.monitor\tx\n5\tmic\tx\n" if "short" in a else text
    got = engine.mic_users()
    assert len(got) == 1 and got[0][1] == 42 and "|" not in got[0][2], got


def net():
    from omc_net import NetUse, parse
    line = 'ESTAB 0 0 %s %s users:(("a",pid=%d,fd=4)) cubic bytes_sent:%d bytes_acked:1 bytes_received:%d x\n'
    one = parse(line % ("10.0.0.2:5", "1.1.1.1:443", 7, 1024, 2048) + line % ("127.0.0.1:5", "127.0.0.1:9", 8, 9, 9))
    assert list(one.values()) == [(7, 2048, 1024)], one     # not the local one
    n = NetUse()
    assert n.step(one, 100) == ({}, 0)                      # nothing to compare with yet
    two = parse(line % ("10.0.0.2:5", "1.1.1.1:443", 7, 1024, 12288) + line % ("10.0.0.2:6", "1.1.1.1:443", 7, 2048, 0))
    assert n.step(two, 104) == ({7: (10.0, 2.0)}, 4)


def disk_rate():
    """A process read again after a pause must not show a burst."""
    import omc_sample
    s = omc_sample.Sampler()
    p = omc_sample.Proc(1)
    clock = [100.0]
    total = [0]
    omc_sample.time.monotonic = lambda: clock[0]
    omc_sample.slurp = lambda _p: b"read_bytes: %d\nwrite_bytes: 0\n" % total[0]
    s._io(p, 1.0)
    clock[0], total[0] = 200.0, 1024 * 1000
    s._io(p, 1.0)
    assert p.io_kbs == 10, p.io_kbs


def updates():
    from omc_feed import parse_pacman, update_message
    log = ["[2026-12-20T10:00:00+0200] [ALPM] transaction started",
           "[2026-12-20T10:00:01+0200] [ALPM] upgraded zlib (1 -> 2)",
           "[2026-12-20T10:00:01+0200] [ALPM] upgraded linux (1 -> 2)",
           "[2026-12-20T10:00:02+0200] [ALPM] transaction completed", "junk",
           "[2026-12-20T11:00:00+0200] [ALPM] transaction started",
           "[2026-12-20T11:00:00+0200] [ALPM] installed foo (1)",
           "[2026-12-20T11:00:02+0200] [ALPM] transaction completed"]
    got = parse_pacman(log)
    assert len(got) == 1 and got[0][1] == ["zlib", "linux"], got
    assert update_message(got[0][1]) == "Updated 2 packages: linux, zlib"


def mounts():
    import omc_sample
    asked = []
    real = omc_sample.os.statvfs
    omc_sample.slurp = lambda p: (
        b"/dev/sda1 / ext4 rw 0 0\nefivarfs /sys/firmware/efi/efivars efivarfs rw 0 0\n"
        b"srv:/x /mnt/nfs nfs4 rw 0 0\n/dev/loop0 /snap squashfs ro 0 0\n")
    omc_sample.os.statvfs = lambda m: asked.append(m) or real("/")
    omc_sample.Sampler._read_mounts()
    assert asked == ["/"], asked


def store():
    import sqlite3
    from omc_store import Store, ensure_base
    db = os.path.join(os.environ["OMCONTROL_DATA_DIR"], "store.db")
    assert ensure_base(db, os.environ["OMCONTROL_DATA_DIR"])[0]
    now = int(time.time()) // 86400 * 86400 + 43200
    c = sqlite3.connect(db)
    c.executemany("INSERT INTO metrics (ts,cpu_pct,mem_used_mb,mem_total_mb,gpu_pct,cpu_temp,proc_count,disk_io,"
                  "disk_r,disk_w,net_rx_bytes,net_tx_bytes) VALUES (?,20,500,1000,0,60,99,0,0,0,?,0)",
                  [(now - 7200 + i * 2, i * 2048) for i in range(3600)])
    c.commit()
    s = Store(db)
    # Old samples are turned into minutes once, so long views start filled.
    assert s.con.execute("SELECT count(*) FROM metrics_min").fetchone()[0] in (120, 121)
    h = s.history(now)
    assert h["history_1d"][-1]["cpu"] == 20 and h["history_1d"][-1]["mem_pct"] == 50, h["history_1d"][-1]
    assert 0.9 < h["history_1h"][5]["rx"] < 1.1, h["history_1h"][5]
    row = {"ts": now // 60 * 60, "cpu": 50, "cpu_max": 80, "mem": 60}
    use = {"app": "x'); DROP TABLE metrics;--", "cpu_s": 30, "mem_mb": 100, "io_kb": 1, "net_kb": 1, "batt_wh": 0.1}
    s.add_minute(row, [], [use])
    s.add_minute(dict(row, ts=row["ts"] - 60), [], [use])
    # Totals saved under the plugin's old name join the new one, once.
    s.con.executemany("INSERT INTO app_hour (hour,app,cpu_s,minutes) VALUES (?,?,?,1)",
                      [(1, "OmaControl", 2), (1, "Omasense", 3), (2, "OmaControl", 5)])
    s.con.commit()
    for _ in range(2):
        Store(db).con.close()
    own = s.con.execute("SELECT hour,app,cpu_s,minutes FROM app_hour WHERE hour<3 ORDER BY hour").fetchall()
    assert own == [(1, "Omasense", 5, 2), (2, "Omasense", 5, 1)], own
    s.con.execute("DELETE FROM app_hour WHERE hour<3")
    s.con.commit()
    r = s.report(now + 60)
    assert r["cpu"][0]["app"] == use["app"] and r["cpu"][0]["share"] == 100, r["cpu"]
    for back in (7, 14, 21):
        s.con.executemany("INSERT OR REPLACE INTO metrics_min (ts,cpu,mem,ctemp) VALUES (?,10,30,50)",
                          [(now - back * 86400 + i * 60,) for i in range(-30, 30)])
    b = s.baseline(now)
    assert b["mem"] == 30 and b["weekday"] >= 0, b
    s.prune(now + 200 * 86400)
    assert s.con.execute("SELECT count(*) FROM metrics_min").fetchone()[0] == 0


def limits():
    """The history file stays within its limit and gives freed space back."""
    import omc_store
    from omc_store import Store, ensure_base
    db = os.path.join(os.environ["OMCONTROL_DATA_DIR"], "limits.db")
    assert ensure_base(db, os.environ["OMCONTROL_DATA_DIR"])[0]
    st, now = Store(db), int(time.time())
    with st.con:
        st.con.executemany("INSERT INTO metrics (ts, cpu_pct) VALUES (?, 5)", [(now - i * 60,) for i in range(12000)])
        st.con.executemany("INSERT INTO metrics_min (ts, cpu, cores) VALUES (?, 5, ?)",
                           [(now // 60 * 60 - i * 60, "50," * 60) for i in range(80000)])
        st.con.executemany("INSERT INTO app_hour (hour, app, cpu_s) VALUES (?, ?, ?)",
                           [(now // 3600 * 3600 - h * 3600, "app%d" % a, a) for h in range(0, 1000, 4) for a in range(10)])
        st.con.executemany("INSERT INTO events (ts, type) VALUES (?, 'x')", [(now,)] * 5200)
    st.prune(now)
    one = lambda q, *a: st.con.execute(q, a).fetchone()[0]
    assert one("SELECT count(*) FROM events") == omc_store.MAX_EVENTS
    assert one("SELECT min(ts) FROM metrics") >= now - omc_store.KEEP_RAW
    assert one("SELECT count(*) FROM app_hour WHERE cpu_s<5 AND hour<?", now - 8 * 86400) == 0
    assert one("SELECT count(*) FROM metrics_min") > 60000, "under the limit nothing recent goes"
    omc_store.MAX_BYTES = 9 * 1024 * 1024
    st.prune(now)
    assert st.used_bytes() <= omc_store.MAX_BYTES, st.used_bytes()
    assert one("SELECT max(ts) FROM metrics_min") >= now - 120, "the newest readings stay"
    st.con.close()
    assert os.path.getsize(db) < 14 * 1024 * 1024, "freed space is handed back: %d" % os.path.getsize(db)


def alerts():
    from omc_feed import AlertTracker
    t = AlertTracker()
    d = {"ts": 0, "mem_used_mb": 1, "mem_total_mb": 100, "cpu_pct": 99, "gpu_pct": 0, "cpu_temp": 0, "gpu_temp": 0}
    run = lambda ts, cpu: [a["kind"] for a in t.update(dict(d, ts=ts, cpu_pct=cpu), [], TH, bool)]  # noqa: E731
    assert run(1, 99) == []                 # a single spike is ignored
    assert run(3, 99) == ["cpu"]
    assert run(5, 10) == ["cpu"]            # held
    assert run(3 + int(TH["hold"]) + 1, 10) == []


def socket_():
    path, end = sys.argv[3], time.time() + 25
    while True:
        try:
            s = socket.socket(socket.AF_UNIX)
            s.connect(path)
            break
        except OSError:
            assert time.time() < end, "engine did not start"
            time.sleep(0.1)
    assert os.stat(os.path.dirname(path)).st_mode & 0o077 == 0, "socket folder is open to others"
    s.settimeout(25)
    s.sendall(b"window 1\nreport\ndetail 3600\nnonsense\n")
    want = {"live", "window", "slow", "report", "detail"}
    buf, got = b"", {}
    while time.time() < end and not (want <= set(got) and "apps" in got["window"]):
        buf += s.recv(1 << 20)
        *lines, buf = buf.split(b"\n")
        for ln in lines:
            m = json.loads(ln)
            # The lists come with every other window message.
            got[m["t"]] = {**got.get(m["t"], {}), **m["d"]}
    assert want <= set(got), sorted(got)
    for k in ("cpu_pct", "cpu_temp", "gpu_temp", "mem_used_mb", "battery", "nets", "disks", "insights", "unread",
              "alert_thresholds", "uptime_s", "load_1", "swap_used_mb", "proc_count", "self"):
        assert k in got["live"], k
    a = got["window"]["apps"][0]
    for k in ("name", "cpu", "mem", "io", "gpu", "pids", "procs", "spark", "publisher", "verified", "perms",
              "disabled"):
        assert k in a, k
    for k in ("history_1h", "history_30d", "events", "catalog", "protected", "alert_prefs"):
        assert k in got["slow"], k


CHECKS = {f.__name__.rstrip("_"): f for f in (insights, grouping, privacy_names, net, disk_rate, updates, mounts, store, limits, alerts,
                                              socket_)}
CHECKS[sys.argv[2]]()
