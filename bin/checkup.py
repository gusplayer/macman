#!/usr/bin/env python3
"""The scan: what to improve on this Mac, worst first, each with the action that solves it.

  checkup.py [--json]

It only looks (~10 s): the health of now, a dry run of the safe cleanup, the security audit, projects
nobody uses and unexpected restarts, all at the same time. Items have the shape of advice.py. The
weekly Smart Care (care.py) is the one that also cleans and keeps a report.
"""
import concurrent.futures as cf
import glob
import json
import os
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402

DIAG = "/Library/Logs/DiagnosticReports"
ORDER = {"high": 0, "medium": 1, "low": 2}
PARTS = {"now": T("memoria y sesiones"), "plan": T("espacio que se puede liberar"), "security": T("seguridad"), "projects": T("proyectos"), "crashes": T("reinicios")}


def item(id, severity, title, text, impact=None, action=None, **args):
    return {"id": id, "severity": severity, "title": title, "text": text, "impact": impact, "action": action, "args": args}


def plural(n, one, many):
    return "1 " + one if n == 1 else "%d %s" % (n, many)


def _now():
    import advice
    import mcp_server as mcp
    health = mcp.t_mac_health({})
    return {"advice": advice.items(agents.live_data(), mcp.t_top_apps({"limit": 20}), health), "health": health}


def _plan():
    import snapshot
    return snapshot.clean_preview()


def _security():
    import security
    return security.audit()


def _projects():
    import explore
    return explore.projects_data()


def crashes(days=7, folder=DIAG):
    since = time.time() - days * 86400
    return sum(1 for f in glob.glob(os.path.join(folder, "ResetCounter-*.diag")) if os.path.getmtime(f) >= since)


def build(now=None, plan=None, security=None, projects=None, crashes=None):
    """The parts put together; None: that part could not be read. Pure: tested without a Mac."""
    out, good = [], []
    advice = list((now or {}).get("advice") or [])
    safe = plan["mb"] if plan else None

    # programs left running, one by one in advice.py: here, one item
    orphans = [a for a in advice if a["id"].startswith("orphans-")]
    if len(orphans) > 1:
        pids = [p for a in orphans for p in a["args"].get("pids") or []]
        starts = {k: v for a in orphans for k, v in (a["args"].get("starts") or {}).items()}
        names = sorted({a["title"].split(T(" en "), 1)[-1] for a in orphans})
        mb = sum(a["args"].get("mb") or 0 for a in orphans)
        advice = [a for a in advice if a not in orphans]
        advice.append(item("orphans", "low", T("Programas abandonados de %d sesiones ya cerradas") % len(orphans),
                           T("Siguen corriendo sin que nadie los use, en %s.") % ", ".join(names),
                           impact=T("libera %s") % agents.fmt_mem(mb) if mb else None, action="stop", pids=pids, starts=starts))
    if any(a["id"] == "sleeping" for a in advice):       # closing those is what helps with "many sessions"
        advice = [a for a in advice if a["id"] != "many-sessions"]

    disk = next((a for a in advice if a["id"] == "disk"), None)
    if disk and safe is not None:
        if safe >= 500:
            disk["impact"] = T("libera %s") % agents.fmt_disk(safe)
        else:
            disk.update(impact=None, action="open", args={"section": "Espacio"})
            disk["text"] += T(" La limpieza segura ya no libera casi nada: mira qué ocupa más.")
    elif not disk and safe is not None and safe >= 2048:
        advice.append(item("clean", "low", T("Hay archivos que se pueden borrar sin perder nada"),
                           T("Cachés, instaladores y compilaciones que se vuelven a crear solos."), impact=T("libera %s") % agents.fmt_disk(safe), action="clean"))
    out += advice

    if security:
        high = [f for f in security["findings"] if f["severity"] == "high"]
        medium = security["counts"].get("medium", 0)
        if high:
            groups = {}                                  # "Secretos subidos a git: a", "…: b" → once, with both
            for f in high:
                what, _, where = f["title"].partition(": ")
                groups.setdefault(what, []).append(where)
            text = " ".join("%s%s%s." % (w, ": " + ", ".join(l[:3]) if l[0] else "", T(" y %d más") % (len(l) - 3) if len(l) > 3 else "") for w, l in groups.items())
            out.append(item("security", "high", plural(len(high), T("aviso de seguridad importante"), T("avisos de seguridad importantes")), text,
                            action="open", section="Protección"))
        elif medium:
            out.append(item("security", "low", plural(medium, T("mejora de seguridad posible"), T("mejoras de seguridad posibles")),
                            T("Nada urgente. Cada una explica qué hacer."), action="open", section="Protección"))
        else:
            good.append(T("Seguridad sin avisos"))

    if projects:
        t = projects["totals"]
        mb = t["dormant"]["regenerable_mb"] + t["unused"]["regenerable_mb"]
        if mb >= 1024:
            out.append(item("projects", "low", T("Proyectos parados que guardan dependencias"),
                            T("Lo que ocupan node_modules y compilaciones de proyectos que no tocas. Tu código no se borra: se vuelven a instalar si los abres."),
                            impact=T("hasta %s") % agents.fmt_disk(mb), action="open", section="Proyectos y datos"))

    if crashes:
        out.append(item("crashes", "high", T("El Mac se reinició solo %s en 7 días") % (T("una vez") if crashes == 1 else T("%d veces") % crashes),
                        T("Suele pasar cuando se acaban a la vez la memoria y el disco."), action="ask"))
    elif crashes == 0:
        good.append(T("Sin reinicios inesperados"))
    if now:
        ids = {a["id"] for a in advice}
        if "disk" not in ids:
            good.append(T("Espacio suficiente en el disco"))
        if now["health"]["memory"]["pressure"] == "normal" and "swap" not in ids:
            good.append(T("Memoria sin presión"))
    out.sort(key=lambda x: ORDER[x["severity"]])
    return {"items": out, "good": good, "plan": plan}


def scan():
    started = time.time()
    jobs = {"now": _now, "plan": _plan, "security": _security, "projects": _projects, "crashes": crashes}
    parts, missing = {}, []
    with cf.ThreadPoolExecutor(max_workers=len(jobs)) as pool:
        for name, job in {n: pool.submit(f) for n, f in jobs.items()}.items():
            try:
                parts[name] = job.result()
            except Exception as e:  # one part that fails must not lose the rest: it is told instead
                agents.log("checkup %s: %s: %s" % (name, type(e).__name__, e))
                missing.append(PARTS[name])
    return dict(build(**parts), missing=missing, seconds=round(time.time() - started, 1))


def main():
    r = scan()
    if "--json" in sys.argv:
        print(json.dumps(r, indent=1, ensure_ascii=False))
        return
    n = len(r["items"])
    print(T("\033[1mEscaneo\033[0m: %s (%s s, no cambió nada)") % (plural(n, T("cosa que mejorar"), T("cosas que mejorar")) if n else T("todo en orden"), r["seconds"]))
    for i, a in enumerate(r["items"], 1):
        mark = {"high": "\033[31m●\033[0m", "medium": "\033[33m●\033[0m", "low": "○"}[a["severity"]]
        print("\n%s %d. \033[1m%s\033[0m%s\n     %s" % (mark, i, a["title"], "  — " + a["impact"] if a["impact"] else "", a["text"]))
    if r["good"]:
        print(T("\nBien: %s.") % ", ".join(r["good"]).lower())
    if r["missing"]:
        print(T("No pude revisar: %s.") % ", ".join(r["missing"]))


if __name__ == "__main__":
    main()
