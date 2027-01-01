"""What leaves this Mac (summary.py) and who can see it (panel.py)."""
import http.client
import json
import os
import re
import subprocess
import threading
import time
import unittest

import helpers
import panel
import summary

NOW = 1_800_000_000
HEALTH = {"memory": {"used_mb": 8000, "ram_gb": 16}, "swap_mb": {"used": 12.4, "total": 1024}, "disk_gb": {"free": 20.5, "total": 460.0},
          "cpu": {"load": ["3.2", "1", "1"], "cores": 8}, "uptime_hours": 5.5, "battery": "87%; discharging; 4:10 remaining present: true",
          "levels": {"memory": "ok", "disk": "busy", "swap": "ok", "cpu": "ok"}, "note": "SECRET note"}


def session(**more):
    return dict({"interactive": True, "provider": "claude", "pids": [77123], "transcript": "/Users/SECRET/t.jsonl", "model": "SECRET-model", "cwd": "/Users/SECRET/app",
                 "children_detail": [{"pid": 77124, "name": "SECRET-server"}], "pid": 77123, "session": "SECRET-session", "account": "SECRET-client",
                 "project": "SECRET-project", "status": "trabajando", "needs_input": False, "waiting_for": None, "idle_s": 4, "mem_mb": 200,
                 "children_mem_mb": 100, "children_top": [["SECRET-server", 1]], "usd": 1.234, "tokens": 5}, **more)


def live(*sessions):
    account = {"loggedIn": True, "email": "SECRET@example.com", "orgName": "SECRET Inc", "at": NOW - 60.5, "same_as": None,
               "windows": {"five_hour": {"used_pct": 41.6, "resets_at": NOW + 60, "eta": None}, "seven_day": {"used_pct": 90, "resets_at": NOW + 99, "eta": NOW + 50.5},
                           "SECRET-window": {"used_pct": 1}}}
    return {"sessions": list(sessions), "orphans": [{"project": "SECRET-project", "names": ["SECRET-server"]}],
            "claude": {"24h": {"usd": 10.006}, "7d": {"usd": 70}}, "codex": {"24h": {"usd": 0.5}, "7d": {}},
            "limits": {"accounts": {"SECRET-client": account, "SECRET-twin": dict(account, same_as="SECRET-client"), "SECRET-out": {"loggedIn": False}}}}


def alert(**more):
    return json.dumps(dict({"ts": NOW - 100, "kind": "mem-critical", "level": "critical", "title": "SECRET title", "message": "SECRET app"}, **more))


def build(sessions=(), alerts=(), names=None):
    return summary.build(HEALTH, live(*sessions), alerts, summary.Names({} if names is None else names), NOW)


