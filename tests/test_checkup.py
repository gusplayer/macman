import os
import tempfile
import time
import unittest
import unittest.mock

import helpers  # noqa: F401
import checkup


def advice(id, severity="low", action="ask", **args):
    return {"id": id, "severity": severity, "title": "x en " + id, "text": "t.", "impact": None, "action": action, "args": args}


def now(*items):
    return {"advice": list(items), "health": {"memory": {"pressure": "normal"}}}


AUDIT = {"counts": {"high": 0, "medium": 0}, "findings": []}


class Checkup(unittest.TestCase):
    def ids(self, r):
        return [i["id"] for i in r["items"]]

    def test_nothing_to_improve(self):
        r = checkup.build(now(), {"mb": 100}, AUDIT, None, 0)
        self.assertEqual(r["items"], [])
        self.assertEqual(len(r["good"]), 4)

    def test_worst_first_and_without_repeats(self):
        audit = {"counts": {"high": 4, "medium": 2}, "findings": [{"severity": "high", "title": "Secretos en git: s%d" % i} for i in range(4)]}
        r = checkup.build(now(advice("sleeping"), advice("many-sessions"), advice("disk", "medium", "clean")), {"mb": 5000}, audit, None, 0)
        self.assertEqual(self.ids(r), ["security", "disk", "sleeping"])
        self.assertEqual(r["items"][0]["text"], "Secretos en git: s0, s1, s2 y 1 más.")
        self.assertEqual(r["items"][1]["impact"], "libera 5.2 GB")   # the same figure as the app's button

    def test_cleaning_is_not_offered_when_it_frees_nothing(self):
        r = checkup.build(now(advice("disk", "high", "clean")), {"mb": 40})
        self.assertEqual((r["items"][0]["action"], r["items"][0]["args"]), ("open", {"section": "Espacio"}))
        self.assertEqual(self.ids(checkup.build(now(), {"mb": 3000})), ["clean"])

    def test_programs_left_running_are_one_item(self):
        a = [advice("orphans-%d" % i, action="stop", pids=[i, i + 10], starts={str(i): "d%d" % i}, mb=100) for i in range(3)]
        i, = checkup.build(now(*a))["items"]
        self.assertEqual((i["action"], sorted(i["args"]["pids"]), len(i["args"]["starts"])), ("stop", [0, 1, 2, 10, 11, 12], 3))
        self.assertIn("300", i["impact"])

    def test_what_could_not_be_read_is_not_called_good(self):
        r = checkup.build()
        self.assertEqual((r["items"], r["good"]), ([], []))

    def test_a_part_that_fails_is_told(self):
        def boom():
            raise RuntimeError("x")
        with unittest.mock.patch.multiple(checkup, _now=boom, _plan=lambda: {"mb": 1}, _security=lambda: AUDIT, _projects=lambda: None, crashes=lambda: 2):
            r = checkup.scan()
        self.assertEqual((r["missing"], self.ids(r)), (["memoria y sesiones"], ["crashes"]))

    def test_old_restarts_do_not_count(self):
        with tempfile.TemporaryDirectory() as d:
            for name, age in (("ResetCounter-a.diag", 1), ("ResetCounter-b.diag", 9), ("other.diag", 0)):
                p = os.path.join(d, name)
                open(p, "w").close()
                os.utime(p, (time.time() - age * 86400,) * 2)
            self.assertEqual(checkup.crashes(folder=d), 1)
