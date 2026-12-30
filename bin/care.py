#!/usr/bin/env python3
"""Smart Care: one weekly pass that cleans what regenerates by itself and writes a report.

  care.py [--no-clean] [--json]   run now
  care.py latest [--json]         show the latest report

The watchman (monitor.sh) runs it by itself every CARE_EVERY_DAYS days, during the day and only
while memory is calm. Reports: ~/Library/Application Support/mac-care/reports/<date>.{json,md}.
Cleaning is limited to `clean.sh all-safe` (caches, Xcode, package caches, stale builds,
installers); everything else is only reported, never deleted.
"""
import argparse
import datetime as dt
import glob
import json
import os
import re
import subprocess
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402
import explore  # noqa: E402
import mcp_server as mcp  # noqa: E402
import security  # noqa: E402

REPORTS = os.path.join(agents.STATE, "reports")


def free_gb():
    st = os.statvfs("/System/Volumes/Data")
    return round(st.f_bavail * st.f_frsize / 1073741824, 1)


def _projects(proj):
    t = proj["totals"]
    return {"total": len(proj["projects"]),
            "unused": [p["name"] for p in proj["projects"] if p["class"] == "unused"],
            "regenerable_idle_mb": t["dormant"]["regenerable_mb"] + t["unused"]["regenerable_mb"]}


def _dbs(dbs):
    all_dbs = dbs["postgres"]["databases"]
    test = [d for d in all_dbs if d["test_like"]]
    return {"postgres_total": len(all_dbs), "test_like": len(test), "test_like_mb": round(sum(d["size_mb"] for d in test)),
            "unused": [d["name"] for d in all_dbs if d["class"] == "unused"]}


def step(name, fn, errors):
    try:
        return fn()
    except Exception as e:  # one failing part must not lose the whole report
        errors.append("%s: %s" % (name, e))
        return None


