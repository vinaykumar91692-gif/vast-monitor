"""ensure_linger() in install-user.sh: the agent is a systemd user service, so lingering must be on
or the agent stops at logout. Runs the function against fake loginctl/sudo only (never the real ones)."""
import os, re, stat, subprocess, tempfile, unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "install-user.sh"
FUNCTION = re.search(r"# linger-begin\n(.*?)# linger-end", SCRIPT.read_text(), re.S).group(1)


class EnsureLinger(unittest.TestCase):
    def run_case(self, linger, plain_ok, sudo_ok, sudo_present=True, loginctl_present=True):
        with tempfile.TemporaryDirectory(prefix="vast-linger-") as root:
            bin_dir = Path(root) / "bin"
            bin_dir.mkdir()
            log = Path(root) / "calls.log"

            def tool(name, body):
                path = bin_dir / name
                path.write_text("#!/bin/sh\n" + body + "\n")
                path.chmod(path.stat().st_mode | stat.S_IXUSR)

            tool("id", 'case "$1" in -un) echo fixture;; -u) echo 1000;; esac')
            if loginctl_present:
                tool("loginctl", 'echo "loginctl $*" >> "$LOG"\n'
                     'case "$1" in show-user) echo "$LINGER";; enable-linger) [ "$PLAIN_OK" = 1 ];; esac')
            if sudo_present:
                tool("sudo", 'echo "sudo $*" >> "$LOG"\n[ "$1" = -n ] && shift\n[ "$SUDO_OK" = 1 ] && exit 0 || exit 1')
            env = {"PATH": str(bin_dir) + os.pathsep + "/usr/bin:/bin", "LOG": str(log), "LINGER": linger,
                   "PLAIN_OK": "1" if plain_ok else "0", "SUDO_OK": "1" if sudo_ok else "0"}
            result = subprocess.run(["sh", "-c", FUNCTION + "\nensure_linger"], env=env, stdin=subprocess.DEVNULL,
                                    capture_output=True, text=True)
            calls = log.read_text().splitlines() if log.exists() else []
            return result, calls

    def test_already_lingering_changes_nothing(self):
        result, calls = self.run_case("yes", False, False)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(calls, ["loginctl show-user fixture -p Linger --value"])

    def test_enables_without_sudo(self):
        result, calls = self.run_case("no", True, False)
        self.assertEqual(result.returncode, 0)
        self.assertIn("Enabled lingering", result.stdout)
        self.assertNotIn("sudo", " ".join(calls))

    def test_falls_back_to_passwordless_sudo(self):
        result, calls = self.run_case("no", False, True)
        self.assertEqual(result.returncode, 0)
        self.assertIn("Enabled lingering", result.stdout)
        self.assertIn("sudo -n loginctl enable-linger fixture", calls)

    def test_warns_with_exact_command_when_it_cannot(self):
        result, _ = self.run_case("no", False, False)
        self.assertEqual(result.returncode, 0, "a missing privilege must not fail the install")
        self.assertIn("sudo loginctl enable-linger fixture", result.stderr)

    def test_no_loginctl_is_silent(self):
        result, calls = self.run_case("no", False, False, loginctl_present=False)
        self.assertEqual((result.returncode, result.stderr, calls), (0, "", []))


if __name__ == "__main__":
    unittest.main()
