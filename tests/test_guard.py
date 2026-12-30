"""Memory guard: what it may touch, pausing and resuming for real (on a `sleep`), and undo safety."""
import os
import signal
import subprocess
import tempfile
import threading
import time
import unittest
import unittest.mock

from helpers import ROOT  # noqa: F401  (puts bin/ on the path)
import guard


def state_of(pid):
    return subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()


def conf(**kw):
    c = {"enabled": True, "pause": {"builds", "apps"}, "apps": {"Simulator"}, "never": set(), "max_s": 900,
         "reserve_gb": 0, "disk_swap_min": 25, "disk_crit": 10}
    c.update(kw)
    return c


class Selection(unittest.TestCase):
    def setUp(self):
        self.saved = (guard.front_pid, guard.proc_table)
        guard.front_pid = lambda: 900

    def tearDown(self):
        guard.front_pid, guard.proc_table = self.saved

    def table(self):
        uid = os.getuid()
        row = lambda path, args="", mb=500, ppid=1, u=uid: {"ppid": ppid, "uid": u, "mb": mb, "stat": "S", "path": path, "args": args}
        return {
            500: row("/opt/homebrew/bin/node", "node node_modules/.bin/next build"),
            501: row("/opt/homebrew/bin/node", "node node_modules/.bin/next dev"),          # a dev server is not a build
            502: row("/opt/homebrew/bin/node", "node webpack --watch", mb=50),             # too small
            503: row("/usr/bin/cargo", "cargo build"),                                      # system path: protected
            504: row("/Users/x/.cargo/bin/cargo", "cargo build", u=uid + 1),                # another user
            600: row("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"),
            900: row("/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"),       # in front
            150: row("/opt/homebrew/bin/node", "node tsc"),                                 # pid < 200
            700: row("/opt/homebrew/opt/postgresql@17/bin/postgres"),                       # database
        }

    JAVA = "/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home/bin/java"

    def test_gradle_and_kotlin_daemons_are_builds_but_other_java_is_not(self):
        t = self.table()
        row = lambda args: dict(t[500], path=self.JAVA, args="java " + args)
        t = {900: t[900], 800: row("-Xmx4g org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.10"),
             801: row("-cp x org.jetbrains.kotlin.daemon.KotlinCompileDaemon --daemon-runFilesPath y"), 802: row("-jar server.jar")}
        got = guard.candidates(conf(), t)
        self.assertEqual([(c["key"], c["pids"]) for c in got], [("build:Gradle / Kotlin", [800, 801])])

    def test_android_emulator_is_an_app(self):
        t = self.table()
        t = {900: t[900], 810: dict(t[500], path="/Users/x/Library/Android/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64")}
        got = guard.candidates(conf(apps={"Android Emulator"}), t)
        self.assertEqual([c["key"] for c in got], ["app:Android Emulator"])

    def test_two_builds_of_the_same_tool_are_one_item(self):
        t = self.table()
        t[505] = dict(t[500], args="node node_modules/.bin/tsc -p .")
        got = {c["key"]: c["pids"] for c in guard.candidates(conf(), t)}
        self.assertEqual(got["build:node"], [500, 505])

    def test_only_allowed_categories_and_processes(self):
        got = {c["key"]: c["pids"] for c in guard.candidates(conf(), self.table())}
        self.assertEqual(got, {"build:node": [500], "app:Simulator": [600]})

    def test_front_app_and_never_list_are_skipped(self):
        guard.front_pid = lambda: 600
        got = {c["key"] for c in guard.candidates(conf(), self.table())}
        self.assertNotIn("app:Simulator", got)
        guard.front_pid = lambda: 900
        got = {c["key"] for c in guard.candidates(conf(never={"Simulator"}), self.table())}
        self.assertNotIn("app:Simulator", got)


