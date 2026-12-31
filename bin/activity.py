#!/usr/bin/env python3
"""Time at the Mac: how long there was somebody at the keyboard, mouse or trackpad.

  activity.py [--days N] [--json]   today and the last days
  activity.py import                adds the days macOS still remembers (the watchman runs it once)

The watchman (monitor.sh) writes when the last key or click was, never which one nor in what app. A
stretch ends when nothing is touched for ACTIVE_GAP_SECS; what an agent does alone does not count.
Files in <state>/activity, all with "start end" lines (epoch seconds): `spans`, `now` (the stretch
going on) and `imported`.
"""
import bisect
import datetime
import json
import os
import re
import subprocess
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402

FOLDER = os.path.join(agents.STATE, "activity")
IMPORT_DAYS = 30


def read(name):
    try:
        with open(os.path.join(FOLDER, name)) as f:
            rows = [l.split() for l in f]
    except (OSError, ValueError):
        return []
    return [(int(r[0]), int(r[1])) for r in rows if len(r) == 2 and r[0].isdigit() and r[1].isdigit() and int(r[0]) <= int(r[1])]


def merge(spans, gap):
    """The union of the stretches; two with less than `gap` seconds between them are the same one."""
    out = []
    for a, b in sorted(spans):
        if out and a - out[-1][1] <= gap:
            out[-1][1] = max(out[-1][1], b)
        else:
            out.append([a, b])
    return out


def gap_secs(cfg):
    v = cfg.get("ACTIVE_GAP_SECS", "")
    return int(v) if v.isdigit() and int(v) else 300


def midnight(day):
    return int(time.mktime(day.timetuple()))


def by_day(spans, days, today):
    """The last `days` days, oldest first. A stretch that crosses midnight counts in both. `spans` come merged."""
    out, starts, ends = [], [s[0] for s in spans], [s[1] for s in spans]
    for i in range(days - 1, -1, -1):
        day = today - datetime.timedelta(days=i)
        lo, hi = midnight(day), midnight(day + datetime.timedelta(days=1))
        own = [[max(a, lo), min(b, hi)] for a, b in spans[bisect.bisect_right(ends, lo):bisect.bisect_left(starts, hi)]]
        out.append({"day": day.isoformat(), "secs": sum(b - a for a, b in own), "spans": own,
                    "first": own[0][0] if own else None, "last": own[-1][1] if own else None})
    return out


def data(days=7, today=None):
    cfg = agents.settings()
    now = read("now")
    if not now and os.path.exists(os.path.join(FOLDER, "now")):
        time.sleep(0.05)          # the watchman was writing it
        now = read("now")
    gap = gap_secs(cfg)
    spans = merge(read("imported") + read("spans") + now, gap)
    rows = by_day(spans, max(1, min(int(days), 366)), today or datetime.date.today())
    used = [r["secs"] for r in rows if r["secs"] >= 600]        # opening the lid for a minute is not a day of use
    return {"on": cfg.get("ACTIVITY", "1") == "1", "gap_secs": gap, "today": rows[-1], "days": rows,
            "total_secs": sum(r["secs"] for r in rows), "average_secs": sum(used) // len(used) if used else 0,
            "since": spans[0][0] if spans else None}


# ---------- what macOS remembers ----------
# powerd logs when the user stops being active (300 s without input, with the age of the last one) and
# when they are back. It is kept for a week or two, and the oldest days lose pieces: those are left out.

