#!/usr/bin/env python3
"""The panel: this Mac's summary (summary.py) in a web page, to look at it from another device. Off until
the user turns it on, in Settings → Panel or with `mac-care panel on`.

  panel.py serve                  the server (launchd runs it: launchd/io.github.gusplayer.mac-care.panel.plist)
  panel.py pair [--json]          a code to let one device in: ten minutes, one use
  panel.py devices | forget <n|id|all>
  panel.py status                 for Settings, in JSON: whether it answers, its devices and until when the code is good
  panel.py names [alias|real]     whether projects and accounts go out under an alias
  panel.py alias [<name> <alias>]
  panel.py ready                  waits for the server to answer (mac-care panel on)

What keeps it safe:
- It only looks. There is no request that changes anything on the Mac; pairing is the only POST.
- It listens on 127.0.0.1 only. Another device gets in through a private network that forwards to it
  (`tailscale serve`), never through the Wi-Fi.
- A forwarded request must carry the identity that Tailscale adds. Funnel, which opens a port to the whole
  internet, does not add it, so it gets nothing; neither does any other tunnel.
- Every device is paired with a code shown on the Mac, and keeps a key of its own. Here only its hash is saved.
- The page has no inline code and loads nothing from outside.
"""
import hashlib
import hmac
import http.client
import http.server
import importlib
import json
import os
import secrets
import subprocess
import sys
import threading
import time

BIN = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True   # inside the signed app, a new __pycache__ would break the signature
sys.path.insert(0, BIN)
import i18n  # noqa: E402
from i18n import T  # noqa: E402

PORT = 47615
WEB = os.path.join(BIN, "panel")
FILES = {"/": ("index.html", "text/html; charset=utf-8"), "/panel.css": ("panel.css", "text/css; charset=utf-8"),
         "/panel.js": ("panel.js", "text/javascript; charset=utf-8"), "/icon.png": ("icon.png", "image/png"),
         "/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json")}
HEADERS = {
    "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; "
                               "manifest-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "Cache-Control": "no-store",
    "Cross-Origin-Resource-Policy": "same-origin",
}
ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"      # no 0/O, 1/I/L
CODE_SECS, CODE_TRIES = 600, 5
FRESH = 10                                        # several devices looking at once cost one reading


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


# ---------- devices ----------

def store():
    """summary.py brings the whole engine with it, so the server, which is always there, does not load it until
    somebody pairs or asks: what runs all day is only this file."""
    import summary
    return summary


def new_code():
    code = "".join(secrets.choice(ALPHABET) for _ in range(8))
    s = store()
    with s.locked("devices"):
        s.write_json("pairing", {"hash": digest(code), "until": int(time.time()) + CODE_SECS, "left": CODE_TRIES})
    return code[:4] + "-" + code[4:]


def code_until(p):
    """When the code that is out stops being good, or None: used, expired or out of tries."""
    return p["until"] if p and p["left"] > 0 and p["until"] >= time.time() else None


def device_id(d):
    """To forget one from Settings: its place in the list can change meanwhile. Never only digits, like a place."""
    return "d" + d["hash"][:12]


def device_name(agent):
    """From what the browser says it is; never its own words, which would end up in a terminal."""
    for mark, name in (("iPhone", "iPhone"), ("iPad", "iPad"), ("Android", "Android"), ("Macintosh", "Mac"), ("Windows", "Windows")):
        if mark in agent:
            return name
    return T("Otro dispositivo")


def pair(code, login, agent):
    """The key for a new device, or None. A wrong code uses up one of its tries; a right one, the code."""
    typed = digest("".join(c for c in str(code).upper() if c.isalnum()))
    s = store()
    with s.locked("devices"):
        p = s.read_json("pairing", {})
        if not code_until(p):
            return None
        if not hmac.compare_digest(typed, p["hash"]):
            s.write_json("pairing", dict(p, left=p["left"] - 1))
            return None
        s.write_json("pairing", {})
        key = secrets.token_urlsafe(32)
        now = int(time.time())
        s.write_json("devices", s.read_json("devices", []) + [
            {"hash": digest(key), "name": device_name(agent), "login": login, "paired_at": now, "seen_at": now}])
    return key


def allowed(key, login):
    """Is it the key of a paired device, in the hands of who paired it?"""
    if not key:
        return False
    s = store()
    wanted = digest(key)
    with s.locked("devices"):
        devices = s.read_json("devices", [])
        for d in devices:
            if hmac.compare_digest(d["hash"], wanted) and d["login"] == login:
                if time.time() - d["seen_at"] > 3600:
                    d["seen_at"] = int(time.time())
                    s.write_json("devices", devices)
                return True
    return False


# ---------- server ----------

_READ = {"at": 0.0, "body": None}
_READING = threading.Lock()


def summary_json():
    """In a process of its own: it takes a third of a second and the memory goes back when it ends."""
    with _READING:
        if _READ["body"] is None or time.time() - _READ["at"] > FRESH:
            r = subprocess.run([sys.executable, "-I", os.path.join(BIN, "summary.py")], capture_output=True, timeout=60, check=True)
            json.loads(r.stdout)
            _READ.update(at=time.time(), body=r.stdout)
        return _READ["body"]


