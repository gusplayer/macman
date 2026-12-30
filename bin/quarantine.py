#!/usr/bin/env python3
"""Quarantine: what Macman moved aside instead of deleting (installers, project dependencies).

  quarantine.py list [--json]       batches with size, items and when they expire
  quarantine.py restore <batch>     put everything back where it was (skips paths that exist again)
  quarantine.py purge [<batch>|--expired]   delete for good (all, one batch, or older than 7 days)
"""
import json
import os
import shutil
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402

ROOT = os.path.join(agents.STATE, "quarantine")
KEEP_DAYS = 7


def batches():
    out = []
    for b in sorted(os.listdir(ROOT)) if os.path.isdir(ROOT) else []:
        man = os.path.join(ROOT, b, "manifest.jsonl")
        items = []
        if os.path.exists(man):
            for line in open(man):
                try:
                    it = json.loads(line)
                except ValueError:
                    continue
                if os.path.exists(it["stored"]):
                    items.append(it)
        created = os.path.getmtime(os.path.join(ROOT, b))
        out.append({"batch": b, "created": created, "expires": created + KEEP_DAYS * 86400,
                    "items": [{"orig": i["orig"], "mb": round(i["kb"] / 1024)} for i in items],
                    "mb": round(sum(i["kb"] for i in items) / 1024)})
    return out


def restore(batch):
    man = os.path.join(ROOT, batch, "manifest.jsonl")
    done, skipped = [], []
    for line in open(man):
        it = json.loads(line)
        if not os.path.exists(it["stored"]):
            continue
        if os.path.exists(it["orig"]):
            skipped.append(it["orig"])
            continue
        os.makedirs(os.path.dirname(it["orig"]), exist_ok=True)
        shutil.move(it["stored"], it["orig"])
        done.append(it["orig"])
    if not any(os.path.exists(json.loads(l)["stored"]) for l in open(man)):
        shutil.rmtree(os.path.join(ROOT, batch), ignore_errors=True)
    return {"restored": done, "skipped": skipped}


def purge(which=None):
    freed = 0
    for b in batches():
        if which == "--expired" and b["expires"] > time.time():
            continue
        if which not in (None, "--expired") and b["batch"] != which:
            continue
        freed += b["mb"]
        shutil.rmtree(os.path.join(ROOT, b["batch"]), ignore_errors=True)
    return {"freed_mb": freed}


def main():
    args = [a for a in sys.argv[1:] if a != "--json"]
    cmd = args[0] if args else "list"
    if cmd == "list":
        data = batches()
        if "--json" in sys.argv:
            print(json.dumps(data, indent=1, ensure_ascii=False))
        elif not data:
            print(T("La cuarentena está vacía."))
        else:
            for b in data:
                print(T("%s  %8s  %d elementos  se borra del todo %s") % (b["batch"], agents.fmt_mem(b["mb"]), len(b["items"]),
                      time.strftime("%d/%m %H:%M", time.localtime(b["expires"]))))
    elif cmd == "restore":
        print(json.dumps(restore(sys.argv[2]), ensure_ascii=False))
    elif cmd == "purge":
        print(json.dumps(purge(sys.argv[2] if len(sys.argv) > 2 else None)))
    else:
        print(T("uso: quarantine.py [list [--json] | restore <lote> | purge [lote | --expired]]"))
        sys.exit(2)


if __name__ == "__main__":
    main()
