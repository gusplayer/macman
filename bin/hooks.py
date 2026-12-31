#!/usr/bin/env python3
"""The hook that lets the island answer Claude Code: puts it in an account's settings.json and takes it out.

  hooks.py status --dir <account folder> [--dir …]    what each settings.json has, and the exact text to add
  hooks.py install --dir <account folder>
  hooks.py uninstall --dir <account folder>

Only on the user's order (a switch in Settings, one per account). It is the user's file and Claude Code
writes it too, so: no other setting changes, nor their order; a file that cannot be read for certain is
left alone; there is a copy beside it while the hook is installed; it is read again right before writing,
and replaced in one step. Always answers in JSON.
"""
import json
import os
import re
import stat
import sys
import tempfile

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402

EVENT = "PermissionRequest"
# The same tools as AskLink in the app. "Monitor" by its name: caught by "Bash" alone, an "allow" does nothing
MATCHER = "AskUserQuestion|Bash|Monitor|Edit|Write|NotebookEdit|WebFetch"
COMMAND = os.path.join(os.path.expanduser("~"), "Library", "Application Support", "mac-care", "answer", "macman-answer")
BACKUP = "settings.json.macman-backup"
TRIES = 5


class Refused(Exception):
    """Something in the file is not as expected: it is not touched."""


def group():
    # "args", even empty: the program runs directly, without a shell
    return {"matcher": MATCHER, "hooks": [{"type": "command", "command": COMMAND, "args": [], "timeout": 300}]}


def no_constant(name):
    raise ValueError(name)               # NaN, Infinity: Claude Code would not read them


def unique(pairs):
    d = dict(pairs)
    if len(d) != len(pairs):
        raise Refused(T("settings.json tiene una clave repetida: arréglalo y vuelve a intentarlo."))
    return d


def parse(raw):
    try:
        d = json.loads(raw.decode("utf-8"), object_pairs_hook=unique, parse_constant=no_constant)
    except ValueError:
        raise Refused(T("settings.json no es un JSON válido: arréglalo y vuelve a intentarlo."))
    hooks = d.get("hooks", {}) if isinstance(d, dict) else None
    if not isinstance(hooks, dict) or not isinstance(hooks.get(EVENT, []), list):
        raise Refused(T("settings.json no tiene la forma que espero: no lo toqué."))
    return d


def handlers(d):
    for g in d.get("hooks", {}).get(EVENT, []):
        for h in (g.get("hooks") if isinstance(g, dict) and isinstance(g.get("hooks"), list) else []):
            yield h


def ours(h):
    c = h.get("command") if isinstance(h, dict) else None
    return isinstance(c, str) and (c == COMMAND or os.path.isabs(c) and os.path.realpath(c) == os.path.realpath(COMMAND))


def without(d):
    """The same settings without our handler, nor what is left empty because of it."""
    groups, out = d.get("hooks", {}).get(EVENT, []), []
    for g in groups:
        l = g.get("hooks") if isinstance(g, dict) else None
        if isinstance(l, list) and any(ours(h) for h in l):
            left = [h for h in l if not ours(h)]
            if left:
                out.append(dict(g, hooks=left))
        else:
            out.append(g)
    if len(out) == len(groups) and out == groups:
        return d
    hooks = dict(d["hooks"])
    hooks[EVENT] = out
    if not out:
        del hooks[EVENT]
    new = dict(d, hooks=hooks)
    if not hooks:
        del new["hooks"]
    return new


def with_ours(d):
    if group() in d.get("hooks", {}).get(EVENT, []):
        return d
    d = without(d)                       # one from an older version of Macman
    hooks = dict(d.get("hooks", {}))
    hooks[EVENT] = hooks.get(EVENT, []) + [group()]
    return dict(d, hooks=hooks)


