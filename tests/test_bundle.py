"""The Python inside the app goes without what the engine does not use (app/build.sh): nothing in use may be on that list."""
import ast
import os
import re
import subprocess
import sys
import unittest

import helpers

BIN = os.path.join(helpers.ROOT, "bin")


def removed():
    with open(os.path.join(helpers.ROOT, "app", "build.sh"), encoding="utf-8") as f:
        names = re.search(r'rm -rf "\$L"/\{([^}]+)\}', f.read()).group(1).split(",")
    return {n[:-3] if n.endswith(".py") else n for n in names}


def imported():
    """Every module the engine names, also inside a function: the page's server is only loaded when it is on."""
    own, out = {f[:-3] for f in os.listdir(BIN) if f.endswith(".py")}, set()
    for f in sorted(own):
        with open(os.path.join(BIN, f + ".py"), encoding="utf-8") as src:
            for node in ast.walk(ast.parse(src.read())):
                if isinstance(node, ast.Import):
                    out |= {a.name for a in node.names}
                elif isinstance(node, ast.ImportFrom) and not node.level:
                    out.add(node.module)
    return {m for m in out if m.split(".")[0] not in own}


class Bundle(unittest.TestCase):
    def test_the_app_carries_every_module_the_engine_uses(self):
        code = "import sys\nfor m in sys.argv[1:]:\n  __import__(m)\nprint(*{m.split('.')[0] for m in sys.modules})"
        r = subprocess.run([sys.executable, "-I", "-c", code, *sorted(imported())], capture_output=True, text=True, check=True)
        self.assertEqual(removed() & set(r.stdout.split()), set())
        self.assertIn("http.server", imported())
        self.assertIn("asyncio", removed())


if __name__ == "__main__":
    unittest.main()
