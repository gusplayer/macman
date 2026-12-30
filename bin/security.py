#!/usr/bin/env python3
"""Security audit of a developer Mac (read-only; never prints secret values).

  security.py [--json]

Checks: macOS protections (SIP, Gatekeeper, FileVault, firewall); what starts by itself
(LaunchAgents/Daemons: missing programs, unsigned or ad-hoc binaries); services listening on the
network instead of only on this Mac; secrets (.env tracked by git or not ignored, SSH keys without
passphrase or with loose permissions, credential files); AI agents (sessions running with
permissions skipped, MCP servers with credentials written in plain text, Codex sandbox/approval).
"""
import argparse
import glob
import json
import os
import plistlib
import re
import shutil
import subprocess
import threading
import sys
import textwrap

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
from i18n import T  # noqa: E402
import agents  # noqa: E402

HOME = os.path.expanduser("~")
SECRET_KEY = re.compile(r"(token|secret|password|passwd|api[_-]?key|access[_-]?key|private[_-]?key|auth)", re.I)
SEVERITY_ORDER = {"high": 0, "medium": 1, "low": 2, "info": 3, "ok": 4}
SEVERITY_ES = {"high": T("Alto"), "medium": T("Medio"), "low": T("Bajo"), "info": T("Info"), "ok": T("Bien")}

findings = []
_AUDIT_LOCK = threading.Lock()   # checks append to the module list; the app's helper runs requests in threads


def add(category, severity, title, detail="", fix="", item=None):
    findings.append({"category": category, "severity": severity, "title": title, "detail": detail,
                     "fix": fix, "item": item})


def run(cmd, timeout=30):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return r.stdout + r.stderr
    except (OSError, subprocess.TimeoutExpired):
        return ""


# ---------------------------------------------------------------- system

def check_system():
    cat = "Sistema"
    sip = run(["csrutil", "status"])
    if "enabled" in sip:
        add(cat, "ok", T("Protección de integridad del sistema (SIP) activa"))
    else:
        add(cat, "high", T("SIP está desactivado"), T("Cualquier programa con permisos de administrador puede modificar macOS."),
            T("Reactívalo desde el modo de recuperación: csrutil enable."))
    if "enabled" in run(["spctl", "--status"]):
        add(cat, "ok", T("Gatekeeper activo (solo abre apps firmadas o que autorizaste)"))
    else:
        add(cat, "high", T("Gatekeeper desactivado"), T("macOS abre cualquier app descargada sin verificarla."), T("sudo spctl --master-enable"))
    if "On" in run(["fdesetup", "status"]):
        add(cat, "ok", T("Disco cifrado (FileVault)"))
    else:
        add(cat, "high", T("El disco no está cifrado"), T("Si pierdes el Mac, cualquiera puede leer tus archivos."),
            T("Ajustes del Sistema → Privacidad y seguridad → FileVault."))
    fw = "/usr/libexec/ApplicationFirewall/socketfilterfw"
    if "enabled" in run([fw, "--getglobalstate"]):
        stealth = "enabled" in run([fw, "--getstealthmode"])
        add(cat, "ok" if stealth else "low", T("Firewall activo") + ("" if stealth else T(", sin modo oculto")),
            "" if stealth else T("El Mac responde a sondeos de la red (ping, escaneos)."),
            "" if stealth else T("Ajustes del Sistema → Red → Firewall → Opciones → Activar modo oculto."))
    else:
        add(cat, "medium", T("Firewall desactivado"), T("Los servicios que abras quedan accesibles desde la red."),
            T("Ajustes del Sistema → Red → Firewall."))


# ---------------------------------------------------------------- launch items

def signer(path):
    out = run(["codesign", "-dv", "--verbose=2", path])
    if "not signed" in out:
        return T("sin firma")
    if "Signature=adhoc" in out:
        return T("firma local (ad-hoc)")
    m = re.search(r"Authority=(Developer ID Application: [^\n]+|Apple[^\n]*|Software Signing)", out)
    return m.group(1) if m else T("desconocida")