class PauseResume(unittest.TestCase):
    def setUp(self):
        self.p = subprocess.Popen(["/bin/sleep", "60"])
        self.tmp = tempfile.TemporaryDirectory()
        self.saved = (guard.STATE_FILE, guard.HISTORY_FILE, guard.candidates, guard.agents.notify)
        self.saved_more = (guard.LOCK_FILE, guard.save, guard.same_process, guard.os.kill)
        guard.LOCK_FILE = os.path.join(self.tmp.name, "guard.lock")
        guard.STATE_FILE = os.path.join(self.tmp.name, "paused.json")
        guard.HISTORY_FILE = os.path.join(self.tmp.name, "history.json")
        guard.agents.notify = lambda *a, **k: None
        item = {"key": "test:sleep", "name": "sleep", "what": "builds", "pids": [self.p.pid], "mb": 300}
        guard.candidates = lambda c, procs=None: [dict(item)]

    def tearDown(self):
        self.p.kill()
        self.p.wait()
        guard.STATE_FILE, guard.HISTORY_FILE, guard.candidates, guard.agents.notify = self.saved
        guard.LOCK_FILE, guard.save, guard.same_process, guard.os.kill = self.saved_more
        self.tmp.cleanup()

    def test_critical_pauses_and_calm_resumes(self):
        guard.step(2, conf())
        time.sleep(0.1)
        self.assertTrue(state_of(self.p.pid).startswith("T"))
        guard.step(0, conf())
        time.sleep(0.1)
        self.assertFalse(state_of(self.p.pid).startswith("T"))
        self.assertFalse(os.path.exists(guard.STATE_FILE))

    def test_holding_gives_back_without_looking(self):
        guard.step(2, conf())
        time.sleep(0.1)       # a signal takes a moment to show
        self.assertIn("T", state_of(self.p.pid))
        with unittest.mock.patch.object(guard, "candidates", side_effect=AssertionError("searched")):
            guard.step(2, conf(), look=False)
            self.assertIn("T", state_of(self.p.pid))           # not due yet
            guard.step(2, conf(max_s=0), look=False)
        time.sleep(0.1)
        self.assertNotIn("T", state_of(self.p.pid))

    def test_expired_pause_comes_back_and_is_not_repaused(self):
        guard.step(2, conf())
        guard.step(2, conf(max_s=0))      # still critical, but it was paused for "too long"
        time.sleep(0.1)
        self.assertFalse(state_of(self.p.pid).startswith("T"))

    def test_disabled_guard_undoes_everything(self):
        guard.step(2, conf())
        guard.step(2, conf(enabled=False))
        time.sleep(0.1)
        self.assertFalse(state_of(self.p.pid).startswith("T"))

    def test_record_is_on_disk_before_the_signal(self):
        seen, real = [], os.kill

        def kill(pid, sig):
            if sig == signal.SIGSTOP:
                seen.append([p["pid"] for r in guard.load(guard.STATE_FILE, []) for p in r["pids"]])
            return real(pid, sig)
        guard.os.kill = kill
        guard.step(2, conf())
        self.assertEqual(seen, [[self.p.pid]])

    def test_nothing_is_paused_if_the_record_cannot_be_written(self):
        guard.STATE_FILE = os.path.join(self.tmp.name, "file", "paused.json")
        open(os.path.join(self.tmp.name, "file"), "w").close()      # its folder is a file: every write fails
        with self.assertRaises(OSError):
            guard.step(2, conf())
        self.assertFalse(state_of(self.p.pid).startswith("T"))

    def test_record_is_kept_until_the_resume_works(self):
        guard.step(2, conf())
        guard.same_process = lambda p: None         # `ps` could not answer
        self.assertEqual(guard.resume_all("test")["failed"], ["sleep"])
        self.assertTrue(guard.load(guard.STATE_FILE, []))
        guard.same_process = self.saved_more[2]
        self.assertEqual(guard.resume_all("test"), {"resumed": 1, "failed": []})
        time.sleep(0.1)
        self.assertFalse(state_of(self.p.pid).startswith("T"))
        self.assertFalse(os.path.exists(guard.STATE_FILE))

    def test_failed_docker_unpause_is_tried_again(self):
        docker = os.path.join(self.tmp.name, "docker")
        with open(docker, "w") as f:
            f.write("#!/bin/sh\n[ \"$1\" = ps ] && [ -e \"$0.paused\" ] && echo abc\nexit 0\n")
        os.chmod(docker, 0o755)
        open(docker + ".paused", "w").close()
        rec = {"key": "docker", "name": "d", "how": "stop", "at": time.time(), "mb": 0, "docker": docker, "containers": ["abc", "def"]}
        self.assertEqual(guard.undo(rec)["containers"], ["abc"])
        os.remove(docker + ".paused")
        self.assertIsNone(guard.undo(rec))

    def test_resume_while_a_step_runs_leaves_nothing_paused(self):
        # the step holds the lock while it looks for candidates; the resume must wait and see its record
        def slow(c, procs=None):
            time.sleep(0.5)
            return [{"key": "k", "name": "sleep", "what": "builds", "pids": [self.p.pid], "mb": 300}]
        guard.candidates = slow

        def step():
            with guard.locked():
                guard.step(2, conf())
        t = threading.Thread(target=step)
        t.start()
        time.sleep(0.2)
        self.assertEqual(guard.resume_all("test")["resumed"], 1)
        t.join()
        time.sleep(0.1)
        self.assertFalse(state_of(self.p.pid).startswith("T"))

    def test_low_priority_is_undone_after_a_pause_too(self):
        guard.step(1, conf())
        guard.step(2, conf())
        self.assertEqual([r["how"] for r in guard.load(guard.STATE_FILE, [])], ["bg", "stop"])
        self.assertEqual(len(guard.status(conf())["paused"]), 1)
        guard.step(0, conf())
        self.assertFalse(os.path.exists(guard.STATE_FILE))

    def test_reused_pid_is_not_touched(self):
        rec = {"key": "x", "name": "x", "how": "stop", "at": 0, "mb": 0, "pids": [{"pid": self.p.pid, "start": "otra hora"}]}
        os.kill(self.p.pid, signal.SIGSTOP)   # paused by hand
        guard.undo(rec)
        time.sleep(0.1)
        self.assertTrue(state_of(self.p.pid).startswith("T"))
        os.kill(self.p.pid, signal.SIGCONT)


