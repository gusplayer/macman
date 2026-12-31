#!/usr/bin/env python3
"""Finds the texts of the Swift app that need a translation. The Spanish text in the code is the key.

The English one is in app/Resources/en.lproj/Localizable.strings; the engine's, in bin/lang/en.json.

  l10n.py check <stringsdata folder>       fails if a text of the app has no English translation, if one is
                                           left over, if its %@ do not match or if it was written without
                                           L("…") (tests/app/run.sh runs it)
  l10n.py keys <stringsdata folder>        every key: SwiftUI's (from the compiler) and those of L("…")
  l10n.py unwrapped <stringsdata folder>   Spanish written without L("…") (check includes it)
  l10n.py engine                           every text of the engine (tests/test_i18n.py checks them)
  l10n.py spanish                          the Spanish table: each key as it is (app/build.sh)

<stringsdata folder>: what swiftc writes with -emit-localized-strings -emit-localized-strings-path.
"""
import ast
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))


def literals(src):
    """(start, end, parts) of every string literal; parts: text, or a list with the literals nested in \\( )."""
    out = []

    def string(i):
        hashes = 0
        while src[i] == "#":
            hashes += 1; i += 1
        multi = src.startswith('"""', i)
        q = ('"""' if multi else '"') + "#" * hashes
        esc = "\\" + "#" * hashes
        i += 3 if multi else 1
        parts, buf = [], ""
        while not src.startswith(q, i):
            if src.startswith(esc, i):
                j = i + len(esc)
                if src[j] == "(":
                    parts.append(buf); buf = ""
                    end = code(j + 1, True)
                    parts.append((j + 1, end - 1)); i = end; continue
                if src[j] == "u":
                    k = src.index("}", j); buf += chr(int(src[j + 2:k], 16)); i = k + 1; continue
                buf += {"n": "\n", "t": "\t", "r": "\r", "0": "\0"}.get(src[j], src[j]); i = j + 1; continue
            buf += src[i]; i += 1
        parts.append(buf)
        if multi: parts = dedent(parts, src[src.rfind("\n", 0, i) + 1:i])
        return i + len(q), parts, multi or hashes > 0

    def code(i, nested=False):
        depth = 0
        while i < len(src):
            c = src[i]
            if src.startswith("//", i):
                i = src.find("\n", i); i = len(src) if i < 0 else i; continue
            if src.startswith("/*", i):
                i = src.index("*/", i) + 2; continue
            if c == '"' or (c == "#" and re.match(r'#+"', src[i:i + 6])):
                end, parts, special = string(i)
                out.append((i, end, parts, special)); i = end; continue
            if nested:
                if c == "(": depth += 1
                elif c == ")":
                    if depth == 0: return i + 1
                    depth -= 1
            i += 1
        return i
    code(0)
    return sorted(out, key=lambda x: x[0])


def dedent(parts, indent):
    """A triple-quoted text as Swift reads it: no first and last line break, nor the closing quotes' indentation."""
    parts = [p.replace("\n" + indent, "\n") if isinstance(p, str) else p for p in parts]
    parts[0] = parts[0].removeprefix("\n") if hasattr(str, "removeprefix") else re.sub(r"\A\n", "", parts[0])
    parts[-1] = re.sub(r"\n\Z", "", parts[-1])
    return parts


def key(parts):
    return "".join(p if isinstance(p, str) else "%@" for p in parts)


def shape(k):
    """The same text whatever the type of its interpolations."""
    return re.sub(r"%(?:\d+\$)?(?:@|l?l?[du]|[.\d]*l?f)", "%@", k).replace("%%", "%")


def compiler_keys(folder, name=None):
    out = {}
    for f in glob.glob(os.path.join(folder, (name or "*") + ".stringsdata")):
        for v in json.load(open(f)).get("tables", {}).values():
            for e in v: out[e["key"]] = os.path.basename(f)[:-12]
    return out


def compiler_places(folder, name):
    """(line, column) of the literals SwiftUI looks up itself; None if the file was not compiled."""
    f = os.path.join(folder, name + ".stringsdata")
    if not os.path.exists(f): return None
    return {(e["location"]["startingLine"], e["location"]["startingColumn"]) for v in json.load(open(f)).get("tables", {}).values() for e in v}


def place(src, pos):
    bol = src.rfind("\n", 0, pos) + 1
    return src.count("\n", 0, pos) + 1, len(src[bol:pos].encode()) + 1


def wrapped(src, start):
    return re.search(r"\bL\($", src[max(0, start - 3):start]) is not None


SPANISH = re.compile(r"[áéíóúñÁÉÍÓÚÑ¿¡]|(?<![\w-])(de|la|el|los|las|que|con|en|un|una|no se|tu|por|para|sin|más)(?![\w-])")
# Compared or shown as they are in both languages
AS_IS = {"Español", "en pausa", "en"}
# They read what the user says: their Spanish words are data, not texts to show
PARSERS = ("VoiceOrder.swift", "VoiceEnglish.swift", "SpokenTask.swift", "VoicePomodoro.swift")


