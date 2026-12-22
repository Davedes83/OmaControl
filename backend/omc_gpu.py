#!/usr/bin/python3
"""OmaControl GPU readers.

NVIDIA is read through the driver's own library (libnvidia-ml, in-process, no
nvidia-smi launches); nvidia-smi is only a fallback. AMD and Intel come from
sysfs. A laptop GPU that is asleep is never woken: its power state is checked
first, and a GPU that is allowed to sleep is released when it goes idle.
"""
import ctypes
import glob
import os
import subprocess
import time
import xml.etree.ElementTree as ET

ZERO = {
    "gpu_pct": 0, "gpu_mem_mb": 0, "gpu_mem_total_mb": 0, "gpu_temp": 0,
    "gpu_power_w": 0, "gpu_power_max_w": 0, "gpu_fan_pct": 0,
    "gpu_clock_mhz": 0, "gpu_mem_clock_mhz": 0, "gpu_graphics_max_mhz": 0,
    "gpu_name": "", "gpu_driver": "", "gpu_link_gen": "",
    "gpu_link_gen_max": "", "gpu_link_width": "", "gpu_link_width_max": "",
    "gpu_bus": "", "gpu_enc_pct": 0, "gpu_dec_pct": 0,
    "gpu_mem_clock_max_mhz": 0, "gpu_asleep": False,
}
IDLE_RELEASE_S = 60    # idle this long -> let a sleep-capable GPU go
RELEASE_WAIT_S = 30    # still awake this long after that -> someone uses it


def read(path, default=""):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read().strip()
    except OSError:
        return default


def num(text, default=0):
    """Plain number or the default; the driver prints [N/A] and friends."""
    try:
        v = float(str(text).strip().split()[0])
    except (ValueError, IndexError):
        return default
    if v != v or v in (float("inf"), float("-inf")) or v < 0:
        return default
    return int(v) if v == int(v) else v


class _Util(ctypes.Structure):
    _fields_ = [("gpu", ctypes.c_uint), ("mem", ctypes.c_uint)]


class _Mem(ctypes.Structure):
    _fields_ = [("total", ctypes.c_ulonglong), ("free", ctypes.c_ulonglong),
                ("used", ctypes.c_ulonglong)]


class _Mem2(ctypes.Structure):   # leaves out what the driver keeps for itself
    _fields_ = [("version", ctypes.c_uint), ("total", ctypes.c_ulonglong),
                ("reserved", ctypes.c_ulonglong), ("free", ctypes.c_ulonglong),
                ("used", ctypes.c_ulonglong)]


class _Proc(ctypes.Structure):
    _fields_ = [("pid", ctypes.c_uint), ("mem", ctypes.c_ulonglong),
                ("gi", ctypes.c_uint), ("ci", ctypes.c_uint)]


class _ProcUtil(ctypes.Structure):
    _fields_ = [("pid", ctypes.c_uint), ("ts", ctypes.c_ulonglong),
                ("sm", ctypes.c_uint), ("mem", ctypes.c_uint),
                ("enc", ctypes.c_uint), ("dec", ctypes.c_uint)]


