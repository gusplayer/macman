"""System numbers read in-process (sysctlbyname, host_statistics64) instead of spawning sysctl,
vm_stat and friends: `fast` used to start ~20 processes per refresh. Every function falls back to
the command-line tool if the call fails."""
import ctypes
import ctypes.util
import subprocess
import threading
import time

try:
    _LIBC = ctypes.CDLL(ctypes.util.find_library("c") or "/usr/lib/libSystem.B.dylib")
except OSError:
    _LIBC = None


def _raw(name, ctype):
    if not _LIBC:
        return None
    buf = ctype()
    size = ctypes.c_size_t(ctypes.sizeof(buf))
    if _LIBC.sysctlbyname(name.encode(), ctypes.byref(buf), ctypes.byref(size), None, ctypes.c_size_t(0)) != 0:
        return None
    return buf


def _cli(name):
    try:
        return subprocess.run(["/usr/sbin/sysctl", "-n", name], capture_output=True, text=True, timeout=10).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def sysctl_int(name):
    """Integer sysctl (32 or 64 bit)."""
    v = _raw(name, ctypes.c_int64)
    if v is not None:
        size = ctypes.c_size_t(8)
        _LIBC.sysctlbyname(name.encode(), None, ctypes.byref(size), None, ctypes.c_size_t(0))
        return v.value & 0xFFFFFFFF if size.value == 4 else v.value
    out = _cli(name)
    return int(out) if out.lstrip("-").isdigit() else None


class _XswUsage(ctypes.Structure):
    _fields_ = [("total", ctypes.c_uint64), ("avail", ctypes.c_uint64), ("used", ctypes.c_uint64),
                ("pagesize", ctypes.c_uint32), ("encrypted", ctypes.c_uint32)]


def swap_mb():
    """(used, total) in MB."""
    s = _raw("vm.swapusage", _XswUsage)
    if s is not None:
        return s.used / 1048576, s.total / 1048576
    import re
    nums = re.findall(r"([\d.]+)M", _cli("vm.swapusage"))
    return (float(nums[1]), float(nums[0])) if len(nums) >= 2 else (0.0, 0.0)


class _Timeval(ctypes.Structure):
    _fields_ = [("sec", ctypes.c_long), ("usec", ctypes.c_int32)]


def boot_time():
    t = _raw("kern.boottime", _Timeval)
    if t is not None:
        return t.sec
    import re
    m = re.search(r"sec = (\d+)", _cli("kern.boottime"))
    return int(m.group(1)) if m else 0


class _LoadAvg(ctypes.Structure):
    _fields_ = [("ldavg", ctypes.c_uint32 * 3), ("fscale", ctypes.c_long)]


def loadavg():
    la = _raw("vm.loadavg", _LoadAvg)
    if la is not None and la.fscale:
        return ["%.2f" % (x / la.fscale) for x in la.ldavg]
    return _cli("vm.loadavg").strip("{} ").split()[:3]


class _VMStats64(ctypes.Structure):
    _fields_ = [("free", ctypes.c_uint32), ("active", ctypes.c_uint32), ("inactive", ctypes.c_uint32),
                ("wire", ctypes.c_uint32)] + [(n, ctypes.c_uint64) for n in (
                    "zero_fill", "reactivations", "pageins", "pageouts", "faults", "cow_faults", "lookups",
                    "hits", "purges")] + [("purgeable", ctypes.c_uint32), ("speculative", ctypes.c_uint32)] + [
                (n, ctypes.c_uint64) for n in ("decompressions", "compressions", "swapins", "swapouts")] + [
                (n, ctypes.c_uint32) for n in ("compressor_pages", "throttled", "external", "internal")] + [
                ("uncompressed_in_compressor", ctypes.c_uint64)]