LINE = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\S* +\S+ +powerd\[(\d+):")
CHANGE = re.compile(r"Activity changes from 0x([0-9a-f]+) to 0x([0-9a-f]+)")
AGE = re.compile(r"now:0x([0-9a-f]+) +hid_ts:0x([0-9a-f]+)")


def stamp(text):
    return int(time.mktime(time.strptime(text, "%Y-%m-%d %H:%M:%S")))


def log_show(start, end, predicate, timeout=600):
    fmt = lambda t: time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t))
    try:
        r = subprocess.run(["/usr/bin/log", "show", "--start", fmt(start), "--end", fmt(end), "--style", "compact",
                            "--predicate", predicate], capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return r.stdout.decode("utf-8", "replace").splitlines()
    except (OSError, subprocess.TimeoutExpired):
        return []


def last_sample(before):
    """The watchman's last sample (one a minute) before that moment."""
    last = None
    for t in (before - 86400, before):
        try:
            with open(os.path.join(agents.STATE, "metrics", time.strftime("%Y-%m-%d", time.localtime(t)) + ".csv")) as f:
                for line in f:
                    if re.match(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,", line) and stamp(line[:19]) < before:
                        last = stamp(line[:19])
        except (OSError, ValueError):
            pass
    return last


def last_sign(pid, before):
    """When the Mac was last seen alive before a restart: a freeze takes the end of the system log with it."""
    signs = [last_sample(before)]
    for line in reversed(log_show(before - 1200, before, 'process == "powerd"', 60)):
        m = LINE.match(line)
        if m and m.group(2) == pid:
            signs.append(stamp(m.group(1)))
            break
    return max([s for s in signs if s], default=None)


def parse(lines, now, sign=last_sign):
    events = []
    for line in lines:
        m = LINE.match(line)
        if not m:
            continue
        c, a = CHANGE.search(line), AGE.search(line)
        if c:
            events.append([stamp(m.group(1)), m.group(2), int(c.group(1), 16), int(c.group(2), 16), None])
        elif a and events and events[-1][4] is None:       # the line after each change
            events[-1][4] = int(a.group(1), 16) - int(a.group(2), 16)
    day = lambda t: time.strftime("%Y-%m-%d", time.localtime(t))
    out, start, pid, seen, level = [], None, None, 0, None
    broken = {day(events[0][0])} if events and events[0][2] != 0xffff else set()      # it began before the log
    for t, p, old, new, age in events:
        if pid is not None and (p != pid or old == 0xffff):       # the Mac started again
            if start is not None:
                out.append((start, max(sign(pid, t) or seen, seen)))
            start = None
        elif level is not None and old != level:                  # changes are missing in between
            broken |= {day(seen), day(t)}
            start = None
        pid, seen, level = p, t, new
        if new & 1:
            start = t if start is None else start
        elif start is not None:
            out.append((start, t - (age or 0)))
            start = None
    if start is not None:
        out.append((start, now))
    # b <= a: a start with nobody there
    return [(a, b) for a, b in out if b > a and not {day(a), day(b)} & broken]


def last_touch(now):
    try:
        out = subprocess.run(["/usr/sbin/ioreg", "-r", "-c", "IOHIDSystem", "-d", "1", "-k", "HIDIdleTime"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return now
    m = re.search(r'"HIDIdleTime" = (\d+)', out)
    return now - int(m.group(1)) // 1000000000 if m else now


def import_log():
    now = int(time.time())
    found = parse(log_show(now - IMPORT_DAYS * 86400, now, 'process == "powerd" AND category == "systemLoad" AND '
                           '(eventMessage BEGINSWITH "Activity changes" OR eventMessage BEGINSWITH "hidActive")'), last_touch(now))
    rows = merge(read("imported") + found, gap_secs(agents.settings()))
    os.makedirs(FOLDER, exist_ok=True)
    tmp = os.path.join(FOLDER, "imported.%d" % os.getpid())
    with open(tmp, "w") as f:
        f.writelines("%d %d\n" % tuple(r) for r in rows)
    os.replace(tmp, os.path.join(FOLDER, "imported"))
    agents.log("activity: %d stretches imported from the system log" % len(found))
    return len(found)


# ---------- terminal ----------

def hours(secs):
    m = int(secs) // 60
    return "%d h %02d min" % (m // 60, m % 60) if m >= 60 else "%d min" % m


def show(d):
    clock = lambda t: time.strftime("%H:%M", time.localtime(t))
    names = [T("lun"), T("mar"), T("mié"), T("jue"), T("vie"), T("sáb"), T("dom")]
    t = d["today"]
    print("\033[1m%s\033[0m %s" % (T("Hoy frente al Mac:"), hours(t["secs"])))
    if not d["on"]:
        print(T("El registro está apagado (Ajustes → General)."))
    for a, b in t["spans"]:
        if b - a >= 60:
            print("  %s – %s  %s" % (clock(a), clock(b), hours(b - a)))
    if len(d["days"]) > 1:
        print("\n\033[1m%s\033[0m" % (T("Últimos %d días") % len(d["days"])))
        most = max(r["secs"] for r in d["days"]) or 1
        for r in d["days"]:
            day = datetime.date.fromisoformat(r["day"])
            print("  %s %02d  %-12s %s" % (names[day.weekday()], day.day, hours(r["secs"]) if r["secs"] else "–", "█" * round(r["secs"] / most * 30)))
        print("  " + T("Total %s · promedio %s por día con uso") % (hours(d["total_secs"]), hours(d["average_secs"])))
    print("\n" + T("Cuenta teclado, ratón y trackpad; una pausa de más de %d min no cuenta.") % (d["gap_secs"] // 60))


def main(argv):
    if argv[:1] == ["import"]:
        print(T("%d tramos importados del registro de macOS") % import_log())
        return 0
    days = 7
    if "--days" in argv:
        v = argv[argv.index("--days") + 1:][:1]
        if not v or not v[0].isdigit() or not int(v[0]):
            print(T("--days necesita un número de días"), file=sys.stderr)
            return 2
        days = int(v[0])
    d = data(days)
    if "--json" in argv:
        print(json.dumps(d, ensure_ascii=False))
    else:
        show(d)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
