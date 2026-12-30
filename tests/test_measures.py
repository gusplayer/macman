"""What Macman measures: memory and CPU, apps, health levels, folder sizes and their caches."""
import os
import subprocess
import tempfile
import time
import unittest

from helpers import ROOT  # noqa: F401  (puts bin/ on the path)
import explore
import mcp_server as mcp
import measure
import procmem
import snapshot
import space
import sysinfo

SETTINGS = {"DISK_SWAP_MIN_GB": "25", "DISK_CRIT_GB": "10", "MEM_AVAIL_CRIT_PCT": "12"}


def health(pressure="normal", avail=50, swap=0, disk=200, load=1):
    return {"memory": {"pressure": pressure, "available_pct": avail, "ram_gb": 24}, "swap_mb": {"used": swap, "total": swap},
            "disk_gb": {"free": disk}, "cpu": {"load": [str(load)], "cores": 12}}


class Health(unittest.TestCase):
    def test_cpu_counters_that_wrap_around(self):
        top = 2 ** 32
        self.assertEqual(sysinfo.busy_pct((top - 10, 0, 100, 0), (15, 25, 150, 0)), 50.0)
        self.assertIsNone(sysinfo.busy_pct((1, 1, 1, 1), (1, 1, 1, 1)))

    def test_cpu_is_unknown_on_the_first_reading(self):
        sysinfo._CPU.update(at=0, ticks=None, pct=None)
        self.assertIsNone(sysinfo.cpu_used_pct())
        sysinfo._CPU["at"] -= 5
        time.sleep(0.2)
        self.assertTrue(0 <= sysinfo.cpu_used_pct() <= 100)

    def test_memory_in_use(self):
        h = mcp.t_mac_health({})["memory"]
        self.assertTrue(0 < h["used_mb"] < h["ram_gb"] * 1024)
        self.assertEqual(h["used_mb"] + h["available_mb"], h["ram_gb"] * 1024)

    def test_vm_stat_gives_the_same_memory(self):
        saved, sysinfo._vm_stats = sysinfo._vm_stats, lambda: None
        try:
            cli = sysinfo.memory_mb()
        finally:
            sysinfo._vm_stats = saved
        for a, b in zip(cli, sysinfo.memory_mb()):
            self.assertLess(abs(a - b), 1500)

    def test_levels(self):
        def lv(**kw):
            return sysinfo.levels(health(**kw), SETTINGS)
        self.assertEqual(lv(), {"memory": "ok", "disk": "ok", "swap": "ok", "cpu": "ok"})
        self.assertEqual([lv(disk=d)["disk"] for d in (25, 24.9, 10, 9.9)], ["ok", "busy", "busy", "danger"])
        self.assertEqual([lv(pressure=p, disk=d)["memory"] for p, d in (("warning", 18), ("warning", 9), ("critical", 200))],
                         ["busy", "danger", "danger"])
        self.assertEqual([lv(swap=s, disk=d)["swap"] for s, d in ((7000, 200), (14000, 200), (21000, 200), (21000, 12))],
                         ["ok", "busy", "busy", "danger"])
        self.assertEqual(lv(load=20)["cpu"], "busy")

    def test_health_command_has_no_apps(self):
        res = snapshot.dispatch(["health"])
        self.assertEqual(list(res), ["health"])
        self.assertEqual(set(res["health"]["levels"]), {"memory", "disk", "swap", "cpu"})
        self.assertEqual(res["health"]["thresholds"], {"disk_warn_gb": 25.0, "disk_crit_gb": 10.0})


