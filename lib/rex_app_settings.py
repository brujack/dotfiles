#!/usr/bin/env python3
"""Compare and plan Rex.app preference writes (com.superlogical.rex).

Usage: rex_app_settings.py {diff|plan} SETTINGS THEME PLIST

SETTINGS is config/rex/app-settings: one `key<TAB>type<TAB>value` per line,
type `string` or `float`. THEME is the JSON object stored in the
`Workspace.customThemes` array under the same id. PLIST is the preferences
plist, or `-` for a plist on stdin (`defaults export com.superlogical.rex -`).
A plist without `Onboarding.firstRun` (or a missing file) means Rex.app has
never finished its first launch: nothing is compared or planned, exit 3.

diff prints one differing or missing key per line.
plan prints one record per `defaults write`, as `key<TAB>type<TAB>value`
with type `string`, `float` or `data` (value is hex); nothing when the
preferences already match. The shell side splits records with
`IFS=$'\\t' read -r`, so no value may contain a tab or newline.

Runs on Python 3.9 with the standard library only.
Customthemes: every entry whose id equals the tracked theme's id is replaced by
one copy of the tracked theme (at the first such position); other entries are
kept untouched and in order, and the array is re-encoded exactly as Rex does
(`json.dumps(array, separators=(",", ":"))`, key order preserved).

Exit codes: 0 done, 2 unreadable or invalid input (message on stderr),
3 first launch not finished (message on stderr).
"""
import json
import plistlib
import sys

THEMES_KEY = "Workspace.customThemes"
FIRST_RUN_KEY = "Onboarding.firstRun"
THEME_ID_KEY = "Workspace.darkThemeID"
_TYPES = ("string", "float")


class InputError(Exception):
    """Unreadable or invalid input."""


class FirstLaunch(Exception):
    """Rex.app has not finished its first launch (no Onboarding.firstRun)."""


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
        if path == "-":
            data = plistlib.loads(sys.stdin.buffer.read())
        else:
            with open(path, "rb") as fh:
                data = plistlib.load(fh)
    except FileNotFoundError:
        raise FirstLaunch("%s does not exist" % path)
    except (OSError, plistlib.InvalidFileException, ValueError) as exc:
        raise InputError("cannot read %s: %s" % (path, exc))
    if not isinstance(data, dict):
        raise InputError("%s: top level is not a dictionary" % path)
    if FIRST_RUN_KEY not in data:
        raise FirstLaunch("%s has no %s" % (path, FIRST_RUN_KEY))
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
    """Replace every same-id entry by one copy at the first position, or append."""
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
    same = [e for e in themes if isinstance(e, dict) and e.get("id") == theme["id"]]
    return len(same) == 1 and same[0] == theme


def diff(settings, theme, plist):
    keys = [k for k, t, v in settings if not (k in plist and scalar_matches(t, v, plist[k]))]
    if not theme_matches(current_themes(plist), theme):
        keys.append(THEMES_KEY)
    return keys


def plan(settings, theme, plist):
    records = []
    wrong = set(diff(settings, theme, plist))
    themes_pending = THEMES_KEY in wrong
    for k, t, v in settings:
        if k == THEME_ID_KEY and themes_pending:
            # The theme must exist before the preference that selects it.
            records.append(_themes_record(plist, theme))
            themes_pending = False
        if k in wrong:
            records.append((k, t, v))
    if themes_pending:
        records.append(_themes_record(plist, theme))
    return records


def _themes_record(plist, theme):
    merged = merged_themes(current_themes(plist), theme)
    blob = json.dumps(merged, separators=(",", ":")).encode("utf-8")
    return (THEMES_KEY, "data", blob.hex())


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
    except FirstLaunch as exc:
        print("rex_app_settings: first launch not finished: %s" % exc, file=sys.stderr)
        return 3
    except InputError as exc:
        print("rex_app_settings: %s" % exc, file=sys.stderr)
        return 2
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
