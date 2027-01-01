"""Regressions for the 2026-10-21 audit: argument mapping, confirmation tokens,
uninstaller matching, shell-safe logging and alert cooldowns."""
import json
import os
import subprocess
import tempfile
import unittest
import unittest.mock

from helpers import ROOT

import mcp_server as mcp
import snapshot


class DispatchArguments(unittest.TestCase):
    """The helper must hand each command exactly its own arguments (an off-by-one purged every
    quarantine batch instead of the chosen one)."""

    def test_arguments_reach_the_handler(self):
        import quarantine
        calls = []
        saved = (quarantine.purge, quarantine.restore, snapshot.clean_preview, snapshot.close_idle)
        quarantine.purge = lambda b=None: calls.append(("purge", b))
        quarantine.restore = lambda b: calls.append(("restore", b))
        snapshot.clean_preview = lambda c: calls.append(("preview", c))
        snapshot.close_idle = lambda p: calls.append(("close", p))
        try:
            for argv in (["quarantine-purge", "B1"], ["quarantine-purge"], ["quarantine-restore", "B2"],
                         ["clean-preview", "caches", "deps"], ["close-idle", "1", "2"]):
                snapshot.dispatch(argv)
        finally:
            quarantine.purge, quarantine.restore, snapshot.clean_preview, snapshot.close_idle = saved
        self.assertEqual(calls, [("purge", "B1"), ("purge", None), ("restore", "B2"),
                                 ("preview", ["caches", "deps"]), ("close", [1, 2])])


class IslandProposals(unittest.TestCase):
    """The app's chat may only propose changes to the island; other clients do not even see the tools."""

    def test_only_the_app_gets_them(self):
        self.assertFalse(set(mcp.APP_TOOLS) & set(mcp.TOOLS))

    def test_checks_what_is_proposed(self):
        ok = mcp.t_propose_island({"left": ["battery"], "faces": ["😺", "😸", "🙀", "😿", "😾"], "style": "face", "enabled": True})
        self.assertIn("NOT applied", ok["status"])
        for bad in ({}, {"left": ["gpu"]}, {"left": ["cpu", "cpu"]}, {"faces": ["😺"]}, {"enabled": 1}, {"left": "cpu"},
                    {"left": [["cpu"]]}, {"style": "big"}, {"command": "rm"}):
            with self.assertRaises(ValueError, msg=str(bad)):
                mcp.t_propose_island(bad)

    def test_proposing_sessions_closes_nothing(self):
        p = subprocess.Popen(["/bin/sleep", "30"])
        live = {"sessions": [{"pid": p.pid, "project": "web"}]}
        try:
            with unittest.mock.patch.object(mcp.agents, "live_data", return_value=live):
                r = mcp.t_propose_sessions({"action": "close", "pids": [p.pid]})
                self.assertIn("NOT done", r["status"])
                self.assertEqual(r["sessions"], [{"pid": p.pid, "project": "web"}])
                for bad in ({}, {"action": "close"}, {"action": "close", "pids": []}, {"action": "close", "pids": [1]}, {"action": "kill", "pids": [p.pid]},
                            {"action": "close", "pids": [p.pid, p.pid]}, {"action": "close", "pids": [True]}, {"action": "close", "pids": str(p.pid)}):
                    with self.assertRaises(ValueError, msg=str(bad)):
                        mcp.t_propose_sessions(bad)
                live["sessions"][0]["kind"] = "remote-control"
                with self.assertRaises(ValueError):
                    mcp.t_propose_sessions({"action": "close", "pids": [p.pid]})
            self.assertIsNone(p.poll())
        finally:
            p.kill()
            p.wait()


class ConfirmTokens(unittest.TestCase):
    def test_clean_needs_the_dry_run_token(self):
        r = mcp.t_clean_regenerable({"categories": ["caches"], "dry_run": False})
        self.assertIn("refused", r)
        self.assertIn("refused", mcp.t_clean_regenerable({"categories": ["caches"], "dry_run": False, "confirm_token": "x"}))

    def test_token_is_bound_and_single_use(self):
        tok = mcp._issue(("clean", ("caches",)))
        self.assertFalse(mcp._redeem(tok, ("clean", ("deps",))))   # wrong action: refused and burnt
        tok = mcp._issue(("clean", ("caches",)))
        self.assertTrue(mcp._redeem(tok, ("clean", ("caches",))))
        self.assertFalse(mcp._redeem(tok, ("clean", ("caches",))))

    def test_stop_without_token_is_refused(self):
        p = subprocess.Popen(["/bin/sleep", "30"])
        try:
            preview = mcp.t_stop_process({"pid": p.pid})
            self.assertIn("confirm_token", preview)
            self.assertIn("refused", mcp.t_stop_process({"pid": p.pid, "confirm": True}))
            self.assertIsNone(p.poll())
        finally:
            p.kill()


class StopFromApp(unittest.TestCase):
    def setUp(self):
        self.p = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(lambda: (self.p.kill(), self.p.wait()))

    def test_a_pid_that_now_belongs_to_another_program_is_not_stopped(self):
        r = snapshot.dispatch(["stop", str(self.p.pid), "Mon Dec 28 01:00:00 2020"])
        self.assertEqual(r, {"ok": False, "error": "Ese programa ya terminó", "still_running": False, "name": "sleep"})
        self.assertIsNone(self.p.poll())

    def test_the_same_process_is_stopped(self):
        import threading
        threading.Thread(target=self.p.wait).start()         # reap it, as its real parent would
        r = snapshot.dispatch(["stop", str(self.p.pid), mcp._proc_start(self.p.pid)])
        self.assertEqual(r, {"ok": True, "error": None, "still_running": False, "name": "sleep"})

    def test_gone_and_protected(self):
        self.p.kill()
        self.p.wait()
        self.assertFalse(snapshot.dispatch(["stop", str(self.p.pid), "x"])["ok"])
        r = snapshot.dispatch(["stop", "1"])
        self.assertEqual((r["ok"], r["still_running"]), (False, True))


