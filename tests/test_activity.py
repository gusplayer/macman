"""Time at the Mac: what the watchman writes, how it adds up and what is read from the system log."""
import datetime
import json
import os
import subprocess
import tempfile
import time
import unittest

from helpers import ROOT
import activity


def ts(text):
    return int(time.mktime(time.strptime(text, "%Y-%m-%d %H:%M:%S")))


def change(at, pid, old, new, age):
    """The two lines powerd writes."""
    head = "2026-12-30 %s.123 Df powerd[%d:1a2b] [com.apple.powerd:systemLoad] " % (at, pid)
    return [head + "Activity changes from 0x%x to 0x%x. UseActiveState:%d" % (old, new, new & 1),
            head + "hidActive:0 displayOff:0 assertionActivityValid:1 now:0x%x  hid_ts:0x%x assertion_ts:0x0" % (90000, 90000 - age)]


class Adding(unittest.TestCase):
    def test_short_pauses_join_and_overlaps_count_once(self):
        self.assertEqual(activity.merge([(1000, 1100), (1400, 1500), (1050, 1200), (1801, 1900)], 300), [[1000, 1500], [1801, 1900]])

    def test_a_stretch_over_midnight_counts_in_both_days(self):
        rows = activity.by_day([[ts("2026-12-29 23:50:00"), ts("2026-12-30 00:20:00")]], 2, datetime.date(2026, 12, 30))
        self.assertEqual([r["secs"] for r in rows], [600, 1200])
        self.assertEqual(rows[1]["first"], ts("2026-12-30 00:00:00"))

    def test_a_day_without_use(self):
        r = activity.by_day([], 1, datetime.date(2026, 12, 30))[0]
        self.assertEqual((r["secs"], r["first"], r["spans"]), (0, None, []))

    def test_hours(self):
        self.assertEqual([activity.hours(s) for s in (59, 720, 3600, 16800)], ["0 min", "12 min", "1 h 00 min", "4 h 40 min"])

    def test_days_must_be_a_number(self):
        for bad in ([], ["x"], ["0"]):
            r = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "bin", "activity.py"), "--days"] + bad, capture_output=True)
            self.assertEqual(r.returncode, 2)


class SystemLog(unittest.TestCase):
    def parse(self, *rows, sign=None, now="2026-12-30 20:00:00"):
        rows = (("00:00:01", rows[0][1], 0xffff, rows[0][2], 0),) + rows      # whole from the start
        out = activity.parse([l for r in rows for l in change(*r)], ts(now), lambda pid, t: sign and ts("2026-12-30 " + sign))
        return [tuple(time.strftime("%H:%M:%S", time.localtime(x)) for x in s) for s in out]

    def test_ends_at_the_last_touch_not_when_it_is_noticed(self):
        self.assertEqual(self.parse(("07:00:00", 358, 0, 1, 0), ("07:30:00", 358, 1, 0, 300)), [("07:00:00", "07:25:00")])

    def test_other_levels_do_not_cut_it(self):
        self.assertEqual(self.parse(("07:00:00", 358, 0, 1, 0), ("07:10:00", 358, 1, 0x11, 9), ("07:10:05", 358, 0x11, 1, 14),
                                    ("07:30:00", 358, 1, 6, 300)), [("07:00:00", "07:25:00")])

    def test_a_freeze_ends_it_at_the_last_sign_of_life(self):
        self.assertEqual(self.parse(("08:48:14", 358, 0, 1, 0), ("08:53:04", 54, 0xffff, 1, 17), ("08:58:09", 54, 1, 0, 322), sign="08:50:30"),
                         [("08:48:14", "08:50:30")])      # and the start with nobody there does not count

    def test_days_with_missing_pieces_are_left_out(self):
        self.assertEqual(self.parse(("06:38:05", 358, 0, 1, 0), ("21:38:09", 358, 0, 1, 0), ("22:00:00", 358, 1, 0, 300)), [])
        lines = change("07:00:00", 358, 0, 1, 0) + change("07:30:00", 358, 1, 0, 300)      # what was before is unknown
        self.assertEqual(activity.parse(lines, ts("2026-12-30 20:00:00")), [])

    def test_the_watchmans_samples_say_when_it_froze(self):
        with tempfile.TemporaryDirectory() as state:
            os.makedirs(os.path.join(state, "metrics"))
            with open(os.path.join(state, "metrics", "2026-12-30.csv"), "w") as f:
                f.write("ts,pressure\n2026-12-30 13:14:10,1\n2026-12-30 13:15:11,2\n2026-12-30 13:18:00,1\n")
            was, activity.agents.STATE = activity.agents.STATE, state
            try:
                self.assertEqual(activity.last_sample(ts("2026-12-30 13:16:30")), ts("2026-12-30 13:15:11"))
                self.assertIsNone(activity.last_sample(ts("2026-12-28 13:16:30")))
            finally:
                activity.agents.STATE = was

    def test_still_there(self):
        self.assertEqual(self.parse(("19:00:00", 358, 0, 1, 0)), [("19:00:00", "20:00:00")])

    def test_noise(self):
        self.assertEqual(activity.parse(["Timestamp               Ty Process[PID:TID]", ""], 0), [])


