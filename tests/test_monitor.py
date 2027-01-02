"""The watchman's loop, for real, on a Mac made up by fake `sysctl` and `df` commands."""
import json
import os
import shutil
import signal
import subprocess
import tempfile
import time
import unittest

from helpers import ROOT

HOGS = "#!/bin/bash\nexit 0\n"

# Two rounds of 3 s. A gap of half as much again counts as a Mac that slept, so with rounds of 1 s a busy Mac failed the test.
TREND = {"MON_INTERVAL": 3, "MC_TREND_SECS": 6}


class Loop(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        d = self.tmp.name
        self.root, self.home, self.fake = (os.path.join(d, n) for n in ("root", "home", "fake"))
        shutil.copytree(os.path.join(ROOT, "bin"), os.path.join(self.root, "bin"), ignore=shutil.ignore_patterns("__pycache__"))
        for f in ("config.sh", "pricing.json"):
            shutil.copy(os.path.join(ROOT, f), self.root)
        self.state = os.path.join(self.home, "Library", "Application Support", "mac-care")
        os.makedirs(self.state)
        os.makedirs(self.fake)
        # the app is "running", so no real banner; nothing slow or real is started
        self.script("pgrep", "exit 0")
        self.script("osascript", "exit 0")
        self.script("last", "exit 0")
        self.script("sysctl", 'read -r p a s < "%s/now"; printf "%%s\\n%%s\\ntotal = 9216.00M  used = %%s.00M  free = 1.00M  (encrypted)\\n" "$p" "$a" "$s"' % self.fake)
        self.script("df", 'read -r p a s g < "%s/now"; echo "Filesystem 1024-blocks Used Available Capacity iused ifree %%iused Mounted on"; '
                          'echo "/dev/disk3s5 482797652 1 $(( g * 1048576 )) 97%% 1 1 1%% /System/Volumes/Data"' % self.fake)
        with open(os.path.join(self.root, "bin", "watch.sh"), "w") as f:
            f.write(HOGS)

    def script(self, name, body):
        p = os.path.join(self.fake, name)
        with open(p, "w") as f:
            f.write("#!/bin/bash\n%s\n" % body)
        os.chmod(p, 0o755)

    def now(self, pressure=1, avail=60, swap=1000, disk=200):
        with open(os.path.join(self.fake, "tmp"), "w") as f:
            f.write("%d %d %d %d\n" % (pressure, avail, swap, disk))
        os.replace(os.path.join(self.fake, "tmp"), os.path.join(self.fake, "now"))

    def start(self, **conf):
        conf = dict({"MON_INTERVAL": 1, "MEM_WARN_SECS": 1, "SAMPLE_SECS": 9999, "ALERT_CLEAR_MIN": 0, "ACTIVITY": 0}, **conf)
        with open(os.path.join(self.state, "local.sh"), "w") as f:
            f.write("".join("%s=%s\n" % kv for kv in conf.items()))
        env = {"HOME": self.home, "PATH": self.fake + ":/usr/bin:/bin:/usr/sbin:/sbin", "MC_PYTHON": "/usr/bin/python3", "USER": "x", "MC_LANG": "es"}
        p = subprocess.Popen(["/bin/bash", os.path.join(self.root, "bin", "monitor.sh")], env=env, start_new_session=True,
                             stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)

        def stop():
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            p.communicate()
        self.addCleanup(stop)
        return p

    def rows(self):
        try:
            with open(os.path.join(self.state, "alerts.jsonl")) as f:
                return [json.loads(l) for l in f]
        except OSError:
            return []

    def wait(self, n, secs=15):
        """The kinds of the first n alerts, plus any that came in the next 1.5 s."""
        end = time.time() + secs
        while len(self.rows()) < n and time.time() < end:
            time.sleep(0.1)
        time.sleep(1.5)
        return [r["kind"] for r in self.rows()]

    def test_an_account_about_to_run_out_is_read_sooner_and_told_once(self):
        calls = os.path.join(self.tmp.name, "calls")
        with open(os.path.join(self.root, "bin", "agents.py"), "w") as f:
            f.write("import sys\nif __name__ == '__main__':\n    with open(%r, 'a') as f:\n        f.write(' '.join(sys.argv[1:]) + '\\n')\n"
                    "    print('limit-p-five_hour-1-90\\tlimit-p-five_hour\\tCuenta p: se agota ~16:40\\tx')\n" % calls)
        self.script("pgrep", 'case "$*" in *agents.py*) exit 1;; esac')          # the app is running, no other reading is
        with open(os.path.join(self.state, "limits.json"), "w") as f:             # read just now
            f.write("{}")
        self.now()
        self.start(LIMIT_PROBES=1, LIMITS_EVERY=600, LIMITS_SOONER=2)
        time.sleep(4)
        self.assertFalse(os.path.exists(calls))                                   # nobody is running out: every half an hour
        with open(os.path.join(self.state, "limits-hurry"), "w") as f:
            f.write("p")
        self.assertEqual(self.wait(1), ["limit-p-five_hour"])
        time.sleep(2.5)
        with open(calls) as f:
            asked = f.read().splitlines()
        self.assertGreaterEqual(len(asked), 2)
        self.assertEqual(asked[0], "limits --refresh --alerts 90 --soon 60")
        self.assertEqual(len(self.rows()), 1)                                     # the same window, once

    def test_pressure_with_disk_to_spare_is_a_warning(self):
        self.now(pressure=2, disk=100)
        self.start()
        self.assertEqual(self.wait(1), ["mem-warn"])

    def test_pressure_with_little_disk_is_not_critical_until_10_gb(self):
        self.now(pressure=2, disk=18)
        self.start()
        self.assertEqual(sorted(self.wait(2)), ["disk-warn", "mem-warn"])
        self.now(pressure=2, disk=9)
        self.assertEqual(sorted(self.wait(4)[2:]), ["disk-critical", "mem-critical"])
        self.assertFalse(any(r.get("quiet") for r in self.rows()[2:]))

    def test_kernel_critical_is_critical_at_once(self):
        self.now(pressure=4, disk=100)
        self.start(MEM_WARN_SECS=999)
        self.assertEqual(self.wait(1), ["mem-critical"])

    def test_disk_falling_fast_is_told_before_it_is_full(self):
        self.now(disk=40)
        self.start(**TREND)
        time.sleep(3)
        self.now(disk=30)
        self.assertEqual(self.wait(1)[0], "disk-critical")
        self.assertIn("muy rápido", self.rows()[0]["title"])

    def test_swap_growing_fast_with_little_disk_is_critical(self):
        self.now(disk=20, swap=1000)
        self.start(**TREND)
        self.assertEqual(self.wait(1), ["disk-warn"])
        self.now(disk=20, swap=6000)
        self.assertEqual(self.wait(2)[:2], ["disk-warn", "mem-critical"])

    def test_it_restarts_when_the_settings_change_and_writes_no_errors(self):
        self.now()
        p = self.start()
        time.sleep(2.5)
        self.assertIsNone(p.poll())
        with open(os.path.join(self.state, "settings.sh"), "w") as f:
            f.write("GUARD_ENABLED=0\n")
        self.assertEqual(p.wait(timeout=10), 0)
        self.assertEqual(p.stderr.read(), "")

    def test_no_here_strings_in_what_the_loop_runs(self):
        for f in ("monitor.sh", "lib.sh", "watch.sh"):      # they need a temporary file, i.e. free disk
            with open(os.path.join(ROOT, "bin", f)) as fh:
                self.assertNotIn("<<<", fh.read(), f)


if __name__ == "__main__":
    unittest.main()
