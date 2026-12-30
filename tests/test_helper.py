import json
import os
import subprocess
import unittest

from helpers import ROOT


class Helper(unittest.TestCase):
    def test_serve_answers_by_id_and_survives_errors(self):
        reqs = "\n".join(json.dumps(r) for r in (
            {"id": 1, "args": ["nonsense"]},
            {"id": 2, "args": ["quarantine-list"]},
        )) + "\n"
        out = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "bin", "snapshot.py"), "serve"],
                             input=reqs, capture_output=True, text=True, timeout=60).stdout
        replies = {r["id"]: r for r in map(json.loads, out.splitlines())}
        self.assertEqual(replies[1]["result"], {"error": "unknown command"})
        self.assertEqual(replies[2]["result"], [])

    def test_mcp_lists_tools(self):
        out = subprocess.run(["/usr/bin/python3", "-I", os.path.join(ROOT, "bin", "mcp_server.py")],
                             input='{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n', capture_output=True, text=True, timeout=60).stdout
        names = [t["name"] for t in json.loads(out)["result"]["tools"]]
        for n in ("mac_health", "list_agents", "plan_limits", "disk_space", "stop_process"):
            self.assertIn(n, names)


if __name__ == "__main__":
    unittest.main()
