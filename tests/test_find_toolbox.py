"""Isolated macOS discovery checks and PowerShell output checks on either platform."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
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

    def check(self, code, *, cli=None, report=None, status=0, called=None, timeout=25):
        args = [*self.command]
        if cli is not None:
            args.extend(["-Cli" if self.ps else "--cli", str(cli)])
        output = json.dumps(REPORT) + "\n" if report is None else report
        self.trace.unlink(missing_ok=True)
        prior = self.config.read_bytes() if self.config.exists() else None
        proc = subprocess.run(args, cwd=self.mod, capture_output=True, timeout=timeout,
                              env=dict(self.env, REPORT=output, STATUS=str(status)))
        self.assertEqual(proc.stderr, b"")
        self.assertEqual(proc.returncode, 0 if code == "ok" else 2, proc.stdout)
        self.assertEqual(len(proc.stdout.splitlines()), 1)
        if self.ps:
            self.assertTrue(proc.stdout.isascii())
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
    def test_large_report(self):
        stub(self.default)
        text = json.dumps(REPORT | {"padding": "a" * (128 * 1024)})
        self.check("ok", called=self.default, report=text, timeout=5)

    def test_oversized_report(self):
        stub(self.default)
        text = json.dumps(REPORT | {"padding": "a" * (320 * 1024)})
        self.check("probe_failed", called=self.default, report=text, timeout=5)

    def test_inherited_writer(self):
        # Parent exiting does not imply EOF. A child may still have the write end.
        path = stub(self.default)
        path.write_text(path.read_text().replace('exit "$STATUS"', '/bin/sleep 5 &'))
        self.check("probe_failed", called=path, timeout=3)

    def test_timeout_stops_probe_ignoring_termination(self):
        path = stub(self.default)
        path.write_text(path.read_text().replace(
            'exit "$STATUS"', 'echo $$ > "$TRACE.pid"\ntrap "" TERM\nexec /bin/sleep 25'))
        self.check("probe_failed", called=path, timeout=20)
        pid = int(Path(str(self.trace) + ".pid").read_text())
        for _ in range(50):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.02)
        self.fail("timed-out probe still running")

    ps = False
    command = ["/bin/bash", SCRIPTS / "find_toolbox.sh", "--action", "wiki.read"]


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("pwsh"), "requires pwsh on macOS")
class PowerShellDiscovery(Discovery, unittest.TestCase):
    def test_ascii_json_and_caller_state(self):
        path = stub(self.base / "用户 🚀, [test]" / "dst-toolbox.exe")
        script = """
$before = $OutputEncoding
& $env:PROBE -Action wiki.read -Cli $env:EXPECTED
$captured = & $env:PROBE -Action wiki.read -Cli $env:EXPECTED | ConvertFrom-Json
if (!$captured.passed -or $captured.cli -cne $env:EXPECTED) { exit 11 }
if ($OutputEncoding -ne $before) { exit 12 }
$failed = & $env:PROBE -Action missing -Cli $env:EXPECTED | ConvertFrom-Json
if ($failed.code -ne "action_unavailable" -or $LASTEXITCODE -ne 2) { exit 13 }
if ($OutputEncoding -ne $before) { exit 14 }
exit 0
"""
        env = dict(self.env, PROBE=str(self.command[3]), EXPECTED=str(path),
                   REPORT=json.dumps(REPORT), STATUS="0")
        proc = subprocess.run([self.command[0], "-NoProfile", "-Command", script],
                              cwd=self.mod, env=env, capture_output=True, timeout=10)
        self.assertEqual((proc.returncode, proc.stderr), (0, b""))
        self.assertTrue(proc.stdout.isascii())
        self.assertEqual(json.loads(proc.stdout)["cli"], str(path))

    ps = True
    command = [shutil.which("pwsh"), "-NoProfile", "-File", SCRIPTS / "find_toolbox.ps1",
               "-Action", "wiki.read"]


class PowerShellOutput(unittest.TestCase):
    def test_invalid_action_without_console(self):
        # This early error path needs neither an installed CLI nor a user configuration.
        hosts = [shutil.which("pwsh")]
        if os.name == "nt":
            hosts.append(shutil.which("powershell"))
        if not any(hosts):
            self.skipTest("requires PowerShell")
        action = '错"误\\🚀'
        for host in filter(None, hosts):
            with self.subTest(host=host):
                proc = subprocess.run(
                    [host, "-NoProfile", "-NonInteractive", "-File",
                     SCRIPTS / "find_toolbox.ps1", "-Action", action],
                    stdin=subprocess.DEVNULL, capture_output=True, timeout=10,
                    creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
                    start_new_session=os.name != "nt")
                self.assertEqual((proc.returncode, proc.stderr), (2, b""))
                self.assertTrue(proc.stdout.isascii())
                self.assertEqual(len(proc.stdout.splitlines()), 1)
                result = json.loads(proc.stdout)
                self.assertEqual((result["code"], result["action"]), ("invalid_arguments", action))


if __name__ == "__main__":
    unittest.main()