class Nvml:
    def __init__(self):
        self.lib = ctypes.CDLL("libnvidia-ml.so.1")
        self.h = ctypes.c_void_p()
        self.static = {}
        self.on = False
        self.util_ts = 0

    def start(self):
        if self.lib.nvmlInit_v2() != 0:
            return False
        if self.lib.nvmlDeviceGetHandleByIndex_v2(0, ctypes.byref(self.h)) != 0:
            self.lib.nvmlShutdown()
            return False
        self.on = True
        if not self.static:
            self.static = self._static()
        return True

    def stop(self):
        if self.on:
            self.lib.nvmlShutdown()
            self.on = False

    def _uint(self, fn, *args):
        v = ctypes.c_uint()
        try:
            rc = getattr(self.lib, fn)(self.h, *args, ctypes.byref(v))
        except AttributeError:
            return 0
        return v.value if rc == 0 else 0

    def _static(self):
        name, drv = ctypes.create_string_buffer(96), ctypes.create_string_buffer(80)
        self.lib.nvmlDeviceGetName(self.h, name, 96)
        self.lib.nvmlSystemGetDriverVersion(drv, 80)
        return {
            "gpu_name": name.value.decode(errors="replace"),
            "gpu_driver": drv.value.decode(errors="replace"),
            "gpu_power_max_w": round(self._uint("nvmlDeviceGetEnforcedPowerLimit") / 1000, 1),
            "gpu_link_gen_max": str(self._uint("nvmlDeviceGetMaxPcieLinkGeneration") or ""),
            "gpu_link_width_max": str(self._uint("nvmlDeviceGetMaxPcieLinkWidth") or ""),
            "gpu_graphics_max_mhz": self._uint("nvmlDeviceGetMaxClockInfo", 0),
            "gpu_mem_clock_max_mhz": self._uint("nvmlDeviceGetMaxClockInfo", 2),
        }

    def sample(self):
        util, mem = _Util(), _Mem()
        if self.lib.nvmlDeviceGetUtilizationRates(self.h, ctypes.byref(util)) != 0:
            util.gpu = 0
        mem2 = _Mem2(version=ctypes.sizeof(_Mem2) | (2 << 24))
        try:
            rc = self.lib.nvmlDeviceGetMemoryInfo_v2(self.h, ctypes.byref(mem2))
        except AttributeError:
            rc = 1
        if rc == 0:
            mem = mem2
        else:
            self.lib.nvmlDeviceGetMemoryInfo(self.h, ctypes.byref(mem))
        out = dict(self.static)
        out.update({
            "gpu_pct": util.gpu,
            "gpu_mem_mb": mem.used // 1048576,
            "gpu_mem_total_mb": mem.total // 1048576,
            "gpu_temp": self._uint("nvmlDeviceGetTemperature", 0),
            "gpu_power_w": round(self._uint("nvmlDeviceGetPowerUsage") / 1000, 1),
            "gpu_fan_pct": self._uint("nvmlDeviceGetFanSpeed"),
            "gpu_clock_mhz": self._uint("nvmlDeviceGetClockInfo", 1),
        })
        return out

    def details(self):
        """Slower-moving values: only read now and then."""
        enc, dec, period = ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint()
        self.lib.nvmlDeviceGetEncoderUtilization(self.h, ctypes.byref(enc), ctypes.byref(period))
        self.lib.nvmlDeviceGetDecoderUtilization(self.h, ctypes.byref(dec), ctypes.byref(period))
        return {
            "gpu_enc_pct": enc.value, "gpu_dec_pct": dec.value,
            "gpu_mem_clock_mhz": self._uint("nvmlDeviceGetClockInfo", 2),
            "gpu_link_gen": str(self._uint("nvmlDeviceGetCurrPcieLinkGeneration") or ""),
            "gpu_link_width": str(self._uint("nvmlDeviceGetCurrPcieLinkWidth") or ""),
        }

    def processes(self):
        """{pid: (memory MB, load % or None)}"""
        out = {}
        for fn in ("nvmlDeviceGetGraphicsRunningProcesses_v3",
                   "nvmlDeviceGetComputeRunningProcesses_v3"):
            n = ctypes.c_uint(128)
            arr = (_Proc * 128)()
            try:
                rc = getattr(self.lib, fn)(self.h, ctypes.byref(n), arr)
            except AttributeError:
                continue
            if rc != 0:
                continue
            for i in range(min(n.value, 128)):
                mb = 0 if arr[i].mem == 0xFFFFFFFFFFFFFFFF else arr[i].mem // 1048576
                out[arr[i].pid] = [max(mb, out.get(arr[i].pid, [0])[0]), None]
        n = ctypes.c_uint(0)
        try:
            fn = self.lib.nvmlDeviceGetProcessUtilization
            fn(self.h, None, ctypes.byref(n), ctypes.c_ulonglong(self.util_ts))
            if 0 < n.value <= 4096:
                arr = (_ProcUtil * n.value)()
                if fn(self.h, arr, ctypes.byref(n), ctypes.c_ulonglong(self.util_ts)) == 0:
                    for v in out.values():
                        v[1] = 0
                    for i in range(n.value):
                        self.util_ts = max(self.util_ts, arr[i].ts)
                        if arr[i].pid in out and arr[i].sm <= 100:
                            out[arr[i].pid][1] = max(out[arr[i].pid][1] or 0, arr[i].sm)
        except AttributeError:
            pass
        return out


