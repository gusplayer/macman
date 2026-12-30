#!/usr/bin/env python3
"""Memory guard (opt-in, GUARD_ENABLED=1): reversible actions so the Mac does not lock up.

The watchman (monitor.sh) calls `guard.py step <level>` only while memory is under pressure or
something is paused, so its normal loop stays cheap:
  level 1 (pressure sustained)  lower the priority (taskpolicy -b) of what the user allowed
  level 2 (critical)            pause (SIGSTOP / docker pause) what the user allowed, biggest first
  level 0 (calm for 2 minutes)  undo everything
Every action is recorded in paused.json with the process start time (a reused pid is never
touched) and undone by itself after GUARD_MAX_MIN minutes at the latest; the same thing is not
paused again for 30 minutes. The record is on disk before each pause and stays there until the
resume worked, and everything that touches it takes the same lock, so nothing can be left frozen
with nobody knowing. It never kills or quits anything: closing an app is always the user's
click. Categories (GUARD_PAUSE): builds, docker, ai-idle, orphans, apps (GUARD_APPS, only while not
in front). Never: system processes, the front app, terminals and editors, databases, Macman,
interactive AI sessions (pausing them is Ctrl+Z on their terminal), GUARD_NEVER.

Also `guard.py reserve <mem level> <free disk GB>`: the emergency disk reserve (RESERVE_GB),
deleted when swap needs the room, recreated when the disk is healthy again.
"""
import contextlib
import fcntl
import json
import os
import re
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from i18n import T  # noqa: E402
import agents  # noqa: E402
import procmem  # noqa: E402

STATE_FILE = os.path.join(agents.STATE, "paused.json")
HISTORY_FILE = os.path.join(agents.STATE, "guard-history.json")   # name -> last time it was paused
LOCK_FILE = os.path.join(agents.STATE, "guard.lock")
RESERVE_LOCK = os.path.join(agents.STATE, "reserve.lock")   # its own: writing 5 GB must not delay a resume
RESERVE_FILE = os.path.join(agents.STATE, "reserve.bin")
RESERVE_STAMP = os.path.join(agents.STATE, "reserve-released")
REPAUSE_AFTER = 30 * 60
MIN_MB = 150              # not worth pausing anything smaller
GIVE_UP_AFTER = 24 * 3600   # a record that cannot be undone (Docker uninstalled…) is dropped after this

PROTECTED_PATHS = ("/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/", "/usr/bin/")
NEVER = {
    "WindowServer", "loginwindow", "Dock", "Finder", "SystemUIServer", "ControlCenter", "NotificationCenter",
    "Spotlight", "launchd", "sshd", "ssh-agent", "gpg-agent", "coreaudiod", "MacCare", "Macman",
    # terminals and editors: pausing them freezes the user's work
    "Terminal", "iTerm2", "Warp", "stable", "Ghostty", "ghostty", "kitty", "alacritty", "WezTerm", "wezterm-gui",
    "Code", "Code Helper", "Cursor", "Cursor Helper", "Zed", "Xcode", "tmux", "zsh", "bash", "fish", "login",
    # databases: a paused database blocks everything that uses it
    "postgres", "postgresql", "mysqld", "mariadbd", "redis-server", "mongod", "memcached",
}
BUILD_RE = re.compile(r"(?:^|[/\s])(tsc|webpack|esbuild|rollup|turbo|tsup|jest|vitest|babel|swc|nx|"
                      r"vite(?:\.js)?\s+build|next\s+build|nuxt\s+build|astro\s+build|expo\s+export|"
                      r"react-scripts\s+build|gatsby\s+build|metro)\b")
# Gradle and Kotlin run as "java": only their arguments tell them apart from a server or an editor
JVM_BUILD_RE = re.compile(r"org\.gradle\.launcher\.|GradleDaemon|GradleWrapperMain|GradleWorkerMain|KotlinCompileDaemon")
BUILD_BINARIES = {"xcodebuild", "swift-build", "swift-frontend", "cargo", "rustc", "clang", "ld", "gradle"}
DOCKER_PATHS = ("/usr/local/bin/docker", "/opt/homebrew/bin/docker", os.path.expanduser("~/.docker/bin/docker"),
                "/Applications/Docker.app/Contents/Resources/bin/docker")


