#!/usr/bin/env python3
"""Developer explorers: what is on this Mac, what is used, what is not (read-only).

  explore.py docker   [--json]   containers, images, volumes: size, age, compose project, orphans
  explore.py dbs      [--json]   local databases (Homebrew Postgres, Redis): size, last write, test/worktree DBs
  explore.py projects [--json]   repos under ~/Dev: last commit, regenerable weight, running servers,
                                 AI sessions and spend, status (active / recent / dormant / not used this year)

The user's rule: what was not used during the current year is not useful (but nothing is deleted here).
"""
import argparse
import concurrent.futures as cf
import datetime as dt
import fcntl
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import textwrap
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402
from measure import REGENERABLE  # noqa: E402

HOME = os.path.expanduser("~")
STATE = agents.STATE
NOW = time.time()
def year_start():
    return dt.datetime(dt.date.today().year, 1, 1).timestamp()   # the helper lives across New Year
TEST_DB = re.compile(r"(test|_wt_|tmp|scratch|pre_merge|demo|sandbox|guard|_it\b|_it_|qa)", re.I)
DB_IMAGES = re.compile(r"(postgres|pgvector|mysql|mariadb|redis|mongo|supabase/postgres)", re.I)


GIT_ENV = dict(os.environ, GIT_OPTIONAL_LOCKS="0")   # `git status` must not lock repos agents are using


GIT_SAFE = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]


def run(cmd, timeout=60):
    if cmd and cmd[0] == "git":   # a repo's own config must not run programs during an unattended scan
        cmd = ["git"] + GIT_SAFE + cmd[1:]
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
                              env=GIT_ENV if cmd and cmd[0] == "git" else None).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def parse_size(s):
    """'646MB' / '1.82GB' / '152kB (virtual 281MB)' -> MB"""
    m = re.match(r"([\d.]+)\s*([kKMGT]?B)", s or "")
    if not m:
        return 0.0
    return float(m.group(1)) * {"B": 1 / 1048576, "kB": 1 / 1024, "KB": 1 / 1024, "MB": 1, "GB": 1024, "TB": 1048576}[m.group(2)]


def parse_docker_time(s):
    try:
        return dt.datetime.strptime(s[:19], "%Y-%m-%d %H:%M:%S").timestamp()
    except (TypeError, ValueError):
        return None


def labels(s):
    out = {}
    for part in (s or "").split(","):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k] = v
    return out


