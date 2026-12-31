#!/usr/bin/env python3
"""How much processor an app uses on its own: the app, what it launches and what works for it.

    tools/cost.py                  Macman, for a minute
    tools/cost.py 300 Coucou       any other app, by name, for 5 minutes

It reads the counters that macOS keeps for each process at the start and at the end, children that already
ended included, so nothing is missed in between. 100 % is one core. Leave the Mac alone meanwhile, awake.
"""
import ctypes
import re
import subprocess
import sys
import time

lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")


class Base(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


class Usage(ctypes.Structure):      # rusage_info_v1
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user", "system", "pkg_wakeups", "wakeups", "pageins", "wired", "resident", "footprint", "start", "exit",
        "child_user", "child_system", "child_pkg", "child_wakeups", "child_pageins", "child_elapsed")]


base = Base()
lib.mach_timebase_info(ctypes.byref(base))


def usage(pid):
    u = Usage()
    if lib.proc_pid_rusage(pid, 1, ctypes.byref(u)) != 0:
        return None
    return (u.user + u.system + u.child_user + u.child_system) * base.numer / base.denom / 1e9, u.footprint / 1048576, u.start


def processes(name):
    """The app that is open (a name, or the path of one copy), what mentions its folder, and everything under them."""
    rows = []
    for line in subprocess.run(["/bin/ps", "-axww", "-o", "pid=,ppid=,command="], capture_output=True, text=True, errors="replace").stdout.splitlines():
        pid, parent, command = line.split(None, 2)
        rows.append((int(pid), int(parent), command))
    if name.startswith("/"):
        homes = {name.rstrip("/") + "/"}
    else:
        opened = re.compile(r"(/.*?/%s[^/]*\.app/)Contents/MacOS/[^/]+( -|$)" % re.escape(name), re.I)
        homes = {m.group(1) for _, _, c in rows for m in [opened.match(c)] if m}
    found = {p: c for p, _, c in rows if any(h in c for h in homes) and "cost.py" not in c}
    grown = True
    while grown:
        grown = False
        for p, parent, c in rows:
            if parent in found and p not in found:
                found[p] = c
                grown = True
    return found


def main():
    seconds = int(sys.argv[1]) if len(sys.argv) > 1 else 60
    name = sys.argv[2] if len(sys.argv) > 2 else "Macman"
    first = {p: (c, usage(p)) for p, c in processes(name).items()}
    if not first:
        sys.exit("%s is not running" % name)
    began = time.monotonic()          # it stops while the Mac sleeps
    time.sleep(seconds)
    took, total, memory = time.monotonic() - began, 0, 0
    for p, (command, a) in sorted(first.items()):
        b = usage(p)
        if not a or not b or a[2] != b[2]:
            continue
        share = 100 * (b[0] - a[0]) / took
        total, memory = total + share, memory + b[1]
        print("%6.2f %%  %5.0f MB  %s" % (share, b[1], re.sub(r"^.*/", "", command.split(" -")[0])[:60]))
    print("%6.2f %%  %5.0f MB  total of %s in %d s (100 %% = one core)" % (total, memory, name, took))


if __name__ == "__main__":
    main()