def check_launch_items():
    cat = "Arranque automático"
    places = [(os.path.join(HOME, "Library/LaunchAgents"), T("de tu usuario")),
              ("/Library/LaunchAgents", T("de todos los usuarios")),
              ("/Library/LaunchDaemons", T("del sistema (root)"))]
    for folder, scope in places:
        for plist in sorted(glob.glob(os.path.join(folder, "*.plist"))):
            try:
                d = plistlib.load(open(plist, "rb"))
            except Exception:
                add(cat, "low", T("No se pudo leer %s") % os.path.basename(plist), scope, item=plist)
                continue
            label = d.get("Label", os.path.basename(plist))
            args = d.get("ProgramArguments") or []
            prog = d.get("Program") or (args[0] if args else "")
            target = prog
            if os.path.basename(prog) in ("bash", "sh", "zsh", "python3", "python", "node") and len(args) > 1:
                target = args[1]   # a script run by an interpreter: judge the script, not /bin/bash
            item = {"label": label, "plist": plist, "program": target, "scope": scope}
            if label.startswith("io.github.gusplayer.mac-care"):
                add(cat, "info", T("Macman (vigilante)"), scope, item=item)
                continue
            if not target or not os.path.exists(target):
                why = (T("Apunta a un programa que ya no existe (%s)") % target) if target else \
                      T("El archivo está vacío o no dice qué programa ejecutar")
                add(cat, "medium", T("Arranque roto: %s") % label,
                    why + T(": normalmente son restos de una app desinstalada. No hace nada, pero ensucia el arranque."),
                    T("%sBorra %s") % ("sudo " if not plist.startswith(HOME) else "", plist), item=item)
                continue
            if target != prog:
                add(cat, "info", "%s (script)" % label, "%s · %s" % (scope, target), item=item)
                continue
            s = signer(target)
            item["signer"] = s
            if s == T("firma local (ad-hoc)") and target.startswith(("/opt/homebrew/", "/usr/local/Cellar/", "/usr/local/opt/")):
                add(cat, "info", label, T("%s · Homebrew (sus programas siempre traen firma local)") % scope, item=item)
            elif s in (T("sin firma"), T("firma local (ad-hoc)")):
                sev = "medium" if folder.startswith("/Library") else "low"
                add(cat, sev, T("%s: programa %s") % (label, s),
                    T("Se ejecuta %s al iniciar; no está firmado por un desarrollador identificado (%s).") % (scope, target),
                    T("Si no reconoces este programa, desinstálalo o borra su plist."), item=item)
            else:
                add(cat, "info", label, "%s · %s" % (scope, s.replace("Developer ID Application: ", "")), item=item)


# ---------------------------------------------------------------- network

def check_network():
    cat = "Red"
    out = run(["lsof", "+c", "0", "-nP", "-iTCP", "-sTCP:LISTEN"])   # +c 0: full command names
    # Docker Desktop publishes container ports through com.docker.backend: name the container
    docker_ports = {}
    for line in run(["docker", "ps", "--format", "{{.Names}}\t{{.Ports}}"], timeout=10).splitlines():
        name, _, ports = line.partition("\t")
        for host, port in re.findall(r"(0\.0\.0\.0|\[::\]|127\.0\.0\.1):(\d+)->", ports):
            docker_ports.setdefault(port, (name, host))
    seen = set()
    exposed = []
    for line in out.splitlines()[1:]:
        f = line.split()
        if len(f) < 9:
            continue
        cmd, pid, addr = f[0].replace("\\x20", " "), f[1], f[8]
        host, _, port = addr.rpartition(":")
        if port in {p for _, p in seen}:
            continue   # IPv4 and IPv6 listeners of the same service
        seen.add((cmd, port))
        if host in ("127.0.0.1", "[::1]", "localhost"):
            continue
        exposed.append({"process": cmd, "pid": int(pid), "port": port, "address": addr})
    apple = {"rapportd", "ControlCe", "ControlCenter", "sharingd", "AirPlayXPCHelper", "WiFiAgent", "identityservicesd"}
    for e in exposed:
        if e["process"].startswith("com.docker") and e["port"] in docker_ports:
            name, _ = docker_ports[e["port"]]
            add(cat, "medium", T("Docker expone %s a la red (puerto %s)") % (name, e["port"]),
                T("El contenedor publica el puerto en 0.0.0.0: cualquiera en tu misma red puede conectarse%s.") % (
                    T(" (y no suele tener contraseña)") if re.search(r"redis|postgres|mysql|mongo|db", name) else ""),
                T("En docker-compose usa \"127.0.0.1:%s:<puerto>\" en vez de \"%s:<puerto>\".") % (e["port"], e["port"]), item=e)
        elif e["process"] in apple:
            add(cat, "info", T("%s escucha en el puerto %s") % (e["process"], e["port"]), T("Servicio de Apple (AirPlay, Handoff…)."), item=e)
        else:
            add(cat, "medium", T("%s abierto a la red en el puerto %s") % (e["process"], e["port"]),
                T("Escucha en %s: cualquiera en tu misma red (wifi de un café, oficina) puede conectarse.") % e["address"],
                T("Arráncalo escuchando solo en 127.0.0.1 (por ejemplo --host 127.0.0.1) o ciérralo si no lo usas."), item=e)
    if not exposed:
        add(cat, "ok", T("Nada escucha en la red: todos los servicios solo aceptan conexiones de este Mac"))


