"""The app's two layers: solid content and glass only on what floats."""
import glob
import os
import re
import unittest

from helpers import ROOT


class Design(unittest.TestCase):
    def test_surfaces_and_glass_come_from_the_design_system(self):
        bad = []
        for p in glob.glob(os.path.join(ROOT, "app", "Sources", "*.swift")):
            name = os.path.basename(p)
            if name == "DS.swift":
                continue
            with open(p, encoding="utf-8") as f:
                for n, line in enumerate(f, 1):
                    if re.search(r"\.background\.secondary, in:|(thin|regular|thick)Material|glassEffect|buttonStyle\(\.glass", line.split("//")[0], re.I):
                        bad.append("%s:%d" % (name, n))
        self.assertEqual(bad, [], "use surface() for content and floatingGlass() for what floats (DS.swift)")


if __name__ == "__main__":
    unittest.main()
