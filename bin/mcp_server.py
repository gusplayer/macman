#!/usr/bin/env python3
"""mac-care MCP server (stdio, JSON-RPC 2.0, Python stdlib only).

Lets any MCP client (Claude Code, Claude Desktop, Codex, Cursor…) ask the Mac's watchman about
its health, apps, AI agent sessions and spend, and run the few safe actions mac-care has.
Read-only tools have no side effects. The two action tools are two-step: without
`confirm: true` / with `dry_run: true` they only describe what would happen.

Run: python3 -I bin/mcp_server.py   (registered with `mac-care mcp-install`)
"""
import json
import os
import re
import signal
import subprocess
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(BIN)
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402  (same folder; -I keeps the script dir off sys.path)
import procmem  # noqa: E402
import sysinfo  # noqa: E402
import explore  # noqa: E402
import security  # noqa: E402

HOME = os.path.expanduser("~")
STATE = os.path.join(HOME, "Library", "Application Support", "mac-care")
LOG = os.path.join(HOME, "Library", "Logs", "mac-care.log")
VERSION = "1.3.1"
PROTOCOLS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")

INSTRUCTIONS = """mac-care is the watchman of this Mac (macOS, a developer machine that runs many AI coding
agents). Use it to answer questions about why the Mac is slow, memory/swap/disk, which apps or
AI sessions use resources, AI spend and usage per account/project/model, crashes and reboots,
and what to optimize. Start with mac_health and list_agents for "what is happening now";
metrics_history and recent_alerts for "what happened"; recommendations for "what should I do".
Actions (stop_process, pause_process, resume_process, clean_regenerable) change the machine: describe them first and only
confirm after the user explicitly agrees. Never stop a live Claude Code session's own process.
Answer the user in their language (usually Spanish)."""


def sh(cmd, timeout=120):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    return ANSI.sub("", r.stdout + (r.stderr if r.returncode else ""))


def lib(func):
    """Run a function from bin/lib.sh and return its output."""
    return sh(["/bin/bash", "-c", 'source "%s/lib.sh"; %s' % (BIN, func)])


# ---------- read-only tools ----------

_BATTERY = [0, None]


def battery():
    """pmset is the one external call left; the battery line changes slowly, so it is cached 60 s."""
    if time.time() - _BATTERY[0] > 60:
        batt = sh(["/usr/bin/pmset", "-g", "batt"]).splitlines()
        _BATTERY[:] = [time.time(), batt[1].split("\t", 1)[-1].strip() if len(batt) > 1 else None]
    return _BATTERY[1]


