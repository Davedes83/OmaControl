#!/usr/bin/python3
"""Omasense long-term history.

  metrics       raw samples, 7 days (existing table, shared with the CLI)
  metrics_min   one averaged row per minute, 90 days
  app_hour      what each app used per hour, 90 days
  omc_state     small bookkeeping values

The base tables are created by schema.sh; this adds the long-term ones.
"""
import json
import os
import sqlite3
import subprocess
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DAY = 86400
KEEP_RAW = 7 * DAY
KEEP_LONG = 60 * DAY           # 30 days of charts, and as much again to compare with
KEEP_PROCS = DAY
KEEP_EVENTS = 30 * DAY
MAX_EVENTS = 5000
MAX_APPS = 4000
# Whatever the ages say, the history never holds more than this. The oldest
# readings go first when it does.
MAX_BYTES = 75 * 1024 * 1024

DDL = """
CREATE TABLE IF NOT EXISTS metrics_min (
  ts INTEGER PRIMARY KEY, cpu REAL, cpu_max REAL, mem REAL, mem_used_mb INTEGER,
  swap_mb INTEGER, gpu REAL, gpu_max REAL, ctemp REAL, ctemp_max REAL, gtemp REAL,
  procs INTEGER, disk_r REAL, disk_w REAL, rx REAL, tx REAL, load1 REAL, freq INTEGER,
  psi_cpu REAL, psi_mem REAL, psi_io REAL, bat_pct INTEGER, bat_w REAL, bat_state TEXT,
  throttle_ms INTEGER, fan INTEGER, cores TEXT);
CREATE TABLE IF NOT EXISTS app_hour (
  hour INTEGER, app TEXT, cpu_s REAL DEFAULT 0, mem_sum REAL DEFAULT 0, minutes INTEGER DEFAULT 0,
  io_kb REAL DEFAULT 0, net_kb REAL DEFAULT 0, batt_wh REAL DEFAULT 0, PRIMARY KEY (hour, app)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS omc_state (k TEXT PRIMARY KEY, v TEXT);
"""
RAW_COLS = ("ts", "cpu_pct", "mem_used_mb", "mem_total_mb", "gpu_pct", "gpu_mem_mb", "gpu_temp",
            "cpu_temp", "proc_count", "disk_pct", "disk_io", "disk_r", "disk_w", "net_rx_bytes",
            "net_tx_bytes")
MIN_COLS = ("ts", "cpu", "cpu_max", "mem", "mem_used_mb", "swap_mb", "gpu", "gpu_max", "ctemp",
            "ctemp_max", "gtemp", "procs", "disk_r", "disk_w", "rx", "tx", "load1", "freq",
            "psi_cpu", "psi_mem", "psi_io", "bat_pct", "bat_w", "bat_state", "throttle_ms", "fan",
            "cores")
SERIES = ("ts", "cpu", "mem_pct", "gpu", "procs", "disk", "rx", "tx", "ctemp", "gtemp", "swap",
          "freq", "psi", "bat", "batw")


def ensure_base(db, data_dir):
    """Create or repair the base tables with the one shared implementation."""
    rc = subprocess.run(
        ["/bin/sh", "-c", '. "$1/schema.sh"; schema_repair "$2" "$3"', "sh", HERE, db, data_dir],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, check=False)
    return rc.returncode == 0, rc.stderr.strip()