def conf():
    s = agents.settings()
    split = lambda v: [x.strip() for x in (v or "").replace(";", ",").split(",") if x.strip()]
    return {
        "enabled": s.get("GUARD_ENABLED") == "1",
        "pause": set(split(s.get("GUARD_PAUSE", "builds,docker,ai-idle,orphans,apps"))),
        "apps": set(split(s.get("GUARD_APPS", "Simulator,Android Emulator"))),
        "never": set(split(s.get("GUARD_NEVER", ""))),
        "max_s": int(s.get("GUARD_MAX_MIN") or 15) * 60,
        "reserve_gb": int(s.get("RESERVE_GB") or 0),
        "disk_swap_min": int(s.get("DISK_SWAP_MIN_GB") or 25),
        "disk_crit": int(s.get("DISK_CRIT_GB") or 10),
    }


def load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


@contextlib.contextmanager
def locked(path=None):
    """One at a time: the watchman's step, a resume from the app and one from the terminal."""
    path = path or LOCK_FILE
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def save(path, data):
    if not data:
        try:
            os.remove(path)        # an empty state is "no file": monitor.sh checks with [ -s ]
        except OSError:
            pass
        return
    if not agents.save_json(path, data):
        raise OSError("cannot write %s" % path)


def run(cmd, timeout=20):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def proc_table():
    """pid -> {ppid, uid, mb, stat, path, args} for every process (one ps call)."""
    out = {}
    for line in run(["ps", "-ww", "-Ao", "pid=,ppid=,uid=,rss=,stat=,comm="]).splitlines():
        p = line.split(None, 5)
        if len(p) == 6:
            out[int(p[0])] = {"ppid": int(p[1]), "uid": int(p[2]), "mb": int(p[3]) / 1024, "stat": p[4], "path": p[5]}
    for line in run(["ps", "-ww", "-Ao", "pid=,args="]).splitlines():
        p = line.split(None, 1)
        if len(p) == 2 and int(p[0]) in out:
            out[int(p[0])]["args"] = p[1]
    return out


def start_time(pid):
    return agents.proc_start(pid)


def mark(pid):
    """The kernel's own start mark: unlike start_time, it needs no other process and does not move
    with the time zone."""
    u = procmem.usage(pid)
    return u[2] if u else None


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        pass
    return True


def same_process(p):
    """True / False (gone, or the pid belongs to another process) / None (could not find out)."""
    if not alive(p["pid"]):
        return False
    if p.get("mark"):
        now = mark(p["pid"])
        if now is not None:
            return now == p["mark"]
    start = start_time(p["pid"])
    return start == " ".join(p["start"].split()) if start else None


def front_pid():
    m = re.search(r'"pid"\s*=\s*(\d+)', run(["lsappinfo", "info", "-only", "pid", run(["lsappinfo", "front"]).strip()]))
    return int(m.group(1)) if m else -1


def app_of(path):
    """'Simulator' for /Applications/Xcode.app/…/Simulator.app/Contents/MacOS/Simulator (innermost app)."""
    m = re.findall(r"/([^/]+)\.app/", path)
    if m:
        return m[-1]
    base = path.rsplit("/", 1)[-1]      # the Android emulator is a bare binary inside the SDK
    return "Android Emulator" if base.startswith("qemu-system-") and "/emulator/" in path else None


def is_build(p):
    base, args = p["path"].rsplit("/", 1)[-1], p.get("args", "")
    return base in BUILD_BINARIES or (base in ("node", "bun", "deno") and bool(BUILD_RE.search(args))) or (
        base == "java" and bool(JVM_BUILD_RE.search(args)))


def ancestors(pid, procs):
    out = set()
    while pid in procs and pid not in out and pid > 1:
        out.add(pid)
        pid = procs[pid]["ppid"]
    return out


