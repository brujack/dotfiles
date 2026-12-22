#!/usr/bin/env python3
"""Compare and plan Rex.app preference writes (com.superlogical.rex).

Usage: rex_app_settings.py {diff|plan} SETTINGS THEME PLIST

SETTINGS is config/rex/app-settings: one `key<TAB>type<TAB>value` per line,
type `string` or `float`. THEME is the JSON object stored in the
`Workspace.customThemes` array under the same id. PLIST is the preferences
plist; a missing file means every key is missing and no custom themes exist.

diff prints one differing or missing key per line.
plan prints one record per `defaults write`, as `key<TAB>type<TAB>value`
with type `string`, `float` or `data` (value is hex); nothing when the
preferences already match. The shell side splits records with
`IFS=$'\\t' read -r`, so no value may contain a tab or newline.

Runs on Python 3.9 with the standard library only.
Exit codes: 0 done, 2 unreadable or invalid input (message on stderr).
"""
import json
import plistlib
import sys

THEMES_KEY = "Workspace.customThemes"
_TYPES = ("string", "float")


class InputError(Exception):
    """Unreadable or invalid input."""


def _read_text(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError("cannot read %s: %s" % (path, exc))


def load_settings(path):
    """Return [(key, type, value)] from the settings file."""
    out = []
    for n, line in enumerate(_read_text(path).splitlines(), 1):
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != 3 or not parts[0] or parts[1] not in _TYPES:
            raise InputError("%s:%d: expected key<TAB>string|float<TAB>value" % (path, n))
        if parts[1] == "float":
            try:
                float(parts[2])
            except ValueError:
                raise InputError("%s:%d: bad float %r" % (path, n, parts[2]))
        out.append((parts[0], parts[1], parts[2]))
    return out


def load_theme(path):
    try:
        theme = json.loads(_read_text(path))
    except ValueError as exc:
        raise InputError("%s: invalid JSON: %s" % (path, exc))
    if not isinstance(theme, dict) or not isinstance(theme.get("id"), str):
        raise InputError("%s: theme must be an object with a string id" % path)
    return theme


def load_plist(path):
    try:
        with open(path, "rb") as fh:
            data = plistlib.load(fh)
    except FileNotFoundError:
        return {}
    except (OSError, plistlib.InvalidFileException, ValueError) as exc:
        raise InputError("cannot read %s: %s" % (path, exc))
    if not isinstance(data, dict):
        raise InputError("%s: top level is not a dictionary" % path)
    return data


def current_themes(plist):
    """Decode the customThemes data value to a list; missing means empty."""
    raw = plist.get(THEMES_KEY)
    if raw is None:
        return []
    if not isinstance(raw, (bytes, bytearray)):
        raise InputError("%s is not a data value" % THEMES_KEY)
    try:
        themes = json.loads(bytes(raw).decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as exc:
        raise InputError("%s holds invalid JSON: %s" % (THEMES_KEY, exc))
    if not isinstance(themes, list):
        raise InputError("%s is not a JSON array" % THEMES_KEY)
    return themes


def scalar_matches(kind, want, have):
    if kind == "float":
        # bool is an int subclass; a boolean is not a float preference.
        return isinstance(have, (int, float)) and not isinstance(have, bool) and float(have) == float(want)
    return isinstance(have, str) and have == want


def merged_themes(themes, theme):
    """Replace the same-id entry in place, or append; every other entry is kept."""
    out = []
    replaced = False
    for entry in themes:
        if isinstance(entry, dict) and entry.get("id") == theme["id"]:
            if not replaced:
                out.append(theme)
                replaced = True
        else:
            out.append(entry)
    if not replaced:
        out.append(theme)
    return out


def theme_matches(themes, theme):
    return any(isinstance(e, dict) and e.get("id") == theme["id"] and e == theme for e in themes)


def diff(settings, theme, plist):
    keys = [k for k, t, v in settings if not (k in plist and scalar_matches(t, v, plist[k]))]
    if not theme_matches(current_themes(plist), theme):
        keys.append(THEMES_KEY)
    return keys


def plan(settings, theme, plist):
    records = []
    wrong = set(diff(settings, theme, plist))
    for k, t, v in settings:
        if k in wrong:
            records.append((k, t, v))
    if THEMES_KEY in wrong:
        merged = merged_themes(current_themes(plist), theme)
        blob = json.dumps(merged, separators=(",", ":")).encode("utf-8")
        records.append((THEMES_KEY, "data", blob.hex()))
    return records


def main(argv):
    if len(argv) != 5 or argv[1] not in ("diff", "plan"):
        print("usage: rex_app_settings.py {diff|plan} SETTINGS THEME PLIST", file=sys.stderr)
        return 2
    try:
        settings = load_settings(argv[2])
        theme = load_theme(argv[3])
        plist = load_plist(argv[4])
        if argv[1] == "diff":
            lines = diff(settings, theme, plist)
        else:
            lines = ["\t".join(r) for r in plan(settings, theme, plist)]
    except InputError as exc:
        print("rex_app_settings: %s" % exc, file=sys.stderr)
        return 2
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