class Redaction(unittest.TestCase):
    def call(self, value):
        mcp.TOOLS["_t"] = (lambda _: value, "", {}, {})
        try:
            return mcp.call_tool("_t", {})["content"][0]["text"]
        finally:
            del mcp.TOOLS["_t"]

    def test_numbers_and_our_own_token_survive(self):
        v = {"tokens": 1234, "context_tokens": 9, "by": {"m": {"tokens": 5, "cache_read": 7}}, "confirm_token": "ab12cd34"}
        self.assertEqual(json.loads(self.call(v)), v)

    def test_credentials_are_masked_wherever_they_are(self):
        v = {"command": "psql postgres://u:hunter2@h/db --token abc123", "list": ["API_KEY=zzz9"], "password": "p4ss", "n": {"api_key": "k1"}}
        out = self.call(v)
        for secret in ("hunter2", "abc123", "zzz9", "p4ss", "k1"):
            self.assertNotIn(secret, out)
        self.assertNotIn("zzz9", self.call("log line API_KEY=zzz9"))


class CleanPreview(unittest.TestCase):
    """The preview must promise exactly what safe_rm will accept."""

    def clean(self, home, *args):
        env = dict(os.environ, HOME=home, PATH="/usr/bin:/bin:/usr/sbin:/sbin", DEV_ROOT=os.path.join(home, "Dev"))
        return subprocess.run([os.path.join(ROOT, "bin", "clean.sh")] + list(args), capture_output=True, text=True, env=env).stdout

    def test_gradle_caches_are_previewed_and_deleted(self):
        with tempfile.TemporaryDirectory() as home:
            gradle = os.path.join(home, ".gradle", "caches", "modules")
            os.makedirs(gradle)
            keep = os.path.join(home, ".gradle", "gradle.properties")
            open(keep, "w").close()
            self.assertIn(".gradle/caches", self.clean(home, "--dry-run", "pkg"))
            self.assertTrue(os.path.isdir(gradle))
            self.clean(home, "pkg")
            self.assertFalse(os.path.exists(gradle))
            self.assertTrue(os.path.exists(keep))

    def test_a_preview_or_a_typo_never_deletes(self):
        with tempfile.TemporaryDirectory() as home:
            gradle = os.path.join(home, ".gradle", "caches", "modules")
            os.makedirs(gradle)
            for args in (("pkg", "--dry-run"), ("pkg", "--dry-run", "builds")):
                self.assertIn(".gradle/caches", self.clean(home, *args), args)
                self.assertTrue(os.path.isdir(gradle), args)
            for args in (("pkg", "--dryrun"), ("pkg", "nope"), ("pkg", ""), ("--dry-run",), ()):
                self.assertEqual(self.clean(home, *args).count("→"), 0, args)
                self.assertTrue(os.path.isdir(gradle), args)

    def test_preview_and_real_run_share_the_rule(self):
        with tempfile.TemporaryDirectory() as home:
            ok = [home + p for p in ("/a/b/c", "/.gradle/caches", "/Library/Caches/x")]
            bad = [home, home + "/", home + "/a", home + "/a/b", home + "/a/b/../../..", home + "/.gradle", "/", "/etc/a/b/c", "/opt/homebrew/x", ""]
            r = subprocess.run(["/bin/bash", "-c", 'source "$1/bin/lib.sh"; shift; for p in "$@"; do rm_allowed "$p" && echo "$p"; done', "_", ROOT]
                               + ok + bad, capture_output=True, text=True, env=dict(os.environ, HOME=home))
            self.assertEqual(r.stdout.splitlines(), ok)

    def test_excluded_folder_itself_is_protected(self):
        r = subprocess.run(["/bin/bash", "-c", 'source "$1/bin/lib.sh"; EXCLUDE=("/work/repo/"); is_excluded /x/work/repo && echo yes; '
                            'is_excluded /x/work/repo2 || echo no', "_", ROOT], capture_output=True, text=True)
        self.assertEqual(r.stdout.split(), ["yes", "no"])


class ShellSafety(unittest.TestCase):
    def test_log_does_not_run_names(self):
        import agents
        with tempfile.TemporaryDirectory() as d:
            saved, agents.LOG_FILE = agents.LOG_FILE, os.path.join(d, "x.log")
            marker = os.path.join(d, "pwned")
            try:
                agents.log('reason=$(touch %s) `touch %s`' % (marker, marker))
            finally:
                agents.LOG_FILE = saved
            self.assertFalse(os.path.exists(marker))

    def test_uninstaller_refuses_globs_and_missing_apps(self):
        sh = os.path.join(ROOT, "bin", "uninstall-app.sh")
        for name in ("*", "a/b", "..", "No Such App 123"):
            r = subprocess.run([sh, name], capture_output=True, text=True)
            self.assertNotEqual(r.returncode, 0, name)

    def test_empty_cooldown_file_does_not_kill_the_caller(self):
        with tempfile.TemporaryDirectory() as d:
            open(os.path.join(d, "alert-x"), "w").close()
            r = subprocess.run(["/bin/bash", "-c", 'source "$1/bin/lib.sh"; MC_STATE="$2"; cooling x 60; echo alive',
                                "_", ROOT, d], capture_output=True, text=True)
            self.assertIn("alive", r.stdout)


if __name__ == "__main__":
    unittest.main()