class Gpu:
    def __init__(self):
        self.smi = os.environ.get("OMC_NVIDIA_SMI")
        self.kind = ""
        self.nvml = None
        self.dev = ""
        self.extra = {}
        self.extra_at = 0
        self.idle_since = 0
        self.released_at = 0
        self.last_xml = None
        self._detect()

    def _detect(self):
        if self.smi:   # tests (or a user) name the binary: use exactly that
            self.kind = "smi"
            return
        cards = {}
        for d in sorted(glob.glob("/sys/class/drm/card[0-9]*/device")):
            if "-" in os.path.basename(os.path.dirname(d)):
                continue
            cards.setdefault(read(d + "/vendor"), os.path.realpath(d))
        if "0x10de" in cards and os.path.isdir("/proc/driver/nvidia"):
            self.dev = cards["0x10de"]
            try:
                self.nvml = Nvml()
                self.kind = "nvml"
                return
            except OSError:
                if os.path.exists("/usr/bin/nvidia-smi"):
                    self.smi, self.kind = "/usr/bin/nvidia-smi", "smi"
                    return
        if "0x1002" in cards and os.path.exists(cards["0x1002"] + "/gpu_busy_percent"):
            self.dev, self.kind = cards["0x1002"], "amd"
        elif "0x8086" in cards:
            self.dev, self.kind = cards["0x8086"], "intel"

    def _asleep(self):
        return bool(self.dev) and read(self.dev + "/power/runtime_status") == "suspended"

    def _may_sleep(self):
        return bool(self.dev) and read(self.dev + "/power/control") == "auto"

    def sample(self, detail=False):
        out = dict(ZERO)
        try:
            if self.kind == "nvml":
                out.update(self._nvml(detail))
            elif self.kind == "smi":
                out.update(self._smi())
            elif self.kind == "amd":
                out.update(self._amd())
            elif self.kind == "intel":
                out.update(self._intel())
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
        return out

    def _nvml(self, detail):
        now = time.monotonic()
        if self._asleep():
            self.nvml.stop()
            self.released_at = 0
            return dict(self.nvml.static, gpu_asleep=True)
        if not self.nvml.on:
            # Released because it was idle: give it time to fall asleep. If it
            # is still awake afterwards something else is using it.
            if self.released_at and now - self.released_at < RELEASE_WAIT_S and not detail:
                return dict(self.nvml.static)
            if not self.nvml.start():
                return {}
            self.idle_since = now
        out = self.nvml.sample()
        if detail or now - self.extra_at > 60:
            self.extra = self.nvml.details()
            self.extra_at = now
        out.update(self.extra)
        out["gpu_bus"] = os.path.basename(self.dev)
        if out["gpu_pct"] > 0 or detail or not self._may_sleep():
            self.idle_since = now
        elif now - self.idle_since > IDLE_RELEASE_S:
            self.nvml.stop()
            self.released_at = now
        return out

    def processes(self):
        if self.kind == "nvml" and self.nvml.on:
            return self.nvml.processes()
        if self.kind == "smi" and self.last_xml is not None:
            out = {}
            for p in self.last_xml.iter("process_info"):
                pid = num(p.findtext("pid"))
                if pid:
                    out[int(pid)] = [num(p.findtext("used_memory")), None]
            return out
        return {}

    def _run(self, *args):
        return subprocess.run([self.smi, *args], capture_output=True, text=True,
                              timeout=10, check=False).stdout

    def _smi(self):
        csv = self._run(
            "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu,"
            "power.draw,fan.speed,clocks.sm,utilization.encoder,utilization.decoder",
            "--format=csv,noheader,nounits").strip().splitlines()
        if not csv:
            return {}
        f = (csv[-1].split(",") + [""] * 9)[:9]
        keys = ("gpu_pct", "gpu_mem_mb", "gpu_mem_total_mb", "gpu_temp", "gpu_power_w",
                "gpu_fan_pct", "gpu_clock_mhz", "gpu_enc_pct", "gpu_dec_pct")
        out = {k: num(v) for k, v in zip(keys, f)}
        now = time.monotonic()
        if not self.extra or now - self.extra_at > 60:
            self.extra_at = now
            try:
                root = ET.fromstring(self._run("-q", "-x"))
            except ET.ParseError:
                root = None
            if root is not None and root.find("gpu") is not None:
                self.last_xml = root
                g = root.find("gpu")

                def t(path):
                    el = g.find(".//" + path)
                    return (el.text or "").strip() if el is not None else ""
                bus = t("pci_bus_id")
                self.extra = {
                    "gpu_name": t("product_name"),
                    "gpu_driver": (root.findtext("driver_version") or "").strip(),
                    "gpu_power_max_w": num(t("max_power_limit")),
                    "gpu_link_gen": t("current_link_gen"),
                    "gpu_link_gen_max": t("max_link_gen"),
                    "gpu_link_width": t("current_link_width").rstrip("x"),
                    "gpu_link_width_max": t("max_link_width").rstrip("x"),
                    "gpu_bus": bus[4:] if len(bus) > 12 else bus,
                    "gpu_mem_clock_mhz": num(t("clocks/mem_clock")),
                    "gpu_mem_clock_max_mhz": num(t("max_clocks/mem_clock")),
                    "gpu_graphics_max_mhz": num(t("max_clocks/graphics_clock")),
                }
        out.update(self.extra)
        return out

    def _hwmon(self):
        for h in glob.glob(self.dev + "/hwmon/hwmon*"):
            return h
        return ""

    def _amd(self):
        base = {"gpu_name": "AMD GPU", "gpu_driver": "amdgpu",
                "gpu_bus": os.path.basename(self.dev)}
        if self._asleep():
            return dict(base, gpu_asleep=True)
        hw = self._hwmon()
        power = num(read(hw + "/power1_average")) or num(read(hw + "/power1_input"))
        fan, fan_max = num(read(hw + "/pwm1")), num(read(hw + "/pwm1_max"))
        base.update({
            "gpu_pct": num(read(self.dev + "/gpu_busy_percent")),
            "gpu_mem_mb": int(num(read(self.dev + "/mem_info_vram_used")) // 1048576),
            "gpu_mem_total_mb": int(num(read(self.dev + "/mem_info_vram_total")) // 1048576),
            "gpu_temp": int(num(read(hw + "/temp1_input")) // 1000),
            "gpu_power_w": round(power / 1e6, 1),
            "gpu_power_max_w": round(num(read(hw + "/power1_cap")) / 1e6, 1),
            "gpu_clock_mhz": int(num(read(hw + "/freq1_input")) // 1000000),
            "gpu_mem_clock_mhz": int(num(read(hw + "/freq2_input")) // 1000000),
            "gpu_fan_pct": round(fan * 100 / fan_max) if fan_max else 0,
        })
        return base

    def _intel(self):
        # Intel exposes a clock but no load figure without root.
        out = {"gpu_name": "Intel GPU", "gpu_driver": os.path.basename(
            os.path.realpath(self.dev + "/driver")), "gpu_bus": os.path.basename(self.dev)}
        for card in glob.glob(self.dev + "/drm/card*"):
            out["gpu_clock_mhz"] = num(read(card + "/gt_act_freq_mhz")
                                       or read(card + "/gt_cur_freq_mhz"))
            out["gpu_graphics_max_mhz"] = num(read(card + "/gt_max_freq_mhz"))
        return out