def render(d, old, raw):
    """As the file was written: byte for byte the same if a program wrote it, as Claude Code does."""
    text = raw.decode("utf-8")
    end = text[len(text.rstrip()):]
    m = re.search(r"\n([ \t]+)\S", text)
    styles = [{"indent": m.group(1) if m else 2}, {"separators": (",", ":")}, {}]
    try:
        style = next((s for s in styles if json.dumps(old, ensure_ascii=False, allow_nan=False, **s) + end == text), styles[0])
        out = json.dumps(d, ensure_ascii=False, allow_nan=False, **style)      # 1e999 comes as infinity
        if json.loads(out) != d:
            raise ValueError
        return (out + end).encode("utf-8")
    except ValueError:                   # half a character or a number out of range, for example
        raise Refused(T("settings.json no tiene la forma que espero: no lo toqué."))


def read(path):
    if not os.path.isfile(path):         # a folder, or a link to nothing
        raise Refused(T("Esta cuenta no tiene settings.json."))
    with open(path, "rb") as f:
        return f.read()


def beside(path, data, like):
    """A new file in the same folder, with the permissions of `like`, to take the place of `path` in one step."""
    fd, tmp = tempfile.mkstemp(prefix=".macman-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, stat.S_IMODE(os.stat(like).st_mode))
        return tmp
    except BaseException:
        os.unlink(tmp)
        raise


def before(folder, now):
    """The file as it was, byte for byte, if putting our hook in it gives exactly what there is now; else None."""
    try:
        raw = read(os.path.join(folder, BACKUP))
        d = parse(raw)
        # the copy made when bringing an older hook up to date has that one in it
        return raw if render(with_ours(d), d, raw) == now and not any(ours(h) for h in handlers(d)) else None
    except (Refused, OSError):
        return None


def change(folder, how, backup=False):
    path = os.path.realpath(os.path.join(folder, "settings.json"))     # a link stays a link: its target is what changes
    for _ in range(TRIES):
        raw = read(path)
        old = parse(raw)
        new = how(old)
        if new is old:
            return
        data = (None if backup else before(folder, raw)) or render(new, old, raw)
        if backup:
            copy = os.path.join(folder, BACKUP)
            os.replace(beside(copy, raw, path), copy)
        tmp = beside(path, data, path)
        if read(path) != raw:            # Claude Code wrote it meanwhile: start again from what it has now
            os.unlink(tmp)
            continue
        os.replace(tmp, path)
        return
    raise Refused(T("Otro programa está escribiendo settings.json: inténtalo otra vez."))


def install(folder):
    change(folder, with_ours, backup=True)


def uninstall(folder):
    if os.path.lexists(os.path.join(folder, "settings.json")):
        change(folder, without)
    # the copy from before is not put back: it would undo what changed since
    try:
        os.unlink(os.path.join(folder, BACKUP))
    except OSError:
        pass


def status(folder):
    out = {"dir": folder, "installed": False}
    try:
        d = parse(read(os.path.join(folder, "settings.json")))
        out["installed"] = any(ours(h) for h in handlers(d))
        out["others"] = sum(not ours(h) for h in handlers(d))      # their answers wait for ours, and ours for theirs
        out["disabled"] = d.get("disableAllHooks") is True
    except Refused as e:
        out["error"] = str(e)
    except OSError as e:
        out["error"] = e.strerror
    return out


def main(argv):
    cmd, folders = (argv[0] if argv else ""), [b for a, b in zip(argv[1:], argv[2:]) if a == "--dir"]
    if cmd not in ("status", "install", "uninstall") or len(argv) != 1 + 2 * len(folders) or (cmd != "status" and len(folders) != 1) \
            or not all(os.path.isabs(f) for f in folders):
        print(__doc__)
        return 2
    if cmd == "status":
        print(json.dumps({"text": json.dumps({"hooks": {EVENT: [group()]}}, ensure_ascii=False, indent=2), "accounts": [status(f) for f in folders]}, ensure_ascii=False))
        return 0
    try:
        (install if cmd == "install" else uninstall)(folders[0])
        print(json.dumps({"ok": True}))
        return 0
    except Refused as e:
        error = str(e)
    except OSError as e:
        error = e.strerror or str(e)
    print(json.dumps({"ok": False, "error": error}, ensure_ascii=False))
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
