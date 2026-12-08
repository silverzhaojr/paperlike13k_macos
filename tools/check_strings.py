#!/usr/bin/env python3
"""Check the translations against the strings used in the Swift code.

Every string the app shows is a literal in L("...") (see src/Localization.swift). This script
collects those literals and compares them with the Localizable.strings file of each language folder
in src/Resources/ (<code>.lproj):

  missing  a string used in the code that has no translation in that folder
  unused   a translation whose string is no longer used in the code

Usage:
  python3 tools/check_strings.py         report missing and unused strings; exit 1 if any are missing
  python3 tools/check_strings.py --add   add the missing strings to the files, with the English text
                                         and a TODO comment, to be translated later
"""
import glob
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SOURCES = os.path.join(ROOT, "src", "*.swift")
RESOURCES = os.path.join(ROOT, "src", "Resources")
STRINGS_NAME = "Localizable.strings"

# L("...") with a plain literal. Interpolations are not allowed (checked below).
CALL = re.compile(r'\bL\(\s*"((?:[^"\\\n]|\\.)*)"')
# "key" = "value"; in a .strings file.
ENTRY = re.compile(r'^\s*"((?:[^"\\\n]|\\.)*)"\s*=\s*"((?:[^"\\\n]|\\.)*)"\s*;', re.M)


def unescape(text):
    return re.sub(r'\\(.)', lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), text)


def escape(text):
    return text.replace("\\", "\\\\").replace('"', '\\"')


def code_keys():
    """The strings used in the code, from the L("...") calls in src/."""
    keys = set()
    for path in sorted(glob.glob(SOURCES)):
        with open(path, encoding="utf-8") as f:
            source = f.read()
        for match in CALL.finditer(source):
            raw = match.group(1)
            if "\\(" in raw:
                sys.exit(f'{path}: L("{raw}") contains an interpolation. '
                         "Use a %@ or %d placeholder and String(format:) instead.")
            keys.add(unescape(raw))
    return keys


def language_folders():
    return sorted(glob.glob(os.path.join(RESOURCES, "*.lproj")))


def read_translations(path):
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as f:
        text = f.read()
    return {unescape(key): unescape(value) for key, value in ENTRY.findall(text)}


def add_missing(path, keys):
    text = ""
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            text = f.read()
    if text and not text.endswith("\n"):
        text += "\n"
    for key in keys:
        text += f'\n/* TODO: translate */\n"{escape(key)}" = "{escape(key)}";\n'
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def main():
    add = "--add" in sys.argv[1:]
    used = code_keys()
    has_missing = False

    for folder in language_folders():
        code = os.path.basename(folder)[: -len(".lproj")]
        path = os.path.join(folder, STRINGS_NAME)
        have = read_translations(path)
        missing = sorted(used - set(have))
        unused = sorted(set(have) - used)

        print(f"[{code}] {os.path.relpath(path, ROOT)}")
        for key in missing:
            print(f"  missing: {key}")
        for key in unused:
            print(f"  unused:  {key}")
        if not missing and not unused:
            print("  all strings translated")

        if add and missing:
            add_missing(path, missing)
            print(f"  added {len(missing)} string(s) in English, marked TODO")
        elif missing:
            has_missing = True

    return 1 if has_missing else 0


if __name__ == "__main__":
    sys.exit(main())
