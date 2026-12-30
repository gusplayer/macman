#!/usr/bin/env python3
"""Recommendations as objects: title, plain-language text, impact, severity and one action.

  advice.py [--json]

Each item's action is something the app (and the assistant) can run or open:
  close-idle          close Claude sessions asleep for 3+ h (confirmation sheet)
  stop  {pids}        stop processes left running (confirmation)
  clean {categories}  safe cleanup preview
  open  {section}     open a module of the app
  setting {where}     a change the user makes in another app/settings (we explain where)
  ask                 the assistant guides it step by step
"""
import glob
import json
import os
import plistlib
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402
import sysinfo  # noqa: E402

CONFIG = {}


def config():
    """CLAUDE_SESSIONS_WARN and friends from config.sh (KEY=value lines)."""
    if not CONFIG:
        CONFIG.update({k: int(v) for k, v in agents.settings().items() if v.isdigit()})   # user overrides included
    return CONFIG


def brew_services(folders=None):
    """Homebrew services that start with the Mac, read from their launchd files (`brew services list`
    said the same for ~0.7 s of CPU on every full snapshot)."""
    out = set()
    for folder in folders or (os.path.join(agents.HOME, "Library", "LaunchAgents"), "/Library/LaunchDaemons"):
        for f in glob.glob(os.path.join(folder, "homebrew.mxcl.*.plist")):
            try:
                with open(f, "rb") as fh:
                    d = plistlib.load(fh)
            except (OSError, ValueError, plistlib.InvalidFileException):
                continue
            if d.get("RunAtLoad") or d.get("KeepAlive"):
                out.add(os.path.basename(f)[len("homebrew.mxcl."):-len(".plist")])
    return sorted(out)


def gb(mb):
    return agents.fmt_mem(mb)


