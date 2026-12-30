#!/usr/bin/env python3
"""Espacio: what uses the disk, by category, and how to free each one (read-only).

  space.py [--json] [--refresh]

Sizes come from `du` on known places and one pass over the code folders (measure.py). They are
cached for 6 h: the app gets the old ones at once ("stale", "refreshing") while a separate process
measures again; the first time takes a couple of minutes. Every category
says what kind of data it is — regenerable (can be deleted safely, rebuilt by its tool), apps,
your data (only you can decide), system — and how to free it (a mac-care action, a setting, or a
question for the assistant).
"""
import argparse
import concurrent.futures as cf
import fcntl
import glob
import json
import os
import plistlib
import subprocess
import sys
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import LANG, T  # noqa: E402
import agents  # noqa: E402

HOME = os.path.expanduser("~")
CACHE = os.path.join(agents.STATE, "space-cache.json")
MAX_AGE = 6 * 3600
CACHE_VERSION = 3   # bump when the shape of space_data changes

# (key, label, kind, paths, how to free, action)
#   kind: regenerable | apps | data | dev-data | system
#   action: a clean.sh category, "ask" (the assistant explains / guides), or None
CATEGORIES = [
    ("caches", T("Cachés de apps"), T("regenerable"), ["~/Library/Caches"],
     T("Las apps las vuelven a crear solas. Se borran con Liberar espacio."), "caches"),
    ("xcode", T("Xcode y simuladores"), "dev-data",   # mostly iOS runtimes: only DerivedData is regenerable
     ["~/Library/Developer/Xcode/DerivedData", "~/Library/Developer/Xcode/iOS DeviceSupport",
      "~/Library/Developer/CoreSimulator", "/Library/Developer/CoreSimulator/Volumes"],
     T("Compilaciones y datos de simuladores. DerivedData se borra con Liberar espacio; los simuladores, con su permiso."), "xcode"),
    ("pkg", T("Cachés de paquetes (npm, pnpm, Gradle…)"), T("regenerable"),
     ["~/.npm", "~/Library/pnpm", "~/.bun/install", "~/.gradle", "~/.cache"],
     T("Descargas de librerías que se vuelven a bajar cuando hacen falta."), "pkg"),
    ("dev-deps", T("Dependencias y compilaciones de proyectos"), T("regenerable"), ["@devregen"],
     T("node_modules, .next, builds… de tus proyectos. Los de proyectos sin uso se pueden borrar: se recuperan con install."), "deps"),
    ("dev-code", T("Código de tus proyectos"), "dev-data", ["@devcode"],
     T("Tu código y repositorios. Los proyectos sin uso este año se pueden archivar."), "ask"),
    ("android", T("Android (SDK y emuladores)"), "dev-data", ["~/Library/Android", "~/.android"],
     T("Emuladores y versiones del SDK. Borra los emuladores que no uses desde Android Studio."), "ask"),
    ("docker", T("Docker"), "dev-data", ["~/Library/Containers/com.docker.docker"],
     T("Imágenes, contenedores y volúmenes. Revisa Explorar → Docker para ver qué sobra."), "ask"),
    ("databases", T("Bases de datos locales"), "dev-data", [agents.BREW + "/var"],
     T("Postgres y otras bases de Homebrew. Muchas son de prueba: revisa Explorar → Bases de datos."), "ask"),
    ("homebrew", T("Herramientas de Homebrew"), T("apps"), [agents.BREW + "/Cellar", agents.BREW + "/Caskroom", agents.BREW + "/share"],
     T("Programas de línea de comandos. `brew cleanup` quita versiones viejas."), "pkg"),
    ("ai", T("Historial de agentes de IA"), "data", ["~/.claude", "~/.claude-*", "~/.codex"],
     T("Conversaciones guardadas de Claude y Codex. Ocupan poco; borrarlas pierde la opción de retomarlas."), None),
    (T("apps"), T("Aplicaciones"), T("apps"), ["/Applications", "~/Applications"],
     T("Apps instaladas. Desinstala las que no uses (Macman borra también sus restos)."), "ask"),
    ("app-data", T("Datos de apps"), "data", ["~/Library/Application Support", "~/Library/Containers", "~/Library/Group Containers"],
     T("Lo que guardan las apps (navegadores, Slack, Notion…). Se libera desinstalando apps o limpiando dentro de cada una."), "ask"),
    ("photos", T("Fotos"), "data", ["~/Pictures"],
     T("Tu fototeca. Activa \"Optimizar almacenamiento\" en Fotos → Ajustes → iCloud para dejar los originales en la nube."), None),
    ("downloads", T("Descargas"), "data", ["~/Downloads"],
     T("Archivos descargados. Los instaladores (.dmg, .pkg) se borran con Liberar espacio; el resto revísalo tú."), "installers"),
    ("documents", T("Documentos, Escritorio y Música/Videos"), "data", ["~/Documents", "~/Desktop", "~/Movies", "~/Music"],
     T("Tus archivos. Solo tú decides qué sobra."), None),
    ("mail", T("Correo y mensajes"), "data", ["~/Library/Mail", "~/Library/Messages"],
     T("Adjuntos de Mail y Mensajes. Se reducen desde cada app (Mensajes → Ajustes → guardar mensajes 1 año)."), None),
    ("trash", T("Papelera"), "data", ["~/.Trash"], T("Vacíala desde el Dock."), None),
]
KINDS = {"regenerable": T("regenerable"), "apps": T("apps"), "data": T("tus datos"), "dev-data": T("datos de dev"), "system": T("sistema"),
         "swap": T("memoria"), "unmeasured": T("sin medir")}