class Store:
    def __init__(self, db):
        self.db = db
        self.con = sqlite3.connect(db, timeout=3)
        self.con.execute("PRAGMA synchronous=NORMAL")
        self.con.executescript(DDL)
        self.raw = []
        # The plugin was called OmaControl before 2.1: keep its own totals as one app.
        with self.con:
            self.con.execute(
                """INSERT INTO app_hour(hour,app,cpu_s,mem_sum,minutes,io_kb,net_kb,batt_wh)
                   SELECT hour,'Omasense',cpu_s,mem_sum,minutes,io_kb,net_kb,batt_wh
                     FROM app_hour WHERE app='OmaControl'
                   ON CONFLICT(hour,app) DO UPDATE SET cpu_s=cpu_s+excluded.cpu_s,
                     mem_sum=mem_sum+excluded.mem_sum, minutes=minutes+excluded.minutes,
                     io_kb=io_kb+excluded.io_kb, net_kb=net_kb+excluded.net_kb,
                     batt_wh=batt_wh+excluded.batt_wh""")
            self.con.execute("DELETE FROM app_hour WHERE app='OmaControl'")
        if self.get("min_backfill") != "1":
            self._backfill()

    def get(self, k, default=None):
        r = self.con.execute("SELECT v FROM omc_state WHERE k=?", (k,)).fetchone()
        return r[0] if r else default

    def put(self, k, v):
        with self.con:
            self.con.execute("INSERT OR REPLACE INTO omc_state VALUES (?,?)", (k, str(v)))

    def _backfill(self):
        """First start after the upgrade: build minutes from the raw samples,
        so the long views aren't empty."""
        with self.con:
            self.con.execute("""
              INSERT OR IGNORE INTO metrics_min (ts, cpu, cpu_max, mem, mem_used_mb, gpu, gpu_max,
                ctemp, ctemp_max, gtemp, procs, disk_r, disk_w, rx, tx)
              SELECT ts/60*60, round(avg(cpu_pct),1), max(cpu_pct),
                round(avg(mem_used_mb*100.0/nullif(mem_total_mb,0)),1), round(avg(mem_used_mb)),
                round(avg(gpu_pct),1), max(gpu_pct), round(avg(nullif(cpu_temp,0)),1), max(cpu_temp),
                round(avg(nullif(gpu_temp,0)),1), round(avg(proc_count)), round(avg(disk_r),1),
                round(avg(disk_w),1),
                round((max(net_rx_bytes)-min(net_rx_bytes))/1024.0/nullif(max(ts)-min(ts),0),1),
                round((max(net_tx_bytes)-min(net_tx_bytes))/1024.0/nullif(max(ts)-min(ts),0),1)
              FROM metrics GROUP BY ts/60""")
            self.con.execute("INSERT OR REPLACE INTO omc_state VALUES ('min_backfill','1')")

    # ---- writing ----------------------------------------------------------
    def add_raw(self, d):
        row = [d.get(k) for k in RAW_COLS]
        if self.raw and self.raw[-1][0] == row[0]:
            self.raw[-1] = row
        else:
            self.raw.append(row)

    def flush(self):
        """Samples are written in batches so the disk isn't touched every tick."""
        if not self.raw:
            return
        with self.con:
            self.con.executemany(
                "INSERT OR REPLACE INTO metrics (%s) VALUES (%s)"
                % (",".join(RAW_COLS), ",".join("?" * len(RAW_COLS))), self.raw)
        self.raw = []

    def add_minute(self, row, snapshot, usage):
        with self.con:
            self.con.execute("INSERT OR REPLACE INTO metrics_min (%s) VALUES (%s)" % (
                ",".join(MIN_COLS), ",".join("?" * len(MIN_COLS))), [row.get(k) for k in MIN_COLS])
            self.con.execute("INSERT OR REPLACE INTO proc_history VALUES (?,?)",
                             (row["ts"], json.dumps(snapshot, separators=(",", ":"))))
            hour = row["ts"] // 3600 * 3600
            self.con.executemany(
                """INSERT INTO app_hour (hour, app, cpu_s, mem_sum, minutes, io_kb, net_kb, batt_wh)
                   VALUES (?,?,?,?,1,?,?,?) ON CONFLICT(hour, app) DO UPDATE SET
                   cpu_s=cpu_s+excluded.cpu_s, mem_sum=mem_sum+excluded.mem_sum, minutes=minutes+1,
                   io_kb=io_kb+excluded.io_kb, net_kb=net_kb+excluded.net_kb,
                   batt_wh=batt_wh+excluded.batt_wh""",
                [(hour, u["app"], u["cpu_s"], u["mem_mb"], u["io_kb"], u["net_kb"], u["batt_wh"])
                 for u in usage])

    def prune(self, now):
        with self.con:
            for table, col, keep in (("metrics", "ts", KEEP_RAW), ("metrics_min", "ts", KEEP_LONG),
                                     ("app_hour", "hour", KEEP_LONG), ("proc_history", "ts", KEEP_PROCS),
                                     ("events", "ts", KEEP_EVENTS), ("privacy_events", "ts", KEEP_EVENTS)):
                self.con.execute("DELETE FROM %s WHERE %s < ?" % (table, col), (now - keep,))
            # Apps that did next to nothing in an hour are not worth keeping
            # once the weekly report no longer covers them.
            self.con.execute("DELETE FROM app_hour WHERE hour < ? AND cpu_s < 5 AND io_kb < 10240 AND net_kb < 1024",
                             (now - 8 * DAY,))
            for table in ("events", "privacy_events"):
                self.con.execute("DELETE FROM %s WHERE id <= (SELECT max(id) FROM %s) - ?" % (table, table),
                                 (MAX_EVENTS,))
            self.con.execute("""DELETE FROM app_meta WHERE rowid IN
                (SELECT rowid FROM app_meta ORDER BY updated DESC LIMIT -1 OFFSET ?)""", (MAX_APPS,))
        self._cap(now)
        self._reclaim()

    def _pages(self):
        size, count, free = (self.con.execute("PRAGMA " + p).fetchone()[0]
                             for p in ("page_size", "page_count", "freelist_count"))
        return size, count, free

    def used_bytes(self):
        size, count, free = self._pages()
        return size * (count - free)

    def _cap(self, now):
        """Hard limit: thin out from the oldest end until the data fits."""
        steps = [("metrics", "ts", d) for d in (5, 3, 1)] + [("proc_history", "ts", 0.25)]
        steps += [(t, c, d) for d in (45, 30, 14, 7) for t, c in (("app_hour", "hour"), ("metrics_min", "ts"))]
        for table, col, days in steps:
            if self.used_bytes() <= MAX_BYTES:
                return
            with self.con:
                self.con.execute("DELETE FROM %s WHERE %s < ?" % (table, col), (now - int(days * DAY),))

    def _reclaim(self):
        """Deleting only marks space as free; hand it back when it adds up."""
        size, count, free = self._pages()
        if free * size > 8 * 1024 * 1024 and free * 4 > count:
            try:
                self.con.execute("VACUUM")
                self.con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            except sqlite3.OperationalError:
                pass        # someone else is using it; next hour will do

    def add_event(self, ts, kind, msg, app="", publisher="", read=1):
        with self.con:
            self.con.execute("INSERT INTO events (ts, type, app, publisher, msg, read) VALUES (?,?,?,?,?,?)",
                             (ts, kind, app, publisher, msg, read))

    def spike(self, ts, kind, msg):
        """Metric spike, at most one per kind every five minutes."""
        if not self.con.execute("SELECT 1 FROM events WHERE type=? AND ts>? LIMIT 1",
                                (kind, ts - 300)).fetchone():
            self.add_event(ts, kind, msg, read=0)

    # ---- reading ----------------------------------------------------------
    def _series(self, sql, args):
        out = []
        for r in self.con.execute(sql, args):
            out.append({k: (round(v, 1) if isinstance(v, float) else v)
                        for k, v in zip(SERIES, r) if v is not None})
        return out

    def recent(self, now, secs=3600, step=10):
        self.flush()
        return self._series(
            """SELECT ts/:s*:s, avg(cpu_pct), avg(mem_used_mb*100.0/nullif(mem_total_mb,0)), avg(gpu_pct),
                 round(avg(proc_count)), avg(disk_io),
                 max(0,(max(net_rx_bytes)-min(net_rx_bytes))/1024.0/nullif(max(ts)-min(ts),0)),
                 max(0,(max(net_tx_bytes)-min(net_tx_bytes))/1024.0/nullif(max(ts)-min(ts),0)),
                 avg(cpu_temp), avg(gpu_temp), NULL, NULL, NULL, NULL, NULL
               FROM metrics WHERE ts > :t GROUP BY ts/:s ORDER BY 1""", {"s": step, "t": now - secs})

    def long(self, now, secs, step):
        return self._series(
            """SELECT ts/:s*:s, avg(cpu), avg(mem), avg(gpu), round(avg(procs)), avg(disk_r+disk_w),
                 avg(rx), avg(tx), avg(ctemp), avg(gtemp), avg(swap_mb), avg(freq),
                 avg(max(psi_mem, psi_io)), avg(bat_pct), avg(bat_w)
               FROM metrics_min WHERE ts > :t GROUP BY ts/:s ORDER BY 1""", {"s": step, "t": now - secs})

    def history(self, now):
        return {"history_1h": self.recent(now), "history_6h": self.long(now, 21600, 120),
                "history_1d": self.long(now, DAY, 300), "history_7d": self.long(now, 7 * DAY, 3600),
                "history_30d": self.long(now, 30 * DAY, 4 * 3600)}

    def baseline(self, now):
        """What is normal around this time of day. Prefers the same weekday
        when at least three of them are on record, else any day."""
        lt = time.localtime(now)
        sec = lt.tm_hour * 3600 + lt.tm_min * 60
        for same_day in (True, False):
            slots = []
            for back in range(1, 57 if same_day else 15):
                if same_day and back % 7:
                    continue
                mid = now - back * DAY
                r = self.con.execute(
                    "SELECT avg(cpu), avg(mem), avg(CASE WHEN ctemp>25 THEN ctemp END), count(*) FROM metrics_min WHERE ts BETWEEN ? AND ?",
                    (mid - 3600, mid + 3600)).fetchone()
                if r[3] >= 20:
                    slots.append(r)
            if len(slots) >= 3:
                def mean(i, rows=tuple(slots)):
                    v = [s[i] for s in rows if s[i] is not None]
                    return round(sum(v) / len(v), 1) if v else 0
                return {"cpu": mean(0), "mem": mean(1), "ctemp": mean(2), "days": len(slots),
                        "weekday": lt.tm_wday if same_day else -1, "second": sec}
        return None

    def report(self, now, days=7):
        """The week in numbers for the Insights page."""
        t0 = now - days * DAY
        con = self.con

        def tops(col, unit, limit=6):
            tot = con.execute("SELECT sum(%s) FROM app_hour WHERE hour>?" % col, (t0,)).fetchone()[0] or 0
            rows = con.execute(
                "SELECT app, sum(%s) v FROM app_hour WHERE hour>? GROUP BY app HAVING v>0 ORDER BY v DESC LIMIT ?"
                % col, (t0, limit)).fetchall()
            return [{"app": a, "v": round(v / unit, 3), "share": round(v * 100 / tot, 1)} for a, v in rows]

        def totals(a, b):
            r = con.execute(
                """SELECT count(*), avg(cpu), avg(mem), max(ctemp_max), sum(rx)*60, sum(tx)*60,
                     sum(disk_w)*60, max(cpu_max), avg(CASE WHEN ctemp>25 THEN ctemp END) FROM metrics_min WHERE ts>? AND ts<=?""",
                (a, b)).fetchone()
            return {"minutes": r[0], "cpu": round(r[1] or 0, 1), "mem": round(r[2] or 0, 1),
                    "ctemp_max": r[3] or 0, "rx_gb": round((r[4] or 0) / 1048576, 2),
                    "tx_gb": round((r[5] or 0) / 1048576, 2), "write_gb": round((r[6] or 0) / 1048576, 1),
                    "ctemp": round(r[8] or 0, 1)}
        hot = []
        for ts, temp in con.execute(
                """SELECT ts, max(ctemp_max) m FROM metrics_min WHERE ts>? AND ctemp_max>0
                   GROUP BY ts/3600 ORDER BY m DESC, ts DESC LIMIT 4""", (t0,)).fetchall():
            app = con.execute("SELECT app FROM app_hour WHERE hour=? ORDER BY cpu_s DESC LIMIT 1",
                              (ts // 3600 * 3600,)).fetchone()
            hot.append({"ts": ts, "temp": temp, "app": app[0] if app else ""})
        off = time.localtime(now).tm_gmtoff
        heat = [[r[0] * DAY - off, r[1], round(r[2], 1)] for r in con.execute(
            """SELECT (ts+:o)/86400, (ts+:o)%86400/3600, avg(cpu) FROM metrics_min
               WHERE ts>:t GROUP BY 1,2""", {"o": off, "t": t0})]
        ev = dict(con.execute("SELECT type, count(*) FROM events WHERE ts>? GROUP BY type", (t0,)).fetchall())
        since = con.execute("SELECT min(hour) FROM app_hour").fetchone()[0] or now
        batt = con.execute(
            "SELECT count(*), sum(bat_w)/60 FROM metrics_min WHERE ts>? AND bat_state='Discharging'",
            (t0,)).fetchone()
        return {"days": days, "since": max(since, t0), "now": totals(t0, now), "before": totals(t0 - days * DAY, t0),
                "cpu": tops("cpu_s", 3600), "mem": self._mem_tops(t0), "net": tops("net_kb", 1048576),
                "io": tops("io_kb", 1048576), "battery": tops("batt_wh", 1),
                "battery_minutes": batt[0], "battery_wh": round(batt[1] or 0, 1),
                "hottest": hot, "heat": heat, "events": ev}

    def range_apps(self, t1, t2, metric):
        """Busiest apps between two times from the hourly totals, as averages
        in the unit the chart uses (%, KB/s). Hours are the finest step kept."""
        h1, h2 = t1 // 3600 * 3600, t2 // 3600 * 3600
        span = max(60, min(int(time.time()), h2 + 3600) - h1)
        expr = {"cpu": "sum(cpu_s)*100/%d" % (span * (os.cpu_count() or 1)), "mem": "sum(mem_sum)/sum(minutes)",
                "disk": "sum(io_kb)/%d" % span, "net": "sum(net_kb)/%d" % span}.get(metric)
        if not expr:
            return []
        rows = self.con.execute(
            "SELECT app, %s v FROM app_hour WHERE hour BETWEEN ? AND ? GROUP BY app HAVING v>0 "
            "ORDER BY v DESC LIMIT 10" % expr, (h1, h2)).fetchall()
        if metric == "mem":
            total = os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") / 1048576
            rows = [(a, v * 100 / total) for a, v in rows]
        return [{"name": a, "pretty": a, "v": round(v, 2)} for a, v in rows]

    def _mem_tops(self, t0):
        return [{"app": a, "v": round(v / 1024, 2), "share": 0} for a, v in self.con.execute(
            """SELECT app, sum(mem_sum)/sum(minutes) v FROM app_hour WHERE hour>?
               GROUP BY app HAVING sum(minutes)>=5 ORDER BY v DESC LIMIT 6""", (t0,))]

    def detail_series(self, now, secs):
        """Extra columns for the hardware pages: per-core load and battery."""
        step = max(60, secs // 180 // 60 * 60)
        rows = self.con.execute(
            """SELECT ts/:s*:s, avg(psi_cpu), avg(psi_mem), avg(psi_io), avg(swap_mb), avg(bat_pct),
                 avg(bat_w), avg(freq), max(throttle_ms)-min(throttle_ms), avg(disk_r), avg(disk_w), avg(rx), avg(tx)
               FROM metrics_min WHERE ts>:t GROUP BY 1 ORDER BY 1""", {"s": step, "t": now - secs}).fetchall()
        keys = ("ts", "psi_cpu", "psi_mem", "psi_io", "swap", "bat", "batw", "freq", "throttle", "disk_r",
                "disk_w", "rx", "tx")
        return [{k: (round(v, 2) if isinstance(v, float) else v) for k, v in zip(keys, r) if v is not None}
                for r in rows]
