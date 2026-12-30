"""What Macman costs must not creep back in."""
import glob
import os
import re
import unittest

from helpers import ROOT
import snapshot


class Cost(unittest.TestCase):
    def test_no_endless_swiftui_animation(self):
        # each one composes the whole window on every frame: a whole core for a dot that blinks
        bad = []
        for p in glob.glob(os.path.join(ROOT, "app", "*", "*.swift")):
            with open(p, encoding="utf-8") as f:
                for n, line in enumerate(f, 1):
                    if re.search(r"repeatForever|options: \.repeat|TimelineView\(\.animation", line.split("//")[0]):
                        bad.append("%s:%d" % (os.path.basename(p), n))
        self.assertEqual(bad, [], "use a layer animation (EndlessView in Loading.swift)")

    def test_top_runs_only_for_somebody(self):
        ran, saved = [], (snapshot.agents.background, snapshot.agents.SERVING, snapshot.sysinfo.sysctl_int)
        level = [1]
        snapshot.agents.background, snapshot.agents.SERVING = lambda name, fn: ran.append(name), True
        snapshot.sysinfo.sysctl_int = lambda name: level[0]
        try:
            snapshot._FOREIGN[0] = 0
            snapshot.refresh_foreign(False)
            self.assertEqual(ran, [])
            level[0] = 2                       # memory is short: an alert may need the names
            snapshot.refresh_foreign(False)
            self.assertEqual(ran, ["top"])
            level[0] = 1
            snapshot._FOREIGN[0] = 0
            snapshot.refresh_foreign(True)
            self.assertEqual(ran, ["top", "top"])
        finally:
            snapshot.agents.background, snapshot.agents.SERVING, snapshot.sysinfo.sysctl_int = saved
