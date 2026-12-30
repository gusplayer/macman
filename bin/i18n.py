"""Macman in Spanish and English. The Spanish text in the code is the key; bin/lang/en.json has the English one.

  from i18n import T
  T("Quedan %d GB") % gb          the text is looked up first, the data goes in afterwards

The language: MC_LANG from whoever runs it (the app, lib.sh), else what the user picked in the app
(settings.sh), else the system's. What other code compares ("trabajando", a finding's category…) is not
translated here but where it is shown.
"""
import json
import os
import plistlib
import re

_HOME = os.path.expanduser("~")
_SETTINGS = os.path.join(_HOME, "Library", "Application Support", "mac-care", "settings.sh")
_SYSTEM = os.path.join(_HOME, "Library", "Preferences", ".GlobalPreferences.plist")


def match(preferred):
    """The first language of the list that Macman speaks; English for everybody else."""
    for p in preferred:
        code = re.split(r"[-_]", str(p))[0]
        if code in ("es", "en"):
            return code
    return "en"


def language(env=None, settings=_SETTINGS, system=_SYSTEM):
    chosen = (os.environ if env is None else env).get("MC_LANG", "")
    if chosen in ("es", "en"):
        return chosen
    try:
        with open(settings, encoding="utf-8") as f:
            found = re.findall(r"""^\s*(?:export\s+)?MC_LANG=["']?(es|en)?["']?\s*$""", f.read(), re.M)
        if found and found[-1]:
            return found[-1]
    except (OSError, ValueError):
        pass
    try:
        with open(system, "rb") as f:
            return match(plistlib.load(f).get("AppleLanguages") or [])
    except (OSError, ValueError, plistlib.InvalidFileException):
        return "en"


def catalog(lang):
    if lang != "en":
        return {}
    try:
        with open(os.path.join(os.path.dirname(os.path.realpath(__file__)), "lang", "en.json"), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


LANG = language()
_TEXTS = catalog(LANG)


def T(text):
    return _TEXTS.get(text, text)
