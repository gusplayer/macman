#!/usr/bin/env python3
"""Memory and CPU per app, cheaply (one implementation for the app, the CLI and the watchman).

  procmem.py groups              "<mem MB>\\t<cpu %>\\t<count>\\t<group>\\t<.app path or empty>", biggest first
  procmem.py sample <n>          "<compressor MB>,<load 1 min>,<claude sessions>,<top n groups>" (metrics CSV)

Processes are grouped by the file they run (proc_pidpath), not by the title they give themselves:
a test runner that renames itself "user_spec.rb" is still Ruby. Memory is the physical footprint
(proc_pid_rusage, what Activity Monitor shows). It is only readable for this user's processes; the
rest use ps's resident size, or what `top` saw recently when the app's helper left it in a cache
file (top costs ~0.7 s of CPU, so the watchman never runs it: see refresh_foreign).
"""
import ctypes
import json
import os
import re
import subprocess
import sys
import threading
import time

os.environ["LC_ALL"] = "C"
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature

STATE = os.path.join(os.path.expanduser("~"), "Library", "Application Support", "mac-care")
FOREIGN_FILE = os.path.join(STATE, "foreign-mem.json")   # {"at": ts, "mb": {"pid|name": MB}}
FOREIGN_MAX_AGE = 300
PS_EVERY = 60            # other users' processes (and their sizes) are listed again this often
APP_RE = re.compile(r"/([^/]+)\.app/")

try:
    _LIB = ctypes.CDLL("/usr/lib/libproc.dylib")
except OSError:
    _LIB = None


class RUsage(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user", "system", "idle_w", "intr_w", "pageins", "wired", "resident", "footprint", "start", "exit",
        "cu", "cs", "ciw", "cintw", "cpageins", "celapsed", "rd", "wr")]


class _Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


def _tick_ns():
    try:
        tb = _Timebase()
        ctypes.CDLL(None).mach_timebase_info(ctypes.byref(tb))
        return tb.numer / tb.denom
    except (OSError, AttributeError, ZeroDivisionError):
        return 1.0


TICK_NS = _tick_ns()


def usage(pid):
    """(footprint MB, cpu seconds, start mark) or None when the process is not ours or is gone."""
    if not _LIB:
        return None
    r = RUsage()
    if _LIB.proc_pid_rusage(pid, 2, ctypes.byref(r)) != 0:
        return None
    return r.footprint / 1048576, (r.user + r.system) * TICK_NS / 1e9, r.start


def pid_path(pid):
    """The executable a process really runs ("" if unknown)."""
    if not _LIB:
        return ""
    buf = ctypes.create_string_buffer(4096)
    n = _LIB.proc_pidpath(pid, buf, 4096)
    return buf.value.decode("utf-8", "replace") if n > 0 else ""


def all_pids():
    if not _LIB:
        return []
    n = _LIB.proc_listallpids(None, 0)
    if n <= 0:
        return []
    arr = (ctypes.c_int * (n + 256))()
    n = _LIB.proc_listallpids(arr, ctypes.sizeof(arr))
    return [p for p in arr[:max(n, 0)] if p > 0]


def group(path):
    """(group name, .app bundle path or "") for an executable path or, failing that, a title."""
    m = APP_RE.search(path)
    bundle = path[:m.end() - 1] if m else ""
    base = path.rsplit("/", 1)[-1]
    if "Virtualization.VirtualMachine" in path:
        return "VM (Docker / Claude Desktop)", bundle
    if base == "claude" or "claude/versions/" in path:
        return "Claude Code (sesiones)", bundle
    if m:
        return m.group(1), bundle
    if "tailwindcss" in path:
        return "Tailwind watcher", ""
    if re.match(r"(ruby|puma|sidekiq|rails|spring)", base):
        return "Ruby / Rails", ""
    if base in ("node", "bun", "deno"):
        return "Node / Bun", ""
    if base.startswith("postgres"):
        return "Postgres", ""
    if re.match(r"python[\d.]*$", base, re.I):
        return "Python", ""
    return base, ""