class Apps(unittest.TestCase):
    def test_grouped_by_what_they_run(self):
        for path, name in (
                ("/Applications/Brave Browser.app/Contents/Frameworks/X.framework/Helpers/Brave Browser Helper.app/Contents/MacOS/B", "Brave Browser"),
                ("/Users/x/.local/share/claude/versions/2.1.358", "Claude Code (sesiones)"),
                ("/opt/homebrew/Cellar/ruby/3.4/bin/ruby", "Ruby / Rails"), ("puma", "Ruby / Rails"),
                ("/opt/homebrew/Cellar/node/24/bin/node", "Node / Bun"), ("/usr/bin/python3.12", "Python"),
                ("/opt/homebrew/opt/postgresql@17/bin/postgres", "Postgres"), ("/usr/sbin/cfprefsd", "cfprefsd")):
            self.assertEqual(procmem.group(path)[0], name)

    def test_a_process_that_renames_itself_keeps_its_group(self):
        p = subprocess.Popen(["/bin/bash", "-c", "exec -a user_spec.rb /bin/sleep 20"])
        self.addCleanup(lambda: (p.kill(), p.wait()))
        time.sleep(0.3)
        self.assertEqual(procmem.pid_path(p.pid), "/bin/sleep")

    def test_cpu_is_what_was_used_between_two_readings(self):
        s = procmem.Sampler()
        s.rows()
        me = [k for k in s.cpu if k[0] == os.getpid()][0]
        mine = time.process_time()
        end = time.time() + 0.6
        while time.time() < end:
            pass
        at = s.cpu_at
        used = s.cpu[me]
        s.rows()
        pct = (s.cpu[me] - used) / (s.cpu_at - at) * 100
        # what the system says this process used, not "~100%": a busy Mac gives it less
        real = (time.process_time() - mine) / (s.cpu_at - at) * 100
        self.assertGreater(real, 3)
        self.assertAlmostEqual(pct, real, delta=max(10, real * 0.25))

    def test_shape(self):
        for g in procmem.Sampler().groups()[:5]:
            self.assertEqual(set(g), {"app", "memory_mb", "cpu_pct", "processes", "bundle"})