def du_kb(path):
    try:
        out = subprocess.run(["du", "-sk", path], capture_output=True, text=True, timeout=600, stdin=subprocess.DEVNULL).stdout
        return int(out.split()[0])
    except (OSError, subprocess.TimeoutExpired, ValueError, IndexError):
        return 0


def volumes_mb():
    """{"macos", "swap"} in MB, from the volumes that share the disk with the user's data; {} if
    diskutil does not answer. Both are exact and need no permission."""
    try:
        out = subprocess.run(["/usr/sbin/diskutil", "apfs", "list", "-plist"], capture_output=True, timeout=30,
                             stdin=subprocess.DEVNULL).stdout
        return split_volumes(plistlib.loads(out)["Containers"], os.stat("/System/Volumes/Data").st_dev)
    except (OSError, subprocess.TimeoutExpired, KeyError, TypeError, ValueError, plistlib.InvalidFileException):
        return {}


def split_volumes(containers, data_dev=None):
    """The container with the startup disk: the one with a Data and a System volume (an external
    disk with macOS has them too: then, the one mounted at /System/Volumes/Data)."""
    def dev(v):
        try:
            return os.stat("/dev/" + v["DeviceIdentifier"]).st_rdev
        except (OSError, KeyError):
            return None

    boot = [c for c in containers if {"Data", "System"} <= {r for v in c["Volumes"] for r in v.get("Roles", [])}]
    mine = [c for c in boot if data_dev is not None and any(dev(v) == data_dev for v in c["Volumes"])]
    if not boot:
        return {}
    size = {"macos": 0, "swap": 0}
    for v in (mine or boot)[0]["Volumes"]:
        roles = set(v.get("Roles", []))
        if "VM" in roles:
            size["swap"] += v["CapacityInUse"] // 1048576
        elif roles & {"System", "Preboot", "Recovery", "Update"}:
            size["macos"] += v["CapacityInUse"] // 1048576
    return size


def dev_split(started):
    """Size of the code folders split into regenerable folders vs the rest (code)."""
    import explore
    sizes = explore.refresh_sizes(started)
    proj = explore.projects_data()
    regen = sum(r["regen_kb"] for r in sizes["repos"].values()) // 1024
    total = sum(sizes["roots"].values()) // 1024
    unused = [p for p in proj["projects"] if p["class"] in ("unused", "dormant")]
    return regen, max(total - regen, 0), {
        "idle_regenerable_mb": sum(p["regenerable_mb"] for p in unused),
        "idle_projects": len(unused)}


def space_data(refresh=False):
    """The report. `refresh` waits for new numbers; otherwise, in the app's helper, old ones are
    returned at once with "stale" and "refreshing" while another process measures."""
    cache = agents.load_json(CACHE, {})
    data = cache.get("data") if cache.get("v") == CACHE_VERSION else None
    if data and not refresh:
        # measured without Full Disk Access and it was granted since: measure everything now
        regained = data.get("locked") and agents.has_full_disk_access()
        if not regained and cache.get("lang", "es") == LANG and time.time() - cache["at"] < MAX_AGE:
            return dict(data, stale=False, refreshing=False)
        if agents.SERVING:
            agents.background("measure disk", measure_apart)
            return dict(data, stale=True, refreshing=True)
    return dict(measure_apart() if agents.SERVING else measure_all(), stale=False, refreshing=False)