def age(ts):
    if not ts:
        return "?"
    secs = max(0, NOW - ts)
    if secs < 2 * 86400:
        return agents.fmt_age(secs)
    if secs < 60 * 86400:
        return T("%d días") % (secs // 86400)
    months = int(secs // (30.4 * 86400))
    return T("%d meses") % months if months < 24 else T("%d años") % (months // 12)


def usage_class(ts):
    """active < 14 d, recent < 60 d, dormant (this year), unused (not this year)."""
    if not ts:
        return "unused"
    if NOW - ts < 14 * 86400:
        return "active"
    if NOW - ts < 60 * 86400:
        return "recent"
    return "dormant" if ts >= year_start() else "unused"


CLASS_ES = {"active": T("activo"), "recent": T("reciente"), "dormant": T("dormido"), "unused": T("sin uso este año")}

# ---------------------------------------------------------------- docker


def docker_data():
    if not run(["docker", "info", "--format", "{{.ServerVersion}}"], timeout=10).strip():
        return {"running": False}
    df = json.loads(run(["docker", "system", "df", "-v", "--format", "{{json .}}"]) or "{}")
    containers = []
    for line in run(["docker", "ps", "-a", "--format", "{{json .}}"]).splitlines():
        c = json.loads(line)
        lb = labels(c.get("Labels"))
        containers.append({
            "name": c["Names"], "image": c["Image"], "state": c["State"], "status": c["Status"],
            "created": parse_docker_time(c.get("CreatedAt")), "project": lb.get("com.docker.compose.project"),
            "size_mb": round(parse_size(c.get("Size")), 1), "is_db": bool(DB_IMAGES.search(c["Image"])),
        })
    vol_users = {}
    for c in containers:
        pass
    volumes = []
    for v in df.get("Volumes") or []:
        name = v["Name"]
        info = json.loads(run(["docker", "volume", "inspect", name]) or "[{}]")[0]
        lb = info.get("Labels") or {}
        users = [l for l in run(["docker", "ps", "-a", "--filter", "volume=" + name, "--format", "{{.Names}}"]).split()]
        volumes.append({
            "name": name, "size_mb": round(parse_size(v.get("Size")), 1), "links": int(v.get("Links") or 0),
            "created": parse_docker_time((info.get("CreatedAt") or "").replace("T", " ")),
            "project": lb.get("com.docker.compose.project"), "anonymous": bool(re.fullmatch(r"[0-9a-f]{64}", name)),
            "used_by": users, "orphan": not users,
        })
    images = []
    for i in df.get("Images") or []:
        images.append({
            "name": "%s:%s" % (i["Repository"], i["Tag"]), "size_mb": round(parse_size(i.get("Size")), 1),
            "unique_mb": round(parse_size(i.get("UniqueSize")), 1), "containers": int(i.get("Containers") or 0),
            "created": parse_docker_time(i.get("CreatedAt")),
        })
    raw = os.path.join(HOME, "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
    disk_mb = os.stat(raw).st_blocks * 512 / 1048576 if os.path.exists(raw) else None
    return {
        "running": True, "containers": containers, "volumes": volumes, "images": images,
        "disk_mb": round(disk_mb) if disk_mb else None,
        "reclaimable": {
            "unused_images_mb": round(sum(i["unique_mb"] for i in images if i["containers"] == 0)),
            "orphan_volumes_mb": round(sum(v["size_mb"] for v in volumes if v["orphan"])),
            "stopped_containers": sum(1 for c in containers if c["state"] != "running"),
        },
    }


def print_docker(d):
    if not d["running"]:
        print(T("Docker no está corriendo (ábrelo para explorar sus contenedores e imágenes)."))
        return
    print(T("\033[1mDocker\033[0m — disco usado por Docker.raw: %s") % (agents.fmt_mem(d["disk_mb"]) if d["disk_mb"] else "?"))
    print(T("\n\033[1mContenedores\033[0m"))
    for c in sorted(d["containers"], key=lambda c: (c["state"] != "running", c["name"])):
        dot = "\033[32m●\033[0m" if c["state"] == "running" else "\033[90m○\033[0m"
        print("  %s %-38.38s %-34.34s %s%s" % (dot, c["name"], c["image"], c["status"],
                                               " · " + c["project"] if c["project"] else ""))
    print(T("\n\033[1mVolúmenes (datos)\033[0m"))
    for v in sorted(d["volumes"], key=lambda v: -v["size_mb"]):
        who = ", ".join(v["used_by"]) if v["used_by"] else T("\033[33msin contenedor\033[0m")
        print(T("  %9s  %-40.40s creado hace %-8s %s") % (agents.fmt_mem(v["size_mb"]), v["name"], age(v["created"]), who))
    print(T("\n\033[1mImágenes sin ningún contenedor\033[0m"))
    unused = [i for i in d["images"] if i["containers"] == 0]
    for i in sorted(unused, key=lambda i: -i["unique_mb"]):
        print(T("  %9s  %s (hace %s)") % (agents.fmt_mem(i["unique_mb"]), i["name"], age(i["created"])))
    if not unused:
        print(T("  ninguna"))
    r = d["reclaimable"]
    print(T("\nRecuperable: imágenes sin uso %s · volúmenes huérfanos %s · %d contenedores parados") % (
        agents.fmt_mem(r["unused_images_mb"]), agents.fmt_mem(r["orphan_volumes_mb"]), r["stopped_containers"]))

# ---------------------------------------------------------------- databases


def newest_mtime(path):
    newest = 0
    try:
        for e in os.scandir(path):
            try:
                newest = max(newest, e.stat().st_mtime)
            except OSError:
                pass
    except OSError:
        return None
    return newest or None


DB_ACTIVITY = os.path.join(STATE, "db-activity.json")


DB_SIZE_MAX_AGE = 6 * 3600


def db_last_used(counters, datadir, oids):
    """When each database was last used: Postgres counts transactions per database
    (pg_stat_database.xact_commit + rollback); if the count grew since the previous look, it was
    used in between. Unknown history falls back to the newest file on disk (which autovacuum also
    touches, so it is only a first guess). A lower count is Postgres starting over after a crash."""
    seen = agents.load_json(DB_ACTIVITY, {})
    out = {}
    for name, count in counters.items():
        prev = seen.get(name)
        if prev is None:
            last = newest_mtime(os.path.join(datadir, "base", oids[name])) if oids.get(name) else None
            out[name] = {"count": count, "last": last, "exact": False}
        elif count > prev["count"]:
            out[name] = dict(prev, count=count, last=NOW, exact=True)
        else:
            out[name] = dict(prev, count=count)
    if out:
        agents.save_json(DB_ACTIVITY, out)      # databases that no longer exist are dropped here
    return out


def measure_dbs(oids):
    """pg_database_size reads every file of the database (20 s for a few hundred): it is asked only
    for the ones that need it, and kept next to their activity."""
    ids = [o for o in oids.values() if o.isdigit()]
    if not ids:
        return
    rows = run(["psql", "-d", "postgres", "-AtF", "\t", "-c",
                "select oid, pg_database_size(oid) from pg_database where oid in (%s)" % ",".join(ids)], timeout=300)
    size = dict(l.split("\t") for l in rows.splitlines() if l.count("\t") == 1)
    seen = agents.load_json(DB_ACTIVITY, {})
    for name, oid in oids.items():
        if oid in size and name in seen:
            seen[name].update(size=int(size[oid]), size_at=time.time(), size_count=seen[name]["count"])
    agents.save_json(DB_ACTIVITY, seen)


def dbs_data():
    out = {"postgres": None, "redis": None, "docker_dbs": []}
    datadir = run(["psql", "-d", "postgres", "-Atc", "show data_directory"], timeout=10).strip()
    if not datadir:
        installed = bool(shutil.which("psql")) or bool(glob.glob(agents.BREW + "/var/postgresql*"))
        out["postgres_state"] = "stopped" if installed else "not-installed"
    if datadir:
        rows = run(["psql", "-d", "postgres", "-AtF", "\t", "-c",
                    "select d.datname, d.oid, coalesce(s.xact_commit + s.xact_rollback, 0) "
                    "from pg_database d left join pg_stat_database s on s.datid = d.oid where not d.datistemplate"])
        parsed = [l.split("\t") for l in rows.splitlines() if l.count("\t") == 2]
        # our own connection to "postgres" bumps its counter: ignore that database for activity
        oids = {n: o for n, o, _ in parsed}
        usage = db_last_used({n: 0 if n == "postgres" else int(c) for n, _, c in parsed}, datadir, oids)
        need = {n: oids[n] for n, u in usage.items() if "size" not in u or (
            u["count"] != u["size_count"] and time.time() - u["size_at"] > DB_SIZE_MAX_AGE)}
        if need and agents.SERVING:
            agents.background("measure databases", lambda: measure_dbs(need))
            out["refreshing"] = True
        elif need:
            measure_dbs(need)
            usage = agents.load_json(DB_ACTIVITY, usage)
        dbs = []
        for name, oid, _ in parsed:
            u = usage.get(name, {})
            last = None if name == "postgres" else u.get("last")
            dbs.append({"name": name, "size_mb": round(u["size"] / 1048576, 1) if "size" in u else None, "last_write": last,
                        "last_exact": u.get("exact", False),
                        "test_like": bool(TEST_DB.search(name)), "class": usage_class(last)})
        out["postgres"] = {"data_dir": datadir, "databases": sorted(dbs, key=lambda d: -(d["size_mb"] or 0)),
                           "total_mb": round(sum(d["size_mb"] or 0 for d in dbs))}
    info = run(["redis-cli", "info"], timeout=5)
    if info:
        mem = re.search(r"used_memory_human:(\S+)", info)
        keys = sum(int(k) for k in re.findall(r"^db\d+:keys=(\d+)", info, re.M))
        out["redis"] = {"memory": mem.group(1) if mem else "?", "keys": keys}
    d = docker_data()
    if d.get("running"):
        for c in d["containers"]:
            if c["is_db"]:
                vols = [v for v in d["volumes"] if c["name"] in v["used_by"]]
                out["docker_dbs"].append({"container": c["name"], "image": c["image"], "state": c["state"],
                                          "status": c["status"], "data_mb": round(sum(v["size_mb"] for v in vols))})
        for v in d["volumes"]:
            if v["orphan"] and v["size_mb"] > 1:
                out["docker_dbs"].append({"container": None, "image": None, "state": "orphan volume",
                                          "status": T("sin contenedor, creado hace %s") % age(v["created"]),
                                          "volume": v["name"], "data_mb": round(v["size_mb"])})
    return out


def print_dbs(d):
    pg = d["postgres"]
    if pg:
        dbs = pg["databases"]
        groups = {}
        for db in dbs:
            groups.setdefault(db["class"], []).append(db)
        print(T("\033[1mPostgres de Homebrew\033[0m — %d bases, %s (%s)") % (len(dbs), agents.fmt_mem(pg["total_mb"]), pg["data_dir"]))
        for cls in ("active", "recent", "dormant", "unused"):
            g = groups.get(cls, [])
            if not g:
                continue
            tests = sum(1 for x in g if x["test_like"])
            print(T("\n  \033[1m%s\033[0m — %d bases, %s%s") % (CLASS_ES[cls].capitalize(), len(g),
                  agents.fmt_mem(sum(x["size_mb"] or 0 for x in g)), T(" (%d de prueba/worktree)") % tests if tests else ""))
            for db in g[:8]:
                print(T("    %9s  %-56.56s usada hace %s%s%s") % (agents.fmt_mem(db["size_mb"] or 0), db["name"],
                      "" if db.get("last_exact") else "≈", age(db["last_write"]), T("  · prueba") if db["test_like"] else ""))
            if len(g) > 8:
                print(T("    … y %d más") % (len(g) - 8))
    else:
        print(T("Postgres de Homebrew: no responde."))
    if d["redis"]:
        print(T("\n\033[1mRedis\033[0m — %s en memoria, %d claves") % (d["redis"]["memory"], d["redis"]["keys"]))
    if d["docker_dbs"]:
        print(T("\n\033[1mBases en Docker\033[0m"))
        for x in d["docker_dbs"]:
            print("  %9s  %-36.36s %s" % (agents.fmt_mem(x["data_mb"]), x["container"] or x.get("volume", "")[:24] + "…", x["status"]))

# ---------------------------------------------------------------- projects

PROJ_CACHE = os.path.join(STATE, "projects-cache.json")


def find_repos(root, depth=4):
    repos = []

    def walk(path, d):
        try:
            entries = list(os.scandir(path))
        except OSError:
            return
        if any(e.name == ".git" for e in entries):
            repos.append(path)
            return
        if d == 0:
            return
        for e in entries:
            if e.is_dir(follow_symlinks=False) and not e.name.startswith(".") and e.name not in REGENERABLE:
                walk(e.path, d - 1)

    walk(root, depth)
    return repos


def du_kb(path):
    out = run(["du", "-sk", path], timeout=300)
    try:
        return int(out.split()[0])
    except (IndexError, ValueError):
        return 0


def measure(paths):
    """bin/measure.py in its own process (seconds of work: in the helper it would block the rest)."""
    out = subprocess.run(["/usr/bin/nice", "-n", "10", sys.executable, "-I", os.path.join(BIN, "measure.py")] + paths,
                         capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout
    return json.loads(out)


def refresh_sizes(started=None, paths=None):
    """Measure the code folders (or only these repos) and save the result: {"v", "at", "roots": {root:
    KB}, "repos": {path: {"total_kb", "regen_kb"}}}. One at a time: whoever had to wait takes what
    the other one just measured."""
    started = started or time.time()
    os.makedirs(STATE, exist_ok=True)
    with open(os.path.join(STATE, "measure.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        cache = sizes_cache()
        if cache["at"] >= started:
            return cache
        now = time.time()
        if paths:
            cache["repos"].update(measure(paths)["repos"])
        else:
            cache = dict(measure(agents.dev_roots()), v=SIZES_VERSION, at=now)
        agents.save_json(PROJ_CACHE, cache)
        return cache


SIZES_VERSION = 2
SIZES_MAX_AGE = 86400


def sizes_cache():
    c = agents.load_json(PROJ_CACHE, {})
    return c if c.get("v") == SIZES_VERSION else {"v": SIZES_VERSION, "at": 0, "roots": {}, "repos": {}}


def repo_sizes(repos):
    """({repo: sizes}, still measuring?). Sizes are kept for a day; the app's helper answers with the
    old ones at once and measures behind."""
    cache = sizes_cache()
    if not cache["at"]:
        cache = refresh_sizes()
    missing = [r for r in repos if r not in cache["repos"]]
    if missing:      # cloned since the last measurement
        cache = refresh_sizes(paths=missing)
    if time.time() - cache["at"] < SIZES_MAX_AGE:
        return cache["repos"], False
    if agents.SERVING:
        agents.background("measure projects", refresh_sizes)
        return cache["repos"], True
    return refresh_sizes()["repos"], False


GIT_CACHE = os.path.join(STATE, "git-cache.json")
DIRTY_MAX_AGE = 600      # editing a file changes neither the index nor the reflog


def git_dir(repo):
    """<repo>/.git, or the folder a worktree's .git file points to."""
    git = os.path.join(repo, ".git")
    if os.path.isfile(git):      # worktree: "gitdir: <path>"
        try:
            with open(git) as f:
                return os.path.join(repo, f.read().split("gitdir:", 1)[1].strip())
        except (OSError, IndexError):
            pass
    return git


def keep_git_facts(facts):
    """Projects and worktrees share the file; folders that no longer exist are dropped."""
    agents.save_json(GIT_CACHE, {p: f for p, f in dict(agents.load_json(GIT_CACHE, {}), **facts).items() if os.path.isdir(p)})


def git_facts(repo, known=None):
    """Branch, last commit, worktrees and uncommitted changes of a repo. `git status` on ~100 repos
    costs 13-18 s of CPU, so what is known is kept until git writes something in the repo."""
    git = git_dir(repo)
    sig = []
    for f in ("HEAD", "index", "logs/HEAD", "worktrees"):
        try:
            sig.append(os.stat(os.path.join(git, f)).st_mtime)
        except OSError:
            sig.append(0)
    if known and known["sig"] == sig and any(sig) and 0 <= time.time() - known["at"] < DIRTY_MAX_AGE:
        return known
    commit = run(["git", "-C", repo, "log", "-1", "--format=%ct"], timeout=20).strip()
    return {"sig": sig, "at": time.time(), "last_commit": float(commit) if commit else None,
            "branch": run(["git", "-C", repo, "rev-parse", "--abbrev-ref", "HEAD"], timeout=20).strip(),
            # tracked files only: untracked noise (unignored node_modules…) would count thousands
            "dirty": len(run(["git", "-C", repo, "status", "--porcelain", "-uno"], timeout=30).splitlines()),
            "worktrees": max(0, len(run(["git", "-C", repo, "worktree", "list"], timeout=20).splitlines()) - 1)}


def projects_data():
    roots = agents.dev_roots()
    repos = [r for root in roots for r in find_repos(root)]
    sizes, refreshing = repo_sizes(repos)
    gits = agents.load_json(GIT_CACHE, {})
    # processes running inside each repo (dev servers, watchers…)
    procs, index = agents.processes(), agents.load_index()
    dev = [p for p, v in procs.items() if v["name"] not in ("zsh", "bash", "sh") and
           (v["name"] in agents.INTERPRETERS or v["name"] in ("puma", "postgres"))]
    dirs = agents.cwds(dev)
    live = agents.live_data(procs, index)
    spend = agents.usage_data(7, index)["by_project"]
    ai_last = {}   # repo -> last time an AI agent wrote in it (from the transcript index)
    for e in index.values():
        if e.get("cwd") and e.get("last_ts"):
            root = agents.repo_root(e["cwd"])
            ai_last[root] = max(ai_last.get(root, 0), e["last_ts"])

    def reflog_mtime(repo):
        """Last checkout/commit/merge/pull: the HEAD reflog. Read before any git command, since
        `git status` rewrites .git/index and would make every repo look touched just now."""
        try:
            return os.stat(os.path.join(git_dir(repo), "logs", "HEAD")).st_mtime
        except OSError:
            return None

    def one(repo):
        touched = reflog_mtime(repo)
        g = gits[repo] = git_facts(repo, gits.get(repo))
        size = sizes.get(repo) or {"total_kb": 0, "regen_kb": 0}
        last = max(filter(None, [g["last_commit"], touched, ai_last.get(repo)]), default=None)
        name = agents.rel_to_roots(repo)
        running = sorted({procs[p].get("label", procs[p]["name"]) for p, d in dirs.items()
                          if (d == repo or d.startswith(repo + "/")) and procs[p]["name"] not in ("zsh", "bash", "sh")})
        sessions = [s for s in live["sessions"] if s.get("cwd") and (s["cwd"] == repo or s["cwd"].startswith(repo + "/"))]
        return {
            "name": name, "path": repo, "branch": g["branch"], "dirty": g["dirty"], "worktrees": g["worktrees"],
            "last_commit": g["last_commit"], "last_activity": last,
            "class": usage_class(last), "total_mb": round(size["total_kb"] / 1024),
            "regenerable_mb": round(size["regen_kb"] / 1024), "running": running[:6],
            "ai_sessions": len(sessions), "ai_spend_7d": round(spend.get(name, {}).get("usd", 0), 2),
        }

    with cf.ThreadPoolExecutor(max_workers=8) as pool:
        rows = list(pool.map(one, repos))
    keep_git_facts({r: gits[r] for r in repos if r in gits})
    rows.sort(key=lambda r: -(r["last_activity"] or 0))
    return {"root": roots[0] if roots else os.path.join(HOME, "Dev"), "roots": roots, "projects": rows, "refreshing": refreshing,
            "totals": {cls: {"count": sum(1 for r in rows if r["class"] == cls),
                             "mb": sum(r["total_mb"] for r in rows if r["class"] == cls),
                             "regenerable_mb": sum(r["regenerable_mb"] for r in rows if r["class"] == cls)}
                       for cls in CLASS_ES}}


def print_projects(d):
    width = shutil.get_terminal_size((120, 40)).columns
    print(T("\033[1mProyectos en %s\033[0m — %d repos") % (", ".join(r.replace(HOME, "~") for r in d.get("roots", [d["root"]])), len(d["projects"])))
    for cls in ("active", "recent", "dormant", "unused"):
        rows = [r for r in d["projects"] if r["class"] == cls]
        if not rows:
            continue
        t = d["totals"][cls]
        print(T("\n\033[1m%s\033[0m — %d repos, %s (%s regenerable)") % (CLASS_ES[cls].capitalize(), t["count"],
              agents.fmt_mem(t["mb"]), agents.fmt_mem(t["regenerable_mb"])))
        for r in rows:
            extra = []
            if r["running"]:
                extra.append(T("\033[32mcorriendo: %s\033[0m") % ", ".join(r["running"][:2]))
            if r["ai_sessions"]:
                extra.append((T("%d sesión de IA") if r["ai_sessions"] == 1 else T("%d sesiones de IA")) % r["ai_sessions"])
            if r["ai_spend_7d"]:
                extra.append(T("IA 7 d $%.0f") % r["ai_spend_7d"])
            if r["dirty"]:
                extra.append(T("%d cambios sin commit") % r["dirty"])
            if r["worktrees"]:
                extra.append("%d worktrees" % r["worktrees"])
            line = T("  %-36.36s %8s  regen %8s  hace %-9s %s") % (r["name"], agents.fmt_mem(r["total_mb"]),
                    agents.fmt_mem(r["regenerable_mb"]), age(r["last_activity"]), " · ".join(extra))
            print(line[:width + 40])

# ---------------------------------------------------------------- ports


def ports_data():
    """Port → process → project → AI session, and whether it is reachable from the network."""
    out = run(["lsof", "+c", "0", "-nP", "-iTCP", "-sTCP:LISTEN"])
    procs = agents.processes()
    live = {s["session"]: s for s in agents.live_data(procs)["sessions"]}
    docker = {}
    for line in run(["docker", "ps", "--format", "{{.Names}}\t{{.Ports}}"], timeout=10).splitlines():
        name, _, ports = line.partition("\t")
        for host, port in re.findall(r"(0\.0\.0\.0|\[::\]|127\.0\.0\.1):(\d+)->", ports):
            docker[port] = name
    rows, seen = {}, set()
    pids = []
    for line in out.splitlines()[1:]:
        f = line.split()
        if len(f) < 9:
            continue
        host, _, port = f[8].rpartition(":")
        pid = int(f[1])
        key = (port, pid)
        if key in seen:
            continue
        seen.add(key)
        exposed = host not in ("127.0.0.1", "[::1]", "localhost")
        r = rows.setdefault(port, {"port": int(port), "pid": pid, "process": f[0].replace("\\x20", " "),
                                   "exposed": False, "container": docker.get(port)})
        r["exposed"] = r["exposed"] or exposed
        pids.append(pid)
    dirs = agents.cwds(sorted(set(pids)))
    for r in rows.values():
        p = procs.get(r["pid"], {})
        r["label"] = p.get("label", p.get("name", r["process"]))
        cwd = dirs.get(r["pid"])
        r["project"] = agents.project_name(cwd) if cwd and any(cwd.startswith(x + "/") for x in agents.dev_roots()) else None
        sid = None if r["container"] else p.get("session")   # Docker Desktop inherits whoever opened it
        s = live.get(sid) if sid else None
        r["session"] = {"project": s["project"], "account": s["account"], "status": s["status"]} if s else (
            {"closed": True} if sid else None)
    return {"ports": sorted(rows.values(), key=lambda r: r["port"])}


def print_ports(d):
    print(T("\033[1mPuertos abiertos\033[0m (%d)") % len(d["ports"]))
    for r in d["ports"]:
        who = r["container"] and "Docker · %s" % r["container"] or r["label"]
        where = r["project"] or ""
        ses = r["session"]
        s = (T(" · sesión de IA %s (%s)") % (ses["project"].split("/")[-1], agents.status_text(ses["status"])) if ses and not ses.get("closed")
             else (T(" · lo abrió una sesión de IA ya cerrada") if ses else ""))
        net = T("\033[33mred\033[0m") if r["exposed"] else "local"
        print("  %6d  %-6s %-40.40s %s%s" % (r["port"], net, who, where, s))

# ---------------------------------------------------------------- worktrees


WT_CACHE = os.path.join(STATE, "worktree-sizes.json")     # path -> {"at", "kb"}


def worktree_sizes(paths):
    """({path: KB or None}, still measuring?). Same idea as repo_sizes, but only the total."""
    cache = {p: c for p, c in agents.load_json(WT_CACHE, {}).items() if p in paths}
    need = [p for p in paths if p not in cache or time.time() - cache[p]["at"] > SIZES_MAX_AGE]

    def measure_all():
        with cf.ThreadPoolExecutor(max_workers=4) as pool:
            for p, kb in zip(need, pool.map(du_kb, need)):
                cache[p] = {"at": time.time(), "kb": kb}
        agents.save_json(WT_CACHE, cache)

    if need and agents.SERVING:
        known = {p: c["kb"] for p, c in cache.items()}
        agents.background("measure worktrees", measure_all)
        return known, True
    if need:
        measure_all()
    return {p: c["kb"] for p, c in cache.items()}, False


def worktrees_data():
    """Git worktrees (agents create many): age, size, uncommitted changes, whether a session works
    in it, whether its branch is already merged, and test databases that look like it."""
    db_names = run(["psql", "-d", "postgres", "-Atc", "select datname from pg_database"], timeout=10).split()
    live_cwds = session_cwds()
    known, facts = agents.load_json(GIT_CACHE, {}), {}

    def of_worktree(path):
        g = git_facts(path, known.get(path))
        if "ignored" not in g:      # not known, or asked again just now
            g = dict(g, ignored=ignored_files(path)[:6])
        facts[path] = g
        return g

    def of_repo(repo):
        if not os.path.isdir(os.path.join(repo, ".git")):
            return []   # a linked worktree itself (".git" is a file): listed under its main repo
        listing = run(["git", "-C", repo, "worktree", "list", "--porcelain"], timeout=20)
        entries = [b for b in listing.strip().split("\n\n") if b.strip()]
        if len(entries) <= 1:
            return []
        main_branch = run(["git", "-C", repo, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], timeout=10).strip().split("/")[-1] or "main"
        merged = set(b.strip(" *+") for b in run(["git", "-C", repo, "branch", "--merged", main_branch], timeout=20).splitlines())
        rows = []
        for block in entries[1:]:
            info = dict(l.split(" ", 1) if " " in l else (l, True) for l in block.splitlines())
            path = info.get("worktree")
            if not path:
                continue
            branch = str(info.get("branch", "")).replace("refs/heads/", "") or None
            exists = os.path.isdir(path)
            g = of_worktree(path) if exists else {"dirty": 0, "last_commit": None, "ignored": []}
            try:
                last = max(filter(None, [os.stat(os.path.join(path, ".git")).st_mtime, g["last_commit"]]), default=None)
            except OSError:
                last = None
            name = os.path.basename(path.rstrip("/"))
            rows.append({
                "repo": agents.rel_to_roots(repo), "repo_path": repo, "path": path, "name": name, "branch": branch,
                "exists": exists, "prunable": "prunable" in info or not exists, "dirty": g["dirty"],
                "merged": bool(branch and branch in merged), "last_activity": last, "class": usage_class(last),
                "in_use": used_by_session(path, live_cwds), "ignored": g["ignored"],
                "test_dbs": [d for d in db_names if name.replace("-", "_").lower() in d.lower()][:5],
            })
        return rows

    repos = [r for root in agents.dev_roots() for r in find_repos(root)]
    out = {}
    with cf.ThreadPoolExecutor(max_workers=4) as pool:
        for rows in pool.map(of_repo, repos):
            for w in rows:
                out.setdefault(w["path"], w)
    keep_git_facts(facts)
    out = list(out.values())
    sizes, refreshing = worktree_sizes([w["path"] for w in out if w["exists"]])
    for w in out:
        kb = sizes.get(w["path"]) if w["exists"] else 0
        w["size_mb"] = None if kb is None else round(kb / 1024)
    out.sort(key=lambda w: (w["in_use"], -(NOW - (w["last_activity"] or 0))), reverse=False)
    return {"worktrees": out, "total_mb": sum(w["size_mb"] or 0 for w in out), "refreshing": refreshing}


def session_cwds():
    return [os.path.realpath(s["cwd"]) for s in agents.live_data()["sessions"] if s.get("cwd")]


def used_by_session(path, cwds):
    path = os.path.realpath(path)
    return any(c == path or c.startswith(path + "/") for c in cwds)


def ignored_files(path):
    """Files git ignores in a worktree that are worth a mention before deleting it (.env and the
    like: `git worktree remove` deletes them without a word). Folders that regenerate do not count."""
    out = run(["git", "-C", path, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory"], timeout=30)
    return [f for f in out.splitlines() if not f.endswith("/") and re.search(r"(^|/)\.env|\.(pem|key|p8|p12|sqlite3?|db)$", f)]


def remove_worktree(repo, path):
    """`git worktree remove` without --force: git itself refuses if there are uncommitted changes.
    Sessions are looked at again here: one may have started since the list was made."""
    if used_by_session(path, session_cwds()):
        return {"ok": False, "message": T("La está usando una sesión de IA. Ciérrala antes de quitar esta copia.")}
    ignored = ignored_files(path) if os.path.isdir(path) else []
    r = subprocess.run(["git", "-C", repo, "worktree", "remove", path], capture_output=True, text=True, env=GIT_ENV,
                       stdin=subprocess.DEVNULL)
    if r.returncode != 0 and not os.path.isdir(path):
        r = subprocess.run(["git", "-C", repo, "worktree", "prune"], capture_output=True, text=True, env=GIT_ENV)
    msg = (r.stderr or r.stdout).strip()[:300]
    if r.returncode == 0 and ignored:
        msg = T("Se borraron también archivos que git ignora: %s.") % ", ".join(ignored[:4])
    return {"ok": r.returncode == 0, "message": msg}


def print_worktrees(d):
    print(T("\033[1mWorktrees\033[0m — %d copias de trabajo, %s") % (len(d["worktrees"]), agents.fmt_mem(d["total_mb"])))
    for w in d["worktrees"]:
        tags = []
        if w["in_use"]:
            tags.append(T("\033[32men uso por una sesión\033[0m"))
        if w["merged"]:
            tags.append(T("rama ya integrada"))
        if w["dirty"]:
            tags.append(T("%d cambios sin commit") % w["dirty"])
        if w["prunable"]:
            tags.append(T("carpeta borrada (se puede limpiar)"))
        if w["test_dbs"]:
            tags.append(T("bases: %s") % ", ".join(w["test_dbs"][:2]))
        print(T("  %8s  %-28.28s %-26.26s hace %-9s %s") % (agents.fmt_mem(w["size_mb"] or 0), w["repo"], w["name"],
              age(w["last_activity"]), " · ".join(tags)))

# ---------------------------------------------------------------- main


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["docker", "dbs", "projects", "ports", "worktrees"])
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    data = {"docker": docker_data, "dbs": dbs_data, "projects": projects_data, "ports": ports_data,
            "worktrees": worktrees_data}[a.what]()
    if a.json:
        print(json.dumps(data, indent=1, ensure_ascii=False))
    else:
        {"docker": print_docker, "dbs": print_dbs, "projects": print_projects, "ports": print_ports,
         "worktrees": print_worktrees}[a.what](data)


if __name__ == "__main__":
    main()
