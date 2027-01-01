import os
import tempfile
import time
import unittest

import helpers  # noqa: F401  (puts bin/ on the path)
import advice
import explore
import security


class UsageClasses(unittest.TestCase):
    def test_boundaries(self):
        now = time.time()
        explore.NOW = now
        self.assertEqual(explore.usage_class(now - 86400), "active")
        self.assertEqual(explore.usage_class(now - 30 * 86400), "recent")
        self.assertEqual(explore.usage_class(None), "unused")
        # in January and February last year is still recent: only what is also older than 60 days is unused
        self.assertEqual(explore.usage_class(min(explore.year_start(), now - 60 * 86400) - 86400), "unused")


class Secrets(unittest.TestCase):
    def test_plain_text_credentials(self):
        self.assertEqual(security.literal_secrets({"env": {"API_KEY": "abc", "OTHER": "1"}}), ["API_KEY"])
        self.assertEqual(security.literal_secrets({"env": {"API_KEY": "${API_KEY}"}}), [])
        self.assertEqual(security.literal_secrets({"headers": {"Authorization": "Bearer xyz"}}), ["Authorization"])
        self.assertEqual(security.literal_secrets({"args": ["--token", "ghp_abcdefghijklmnopqrstuvwxyz"]}), ["argumento con clave"])


class Advice(unittest.TestCase):
    def setUp(self):
        self.brew_services = advice.brew_services
        advice.brew_services = lambda: []       # this Mac's own services don't matter here
        self.addCleanup(lambda: setattr(advice, "brew_services", self.brew_services))

    def health(self, free=200, pressure="normal", swap_used=0):
        return {"memory": {"pressure": pressure, "available_pct": 50, "ram_gb": 24, "compressor_mb": 0},
                "swap_mb": {"total": 4096, "used": swap_used}, "disk_gb": {"free": free, "total": 460},
                "cpu": {"load": ["1"], "cores": 12}, "uptime_hours": 10}

    def session(self, status, idle_h, mem=500):
        return {"provider": "claude", "status": status, "idle_s": idle_h * 3600, "mem_mb": mem, "children_mem_mb": 0,
                "project": "x/repo", "context_tokens": 0}

    def test_sleeping_sessions_get_close_action(self):
        live = {"sessions": [self.session("inactiva 5 h", 5)], "orphans": []}
        items = advice.items(live, [], self.health())
        a = [i for i in items if i["id"] == "sleeping"][0]
        self.assertEqual(a["action"], "close-idle")
        self.assertIn("500 MB", a["impact"])

    def test_low_disk_comes_first(self):
        live = {"sessions": [self.session("inactiva 5 h", 5)], "orphans": []}
        items = advice.items(live, [], self.health(free=9))
        self.assertEqual(items[0]["id"], "disk")
        self.assertEqual(items[0]["severity"], "high")

    def test_a_session_waiting_for_an_answer_is_not_asleep(self):
        live = {"sessions": [dict(self.session("inactiva 5 h", 5), needs_input=True)], "orphans": []}
        self.assertEqual(advice.items(live, [], self.health()), [])

    def test_swap_is_judged_against_the_ram_not_its_own_total(self):
        calm = {"sessions": [], "orphans": []}
        self.assertEqual(advice.items(calm, [], self.health(swap_used=4000)), [])      # 98 % of 4096 MB, but the RAM is 24 GB
        self.assertEqual([i["id"] for i in advice.items(calm, [], self.health(swap_used=14000))], ["swap"])

    def test_orphans_carry_their_start_time(self):
        o = {"session": "abcdefgh1", "project": "x/repo", "pids": [7], "starts": {"7": "S"}, "mem_mb": 10, "names": ["vite"]}
        item = advice.items({"sessions": [], "orphans": [o]}, [], self.health())[0]
        self.assertEqual(item["args"], {"pids": [7], "starts": {"7": "S"}, "mb": 10})

    def test_brew_services_from_launchd_files(self):
        import plistlib
        with tempfile.TemporaryDirectory() as d:
            for name, body in (("redis", {"RunAtLoad": True}), ("nginx", {"KeepAlive": {"SuccessfulExit": False}}), ("off", {})):
                with open(os.path.join(d, "homebrew.mxcl.%s.plist" % name), "wb") as f:
                    plistlib.dump(body, f)
            open(os.path.join(d, "homebrew.mxcl.broken.plist"), "w").close()
            self.assertEqual(self.brew_services([d]), ["nginx", "redis"])

    def test_calm_mac_has_no_advice(self):
        self.assertEqual(advice.items({"sessions": [], "orphans": []}, [], self.health()), [])


if __name__ == "__main__":
    unittest.main()