def run_care(clean=True):
    """One run at a time, whoever starts it (the watchman, the app, the terminal)."""
    import fcntl
    os.makedirs(agents.STATE, exist_ok=True)
    lock = open(os.path.join(agents.STATE, "care.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return {"error": T("ya hay una revisión de Smart Care en marcha")}
    try:
        open(os.path.join(agents.STATE, "care-attempt"), "w").close()   # the watchman won't retry for a week
        return _run_care(clean)
    finally:
        lock.close()


def _run_care(clean):
    started = time.time()
    errors = []
    report = {"date": dt.datetime.now().isoformat(timespec="minutes"), "disk_before_gb": free_gb()}

    if clean:
        out = subprocess.run([os.path.join(BIN, "clean.sh"), "all-safe"], capture_output=True, text=True,
                             stdin=subprocess.DEVNULL, env=dict(os.environ, MC_LANG="es")).stdout      # read below
        m = re.search(r"Liberado: ([\d.,]+) (KB|MB|GB)", out.replace(",", "."))
        report["freed_mb"] = round(float(m.group(1)) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[m.group(2)]) if m else 0
    report["disk_after_gb"] = free_gb()

    report["health"] = step("health", lambda: mcp.t_mac_health({}), errors)
    report["top_apps"] = step("apps", lambda: mcp.t_top_apps({"limit": 5}), errors)

    live = step("agents", agents.live_data, errors) or {"sessions": [], "orphans": [], "accounts": {}}
    sleeping = [s for s in live["sessions"] if s["status"].startswith("inactiva") and s["idle_s"] > 3 * 3600 and not s.get("needs_input")]
    report["ai"] = {
        "sessions": len(live["sessions"]),
        "sleeping": [{"project": s["project"], "account": s["account"], "idle_h": s["idle_s"] // 3600,
                      "mem_mb": s["mem_mb"] + s["children_mem_mb"]} for s in sleeping],
        "orphans": [{"project": o["project"], "mem_mb": o["mem_mb"], "names": o["names"][:3]} for o in live["orphans"]],
        "spend_7d": {a: round(v["7d"]["usd"], 2) for a, v in live.get("accounts", {}).items()},
    }
    limits = step("limits", lambda: agents.limits_data(max_age=3600), errors) or {}
    report["limits"] = {a: {k: w["used_pct"] for k, w in (v.get("windows") or {}).items()} | {"ok": v.get("loggedIn") is not False}
                        for a, v in (limits.get("accounts") or {}).items()}

    def summarize(name, fn):
        try:
            fn()
        except Exception as e:  # a changed shape must not lose the report
            errors.append("%s: %s" % (name, e))

    proj = step("projects", explore.projects_data, errors)
    if proj:
        summarize("projects", lambda: report.__setitem__("projects", _projects(proj)))
    dbs = step("dbs", explore.dbs_data, errors)
    if dbs and dbs.get("postgres"):
        summarize("dbs", lambda: report.__setitem__("databases", _dbs(dbs)))
    dock = step("docker", explore.docker_data, errors)
    if dock and dock.get("running"):
        summarize("docker", lambda: report.__setitem__("docker", dict(dock["reclaimable"], disk_mb=dock.get("disk_mb"))))

    sec = step("security", security.audit, errors)
    if sec:
        report["security"] = {"counts": sec["counts"],
                              "top": [f["title"] for f in sec["findings"] if f["severity"] == "high"][:8]}

    import advice
    report["advice"] = [("%s: %s" % (a["title"], a["text"])) + (" (%s)" % a["impact"] if a.get("impact") else "")
                        for a in (step("advice", lambda: advice.items(live), errors) or [])]

    since = time.time() - 7 * 86400
    resets = [f for f in glob.glob("/Library/Logs/DiagnosticReports/ResetCounter-*.diag") if os.path.getmtime(f) >= since]
    report["crashes_7d"] = len(resets)
    report["errors"] = errors
    report["seconds"] = round(time.time() - started)

    os.makedirs(REPORTS, exist_ok=True)
    stem = os.path.join(REPORTS, dt.datetime.now().strftime("%Y-%m-%d-%H%M"))
    with open(stem + ".json.tmp", "w") as f:
        json.dump(report, f, indent=1, ensure_ascii=False)
    os.replace(stem + ".json.tmp", stem + ".json")
    try:
        open(stem + ".md", "w").write(markdown(report))
    except Exception as e:
        agents.log("smart care: markdown report failed: %s" % e)
    return report


def headline(r):
    parts = []
    if r.get("freed_mb"):
        parts.append(T("liberé %s") % agents.fmt_mem(r["freed_mb"]))
    sleeping = len(r.get("ai", {}).get("sleeping", []))
    if sleeping:
        parts.append(T("%d sesiones de IA dormidas") % sleeping)
    high = r.get("security", {}).get("counts", {}).get("high", 0)
    if high:
        parts.append(T("%d riesgos de seguridad") % high)
    unused = len(r.get("projects", {}).get("unused", []))
    if unused:
        parts.append(T("%d proyectos sin uso este año") % unused)
    return ", ".join(parts) or T("todo en orden")


def markdown(r):
    m = agents.fmt_mem
    lines = [T("# Smart Care — %s") % r["date"].replace("T", " "), "", T("**Resumen:** %s.") % headline(r), ""]
    lines += [T("## Disco"), T("- Libre antes: %s GB · después: %s GB%s") % (
        r["disk_before_gb"], r["disk_after_gb"], T(" · liberado: %s") % m(r["freed_mb"]) if "freed_mb" in r else ""), ""]
    h = r.get("health") or {}
    if h:
        lines += [T("## Salud"), T("- Memoria: presión %s, %s en uso de %d GB · swap %s MB") % (
            {"normal": T("normal"), "warning": T("alta"), "critical": T("crítica")}.get(h["memory"]["pressure"], h["memory"]["pressure"]),
            m(h["memory"].get("used_mb") or 0), h["memory"]["ram_gb"], int((h.get("swap_mb") or {}).get("used", 0))),
            T("- Reinicios por bloqueo en 7 días: %d") % r.get("crashes_7d", 0), ""]
    ai = r.get("ai") or {}
    lines += ["## IA", T("- Sesiones abiertas: %d") % ai.get("sessions", 0)]
    for s in ai.get("sleeping", []):
        lines.append(T("- Dormida: %s (%s) hace %d h, %s") % (s["project"], s["account"], s["idle_h"], m(s["mem_mb"])))
    for a, usd in sorted(ai.get("spend_7d", {}).items(), key=lambda x: -x[1]):
        lim = r.get("limits", {}).get(a, {})
        lines.append(T("- Cuenta %s: $%.0f en 7 días (equivalente API)%s") % (
            a, usd, T(", semana al %d%%") % lim["seven_day"] if "seven_day" in lim else ""))
    lines.append("")
    p = r.get("projects")
    if p:
        lines += [T("## Proyectos"), T("- %d repos; %d sin uso este año; %s regenerables en repos dormidos") % (
            p["total"], len(p["unused"]), m(p["regenerable_idle_mb"]))]
        lines += ["  - %s" % n for n in p["unused"]] + [""]
    d = r.get("databases")
    if d:
        lines += [T("## Bases de datos"), T("- Postgres: %d bases, %d de prueba/worktree (%s)") % (
            d["postgres_total"], d["test_like"], m(d["test_like_mb"])), ""]
    s = r.get("security")
    if s:
        c = s["counts"]
        lines += [T("## Seguridad"), T("- %d alto · %d medio · %d bajo") % (c["high"], c["medium"], c["low"])]
        lines += ["- %s" % t for t in s["top"]] + [""]
    if r.get("advice"):
        lines += [T("## Recomendaciones")] + ["%d. %s" % (i + 1, a.replace("\n", "\n   ")) for i, a in enumerate(r["advice"])] + [""]
    if r.get("errors"):
        lines += [T("## Errores"), *["- %s" % e for e in r["errors"]]]
    return "\n".join(lines) + "\n"


def latest():
    files = sorted(glob.glob(os.path.join(REPORTS, "*.json")))
    return json.load(open(files[-1])) if files else None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", nargs="?", default="run", choices=["run", "latest"])
    ap.add_argument("--no-clean", action="store_true")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    r = latest() if a.what == "latest" else run_care(clean=not a.no_clean)
    if r is None:
        print(T("Todavía no hay informes. Corre: mac-care care"))
        return
    if a.json:
        print(json.dumps(r, indent=1, ensure_ascii=False))
    else:
        print(markdown(r))
    if a.what == "run":
        agents.notify(T("Smart Care listo"), headline(r).capitalize(), "", "care", "info")


if __name__ == "__main__":
    main()
