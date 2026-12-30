#!/usr/bin/env python3
"""JSON snapshots and actions for the desktop app (app/).

  snapshot.py fast            health + apps (cheap; the app polls it every few seconds)
  snapshot.py full            fast + AI agents, spend by account/day, advice, history, alerts
                              ("full background": nobody is looking, skip what costs most)
  snapshot.py health          health alone (cheapest: no process is started)
  snapshot.py stop <pid> [start]   gracefully stop a process (same guards as the MCP stop_process);
                              with its start time, only if the pid is still that same process
  snapshot.py close-idle <pid…>  close Claude Code sessions idle for 3+ hours (resumable later)
  snapshot.py clean-preview   what "free up space" would delete (regenerable files only)
  snapshot.py clean-run       delete it
"""
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402
import mcp_server as mcp  # noqa: E402
import sysinfo  # noqa: E402


def fast():
    apps = mcp.t_top_apps({"limit": 10000})
    top = apps[:12]           # by memory, plus what uses most CPU with little memory
    top += [a for a in sorted(apps[12:], key=lambda a: -a["cpu_pct"])[:3] if a["cpu_pct"] >= 10]
    return {"health": mcp.t_mac_health({}), "apps": sorted(top, key=lambda a: -a["memory_mb"])}


FOREIGN_EVERY = 120
_FOREIGN = [0]


def refresh_foreign(watched):
    """The real memory of the few processes only `top` can read (WindowServer…): it costs
    ~0.7 s of CPU, so it runs behind `full`, at most every two minutes, and only for somebody: the
    window is in front, or memory is short and an alert may have to say who is using it."""
    import procmem
    if not watched and (sysinfo.sysctl_int("kern.memorystatus_vm_pressure_level") or 1) < 2:
        return
    if agents.SERVING and time.time() - _FOREIGN[0] > FOREIGN_EVERY:
        _FOREIGN[0] = time.time()
        agents.background("top", procmem.refresh_foreign)


def guarded(fn, default):
    try:
        return fn()
    except Exception:  # one failing section must not break the whole snapshot
        return default


def full(watched=True):
    refresh_foreign(watched)
    data = fast()
    index = guarded(agents.load_index, {})
    data["agents"] = guarded(lambda: agents.live_data(index=index), {"sessions": [], "orphans": [], "claude": {}, "accounts": {}, "limits": {}})
    usage = guarded(lambda: agents.usage_data(7, index), {"by_day": {}, "day_account": {}, "by_project": {}, "project_account": {}})
    data["spend_by_day"] = [{"day": d, "usd": round(v["usd"], 2)} for d, v in sorted(usage["by_day"].items())]
    data["spend_day_account"] = [{"day": d, "account": a, "usd": round(u, 2)}
                                 for d, accs in sorted(usage["day_account"].items()) for a, u in sorted(accs.items())]
    data["spend_by_project"] = sorted(({"project": p, "usd": round(v["usd"], 2),
                                        "accounts": sorted(usage["project_account"].get(p, {}), key=lambda a: -usage["project_account"][p][a])}
                                       for p, v in usage["by_project"].items()), key=lambda x: -x["usd"])[:20]
    import activity
    data["active"] = guarded(lambda: activity.data(1), None)
    import advice as advice_mod
    data["advice"] = guarded(lambda: advice_mod.items(data["agents"], data["apps"], data["health"]), [])
    hist = guarded(lambda: mcp.t_metrics_history({"hours": 3, "max_points": 90})["samples"], [])
    data["history"] = [{"ts": s["ts"], "avail": int(s["avail_pct"]), "pressure": int(s["pressure"])} for s in hist]
    data["alerts"] = guarded(lambda: [l for l in mcp.t_recent_alerts({"lines": 200}).splitlines() if " ALERT " in l][-8:], [])
    return data


IDLE_CLOSE_SECS = 3 * 3600


def close_idle(pids):
    """SIGTERM the given Claude Code sessions, only if they are still sleeping (idle > 3 h).
    Their history stays on disk and they can be resumed with `claude --resume <id>`."""
    import signal
    live = {s["pid"]: s for s in agents.live_data()["sessions"]}
    closed, refused = [], []
    for pid in pids:
        s = live.get(pid)
        # one that waits for an answer is not asleep: closing it would lose the question
        if not s or s.get("provider") != "claude" or s["idle_s"] < IDLE_CLOSE_SECS or not s["status"].startswith("inactiva") or s["needs_input"]:
            refused.append(pid)
            continue
        try:
            os.kill(pid, signal.SIGTERM)
            closed.append({"pid": pid, "project": s["project"], "session": s["session"], "account": s["account"],
                           "mem_mb": s["mem_mb"] + s["children_mem_mb"]})
        except ProcessLookupError:
            pass
    agents.log("app close-idle %s" % " ".join(str(c["pid"]) for c in closed))
    return {"closed": closed, "refused": refused}


