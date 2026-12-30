#!/usr/bin/env python3
"""One row of alerts.jsonl (lib.sh notify appends it): what happened plus the state of the Mac at
that moment, so thresholds can be recalibrated later with real data.

  alert_row.py <kind> <level> <title> <message> <quiet 0|1> [pid] [process start]
"""
import json
import os
import sys
import time

sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import sysinfo  # noqa: E402


def topic_of(kind):
    """Alerts about the same thing replace each other: mem-warn and mem-critical, disk-warn and disk-ok…"""
    head = kind.split("-", 1)[0]
    return head if head in ("mem", "disk", "guard") else kind


def main(a):
    kind, level, title, message, quiet = a[:5]
    row = {"ts": time.time(), "kind": kind, "topic": topic_of(kind), "level": level, "title": title, "message": message}
    if quiet == "1":
        row["quiet"] = True      # history only (quiet hours, muted, or another alert says it better)
    try:
        st = os.statvfs("/System/Volumes/Data")
        row.update(pressure=sysinfo.sysctl_int("kern.memorystatus_vm_pressure_level"),
                   avail=sysinfo.sysctl_int("kern.memorystatus_level"), swap_mb=round(sysinfo.swap_mb()[0]),
                   disk_gb=round(st.f_bavail * st.f_frsize / 1073741824, 1))
    except (OSError, TypeError):
        pass
    if len(a) > 5 and a[5].isdigit():
        row["pid"] = int(a[5])
        if len(a) > 6 and a[6]:
            row["start"] = " ".join(a[6].split())
    print(json.dumps(row, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1:])