def candidates(c, procs=None):
    """What the guard may act on now, biggest first: [{key, name, what, pids | containers, mb}]."""
    procs = procs or proc_table()
    uid = os.getuid()
    front = front_pid()
    front_app = app_of(procs.get(front, {}).get("path", "")) if front > 0 else None
    mine = ancestors(os.getpid(), procs)
    never = NEVER | c["never"]

    def allowed(pid):
        p = procs.get(pid)
        if not p or pid < 200 or p["uid"] != uid or pid in mine or pid == front:
            return False
        name = p["path"].rsplit("/", 1)[-1]
        app = app_of(p["path"])
        if name in never or (app and (app in never or app == front_app)):
            return False
        return not p["path"].startswith(PROTECTED_PATHS) and not p["path"].startswith("/System/Applications/")

    out, taken = [], set()

    def add(key, name, what, pids):
        pids = [q for q in pids if q not in taken and allowed(q)]
        mb = sum(procs[q]["mb"] for q in pids)
        if pids and mb >= MIN_MB:
            taken.update(pids)
            out.append({"key": key, "name": name, "what": what, "pids": sorted(pids), "mb": round(mb)})

    if "builds" in c["pause"]:
        groups = {}      # one item per tool: a second item with the same key would be skipped as "just paused"
        for pid, p in procs.items():
            if p["mb"] >= MIN_MB and is_build(p):
                base = p["path"].rsplit("/", 1)[-1]
                groups.setdefault("Gradle / Kotlin" if base == "java" else base, []).append(pid)
        for tool, pids in groups.items():
            add("build:%s" % tool, T("Compilación (%s)") % tool, "builds", pids)

    if c["pause"] & {"ai-idle", "orphans"}:
        try:
            live = agents.live_data()
        except Exception:   # a broken transcript must not stop the guard
            live = {"sessions": [], "orphans": []}
        if "ai-idle" in c["pause"]:
            for s in live["sessions"]:
                if not s["status"].startswith("inactiva") or s.get("needs_input") or s["provider"] not in ("claude", "codex"):
                    continue
                # a session in a terminal is never paused itself (it would be Ctrl+Z on that
                # terminal); what it launched (dev servers, builds) can be
                pids = [q for q in s["pids"] if q != s["pid"] or not s.get("interactive")]
                add("ai:%s" % s["session"], T("Sesión dormida en %s") % s["project"], "ai-idle", pids)
        if "orphans" in c["pause"]:
            for o in live["orphans"]:
                add("orphan:%s" % o["session"], T("Programas abandonados de %s") % o["project"], "orphans", o["pids"])

    if "apps" in c["pause"] and c["apps"]:
        groups = {}
        for pid, p in procs.items():
            app = app_of(p["path"])
            if app in c["apps"]:
                groups.setdefault(app, []).append(pid)
        for app, pids in groups.items():
            add("app:%s" % app, app, "apps", pids)

    out.sort(key=lambda x: -x["mb"])
    if "docker" in c["pause"]:
        docker = next((d for d in DOCKER_PATHS if os.access(d, os.X_OK)), None)
        if docker:
            ids = run([docker, "ps", "-q", "--filter", "status=running"], timeout=10).split()
            if ids:
                out.append({"key": "docker", "name": T("Contenedores de Docker (%d)") % len(ids), "what": "docker",
                            "containers": ids, "docker": docker, "mb": 0})
    return out


