import importlib.util
import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

_REPO = Path(__file__).resolve().parent.parent
_MODULE = _REPO / "lib" / "rex_app_settings.py"

spec = importlib.util.spec_from_file_location("rex_app_settings", _MODULE)
assert spec is not None and spec.loader is not None
R = importlib.util.module_from_spec(spec)
sys.modules["rex_app_settings"] = R
spec.loader.exec_module(R)

THEME_ID = "custom-8220ABF8-05DF-4DCA-AFA6-332962E7DA35"
THEME = {"id": THEME_ID, "name": "green-on-black", "colors": {"fg": "#00ff00"}}
OTHER = {"id": "custom-OTHER", "name": "mine"}
SETTINGS = (
    "Workspace.tabStyle\tstring\tvertical\n"
    "Workspace.terminalFontName\tstring\tMesloLGSDZ Nerd Font Mono\n"
    "Workspace.terminalFontPointSize\tfloat\t14\n"
)


def blob(themes):
    return json.dumps(themes, separators=(",", ":")).encode("utf-8")


class RexAppSettingsTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.dir = Path(self._tmp.name)
        self.settings = self.dir / "app-settings"
        self.settings.write_text(SETTINGS)
        self.theme = self.dir / "theme.json"
        self.theme.write_text(json.dumps(THEME))
        self.plist = self.dir / "rex.plist"

    def write_plist(self, **overrides):
        data = {
            "Workspace.tabStyle": "vertical",
            "Workspace.terminalFontName": "MesloLGSDZ Nerd Font Mono",
            "Workspace.terminalFontPointSize": 14.0,
            "Workspace.customThemes": blob([THEME]),
        }
        data.update(overrides)
        with open(self.plist, "wb") as fh:
            plistlib.dump(data, fh)

    def run_cli(self, verb, plist=None):
        return subprocess.run(
            [sys.executable, "-I", str(_MODULE), verb, str(self.settings), str(self.theme),
             str(plist or self.plist)],
            capture_output=True, text=True, stdin=subprocess.DEVNULL,
        )

    def plan_records(self):
        r = self.run_cli("plan")
        self.assertEqual(r.returncode, 0, r.stderr)
        return [line.split("\t") for line in r.stdout.splitlines()]

    def test_plan_replaces_same_id_and_keeps_other_theme(self):
        old = dict(THEME, name="stale")
        self.write_plist(**{"Workspace.customThemes": blob([OTHER, old])})
        recs = self.plan_records()
        self.assertEqual([r[0] for r in recs], ["Workspace.customThemes"])
        self.assertEqual(recs[0][1], "data")
        merged = json.loads(bytes.fromhex(recs[0][2]))
        self.assertEqual(merged, [OTHER, THEME])

    def test_plan_appends_when_theme_absent(self):
        self.write_plist(**{"Workspace.customThemes": blob([OTHER])})
        merged = json.loads(bytes.fromhex(self.plan_records()[0][2]))
        self.assertEqual(merged, [OTHER, THEME])

    def test_plan_empty_when_equal(self):
        self.write_plist()
        self.assertEqual(self.plan_records(), [])
        self.assertEqual(self.run_cli("diff").stdout, "")

    def test_plan_scalars_typed(self):
        self.write_plist(**{"Workspace.tabStyle": "horizontal", "Workspace.terminalFontPointSize": 12.0})
        recs = self.plan_records()
        self.assertEqual(recs, [["Workspace.tabStyle", "string", "vertical"],
                                ["Workspace.terminalFontPointSize", "float", "14"]])

    def test_plan_value_with_spaces_stays_one_field(self):
        self.write_plist(**{"Workspace.terminalFontName": "Menlo"})
        self.assertEqual(self.plan_records(),
                         [["Workspace.terminalFontName", "string", "MesloLGSDZ Nerd Font Mono"]])

    def test_diff_names_each_wrong_scalar(self):
        self.write_plist(**{"Workspace.tabStyle": "x", "Workspace.terminalFontName": "y"})
        self.assertEqual(self.run_cli("diff").stdout.splitlines(),
                         ["Workspace.tabStyle", "Workspace.terminalFontName"])

    def test_diff_float_compared_by_value(self):
        self.write_plist(**{"Workspace.terminalFontPointSize": 14})
        self.assertEqual(self.run_cli("diff").stdout, "")

    def test_diff_string_where_float_expected(self):
        self.write_plist(**{"Workspace.terminalFontPointSize": "14"})
        self.assertEqual(self.run_cli("diff").stdout.splitlines(), ["Workspace.terminalFontPointSize"])

    def test_diff_float_where_string_expected(self):
        self.write_plist(**{"Workspace.tabStyle": 1.0})
        self.assertEqual(self.run_cli("diff").stdout.splitlines(), ["Workspace.tabStyle"])

    def test_diff_same_id_different_content(self):
        self.write_plist(**{"Workspace.customThemes": blob([dict(THEME, colors={"fg": "#fff"})])})
        self.assertEqual(self.run_cli("diff").stdout.splitlines(), ["Workspace.customThemes"])

    def test_missing_plist_means_all_missing(self):
        r = self.run_cli("diff", plist=self.dir / "absent.plist")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(len(r.stdout.splitlines()), 4)
        recs = self.plan_records_for(self.dir / "absent.plist")
        self.assertEqual(json.loads(bytes.fromhex(recs[-1][2])), [THEME])

    def plan_records_for(self, plist):
        r = self.run_cli("plan", plist=plist)
        self.assertEqual(r.returncode, 0, r.stderr)
        return [line.split("\t") for line in r.stdout.splitlines()]

    def test_invalid_theme_json_exits_2(self):
        self.theme.write_text("{not json")
        r = self.run_cli("diff")
        self.assertEqual(r.returncode, 2)
        self.assertIn("invalid JSON", r.stderr)

    def test_invalid_plist_customthemes_json_exits_2(self):
        self.write_plist(**{"Workspace.customThemes": b"[oops"})
        self.assertEqual(self.run_cli("plan").returncode, 2)

    def test_customthemes_not_data_exits_2(self):
        self.write_plist(**{"Workspace.customThemes": "text"})
        self.assertEqual(self.run_cli("diff").returncode, 2)

    def test_customthemes_not_array_exits_2(self):
        self.write_plist(**{"Workspace.customThemes": b"{}"})
        self.assertEqual(self.run_cli("diff").returncode, 2)

    def test_corrupt_plist_exits_2(self):
        self.plist.write_text("not a plist")
        self.assertEqual(self.run_cli("diff").returncode, 2)

    def test_bad_settings_line_exits_2(self):
        for body in ("a\tbool\tx\n", "onlykey\n", "k\tfloat\tabc\n"):
            self.settings.write_text(body)
            self.assertEqual(self.run_cli("diff").returncode, 2, body)

    def test_unreadable_settings_exits_2(self):
        self.settings.unlink()
        self.assertEqual(self.run_cli("diff").returncode, 2)

    def test_usage_error_exits_2(self):
        r = subprocess.run([sys.executable, "-I", str(_MODULE), "bogus"],
                           capture_output=True, text=True, stdin=subprocess.DEVNULL)
        self.assertEqual(r.returncode, 2)

    def test_tracked_settings_parse(self):
        rows = R.load_settings(str(_REPO / "config/rex/app-settings"))
        self.assertEqual(len(rows), 9)
        theme = R.load_theme(str(_REPO / "config/rex/green-on-black.theme.json"))
        self.assertEqual(theme["id"], THEME_ID)
        self.assertEqual(theme["name"], "green-on-black")


if __name__ == "__main__":
    unittest.main()
