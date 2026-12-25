"""Isolated Skill discovery checks on macOS, optionally including PowerShell 7."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
REPORT = {
    "command": "capabilities", "report_version": 1, "cli_version": "0.6.0",
    "passed": True, "code": "ok", "data": {"actions": ["wiki.read"]},
}


def stub(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("""#!/bin/sh
[ "$#" = 2 ] && [ "$1" = --json ] && [ "$2" = capabilities ] || exit 4
printf '%s' "$0" > "$TRACE"
printf '%s' "$REPORT"
exit "$STATUS"
""", encoding="utf-8")
    path.chmod(0o700)
    return path


class Discovery:
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        home = self.base / "用户 家, [test]"
        self.config = home / ".dst-wiki/config.json"
        self.config.parent.mkdir(parents=True)
        self.mod = self.base / "mod"
        self.trace = self.base / "trace"
        self.configured = stub(home / "tools/dst-toolbox.exe")
        stub(self.mod / "dst-toolbox")
        stub(self.mod / "dst-toolbox.exe")
        self.env = dict(os.environ, HOME=str(home), LOCALAPPDATA=str(home),
                        TRACE=str(self.trace), PATH=str(self.mod))
        if self.ps:
            self.default = home / "dst-toolbox/current/dst-toolbox.exe"
        else:
            self.default = home / ".local/share/dst-toolbox/current/dst-toolbox"

    def check(self, code, *, cli=None, report=None, status=0, called=None):
        args = [*self.command]
        if cli is not None:
            args.extend(["-Cli" if self.ps else "--cli", str(cli)])
        output = json.dumps(REPORT) + "\n" if report is None else report
        self.trace.unlink(missing_ok=True)
        prior = self.config.read_bytes() if self.config.exists() else None
        proc = subprocess.run(args, cwd=self.mod, capture_output=True, timeout=25,
                              env=dict(self.env, REPORT=output, STATUS=str(status)))
        self.assertEqual(proc.stderr, b"")
        self.assertEqual(proc.returncode, 0 if code == "ok" else 2, proc.stdout)
        self.assertEqual(len(proc.stdout.splitlines()), 1)
        result = json.loads(proc.stdout)
        self.assertEqual(result["code"], code)
        self.assertIs(result["passed"], code == "ok")
        if code == "ok":
            self.assertEqual(result["cli"], str(called))
            self.assertEqual(result["action"], "wiki.read")
            self.assertEqual(result["cli_version"], "0.6.0")
            self.assertEqual(result["report_version"], 1)
        else:
            self.assertEqual(result["fallback"], "manual")
        self.assertEqual(self.trace.read_text() if self.trace.exists() else None,
                         str(called) if called else None)
        self.assertEqual(self.config.read_bytes() if self.config.exists() else None, prior)
        return result

    def test_selection(self):
        self.check("cli_missing")  # Never pick the file found in cwd / PATH.
        stub(self.default)
        self.config.write_text(json.dumps({"toolbox_root": str(self.mod)}))
        self.assertEqual(self.check("ok", called=self.default)["source"], "default")
        self.config.write_text(json.dumps({"toolbox_cli": str(self.configured)}))
        self.assertEqual(self.check("ok", called=self.configured)["source"], "config")
        self.config.write_text("[")
        self.assertEqual(self.check("ok", cli=self.default, called=self.default)["source"], "explicit")
        self.check("invalid_config")
        for value in ("dst-toolbox", "", None, [], str(self.mod / "../mod/dst-toolbox")):
            self.config.write_text(json.dumps({"toolbox_cli": value}))
            self.check("invalid_path")
        self.config.write_text(json.dumps({"toolbox_cli": str(self.base / "absent")}))
        self.check("cli_missing")
        self.check("invalid_path", cli="./dst-toolbox")

    def test_reports(self):
        stub(self.default)
        self.check("probe_failed", status=1, called=self.default)
        for report in ("not JSON", "[]", json.dumps(REPORT) + "\n\n", "log\n" + json.dumps(REPORT)):
            self.check("invalid_report", report=report, called=self.default)
        for changes in ({"passed": "true"}, {"passed": False}, {"code": "failed"},
                        {"report_version": "1"}, {"report_version": 2}, {"command": "doctor"},
                        {"data": {"actions": "wiki.read"}}):
            self.check("invalid_report", report=json.dumps(REPORT | changes), called=self.default)
        for version in ("0.5.99", "0.6.0.dev1", "x"):
            self.check("incompatible_version", report=json.dumps(REPORT | {"cli_version": version}),
                       called=self.default)
        self.check("action_unavailable", report=json.dumps(REPORT | {"data": {"actions": ["wiki.READ"]}}),
                   called=self.default)

    def test_install_link(self):
        current = self.default.parent
        release = Path("releases") / ("1" * 64)
        stub(current.parent / release / self.default.name)
        current.symlink_to(self.mod, target_is_directory=True)
        self.check("invalid_path")
        current.unlink()
        current.symlink_to(release, target_is_directory=True)
        if self.ps:
            self.check("invalid_path")
        else:
            self.check("ok", called=self.default)


@unittest.skipUnless(sys.platform == "darwin", "requires system JXA")
class MacDiscovery(Discovery, unittest.TestCase):
    ps = False
    command = ["/bin/bash", SCRIPTS / "find_toolbox.sh", "--action", "wiki.read"]


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("pwsh"), "requires pwsh on macOS")
class PowerShellDiscovery(Discovery, unittest.TestCase):
    ps = True
    command = [shutil.which("pwsh"), "-NoProfile", "-File", SCRIPTS / "find_toolbox.ps1",
               "-Action", "wiki.read"]


if __name__ == "__main__":
    unittest.main()
