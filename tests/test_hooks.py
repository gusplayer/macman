"""The editor of Claude Code's settings.json: it adds and removes one hook and breaks nothing else."""
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import unittest
import unittest.mock

from helpers import ROOT

import hooks

# as Claude Code writes it: two spaces, accents as they are
MINE = """{
  "env": {
    "A": "ñandú 🙂"
  },
  "permissions": {
    "allow": [
      "Bash(npm test)"
    ],
    "deny": []
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "~/x.sh"
          }
        ]
      }
    ]
  },
  "model": "opus",
  "z": 1.5
}
"""


class Settings(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = os.path.join(self.tmp.name, ".claude")
        os.mkdir(self.dir)
        self.file = os.path.join(self.dir, "settings.json")

    def put(self, text):
        with open(self.file, "wb") as f:
            f.write(text if isinstance(text, bytes) else text.encode())

    def text(self):
        with open(self.file, encoding="utf-8") as f:
            return f.read()

    def groups(self):
        return json.loads(self.text())["hooks"]["PermissionRequest"]

    def refused(self, text, how=hooks.install):
        self.put(text)
        with self.assertRaises(hooks.Refused, msg=repr(text)):
            how(self.dir)
        with open(self.file, "rb") as f:
            self.assertEqual(f.read(), text if isinstance(text, bytes) else text.encode())
        self.assertEqual([n for n in os.listdir(self.dir) if n != "settings.json"], [])

    def test_adds_only_ours_and_takes_it_out_without_a_trace(self):
        for text in (MINE, MINE.rstrip("\n"), MINE.replace("  ", "\t"), MINE.replace("  ", "    "), '{"a":1,"b":[1,2]}', '{"a": 1}\n', "{}", '{\n  "a": {}\n}'):
            self.put(text)
            hooks.install(self.dir)
            now, before = json.loads(self.text()), json.loads(text)
            self.assertEqual(self.groups(), [hooks.group()])
            del now["hooks"]["PermissionRequest"]
            self.assertEqual(now if before.get("hooks") else {k: v for k, v in now.items() if k != "hooks"}, before)
            self.assertEqual([k for k in json.loads(self.text()) if k != "hooks" or k in before], list(before))
            hooks.uninstall(self.dir)
            self.assertEqual(self.text(), text)
            self.assertEqual(os.listdir(self.dir), ["settings.json"])

    def test_a_file_written_by_hand_comes_back_as_it_was(self):
        for text in ('{"a": [1, 2],\n  "b": {"c": "d"} }\n', '{\r\n  "a": 1\r\n}\r\n', '{\n  "a": "\\u00e9"\n}', '{\n  "hooks": {}\n}', '{"hooks": {"PermissionRequest": []}}'):
            self.put(text)
            hooks.install(self.dir)
            hooks.uninstall(self.dir)
            with open(self.file, "rb") as f:
                self.assertEqual(f.read(), text.encode())
        # with something else changed since, that stays
        self.put('{"a": [1, 2],\n  "b": 1 }')
        hooks.install(self.dir)
        self.put(self.text().replace('"b": 1', '"b": 2'))
        hooks.uninstall(self.dir)
        self.assertEqual(json.loads(self.text()), {"a": [1, 2], "b": 2})
        # also if for Python it is the same: 1 and true, or another order
        for old, new in (('{\n  "b": 1\n}', ('"b": 1', '"b": true')), ('{\n  "a": 1,\n  "b": 2\n}', ('"a": 1,\n  "b": 2', '"b": 2,\n  "a": 1'))):
            self.put(old)
            hooks.install(self.dir)
            self.put(self.text().replace(*new))
            hooks.uninstall(self.dir)
            self.assertEqual(self.text(), old.replace(*new))

    def test_the_copy_of_an_update_does_not_bring_the_old_hook_back(self):
        old = {"matcher": "Bash", "hooks": [dict(hooks.group()["hooks"][0], timeout=5)]}
        self.put(json.dumps({"hooks": {"PermissionRequest": [old]}}))
        hooks.install(self.dir)
        hooks.uninstall(self.dir)
        self.assertEqual(json.loads(self.text()), {})

    def test_twice_is_once(self):
        self.put(MINE)
        hooks.install(self.dir)
        once = self.text()
        hooks.install(self.dir)
        self.assertEqual(self.text(), once)
        hooks.uninstall(self.dir)
        hooks.uninstall(self.dir)
        self.assertEqual(self.text(), MINE)

    def test_the_hooks_of_others_stay(self):
        other = {"matcher": "Bash", "hooks": [{"type": "command", "command": "/x/notify"}]}
        mixed = {"matcher": "Edit", "hooks": [other["hooks"][0], dict(hooks.group()["hooks"][0], timeout=5)]}
        self.put(json.dumps({"hooks": {"PermissionRequest": [other, mixed, {}, "?"], "Stop": []}}, indent=2))
        self.assertEqual({k: hooks.status(self.dir)[k] for k in ("installed", "others")}, {"installed": True, "others": 2})
        hooks.install(self.dir)          # the one of an older version is replaced, not added to
        self.assertEqual(self.groups(), [other, {"matcher": "Edit", "hooks": other["hooks"]}, {}, "?", hooks.group()])
        hooks.uninstall(self.dir)
        self.assertEqual(self.groups(), [other, {"matcher": "Edit", "hooks": other["hooks"]}, {}, "?"])
        self.assertEqual(json.loads(self.text())["hooks"]["Stop"], [])

    def test_a_program_with_a_similar_name_is_not_ours(self):
        for command in (hooks.COMMAND + " --x", "/bin/sh " + hooks.COMMAND, "macman-answer"):
            text = json.dumps({"hooks": {"PermissionRequest": [{"hooks": [{"type": "command", "command": command}]}]}}, indent=2)
            self.put(text)
            hooks.uninstall(self.dir)
            self.assertEqual(self.text(), text)

    def test_what_is_not_certain_is_left_alone(self):
        for text in ("", "{", '{"a": 1,}', "// x\n{}", "[]", '"x"', "null", '{"hooks": []}', '{"hooks": {"PermissionRequest": {}}}', '{"a": 1, "a": 2}',
                     '{"a": NaN}', '{"a": 1e999}', b"\xff\xfe{}", b"\xef\xbb\xbf{}", '{"a": "\\ud83d"}'):
            self.refused(text)
        self.refused("{", hooks.uninstall)

    def test_no_settings_no_file(self):
        with self.assertRaises(hooks.Refused):
            hooks.install(self.dir)
        hooks.uninstall(self.dir)
        self.assertEqual(os.listdir(self.dir), [])

    def test_a_copy_beside_it_and_the_same_permissions(self):
        self.put(MINE)
        os.chmod(self.file, 0o600)
        hooks.install(self.dir)
        for name in ("settings.json", hooks.BACKUP):
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.dir, name)).st_mode), 0o600)
        with open(os.path.join(self.dir, hooks.BACKUP), encoding="utf-8") as f:
            self.assertEqual(f.read(), MINE)
        self.assertEqual(sorted(os.listdir(self.dir)), sorted(["settings.json", hooks.BACKUP]))

    def test_a_link_stays_a_link(self):
        real = os.path.join(self.tmp.name, "dotfiles.json")
        with open(real, "w") as f:
            f.write(MINE)
        os.symlink("../dotfiles.json", self.file)
        hooks.install(self.dir)
        self.assertTrue(os.path.islink(self.file))
        with open(real) as f:
            self.assertIn("macman-answer", f.read())
        hooks.uninstall(self.dir)
        with open(real, encoding="utf-8") as f:
            self.assertEqual(f.read(), MINE)
        os.unlink(real)
        with self.assertRaises(hooks.Refused):
            hooks.install(self.dir)

    def test_somebody_else_writes_it_meanwhile(self):
        self.put(MINE)
        real, times = hooks.beside, []

        def slow(path, data, like):
            if path.endswith("settings.json") and len(times) < 2:
                times.append(1)
                self.put(MINE.replace('"opus"', '"haiku%d"' % len(times)))
            return real(path, data, like)
        with unittest.mock.patch.object(hooks, "beside", slow):
            hooks.install(self.dir)
        self.assertEqual(json.loads(self.text())["model"], "haiku2")
        self.assertEqual(self.groups(), [hooks.group()])

        def always(path, data, like):
            self.put(self.text() + " ")
            return real(path, data, like)
        with unittest.mock.patch.object(hooks, "beside", always), self.assertRaises(hooks.Refused):
            hooks.uninstall(self.dir)
        self.assertEqual(sorted(os.listdir(self.dir)), sorted(["settings.json", hooks.BACKUP]))      # no leftovers

    def run_it(self, *args):
        r = subprocess.run([sys.executable, "-I", os.path.join(ROOT, "bin", "hooks.py"), *args], capture_output=True, text=True)
        return r.returncode, (json.loads(r.stdout) if r.stdout.startswith("{") else r.stdout)

    def test_from_the_command_line(self):
        self.put(MINE)
        code, s = self.run_it("status", "--dir", self.dir, "--dir", "/none")
        self.assertEqual((code, s["accounts"][0]["installed"], s["accounts"][0]["disabled"]), (0, False, False))
        self.assertIn("error", s["accounts"][1])
        self.assertEqual(json.loads(s["text"]), {"hooks": {"PermissionRequest": [hooks.group()]}})      # what is shown is what is added
        self.assertEqual(self.run_it("install", "--dir", self.dir), (0, {"ok": True}))
        self.assertTrue(self.run_it("status", "--dir", self.dir)[1]["accounts"][0]["installed"])
        self.put("{")
        code, r = self.run_it("uninstall", "--dir", self.dir)
        self.assertEqual((code, r["ok"]), (1, False))
        for bad in ([], ["install"], ["install", "--dir", "relative"], ["install", self.dir], ["install", "--dir", self.dir, "--dir", self.dir], ["erase", "--dir", self.dir]):
            self.assertEqual(self.run_it(*bad)[0], 2, bad)

    def test_the_app_and_the_engine_name_the_same_tools(self):
        with open(os.path.join(ROOT, "app", "Shared", "AskLink.swift"), encoding="utf-8") as f:
            src = f.read()
        tools = re.findall(r'"(\w+)"', re.search(r"static let questions = .*\n\s*static let permissions = .*", src).group(0))
        self.assertEqual("|".join(tools), hooks.MATCHER)
        self.assertTrue(hooks.COMMAND.endswith("/mac-care/answer/macman-answer"))

    def test_only_the_event_that_asks_and_only_named_tools(self):
        """A `*`, or PreToolUse, would run it before every call: other apps slowed every session down that way."""
        self.put("{}")
        added = json.loads(self.run_it("status", "--dir", self.dir)[1]["text"])["hooks"]
        self.assertEqual(list(added), ["PermissionRequest"])
        for name in added["PermissionRequest"][0]["matcher"].split("|"):
            self.assertRegex(name, r"^[A-Za-z]+$")

    def test_uninstalling_macman_takes_it_out(self):
        home = os.path.realpath(os.path.expanduser("~"))
        for name in (".claude", ".claude-work"):
            os.makedirs(os.path.join(home, name), exist_ok=True)
            with open(os.path.join(home, name, "settings.json"), "w", encoding="utf-8") as f:
                f.write(MINE)
            hooks.install(os.path.join(home, name))
        bin_ = os.path.join(self.tmp.name, "bin")       # neither launchctl nor claude for real
        os.mkdir(bin_)
        for tool in ("launchctl", "claude"):
            with open(os.path.join(bin_, tool), "w") as f:
                f.write("#!/bin/sh\n")
            os.chmod(os.path.join(bin_, tool), 0o755)
        subprocess.run(["/bin/bash", os.path.join(ROOT, "bin", "mac-care"), "uninstall-self", "--yes"], check=True, capture_output=True,
                       env=dict(os.environ, HOME=home, PATH=bin_ + ":/usr/bin:/bin"))
        for name in (".claude", ".claude-work"):
            with open(os.path.join(home, name, "settings.json"), encoding="utf-8") as f:
                self.assertEqual(f.read(), MINE)      # and the home of one is a link to the other's
            self.assertFalse(os.path.exists(os.path.join(home, name, hooks.BACKUP)))
        self.assertFalse(os.path.exists(os.path.join(home, "Library", "Application Support", "mac-care")))

    def test_uninstalling_leaves_the_program_of_a_hook_it_could_not_take_out(self):
        home = os.path.join(self.tmp.name, "home")
        data = os.path.join(home, "Library", "Application Support", "mac-care")
        for d in (os.path.join(data, "answer"), os.path.join(data, "state"), os.path.join(home, ".claude")):
            os.makedirs(d)
        for f in (os.path.join(data, "answer", "macman-answer"), os.path.join(data, "metrics.csv"), os.path.join(home, ".claude", "settings.json")):
            with open(f, "w") as out:
                out.write("{")
        bin_ = os.path.join(self.tmp.name, "bin")
        os.mkdir(bin_)
        for tool in ("launchctl", "claude"):
            with open(os.path.join(bin_, tool), "w") as f:
                f.write("#!/bin/sh\n")
            os.chmod(os.path.join(bin_, tool), 0o755)
        subprocess.run(["/bin/bash", os.path.join(ROOT, "bin", "mac-care"), "uninstall-self", "--yes"], check=True, capture_output=True,
                       env=dict(os.environ, HOME=home, PATH=bin_ + ":/usr/bin:/bin"))
        self.assertEqual(os.listdir(data), ["answer"])
        self.assertEqual(os.listdir(os.path.join(data, "answer")), ["macman-answer"])


if __name__ == "__main__":
    unittest.main()
