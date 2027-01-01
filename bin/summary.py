#!/usr/bin/env python3
"""The state of this Mac in a small JSON made to leave it: for the panel (panel.py) and, one day, a phone app.

  summary.py     prints it

Everything else the engine returns is for this Mac only. This is the one format that other devices read, so:
- build() names every field it lets out. Nothing is copied from the engine's data as it is: no conversations,
  commands, folders, process names, emails, session ids or texts of alerts.
- projects and accounts go out under an alias ("Project 3") unless the user chose otherwise (Names).
- the words in it (states, levels, topics) are fixed and in English; whoever shows it translates them.
- a field can be added without changing VERSION; removing one, or changing what it means, needs a new VERSION.

The format is described in docs/20-fuera-del-mac.md.
"""
import contextlib
import fcntl
import hashlib
import json
import os
import re
import secrets
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402

FORMAT = "macman.summary"
VERSION = 1
FOLDER = os.path.join(agents.STATE, "panel")
ALERT_HOURS = 24
ALERT_MAX = 8
LEVELS = ("ok", "busy", "danger")
WINDOWS = {"five_hour": "5h", "seven_day": "week"}          # others are the plan's own; they stay here
TOPICS = {"mem": "memory", "disk": "disk", "cpu": "cpu", "limit": "limits", "crash": "restart", "guard": "guard", "care": "care"}