# ---------------------------------------------------------------- secrets

def repos():
    out = []
    for top in agents.dev_roots():
        out += _repos_in(top)
    return out


def _repos_in(DEV):
    out = []
    for root, dirs, files in os.walk(DEV):
        depth = root[len(DEV):].count(os.sep)
        if ".git" in dirs or ".git" in files:
            out.append(root)
            dirs[:] = []
            continue
        dirs[:] = [d for d in dirs if not d.startswith(".") and d != "node_modules"] if depth < 4 else []
    return out


def check_secrets():
    cat = "Secretos"
    tracked_n = unignored_n = 0
    for repo in repos():
        envs = [p for p in glob.glob(os.path.join(repo, ".env*")) + glob.glob(os.path.join(repo, "*", ".env*"))
                if os.path.isfile(p) and not re.search(r"\.(example|sample|template|dist|defaults)$", p)]
        for p in envs:
            rel = os.path.relpath(p, repo)
            name = "%s/%s" % (agents.rel_to_roots(repo), rel)
            tracked = subprocess.run(["git", "-C", repo, "ls-files", "--error-unmatch", rel],
                                     capture_output=True, stdin=subprocess.DEVNULL).returncode == 0
            if tracked:
                tracked_n += 1
                # look only at variable NAMES (values are never read into the report)
                names = re.findall(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=", open(p, errors="ignore").read(), re.M)
                secret_names = [n for n in names if SECRET_KEY.search(n) and not re.match(r"(NEXT_PUBLIC|VITE|PUBLIC|REACT_APP|NUXT_PUBLIC|EXPO_PUBLIC)_", n)]
                if secret_names:
                    add(cat, "high", T("Secretos subidos a git: %s") % name,
                        T("Está versionado y define %s: cualquiera con acceso al repositorio (o a su historial) puede leerlos.") % ", ".join(secret_names[:4]),
                        T("Quítalo del repo (git rm --cached), agrégalo a .gitignore y cambia esas claves."), item=p)
                else:
                    add(cat, "low", T("Archivo .env en git: %s") % name,
                        T("Está versionado, pero sus variables parecen configuración pública (%s).") % ", ".join(names[:3] or [T("vacío")]),
                        T("Si alguna vez guarda una clave, sácalo del repo y agrégalo a .gitignore."), item=p)
                continue
            ignored = subprocess.run(["git", "-C", repo, "check-ignore", "-q", rel],
                                     capture_output=True, stdin=subprocess.DEVNULL).returncode == 0
            if not ignored:
                unignored_n += 1
                add(cat, "medium", T("Secretos sin .gitignore: %s") % name,
                    T("No está en git todavía, pero un `git add .` lo subiría."), "Agrega %s a .gitignore." % rel, item=p)
    if not tracked_n and not unignored_n:
        add(cat, "ok", T("Ningún .env está en git ni a punto de subirse"))

    ssh = os.path.join(HOME, ".ssh")
    for key in sorted(glob.glob(os.path.join(ssh, "*"))):
        if key.endswith(".pub") or os.path.basename(key) in ("known_hosts", "known_hosts.old", "config", "authorized_keys"):
            continue
        try:
            head = open(key, errors="ignore").read(64)
        except OSError:
            continue
        if "PRIVATE KEY" not in head:
            continue
        mode = os.stat(key).st_mode & 0o777
        if mode & 0o077:
            add(cat, "high", T("Llave SSH con permisos abiertos: %s") % os.path.basename(key),
                T("Permisos %o: otros usuarios del Mac podrían leerla.") % mode, "chmod 600 %s" % key, item=key)
        no_pass = subprocess.run(["ssh-keygen", "-y", "-P", "", "-f", key], capture_output=True,
                                 stdin=subprocess.DEVNULL).returncode == 0
        if no_pass:
            add(cat, "low", T("Llave SSH sin contraseña: %s") % os.path.basename(key),
                T("Si alguien copia el archivo, puede usarla directamente."), T("ssh-keygen -p -f %s (agrega una contraseña)") % key, item=key)
    for f, what in ((".aws/credentials", T("credenciales de AWS")), (".npmrc", T("token de npm")), (".netrc", T("contraseñas de .netrc")),
                    (".docker/config.json", T("credenciales de Docker"))):
        p = os.path.join(HOME, f)
        if not os.path.exists(p):
            continue
        mode = os.stat(p).st_mode & 0o777
        text = open(p, errors="ignore").read()
        has = bool(re.search(r"(aws_secret_access_key|_authToken|password|\"auth\"\s*:)", text))
        if has and mode & 0o077:
            add(cat, "medium", T("%s en ~/%s legibles por otros usuarios") % (what.capitalize(), f), "Permisos %o." % mode,
                "chmod 600 ~/%s" % f, item=p)
        elif has:
            add(cat, "info", T("%s guardadas en ~/%s") % (what.capitalize(), f), T("Permisos correctos (%o).") % mode, item=p)


# ---------------------------------------------------------------- AI agents

def literal_secrets(server):
    """Names of env/header/arg entries that look like credentials written in plain text."""
    names = []
    for k, v in (server.get("env") or {}).items():
        if SECRET_KEY.search(k) and isinstance(v, str) and v and not v.startswith("${"):
            names.append(k)
    for k, v in (server.get("headers") or {}).items():
        if (SECRET_KEY.search(k) or k.lower() == "authorization") and isinstance(v, str) and v and "${" not in v:
            names.append(k)
    for a in server.get("args") or []:
        if isinstance(a, str) and re.search(r"(sk-|ghp_|xox[bp]-|eyJ)[A-Za-z0-9_\-]{12,}", a):
            names.append(T("argumento con clave"))
    return names


def check_agents():
    cat = "Agentes de IA"
    procs = run(["ps", "-Ao", "args"])
    skip = sum(1 for l in procs.splitlines() if "dangerously-skip-permissions" in l and l.split()[0].endswith("claude"))
    if skip:
        add(cat, "medium", T("%d sesiones de Claude sin pedir permisos") % skip,
            T("Corren con --dangerously-skip-permissions: pueden ejecutar comandos, borrar o subir archivos sin preguntarte. "
            "Un prompt malicioso en una web, un issue o un archivo podría aprovecharlo."),
            T("Úsalo solo en carpetas aisladas o contenedores; para el día a día, el modo auto con reglas de permisos."))
    for cdir in agents.CONFIG_DIRS:
        acct = agents.account_of(cdir)
        settings = {}
        try:
            settings = json.load(open(os.path.join(cdir, "settings.json")))
        except (OSError, ValueError):
            pass
        mode = (settings.get("permissions") or {}).get("defaultMode")
        if mode == "bypassPermissions":
            add(cat, "high", T("Cuenta %s: todas las sesiones sin permisos") % acct, T("settings.json tiene defaultMode = bypassPermissions."),
                T("Cámbialo a \"auto\" o \"default\"."), item=cdir)
        if settings.get("skipDangerousModePermissionPrompt"):
            add(cat, "low", T("Cuenta %s: sin aviso al saltarse los permisos") % acct,
                T("skipDangerousModePermissionPrompt = true: Claude no advierte al arrancar en modo peligroso."), item=cdir)
        hooks = settings.get("hooks") or {}
        n_hooks = sum(len(h.get("hooks", [])) for evs in hooks.values() for h in (evs or []))
        if n_hooks:
            add(cat, "info", T("Cuenta %s: %d hooks configurados") % (acct, n_hooks),
                T("Comandos que se ejecutan solos en eventos (%s).") % ", ".join(hooks), item=cdir)
        cfgs = [os.path.join(cdir, ".claude.json")] + ([os.path.join(HOME, ".claude.json")] if cdir == agents.CLAUDE_DIR else [])
        servers = {}
        for cfg in cfgs:
            try:
                d = json.load(open(cfg))
            except (OSError, ValueError):
                continue
            perm = os.stat(cfg).st_mode & 0o777
            for name, srv in (d.get("mcpServers") or {}).items():
                servers[name] = (srv, cfg, perm)
            for proj, pd in (d.get("projects") or {}).items():
                for name, srv in (pd.get("mcpServers") or {}).items():
                    servers["%s (%s)" % (name, os.path.basename(proj))] = (srv, cfg, perm)
        if servers:
            remote = [n for n, (s, _, _) in servers.items() if s.get("url") or s.get("type") in ("http", "sse")]
            add(cat, "info", T("Cuenta %s: %d conectores (MCP)") % (acct, len(servers)),
                T("%d en internet (%s). Cada conector puede leer y hacer lo que sus credenciales permitan.") % (
                    len(remote), ", ".join(remote[:6]) + ("…" if len(remote) > 6 else "")), item=sorted(servers))
        for name, (srv, cfg, perm) in servers.items():
            lit = literal_secrets(srv)
            if lit:
                add(cat, "medium" if not perm & 0o077 else "high",
                    T("Conector %s (MCP, cuenta %s): una clave escrita en el archivo") % (name, acct),
                    (T("%s guardado dentro de %s%s.") if len(lit) == 1 else T("%s guardados dentro de %s%s.")) % (", ".join(lit), cfg.replace(HOME, "~"),
                                                        "" if not perm & 0o077 else T(", que otros usuarios pueden leer")),
                    T("Usa variables de entorno (${VAR}) o el llavero en vez de escribir la clave en el archivo."),
                    item={"server": name, "config": cfg})
    codex_cfg = os.path.join(HOME, ".codex", "config.toml")
    if os.path.exists(codex_cfg):
        text = open(codex_cfg).read()
        if re.search(r'sandbox_mode\s*=\s*"danger-full-access"', text) or re.search(r'approval_policy\s*=\s*"never"', text):
            add(cat, "medium", T("Codex sin sandbox o sin aprobaciones"), T("config.toml permite actuar sin preguntar."),
                T('Usa sandbox_mode = "workspace-write" y approval_policy = "on-request".'), item=codex_cfg)
        n = len(re.findall(r"^\[mcp_servers\.", text, re.M))
        if n:
            add(cat, "info", T("Codex: %d conectores (MCP)") % n, item=codex_cfg)


# ---------------------------------------------------------------- main

def audit():
    with _AUDIT_LOCK:
        return _audit()


def _audit():
    findings.clear()
    for check in (check_system, check_launch_items, check_network, check_secrets, check_agents):
        try:
            check()
        except Exception as e:  # one broken check must not hide the others
            add("Macman", "low", T("No se pudo completar %s") % check.__name__, str(e))
    findings.sort(key=lambda f: (SEVERITY_ORDER[f["severity"]], f["category"]))
    counts = {s: sum(1 for f in findings if f["severity"] == s) for s in SEVERITY_ORDER}
    return {"findings": list(findings), "counts": counts}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--all", action="store_true", help="also list info/ok items")
    a = ap.parse_args()
    data = audit()
    if a.json:
        print(json.dumps(data, indent=1, ensure_ascii=False))
        return
    width = shutil.get_terminal_size((110, 40)).columns
    c = data["counts"]
    print(T("\033[1mAuditoría de seguridad\033[0m — %d alto · %d medio · %d bajo · %d bien") % (c["high"], c["medium"], c["low"], c["ok"]))
    colors = {"high": "\033[31m", "medium": "\033[33m", "low": "\033[36m", "info": "\033[90m", "ok": "\033[32m"}
    for f in data["findings"]:
        if f["severity"] in ("info",) and not a.all:
            continue
        print("\n%s[%s]\033[0m %s — %s" % (colors[f["severity"]], SEVERITY_ES[f["severity"]], T(f["category"]), f["title"]))
        for text in (f["detail"], ("→ " + f["fix"]) if f["fix"] else ""):
            if text:
                print(textwrap.fill(text, width, initial_indent="    ", subsequent_indent="    "))


if __name__ == "__main__":
    main()