def session_action(action, pid):
    """pause (SIGSTOP) / resume (SIGCONT) / close (SIGTERM) / close-all (session + what it launched)
    for a live AI session. Only acts on processes that agents.py recognizes as a Claude or Codex
    session of this user; the app asks for confirmation first."""
    import signal
    live = {s["pid"]: s for s in agents.live_data()["sessions"]}
    s = live.get(pid)
    if not s:
        return {"ok": False, "error": T("no es una sesión de IA activa")}
    kids = [k for k in (s.get("pids") or []) if k != pid]
    if action in ("pause", "resume") and s.get("interactive"):
        return {"ok": False, "error": T("Esta sesión corre en una terminal: pausarla desde fuera la suspendería como Ctrl+Z. "
                                      "Para detener la tarea, presiona Esc en su terminal.")}
    try:
        if action == "pause":
            os.kill(pid, signal.SIGSTOP)
        elif action == "resume":
            os.kill(pid, signal.SIGCONT)
        elif action in ("close", "close-all"):
            os.kill(pid, signal.SIGCONT)      # a paused process cannot handle SIGTERM
            os.kill(pid, signal.SIGTERM)
            if action == "close-all":
                for k in kids:
                    try:
                        os.kill(k, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
        else:
            return {"ok": False, "error": T("acción desconocida")}
    except ProcessLookupError:
        return {"ok": False, "error": T("la sesión ya terminó")}
    agents.log("app session %s pid %d (%s)" % (action, pid, s["project"]))
    resume = None
    if action.startswith("close"):
        q = shlex.quote   # pasted into a terminal: folder and account names can contain anything
        cfg = "" if s["account"] in ("personal", "codex") else "CLAUDE_CONFIG_DIR=%s " % q(os.path.join(agents.HOME, ".claude-" + s["account"]))
        resume = ("cd %s && " % q(s["cwd"]) if s.get("cwd") else "") + (
            "codex resume %s" % q(s["session"]) if s.get("provider") == "codex" else cfg + "claude --resume %s" % q(s["session"]))
    return {"ok": True, "action": action, "project": s["project"], "resume": resume}


CLEAN_LABELS = {"caches": T("Cachés de apps"), "xcode": T("Compilaciones de Xcode"), "pkg": T("Cachés de paquetes (npm, pnpm, Gradle, Homebrew)"),
                "builds": T("Compilaciones viejas de proyectos"), "deps": T("Dependencias de proyectos sin tocar en 30 días"),
                "installers": T("Instaladores en Descargas (.dmg, .pkg)")}


def clean_preview(cats=None):
    """What each cleaning category would delete, so the user can choose before confirming."""
    cats = cats or ["caches", "xcode", "pkg", "builds", "installers"]
    units = {"KB": 1 / 1024, "MB": 1, "GB": 1024}
    out_cats = []
    for c in cats:
        out = subprocess.run([os.path.join(BIN, "clean.sh"), "--dry-run", c], capture_output=True, text=True,
                             stdin=subprocess.DEVNULL, env=dict(os.environ, MC_LANG="es")).stdout      # read below
        items = [(float(m.group(1)) * units[m.group(2)], m.group(3).strip())
                 for m in re.finditer(r"borraría ([\d.]+) (KB|MB|GB)\s+(.*)", out)]
        cmds = re.findall(r"ejecutaría: (.*)", out)
        if c == "pkg":   # npm/yarn/brew clean themselves: measure their cache folders instead
            brew = shutil.which("brew") or os.path.join(agents.BREW, "bin", "brew")
            try:
                brew_cache = subprocess.run([brew, "--cache"], capture_output=True, text=True, timeout=20).stdout.strip()
            except (OSError, subprocess.TimeoutExpired):
                brew_cache = ""
            for d in ["~/.npm/_cacache", "~/Library/Caches/Yarn"] + ([brew_cache] if brew_cache else []):
                d = os.path.expanduser(d)
                if d and os.path.exists(d):
                    kb = subprocess.run(["du", "-sk", d], capture_output=True, text=True).stdout.split()
                    if kb:
                        items.append((int(kb[0]) / 1024, d))
        out_cats.append({"key": c, "label": CLEAN_LABELS.get(c, c), "mb": round(sum(i[0] for i in items)),
                         "items": len(items) + len(cmds),
                         "examples": [os.path.basename(p.rstrip("/")) for _, p in sorted(items, reverse=True)[:4]]})
    return {"mb": sum(c["mb"] for c in out_cats), "items": sum(c["items"] for c in out_cats), "categories": out_cats}


def dispatch(argv):
    """Run one command (argv = what used to be sys.argv[1:]) and return its JSON-able result."""
    cmd = argv[0] if argv else "fast"
    a = ["snapshot.py"] + list(argv)   # a[n] == old sys.argv[n]: a[1] is the command, a[2] its first argument
    if "explore" in sys.modules:
        sys.modules["explore"].NOW = time.time()   # long-lived helper: "now" must move
    if cmd == "health":
        res = {"health": mcp.t_mac_health({})}
    elif cmd == "fast":
        res = fast()
    elif cmd == "full":
        res = full(watched="background" not in a[2:])
    elif cmd == "stop":
        res = mcp.stop_from_app(int(a[2]), a[3] if len(a) > 3 else None)   # the app asked the user
    elif cmd == "explore":
        import explore
        res = {"docker": explore.docker_data, "dbs": explore.dbs_data, "projects": explore.projects_data,
               "ports": explore.ports_data, "worktrees": explore.worktrees_data}[a[2]]()
    elif cmd == "worktree-remove":
        import explore
        res = explore.remove_worktree(a[2], a[3])
    elif cmd == "checkup":
        import checkup
        res = checkup.scan()
    elif cmd == "care-latest":
        import care
        res = care.latest() or {}
    elif cmd == "care-run":
        import care
        res = care.run_care(clean=agents.settings().get("CARE_AUTO_CLEAN") == "1")
        agents.log("smart care run from the app")
    elif cmd == "security":
        import security
        res = security.audit()
    elif cmd == "session":
        res = session_action(a[2], int(a[3]))
    elif cmd == "close-idle":
        res = close_idle([int(p) for p in a[2:]])
    elif cmd == "limits-refresh":
        res = agents.limits_data(refresh=True)
    elif cmd == "clean-preview":
        res = clean_preview(a[2:] or None)
    elif cmd == "clean-run":
        cats = [c for c in a[2:] if c in CLEAN_LABELS] or ["all-safe"]
        out = subprocess.run([os.path.join(BIN, "clean.sh")] + cats, capture_output=True, text=True,
                             stdin=subprocess.DEVNULL).stdout
        res = {"output": mcp.ANSI.sub("", out).strip().splitlines()[-1:]}
    elif cmd.startswith("quarantine"):
        import quarantine
        res = {"quarantine-list": lambda: quarantine.batches(),
               "quarantine-restore": lambda: quarantine.restore(a[2]),
               "quarantine-purge": lambda: quarantine.purge(a[2] if len(a) > 2 else None)}[cmd]()
    elif cmd.startswith("guard-"):
        import guard
        if cmd == "guard-resume":
            guard.resume_all("desde la app")
        res = guard.status(guard.conf())
    elif cmd == "active":
        import activity
        res = activity.data(int(a[2]) if len(a) > 2 else 7)
    elif cmd == "machine":
        import machine
        res = machine.machine_data()
    elif cmd in ("space", "space-refresh"):
        import space
        res = space.space_data(refresh=cmd == "space-refresh")
    else:
        res = {"error": "unknown command"}
    return res


def serve():
    """Long-lived helper for the app: one JSON request per line on stdin
    ({"id": n, "args": [...]}) → one JSON reply per line ({"id": n, "result": …}). Requests run in
    threads, so a slow one (Smart Care, measuring the disk) does not block the quick ones."""
    import concurrent.futures as cf
    import threading
    lock = threading.Lock()
    pool = cf.ThreadPoolExecutor(max_workers=6)
    agents.SERVING = True

    def handle(req):
        try:
            reply = {"id": req.get("id"), "result": dispatch(req.get("args") or [])}
        except Exception as e:
            reply = {"id": req.get("id"), "error": "%s: %s" % (type(e).__name__, e)}
        with lock:
            sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            sys.stdout.flush()

    for line in sys.stdin:
        try:
            req = json.loads(line)
        except ValueError:
            continue
        pool.submit(handle, req)
    pool.shutdown(wait=True)


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "serve":
        serve()
        return
    json.dump(dispatch(sys.argv[1:]), sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