def _vm_stats():
    """host_statistics64(HOST_VM_INFO64), or None."""
    try:
        stats = _VMStats64()
        count = ctypes.c_uint32(ctypes.sizeof(stats) // 4)
        if _LIBC.host_statistics64(_host(), 4, ctypes.byref(stats), ctypes.byref(count)) == 0:
            return stats
    except (AttributeError, OSError, TypeError):
        pass
    return None


_HOST = [None]


def _host():
    if _HOST[0] is None:          # one port for the life of the process (each call would add a reference)
        _LIBC.mach_host_self.restype = ctypes.c_uint32
        _HOST[0] = _LIBC.mach_host_self()
    return _HOST[0]


def _vm_stat_cli():
    """{"page size": bytes, "<vm_stat label>": pages}"""
    import re
    try:
        out = subprocess.run(["/usr/bin/vm_stat"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return {}
    d = {k.strip().strip('"').lower(): int(v) for k, v in re.findall(r"^(.+?):\s+(\d+)\.", out, re.M)}
    page = re.search(r"page size of (\d+)", out)
    d["page size"] = int(page.group(1)) if page else 16384
    return d


def memory_mb():
    """(used, compressor) in MB. Used is what Activity Monitor calls "Memory Used": what apps hold
    (anonymous pages minus purgeable) + wired + compressed. File caches do not count: macOS gives
    them back at once."""
    st = _vm_stats()
    if st is not None:
        page = sysctl_int("hw.pagesize") or 16384
        used = max(st.internal - st.purgeable, 0) + st.wire + st.compressor_pages
        return int(used * page / 1048576), int(st.compressor_pages * page / 1048576)
    v = _vm_stat_cli()
    page, comp = v.get("page size", 16384), v.get("pages occupied by compressor", 0)
    used = max(v.get("anonymous pages", 0) - v.get("pages purgeable", 0), 0) + v.get("pages wired down", 0) + comp
    return int(used * page / 1048576), int(comp * page / 1048576)


def compressor_mb():
    """Memory occupied by the compressor (what Activity Monitor calls Compressed)."""
    return memory_mb()[1]


# ---------- CPU in use ----------

_CPU_LOCK = threading.Lock()
_CPU = {"at": 0, "ticks": None, "pct": None}


def _cpu_ticks():
    """(user, system, idle, nice) since boot: 32-bit counters that wrap around."""
    try:
        t = (ctypes.c_uint32 * 4)()
        count = ctypes.c_uint32(4)
        if _LIBC.host_statistics(_host(), 3, ctypes.byref(t), ctypes.byref(count)) == 0:   # HOST_CPU_LOAD_INFO
            return tuple(t)
    except (AttributeError, OSError, TypeError):
        pass
    return None


def busy_pct(before, after):
    """% of CPU in use between two readings (None if nothing moved)."""
    d = [(b - a) & 0xFFFFFFFF for a, b in zip(before, after)]
    total = sum(d)
    return round(100.0 * (total - d[2]) / total, 1) if total else None


def cpu_used_pct():
    """CPU in use since the previous call, over all cores (what Activity Monitor shows), or None on
    the first reading. Calls less than a second apart share the last value."""
    with _CPU_LOCK:
        now = time.time()
        if _CPU["ticks"] and now - _CPU["at"] < 1:
            return _CPU["pct"]
        ticks = _cpu_ticks()
        if ticks:
            _CPU.update(pct=busy_pct(_CPU["ticks"], ticks) if _CPU["ticks"] else None, ticks=ticks, at=now)
        return _CPU["pct"]


# ---------- levels: the one definition the app, the advice and the watchman share ----------

def number(settings, key, default):
    try:
        return float(settings.get(key) or default)
    except (TypeError, ValueError):
        return float(default)


def thresholds(settings):
    return {"disk_warn_gb": number(settings, "DISK_SWAP_MIN_GB", 25), "disk_crit_gb": number(settings, "DISK_CRIT_GB", 10)}


def swap_level(used_mb, ram_gb, disk_gb, th):
    if not ram_gb or used_mb <= ram_gb * 1024 * 0.5:
        return "ok"
    return "danger" if used_mb > ram_gb * 1024 * 0.8 and disk_gb < th["disk_warn_gb"] else "busy"


def levels(health, settings):
    """{"memory", "disk", "swap", "cpu"}: "ok" | "busy" | "danger", with the thresholds of config.sh /
    settings.sh (the same ones monitor.sh uses). Swap is compared with the RAM, not with its own
    total: macOS grows the total as needed, so used/total is almost always "full"."""
    th = thresholds(settings)
    mem, disk = health["memory"], health["disk_gb"]["free"]
    out = {"disk": "danger" if disk < th["disk_crit_gb"] else ("busy" if disk < th["disk_warn_gb"] else "ok")}
    if mem["pressure"] == "critical" or mem["available_pct"] <= number(settings, "MEM_AVAIL_CRIT_PCT", 12) or (
            mem["pressure"] != "normal" and out["disk"] == "danger"):
        out["memory"] = "danger"
    else:
        out["memory"] = "ok" if mem["pressure"] == "normal" else "busy"
    swap = (health.get("swap_mb") or {}).get("used") or 0
    out["swap"] = swap_level(swap, mem.get("ram_gb") or 0, disk, th)
    try:
        load = float(health["cpu"]["load"][0])
    except (KeyError, IndexError, TypeError, ValueError):
        load = 0
    out["cpu"] = "busy" if load > (health["cpu"].get("cores") or 1) * 1.3 else "ok"   # work is queueing
    return out


if __name__ == "__main__":
    print("%d %d" % memory_mb())      # used and compressed MB, for top.sh