def t_mac_health(_):
    # everything in-process (sysinfo): this runs every 5 s while the app is in front
    level = sysinfo.sysctl_int("kern.memorystatus_vm_pressure_level") or 1
    sw_used, sw_total = sysinfo.swap_mb()
    st = os.statvfs("/System/Volumes/Data")
    boot = sysinfo.boot_time()
    ram = sysinfo.sysctl_int("hw.memsize") or 0
    used, compressed = sysinfo.memory_mb()
    health = {
        "memory": {
            "pressure": {1: "normal", 2: "warning", 4: "critical"}.get(level, str(level)),
            "available_pct": sysinfo.sysctl_int("kern.memorystatus_level") or 0,
            "ram_gb": ram // 1073741824,
            "compressor_mb": compressed,
            "used_mb": used,
            "available_mb": max(ram // 1048576 - used, 0),
        },
        "swap_mb": {"total": round(sw_total, 2), "used": round(sw_used, 2)},
        "disk_gb": {"free": round(st.f_bavail * st.f_frsize / 1073741824, 1), "total": round(st.f_blocks * st.f_frsize / 1073741824, 1)},
        "cpu": {"load": sysinfo.loadavg(), "cores": sysinfo.sysctl_int("hw.ncpu") or 0,
                "used_pct": sysinfo.cpu_used_pct()},
        "uptime_hours": round((time.time() - boot) / 3600, 1),
        "battery": battery(),
        "note": "Memory in use is used_mb of ram_gb (as in Activity Monitor); available_pct is the kernel's own index and "
                "counts pages apps are using, so do not call it free memory. Little free disk stops swap from growing, "
                "which can end in a frozen Mac and a watchdog reboot.",
    }
    cfg = agents.settings()
    health["levels"] = sysinfo.levels(health, cfg)
    health["thresholds"] = sysinfo.thresholds(cfg)
    return health


def t_top_apps(args):
    return procmem.SAMPLER.groups()[: int(args.get("limit", 15))]


def t_list_agents(_):
    return agents.live_data()


def t_ai_usage(args):
    return agents.usage_data(int(args.get("days", 7)))


def t_metrics_history(args):
    hours = float(args.get("hours", 6))
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - hours * 3600))
    out = []
    folder = os.path.join(STATE, "metrics")
    for f in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        with open(os.path.join(folder, f)) as fh:
            header = fh.readline().strip().split(",")
            for line in fh:
                vals = line.rstrip("\n").split(",", len(header) - 1)
                if vals[0] >= since:
                    out.append(dict(zip(header, vals)))
    step = max(1, len(out) // int(args.get("max_points", 120)))
    return {"columns": "pressure 1=normal 2=warning 4=critical; avail_pct = memory available",
            "samples": out[::step]}


def t_plan_limits(args):
    return agents.limits_data(refresh=bool(args.get("refresh")))


def t_explore_docker(_):
    return explore.docker_data()


def t_explore_databases(_):
    return explore.dbs_data()


def t_explore_projects(_):
    return explore.projects_data()


def t_explore_ports(_):
    return explore.ports_data()


def t_explore_worktrees(_):
    return explore.worktrees_data()


def t_smart_care_report(_):
    import care
    return care.latest() or {"message": "No Smart Care report yet; it runs weekly, or `mac-care care` now."}


def t_mac_specs(_):
    import machine
    return machine.machine_data()


def t_active_time(args):
    import activity
    d = activity.data(int(args.get("days", 7)))
    clock = lambda t: t and time.strftime("%H:%M", time.localtime(t))
    return {"recording": d["on"], "today_hours": round(d["today"]["secs"] / 3600, 2),
            "today_stretches": [[clock(a), clock(b)] for a, b in d["today"]["spans"]],
            "days": [{"day": r["day"], "hours": round(r["secs"] / 3600, 2), "first": clock(r["first"]), "last": clock(r["last"])} for r in d["days"]],
            "average_hours": round(d["average_secs"] / 3600, 2),
            "note": "Presence at the keyboard, mouse or trackpad, whatever the app; more than %d min without touching them is a pause. "
                    "Reading or a call without touching anything is not counted. Days without data are 0." % (d["gap_secs"] // 60)}


def t_disk_space(args):
    import space
    return space.space_data(refresh=bool(args.get("refresh")))


def t_security_audit(_):
    return security.audit()


def t_recommendations(_):
    import advice
    return advice.items()


def t_disk_report(_):
    return sh([os.path.join(BIN, "scan.sh"), "disk"], timeout=600)


def t_recent_alerts(args):
    try:
        with open(LOG) as f:
            lines = f.readlines()
    except OSError:
        return "no log yet"
    return "".join(lines[-int(args.get("lines", 40)):])


def t_crash_history(_):
    diag = "/Library/Logs/DiagnosticReports"
    resets = []
    for f in sorted(os.listdir(diag)) if os.path.isdir(diag) else []:
        if f.startswith("ResetCounter-") or f.startswith("panic-"):
            try:
                body = open(os.path.join(diag, f), errors="replace").read()
            except OSError:
                body = ""
            faults = re.search(r"Boot faults: (.*)", body)
            resets.append({"file": f, "boot_faults": faults.group(1) if faults else None})
    panic = None
    try:
        raw = open(os.path.join(diag, ".contents.panic"), errors="replace").read()
        m = re.search(r'"panic_string":"(.*?)(?<!\\)"', raw)
        if m:
            text = m.group(1).replace("\\n", "\n")
            keep = [l for l in text.splitlines() if re.search(r"panic\(|Compressor Info|watchdog|swap", l)]
            panic = "\n".join(keep[:6])
    except OSError:
        pass
    return {"reboots": sh(["/usr/bin/last", "reboot"]).splitlines()[:12], "reset_reports": resets,
            "last_panic": panic}


def t_process_info(args):
    pid = int(args["pid"])
    ps = sh(["/bin/ps", "-o", "pid=,ppid=,pcpu=,rss=,etime=,user=,comm=", "-p", str(pid)]).split(None, 6)
    if len(ps) < 7:
        return {"error": "no process %d" % pid}
    env = sh(["/bin/ps", "-E", "-ww", "-o", "command=", "-p", str(pid)])
    session = agents.SESSION_RE.search(env)
    cfg = agents.CONFIG_RE.search(env)
    cmd = sh(["/bin/ps", "-ww", "-o", "command=", "-p", str(pid)]).strip()
    kids = sh(["/usr/bin/pgrep", "-P", str(pid)]).split()
    return {"pid": pid, "ppid": int(ps[1]), "cpu_pct": float(ps[2]), "rss_mb": int(ps[3]) // 1024,
            "elapsed": ps[4], "user": ps[5], "executable": ps[6].strip(), "command": cmd[:400],
            "cwd": agents.cwds([pid]).get(pid), "orphaned": ps[1] == "1",
            "launched_by_claude_session": session.group(1) if session else None,
            "claude_account": agents.account_of(cfg.group(1)) if cfg else None,
            "children": [int(k) for k in kids]}


# ---------- action tools ----------

PROTECTED = ("/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/")


# Two-step actions: the preview hands out a one-time token bound to exactly what was previewed (the
# process and its start time, or the cleanup categories). The real call needs that token, so a model
# can't skip the preview, and a reused pid can't receive a stop meant for another process.
_TOKENS = {}
TOKEN_TTL = 600


def _issue(key):
    import secrets
    now = time.time()
    for t in [t for t, (_, exp) in _TOKENS.items() if exp < now]:
        del _TOKENS[t]
    tok = secrets.token_hex(8)
    _TOKENS[tok] = (key, now + TOKEN_TTL)
    return tok


def _redeem(tok, key):
    entry = _TOKENS.pop(str(tok or ""), None)
    return bool(entry) and entry[0] == key and entry[1] >= time.time()


_proc_start = agents.proc_start


def stop_from_app(pid, start=None):
    """The app's "Detener": it asked the user first. `start` is the start time of the process the
    user saw (sessions, orphans, advice and alerts carry it): if the pid is gone, or now belongs to
    another program, nothing is stopped. Always {"ok", "error", "still_running", "name"}."""
    now = _proc_start(pid)
    info = t_process_info({"pid": pid}) if now else {}
    name = os.path.basename(info["executable"]) if info.get("executable") else None
    if not name or (start and " ".join(start.split()) != now):
        return {"ok": False, "error": T("Ese programa ya terminó"), "still_running": False, "name": name}
    res = t_stop_process({"pid": pid, "reason": "desktop app"}, trusted=True)
    if res.get("refused") or res.get("error"):
        why = {"system": T("Es un proceso de macOS: Macman no lo detiene"),
               "user": T("Es de otro usuario del Mac: Macman no lo detiene"),
               "session": T("Es una sesión de Claude Code abierta: ciérrala desde Sesiones de IA o con /exit"),
               }.get(res.get("code"), T("Ese programa ya terminó"))
        return {"ok": False, "error": why, "still_running": bool(res.get("refused")), "name": name}
    return {"ok": bool(res["sent_sigterm"]), "error": None if res["sent_sigterm"] else T("Ese programa ya terminó"),
            "still_running": bool(res["still_running_after_2s"]), "name": name}


def t_stop_process(args, trusted=False):
    """trusted=True only from the desktop app, after its own confirmation dialog (never from MCP)."""
    pid = int(args["pid"])
    info = t_process_info({"pid": pid})
    if "error" in info:
        return info
    if info["user"] != os.environ.get("USER", os.path.basename(HOME)):
        return {"refused": "process belongs to %s, not to this user" % info["user"], "code": "user"}
    if info["executable"].startswith(PROTECTED) or pid < 200:
        return {"refused": "macOS system process", "code": "system"}
    if os.path.basename(info["executable"]) == "claude":
        return {"refused": "this is a live Claude Code session; ask the user to close it with /exit", "code": "session"}
    key = ("stop", pid, _proc_start(pid), bool(args.get("include_children")))
    if not trusted and not args.get("confirm"):
        return {"would_stop": info, "how": "SIGTERM (graceful) to the process%s" % (
                    " and its %d children" % len(info["children"]) if args.get("include_children") and info["children"] else ""),
                "confirm_token": _issue(key),
                "next": "show this to the user; only after they agree, call again with confirm: true and this confirm_token"}
    if not trusted and not _redeem(args.get("confirm_token"), key):
        return {"refused": "missing, used or expired confirm_token: call without confirm first and ask the user"}
    targets = [pid] + (info["children"] if args.get("include_children") else [])
    done = []
    for t in targets:
        try:
            os.kill(t, signal.SIGTERM)
            done.append(t)
        except ProcessLookupError:
            pass
    time.sleep(2)
    alive = [t for t in done if subprocess.run(["/bin/kill", "-0", str(t)], capture_output=True).returncode == 0]
    agents.log("MCP stop_process %s reason=%s" % (" ".join(map(str, done)), str(args.get("reason", ""))[:200]))
    return {"sent_sigterm": done, "still_running_after_2s": alive,
            "note": "still-running processes may be finishing work (e.g. Sidekiq waits for jobs)" if alive else None}


UNDONE = "it resumes by itself: about 2 minutes after memory is back to normal, or after %d minutes at most"


def t_pause_process(args):
    import guard
    c, pid = guard.conf(), int(args["pid"])
    item, no = guard.pausable(pid, c)
    if not item:
        return {"refused": no}
    key = ("pause", pid, _proc_start(pid), item["key"])
    if not args.get("confirm"):
        return {"would_pause": {k: item[k] for k in ("name", "pids", "mb")}, "how": "SIGSTOP: frozen, nothing is lost; "
                + UNDONE % (c["max_s"] // 60), "confirm_token": _issue(key),
                "next": "show this to the user; only after they agree, call again with confirm: true and this confirm_token"}
    if not _redeem(args.get("confirm_token"), key):
        return {"refused": "missing, used or expired confirm_token: call without confirm first and ask the user"}
    res = guard.pause_one(pid, c, "MCP")
    return res if "refused" in res else dict(res, note=UNDONE % (c["max_s"] // 60))


def t_resume_process(args):
    import guard
    paused = guard.status(guard.conf())["paused"]
    if not paused:
        return {"paused": [], "note": "nothing is paused"}
    key = ("resume",)
    if not args.get("confirm"):
        return {"would_resume": paused, "confirm_token": _issue(key),
                "next": "show this to the user; only after they agree, call again with confirm: true and this confirm_token"}
    if not _redeem(args.get("confirm_token"), key):
        return {"refused": "missing, used or expired confirm_token: call without confirm first and ask the user"}
    return guard.resume_all("MCP")


CATEGORIES = ["caches", "xcode", "pkg", "builds", "deps", "installers", "all-safe"]


def t_clean_regenerable(args):
    cats = [c for c in args.get("categories", []) if c in CATEGORIES]
    if not cats:
        return {"error": "categories must be some of %s" % CATEGORIES}
    dry = args.get("dry_run", True) is not False
    key = ("clean", tuple(sorted(set(cats))))
    if not dry and not _redeem(args.get("confirm_token"), key):
        return {"refused": "missing, used or expired confirm_token: run with dry_run first and ask the user"}
    cmd = [os.path.join(BIN, "clean.sh")] + (["--dry-run"] if dry else []) + cats
    out = sh(cmd, timeout=1800)
    if dry:
        lines = out.splitlines()
        out = "\n".join(lines[:150]) + ("\n… %d more lines" % (len(lines) - 150) if len(lines) > 150 else "")
        return {"preview": out, "confirm_token": _issue(key),
                "next": "nothing was deleted; after the user agrees, call again with dry_run: false and this confirm_token"}
    return out


# ---------- registry ----------

RO = {"readOnlyHint": True, "openWorldHint": False}
TOOLS = {
    "mac_health": (t_mac_health, "Current health of the Mac: memory pressure, memory in use (used_mb, as in Activity Monitor), swap, compressor, free disk, CPU in use and load, uptime, battery, and one level (ok/busy/danger) for memory, disk, swap and CPU.",
                   {}, RO),
    "top_apps": (t_top_apps, "Memory (physical footprint) and CPU grouped by app — all browser tabs count as the browser, all Claude Code sessions as one group.",
                 {"limit": {"type": "integer", "description": "rows (default 15)"}}, RO),
    "list_agents": (t_list_agents, "Live AI coding sessions (Claude Code, every account): project, status (working/waiting/idle; \"control remoto\" is a `claude remote-control` server waiting for the user's other devices, not a conversation: do not count it as an idle session or suggest closing it), age, RAM/CPU of the session and of everything it launched, tokens, API-equivalent cost, context size; processes left running by sessions that already ended; spend in the last 5h/24h/7d overall and per account.",
                    {}, RO),
    "ai_usage": (t_ai_usage, "AI usage over the last N days: tokens, API-equivalent USD, messages and cache share by day, account, project and model (Claude); Codex tokens by day.",
                 {"days": {"type": "integer", "description": "default 7"}}, RO),
    "plan_limits": (t_plan_limits, "Real Claude plan usage per account: email, org, plan type, and % used of the 5-hour and weekly windows with reset times. Cached 15 min; refresh=true asks now (one tiny Haiku request per account).",
                    {"refresh": {"type": "boolean"}}, RO),
    "explore_docker": (t_explore_docker, "Docker inventory: containers (state, compose project), volumes (size, age, which container uses them, orphans), images without containers, Docker.raw disk use, what can be reclaimed.",
                       {}, RO),
    "explore_databases": (t_explore_databases, "Local databases: every Homebrew Postgres database with size, last write on disk and whether it looks like a test/worktree DB, grouped active/recent/dormant/unused-this-year; Redis; database containers and orphan volumes in Docker.",
                          {}, RO),
    "explore_projects": (t_explore_projects, "Repos in the user's code folders (~/Dev, ~/Developer, ~/Projects…): last commit/checkout, status (active <14d, recent <60d, dormant this year, unused this year), total and regenerable size (node_modules, builds), running dev servers, live AI sessions, 7-day AI spend, uncommitted changes, worktrees.",
                         {}, RO),
    "mac_specs": (t_mac_specs, "This computer: model, chip, CPU/GPU cores, RAM, macOS version, uptime, displays, disk, battery health and cycles, thermal state, macOS protections, installed apps count. No serial numbers.",
                  {}, RO),
    "active_time": (t_active_time, "How long the user was at the Mac today and on the last N days (keyboard, mouse or trackpad in use; AI agents working alone do not count), with today's stretches and the first and last use of each day.",
                    {"days": {"type": "integer", "description": "default 7"}}, RO),
    "disk_space": (t_disk_space, "What uses the disk by category (system, apps, app data, photos, downloads, project dependencies vs code, Android, Docker, databases, caches…), each with its kind (regenerable / your data / dev data / apps / system), size and how to free it. Cached 6 h; refresh=true measures again (~1 min).",
                   {"refresh": {"type": "boolean"}}, RO),
    "smart_care_report": (t_smart_care_report, "Latest weekly Smart Care report: space freed by the safe cleanup, health, sleeping AI sessions, spend and plan limits per account, unused projects, test databases, Docker leftovers, security summary, recommendations, crash reboots in the week.",
                          {}, RO),
    "security_audit": (t_security_audit, "Security audit, read-only, never returns secret values: macOS protections (SIP, Gatekeeper, FileVault, firewall), broken or unsigned launch items, services and Docker ports open to the network, .env files tracked by git (judged by variable names), SSH keys without passphrase, AI agents (sessions skipping permissions, MCP servers with plain-text credentials, Codex sandbox). Each finding has severity, explanation and fix.",
                       {}, RO),
    "explore_ports": (t_explore_ports, "Listening ports: port → process (or Docker container) → project folder → AI session that launched it, and whether it is reachable from the network or only from this Mac.",
                      {}, RO),
    "explore_worktrees": (t_explore_worktrees, "Git worktrees in the user's code folders (AI agents create many): repo, branch, size, last activity, uncommitted changes, whether a live session uses it, whether its branch is already merged, and test databases that look like it.",
                          {}, RO),
    "metrics_history": (t_metrics_history, "Per-minute samples recorded by the watchman (memory pressure, available %, swap, compressor, disk, load, Claude sessions, top apps) for the last N hours. Use it to explain past slowdowns or freezes.",
                        {"hours": {"type": "number", "description": "default 6"},
                         "max_points": {"type": "integer", "description": "downsample to about this many samples (default 120)"}}, RO),
    "recommendations": (t_recommendations, "Ranked optimization advice from the current state and today's history (idle AI sessions, browser, Docker VM, orphaned dev servers, swap, uptime, brew services).",
                        {}, RO),
    "disk_report": (t_disk_report, "What takes disk space: what can be cleaned safely (regenerable caches/builds) and what needs the user's review (simulators, Android, databases, Docker, photos). Slow (~1 min).",
                    {}, RO),
    "recent_alerts": (t_recent_alerts, "Last lines of the watchman log: alerts sent, process snapshots at critical moments, cleanups, crash reboots.",
                      {"lines": {"type": "integer", "description": "default 40"}}, RO),
    "crash_history": (t_crash_history, "Recent reboots, watchdog/reset reports and the last kernel panic summary (compressor/swap state).",
                      {}, RO),
    "process_info": (t_process_info, "Details of one process: command, cwd, age, CPU/RAM, children, whether it is orphaned and which Claude Code session/account launched it.",
                     {"pid": {"type": "integer"}}, RO, ["pid"]),
    "stop_process": (t_stop_process, "Gracefully stop (SIGTERM) a user process, e.g. a dev server left by a closed AI session. Two-step: without confirm it only shows what would be stopped and returns a confirm_token. Refuses system processes and live Claude Code sessions. Only confirm after the user explicitly agrees.",
                     {"pid": {"type": "integer"}, "include_children": {"type": "boolean"},
                      "reason": {"type": "string", "description": "why, for the log"},
                      "confirm": {"type": "boolean", "description": "true only after the user agreed"},
                      "confirm_token": {"type": "string", "description": "the token returned by the preview call"}},
                     {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False}, ["pid"]),
    "pause_process": (t_pause_process, "Freeze (SIGSTOP) a heavy process to relieve memory without closing it: builds, sleeping AI sessions' servers, orphans or the apps the user listed. Only what the user's memory guard may touch, and it resumes by itself. Two-step: without confirm it only shows what would be paused and returns a confirm_token. Only confirm after the user explicitly agrees.",
                      {"pid": {"type": "integer"},
                       "confirm": {"type": "boolean", "description": "true only after the user agreed"},
                       "confirm_token": {"type": "string", "description": "the token returned by the preview call"}},
                      {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False}, ["pid"]),
    "resume_process": (t_resume_process, "Resume everything Macman has paused (by its memory guard or by pause_process). Two-step, like pause_process.",
                       {"confirm": {"type": "boolean", "description": "true only after the user agreed"},
                        "confirm_token": {"type": "string", "description": "the token returned by the preview call"}},
                       {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False}, []),
    "clean_regenerable": (t_clean_regenerable, "Delete only files their tools regenerate: caches (app caches), xcode (DerivedData, DeviceSupport), pkg (npm/pnpm/yarn/bun/gradle/brew caches), builds (.turbo, stale .next/android builds), deps (node_modules/Pods untouched 30+ days), installers (.dmg/.pkg in Downloads), all-safe (all but deps). dry_run defaults to true and returns a confirm_token; the real run needs dry_run false plus that token, only after the user agrees.",
                          {"categories": {"type": "array", "items": {"type": "string", "enum": CATEGORIES}},
                           "dry_run": {"type": "boolean", "description": "default true"},
                           "confirm_token": {"type": "string", "description": "the token returned by the dry run"}},
                          {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False}, ["categories"]),
}


# ---------- only for the app's own chat (--app) ----------
# They change nothing: the app shows the proposal and applies it when the user presses the button.
# Keys and values are the ones of IslandPrefs.applying (app/Sources/IslandProposal.swift); a test compares them.

MEASURES = ["sessions", "memory", "disk", "cpu", "battery", "swap", "network"]


def _list(values, most, desc):
    return {"type": "array", "items": {"type": "string", "enum": values}, "maxItems": most, "uniqueItems": True, "description": desc}


ISLAND = {
    "profile": {"type": "string", "enum": ["normal", "coding", "meeting", "battery"],
                "description": "switch to another whole set of settings, each kept apart: coding (Programar), meeting (Reunión: minimal and silent), battery (Batería). Other settings sent with it are changed on top of what that profile has (see profiles in island_settings), not of the ones in use now"},
    "enabled": {"type": "boolean", "description": "show the island"},
    "simple": {"type": "boolean", "description": "closed island: true shows one thing at a time (the AI sessions, or the timer or the music while there is one; a measure of the Mac only when something is wrong) and the rest in small capsules beside it; false always shows the measures of left and right. Changing left or right turns it off"},
    "left": _list(MEASURES, 3, "closed island, left of the notch, in order, only with simple off. sessions = AI sessions, memory = RAM"),
    "right": _list(MEASURES, 3, "closed island, right side, in order, only with simple off"),
    "style": {"type": "string", "enum": ["face", "faceOnly", "icon"], "description": "how measures look when closed: face and number, only the face, icon and number"},
    "faces": {"type": "array", "items": {"type": "string"}, "minItems": 5, "maxItems": 5,
              "description": "five single emoji: little used, fine, very used, worrying, at the limit. Any theme (animals, hearts, weather…)"},
    "panel": _list(["memory", "cpu", "disk", "swap", "network", "battery", "account", "topApp", "spend", "uptime", "active"], 4,
                   "figures on the Mac page of the open island, in order. account = the fullest AI account among those with sessions open, topApp = app using most memory, spend = AI spend in 5 h, active = the user's time at the Mac today"),
    "tools": _list(["dictate", "ask", "pomodoro", "awake", "mic", "scan", "clean", "closeIdle", "power"], 9,
                   "buttons of the open island, in order: dictate, ask, pomodoro, awake and mic go under the AI sessions; scan, clean, closeIdle and power, on the Mac page. scan = look for what to improve on this Mac, awake = keep the Mac awake for a while, pomodoro = work timer with breaks, closeIdle = close sleeping AI sessions, power = sleep/restart/shut down, mic = mute the microphone during a call (it only shows then)"),
    "screen": {"type": "string", "enum": ["all", "notch", "main"], "description": "displays that show it"},
    "always_visible": {"type": "boolean", "description": "false: only when something happens"},
    "open_on_hover": {"type": "boolean", "description": "false: only a click opens it"},
    "in_fullscreen": {"type": "boolean"},
    "now_playing": {"type": "boolean", "description": "show the song or video that is playing (Spotify, YouTube…), with its controls"},
    "notify_waiting": {"type": "boolean", "description": "tell when an AI session waits for the user"},
    "notify_finished": {"type": "boolean", "description": "tell when an AI session ends a long task"},
    "notify_alerts": {"type": "boolean", "description": "show the Mac's warnings in the island"},
    "notify_text": {"type": "boolean", "description": "quote on the island what a session asks and what it did; false when others can see the screen"},
}


def t_island_settings(_):
    with open(os.path.join(STATE, "island.json"), encoding="utf-8") as f:
        return json.load(f)


def t_propose_island(args):
    if not args:
        raise ValueError("say at least one setting to change")
    for k, v in args.items():
        spec = ISLAND.get(k)
        if spec is None:
            raise ValueError("unknown setting %s; there are: %s" % (k, ", ".join(ISLAND)))
        if spec["type"] == "boolean":
            ok = isinstance(v, bool)
        elif spec["type"] == "string":
            ok = v in spec["enum"]
        else:
            values = spec["items"].get("enum")
            ok = isinstance(v, list) and all(isinstance(x, str) and x and (values is None or x in values) for x in v) \
                and spec.get("minItems", 0) <= len(v) <= spec["maxItems"] and (values is None or len(set(v)) == len(v))
        if not ok:
            raise ValueError("%s is not valid: %s" % (k, json.dumps(spec, ensure_ascii=False)))
    return {"status": "proposed, NOT applied yet", "next": "the app is showing this change with an «%s» button; tell the user to press it" % T("Aplicar")}


def t_propose_sessions(args):
    action, pids = args.get("action"), args.get("pids")
    if action not in ("close", "go"):
        raise ValueError("action is close or go")
    if not isinstance(pids, list) or not 0 < len(pids) <= 20 or not all(type(p) is int for p in pids) or len(set(pids)) != len(pids):
        raise ValueError("pids: the pid of each session, as list_agents gives them")
    if action == "go" and len(pids) != 1:
        raise ValueError("go takes one session")
    live = {s["pid"]: s for s in agents.live_data()["sessions"]}
    gone = [p for p in pids if p not in live]
    if gone:
        raise ValueError("not an open AI session: %s; look again in list_agents" % ", ".join(map(str, gone)))
    remote = [live[p]["project"] for p in pids if live[p].get("kind") == "remote-control"]
    if remote:
        raise ValueError("%s: that is Claude's remote control, not a session; it is turned off in its own terminal. "
                         "If the user meant a session, propose the next one that fits" % ", ".join(remote))
    return {"status": "proposed, NOT done yet", "sessions": [{"pid": p, "project": live[p]["project"]} for p in pids],
            "next": "the app is showing a button for this; tell the user to press it, in one short sentence"}


APP_TOOLS = {
    "island_settings": (t_island_settings, "Settings of Macman's island (the black bar at the top of the screen): the ones in use now, the default ones and those of each profile. Read it before propose_island.", {}, RO),
    "propose_island": (t_propose_island, "Propose changes to Macman's island. Send only the settings that change; a list replaces the whole list, so include what stays. The user applies it with a button in the chat.", ISLAND, RO),
    "propose_sessions": (t_propose_sessions, "Propose closing AI sessions (Claude Code or Codex), or going to one's window. It closes nothing: the app shows the user which ones and a button. Get the pids from list_agents first.",
                         {"action": {"type": "string", "enum": ["close", "go"]},
                          "pids": {"type": "array", "items": {"type": "integer"}, "minItems": 1, "maxItems": 20, "description": "pid of each session in list_agents; just one for go"}}, RO),
}


def tool_list():
    out = []
    for name, spec in TOOLS.items():
        fn, desc, props, ann = spec[:4]
        schema = {"type": "object", "properties": props, "additionalProperties": False}
        if len(spec) > 4:
            schema["required"] = spec[4]
        out.append({"name": name, "description": desc, "inputSchema": schema, "annotations": ann})
    return out


# Whatever a tool returns goes to the AI provider. Command lines and logs can carry credentials
# (postgres://user:pass@…, --token X, API_KEY=…): mask them before they leave the Mac.
SECRET_PATTERNS = [
    (re.compile(r"(\b[a-z][a-z0-9+.-]*://[^:/\s@\"']+:)[^@\s\"']+@", re.I), r"\1***@"),
    (re.compile(r"(?i)(\b[\w.-]*(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credential)s?"
                r"[\w.-]*[\"']?\s*[=:]\s*[\"']?)[^\s\"'&,;]+"), r"\1***"),
    (re.compile(r"(?i)(--(?:password|passwd|token|secret|api-key|apikey|auth)[= ])\S+"), r"\1***"),
    (re.compile(r"\b(?:sk-(?:ant-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|xox[abprs]-[\w-]{10,}"
                r"|AKIA[0-9A-Z]{16}|AIza[\w-]{30,}|eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,})"), "***"),
]


SECRET_KEY = re.compile(r"(?i)(password|passwd|pwd|secret|api[_-]?key|access[_-]?key|private[_-]?key|credential|token)s?$")
OWN_TOKENS = {"confirm_token"}      # ours, and the caller needs it for the second step


def redact(text):
    for rx, rep in SECRET_PATTERNS:
        text = rx.sub(rep, text)
    return text


def redact_all(v, key=""):
    """Mask credentials in every text of a result. Field by field, not over the JSON as a whole:
    there `"tokens": 1234` looked like a credential and the numbers of ai_usage were masked."""
    if isinstance(v, str):
        if key in OWN_TOKENS:
            return v
        return "***" if v and SECRET_KEY.search(key) else redact(v)
    if isinstance(v, dict):
        return {redact(k) if isinstance(k, str) else k: redact_all(x, str(k)) for k, x in v.items()}
    if isinstance(v, (list, tuple)):
        return [redact_all(x, key) for x in v]
    return v


def call_tool(name, args):
    if name not in TOOLS:
        return {"content": [{"type": "text", "text": "unknown tool %s" % name}], "isError": True}
    try:
        result = TOOLS[name][0](args or {})
    except Exception as e:  # report tool failures to the model instead of crashing the server
        return {"content": [{"type": "text", "text": redact("%s: %s" % (type(e).__name__, e))}], "isError": True}
    result = redact_all(result)
    text = result if isinstance(result, str) else json.dumps(result, indent=1, ensure_ascii=False)
    return {"content": [{"type": "text", "text": text}], "isError": False}


# ---------- JSON-RPC over stdio ----------

def handle(msg):
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:          # notification (initialized, cancelled…)
        return None
    if method == "initialize":
        asked = (msg.get("params") or {}).get("protocolVersion")
        result = {"protocolVersion": asked if asked in PROTOCOLS else PROTOCOLS[0],
                  "capabilities": {"tools": {"listChanged": False}},
                  "serverInfo": {"name": "mac-care", "title": "Macman", "version": VERSION},
                  "instructions": INSTRUCTIONS}
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": tool_list()}
    elif method == "tools/call":
        p = msg.get("params") or {}
        result = call_tool(p.get("name"), p.get("arguments"))
    else:
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "method not found: %s" % method}}
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def main():
    if "--app" in sys.argv[1:]:
        TOOLS.update(APP_TOOLS)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except (ValueError, RecursionError):
            reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}}
        else:
            try:
                reply = handle(msg) if isinstance(msg, dict) else \
                    {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "invalid request (batches are not supported)"}}
            except Exception as e:  # a malformed request must never kill the server
                reply = {"jsonrpc": "2.0", "id": msg.get("id") if isinstance(msg, dict) else None,
                         "error": {"code": -32602, "message": "invalid params: %s" % type(e).__name__}}
        if reply is not None:
            sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