def _ps():
    """pid -> (resident MB, %cpu, title) for every process."""
    out = {}
    try:
        text = subprocess.run(["/bin/ps", "-Ao", "pid=,rss=,pcpu=,comm="], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return out
    for line in text.splitlines():
        p = line.split(None, 3)
        if len(p) == 4:
            out[int(p[0])] = (int(p[1]) / 1024, float(p[2]), p[3].strip())
    return out


def _foreign():
    try:
        with open(FOREIGN_FILE) as f:
            d = json.load(f)
        return d["mb"] if time.time() - d["at"] < FOREIGN_MAX_AGE else {}
    except (OSError, ValueError, KeyError, TypeError):
        return {}


def refresh_foreign():
    """Real memory of the processes proc_pid_rusage cannot read (WindowServer…), from `top`. Only
    the app's helper calls this, now and then, while its window is in front."""
    units = {"K": 1 / 1024, "M": 1, "G": 1024, "B": 1 / 1048576}
    try:
        text = subprocess.run(["/usr/bin/top", "-l", "1", "-stats", "pid,mem"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        return
    mb = {}
    for line in text.splitlines():
        m = re.match(r"\s*(\d+)\*?\s+(\d+)([KMGB])", line)
        if m and usage(int(m.group(1))) is None:
            mb["%s|%s" % (m.group(1), pid_path(int(m.group(1))))] = round(int(m.group(2)) * units[m.group(3)], 1)
    try:
        os.makedirs(STATE, exist_ok=True)
        tmp = "%s.%d.tmp" % (FOREIGN_FILE, os.getpid())
        with open(tmp, "w") as f:
            json.dump({"at": time.time(), "mb": mb}, f)
        os.replace(tmp, FOREIGN_FILE)
    except OSError:
        pass


class Sampler:
    """Keeps the previous reading, so in a long-lived process CPU is the real use between two calls
    and `ps` runs once a minute. In a one-off process the first (only) reading uses ps's %cpu."""

    def __init__(self):
        self.lock = threading.Lock()
        self.ps, self.ps_at = {}, 0
        self.paths = {}          # (pid, start mark) -> path
        self.cpu, self.cpu_at = None, 0
        self.last = None

    def rows(self):
        """[(mem MB, cpu %, path)] for every process."""
        now = time.time()
        if now - self.ps_at > PS_EVERY:
            self.ps, self.ps_at = _ps(), now
            self.paths = {k: v for k, v in self.paths.items() if k[1]}   # drop the ones known only by pid
        foreign = _foreign()
        pids = all_pids() or list(self.ps)
        wall = max(now - self.cpu_at, 0.001)
        cpu, paths, out = {}, {}, []
        for pid in pids:
            u = usage(pid)
            rss, pcpu, title = self.ps.get(pid, (0, 0, ""))
            key = (pid, u[2] if u else 0)
            path = self.paths.get(key)
            if path is None:
                path = pid_path(pid) or title
            if not path:
                continue
            paths[key] = path
            if u:
                mem, seconds = u[0], u[1]
                cpu[key] = seconds
                if self.cpu is not None:     # started since the last reading: all its time counts
                    pcpu = max(0.0, seconds - self.cpu.get(key, 0)) / wall * 100
            else:
                mem = foreign.get("%d|%s" % (pid, path), rss)
            out.append((mem, pcpu, path))
        self.cpu, self.cpu_at, self.paths = cpu, now, paths
        return out

    def groups(self):
        """[{app, memory_mb, cpu_pct, processes, bundle}], biggest first."""
        with self.lock:
            if self.last and time.time() - self.cpu_at < 1:   # two requests at once: too short to measure CPU
                return self.last
            table = {}
            for mem, cpu, path in self.rows():
                name, bundle = group(path)
                g = table.setdefault(name, [0.0, 0.0, 0, ""])
                g[0] += mem
                g[1] += cpu
                g[2] += 1
                g[3] = g[3] or bundle
            self.last = [{"app": n, "memory_mb": int(g[0]), "cpu_pct": int(round(g[1])), "processes": g[2],
                          "bundle": g[3] or None} for n, g in sorted(table.items(), key=lambda x: -x[1][0])]
            return self.last


SAMPLER = Sampler()


def main(argv):
    cmd = argv[0] if argv else "groups"
    rows = SAMPLER.groups()
    if cmd == "sample":
        sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
        import sysinfo
        n = int(argv[1]) if len(argv) > 1 else 4
        claude = sum(1 for r in SAMPLER.ps.values() if r[2] == "claude")   # by title, as the CSV always counted them
        top = "; ".join("%s %.1f GB (%d)" % (r["app"].replace(",", " "), r["memory_mb"] / 1024, r["processes"]) for r in rows[:n])
        print("%d,%s,%d,%s" % (sysinfo.compressor_mb(), (sysinfo.loadavg() or ["0"])[0], claude, top))
        return
    for r in rows:
        print("%d\t%d\t%d\t%s\t%s" % (r["memory_mb"], r["cpu_pct"], r["processes"], r["app"], r["bundle"] or ""))


if __name__ == "__main__":
    main(sys.argv[1:])