def texts():
    """What the page says, in the language chosen now (the server can have been running for weeks)."""
    importlib.reload(i18n)
    T = i18n.T
    return {
        "lang": i18n.LANG,
        "pair_title": T("Conecta este dispositivo"), "pair_help": T("En el Mac, abre Macman → Ajustes → Panel, pide un código y escríbelo aquí."),
        "pair_code": T("Código"), "pair_button": T("Conectar"),
        "pair_wrong": T("Ese código no vale. Puede haber caducado: pide otro en el Mac."),
        "loading": T("Leyendo el Mac…"), "offline": T("El Mac no contesta"), "offline_why": T("Puede estar dormido, apagado o sin red."),
        "last": T("Lo que ves es de %s."), "last_now": T("Lo que ves es de hace un momento."),
        "ok": T("El Mac está bien"), "busy": T("El Mac está exigido"), "danger": T("El Mac está en riesgo"),
        "asking_one": T("Una sesión espera tu respuesta"), "asking_many": T("%s sesiones esperan tu respuesta"),
        "now": T("ahora"), "mins": T("hace %s min"), "hours": T("hace %s h"), "days": T("hace %s días"),
        "mac": T("Este Mac"), "memory": T("Memoria"), "disk": T("Disco"), "cpu": T("Procesador"), "battery": T("Batería"), "swap": "Swap",
        "level_ok": T("Bien"), "level_busy": T("Exigido"), "level_danger": T("En riesgo"),
        "of": T("%s de %s"), "free": T("%s libres de %s"), "load": T("carga %s en %s núcleos"),
        "plugged": T("enchufado"), "unplugged": T("sin enchufar"),
        "sessions": T("Sesiones de IA"), "no_sessions": T("No hay ninguna abierta."),
        "asking": T("Te pregunta algo"), "waiting": T("Terminó su turno"), "working": T("Trabajando"), "remote": T("Control remoto"),
        "paused": T("En pausa"), "asleep": T("Dormida"), "unknown": T("Sin datos"),
        "limits": T("Límites de IA"), "window_5h": T("5 horas"), "window_week": T("Semana"), "resets": T("se reinicia %s"), "full": T("se agota %s"),
        "spend": T("Gasto equivalente en API"), "spend_24h": T("24 horas"), "spend_7d": T("7 días"),
        "alerts": T("Avisos de las últimas 24 horas"), "no_alerts": T("Ninguno."),
        "topic_memory": T("Memoria"), "topic_disk": T("Disco"), "topic_cpu": T("Un proceso no para de trabajar"), "topic_limits": T("Límite de IA"),
        "topic_restart": T("El Mac se reinició por un bloqueo"), "topic_guard": T("Guardián de memoria"), "topic_care": T("Smart Care"),
        "topic_other": T("Aviso"), "alert_info": T("Informativo"), "alert_over": T("Volvió a la normalidad"), "alert_warn": T("Atención"), "alert_critical": T("Grave"),
    }


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version, sys_version = "Macman", ""
    timeout = 15

    def log_message(self, *_):
        pass

    def who(self):
        """The login of who asks ("" on this Mac), or None if the request must not be answered."""
        host = (self.headers.get("Host") or "").lower()
        port = self.server.server_address[1]
        forwarded = any(self.headers.get(h) for h in ("X-Forwarded-For", "X-Forwarded-Host", "Forwarded", "Tailscale-User-Login"))
        if not forwarded:             # a page of another site that points its name here does not get this far
            return "" if host in ("127.0.0.1:%d" % port, "localhost:%d" % port) else None
        login = self.headers.get("Tailscale-User-Login") or ""
        return login if login and host.split(":")[0].endswith(".ts.net") else None

    def reply(self, code, body=b"", kind="application/json"):
        self.send_response(code)
        for k, v in HEADERS.items():
            self.send_header(k, v)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def refuse(self, code):
        self.close_connection = True      # what is left of the request is not read
        self.reply(code, b"{}")

    def do_GET(self):
        login = self.who()
        if login is None:
            return self.refuse(403)
        if self.path in FILES:
            name, kind = FILES[self.path]
            with open(os.path.join(WEB, name), "rb") as f:
                return self.reply(200, f.read(), kind)
        if self.path == "/texts.json":
            return self.reply(200, json.dumps(texts(), ensure_ascii=False).encode())
        if self.path == "/summary.json":
            scheme, _, key = (self.headers.get("Authorization") or "").partition(" ")
            if scheme != "Bearer" or not allowed(key, login):
                return self.refuse(401)
            try:
                return self.reply(200, summary_json())
            except (OSError, ValueError, subprocess.SubprocessError):
                return self.refuse(503)
        self.refuse(404)

    def do_POST(self):
        login = self.who()
        origin = self.headers.get("Origin")
        size = self.headers.get("Content-Length") or ""
        if login is None or (origin and origin.split("://")[-1].lower() != (self.headers.get("Host") or "").lower()):
            return self.refuse(403)
        if self.path != "/pair":
            return self.refuse(404)
        if self.headers.get("Content-Type") != "application/json" or not size.isdigit() or int(size) > 200:
            return self.refuse(400)
        try:
            code = json.loads(self.rfile.read(int(size)))["code"]
        except (ValueError, KeyError, TypeError):
            return self.refuse(400)
        key = pair(code, login, self.headers.get("User-Agent") or "")
        if not key:
            return self.refuse(403)
        self.reply(200, json.dumps({"key": key}).encode())


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port):
        super().__init__(("127.0.0.1", port), Handler)
        self.code = self.version()

    @staticmethod
    def version():
        """An update puts another file in its place, maybe with the same date."""
        f = os.stat(__file__)
        return f.st_ino, f.st_mtime

    def service_actions(self):
        """After an update of the app launchd starts the new one."""
        try:
            same = self.version() == self.code
        except OSError:
            same = False
        if not same:
            raise SystemExit(0)

    def handle_error(self, *_):
        pass                          # a device that left in the middle