class Watchman(unittest.TestCase):
    """monitor.sh's own function, with a made-up clock: each step is "now idle [floor]"."""

    def run_steps(self, *steps, before=None):
        with tempfile.TemporaryDirectory() as home:
            folder = os.path.join(home, "Library", "Application Support", "mac-care", "activity")
            os.makedirs(folder)
            if before:
                with open(os.path.join(folder, "now"), "w") as f:
                    f.write(before)
            script = ('MC_MONITOR_LIB=1; source "$1/bin/monitor.sh"; activity_load; '
                      'ioreg() { printf \'    {\\n      "HIDIdleTime" = %s\\n    }\\n\' "$idle_ns"; }; shift; '
                      'for s in "$@"; do set -- $s; now=$1; idle_ns=$2; [ "$2" = - ] || idle_ns=$(( $2 * 1000000000 + 7 )); act_floor=${3:-0}; activity; done')
            env = {"HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "MC_PYTHON": "/usr/bin/python3", "MC_LANG": "es"}
            r = subprocess.run(["/bin/bash", "-c", script, os.path.join(ROOT, "bin", "monitor.sh"), ROOT] + list(steps), env=env, capture_output=True, text=True)
            self.assertEqual(r.stderr, "")

            def lines(name):
                try:
                    with open(os.path.join(folder, name)) as f:
                        return f.read().split("\n")[:-1]
                except OSError:
                    return []
            return lines("spans"), lines("now")

    def test_a_pause_closes_the_stretch_at_the_last_touch(self):
        self.assertEqual(self.run_steps("10000 0", "10030 5", "10200 175", "10400 375", "11000 2"), (["10000 10025"], ["10998 10998"]))

    def test_under_five_minutes_it_goes_on(self):
        self.assertEqual(self.run_steps("10000 0", "10290 0"), ([], ["10000 10290"]))

    def test_nothing_is_invented_after_a_sleep(self):
        # an hour asleep and a dark wake: the counter still says 15 s, but nobody touched anything
        self.assertEqual(self.run_steps("10000 0", "13600 15 13600", "13630 45 13600"), ([], ["10000 10000"]))
        self.assertEqual(self.run_steps("10000 0", "13600 15 13600", "13630 2 13600"), (["10000 10000"], ["13628 13628"]))

    def test_goes_on_after_the_watchman_restarts(self):
        self.assertEqual(self.run_steps("10100 0", before="9000 10000\n"), ([], ["9000 10100"]))
        self.assertEqual(self.run_steps("10100 0", before="garbage\n"), ([], ["10100 10100"]))

    def test_long_stretches_are_saved_in_pieces_that_add_up(self):
        spans, now = self.run_steps(*["%d 0" % (10000 + 60 * i) for i in range(41)])
        self.assertEqual((spans, now), (["10000 11800"], ["11800 12400"]))
        self.assertEqual(activity.merge([tuple(map(int, l.split())) for l in spans + now], 300), [[10000, 12400]])

    def test_without_an_answer_nothing_is_written(self):
        self.assertEqual(self.run_steps("10000 -"), ([], []))


class Reader(unittest.TestCase):
    def test_the_app_and_the_agents_get_today(self):
        with tempfile.TemporaryDirectory() as home:
            folder = os.path.join(home, "Library", "Application Support", "mac-care", "activity")
            os.makedirs(folder)
            noon = activity.midnight(datetime.date.today()) + 43200
            for name, rows in (("imported", [(noon, noon + 600)]), ("spans", [(noon + 300, noon + 1200)]), ("now", [(noon + 1300, noon + 1800)])):
                with open(os.path.join(folder, name), "w") as f:
                    f.writelines("%d %d\n" % r for r in rows)
            env = dict(os.environ, HOME=home)
            r = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "bin", "snapshot.py"), "active", "3"], env=env, capture_output=True, text=True)
            d = json.loads(r.stdout)
            self.assertEqual((d["on"], d["today"]["secs"], len(d["days"]), d["today"]["spans"]), (True, 1800, 3, [[noon, noon + 1800]]))


if __name__ == "__main__":
    unittest.main()