class Sizes(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = os.path.realpath(self.tmp.name)

    def file(self, rel, kb=8):
        p = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(os.urandom(kb * 1024))
        return p

    def du(self, rel=""):
        return int(subprocess.run(["du", "-sk", os.path.join(self.root, rel)], capture_output=True, text=True).stdout.split()[0])

    def test_one_pass_says_the_same_as_du(self):
        self.file("a/.git/HEAD")
        self.file("a/src/x.js", 40)
        big = self.file("a/node_modules/lib/i.js", 400)
        os.link(big, os.path.join(self.root, "a", "node_modules", "lib", "same.js"))       # hard link: once
        self.file("a/apps/web/.next/c", 100)
        self.file("a/.hidden/node_modules/h", 60)                                             # hidden: not "regenerable"
        self.file("a/.claude/worktrees/w/node_modules/z", 80)
        self.file("group/b/.git/HEAD")
        self.file("loose/file", 300)                                                          # outside any repo
        os.link(big, os.path.join(self.root, "group", "b", "same.js"))                          # …and across repos, once in the root
        got = measure.measure([self.root])
        self.assertEqual(got, measure.measure([self.root], workers=1))
        a, b = (os.path.join(self.root, p) for p in ("a", "group/b"))
        self.assertEqual(set(got["repos"]), {a, b})
        self.assertEqual(got["roots"][self.root], self.du())
        self.assertEqual(got["repos"][a]["total_kb"], self.du("a"))
        self.assertEqual(got["repos"][a]["regen_kb"], sum(map(self.du, ("a/node_modules", "a/apps/web/.next", "a/.claude/worktrees/w/node_modules"))))
        self.assertEqual(sorted(explore.find_repos(self.root)), sorted(got["repos"]))

    def test_old_disk_report_is_served_while_measuring(self):
        saved = (space.CACHE, space.measure_apart, space.agents.SERVING)
        self.addCleanup(lambda: (setattr(space, "CACHE", saved[0]), setattr(space, "measure_apart", saved[1]),
                                 setattr(space.agents, "SERVING", saved[2])))
        space.CACHE = os.path.join(self.root, "space.json")
        calls = []
        space.measure_apart = lambda: calls.append(1) or time.sleep(0.3) or {"mb": 2}
        space.agents.SERVING = True
        space.agents.save_json(space.CACHE, {"v": space.CACHE_VERSION, "at": time.time(), "data": {"mb": 1}})
        self.assertEqual(space.space_data(), {"mb": 1, "stale": False, "refreshing": False})
        space.agents.save_json(space.CACHE, {"v": space.CACHE_VERSION, "at": time.time() - 7 * 3600, "data": {"mb": 1}})
        for _ in range(2):      # asking twice does not measure twice
            self.assertEqual(space.space_data(), {"mb": 1, "stale": True, "refreshing": True})
        self.assertEqual(space.space_data(refresh=True), {"mb": 2, "stale": False, "refreshing": False})
        self.assertEqual(len(calls), 2)

    def test_system_and_swap_come_from_the_startup_container(self):
        gb = 1 << 30
        vol = lambda role, n: {"Roles": [role] if role else [], "CapacityInUse": n * gb}
        cs = [{"Volumes": [vol("Recovery", 2), vol("Preboot", 1)]},
              {"Volumes": [vol("System", 12), vol("Preboot", 9), vol("Recovery", 1), vol("Data", 400), vol("VM", 7)]},
              {"Volumes": [vol(None, 16)]}]
        self.assertEqual(space.split_volumes(cs), {"macos": 22 * 1024, "swap": 7 * 1024})
        self.assertEqual(space.split_volumes(cs[:1]), {})

    def git(self, *a, **kw):
        return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t"] + list(a), cwd=kw.get("cwd"), check=True, capture_output=True, text=True)

    def test_git_facts_are_kept_until_git_writes(self):
        repo = os.path.join(self.root, "r")
        self.git("init", "-q", "-b", "main", repo)
        f = self.file("r/f")
        self.git("add", "f", cwd=repo)
        self.git("commit", "-qm", "x", cwd=repo)
        one = explore.git_facts(repo)
        self.assertEqual((one["branch"], one["dirty"], one["worktrees"]), ("main", 0, 0))
        self.assertIs(explore.git_facts(repo, one), one)
        self.assertIsNot(explore.git_facts(repo, dict(one, at=one["at"] - 3600)), one)          # too old
        with open(f, "w") as fh:
            fh.write("changed")
        time.sleep(0.01)
        self.git("switch", "-qc", "other", cwd=repo)
        two = explore.git_facts(repo, one)
        self.assertEqual((two["branch"], two["dirty"]), ("other", 1))

    def test_a_worktree_in_use_is_not_removed(self):
        repo, wt = os.path.join(self.root, "r"), os.path.join(self.root, "wt")
        self.git("init", "-q", "-b", "main", repo)
        self.file("r/.gitignore")
        with open(os.path.join(repo, ".gitignore"), "w") as fh:
            fh.write(".env\nnode_modules/\n")
        self.git("add", ".", cwd=repo)
        self.git("commit", "-qm", "x", cwd=repo)
        self.git("worktree", "add", "-q", wt, cwd=repo)
        self.file("wt/.env")
        self.file("wt/node_modules/x")
        facts = explore.git_facts(wt)
        self.assertEqual((facts["branch"], any(facts["sig"])), ("wt", True))
        self.assertIs(explore.git_facts(wt, facts), facts)          # its .git is a file: the cache works there too
        saved = explore.session_cwds
        self.addCleanup(lambda: setattr(explore, "session_cwds", saved))
        explore.session_cwds = lambda: [os.path.join(wt, "src")]
        r = explore.remove_worktree(repo, wt)
        self.assertFalse(r["ok"])
        self.assertIn("La está usando una sesión", r["message"])
        self.assertTrue(os.path.isdir(wt))
        explore.session_cwds = lambda: [wt + "-other"]
        r = explore.remove_worktree(repo, wt)
        self.assertTrue(r["ok"], r)
        self.assertIn(".env", r["message"])
        self.assertFalse(os.path.isdir(wt))

    def test_database_activity(self):
        saved = explore.DB_ACTIVITY
        self.addCleanup(lambda: setattr(explore, "DB_ACTIVITY", saved))
        explore.DB_ACTIVITY = os.path.join(self.root, "db.json")
        look = lambda **c: explore.db_last_used(c, self.root, {})
        look(a=10, b=5)
        got = look(a=11, b=5)
        self.assertEqual((got["a"]["exact"], got["b"]["exact"]), (True, False))
        self.assertEqual(look(a=2)["a"]["last"], got["a"]["last"])            # Postgres restarted its count: not a use
        self.assertEqual(set(explore.agents.load_json(explore.DB_ACTIVITY, {})), {"a"})   # b no longer exists


class Cores(unittest.TestCase):
    def test_kinds_of_core_by_name(self):
        import machine
        m4 = {"hw.physicalcpu": "12", "hw.nperflevels": "2", "hw.perflevel0.name": "Performance", "hw.perflevel0.physicalcpu": "8",
              "hw.perflevel1.name": "Efficiency", "hw.perflevel1.physicalcpu": "4"}
        read = lambda values: lambda name: values.get(name, "")
        self.assertEqual(machine.cores(read(m4)), {"total": 12, "performance": 8, "efficiency": 4})
        self.assertEqual(machine.cores(read({"hw.ncpu": "8"})), {"total": 8, "performance": None, "efficiency": None})
        self.assertIsNone(machine.cores(read({})))


if __name__ == "__main__":
    unittest.main()
