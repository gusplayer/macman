#!/usr/bin/env python3
"""Agent Ops: live AI coding sessions and their cost on this Mac.

  agents.py live  [--json]          live Claude Code sessions: RAM/CPU of the session and of every
                                    process it launched, tokens, API-equivalent cost, context size,
                                    plus processes left running by sessions that already ended
  agents.py usage [--days N] [--json]  tokens and cost by day, project and model (Claude + Codex)

Data sources (all local, read-only):
  ~/.claude/sessions/<pid>.json       live session -> pid, sessionId, cwd, startedAt
  ~/.claude/projects/*/<id>.jsonl     transcripts with per-message usage (+ <id>/subagents/*.jsonl)
  ~/.codex/sessions/**/*.jsonl        Codex token_count events
  ps -E (CLAUDE_CODE_SESSION_ID env)  which session launched each process, even after it is orphaned
"""
import argparse
import datetime as dt
import glob
import json
import os
import re
import shutil
import subprocess
import textwrap
import threading
import sys

sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
import time
import zlib

HOME = os.path.expanduser("~")
# system tools must print "0.3", not "0,3", whatever the user's language (ps, top, du…)
os.environ["LC_ALL"] = "C"
os.environ.pop("LANG", None)
BREW = "/opt/homebrew" if os.path.isdir("/opt/homebrew") else "/usr/local"   # Apple Silicon vs Intel
BIN_DIR = os.path.dirname(os.path.realpath(__file__))
if BIN_DIR not in sys.path:
    sys.path.insert(0, BIN_DIR)
from i18n import T  # noqa: E402
LOG_FILE = os.path.join(HOME, "Library", "Logs", "mac-care.log")


def settings():
    """KEY=value settings as bash sees them: config.sh, then the app's settings.sh, then local.sh."""
    out = {}
    for f in (os.path.join(os.path.dirname(BIN_DIR), "config.sh"), os.path.join(STATE, "settings.sh"),
              os.path.join(STATE, "local.sh")):
        try:
            with open(f) as fh:
                lines = fh.read().splitlines()
        except OSError:
            continue
        for line in lines:
            # KEY=value, KEY="value with spaces" or KEY='value' (as bash reads them)
            m = re.match(r"\s*(?:export\s+)?([A-Z_][A-Z0-9_]*)=(?:\"([^\"]*)\"|'([^']*)'|([^#\s]*))", line)
            if m:
                out[m.group(1)] = next(g for g in m.groups()[1:] if g is not None)
    return out