class Summary(unittest.TestCase):
    def test_nothing_private_goes_out(self):
        text = json.dumps(build([session(), session(needs_input=True, waiting_for="SECRET question", status="esperando")], [alert(), alert(kind="SECRET-kind")]))
        self.assertNotIn("SECRET", text)
        self.assertNotIn("77123", text)
        self.assertNotIn("/", text)

    def test_its_shape(self):
        """Other devices read it: a field that goes, or means something else, needs a new VERSION."""
        d = build([session()], [alert()])
        self.assertEqual((d["format"], d["version"], d["generated_at"]), ("macman.summary", 1, NOW))
        self.assertEqual(set(d), {"format", "version", "generated_at", "mac", "health", "sessions", "limits", "spend", "alerts"})
        self.assertEqual(d["health"]["level"], "busy")              # the worst of them
        self.assertEqual(d["health"]["battery"], {"pct": 87, "plugged": False})
        self.assertEqual(d["health"]["memory"], {"level": "ok", "used_mb": 8000, "total_mb": 16384})
        self.assertEqual(set(d["sessions"][0]), {"id", "project", "account", "tool", "state", "idle_s", "memory_mb", "usd"})
        self.assertEqual((d["sessions"][0]["memory_mb"], d["sessions"][0]["usd"]), (300, 1.23))
        self.assertEqual(d["spend"], {"usd_24h": 10.51, "usd_7d": 70.0})
        self.assertEqual(d["alerts"], [{"at": NOW - 100, "topic": "memory", "level": "critical"}])

    def test_one_limit_per_login(self):
        limits = build()["limits"]
        self.assertEqual(len(limits), 1)
        self.assertEqual([w["id"] for w in limits[0]["windows"]], ["5h", "week"])
        self.assertEqual(limits[0]["windows"][1], {"id": "week", "level": "busy", "used_pct": 90, "resets_at": NOW + 99, "full_at": NOW + 50})

    def test_the_level_of_a_limit(self):
        level = lambda warn=90, **w: summary.limit_level(w, warn)
        self.assertEqual([level(used_pct=89), level(used_pct=90), level(used_pct=100), level(used_pct=5, eta=NOW), level(80, used_pct=85)],
                         ["ok", "busy", "danger", "busy", "busy"])

    def test_who_waits_goes_first(self):
        d = build([session(status="inactiva 3 h"), session(), session(status="esperando"), session(status="esperando", needs_input=True), session(status="en pausa")])
        self.assertEqual([s["state"] for s in d["sessions"]], ["asking", "waiting", "working", "paused", "asleep"])

    def test_alerts_of_the_last_day_that_were_shown(self):
        d = build(alerts=["not json", alert(ts=NOW - 90000), alert(quiet=True), alert(kind="disk-ok", level="info"), alert(ts=NOW - 5, kind="new-thing", level="warn")])
        self.assertEqual([(a["topic"], a["level"]) for a in d["alerts"]], [("other", "warn"), ("disk", "info")])

    def test_no_battery(self):
        self.assertIsNone(summary.battery(None))
        self.assertEqual(summary.battery("100%; charged; 0:00 remaining present: true"), {"pct": 100, "plugged": True})
        self.assertEqual(summary.battery("80%; AC attached; not charging present: true"), {"pct": 80, "plugged": True})

    def test_an_alias_is_kept_and_the_user_decides(self):
        data = {}
        n = summary.Names(data)
        self.assertEqual([n.of("project", p) for p in ("web", "api", "web")], ["Proyecto 1", "Proyecto 2", "Proyecto 1"])
        n = summary.Names(json.loads(json.dumps(data)))
        self.assertEqual(n.of("project", "api"), "Proyecto 2")
        self.assertFalse(n.changed)
        n.data["project"]["web"] = "Tienda"
        self.assertEqual(n.of("project", "web"), "Tienda")
        self.assertEqual(n.of("project", "new"), "Proyecto 3")
        n.data["real"] = True
        self.assertEqual([n.of("project", p) for p in ("web", "api")], ["Tienda", "api"])

    def test_an_id_says_nothing_and_differs_on_each_mac(self):
        a, b = summary.Names({}), summary.Names({})
        self.assertEqual(a.opaque("x"), a.opaque("x"))
        self.assertNotEqual(a.opaque("x"), b.opaque("x"))