# Texts the engine compares in Spanish and translates where it shows them: T(f["category"]), status_text()
ENGINE_BY_NAME = {"Sistema", "Arranque automático", "Red", "Secretos", "Agentes de IA",
                  "trabajando", "esperando", "inactiva", "en pausa", "control remoto"}
# The app's: L10n.text(name). Sections, tabs and filters are taken from their enums
ENUMS = ("Section", "SettingsTab", "ExploreTab", "SessionFilter", "SessionSort")
APP_BY_NAME = {"Sistema", "Arranque automático", "Red", "Secretos", "Agentes de IA"}


def enum_names(src):
    return {n for e in ENUMS for m in re.finditer(r"\benum %s: String[^{]*\{((?:\s*case [^\n}]*)+)" % e, src) for n in re.findall(r'= "([^"]+)"', m.group(1))}


def engine_keys():
    out = set(ENGINE_BY_NAME)
    for f in sorted(glob.glob(os.path.join(ROOT, "bin", "*.py"))) + [os.path.join(ROOT, "bin", "top.sh")]:
        src = open(f, encoding="utf-8").read()
        if f.endswith(".sh"):         # Python inside the script
            src = re.search(r"-I -c '\n(.*?)\n' ", src, re.S).group(1)
        for n in ast.walk(ast.parse(src)):
            if isinstance(n, ast.Call) and getattr(n.func, "id", "") == "T" and isinstance(n.args[0], ast.Constant): out.add(n.args[0].value)
    return out


def app_keys(folder, files):
    keys = set(compiler_keys(folder)) | APP_BY_NAME
    for f in files:
        s = open(f, encoding="utf-8").read()
        keys |= {key(p) for a, _, p, _ in literals(s) if wrapped(s, a)} | enum_names(s)
    return {k for k in keys if re.search(r"[A-Za-zÁ-ú]{2}", re.sub(r"%[\w.]*@?", "", k))}


STRINGS = os.path.join(ROOT, "app", "Resources", "en.lproj", "Localizable.strings")


def read_strings(path=STRINGS):
    """One "key" = "value"; per line, escaped as in JSON."""
    out = {}
    for line in open(path, encoding="utf-8"):
        m = re.fullmatch(r'("(?:[^"\\]|\\.)*") = ("(?:[^"\\]|\\.)*");\n?', line)
        if m: out[json.loads(m.group(1))] = json.loads(m.group(2))
        elif line.strip() and not line.startswith("/*"): sys.exit("l10n: línea que no entiendo en %s: %s" % (path, line.strip()[:80]))
    return out


def specs(text):
    """What gets filled in, in the order of the arguments."""
    found = re.findall(r"%(?:(\d)\$)?([-\d.]*(?:l?l?[dufs]|@|o|%))", text)
    if any(n for n, _ in found): return sorted(set((int(n), k) for n, k in found if n))
    return [(i + 1, k) for i, (_, k) in enumerate(found)]


def fits(k, en):
    """The translation takes the same data. With %1$@ it may leave some out (a Spanish plural), never invent any."""
    a, b = specs(k), specs(en)
    return a == b or ("$" in en and set(b) <= set(a))


def unwrapped(folder, files):
    """Spanish written straight in the code: nobody would translate it."""
    out = []
    for f in files:
        name = os.path.basename(f)
        if name in PARSERS: continue
        src = open(f, encoding="utf-8").read()
        places = compiler_places(folder, name[:-6])
        if places is None: continue
        names = enum_names(src) | APP_BY_NAME | AS_IS
        for a, _, p, _ in literals(src):
            k = key(p)
            if wrapped(src, a) or place(src, a) in places or k in names or not SPANISH.search(k.replace("%@", " ")): continue
            out.append("sin L(\"…\"): %s:%d %s" % (name, place(src, a)[0], k[:90]))
    return out


def problems(keys, texts):
    return ["sin traducir: " + k for k in sorted(keys - set(texts))] + ["sobra: " + k for k in sorted(set(texts) - keys)] + \
        ["los datos no coinciden: " + k for k in sorted(keys & set(texts)) if not fits(k, texts[k])]


def main():
    cmd = sys.argv[1]
    if cmd == "engine":
        print(json.dumps(sorted(engine_keys()), ensure_ascii=False, indent=0)); return
    if cmd == "spanish":
        for k in read_strings():
            print("%s = %s;" % ((json.dumps(k, ensure_ascii=False),) * 2))
        return
    folder = sys.argv[2]
    files = sys.argv[3:] or sorted(glob.glob(ROOT + "/app/Sources/*.swift") + glob.glob(ROOT + "/app/Shared/*.swift") + glob.glob(ROOT + "/app/Dictation/*.swift"))
    if cmd == "keys":
        print(json.dumps(sorted(app_keys(folder, files)), ensure_ascii=False, indent=0))
    elif cmd == "check":
        bad = problems(app_keys(folder, files), read_strings()) + unwrapped(folder, files)
        print("\n".join(b.replace("\n", "\\n") for b in bad) or "traducciones de la app: OK")
        sys.exit(1 if bad else 0)
    else:
        print("\n".join(unwrapped(folder, files)))


if __name__ == "__main__":
    main()
