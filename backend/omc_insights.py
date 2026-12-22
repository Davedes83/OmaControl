#!/usr/bin/python3
"""OmaControl insights: turns readings into plain sentences.

Pure functions (no I/O), so every rule can be tested. Each insight carries a
translation key with its arguments and the English text as a fallback.
"""
ORDER = {"critical": 0, "warn": 1, "info": 2, "ok": 3}
APP_BUSY_PCT = 15       # share of the whole CPU that counts as heavy
APP_BUSY_MIN = 5        # for at least this many minutes in a row


def gb(mb):
    return "%.1f GB" % (mb / 1024) if mb >= 1024 else "%d MB" % round(mb)


def minutes(n):
    n = int(round(n))
    if n < 60:
        return "%d min" % n
    return "%d h %d min" % (n // 60, n % 60) if n % 60 else "%d h" % (n // 60)


def make(key, level, title, detail="", metric="", app="", args=()):
    return {"key": key, "level": level, "title": title, "detail": detail,
            "metric": metric, "app": app, "args": [str(a) for a in args]}


def busy_streak(app_minutes, app, floor=APP_BUSY_PCT):
    """(minutes in a row up to now, average % over them) for one app."""
    run = []
    for m in reversed(app_minutes):
        v = m["apps"].get(app, (0, 0))[0]
        if v < floor:
            break
        run.append(v)
    return len(run), (sum(run) / len(run) if run else 0)


def analyze(now, app_minutes, baseline, th, drives=(), kernel_ok=True):
    """
    now          current sample (engine tick)
    app_minutes  [{ts, cpu, mem, ctemp, throttle_ms, apps: {app: (cpu %, MB)}}], oldest first
    baseline     what is usual around this time, or None
    th           resolved alert thresholds
    """
    out = []
    last = app_minutes[-1] if app_minutes else None
    top = sorted(last["apps"].items(), key=lambda kv: -kv[1][0]) if last else []
    fat = sorted(last["apps"].items(), key=lambda kv: -kv[1][1]) if last else []
    total = now.get("mem_total_mb") or 1
    mem = now.get("mem_used_mb", 0) * 100 / total

    # Memory
    if now.get("psi_mem", 0) >= 10 or mem >= th["mem_pct"]:
        app, mb = (fat[0][0], fat[0][1][1]) if fat else ("", 0)
        level = "critical" if now.get("psi_mem", 0) >= 10 or mem >= 95 else "warn"
        out.append(make("mem_low", level, "Memory is running low (%d%% used)" % mem,
                        "%s is using the most: %s" % (app, gb(mb)) if app else "", "mem", app,
                        (round(mem), app, gb(mb))))

    # An app that has been busy for a while
    for app, (_c, _m) in top[:3]:
        n, avg = busy_streak(app_minutes, app)
        if n >= APP_BUSY_MIN:
            out.append(make("app_busy", "warn" if avg >= 40 else "info",
                            "%s has used %d%% CPU for %s" % (app, avg, minutes(n)),
                            "It is the main reason your computer is working hard.", "cpu", app,
                            (app, round(avg), minutes(n))))
            break

    # Heat
    recent = app_minutes[-10:]
    temps = [m["ctemp"] for m in recent[-3:] if m.get("ctemp")]
    warm = sum(temps) / len(temps) if temps else now.get("cpu_temp", 0)
    if len(recent) >= 2:
        slowed = max(0, (recent[-1].get("throttle_ms") or 0) - (recent[0].get("throttle_ms") or 0))
        share = slowed / 10 / max(1, recent[-1]["ts"] - recent[0]["ts"])
        if share >= 3:
            out.append(make("throttled", "warn", "The CPU is slowing itself down to stay cool",
                            "It was held back %d%% of the last %s. Check the vents and fans."
                            % (round(share), minutes(len(recent))), "ctemp", "",
                            (round(share), minutes(len(recent)))))
    if warm >= th["cpu_temp"]:
        out.append(make("hot", "critical" if warm >= 95 else "warn", "The CPU is running hot (%d°C)" % warm,
                        "", "ctemp", "", (round(warm),)))

    # Disk
    if now.get("psi_io", 0) >= 20:
        out.append(make("io_wait", "warn", "Apps are waiting for the disk",
                        "They were held up %d%% of the last 10 seconds." % now["psi_io"], "disk", "",
                        (round(now["psi_io"]),)))
    for d in now.get("disks", []):
        if d["mount"].startswith("/boot") or d["size_gb"] < 4:
            continue
        if d["pct"] >= 90 and d["free_gb"] < 40:
            out.append(make("disk_full", "critical" if d["pct"] >= 97 else "warn",
                            "%s is almost full" % d["mount"], "%.0f GB left of %.0f GB."
                            % (d["free_gb"], d["size_gb"]), "disk", "",
                            (d["mount"], round(d["free_gb"]), round(d["size_gb"]))))
    for d in drives:
        if d.get("failing"):
            out.append(make("drive_failing", "critical", "The drive %s reports it is failing" % d["model"],
                            "Back up your files now.", "disk", "", (d["model"],)))
        elif d.get("bad_sectors", 0) > 0:
            out.append(make("drive_bad", "warn", "The drive %s has %d bad sectors" % (d["model"], d["bad_sectors"]),
                            "Keep a recent backup.", "disk", "", (d["model"], d["bad_sectors"])))

    # Battery
    b = now.get("battery") or {}
    if b.get("status") == "Discharging" and 0 < b.get("minutes_left", 0) <= 30:
        out.append(make("bat_low", "warn", "About %s of battery left" % minutes(b["minutes_left"]),
                        "Using %.1f W right now." % b["power_w"], "battery", "",
                        (minutes(b["minutes_left"]), b["power_w"])))
    if b.get("present") and 0 < b.get("health_pct", 0) < 70:
        out.append(make("bat_worn", "info", "The battery holds %d%% of its original charge" % b["health_pct"],
                        "", "battery", "", (b["health_pct"],)))

    # An app that keeps growing
    if len(app_minutes) >= 30 and fat:
        old = app_minutes[max(0, len(app_minutes) - 60)]
        half = app_minutes[-15]
        span = len(app_minutes[-60:])
        for app, (_c, mb) in fat[:5]:
            before = old["apps"].get(app, (0, 0))[1]
            mid = half["apps"].get(app, (0, 0))[1]
            if before > 100 and mb - before > 1024 and before < mid < mb:
                out.append(make("app_growing", "info", "%s keeps using more memory" % app,
                                "Up %s in the last %s, now %s." % (gb(mb - before), minutes(span), gb(mb)),
                                "mem", app, (app, gb(mb - before), minutes(span), gb(mb))))
                break

    # Compared with normal
    if baseline and len(recent) >= 5:
        mean = lambda k: sum(m[k] for m in recent) / len(recent)  # noqa: E731
        for k, name, floor in (("mem", "Memory", 12), ("cpu", "CPU", 12)):
            v, usual = mean(k), baseline[k]
            if usual > 0 and v - usual >= floor and v >= usual * 1.3:
                out.append(make("above_" + k, "info", "%s use is higher than usual" % name,
                                "%d%% now, normally about %d%% at this time." % (v, usual), k, "",
                                (round(v), round(usual))))

    if not kernel_ok:
        out.append(make("restart", "info", "Restart to finish a system update",
                        "The running kernel was replaced by an update.", "", ""))

    out.sort(key=lambda i: ORDER[i["level"]])
    if not [i for i in out if i["level"] in ("critical", "warn")]:
        free = gb(now.get("mem_avail_mb", 0))
        out.insert(0, make("all_good", "ok", "Everything is running smoothly",
                           "CPU %d%%, %s of memory free, %d°C." % (now.get("cpu_pct", 0), free, now.get("cpu_temp", 0)),
                           "", "", (round(now.get("cpu_pct", 0)), free, now.get("cpu_temp", 0))))
    return out[:8]
