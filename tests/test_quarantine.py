import json
import os
import subprocess
import unittest

from helpers import ROOT
import quarantine


class Quarantine(unittest.TestCase):
    def test_move_then_restore(self):
        home = os.environ["HOME"]
        f = os.path.join(home, "Downloads", "app.dmg")
        os.makedirs(os.path.dirname(f), exist_ok=True)
        open(f, "w").write("x" * 2048)
        subprocess.run(["/bin/bash", "-c", 'source "%s/bin/lib.sh"; quarantine_mv lote1 "%s"' % (ROOT, f)], check=True)
        self.assertFalse(os.path.exists(f))
        b = [x for x in quarantine.batches() if x["batch"] == "lote1"][0]
        self.assertEqual(b["items"][0]["orig"], f)
        self.assertEqual(quarantine.restore("lote1")["restored"], [f])
        self.assertTrue(os.path.exists(f))

    def test_refuses_paths_outside_home(self):
        out = subprocess.run(["/bin/bash", "-c", 'source "%s/bin/lib.sh"; quarantine_mv lote2 /etc/hosts' % ROOT])
        self.assertTrue(os.path.exists("/etc/hosts"))

    def test_purge_frees(self):
        home = os.environ["HOME"]
        f = os.path.join(home, "Downloads", "b.pkg")
        open(f, "w").write("y" * 4096)
        subprocess.run(["/bin/bash", "-c", 'source "%s/bin/lib.sh"; quarantine_mv lote3 "%s"' % (ROOT, f)], check=True)
        quarantine.purge("lote3")
        self.assertFalse(any(b["batch"] == "lote3" for b in quarantine.batches()))


if __name__ == "__main__":
    unittest.main()


class SameNames(unittest.TestCase):
    def test_two_node_modules_in_the_same_second_stay_separate(self):
        home = os.environ["HOME"]
        dirs = []
        for repo in ("r1", "r2"):
            d = os.path.join(home, "Dev", repo, "node_modules")
            os.makedirs(d)
            open(os.path.join(d, "pkg.js"), "w").write(repo)
            dirs.append(d)
        subprocess.run(["/bin/bash", "-c", 'source "%s/bin/lib.sh"; quarantine_mv lote4 "%s" "%s"' % (ROOT, dirs[0], dirs[1])], check=True)
        quarantine.restore("lote4")
        for repo, d in zip(("r1", "r2"), dirs):
            self.assertEqual(open(os.path.join(d, "pkg.js")).read(), repo)
