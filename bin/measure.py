#!/usr/bin/env python3
"""Size of the code folders in a single pass (what took three `du` over the same files).

  measure.py <root…>    JSON {"roots": {root: KB}, "repos": {path: {"total_kb", "regen_kb"}}}

It counts blocks on disk, as `du` does, and a file with several hard links once (once per repo for
the repos, once per root for the roots). A few processes share the work. Regenerable folders are looked for down to 5 levels inside
a repo and not inside hidden folders, except .claude (where agents keep their worktrees). It runs
as its own process: a few million `lstat` in the app's helper would block its other answers.
"""
import concurrent.futures as cf
import contextlib
import json
import os
import stat
import sys

REGENERABLE = ("node_modules", ".next", ".turbo", "dist", "build", "Pods", "target", ".venv", "venv", ".gradle")
REPO_DEPTH = 4       # how deep inside a root a repo is looked for
REGEN_DEPTH = 4


WORKERS = 4


def is_repo(path):
    return os.path.lexists(os.path.join(path, ".git"))


def walk(unit):
    """(512-byte blocks of files with one name, {inode: blocks} of hard-linked ones, {repo: [total, regen]})
    below a folder, itself included. unit = (path, depth inside the root)."""
    start, start_depth = unit
    total, links, repos = 0, {}, {}
    try:
        total += os.lstat(start).st_blocks
    except OSError:
        return total, links, repos
    # (folder, depth from the root or from the repo, repo it is in, in a regenerable folder?, still looking?)
    name = os.path.basename(start)
    look = start_depth == 0 or not (name.startswith(".") or name in REGENERABLE)
    stack = [(start, start_depth, None, False, look)]
    while stack:
        path, depth, repo, regen, looking = stack.pop()
        try:
            with os.scandir(path) as it:
                entries = list(it)
        except OSError:
            continue
        if repo is None and looking and any(e.name == ".git" for e in entries):
            try:
                own = os.lstat(path).st_blocks
            except OSError:
                own = 0
            repo, depth = {"total": own, "regen": 0, "links": set()}, 0
            repos[path] = repo
        for e in entries:
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            name, isdir = e.name, stat.S_ISDIR(st.st_mode)
            hidden = name.startswith(".")
            sub_regen = regen or (isdir and repo is not None and looking and name in REGENERABLE)
            key = "%d:%d" % (st.st_dev, st.st_ino) if st.st_nlink > 1 and not isdir else None
            if key:
                links[key] = st.st_blocks
            else:
                total += st.st_blocks
            if repo is not None and (key is None or key not in repo["links"]):
                repo["total"] += st.st_blocks
                if sub_regen:
                    repo["regen"] += st.st_blocks
                if key:
                    repo["links"].add(key)
            if isdir:
                if repo is None:
                    look = looking and depth < REPO_DEPTH and not hidden and name not in REGENERABLE
                else:
                    look = looking and not sub_regen and depth < REGEN_DEPTH and (not hidden or name == ".claude")
                stack.append((e.path, depth + 1, repo, sub_regen, look))
    return total, links, {p: (r["total"], r["regen"]) for p, r in repos.items()}


def split(root):
    """Pieces of a root for the workers: its repos and folders, two levels down. Also the blocks of
    what is left in between (the opened folders themselves and their loose files)."""
    units, own, links = [], 0, {}

    def open_folder(path, depth):
        nonlocal own
        name = os.path.basename(path)
        if is_repo(path) or depth == 2 or (depth and (name.startswith(".") or name in REGENERABLE)):
            units.append((path, depth))
            return
        try:
            own += os.lstat(path).st_blocks
            with os.scandir(path) as it:
                entries = list(it)
        except OSError:
            return
        for e in entries:
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISDIR(st.st_mode):
                open_folder(e.path, depth + 1)
            elif st.st_nlink > 1:
                links["%d:%d" % (st.st_dev, st.st_ino)] = st.st_blocks
            else:
                own += st.st_blocks

    open_folder(root, 0)
    return units, own, links


def measure(roots, workers=WORKERS):
    out = {"roots": {}, "repos": {}}
    with cf.ProcessPoolExecutor(max_workers=workers) if workers > 1 else contextlib.nullcontext() as pool:
        for root in roots:
            units, total, links = split(root)
            for t, l, repos in (pool.map if pool else map)(walk, units):
                total += t
                links.update(l)
                out["repos"].update({p: {"total_kb": r[0] // 2, "regen_kb": r[1] // 2} for p, r in repos.items()})
            out["roots"][root] = (total + sum(links.values())) // 2
    return out


if __name__ == "__main__":
    json.dump(measure(sys.argv[1:]), sys.stdout)