def ready(port=PORT, secs=8):
    until = time.time() + secs
    while True:
        try:
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            c.request("GET", "/texts.json")
            if c.getresponse().getheader("Server", "").startswith("Macman"):
                return True
        except (OSError, http.client.HTTPException):
            pass
        if time.time() >= until:
            return False
        time.sleep(0.2)


# ---------- terminal and Settings ----------

def status():
    s = store()
    return {"answers": ready(secs=0), "port": PORT, "code_until": code_until(s.read_json("pairing", {})),
            "devices": [{"id": device_id(d), "name": d["name"], "paired_at": d["paired_at"], "seen_at": d["seen_at"]} for d in s.read_json("devices", [])]}


def show_code():
    print(T("Código para conectar un dispositivo (10 minutos, un solo uso):") + "\n\n    \033[1m%s\033[0m\n" % new_code())
    print(T("En este Mac:         http://127.0.0.1:%d") % PORT)
    print(T("En otro dispositivo: con Tailscale en los dos, ejecuta aquí «tailscale serve --bg %d» y abre la dirección que te dé.") % PORT)


def show_devices():
    devices = store().read_json("devices", [])
    for i, d in enumerate(devices, 1):
        day = lambda t: time.strftime("%Y-%m-%d", time.localtime(t))
        print("%2d  %-18s %s" % (i, d["name"], T("conectado el %s, visto el %s") % (day(d["paired_at"]), day(d["seen_at"]))))
    if not devices:
        print(T("Ningún dispositivo conectado."))


def forget(which):
    s = store()
    with s.locked("devices"):
        devices = s.read_json("devices", [])
        left = [] if which == "all" else [d for i, d in enumerate(devices, 1) if which not in (str(i), device_id(d))]
        if which != "all" and len(left) == len(devices):
            return False
        s.write_json("devices", left)
        s.write_json("pairing", {})
    print(T("Olvidados: %d. Ya no pueden ver nada.") % (len(devices) - len(left)))
    return True


def names(args):
    s = store()
    with s.locked("names"):
        n = s.Names(s.read_json("names", {}))
        if args[:1] in (["real"], ["alias"]):
            n.data["real"] = args[0] == "real"
        elif args:
            return False
        s.write_json("names", n.data)
    print(T("Fuera del Mac salen los nombres reales, salvo los que tengan un alias tuyo.") if n.data.get("real")
          else T("Fuera del Mac los proyectos y las cuentas salen con un alias."))
    return True


def alias(args):
    s = store()
    with s.locked("names"):
        n = s.Names(s.read_json("names", {}))
        if len(args) == 2:
            kinds = [k for k in ("project", "account") if args[0] in n.data[k]] or ["project"]
            for k in kinds:
                n.data[k][args[0]] = args[1][:40]
            s.write_json("names", n.data)
        elif args:
            return False
        for kind in ("project", "account"):
            for name in sorted(n.data[kind]):
                print("%-40s → %s" % (name, n.of(kind, name)))
    return True


def main(a):
    cmd, rest = (a[0] if a else ""), a[1:]
    if cmd == "serve":
        Server(PORT).serve_forever(poll_interval=60)
    elif cmd == "ready":
        return 0 if ready() else 1
    elif cmd == "status":
        print(json.dumps(status(), ensure_ascii=False))
    elif cmd == "pair" and rest == ["--json"]:
        print(json.dumps({"code": new_code(), "until": store().read_json("pairing", {})["until"]}))
    elif cmd == "pair":
        if not ready(secs=1):
            print(T("El panel está apagado. Enciéndelo con: mac-care panel on"))
            return 1
        show_code()
    elif cmd == "devices":
        show_devices()
    elif cmd == "forget" and len(rest) == 1 and forget(rest[0]):
        pass
    elif cmd == "names" and names(rest):
        pass
    elif cmd == "alias" and alias(rest):
        pass
    else:
        print(T("Uso: mac-care panel [on | off | pair | devices | forget <n|all> | names [alias|real] | alias [<nombre> <alias>]]"))
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