def log(msg):
    """Append a line to the mac-care log (no shell involved: names can contain anything)."""
    try:
        os.makedirs(os.path.dirname(LOG_FILE), exist_ok=True)
        with open(LOG_FILE, "a") as f:
            f.write("%s %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), str(msg).replace("\n", " ")))
    except OSError:
        pass


def notify(title, text, sound="", category="info", level="warn"):
    """lib.sh notify, with the texts passed as arguments (never pasted into shell code)."""
    subprocess.run(["/bin/bash", "-c", 'source "$1/lib.sh"; notify "$2" "$3" "$4" "$5" "$6"', "_",
                    BIN_DIR, title, text, sound, category, level], capture_output=True, timeout=30)
CLAUDE_DIR = os.path.join(HOME, ".claude")
# Several accounts can run side by side, each with its own CLAUDE_CONFIG_DIR (~/.claude-<name>).
CONFIG_DIRS = [CLAUDE_DIR] + sorted(d for d in glob.glob(os.path.join(HOME, ".claude-*"))
                                    if os.path.isdir(os.path.join(d, "projects")))
CODEX_DIR = os.path.join(HOME, ".codex", "sessions")
STATE = os.path.join(HOME, "Library", "Application Support", "mac-care")
ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
CACHE_FILE = os.path.join(STATE, "usage-cache.json")
CACHE_VERSION = 6   # bump when what is read from a transcript, or which ones, changes
SESSION_RE = re.compile(r"CLAUDE_CODE_SESSION_ID=([0-9a-f-]{36})")
CONFIG_RE = re.compile(r"CLAUDE_CONFIG_DIR=(\S+)")


def save_json(path, data):
    """Atomic write: a reader (or a full disk) never leaves half a file. False if it could not."""
    tmp = "%s.%d.%d.tmp" % (path, os.getpid(), threading.get_ident())
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(tmp, "w") as f:
            json.dump(data, f, ensure_ascii=False)
        os.replace(tmp, path)
        return True
    except OSError:
        try:
            os.remove(tmp)
        except OSError:
            pass
        return False


# True in the app's long-lived helper (snapshot.py serve): results can be kept in memory for a few
# seconds and slow measurements can go on in the background after a first quick answer.
SERVING = False
_JOBS, _JOBS_LOCK = set(), threading.Lock()


def background(key, fn):
    """Run fn in a thread unless the same job is already running (only makes sense while SERVING)."""
    def job():
        try:
            fn()
        except Exception as e:      # a failed measurement must not take the helper down
            log("%s failed: %s: %s" % (key, type(e).__name__, e))
        finally:
            with _JOBS_LOCK:
                _JOBS.discard(key)

    with _JOBS_LOCK:
        if key in _JOBS:
            return
        _JOBS.add(key)
    threading.Thread(target=job, daemon=True).start()


def load_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def account_of(config_dir):
    """~/.claude -> 'personal', ~/.claude-work -> 'work'."""
    base = os.path.basename(config_dir.rstrip("/"))
    return base[len(".claude-"):] if base.startswith(".claude-") else "personal"


# ---------- pricing ----------

def load_pricing():
    with open(os.path.join(ROOT, "pricing.json")) as f:
        return json.load(f)["models"]


PRICING = load_pricing()


_PRICES = {}


def price_for(model):
    """Prices of a model id: its own key in pricing.json, with or without a date suffix. A model
    that is not listed yet gets the newest one of its family, marked "estimated" (a prefix match
    used to charge Opus 5.6 as Opus 5, 50 % too much). None for an unknown family.
    "model#fast" and "model#long" (see price_key) are the same model at its other price."""
    if model in _PRICES:
        return _PRICES[model]
    name, _, rate = (model or "").partition("#")
    name = re.sub(r"\[[^\]]*\]$", "", name)          # "claude-opus-5-6[1m]"
    best, estimated = re.sub(r"[-@]\d{8}$", "", name), False
    if name in PRICING:
        best = name
    if best not in PRICING:
        fam = re.search(r"(opus|sonnet|haiku|fable|mythos)", name)
        same = [k for k in PRICING if fam and fam.group(1) in k]
        best = max(same, key=lambda k: [int(n) for n in re.findall(r"\d+", k)]) if same else None
        estimated = True
    p = None
    if best:
        p = dict(PRICING[best], estimated=estimated)
        p.setdefault("cache_read", p["input"] * 0.1)
        if rate:
            other = p.get(rate)
            if other:
                p.update(input=other["input"], output=other["output"], cache_read=p["cache_read"] * other["input"] / p["input"])
            else:
                p["estimated"] = True       # a rate without a listed price: the normal one
        p.setdefault("cache_write_5m", p["input"] * 1.25)
        p.setdefault("cache_write_1h", p["input"] * 2.0)
    _PRICES[model] = p
    return p


def price_key(model, usage):
    """The model as the buckets name it: with "#fast" (fast mode) or "#long" (a prompt over the size
    from which that model charges more), when the request was billed at that other price."""
    if usage.get("speed") == "fast":
        return model + "#fast"
    over = ((price_for(model) or {}).get("long") or {}).get("over")
    prompt = sum(usage.get(k) or 0 for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
    return model + "#long" if over and prompt > over else model


def cost(t, model):
    """t = [input, output, cache_read, cache_write_5m, cache_write_1h, messages]."""
    p = price_for(model)
    if not p:
        return 0.0
    return (t[0] * p["input"] + t[1] * p["output"] + t[2] * p["cache_read"]
            + t[3] * p["cache_write_5m"] + t[4] * p["cache_write_1h"]) / 1e6


# ---------- transcripts (cached by size + mtime) ----------

def parse_ts(s):
    try:
        return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return None


def id_hash(message_id):
    return zlib.crc32(message_id.encode())      # the cache keeps one per message: a number, not 28 letters


def scan_claude_file(path, skip=()):
    """Usage of one transcript, bucketed by hour and model. Messages are deduplicated by id
    (Claude Code writes one line per content block; the last line carries the final usage).
    `skip`: hashes of messages that another transcript already counts."""
    last = {}
    cwd = None
    with open(path, errors="replace") as fh:
        for line in fh:
            if '"usage"' not in line and cwd is not None:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if not isinstance(d, dict):
                continue
            cwd = cwd or d.get("cwd")
            m = d.get("message")
            if not isinstance(m, dict) or not m.get("usage") or m.get("model") in (None, "<synthetic>"):
                continue
            last[m.get("id") or "line-%d" % len(last)] = (d.get("timestamp"), m["model"], m["usage"])
    buckets, ctx, last_ts, ids = {}, 0, 0, []
    for mid, (ts, model, u) in last.items():
        t = parse_ts(ts) or os.path.getmtime(path)
        if t >= last_ts:
            last_ts = t
            ctx = (u.get("input_tokens", 0) or 0) + (u.get("cache_read_input_tokens", 0) or 0) \
                + (u.get("cache_creation_input_tokens", 0) or 0)
        if not mid.startswith("line-"):
            ids.append(id_hash(mid))
            if ids[-1] in skip:
                continue
        cc = u.get("cache_creation") or {}
        w1h = cc.get("ephemeral_1h_input_tokens", 0) or 0
        w5m = (u.get("cache_creation_input_tokens", 0) or 0) - w1h
        key = "%d|%s" % (int(t // 3600), price_key(model, u))
        b = buckets.setdefault(key, [0, 0, 0, 0, 0, 0])
        for i, v in enumerate((u.get("input_tokens", 0), u.get("output_tokens", 0),
                               u.get("cache_read_input_tokens", 0), w5m, w1h, 1)):
            b[i] += v or 0
    return {"cwd": cwd, "buckets": buckets, "ctx": ctx, "last_ts": last_ts, "ids": ids}


def scan_codex_file(path):
    buckets, model, prev_total, cwd = {}, "codex", 0, None
    for line in open(path, errors="replace"):
        if "token_count" not in line and "turn_context" not in line and "session_meta" not in line:
            continue
        try:
            d = json.loads(line)
        except ValueError:
            continue
        p = d.get("payload") or {}
        if d.get("type") == "session_meta":
            cwd = p.get("cwd") or cwd
            continue
        if d.get("type") == "turn_context":
            model = p.get("model") or model
            continue
        info = p.get("info") if p.get("type") == "token_count" else None
        if not info:
            continue
        total = (info.get("total_token_usage") or {}).get("total_tokens", 0)
        if total <= prev_total:      # repeated event for the same turn
            continue
        prev_total = total
        u = info.get("last_token_usage") or {}
        t = parse_ts(d.get("timestamp")) or os.path.getmtime(path)
        b = buckets.setdefault("%d|%s" % (int(t // 3600), model), [0, 0, 0, 0, 0, 0])
        cached = u.get("cached_input_tokens", 0) or 0
        b[0] += (u.get("input_tokens", 0) or 0) - cached
        b[1] += u.get("output_tokens", 0) or 0
        b[2] += cached
        b[5] += 1
    return {"cwd": cwd, "buckets": buckets, "ctx": 0, "last_ts": os.path.getmtime(path)}


_INDEX_LOCK = threading.Lock()
_INDEX = {"at": 0, "key": None, "data": None}


def load_index():
    """{path: {...scan, session, tool}} for every transcript, reusing the cache when unchanged.
    Treat the result as read-only: the helper shares it between requests for a few seconds."""
    with _INDEX_LOCK:
        key = (CACHE_FILE, tuple(CONFIG_DIRS), CODEX_DIR)
        same = SERVING and _INDEX["key"] == key
        if same and time.time() - _INDEX["at"] < 5:
            return _INDEX["data"]
        data = _load_index(_INDEX["data"] if same else None)
        _INDEX.update(at=time.time(), key=key, data=data)
        return data


def session_of(path):
    """Session id of a Claude transcript. Subagents live in <session>/subagents/, and those of a
    workflow deeper: <session>/subagents/workflows/<run>/agent-*.jsonl."""
    head, sub, _ = path.partition("/subagents/")
    return os.path.basename(head) if sub else os.path.basename(path)[:-6]


def count_once(index):
    """A resumed or forked session starts with a copy of the messages it continues, and they would be
    paid twice: each message belongs to the oldest transcript that has it, and the others are read
    again without it. True if something changed."""
    changed, seen = False, set()
    for path in sorted((p for p, e in index.items() if e.get("ids")), key=lambda p: (index[p]["born"], p)):
        e = index[path]
        copied = seen.intersection(e["ids"])
        seen.update(e["ids"])
        if sorted(copied) != e.get("copied", []):
            try:
                e = dict(e, buckets=scan_claude_file(path, copied)["buckets"], copied=sorted(copied))
            except OSError:       # deleted meanwhile
                continue
            index[path], changed = e, True
    return changed


def _load_index(files=None):
    on_disk = files is not None
    if files is None:
        try:
            with open(CACHE_FILE) as f:
                cache = json.load(f)
            on_disk = cache.get("v") == CACHE_VERSION
            files = cache.get("files", {}) if on_disk else {}
        except (OSError, ValueError, AttributeError):
            files = {}
    out = {}
    targets = []
    for cdir in CONFIG_DIRS:
        acct = account_of(cdir)
        for p in glob.glob(os.path.join(cdir, "projects", "*", "*.jsonl")):
            targets.append((p, "claude", acct))
        for p in glob.glob(os.path.join(cdir, "projects", "*", "*", "subagents", "**", "*.jsonl"), recursive=True):
            if os.path.basename(p) != "journal.jsonl":      # a workflow's own log, not a transcript
                targets.append((p, "claude", acct))
    for p in glob.glob(os.path.join(CODEX_DIR, "**", "*.jsonl"), recursive=True):
        targets.append((p, "codex", "codex"))
    changed = not on_disk
    for path, tool, acct in targets:
        try:
            st = os.stat(path)
            sig = "%d:%d" % (st.st_size, int(st.st_mtime))
            hit = files.get(path)
            if not hit or hit.get("sig") != sig:
                scan = scan_claude_file(path) if tool == "claude" else scan_codex_file(path)
                session = session_of(path) if tool == "claude" else os.path.basename(path)[:-6]
                hit = dict(scan, sig=sig, tool=tool, session=session, sub="/subagents/" in path, account=acct,
                           born=getattr(st, "st_birthtime", st.st_mtime))
                changed = True
        except OSError:       # deleted meanwhile
            continue
        out[path] = hit
    if changed or len(out) != len(files):
        count_once(out)
        save_json(CACHE_FILE, {"v": CACHE_VERSION, "files": out})
    return out


_ROOTS = {}


def repo_root(cwd):
    """Collapse agent worktrees (.claude/worktrees/x) and subfolders into their repository."""
    path = cwd.split("/.claude/worktrees/")[0]
    if path in _ROOTS:
        return _ROOTS[path]
    root, cur = path, path
    while cur and cur != HOME and cur != "/":
        if os.path.isdir(os.path.join(cur, ".git")):
            root = cur
            break
        cur = os.path.dirname(cur)
    _ROOTS[path] = root
    return root


# Folders macOS protects one by one: the first look inside each shows its own "would like to
# access…" prompt. Without Full Disk Access Macman stays out of them (one switch in System
# Settings instead of a prompt per folder).
PRIVATE_DIRS = ("Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library/Containers",
                "Library/Group Containers", "Library/Mail", "Library/Messages", "Library/Mobile Documents",
                "Library/Safari", "Library/Calendars", "Library/Reminders")
_FDA = [0, None]


def has_full_disk_access():
    """Reading the TCC database needs Full Disk Access and never prompts. Checked every 30 s."""
    if _FDA[1] is None or time.time() - _FDA[0] > 30:
        try:
            open(os.path.join(HOME, "Library/Application Support/com.apple.TCC/TCC.db"), "rb").close()
            ok = True
        except OSError:
            ok = False
        _FDA[:] = [time.time(), ok]
    return _FDA[1]


def is_private(path):
    """True when looking inside path would make macOS ask for permission (no Full Disk Access)."""
    if not path.startswith(HOME + "/") or has_full_disk_access():
        return False
    rel = path[len(HOME) + 1:]
    return any(rel == d or rel.startswith(d + "/") for d in PRIVATE_DIRS)


DEV_CANDIDATES = ["Dev", "Developer", "Projects", "projects", "Code", "code", "src", "workspace", "Workspace",
                  "repos", "Repos", "GitHub", "git", "Sites", "Documents/GitHub", "Documents/Projects", "Documents/Code"]


_DEV_ROOTS = [0, None]


def dev_roots():
    """Where this person keeps code: DEV_ROOT (colon-separated) if set; otherwise the usual folders
    that exist, plus the top folders where AI agents have worked (from the cached transcript index).
    Memoized for 5 min: it is called once per transcript and per repo."""
    if _DEV_ROOTS[1] is not None and time.time() - _DEV_ROOTS[0] < 300:
        return _DEV_ROOTS[1]
    _DEV_ROOTS[:] = [time.time(), _dev_roots()]
    return _DEV_ROOTS[1]


def _dev_roots():
    env = os.environ.get("DEV_ROOT")
    if env:
        return [os.path.expanduser(p) for p in env.split(":") if os.path.isdir(os.path.expanduser(p))]
    roots = [os.path.join(HOME, c) for c in DEV_CANDIDATES
             if not is_private(os.path.join(HOME, c)) and os.path.isdir(os.path.join(HOME, c))]
    try:
        files = json.load(open(CACHE_FILE)).get("files", {})
    except (OSError, ValueError):
        files = {}
    for e in files.values():
        cwd = e.get("cwd") or ""
        if not cwd.startswith(HOME + "/"):
            continue
        parts = cwd[len(HOME) + 1:].split("/")
        depth = 2 if parts[0] in ("Documents", "Desktop") else 1
        if len(parts) <= depth or parts[0].startswith(".") or parts[0] in ("Library", "Applications"):
            continue
        cand = os.path.join(HOME, *parts[:depth])
        if not is_private(cand) and os.path.isdir(cand) and cand not in roots:
            roots.append(cand)
    # keep only outermost folders
    roots = sorted(set(roots), key=len)
    return [r for r in roots if not any(r != o and r.startswith(o + "/") for o in roots)]


def rel_to_roots(path, roots=None):
    """'~/Dev/acme/api' -> 'acme/api' (relative to its dev root; root name added if there are several)."""
    roots = roots if roots is not None else dev_roots()
    for r in roots:
        if path == r or path.startswith(r + "/"):
            rel = path[len(r) + 1:] or os.path.basename(r)
            return rel if len(roots) == 1 or os.path.basename(r) == "Dev" else "%s/%s" % (os.path.basename(r), rel)
    return path.replace(HOME, "~")


def project_name(cwd):
    if not cwd:
        return "?"
    return rel_to_roots(repo_root(cwd))


# ---------- processes ----------

def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True).stdout


# ---------- exact per-process memory and CPU (libproc) ----------
# proc_pid_rusage gives the physical footprint (what Activity Monitor calls Memory, compressed
# pages included) and CPU time in mach ticks. Only this user's processes are readable; the rest
# fall back to ps's resident size and %cpu.
import ctypes

try:
    _LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")

    class _RUsage(ctypes.Structure):
        _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
            "user", "system", "idle_w", "intr_w", "pageins", "wired", "resident", "footprint", "start", "exit",
            "cu", "cs", "ciw", "cintw", "cpageins", "celapsed", "rd", "wr")]

    class _Timebase(ctypes.Structure):
        _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]

    _TB = _Timebase()
    ctypes.CDLL(None).mach_timebase_info(ctypes.byref(_TB))
    _TICK_NS = _TB.numer / _TB.denom
except OSError:
    _LIBPROC = None


def rusage(pid):
    """(footprint MB, cpu seconds) or None if the process is not ours / gone."""
    if not _LIBPROC:
        return None
    r = _RUsage()
    if _LIBPROC.proc_pid_rusage(pid, 2, ctypes.byref(r)) != 0:
        return None
    return r.footprint / 1048576, (r.user + r.system) * _TICK_NS / 1e9


def is_remote_control(args):
    """`claude remote-control`: it waits for the user to connect from another device. Not a conversation,
    so it is never "inactive", however long nobody has used it."""
    return args.split()[1:2] in (["remote-control"], ["rc"])


def comm_name(comm):
    """The last part of the path. Some processes write a title there instead, and it may have slashes of
    its own: "puma 6.4 (tcp://0.0.0.0:3020) [api]" is "puma 6.4". A title without them stays whole:
    "claude bg-spare" is not a session."""
    head, slash, _ = comm.partition("/")
    if slash and " " in head:
        return head.rsplit(" ", 1)[0].strip() or comm
    return comm.rsplit("/", 1)[-1]


def processes():
    """pid -> {ppid, cpu, etime, name, session}; memory from top (physical footprint, MB)."""
    procs = {}
    for line in run(["ps", "-Ao", "pid=,ppid=,pcpu=,rss=,etime=,stat=,lstart=,comm="]).splitlines():
        parts = line.split(None, 11)       # lstart is five words: Mon Dec 28 18:55:09 2026
        if len(parts) < 12:
            continue
        pid, ppid = int(parts[0]), int(parts[1])
        name = comm_name(parts[11])
        procs[pid] = {"ppid": ppid, "cpu": float(parts[2]), "etime": parts[4], "path": parts[11], "start": " ".join(parts[6:11]),
                      "stopped": parts[5].startswith("T"),   # paused with SIGSTOP
                      "name": name, "mem": int(parts[3]) / 1024,   # resident; replaced by the footprint when readable
                      "session": None, "config": None}
    t0 = time.time()
    first = {pid: rusage(pid) for pid in procs}
    for line in run(["ps", "-ww", "-Ao", "pid=,args="]).splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2 and int(parts[0]) in procs:
            p = procs[int(parts[0])]
            p["label"] = process_label(p["name"], parts[1])
            p["remote"] = p["name"] == "claude" and is_remote_control(parts[1])
    for line in run(["ps", "-E", "-ww", "-Ao", "pid=,command="]).splitlines():
        if "CLAUDE" not in line:
            continue
        pid = int(line.split(None, 1)[0])
        if pid not in procs:
            continue
        if "MAC_CARE_CHILD=1" in line:
            procs[pid]["own"] = True   # spawned by Macman itself (chat, limit probes)
        m = SESSION_RE.search(line)
        if m:
            procs[pid]["session"] = m.group(1)
        c = CONFIG_RE.search(line)
        if c:
            procs[pid]["config"] = c.group(1)
    # CPU as the real difference over the time this function took (≥ 0.25 s), not ps's decaying average
    wall = time.time() - t0
    if wall < 0.25:
        time.sleep(0.25 - wall)
        wall = 0.25
    for pid, p in procs.items():
        a, b = first.get(pid), rusage(pid)
        if b:
            p["mem"] = b[0]
            if a:
                p["cpu"] = round(max(0.0, b[1] - a[1]) / wall * 100, 1)
    return procs


def proc_start(pid):
    """When a process started, as text ("" if it is gone). With the pid it identifies a process: the
    system reuses pids, so anything that acts later on a pid must compare this first."""
    return " ".join(run(["ps", "-o", "lstart=", "-p", str(int(pid))]).split())


INTERPRETERS = {"node", "python", "python3", "ruby", "bun", "deno", "java", "sh", "bash", "zsh"}


def process_label(name, args):
    """'node /x/next/dist/bin/next dev' -> 'node · next dev'; non-interpreters keep their name."""
    if name not in INTERPRETERS and not name.startswith("python"):
        return name
    words = [w for w in args.split()[1:] if not w.startswith("-")][:3]
    if not words:
        return name
    first = os.path.basename(words[0].rstrip("/"))
    if first in ("index.js", "main.js", "cli.js", "server.js", "bin") and len(words[0].split("/")) > 2:
        first = words[0].split("/")[-3] if "node_modules" in words[0] else words[0].split("/")[-2]
    rest = " ".join(os.path.basename(w) for w in words[1:2])
    return "%s · %s" % (name, (first + " " + rest).strip()[:40])


def cwds(pids):
    """pid -> cwd for many pids with a single lsof call."""
    out, cur = {}, None
    if not pids:
        return out
    for line in run(["lsof", "-a", "-d", "cwd", "-p", ",".join(map(str, pids)), "-Fpn"]).splitlines():
        if line.startswith("p"):
            cur = int(line[1:])
        elif line.startswith("n") and cur:
            out[cur] = line[1:]
    return out


def etime_secs(e):
    """ps etime [[dd-]hh:]mm:ss -> seconds."""
    days, _, rest = e.rpartition("-")
    parts = [int(x) for x in rest.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    return int(days or 0) * 86400 + parts[0] * 3600 + parts[1] * 60 + parts[2]


def descendants(root, procs):
    kids = {}
    for pid, p in procs.items():
        kids.setdefault(p["ppid"], []).append(pid)
    seen, stack = set(), [root]
    while stack:
        for c in kids.get(stack.pop(), []):
            if c not in seen:
                seen.add(c)
                stack.append(c)
    return seen


def project_folder(config_dir, cwd):
    """<config>/projects/<cwd with every non-alphanumeric char replaced by '-'>"""
    return os.path.join(config_dir, "projects", re.sub(r"[^A-Za-z0-9]", "-", cwd))


def registry_state(s, started):
    """What Claude Code itself says about a session in sessions/<pid>.json: {"status": idle | busy |
    waiting, "for", "since"}, or None (older versions, or a file left by another process that had the
    same pid). The format is not documented, so anything unexpected means "unknown"."""
    if s.get("status") not in ("idle", "busy", "waiting"):
        return None
    try:
        if abs(s["startedAt"] / 1000 - started) > 300:
            return None
        return {"status": s["status"], "for": s.get("waitingFor") if s["status"] == "waiting" else None,
                "since": (s.get("statusUpdatedAt") or s.get("updatedAt") or 0) / 1000}
    except (KeyError, TypeError):
        return None


def session_status(reg, idle, cpu, stopped):
    """(status in Spanish, needs input). Claude Code's own state when it is known; otherwise guessed
    from how long ago the transcript changed and the CPU in use."""
    if stopped:
        return "en pausa", False
    if reg and reg["status"] == "waiting":         # a permission or a question: it is on hold until answered
        return "esperando", True
    if reg and reg["status"] == "busy":
        return "trabajando", False
    if not reg and (idle < 45 or cpu > 15):
        return "trabajando", False
    return ("esperando" if idle < 1800 else "inactiva " + fmt_age(idle)), False


def live_sessions(procs, index):
    """One entry per running Claude Code process.

    Session id, in order: ~/.claude/sessions/<pid>.json; the CLAUDE_CODE_SESSION_ID its children
    inherited (MCP servers, shells) when that transcript exists; otherwise the newest unclaimed
    transcript of its project written after the process started (/clear and resume start a new
    transcript while children keep the launch id). `aliases` keeps every id seen for the process."""
    claude = [pid for pid, p in procs.items()
              if p["name"] == "claude" and procs.get(p["ppid"], {}).get("name") != "claude" and not p.get("own")]
    dirs = cwds(claude)
    env_ids = {}
    for pid, p in procs.items():
        if p["session"]:
            env_ids.setdefault(p["ppid"], []).append(p["session"])
    known = {e["session"] for e in index.values() if e["tool"] == "claude" and not e["sub"]}
    now = time.time()
    out, claimed, pending = [], set(), []
    for pid in sorted(claude, key=lambda q: -etime_secs(procs[q]["etime"])):
        cdir = procs[pid]["config"] or CLAUDE_DIR
        s = {}
        try:
            s = json.load(open(os.path.join(cdir, "sessions", "%d.json" % pid)))
        except (OSError, ValueError):
            pass
        ids = env_ids.get(pid, [])
        entry = {"pid": pid, "config": cdir, "account": account_of(cdir), "cwd": s.get("cwd") or dirs.get(pid),
                 "startedAt": s.get("startedAt", 0) / 1000 or now - etime_secs(procs[pid]["etime"]),
                 "kind": s.get("kind"), "version": s.get("version"), "registry": registry_state(s, now - etime_secs(procs[pid]["etime"])),
                 "aliases": set(ids) | ({s["sessionId"]} if s.get("sessionId") else set())}
        sid = s.get("sessionId")
        if not sid and ids:
            env_sid = max(set(ids), key=ids.count)
            if env_sid in known:
                sid = env_sid
        entry["sessionId"] = sid
        if sid:
            claimed.add(sid)
        else:
            pending.append(entry)
        out.append(entry)
    for entry in pending:
        cands = []
        if entry["cwd"]:
            for f in glob.glob(os.path.join(project_folder(entry["config"], entry["cwd"]), "*.jsonl")):
                sid = os.path.basename(f)[:-6]
                if sid not in claimed and os.path.getmtime(f) >= entry["startedAt"] - 60:
                    cands.append((os.path.getmtime(f), sid))
        if cands:
            entry["sessionId"] = max(cands)[1]
            claimed.add(entry["sessionId"])
        else:  # opened but never used since launch
            ids = list(entry["aliases"])
            entry["sessionId"] = ids[0] if ids else "?"
        entry["aliases"].add(entry["sessionId"])
    return out


# ---------- plan limits ----------

LIMITS_FILE = os.path.join(STATE, "limits.json")
CLAUDE_BIN_CANDIDATES = [os.path.join(HOME, ".local", "bin", "claude"), "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]


def claude_bin():
    for c in CLAUDE_BIN_CANDIDATES:
        if os.access(c, os.X_OK):
            return c
    out = run(["/bin/zsh", "-l", "-c", "command -v claude"]).strip()
    return out or None


def account_info(cdir, binary):
    """Login, email, org and plan of one account (`claude auth status`, no tokens spent)."""
    env = dict(os.environ, CLAUDE_CONFIG_DIR=cdir)
    try:
        out = subprocess.run([binary, "auth", "status"], capture_output=True, text=True, env=env, timeout=20).stdout
        d = json.loads(out)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {"loggedIn": False}
    return {k: d.get(k) for k in ("loggedIn", "email", "orgName", "subscriptionType", "authMethod")}


def probe_limits(cdir, binary):
    """The plan's real usage windows, from the rate_limit_event of a minimal Haiku request
    (one word, no tools: ~$0.0001 and ~2.5 s). Claude Code does not store them on disk."""
    env = dict(os.environ, CLAUDE_CONFIG_DIR=cdir, MAC_CARE_CHILD="1")
    cmd = [binary, "-p", "ok", "--output-format", "stream-json", "--verbose", "--model", "haiku",
           "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence",
           "--system-prompt", "Reply exactly: ok"]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=60, cwd=STATE,
                             stdin=subprocess.DEVNULL).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    info = None
    for line in out.splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if d.get("type") == "rate_limit_event":
            info = d.get("rate_limit_info")
    return info


# Codex accounts: ~/.codex and ~/.codex-<name> (CODEX_HOME), keys "codex" / "codex-<name>".
CODEX_HOMES = [os.path.join(HOME, ".codex")] + sorted(d for d in glob.glob(os.path.join(HOME, ".codex-*"))
                                                       if os.path.isdir(d))


def codex_key(home):
    base = os.path.basename(home.rstrip("/"))
    return "codex" if base == ".codex" else "codex-" + base[len(".codex-"):]


def codex_bin():
    for c in [os.path.join(HOME, ".local", "bin", "codex"), "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]:
        if os.access(c, os.X_OK):
            return c
    return run(["/bin/zsh", "-l", "-c", "command -v codex"]).strip() or None


def codex_account(home, binary):
    """Email/plan from auth.json (decoding the id_token claims locally, no secrets kept), then a
    minimal `codex exec` to know whether the login really works: `codex login status` keeps saying
    "Logged in" after the refresh token expired. The rollout it writes carries the rate limits."""
    import base64
    info = {"provider": "codex", "loggedIn": False}
    try:
        auth = json.load(open(os.path.join(home, "auth.json")))
    except (OSError, ValueError):
        return info
    tok = (auth.get("tokens") or {}).get("id_token") or ""
    try:
        payload = tok.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        info["email"] = claims.get("email")
        info["subscriptionType"] = (claims.get("https://api.openai.com/auth") or {}).get("chatgpt_plan_type")
    except (IndexError, ValueError):
        pass
    if auth.get("OPENAI_API_KEY"):
        info.update(loggedIn=True, authMethod="api_key")
        return info
    if not binary:
        return info
    env = dict(os.environ, CODEX_HOME=home, MAC_CARE_CHILD="1")
    started = time.time()
    try:
        proc = subprocess.Popen([binary, "exec", "--json", "--skip-git-repo-check", "--ignore-user-config",
                                 "-s", "read-only", "-c", 'model_reasoning_effort="low"', "Reply exactly: ok"],
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                text=True, env=env, cwd=STATE)   # codex exec also reads stdin if it is open
    except OSError:
        info["status"] = "error"
        return info
    import threading
    killer = threading.Timer(90, proc.kill)   # readline blocks; the timer guarantees an end
    killer.start()
    failed = "timeout"
    for line in proc.stdout:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        msg = d.get("message") or (d.get("error") or {}).get("message") or ""
        # an expired login shows up as 401 on the first attempt; codex would retry for ~90 s
        if d.get("type") in ("error", "turn.failed") and ("401" in msg or "unauthorized" in msg.lower()):
            failed = msg
            break
        if d.get("type") == "turn.failed":
            failed = msg
            break
        if d.get("type") == "turn.completed":
            info["loggedIn"] = True
            failed = None
            break
    killer.cancel()
    if proc.poll() is None:
        proc.terminate()
    proc.wait(timeout=10)
    if failed is not None:
        info["status"] = "expired" if ("401" in failed or "unauthorized" in failed.lower()) else "error"
        info["error"] = failed[:200]
        return info
    # rate limits from the newest rollout written by the probe
    rollouts = [f for f in glob.glob(os.path.join(home, "sessions", "**", "*.jsonl"), recursive=True)
                if os.path.getmtime(f) >= started - 5]
    for f in sorted(rollouts, key=os.path.getmtime)[-1:]:
        rl = None
        for line in open(f, errors="replace"):
            if '"rate_limits"' in line:
                try:
                    rl = (json.loads(line).get("payload") or {}).get("rate_limits") or rl
                except ValueError:
                    pass
        windows = {}
        for w in (rl or {}).values():
            if not isinstance(w, dict) or "used_percent" not in w:
                continue
            mins = w.get("window_minutes") or 0
            key = "five_hour" if mins and mins <= 360 else "seven_day"
            resets = w.get("resets_at") or (time.time() + w["resets_in_seconds"] if w.get("resets_in_seconds") else None)
            windows[key] = {"used_pct": round(w["used_percent"]), "resets_at": resets}
        if windows:
            info["windows"] = windows
    info["status"] = "allowed"
    return info


LIMITS_HISTORY = os.path.join(STATE, "limits-history.jsonl")
LIMITS_HURRY = os.path.join(STATE, "limits-hurry")     # accounts about to run out, one per line: monitor.sh reads them sooner
# window: how long it lasts, the stretch its pace is measured over, the least that is enough, and how old
# the last reading can be. The week is measured over a whole day: three busy hours say nothing of the nights
PACE = {"five_hour": (5 * 3600, 40 * 60, 20 * 60, 90 * 60), "seven_day": (7 * 86400, 86400, 18 * 3600, 6 * 3600)}
SOON_FROM = 40          # % used: below it, a burst when the window begins is not a pace


def tail_lines(path, size=65536):
    """The complete lines in the last `size` bytes of a file that only grows."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            start = max(f.tell() - size, 0)
            f.seek(start)
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    return lines[1:] if start else lines


def stops_soon(win, w, minutes, now):
    """Whether at this pace the window runs out within `minutes` (the weekly one, within a day) and well
    before it starts over: running out just before that is nothing to act on."""
    eta = w.get("eta")
    if not minutes or not eta or w["used_pct"] < SOON_FROM:
        return False
    near, spare = (minutes * 60, 15 * 60) if win == "five_hour" else (86400, 6 * 3600)
    return eta - now <= near and (w.get("resets_at") or eta + spare) - eta >= spare


def roomy(accounts, acct):
    """(account, % used) of the one to go on with: same tool, half of both windows free at least."""
    used = [(max(w["used_pct"] for w in b["windows"].values()), n) for n, b in accounts.items()
            if n != acct and b.get("loggedIn") and not b.get("same_as") and b.get("windows")
            and b.get("status") not in ("error", "expired") and b.get("provider") == accounts[acct].get("provider")]
    return min(used)[::-1] if used and min(used)[0] <= 50 else None


def limit_alerts(data, warn, soon=0):
    """[(key, kind, title, text)] for every window that is about to run out (at `warn` %, or within `soon`
    minutes at its pace) or that did. The key names the login's window and its reset time, so each window
    is told once before and once at 100 %, however often it is read; two folders with the same login are
    one alert."""
    out, now = [], time.time()
    accounts = data.get("accounts") or {}
    for acct, a in sorted(accounts.items()):
        if a.get("same_as"):
            continue
        names = [acct] + sorted(n for n, b in accounts.items() if b.get("same_as") == acct)
        who = T("Cuenta %s") % acct if len(names) == 1 else T("Cuentas %s") % T(" y ").join(names)
        for win, label in (("five_hour", T("de 5 horas")), ("seven_day", T("semanal"))):
            w = (a.get("windows") or {}).get(win)
            if not w or w.get("reset"):
                continue
            full, early = w["used_pct"] >= 100, stops_soon(win, w, soon, now)
            if w["used_pct"] < warn and not early:
                continue
            key = re.sub(r"[^A-Za-z0-9_-]", "_", "limit-%s-%s-%d-%d" % (
                acct, win, round((w.get("resets_at") or 0) / 600), 100 if full else warn))
            text = T("Se reinicia %s. ") % fmt_reset(w["resets_at"]) if w.get("resets_at") else ""
            title = T("%s: %s límite %s") % (who, T("llegó al") if full else T("%d%% del") % w["used_pct"], label)
            other = roomy(accounts, acct)
            advice = T("La cuenta %s tiene margen (%d%%). ") % other if other else T("Usa otra cuenta o deja las tareas pesadas para después.")
            if early and not full:
                # the island shows one line of each: the hour, and where to go on, have to fit in it
                title = T("%s: se agota ~%s") % (who, fmt_reset(max(w["eta"], now), short=True))
                text = T("%s: %d%% del límite %s. ") % (who, w["used_pct"], label) + text
            text = advice + text if early and not full and other else text + advice
            out.append((key, "limit-%s-%s" % (acct, win), title, text.strip()))
    return out


def annotate_limits(data):
    """Windows whose reset time already passed show 0 % ("reset"); others get a forecast from the
    readings stored in limits-history.jsonl: the recent pace (% per hour, see PACE) of the same
    window and, if it would hit 100 % before resetting, when ("eta")."""
    now = time.time()
    hist = []
    for line in tail_lines(LIMITS_HISTORY, 131072):
        try:
            hist.append(json.loads(line))
        except ValueError:
            pass
    logins = {}
    for acct, a in sorted((data.get("accounts") or {}).items(), key=lambda x: (x[0] != "personal", x[0])):
        login = (a.get("provider"), a.get("email"), a.get("orgName"))
        a["same_as"] = logins.get(login) if a.get("email") and a.get("loggedIn") else None   # one login in two folders
        if a.get("email") and a.get("loggedIn"):
            logins.setdefault(login, acct)
    for acct, a in (data.get("accounts") or {}).items():
        for key, w in (a.get("windows") or {}).items():
            resets = w.get("resets_at") or 0
            if resets and resets < now:
                w.update(used_pct=0, reset=True, eta=None, pace=None)
                continue
            w["eta"] = w["pace"] = None
            length, stretch, least, fresh = PACE.get(key, PACE["five_hour"])
            pts = [(h["ts"], h["pct"]) for h in hist if h["acct"] == acct and h["win"] == key and h.get("resets") == resets]
            if not pts or now - pts[-1][0] > fresh:
                continue
            if resets and pts[0][0] - (resets - length) > 600:
                pts.insert(0, (resets - length, 0))          # it began with nothing used: the first reading already has a pace
            last = pts[-1][0]
            first = ([p for p in pts if last - p[0] >= stretch] or pts[:1])[-1]
            if last - first[0] >= least:
                pace = (pts[-1][1] - first[1]) / ((last - first[0]) / 3600)
                w["pace"] = round(pace, 1)
                if pace > 0:
                    eta = last + (100 - w["used_pct"]) / pace * 3600
                    w["eta"] = eta if not resets or eta < resets else None
    return data


def hurried(data, now):
    """The accounts to read again soon: their 5-hour window is close to running out, and half an hour between
    readings is enough for it to go from 70 % to 100 % with nobody told."""
    out = []
    for acct, a in sorted((data.get("accounts") or {}).items()):
        w = (a.get("windows") or {}).get("five_hour") or {}
        if not a.get("same_as") and w.get("pace") and w["used_pct"] < 100 and (
                w["used_pct"] >= 70 or (w.get("eta") and w["eta"] - now < 2 * 3600)):
            out.append(acct)
    return out


UNUSED_MAX_AGE = 3 * 3600


def used_since(folder, ts):
    """Whether an account's folder has a transcript written after `ts` (a few ms: dates only)."""
    for sub in ("projects", "sessions"):          # Claude, Codex
        for root, _, files in os.walk(os.path.join(folder, sub)):
            for f in files:
                try:
                    if f.endswith(".jsonl") and os.path.getmtime(os.path.join(root, f)) > ts:
                        return True
                except OSError:
                    pass
    return False


def still_true(folder, old, recent=0):
    """The last reading of an account that nobody has used since: its limits have not moved. Each
    question starts a Node process (~5 s of CPU), so the watchman does not ask again; after 3 hours
    it does, because the same plan can be used from the web or from another computer. Nor does it if the
    reading is under `recent` seconds old."""
    at = (old or {}).get("at") or 0
    return bool(old and old.get("loggedIn") and old.get("status") not in ("error", "expired", None)
                and 0 <= time.time() - at < UNUSED_MAX_AGE and (time.time() - at < recent or not used_since(folder, at)))


def limits_data(max_age=900, refresh=False, serial=False, only_used=False):
    """Plan, login and usage windows for every account; cached `max_age` seconds. `only_used`: the
    accounts nobody has used since their last reading keep it (see still_true), and so do the ones read a
    moment ago when this is an early look at another that is about to run out."""
    try:
        cached = json.load(open(LIMITS_FILE))
    except (OSError, ValueError):
        cached = {}
    if not refresh and cached and time.time() - cached.get("checked", 0) < max_age:
        return annotate_limits(cached)
    binary = claude_bin()
    if not binary:
        return {"checked": time.time(), "error": "claude CLI not found", "accounts": {}}
    import concurrent.futures as cf
    before = cached.get("accounts") or {} if only_used else {}
    every = settings().get("LIMITS_EVERY") or ""
    every = int(every) if every.isdigit() else 1800
    try:
        with open(LIMITS_HURRY) as f:
            hurry = set(f.read().split("\n"))
    except OSError:
        hurry = set()

    def keeps(folder, acct):
        return still_true(folder, before.get(acct), 0 if acct in hurry else every * 0.8)

    def one(cdir):
        acct = account_of(cdir)
        if keeps(cdir, acct):
            return acct, before[acct]
        info = account_info(cdir, binary)
        info["provider"] = "claude"
        if info.get("loggedIn"):
            rl = probe_limits(cdir, binary) or {}
            if not rl:
                info["status"] = "error"   # logged in on paper, but the request failed
            windows = {k: {"used_pct": round(v.get("utilization", 0) * 100),
                           "resets_at": v.get("resetsAt")}
                       for k, v in (rl.get("unifiedWindows") or {}).items()}
            info.update({"status": rl.get("status"), "windows": windows,
                         "using_overage": rl.get("isUsingOverage")})
        info["at"] = time.time()
        return acct, info

    cbin = codex_bin()

    def one_codex(home):
        acct = codex_key(home)
        if keeps(home, acct):
            return acct, before[acct]
        return acct, dict(codex_account(home, cbin), at=time.time())

    with cf.ThreadPoolExecutor(max_workers=1 if serial else len(CONFIG_DIRS) + len(CODEX_HOMES)) as pool:
        claude_jobs = pool.map(one, CONFIG_DIRS)
        codex_jobs = pool.map(one_codex, [h for h in CODEX_HOMES if os.path.exists(os.path.join(h, "auth.json"))])
        accounts = dict(claude_jobs)
        accounts.update(dict(codex_jobs))
    data = {"checked": time.time(), "accounts": accounts}
    os.makedirs(STATE, exist_ok=True)
    with open(LIMITS_HISTORY, "a") as h:
        for acct, a in accounts.items():
            for key, w in ({} if a is before.get(acct) else a.get("windows") or {}).items():
                h.write(json.dumps({"ts": data["checked"], "acct": acct, "win": key, "pct": w["used_pct"],
                                    "resets": w.get("resets_at")}) + "\n")
    save_json(LIMITS_FILE, data)
    annotate_limits(data)
    names = hurried(data, time.time())
    if names:
        with open(LIMITS_HURRY, "w") as f:
            f.write("\n".join(names))
    elif os.path.exists(LIMITS_HURRY):
        os.remove(LIMITS_HURRY)
    return data


def cached_limits():
    try:
        return annotate_limits(json.load(open(LIMITS_FILE)))
    except (OSError, ValueError):
        return {}


def fmt_reset(ts, short=False):
    if not ts:
        return "?"
    d = dt.datetime.fromtimestamp(ts)
    today = dt.date.today()
    if d.date() == today:
        return d.strftime("%H:%M") if short else T("hoy %s") % d.strftime("%H:%M")
    days = [T("lun"), T("mar"), T("mié"), T("jue"), T("vie"), T("sáb"), T("dom")]
    return "%s %d %s" % (days[d.weekday()], d.day, d.strftime("%H:%M"))


def cmd_limits(refresh, as_json, serial=False, alerts=None, soon=0):
    data = limits_data(refresh=refresh, serial=serial, only_used=alerts is not None)      # alerts: the watchman
    if alerts is not None:
        for row in limit_alerts(data, alerts, soon):
            print("\t".join(" ".join(c.split()) for c in row))
        return
    if as_json:
        print(json.dumps(data, indent=2))
        return
    age = int(time.time() - data.get("checked", 0))
    print(T("\033[1mLímites del plan por cuenta\033[0m (consultado hace %s)\n") % fmt_age(age))
    if data.get("error"):
        print("  " + data["error"])
    for acct, a in sorted(data.get("accounts", {}).items()):
        head = "%s — %s, %s (%s)" % (acct, a.get("email") or "?", a.get("orgName") or "", a.get("subscriptionType") or "?")
        if not a.get("loggedIn"):
            how = "codex login" if a.get("provider") == "codex" else "claude auth login"
            why = T("sesión vencida") if a.get("status") == "expired" else T("sin sesión")
            print(T("  %s (%s): %s — inicia sesión con `%s` o desde la app") % (acct, a.get("email") or "?", why, how))
            continue
        print("  \033[1m%s\033[0m" % head)
        for key, label in (("five_hour", T("5 horas")), ("seven_day", T("semana"))):
            w = (a.get("windows") or {}).get(key)
            if not w:
                continue
            pct = w["used_pct"]
            color = "\033[31m" if pct >= 90 else ("\033[33m" if pct >= 70 else "\033[32m")
            bar = "█" * (pct // 5) + "░" * (20 - pct // 5)
            extra = ""
            if w.get("reset"):
                extra = T("  (ya se reinició)")
            elif w.get("eta"):
                extra = T("  · a este ritmo llegas al límite %s") % fmt_reset(w["eta"])
            print(T("    %-8s %s%s %3d%%\033[0m  se reinicia %s%s") % (label, color, bar, pct, fmt_reset(w["resets_at"]), extra))


# ---------- formatting ----------

def status_text(status):
    """A session's status to show: what the code compares is always the Spanish one."""
    return T("inactiva") + status[len("inactiva"):] if status.startswith("inactiva") else T(status)


def fmt_disk(mb):
    """Disk sizes as Finder and the app say them: GB of 1000 MB (memory is in GB of 1024)."""
    mb = mb * 1.048576
    return "%.1f GB" % (mb / 1000) if mb >= 1000 else "%d MB" % round(mb)


def fmt_mem(mb):
    return "%.1f GB" % (mb / 1024) if mb >= 1024 else "%d MB" % mb


def fmt_tok(n):
    return "%.1f M" % (n / 1e6) if n >= 1e6 else ("%d K" % (n / 1e3) if n >= 1e3 else str(int(n)))


def fmt_age(secs):
    if secs < 3600:
        return "%d min" % (secs // 60)
    if secs < 86400:
        return "%d h" % (secs // 3600)
    return "%d d %d h" % (secs // 86400, secs % 86400 // 3600)


def session_usage(index, sid, tool="claude"):
    tokens, usd, ctx, last, cwd, msgs = 0, 0.0, 0, 0, None, 0
    transcript, model, model_hour = None, None, -1
    for path, e in index.items():
        if e["tool"] != tool or e["session"] != sid:
            continue
        for key, t in e["buckets"].items():
            hour, m = key.split("|", 1)
            usd += cost(t, m) if tool == "claude" else 0
            tokens += t[0] + t[1] + t[2] + t[3] + t[4]
            msgs += t[5]
            if int(hour) > model_hour:
                model, model_hour = m.partition("#")[0], int(hour)
        if not e["sub"]:
            ctx, cwd = e["ctx"] or ctx, e["cwd"] or cwd
            transcript = path
        last = max(last, e["last_ts"])
    return {"tokens": tokens, "usd": usd, "ctx": ctx, "last_ts": last, "cwd": cwd, "messages": msgs,
            "transcript": transcript, "model": model}


def window(index, hours, tool="claude", account=None):
    """Use in the last N hours. Buckets are whole hours, so the first one counts in proportion."""
    since, part = divmod((time.time() - hours * 3600) / 3600, 1)
    since = int(since)
    tokens, usd, msgs = 0.0, 0.0, 0.0
    for e in index.values():
        if e["tool"] != tool or (account and e.get("account") != account):
            continue
        for key, t in e["buckets"].items():
            h, model = key.split("|", 1)
            if int(h) >= since:
                w = 1 - part if int(h) == since else 1
                tokens += (t[0] + t[1] + t[2] + t[3] + t[4]) * w
                usd += cost(t, model) * w if tool == "claude" else 0
                msgs += t[5] * w
    return {"tokens": round(tokens), "usd": usd, "messages": round(msgs)}


# ---------- commands ----------

def live_data(procs=None, index=None):
    """Live sessions, orphans and usage windows (the --json payload)."""
    procs = processes() if procs is None else procs
    index = load_index() if index is None else index
    now = time.time()
    sessions, live_ids = [], set()
    live = live_sessions(procs, index)
    owned = set()
    for s in live:
        owned |= descendants(s["pid"], procs) | {s["pid"]}
    for s in live:
        pid, sid = s["pid"], s["sessionId"]
        p = procs[pid]
        live_ids |= s["aliases"]
        # children by process tree, plus detached processes that carry this session id
        kids = descendants(pid, procs) | {q for q, v in procs.items()
                                          if v["session"] in s["aliases"] and q not in owned
                                          and ".app/Contents/" not in v["path"]}   # GUI apps opened via `open`
        kids.discard(pid)
        kid_mem = sum(procs[k]["mem"] for k in kids)
        kid_cpu = sum(procs[k]["cpu"] for k in kids)
        names = {}
        for k in kids:
            names[procs[k]["name"]] = names.get(procs[k]["name"], 0) + 1
        u = session_usage(index, sid)
        reg = s.get("registry")
        idle = max(0, now - max(u["last_ts"] or s["startedAt"], (reg or {}).get("since") or 0))
        status, needs_input = session_status(reg, idle, p["cpu"], p["stopped"])
        if p.get("remote") and not p["stopped"]:
            status, needs_input = "control remoto", False
        kid_detail = sorted(({"pid": k, "name": procs[k].get("label", procs[k]["name"]), "mem_mb": round(procs[k]["mem"]),
                              "cpu": procs[k]["cpu"], "start": procs[k]["start"]} for k in kids), key=lambda x: -x["mem_mb"])
        parent = procs.get(p["ppid"], {}).get("name", "").lstrip("-")
        sessions.append({
            # in a terminal (parent is a shell): SIGSTOP would hand the terminal back to the shell
            "interactive": parent in ("zsh", "bash", "fish", "sh", "login", "tmux"),
            "provider": "claude", "pids": [pid] + sorted(kids), "transcript": u["transcript"], "model": u["model"],
            "cwd": s.get("cwd") or u["cwd"], "children_detail": kid_detail[:8],
            "pid": pid, "session": sid, "account": s["account"], "project": project_name(s.get("cwd") or u["cwd"]),
            "kind": "remote-control" if p.get("remote") else s.get("kind"), "version": s.get("version"),
            "age_s": int(now - s["startedAt"]), "idle_s": int(idle),
            "status": status, "needs_input": needs_input, "waiting_for": reg["for"] if needs_input else None,
            "mem_mb": round(p["mem"]), "cpu": p["cpu"],
            "children": len(kids), "children_mem_mb": round(kid_mem), "children_cpu": kid_cpu,
            "children_top": sorted(names.items(), key=lambda x: -x[1])[:3],
            "tokens": u["tokens"], "usd": round(u["usd"], 2), "context_tokens": u["ctx"],
        })
    # Codex sessions: `codex` processes (not their own children), matched to the newest rollout
    # written in the same folder after the process started
    codex_pids = [q for q, v in procs.items() if v["name"] == "codex" and procs.get(v["ppid"], {}).get("name") != "codex"
                  and not v.get("own")]
    codex_dirs = cwds(codex_pids)
    claimed = set()
    for pid in sorted(codex_pids, key=lambda q: etime_secs(procs[q]["etime"])):
        p = procs[pid]
        started = now - etime_secs(p["etime"])
        cwd = codex_dirs.get(pid)
        cands = [(e["last_ts"], e["session"]) for e in index.values()
                 if e["tool"] == "codex" and e.get("cwd") == cwd and e["last_ts"] >= started - 60 and e["session"] not in claimed]
        sid = max(cands)[1] if cands else "codex-%d" % pid
        claimed.add(sid)
        u = session_usage(index, sid, tool="codex")
        kids = descendants(pid, procs)
        idle = now - (u["last_ts"] or started)
        status, _ = session_status(None, idle, p["cpu"], p["stopped"])
        kid_detail = sorted(({"pid": k, "name": procs[k]["name"], "mem_mb": round(procs[k]["mem"]),
                              "cpu": procs[k]["cpu"], "start": procs[k]["start"]} for k in kids), key=lambda x: -x["mem_mb"])
        sessions.append({
            "interactive": procs.get(p["ppid"], {}).get("name", "").lstrip("-") in ("zsh", "bash", "fish", "sh", "login", "tmux"),
            "provider": "codex", "pids": [pid] + sorted(kids), "transcript": u["transcript"], "model": u["model"],
            "cwd": cwd, "children_detail": kid_detail[:8],
            "pid": pid, "session": sid, "account": "codex", "project": project_name(cwd),
            "kind": None, "version": None, "age_s": int(now - started), "idle_s": int(idle), "status": status,
            "needs_input": False, "waiting_for": None, "mem_mb": round(p["mem"]), "cpu": p["cpu"], "children": len(kids),
            "children_mem_mb": round(sum(procs[k]["mem"] for k in kids)), "children_cpu": sum(procs[k]["cpu"] for k in kids),
            "children_top": [], "tokens": u["tokens"], "usd": 0.0, "context_tokens": 0,
        })
        owned |= kids | {pid}

    # processes launched by sessions that are no longer running
    # (GUI apps opened with `open` inherit the env too; they are not leftovers)
    orphans = {}
    for pid, p in procs.items():
        sid = p["session"]
        if sid and sid not in live_ids and pid not in owned and p["name"] != "claude" \
                and ".app/Contents/" not in p["path"]:
            orphans.setdefault(sid, []).append(pid)
    orphan_dirs = cwds([v[0] for v in orphans.values()])
    orphan_list = []
    for sid, pids in orphans.items():
        u = session_usage(index, sid)
        orphan_list.append({
            "session": sid, "project": project_name(u["cwd"] or orphan_dirs.get(pids[0])),
            "pids": sorted(pids), "starts": {str(q): procs[q]["start"] for q in pids},
            "mem_mb": round(sum(procs[q]["mem"] for q in pids)),
            "cpu": sum(procs[q]["cpu"] for q in pids),
            "names": sorted({procs[q]["name"] for q in pids}),
            "oldest": max((procs[q]["etime"] for q in pids), key=len),
        })
    sessions.sort(key=lambda x: -(x["mem_mb"] + x["children_mem_mb"]))
    orphan_list.sort(key=lambda x: -x["mem_mb"])
    windows = {"5h": window(index, 5), "24h": window(index, 24), "7d": window(index, 24 * 7)}
    accounts = {account_of(d): {"5h": window(index, 5, account=account_of(d)),
                                "24h": window(index, 24, account=account_of(d)),
                                "7d": window(index, 24 * 7, account=account_of(d))} for d in CONFIG_DIRS}
    codex = {"24h": window(index, 24, "codex"), "7d": window(index, 24 * 7, "codex")}
    data = {"sessions": sessions, "orphans": orphan_list, "claude": windows, "accounts": accounts, "codex": codex,
            "limits": cached_limits(),
            "generated": dt.datetime.now().isoformat(timespec="seconds")}
    return data


def cmd_live(as_json):
    data = live_data()
    if as_json:
        print(json.dumps(data, indent=2))
        return
    sessions, orphan_list = data["sessions"], data["orphans"]
    windows, accounts, codex = data["claude"], data["accounts"], data["codex"]
    tot_mem = sum(s["mem_mb"] + s["children_mem_mb"] for s in sessions)
    width = shutil.get_terminal_size((120, 40)).columns
    print(T("\033[1mAgentes de IA en vivo\033[0m — %d sesiones de Claude Code, %s de RAM en total\n")
          % (len(sessions), fmt_mem(tot_mem)))

    def lanzo(s):
        if not s["children"]:
            return "—"
        return "%s (%d: %s)" % (fmt_mem(s["children_mem_mb"]), s["children"],
                                ",".join(n for n, _ in s["children_top"][:2]))

    # (header, width, right-aligned, value, priority: lower survives longer on narrow terminals)
    cols = [
        (T("Sesión"), 8, False, lambda s: s["session"][:8], 3),
        (T("Cuenta"), 8, False, lambda s: s["account"], 0),
        (T("Proyecto"), 26, False, lambda s: s["project"], 0),
        (T("Estado"), 13, False, lambda s: status_text(s["status"]), 0),
        (T("Edad"), 8, True, lambda s: fmt_age(s["age_s"]), 4),
        ("RAM", 7, True, lambda s: fmt_mem(s["mem_mb"] + s["children_mem_mb"]), 0),
        (T("Lanzó"), 22, False, lanzo, 5),
        ("CPU", 5, True, lambda s: "%.0f%%" % (s["cpu"] + s["children_cpu"]), 1),
        ("Tokens", 7, True, lambda s: fmt_tok(s["tokens"]), 2),
        (T("Costo*"), 8, True, lambda s: "$%.2f" % s["usd"], 0),
        ("Ctx", 6, True, lambda s: fmt_tok(s["context_tokens"]), 1),
    ]
    while sum(c[1] + 1 for c in cols) > width and max(c[4] for c in cols) > 0:
        drop = max(cols, key=lambda c: c[4])
        cols.remove(drop)
    cell = lambda text, w, right: (text[:w].rjust(w) if right else text[:w].ljust(w))
    print("\033[1m" + " ".join(cell(c[0], c[1], c[2]) for c in cols) + "\033[0m")
    for s in sessions:
        color = "\033[32m" if s["status"] == "trabajando" else ("\033[33m" if s["status"].startswith("inactiva") else "")
        row = []
        for c in cols:
            text = cell(c[3](s), c[1], c[2])
            row.append(color + text + "\033[0m" if c[0] == T("Estado") else text)
        print(" ".join(row))
    if orphan_list:
        print(T("\n\033[1;33mProcesos que dejaron sesiones ya cerradas\033[0m"))
        for o in orphan_list:
            print(textwrap.fill(T("%s · %s · %s · desde %s · pids %s (%s)") % (
                o["session"][:8], o["project"], fmt_mem(o["mem_mb"]), o["oldest"],
                " ".join(map(str, o["pids"][:6])), ", ".join(o["names"][:4])),
                width, initial_indent="  ", subsequent_indent="    "))
    w = windows
    print(T("\n\033[1mGasto de Claude (equivalente API)*\033[0m"))
    print("  %-10s %10s %10s %10s" % ("", "5 h", "24 h", T("7 días")))
    print("  %-10s %10s %10s %10s" % ("total", "$%.2f" % w["5h"]["usd"], "$%.2f" % w["24h"]["usd"], "$%.2f" % w["7d"]["usd"]))
    for a, v in sorted(accounts.items(), key=lambda x: -x[1]["7d"]["usd"]):
        print("  %-10s %10s %10s %10s" % (a, "$%.2f" % v["5h"]["usd"], "$%.2f" % v["24h"]["usd"], "$%.2f" % v["7d"]["usd"]))
    if codex["7d"]["tokens"]:
        print(T("  Codex: %s tokens en 24 h, %s en 7 días") % (fmt_tok(codex["24h"]["tokens"]), fmt_tok(codex["7d"]["tokens"])))
    lim = data.get("limits", {}).get("accounts", {})
    if lim:
        print(T("\n\033[1mLímites del plan\033[0m (mac-care limits --refresh para actualizar)"))
        for acct, a in sorted(lim.items()):
            ws = a.get("windows") or {}
            parts = ["%s %d%%" % (lbl, ws[k]["used_pct"]) for k, lbl in (("five_hour", "5 h"), ("seven_day", T("semana"))) if k in ws]
            if parts:
                warn = " \033[31m⚠\033[0m" if any(ws[k]["used_pct"] >= 90 for k in ws) else ""
                print("  %-10s %s%s" % (acct, " · ".join(parts), warn))
    print("\n" + textwrap.fill(T("* Lo que costaría a precio de la API. Con suscripción no es lo que pagas: sirve para "
                              "comparar sesiones y cuentas. Los límites del plan son por cuenta y por ventanas de 5 h."), width))


def empty_use():
    return {"tokens": 0, "usd": 0.0, "messages": 0, "cache_read": 0, "input_all": 0}


def usage_data(days, index=None):
    """Tokens and API-equivalent cost by day, account, project and model, for today and the days-1
    days before it: whole days, and the ones without use are there with zeros."""
    index = load_index() if index is None else index
    today = dt.date.today()
    all_days = [today - dt.timedelta(days=n) for n in range(max(days, 1) - 1, -1, -1)]
    since = int(dt.datetime.combine(all_days[0], dt.time()).timestamp() // 3600)
    by_project, by_model, by_account, codex_day = {}, {}, {}, {}
    by_day = {d.strftime("%Y-%m-%d"): empty_use() for d in all_days}
    estimated, unpriced = set(), set()
    day_account, project_account = {}, {}   # {day: {account: usd}}, {project: {account: usd}}
    for e in index.values():
        proj = project_name(e["cwd"]) if e["tool"] == "claude" else "codex"
        for key, t in e["buckets"].items():
            h, model = key.split("|", 1)
            if int(h) < since:
                continue
            day = dt.datetime.fromtimestamp(int(h) * 3600).strftime("%Y-%m-%d")
            tok = t[0] + t[1] + t[2] + t[3] + t[4]
            if e["tool"] == "codex":
                codex_day[day] = codex_day.get(day, 0) + tok
                continue
            usd = cost(t, model)
            price = price_for(model)
            if price is None or price["estimated"]:
                (unpriced if price is None else estimated).add(model.replace("#", " "))
            acct = e.get("account", "?")
            day_account.setdefault(day, {})[acct] = day_account.get(day, {}).get(acct, 0) + usd
            project_account.setdefault(proj, {})[acct] = project_account.get(proj, {}).get(acct, 0) + usd
            for table, k in ((by_day, day), (by_project, proj), (by_model, model.partition("#")[0]), (by_account, e.get("account", "?"))):
                r = table.setdefault(k, empty_use())
                r["tokens"] += tok
                r["usd"] += usd
                r["messages"] += t[5]
                r["cache_read"] += t[2]
                r["input_all"] += t[0] + t[2] + t[3] + t[4]
    data = {"days": days, "by_day": by_day, "by_account": by_account, "by_project": by_project,
            "by_model": by_model, "codex_by_day": codex_day,
            "day_account": day_account, "project_account": project_account,
            "estimated_models": sorted(estimated), "unpriced_models": sorted(unpriced)}
    return data


def cmd_usage(days, as_json):
    data = usage_data(days)
    if as_json:
        print(json.dumps(data, indent=2))
        return
    by_day, by_account, by_project, by_model, codex_day = (
        data["by_day"], data["by_account"], data["by_project"], data["by_model"], data["codex_by_day"])

    def table(title, rows, sort_key):
        print("\n\033[1m%s\033[0m" % title)
        print("  %-38s %10s %10s %8s %10s" % ("", T("Costo*"), "Tokens", T("Msj"), T("Caché")))
        for k, r in sorted(rows.items(), key=sort_key):
            hit = 100.0 * r["cache_read"] / r["input_all"] if r["input_all"] else 0
            print("  %-38.38s %10s %10s %8d %9.0f%%" % (k, "$%.2f" % r["usd"], fmt_tok(r["tokens"]), r["messages"], hit))

    total = sum(r["usd"] for r in by_day.values())
    print(T("\033[1m## Uso de Claude Code — últimos %d días: $%.2f equivalentes API*\033[0m") % (days, total))
    table(T("Por día"), by_day, lambda x: x[0])
    table(T("Por cuenta"), by_account, lambda x: -x[1]["usd"])
    table(T("Por proyecto"), by_project, lambda x: -x[1]["usd"])
    table(T("Por modelo"), by_model, lambda x: -x[1]["usd"])
    if codex_day:
        print(T("\n\033[1mCodex (tokens)\033[0m  ") + " · ".join(
            "%s %s" % (d[5:], fmt_tok(v)) for d, v in sorted(codex_day.items())))
    if data["estimated_models"] or data["unpriced_models"]:
        print(T("\nSin precio propio en pricing.json: %s") % ", ".join(
            [T("%s (≈ su familia)") % m for m in data["estimated_models"]] + [T("%s (cuenta $0)") % m for m in data["unpriced_models"]]))
    print(T("\n* Precio de la API (pricing.json). \"Caché\" = parte de la entrada servida desde caché (más alto = más barato)."))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", nargs="?", default="live", choices=["live", "usage", "limits"])
    ap.add_argument("--refresh", action="store_true", help="limits: ask the API now instead of the cache")
    ap.add_argument("--serial", action="store_true", help="limits: one account at a time (memory under pressure)")
    ap.add_argument("--alerts", type=int, metavar="PCT", help="limits: print the windows at PCT %% or more, for the watchman")
    ap.add_argument("--soon", type=int, default=0, metavar="MIN", help="limits --alerts: also the windows that run out within MIN minutes at their pace")
    ap.add_argument("--days", type=int, default=7)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    if a.command == "usage":
        cmd_usage(a.days, a.json)
    elif a.command == "limits":
        cmd_limits(a.refresh, a.json, a.serial, a.alerts, a.soon)
    else:
        cmd_live(a.json)


if __name__ == "__main__":
    sys.exit(main())