def measure_apart():
    """measure_all in its own process, at low priority: the helper keeps answering meanwhile."""
    out = subprocess.run(["/usr/bin/nice", "-n", "10", sys.executable, "-I", os.path.join(BIN, "space.py"), "--refresh", "--json"],
                         capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout
    return json.loads(out)


def measure_all():
    """One measurement at a time, whoever asks: the one that waited takes the numbers just made."""
    started = time.time()
    os.makedirs(agents.STATE, exist_ok=True)
    with open(os.path.join(agents.STATE, "space.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        cache = agents.load_json(CACHE, {})
        if cache.get("v") == CACHE_VERSION and cache.get("at", 0) >= started:
            return cache["data"]
        data = _measure(started)
        agents.save_json(CACHE, {"v": CACHE_VERSION, "at": time.time(), "lang": LANG, "data": data})
        return data


def _measure(started):
    st = os.statvfs("/System/Volumes/Data")
    total_mb = st.f_blocks * st.f_frsize // 1048576
    free_mb = st.f_bavail * st.f_frsize // 1048576

    locked = []

    def measure(cat):
        key, label, kind, paths, how, action = cat
        if paths == ["@devregen"] or paths == ["@devcode"]:
            return key, None
        real = []
        for p in paths:
            p = os.path.expanduser(p)
            if agents.is_private(p):       # would show a macOS prompt: skipped until Full Disk Access
                if label not in locked:
                    locked.append(label)
                continue
            real += glob.glob(p)
        return key, sum(du_kb(p) for p in real if os.path.exists(p)) // 1024

    with cf.ThreadPoolExecutor(max_workers=6) as pool:
        sizes = dict(pool.map(measure, CATEGORIES))
    regen_mb, code_mb, dev_extra = dev_split(started)
    sizes["dev-deps"], sizes["dev-code"] = regen_mb, code_mb
    # ~/Library/Containers includes Docker's disk image: count it once, under Docker
    sizes["app-data"] = max((sizes.get("app-data") or 0) - (sizes.get("docker") or 0), 0)
    # simulator data is counted inside ~/Library/Developer; keep caches separate from app data
    cats = []
    for key, label, kind, paths, how, action in CATEGORIES:
        mb = sizes.get(key) or 0
        if mb < 50:
            continue
        cats.append({"key": key, "label": label, "kind": kind, "mb": mb, "how": how, "action": action})
    known = sum(c["mb"] for c in cats)
    used = total_mb - free_mb
    vol = volumes_mb()
    if vol:
        cats.append({"key": "system", "label": "macOS", "kind": "system", "mb": vol["macos"],
                     "how": T("El sistema operativo. No se puede reducir."), "action": None})
        if vol["swap"] >= 50:
            cats.append({"key": "swap", "label": T("Disco usado como memoria (swap)"), "kind": "swap", "mb": vol["swap"],
                         "how": T("macOS lo usa cuando la memoria no alcanza. Se libera al cerrar apps y, del todo, al reiniciar."), "action": None})
        rest = used - known - vol["macos"] - vol["swap"]
        if rest >= 50:
            cats.append({"key": "unmeasured", "kind": "unmeasured", "mb": rest, "action": None,
                         "label": T("Sin medir") if locked else T("Otros archivos"),
                         "how": T("Incluye las carpetas que Macman no puede ver sin Acceso total al disco (%s) y archivos que no clasificamos.") % ", ".join(locked)
                                if locked else T("Instantáneas de Time Machine y archivos que no clasificamos.")})
    else:
        cats.append({"key": "system", "label": T("macOS y otros"), "kind": "system", "mb": max(used - known, 0),
                     "how": T("El sistema, memoria virtual, instantáneas y archivos que no clasificamos.") +
                            (T(" Incluye las carpetas que aún no se pueden medir.") if locked else ""), "action": None})
    cats.sort(key=lambda c: -c["mb"])
    data = {"total_mb": total_mb, "free_mb": free_mb, "used_mb": used, "categories": cats,
            "regenerable_mb": sum(c["mb"] for c in cats if c["kind"] == T("regenerable")),
            # what "Liberar espacio" would really delete now (regenerable_mb counts active projects too)
            "reclaimable_mb": reclaimable_mb(),
            "dev": dev_extra, "measured": time.time(), "locked": locked}
    return data


def reclaimable_mb():
    import snapshot
    return snapshot.clean_preview()["mb"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--refresh", action="store_true")
    a = ap.parse_args()
    d = space_data(refresh=a.refresh)
    if a.json:
        print(json.dumps(d, indent=1, ensure_ascii=False))
        return
    m = agents.fmt_mem
    print(T("\033[1mEspacio\033[0m — %s libres de %s · se pueden liberar ahora %s · %s se regeneran (incluye proyectos activos)\n") % (
        m(d["free_mb"]), m(d["total_mb"]), m(d["reclaimable_mb"]), m(d["regenerable_mb"])))
    for c in d["categories"]:
        print("  %9s  %-44s %-14s %s" % (m(c["mb"]), c["label"], KINDS[c["kind"]], c["how"][:70]))


if __name__ == "__main__":
    main()