class Settings(unittest.TestCase):
    def test_quoted_values_with_spaces_and_commas(self):
        with tempfile.TemporaryDirectory() as d:
            saved, guard.agents.STATE = guard.agents.STATE, d
            try:
                with open(os.path.join(d, "settings.sh"), "w") as f:
                    f.write('GUARD_ENABLED=1\nGUARD_APPS="Simulator,Brave Browser"\nGUARD_PAUSE=\'builds,docker\'\n')
                c = guard.conf()
            finally:
                guard.agents.STATE = saved
        self.assertTrue(c["enabled"])
        self.assertEqual(c["apps"], {"Simulator", "Brave Browser"})
        self.assertEqual(c["pause"], {"builds", "docker"})


class PauseByRequest(unittest.TestCase):
    """The MCP tools pause_process and resume_process, on a real `sleep`."""
    def setUp(self):
        import mcp_server
        self.mcp = mcp_server
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.p = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(lambda: (self.p.kill(), self.p.wait()))
        for name, value in (("STATE_FILE", os.path.join(self.tmp.name, "paused.json")), ("LOCK_FILE", os.path.join(self.tmp.name, "lock")),
                            ("HISTORY_FILE", os.path.join(self.tmp.name, "history.json")), ("conf", lambda: self.c),
                            ("candidates", lambda c: [{"key": "app:Prueba", "name": "Prueba", "what": "apps", "pids": [self.p.pid], "mb": 300}])):
            self.addCleanup(setattr, guard, name, getattr(guard, name))
            setattr(guard, name, value)
        self.c = conf()

    def test_two_steps_pause_and_resume(self):
        ask = self.mcp.t_pause_process({"pid": self.p.pid})
        self.assertEqual(ask["would_pause"]["name"], "Prueba")
        self.assertNotIn("T", state_of(self.p.pid))
        self.assertIn("refused", self.mcp.t_pause_process({"pid": self.p.pid, "confirm": True}))      # no token
        self.assertNotIn("T", state_of(self.p.pid))
        done = self.mcp.t_pause_process({"pid": self.p.pid, "confirm": True, "confirm_token": ask["confirm_token"]})
        self.assertEqual(done["paused"], "Prueba")
        self.assertIn("T", state_of(self.p.pid))
        self.assertEqual(self.mcp.t_pause_process({"pid": self.p.pid})["refused"], "already paused")
        back = self.mcp.t_resume_process({})
        self.assertIn("T", state_of(self.p.pid))
        self.assertEqual(self.mcp.t_resume_process({"confirm": True, "confirm_token": back["confirm_token"]})["resumed"], 1)
        self.assertNotIn("T", state_of(self.p.pid))

    def test_only_what_the_user_allowed(self):
        self.assertIn("refused", self.mcp.t_pause_process({"pid": os.getpid()}))
        self.c = conf(enabled=False)
        self.assertIn("guard is off", self.mcp.t_pause_process({"pid": self.p.pid})["refused"])


if __name__ == "__main__":
    unittest.main()
