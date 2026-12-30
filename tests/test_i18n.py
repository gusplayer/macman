"""Spanish and English: which one is chosen, and that no text is left without its translation."""
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import i18n
import l10n


class Language(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.settings = os.path.join(self.dir.name, "settings.sh")
        self.system = os.path.join(self.dir.name, "global.plist")

    def pick(self, env=None, settings=None, system=None):
        if settings is not None:
            with open(self.settings, "w") as f:
                f.write(settings)
        if system is not None:
            with open(self.system, "wb") as f:
                plistlib.dump({"AppleLanguages": system}, f)
        return i18n.language(env or {}, self.settings, self.system)

    def test_follows_the_system(self):
        self.assertEqual(self.pick(system=["es-MX", "en-US"]), "es")
        self.assertEqual(self.pick(system=["en-US", "es-MX"]), "en")
        self.assertEqual(self.pick(system=["fr-FR", "es-ES"]), "es")

    def test_english_for_everyone_else(self):
        self.assertEqual(self.pick(system=["ja-JP"]), "en")
        self.assertEqual(self.pick(), "en")

    def test_the_users_choice_wins_over_the_system(self):
        self.assertEqual(self.pick(settings='MC_LANG="en"\n', system=["es-CO"]), "en")
        self.assertEqual(self.pick(settings='MC_LANG="es"\nMC_LANG=""\n', system=["en-US"]), "en")

    def test_the_app_wins_over_the_settings(self):
        self.assertEqual(self.pick({"MC_LANG": "es"}, 'MC_LANG="en"\n', ["en-US"]), "es")


class Texts(unittest.TestCase):
    def test_every_engine_text_is_translated(self):
        self.assertEqual(l10n.problems(l10n.engine_keys(), i18n.catalog("en")), [])

    def test_translations_take_the_same_data(self):
        self.assertTrue(l10n.fits("%s: %d de %s", "%s: %d of %s"))
        self.assertFalse(l10n.fits("%d de %s", "%s of %d"))
        self.assertFalse(l10n.fits("%@ hace", "ago"))
        self.assertTrue(l10n.fits("%@ te espera%@ (%@)", "%1$@ waiting (%3$@)"))
        self.assertFalse(l10n.fits("%@ más", "%2$@ more"))

    def test_a_triple_quoted_text_reads_as_in_swift(self):
        src = 'L("""\n    Uno\n      dos \\(n)\n    """)'
        self.assertEqual([l10n.key(p) for _, _, p, _ in l10n.literals(src)], ["Uno\n  dos %@"])


class Shell(unittest.TestCase):
    def out(self, lang, *args):
        return subprocess.run(["/bin/bash", os.path.join(ROOT, "bin", "mac-care"), *args], env=dict(os.environ, MC_LANG=lang),
                              capture_output=True, text=True, timeout=60).stdout

    def test_the_cli_speaks_both(self):
        self.assertIn("abre Claude", self.out("es", "help"))
        self.assertIn("opens Claude", self.out("en", "help"))

    def test_both_helps_list_the_same_commands(self):
        names = lambda text: [l.split()[1] for l in text.splitlines() if l.startswith("  mac-care ") and '"' not in l.split()[1]][1:]
        self.assertEqual(names(self.out("es", "help")), names(self.out("en", "help")))


if __name__ == "__main__":
    unittest.main()