def items(live=None, apps=None, health=None):
    import mcp_server as mcp
    cfg = config()
    out = []

    def add(id, severity, title, text, impact=None, action=None, **args):
        out.append({"id": id, "severity": severity, "title": title, "text": text, "impact": impact,
                    "action": action, "args": args})

    # "is None": an empty list of apps or sessions is a valid answer, not a missing one
    health = mcp.t_mac_health({}) if health is None else health
    live = agents.live_data() if live is None else live
    apps = mcp.t_top_apps({"limit": 20}) if apps is None else apps
    ram = health["memory"]["ram_gb"]
    disk = health["disk_gb"]["free"]
    swap = health.get("swap_mb") or {}
    sessions = live["sessions"]

    settings = agents.settings()
    th = sysinfo.thresholds(settings)
    if disk < th["disk_warn_gb"]:
        add("disk", "high" if disk < th["disk_crit_gb"] else "medium", T("Queda poco espacio en el disco"),
            T("Tienes %d GB libres. Por debajo de %d GB el Mac no puede usar el disco como memoria extra y puede congelarse.") % (round(disk * 1.0737), round(th["disk_crit_gb"] * 1.0737)),   # as Finder and the app say it
            impact=T("evita bloqueos"), action="clean", categories=["caches", "xcode", "pkg", "builds", "installers"])

    sleeping = [s for s in sessions if s.get("provider") == "claude" and s["status"].startswith("inactiva") and
                s["idle_s"] > 3 * 3600 and not s.get("needs_input")]
    if sleeping:
        mb = sum(s["mem_mb"] + s["children_mem_mb"] for s in sleeping)
        add("sleeping", "medium" if health["memory"]["pressure"] != "normal" else "low",
            T("%d sesiones de IA dormidas ocupan memoria") % len(sleeping),
            T("Llevan más de 3 horas sin usarse: %s. Cerrarlas no pierde nada; se pueden retomar después.") % ", ".join(
                "%s (%s)" % (s["project"].split("/")[-1], s["status"].replace("inactiva ", "")) for s in sleeping[:4]),
            impact=T("libera %s") % gb(mb), action="close-idle")

    if len(sessions) > cfg.get("CLAUDE_SESSIONS_WARN", 8):
        mb = sum(s["mem_mb"] + s["children_mem_mb"] for s in sessions)
        add("many-sessions", "low", T("Muchas sesiones de IA abiertas a la vez"),
            T("Hay %d sesiones usando %s con todo lo que abrieron. Con %d GB de memoria, más de %d a la vez junto al navegador hace que el Mac vaya lento.") % (
                len(sessions), gb(mb), ram, cfg.get("CLAUDE_SESSIONS_WARN", 8)),
            action="open", section="Sesiones de IA")

    long_ctx = [s for s in sessions if s.get("context_tokens", 0) > 500000]
    if long_ctx:
        add("long-context", "low", T("Conversaciones de IA muy largas"),
            T("%s: cada mensaje relee toda la conversación, así que tarda y gasta más. Escribe /compact en esa sesión para resumirla, o empieza una nueva.") %
            ", ".join(s["project"].split("/")[-1] for s in long_ctx[:3]), action="ask")

    for o in live.get("orphans", []):
        add("orphans-" + o["session"][:8], "low", T("Programas abandonados en %s") % o["project"].split("/")[-1],
            T("Una sesión de IA ya cerrada dejó corriendo %s.") % ", ".join(o["names"][:3]),
            impact=T("libera %s") % gb(o["mem_mb"]), action="stop", pids=o["pids"], starts=o.get("starts", {}), mb=o["mem_mb"])

    for a in apps:
        if a["app"] in ("Brave Browser", "Google Chrome", "Arc", "Microsoft Edge") and a["memory_mb"] > 3072:
            add("browser", "low", T("%s usa mucha memoria") % a["app"],
                T("%s en %d procesos (cada pestaña y extensión es uno). Activa el ahorro de memoria: Ajustes → Rendimiento → Memory Saver, y cierra pestañas que no uses.") % (
                    gb(a["memory_mb"]), a["processes"]), impact=T("hasta %s") % gb(a["memory_mb"] // 2), action="setting", where=a["app"])
        if a["app"] == "VM (Docker / Claude Desktop)" and a["memory_mb"] > 3072:
            add("docker-vm", "low", T("Docker reserva mucha memoria"),
                T("Su máquina virtual usa %s. Si solo corres bases de datos pequeñas, bájala a 4 GB en Docker Desktop → Settings → Resources, y ciérralo cuando no lo uses.") % gb(a["memory_mb"]),
                impact=T("hasta %s") % gb(a["memory_mb"] - 4096), action="setting", where="Docker Desktop")
        if a["app"] == "Tailwind watcher" and a["cpu_pct"] > 100:
            add("tailwind-poll", "medium", T("Un vigilador de estilos (Tailwind) consume mucho procesador"),
                T("Está revisando archivos sin parar (modo «poll»). Arráncalo sin esa opción."), action="ask")

    level = (health.get("levels") or {}).get("swap") or sysinfo.swap_level(swap.get("used") or 0, ram, disk, th)
    if level != "ok":
        add("swap", "medium", T("El Mac está usando mucho disco como memoria"),
            T("Ya usa %s del disco como memoria extra: lo que tienes abierto no cabe en %d GB. Cierra apps o reinicia.") % (
                gb(swap["used"]), ram), action="open", section="Rendimiento")

    up_days = health.get("uptime_hours", 0) / 24
    if up_days >= 3:
        add("restart", "low", T("Hace %d días que no reinicias") % up_days,
            T("Reiniciar libera memoria acumulada y aplica actualizaciones pendientes."), action="setting", where=T("Menú  → Reiniciar"))

    services = brew_services()
    if services:
        add("brew-services", "low", T("Servicios que arrancan solos: %s") % ", ".join(services),
            T("Se encienden con el Mac aunque no los uses. Apágalos cuando no los necesites."), action="ask")

    order = {"high": 0, "medium": 1, "low": 2}
    out.sort(key=lambda x: order[x["severity"]])
    return out


def main():
    data = items()
    if "--json" in sys.argv:
        print(json.dumps(data, indent=1, ensure_ascii=False))
        return
    print(T("\033[1mRecomendaciones\033[0m (%s)") % time.strftime("%Y-%m-%d %H:%M"))
    if not data:
        print(T("Todo en orden."))
    for i, a in enumerate(data, 1):
        print("\n%d. \033[1m%s\033[0m%s" % (i, a["title"], "  — " + a["impact"] if a["impact"] else ""))
        print("   " + a["text"])


if __name__ == "__main__":
    main()