@contextlib.contextmanager
def locked(name):
    """One process at a time: the server and the terminal write the same files."""
    os.makedirs(FOLDER, mode=0o700, exist_ok=True)
    with open(os.path.join(FOLDER, name + ".lock"), "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def read_json(name, default):
    try:
        with open(os.path.join(FOLDER, name + ".json"), encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, type(default)) else default
    except (OSError, ValueError):
        return default


def write_json(name, data):
    """Whole or not at all, and only this user can read it."""
    path = os.path.join(FOLDER, name + ".json")
    fd = os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
    os.replace(path + ".new", path)


class Names:
    """What projects and accounts are called outside this Mac. An automatic alias is a number, given the first
    time a name is seen and kept; one the user wrote is a text. `real` lets the true names out."""

    def __init__(self, data):
        self.data = data
        self.changed = False
        for key in ("project", "account"):
            if not isinstance(data.get(key), dict):
                data[key] = {}
        if not data.get("salt"):
            data["salt"] = secrets.token_hex(16)
            self.changed = True

    def of(self, kind, name):
        name = str(name or "?")
        known = self.data[kind]
        if name not in known:
            known[name] = max([v for v in known.values() if isinstance(v, int)] or [0]) + 1
            self.changed = True
        alias = known[name]
        if isinstance(alias, str):
            return alias
        if self.data.get("real"):
            return name
        return (T("Proyecto %d") if kind == "project" else T("Cuenta %d")) % alias

    def opaque(self, text):
        """The same thing gets the same id every time, and the id says nothing about it."""
        return hashlib.sha256((self.data["salt"] + "|" + str(text)).encode()).hexdigest()[:12]


def battery(text):
    """pmset's line ("87%; discharging; 4:10 remaining present: true"), or None on a Mac without one."""
    m = re.match(r"\s*(\d+)%;\s*([a-zA-Z ]+)", text or "")
    return {"pct": int(m.group(1)), "plugged": m.group(2).strip().lower() != "discharging"} if m else None


def state(s):
    """What a session is doing: "asking" is on hold until somebody answers; "waiting" finished its turn."""
    status = s["status"]
    if s.get("needs_input"):
        return "asking"
    if status.startswith("inactiva"):
        return "asleep"
    return {"trabajando": "working", "esperando": "waiting", "en pausa": "paused", "control remoto": "remote"}.get(status, "unknown")


def alerts_from(lines, now):
    """The last ones, newest first: what about, how serious and when. Their texts name apps and projects."""
    out = []
    for line in lines:
        try:
            a = json.loads(line)
            at, kind, level = float(a["ts"]), str(a["kind"]), a["level"]
        except (ValueError, KeyError, TypeError):
            continue
        if a.get("quiet") or level not in ("info", "warn", "critical") or not now - ALERT_HOURS * 3600 <= at <= now:
            continue
        out.append({"at": int(at), "topic": TOPICS.get(kind.split("-", 1)[0], "other"), "level": level})
    return sorted(out, key=lambda a: -a["at"])[:ALERT_MAX]


def limit_level(w, warn):
    """"busy" from the percentage the user is warned at, or if at this pace it runs out before it resets."""
    used = w.get("used_pct") or 0
    return "danger" if used >= 100 else "busy" if used >= warn or w.get("eta") else "ok"


def build(health, live, alerts, names, now, warn=90):
    mem, disk, swap, cpu = health["memory"], health["disk_gb"], health["swap_mb"], health["cpu"]
    level = {k: v if v in LEVELS else "ok" for k, v in health["levels"].items()}
    limits = []
    for account, a in sorted(((live.get("limits") or {}).get("accounts") or {}).items()):
        if a.get("same_as") or not a.get("loggedIn"):       # the same login in two folders is one limit
            continue
        windows = [{"id": WINDOWS[k], "level": limit_level(w, warn), "used_pct": round(w.get("used_pct") or 0),
                    "resets_at": int(w["resets_at"]) if w.get("resets_at") else None,
                    "full_at": int(w["eta"]) if w.get("eta") else None}
                   for k, w in (a.get("windows") or {}).items() if k in WINDOWS]
        if windows:
            limits.append({"account": names.of("account", account), "read_at": int(a["at"]) if a.get("at") else None, "windows": windows})
    sessions = [{"id": names.opaque(s["session"]), "project": names.of("project", s["project"]), "account": names.of("account", s["account"]),
                 "tool": "codex" if s.get("provider") == "codex" else "claude", "state": state(s), "idle_s": int(s["idle_s"]),
                 "memory_mb": round(s["mem_mb"] + s["children_mem_mb"]), "usd": round(s["usd"], 2)} for s in live["sessions"]]
    order = ("asking", "waiting", "working", "remote", "paused", "asleep", "unknown")
    sessions.sort(key=lambda s: (order.index(s["state"]), s["idle_s"]))
    spend = lambda w: round(sum(float(((live.get(t) or {}).get(w) or {}).get("usd") or 0) for t in ("claude", "codex")), 2)
    return {
        "format": FORMAT, "version": VERSION, "generated_at": int(now), "mac": {"id": names.opaque("mac")},
        "health": {
            "level": max(level.values(), key=LEVELS.index),
            "memory": {"level": level["memory"], "used_mb": mem["used_mb"], "total_mb": mem["ram_gb"] * 1024},
            "swap": {"level": level["swap"], "used_mb": round(swap["used"])},
            "disk": {"level": level["disk"], "free_gb": disk["free"], "total_gb": disk["total"]},
            "cpu": {"level": level["cpu"], "load": float(cpu["load"][0]) if cpu.get("load") else None, "cores": cpu["cores"]},
            "battery": battery(health.get("battery")), "uptime_h": health["uptime_hours"],
        },
        "sessions": sessions, "limits": limits,
        "spend": {"usd_24h": spend("24h"), "usd_7d": spend("7d")},       # what it would cost with the API
        "alerts": alerts_from(alerts, now),
    }


def setting(key, default):
    value = agents.settings().get(key, "")
    return int(value) if value.isdigit() else default


def current():
    import mcp_server as mcp
    health, live = mcp.t_mac_health({}), agents.live_data()
    with locked("names"):
        names = Names(read_json("names", {}))
        out = build(health, live, agents.tail_lines(os.path.join(agents.STATE, "alerts.jsonl")), names, time.time(),
                    setting("LIMIT_WARN_PCT", 90))
        if names.changed:
            write_json("names", names.data)
    return out


if __name__ == "__main__":
    json.dump(current(), sys.stdout, ensure_ascii=False, indent=1 if sys.stdout.isatty() else None)
    print()
