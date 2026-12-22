#!/usr/bin/python3
"""Network use per process, from the byte counters the kernel keeps for every
TCP connection. Traffic to this computer itself is left out. UDP (which
includes QUIC, so some browser traffic) carries no such counters, so it only
shows in the totals, not per app.
"""
import re
import subprocess
import time

LINE = re.compile(r"^(\S+)\s+\d+\s+\d+\s+(\S+)\s+(\S+)")
OWNERS = re.compile(r"pid=(\d+),fd=")
SENT = re.compile(r"\bbytes_sent:(\d+)")
RECEIVED = re.compile(r"\bbytes_received:(\d+)")
LOCAL = re.compile(r"^(127\.|\[::1\]|\[::ffff:127\.)")


def parse(text):
    """{(local, peer): (pid, received, sent)} from `ss -tinpHO`."""
    out = {}
    for ln in text.splitlines():
        m, pid = LINE.match(ln), OWNERS.search(ln)
        if not m or not pid or LOCAL.match(m.group(3)):
            continue
        s, r = SENT.search(ln), RECEIVED.search(ln)
        out[m.group(2), m.group(3)] = (int(pid.group(1)), int(r.group(1)) if r else 0, int(s.group(1)) if s else 0)
    return out


class NetUse:
    def __init__(self):
        self.prev = None
        self.at = 0.0

    def step(self, cur, now):
        """({pid: (KB received, KB sent)} since the last call, seconds)."""
        old, self.prev = self.prev, cur
        span, self.at = max(0.5, now - self.at), now
        use = {}
        if old is None:
            return use, 0
        for key, (pid, r, s) in cur.items():
            # A connection opened since the last look starts from zero.
            _p, r0, s0 = old.get(key, (pid, 0, 0))
            if r < r0 or s < s0:
                r0 = s0 = 0
            a, b = use.get(pid, (0.0, 0.0))
            use[pid] = (a + (r - r0) / 1024, b + (s - s0) / 1024)
        return use, span

    def read(self):
        try:
            text = subprocess.run(["ss", "-tinpHO"], capture_output=True, text=True, timeout=10,
                                  check=False, errors="replace").stdout
        except (OSError, subprocess.SubprocessError):
            return None
        return self.step(parse(text), time.monotonic())
