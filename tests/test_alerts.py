"""State-based alerts (lib.sh alert_step / notify): one alert per change, no dialogs, quiet hours."""
import json
import os
import subprocess
import tempfile
import time
import unittest

from helpers import ROOT


def run(script, state, **env):
    # pgrep is stubbed as "the app is running" so no real banner is shown during the tests
    pre = 'source "$1/bin/lib.sh"; MC_STATE="$2"; ALERT_QUEUE="$2/alerts.jsonl"; MC_LOG="$2/log"; pgrep() { return 0; }; '
    e = dict(os.environ, **env)
    return subprocess.run(["/bin/bash", "-c", pre + script, "_", ROOT, state], capture_output=True, text=True, env=e)


class AlertStep(unittest.TestCase):
    def steps(self, levels, clear_min=10):
        with tempfile.TemporaryDirectory() as d:
            script = "ALERT_CLEAR_MIN=%d; for l in %s; do alert_step mem $l; echo \"[$ALERT_STEP]\"; done" % (
                clear_min, " ".join(map(str, levels)))
            return run(script, d).stdout.split()

    def test_fires_on_entering_or_climbing_only(self):
        self.assertEqual(self.steps([0, 1, 1, 1, 2, 2]), ["[]", "[fire]", "[]", "[]", "[fire]", "[]"])

    def test_short_dip_does_not_rearm(self):
        # back at 0 for less than ALERT_CLEAR_MIN: going up again is not a new alert
        self.assertEqual(self.steps([1, 0, 1]), ["[fire]", "[]", "[]"])

    def test_clears_once_after_staying_normal(self):
        self.assertEqual(self.steps([2, 0, 0, 1], clear_min=0), ["[fire]", "[clear]", "[]", "[fire]"])

    def disk(self, *steps):
        with tempfile.TemporaryDirectory() as d:
            return run("; ".join('alert_step disk %d %d; echo "[$ALERT_STEP]"' % s for s in steps), d).stdout.split()

    def test_critical_tells_again_when_it_gets_worse(self):
        self.assertEqual(self.disk((2, 9), (2, 8), (2, 7), (2, 6), (2, 5)), ["[fire]", "[]", "[fire]", "[]", "[fire]"])

    def test_a_warning_does_not(self):
        self.assertEqual(self.disk((1, 24), (1, 20), (1, 15)), ["[fire]", "[]", "[]"])

    def test_silenced_warning_shows_when_the_quiet_hours_end(self):
        with tempfile.TemporaryDirectory() as d:
            out = run('QUIET_HOURS="0-24"; alert_step mem 1; echo "[$ALERT_STEP]"; alert_quiet mem; '
                      'alert_step mem 1; echo "[$ALERT_STEP]"; QUIET_HOURS=""; alert_step mem 1; echo "[$ALERT_STEP]"; '
                      'alert_step mem 1; echo "[$ALERT_STEP]"', d).stdout.split()
        self.assertEqual(out, ["[fire]", "[]", "[fire]", "[]"])

    def test_no_file_is_written_when_nothing_changed(self):
        with tempfile.TemporaryDirectory() as d:
            out = run('alert_step mem 1; rm "$MC_STATE/state-mem"; alert_step mem 1; ls "$MC_STATE"', d).stdout
            self.assertNotIn("state-mem", out)

    def test_state_of_the_previous_version_is_understood(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "state-disk"), "w") as f:
                f.write("2 %d 0\n" % time.time())
            out = run('alert_step disk 2 8; echo "[$ALERT_STEP]"; alert_step disk 2 6; echo "[$ALERT_STEP]"', d).stdout.split()
        self.assertEqual(out, ["[]", "[fire]"])

    def test_state_survives_a_new_process(self):
        with tempfile.TemporaryDirectory() as d:
            run("alert_step disk 1", d)
            self.assertEqual(run('alert_step disk 1; echo "[$ALERT_STEP]"', d).stdout.strip(), "[]")


class Notify(unittest.TestCase):
    def test_writes_history_with_level_and_never_a_dialog(self):
        with tempfile.TemporaryDirectory() as d:
            run('notify "T" "M" "" mem-critical critical', d)
            row = json.loads(open(os.path.join(d, "alerts.jsonl")).read())
            self.assertEqual((row["kind"], row["level"], row["title"]), ("mem-critical", "critical", "T"))
            src = open(os.path.join(ROOT, "bin", "lib.sh")).read()
            self.assertNotIn("display alert", src)

    def test_quiet_hours_keep_the_level_and_mark_the_row(self):
        with tempfile.TemporaryDirectory() as d:
            run('QUIET_HOURS="0-24"; notify a b "" disk-warn warn; notify c d "" mem-critical critical', d)
            rows = [json.loads(l) for l in open(os.path.join(d, "alerts.jsonl"))]
            self.assertEqual([(r["level"], r.get("quiet", False)) for r in rows], [("warn", True), ("critical", False)])

    def test_every_row_records_the_state_of_the_mac_and_its_topic(self):
        with tempfile.TemporaryDirectory() as d:
            run('notify a b "" disk-ok info; notify c d "" guard-ok info; notify e f "" cpu-77 warn 0 77 "Mon Dec  8 10:00:00 2026"', d)
            rows = [json.loads(l) for l in open(os.path.join(d, "alerts.jsonl"))]
            self.assertEqual([r["topic"] for r in rows], ["disk", "guard", "cpu-77"])
            for k in ("pressure", "avail", "swap_mb", "disk_gb"):
                self.assertIsInstance(rows[0][k], (int, float), k)
            self.assertEqual((rows[2]["pid"], rows[2]["start"]), (77, "Mon Dec 8 10:00:00 2026"))

    def test_banner_when_the_history_cannot_be_written(self):
        # disk full: the app is running (pgrep) but it will never see the row
        with tempfile.TemporaryDirectory() as d:
            pre = 'osascript() { shift $(( $# - 3 )); echo "$1" >> "$MC_STATE/banner"; }; '
            run(pre + 'notify ok m "" mem-critical critical; ALERT_QUEUE="$MC_STATE/no/dir"; notify full m "" mem-critical critical', d)
            with open(os.path.join(d, "banner")) as f:
                self.assertEqual(f.read(), "full\n")


if __name__ == "__main__":
    unittest.main()