class Panel(unittest.TestCase):
    def setUp(self):
        self.server = panel.Server(0)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        real = panel.summary_json
        self.addCleanup(setattr, panel, "summary_json", real)
        panel.summary_json = lambda: b'{"format": "macman.summary"}'
        for name in ("devices", "pairing"):
            with summary.locked("devices"):
                summary.write_json(name, [] if name == "devices" else {})

    def ask(self, method, path, body=None, **headers):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        self.addCleanup(c.close)
        head = {k.replace("_", "-"): v for k, v in headers.items()}
        c.request(method, path, body, head)
        r = c.getresponse()
        return r.status, r.read(), r

    def pair(self, code, **headers):
        headers.setdefault("Content_Type", "application/json")
        status, body, _ = self.ask("POST", "/pair", json.dumps({"code": code}), **headers)
        return json.loads(body)["key"] if status == 200 else status

    TAILNET = {"Host": "mac.tail1234.ts.net", "X_Forwarded_For": "100.64.0.9", "Tailscale_User_Login": "ana@example.com"}

    def test_only_a_paired_device_sees_the_summary(self):
        self.assertEqual(self.ask("GET", "/summary.json")[0], 401)
        self.assertEqual(self.ask("GET", "/summary.json", Authorization="Bearer nope")[0], 401)
        key = self.pair(panel.new_code().lower(), User_Agent="Mozilla/5.0 (iPhone; \x1b[31m)")
        self.assertEqual(self.ask("GET", "/summary.json", Authorization="Bearer " + key)[:2], (200, b'{"format": "macman.summary"}'))
        saved = summary.read_json("devices", [])
        self.assertEqual([d["name"] for d in saved], ["iPhone"])
        self.assertNotIn(key, json.dumps(saved))
        self.assertTrue(panel.forget("1"))
        self.assertEqual(self.ask("GET", "/summary.json", Authorization="Bearer " + key)[0], 401)

    def test_a_code_works_once(self):
        code = panel.new_code()
        self.assertIsInstance(self.pair(code), str)
        self.assertEqual(self.pair(code), 403)

    def test_what_settings_reads(self):
        """The app decodes these fields (PanelSettings.swift)."""
        panel.new_code()
        until = summary.read_json("pairing", {})["until"]
        self.assertEqual({k: v for k, v in panel.status().items() if k != "answers"}, {"port": panel.PORT, "code_until": until, "devices": []})
        self.pair(panel.new_code(), User_Agent="iPhone")
        self.pair(panel.new_code(), User_Agent="iPad")
        s = panel.status()
        self.assertIsNone(s["code_until"])                 # used
        self.assertEqual([set(d) for d in s["devices"]], [{"id", "name", "paired_at", "seen_at"}] * 2)
        self.assertFalse(panel.forget("d000000000000"))
        self.assertTrue(panel.forget(s["devices"][0]["id"]))
        self.assertEqual([d["name"] for d in panel.status()["devices"]], ["iPad"])

    def test_a_dead_code_is_said(self):
        panel.new_code()
        good = summary.read_json("pairing", {})
        for dead in (dict(good, left=0), dict(good, until=time.time() - 1), {}):
            summary.write_json("pairing", dead)
            self.assertIsNone(panel.status()["code_until"])

    def test_an_update_restarts_it(self):
        self.server.service_actions()
        self.server.code = (0, self.server.code[1])         # another file, with the same date
        self.assertRaises(SystemExit, self.server.service_actions)
        self.server.code = self.server.version()

    def test_a_code_dies_after_five_wrong_tries(self):
        code = panel.new_code()
        for _ in range(panel.CODE_TRIES):
            self.assertEqual(self.pair("AAAA-AAAA"), 403)
        self.assertEqual(self.pair(code), 403)

    def test_a_code_expires(self):
        code = panel.new_code()
        summary.write_json("pairing", dict(summary.read_json("pairing", {}), until=time.time() - 1))
        self.assertEqual(self.pair(code), 403)
        self.assertEqual(self.pair(""), 403)

    def test_the_private_network_gets_in_with_its_identity(self):
        self.assertEqual(self.ask("GET", "/", **self.TAILNET)[0], 200)
        key = self.pair(panel.new_code(), **self.TAILNET)
        ask = lambda **h: self.ask("GET", "/summary.json", Authorization="Bearer " + key, **h)[0]
        self.assertEqual(ask(**self.TAILNET), 200)
        self.assertEqual(ask(**dict(self.TAILNET, Tailscale_User_Login="eva@example.com")), 401)      # the key of somebody else
        self.assertEqual(ask(), 401)

    def test_nobody_else_gets_in(self):
        public = {k: v for k, v in self.TAILNET.items() if k != "Tailscale_User_Login"}
        for name, headers in (("Funnel", public), ("Funnel that says it is local", dict(public, Host="127.0.0.1:%d" % self.port)),
                              ("another tunnel", dict(self.TAILNET, Host="mac.example.com")), ("a page that points its name here", {"Host": "evil.example:%d" % self.port})):
            for path in ("/", "/texts.json", "/summary.json"):
                self.assertEqual(self.ask("GET", path, **headers)[0], 403, name)
            self.assertEqual(self.pair(panel.new_code(), **headers), 403, name)

    def test_another_site_cannot_pair(self):
        self.assertEqual(self.pair(panel.new_code(), Origin="https://evil.example"), 403)
        self.assertEqual(self.pair(panel.new_code(), Content_Type="text/plain"), 400)
        self.assertIsInstance(self.pair(panel.new_code(), Origin="http://127.0.0.1:%d" % self.port), str)

    def test_it_only_looks(self):
        for method in ("PUT", "DELETE", "PATCH", "OPTIONS"):
            self.assertEqual(self.ask(method, "/summary.json")[0], 501)
        for path in ("/summary.json", "/", "/stop"):
            self.assertEqual(self.ask("POST", path, "{}", Content_Type="application/json")[0], 404)
        for path in ("/../panel.py", "/panel.py", "/%2e%2e/panel.py", "//etc/passwd"):
            self.assertEqual(self.ask("GET", path)[0], 404)

    def test_the_page_runs_nothing_from_outside(self):
        for path, (_, kind) in panel.FILES.items():
            status, body, r = self.ask("GET", path)
            self.assertEqual((status, r.getheader("Content-Type")), (200, kind))
            self.assertIn("default-src 'none'", r.getheader("Content-Security-Policy"))
            self.assertIsNone(r.getheader("Access-Control-Allow-Origin"))
            if not kind.startswith("image"):
                self.assertIsNone(re.search(rb"https?://|innerHTML|insertAdjacentHTML|<style|\sstyle=|\son\w+=", body), path)

    def test_the_page_has_every_text_it_asks_for(self):
        texts = json.loads(self.ask("GET", "/texts.json")[1])
        with open(os.path.join(panel.WEB, "panel.js"), encoding="utf-8") as f:
            js = f.read()
        used = set(re.findall(r'\bt\("([a-z_0-9]+)"', js))
        self.assertTrue(used)
        for prefix, words in (("level_", summary.LEVELS), ("topic_", list(summary.TOPICS.values()) + ["other"]), ("window_", summary.WINDOWS.values()),
                              ("alert_", ("info", "warn", "critical")), ("", summary.LEVELS),
                              ("", ("asking", "waiting", "working", "remote", "paused", "asleep", "unknown"))):
            self.assertTrue(prefix == "" or '"%s"' % prefix in js)
            used |= {prefix + w for w in words}
        self.assertEqual({u for u in used if u not in texts and not u.endswith("_")}, set())

    def test_it_listens_on_this_mac_only(self):
        self.assertEqual(self.server.server_address[0], "127.0.0.1")


class Off(unittest.TestCase):
    def test_nothing_turns_it_on_by_itself(self):
        """Only the user's own order: neither the installer, the watchman nor the app, but for its switch."""
        for folder in ("bin", "app/Sources", "app", "."):
            for f in os.listdir(os.path.join(helpers.ROOT, folder)):
                if f.endswith((".sh", ".swift")):
                    with open(os.path.join(helpers.ROOT, folder, f), encoding="utf-8") as text:
                        src = text.read()
                    self.assertFalse("panel on" in src, f)
                    if f != "PanelSettings.swift":
                        self.assertFalse(re.search(r"PanelSetup[^\n]*\.set\(", src), f)
                        self.assertLessEqual(set(re.findall(r'"panel",\s*([^\],]+)', src)), {'"reload"'}, f)

    def test_reload_leaves_it_off(self):
        """What the app runs when it was moved."""
        r = subprocess.run(["/bin/bash", os.path.join(helpers.ROOT, "bin", "mac-care"), "panel", "reload"], capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout), (0, ""))
        self.assertFalse(os.path.exists(os.path.expanduser("~/Library/LaunchAgents/io.github.gusplayer.mac-care.panel.plist")))


if __name__ == "__main__":
    unittest.main()