def act(item, how, state):
    """Apply one action. Its record joins `state`, on disk, before each process is touched: if this
    process dies half way, the next one still knows what to undo. Returns it (None: nothing done)."""
    rec = {"key": item["key"], "name": item["name"], "how": how, "at": time.time(), "mb": item["mb"]}
    if item["what"] == "docker":
        if how != "stop":
            return None
        rec.update(docker=item["docker"], containers=item["containers"])
        state.append(rec)
        save(STATE_FILE, state)
        run([item["docker"], "pause"] + item["containers"], timeout=30)
        return rec
    rec["pids"] = []
    state.append(rec)
    for pid in item["pids"]:
        entry = {"pid": pid, "start": start_time(pid), "mark": mark(pid)}
        if not entry["start"]:
            continue
        rec["pids"].append(entry)
        save(STATE_FILE, state)       # raises if the disk is full: then nothing is paused
        try:
            if how == "stop":
                os.kill(pid, signal.SIGSTOP)
            else:
                subprocess.run(["taskpolicy", "-b", "-p", str(pid)], capture_output=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            rec["pids"].remove(entry)
    if not rec["pids"]:
        state.remove(rec)
        return None
    return rec


def undo(rec):
    """Undo one record. Returns what could not be undone, as a record to try again, or None."""
    if rec.get("containers"):
        docker = rec["docker"]
        run([docker, "unpause"] + rec["containers"], timeout=30)
        try:
            r = subprocess.run([docker, "ps", "-q", "--filter", "status=paused"], capture_output=True, text=True, timeout=10)
        except (OSError, subprocess.SubprocessError):
            return rec
        left = [c for c in rec["containers"] if c in r.stdout.split()] if r.returncode == 0 else rec["containers"]
        return dict(rec, containers=left) if left else None
    left = []
    for p in rec.get("pids", []):
        same = same_process(p)
        if same is False:
            continue        # gone, or the pid now belongs to another process
        if same is None:
            left.append(p)
            continue
        try:
            if rec["how"] == "stop":
                os.kill(p["pid"], signal.SIGCONT)
            else:
                subprocess.run(["taskpolicy", "-B", "-p", str(p["pid"])], capture_output=True, timeout=5)
        except ProcessLookupError:
            pass
        except (OSError, subprocess.SubprocessError):
            left.append(p)
    return dict(rec, pids=left) if left else None


def resume(recs, why):
    """Undo these records; returns the ones that must be kept and tried again."""
    kept = []
    for r in recs:
        left = undo(r)
        if left and time.time() - r["at"] < GIVE_UP_AFTER:
            kept.append(left)
        agents.log("guard: %s %s (%s, %s)" % ("could not resume" if left else "resumed", r["name"], r["how"], why))
    return kept


def pausable(pid, c):
    """(item, None) with what would be paused for this pid, or (None, why not). Only what the guard
    itself may touch: the user switched it on and chose the kinds."""
    if not c["enabled"]:
        return None, "the memory guard is off: the user can turn it on in Macman, under Freeze protection"
    if any(pid == p["pid"] for r in load(STATE_FILE, []) if r["how"] == "stop" for p in r.get("pids", [])):
        return None, "already paused"
    item = next((i for i in candidates(c) if pid in i.get("pids", [])), None)
    return (item, None) if item else (None, "the guard may not pause this process (in use, protected, too small, "
                                            "or of a kind the user did not allow)")


def pause_one(pid, c, why):
    """Pause what `pausable` returns for this pid. Like any other pause, it is undone by itself."""
    with locked():
        item, no = pausable(pid, c)
        if not item:
            return {"refused": no}
        state = load(STATE_FILE, [])
        rec = act(item, "stop", state)
        save(STATE_FILE, state)
        if not rec:
            return {"refused": "it could not be paused"}
        save(HISTORY_FILE, dict(load(HISTORY_FILE, {}), **{item["key"]: time.time()}))
    agents.log("guard: paused %s (%d MB, %s)" % (rec["name"], rec["mb"], why))
    return {"paused": rec["name"], "pids": [p["pid"] for p in rec["pids"]], "mb": rec["mb"]}


def resume_all(why):
    """Undo everything now (the app, the terminal, or Macman being removed)."""
    with locked():
        state = load(STATE_FILE, [])
        kept = resume(state, why)
        save(STATE_FILE, kept)
    return {"resumed": len(state) - len(kept), "failed": [r["name"] for r in kept]}


def step(level, c, look=True):
    """`look`: False only gives back what is due; searching for more to act on is the slow part."""
    state = load(STATE_FILE, [])
    history = load(HISTORY_FILE, {})
    now = time.time()
    if level <= 0 or not c["enabled"]:
        kept = resume(state, "memoria normal" if c["enabled"] else "guardián apagado")
        save(STATE_FILE, kept)
        back = [r for r in state if r["how"] == "stop" and r["key"] not in {k["key"] for k in kept}]
        if back:
            agents.notify(T("Reanudé lo que había pausado"), "%s: %s." % (
                T("La memoria volvió a la normalidad") if c["enabled"] else T("El guardián está apagado"), names(back)),
                "", "guard-ok", "info")
        return {"resumed": len(state) - len(kept), "paused": []}
    # anything paused for too long comes back, whatever the pressure
    expired = [r for r in state if now - r["at"] >= c["max_s"]]
    if expired:
        state = [r for r in state if r not in expired] + resume(expired, "tiempo máximo")
        save(STATE_FILE, state)

    how = "stop" if level >= 2 else "bg"
    held = {}
    for r in state:
        if r["how"] == "stop" or r["key"] not in held:
            held[r["key"]] = r
    acted = []
    for item in candidates(c) if look else []:
        prev = held.get(item["key"])
        if prev and (prev["how"] == "stop" or how == "bg"):
            continue                                   # already at this step or further
        if how == "stop" and now - history.get(item["key"], 0) < REPAUSE_AFTER:
            continue                                   # paused not long ago: don't keep freezing it
        rec = act(item, how, state)     # after a "bg" both records stay: each one is undone
        if not rec:
            continue
        acted.append(rec)
        if how == "stop":
            history[item["key"]] = now
        agents.log("guard: %s %s (%d MB)" % ("paused" if how == "stop" else "deprioritized", item["name"], item["mb"]))
    save(STATE_FILE, state)
    save(HISTORY_FILE, {k: v for k, v in history.items() if now - v < 86400})
    stopped = [r for r in acted if r["how"] == "stop"]
    if stopped:
        agents.notify(T("Pausé %d %s para evitar un bloqueo") % (len(stopped), T("cosa") if len(stopped) == 1 else T("cosas")),
                      T("%s. Se reanudan solas cuando baje la presión (máx. %d min).") % (names(stopped), c["max_s"] // 60),
                      "", "guard", "warn")
    return {"paused": [{"name": r["name"], "how": r["how"], "mb": r["mb"]} for r in acted]}


def names(recs):
    parts = ["%s (%.1f GB)" % (r["name"], r["mb"] / 1024) if r.get("mb") else r["name"] for r in recs[:3]]
    return ", ".join(parts) + (T(" y %d más") % (len(recs) - 3) if len(recs) > 3 else "")


def reserve(mem_level, disk_gb, c):
    """Delete the reserve when swap needs the room; recreate it when the disk is healthy again."""
    have = os.path.exists(RESERVE_FILE)
    if c["reserve_gb"] <= 0:
        if have:
            os.remove(RESERVE_FILE)
        return {"reserve": None}
    if have and (disk_gb < c["disk_crit"] or (mem_level >= 2 and disk_gb < c["disk_swap_min"])):
        os.remove(RESERVE_FILE)
        open(RESERVE_STAMP, "w").close()
        agents.log("guard: released the %d GB disk reserve (disk %d GB, memory level %d)" % (c["reserve_gb"], disk_gb, mem_level))
        agents.notify(T("Liberé %d GB de reserva") % c["reserve_gb"],
                      T("Espacio de emergencia para que macOS pueda seguir usando el disco como memoria."), "", "reserve", "info")
        return {"reserve": "released"}
    released = os.path.getmtime(RESERVE_STAMP) if os.path.exists(RESERVE_STAMP) else 0
    if not have and mem_level == 0 and disk_gb >= c["disk_swap_min"] + c["reserve_gb"] + 10 and time.time() - released > 6 * 3600:
        # real blocks (not a sparse file), written at background priority
        tmp = RESERVE_FILE + ".tmp"
        r = subprocess.run(["taskpolicy", "-b", "mkfile", "%dg" % c["reserve_gb"], tmp], capture_output=True, timeout=600)
        if r.returncode == 0:
            os.replace(tmp, RESERVE_FILE)
            agents.log("guard: created the %d GB disk reserve" % c["reserve_gb"])
            return {"reserve": "created"}
        try:
            os.remove(tmp)
        except OSError:
            pass
    return {"reserve": "present" if have else None}


def status(c):
    state = load(STATE_FILE, [])
    paused = {r["key"] for r in state if r["how"] == "stop"}
    state = [r for r in state if r["how"] == "stop" or r["key"] not in paused]
    return {"enabled": c["enabled"], "pause": sorted(c["pause"]), "apps": sorted(c["apps"]), "max_min": c["max_s"] // 60,
            "paused": [{"name": r["name"], "how": r["how"], "mb": r["mb"], "since": r["at"]} for r in state],
            "reserve_gb": c["reserve_gb"] if os.path.exists(RESERVE_FILE) else 0}


def main(argv):
    cmd = argv[0] if argv else "status"
    c = conf()
    if cmd == "step":
        with locked():
            res = step(int(argv[1]), c, look="hold" not in argv[2:])
    elif cmd == "resume":
        res = resume_all("a pedido")
    elif cmd == "reserve":
        with locked(RESERVE_LOCK):
            res = reserve(int(argv[1]), int(argv[2]), c)
    elif cmd == "candidates":
        res = candidates(c)
    else:
        res = status(c)
    print(json.dumps(res, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1:])
