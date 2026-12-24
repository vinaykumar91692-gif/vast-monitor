#!/usr/bin/env python3
"""Smoke-test the Linux agent installer: install, update and uninstall.

Usage: python3 agent/test-install.py dist/Vast-Monitor-Agent-linux-x86_64.tar.gz

Extracts the release tarball, runs its installer in a throwaway HOME through a
pseudo-terminal (the password prompt needs a TTY), checks the agent answers
HTTPS, that `--update` replaces the binary and restarts it, and that
`--uninstall` removes the service, binary and configuration.
"""
import json
import os
import pty
import select
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request

PASSWORD = "vast-monitor-installer-test"


def security_contract():
    """Local-only regression checks; never run sudo or alter host controls."""
    from pathlib import Path
    source = (Path(__file__).resolve().parent / "install-user.sh").read_text()
    assert 'install -m 4755' not in source, "world-executable setuid helper"
    assert 'VAST_AGENT_TRUSTED_SHA256' in source, "missing independent approval gate"
    assert 'setfacl' in source, "missing per-account access control"
    assert 'sha256sum' in source, "missing staged artifact digest check"
    assert 'sudo_ok =' not in source, "test must never modify system controls"
    assert '"$unit_target.tmp"' not in source, "root must not open predictable user-writable unit temp"
    assert 'apply_controls_state()' in source, "controls state must be applied to existing installations"
    assert 'runuser -u' in source, "root must update user files as that user"
    if os.geteuid() != 0:
        with tempfile.TemporaryDirectory(prefix="vast-controls-fixture-") as root:
            from pathlib import Path
            home = Path(root) / "home"
            config = home / ".config/vast-monitor-agent"
            unit_dir = home / ".config/systemd/user"
            bin_dir = home / ".local/bin"
            fakebin = Path(root) / "bin"
            for directory in (config, unit_dir, bin_dir, fakebin):
                directory.mkdir(parents=True)
            (bin_dir / "vast-monitor-agent").write_text("#!/bin/sh\nexit 0\n")
            (bin_dir / "vast-monitor-agent").chmod(0o755)
            (config / "agent.env").write_text("VAST_AGENT_BIND=127.0.0.1:9455\nVAST_AGENT_DOCKER=0\nVAST_AGENT_CONTROLS=0\n")
            unit = unit_dir / "vast-monitor-agent.service"
            unit.write_text("[Service]\nNoNewPrivileges=yes\nEnvironment=VAST_AGENT_CONTROLS=0\nExecStart=/bin/true\n")
            sentinel = Path(root) / "sentinel"
            sentinel.write_text("untouched")
            (unit_dir / "vast-monitor-agent.service.tmp").symlink_to(sentinel)
            log = Path(root) / "systemctl.log"
            for name, body in (("uname", "echo Linux"), ("systemctl", 'printf "%s\\n" "$*" >> "$LOG"'), ("loginctl", 'case "$1" in show-user) echo yes;; esac')):
                path = fakebin / name
                path.write_text("#!/bin/sh\n" + body + "\n")
                path.chmod(0o755)
            env = dict(os.environ, HOME=str(home), LOG=str(log), FIXTURE=root, PATH=str(fakebin) + os.pathsep + os.environ["PATH"])
            for value in ("1", "0"):
                result = subprocess.run(["sh", str(Path(__file__).resolve().parent / "install-user.sh"), "--apply-controls-state", value], env=env, capture_output=True, text=True)
                assert result.returncode == 0, result.stderr
                assert "VAST_AGENT_CONTROLS=" + value in (config / "agent.env").read_text()
                assert "Environment=VAST_AGENT_CONTROLS=" + value in unit.read_text()
                assert "NoNewPrivileges=" not in unit.read_text()
            assert sentinel.read_text() == "untouched"
            assert log.read_text().count("--user restart vast-monitor-agent.service") == 2
            print("Controls state fixture passed: enable, disable, restart and symlink sentinel.")
            # Redirect every privileged destination to the fixture and emulate
            # only the Linux admin tools; never invoke real sudo or systemctl.
            import hashlib
            stage = Path(root) / "stage"
            stage.mkdir()
            helper_dir = Path(root) / "libexec"
            helper_dir.mkdir()
            sudoers = Path(root) / "sudoers"
            sudoers.mkdir()
            fixture_script = source.replace("system_helper=/usr/local/libexec/vast-monitor-agent-helper", "system_helper=" + str(helper_dir / "vast-monitor-agent-helper"))
            fixture_script = fixture_script.replace("sudoers_dir=/etc/sudoers.d", "sudoers_dir=" + str(sudoers))
            (stage / "install-user.sh").write_text(fixture_script)
            fake = {
                "id": 'case "$1" in -un) if [ "${SIMULATE_USER:-0}" = 1 ]; then echo fixture; else echo root; fi;; -u) if [ "$#" = 1 ] && [ "${SIMULATE_USER:-0}" != 1 ]; then echo 0; else /usr/bin/id -u; fi;; esac',
                "chown": "exit 0",
                "setfacl": '''printf '%s\\n' "$*" >> "$FIXTURE/setfacl.log"
spec=
while [ "$#" -gt 0 ]; do
    case "$1" in
        -b) rm -f "$FIXTURE/acl_spec"; shift ;;
        -m) spec=$2; shift 2 ;;
        *) shift ;;
    esac
done
if [ -n "$spec" ]; then printf '%s\\n' "$spec" > "$FIXTURE/acl_spec"; fi''',
                "getfacl": '''if [ -f "$FIXTURE/acl_override" ]; then cat "$FIXTURE/acl_override"; exit 0; fi
spec=""
[ -f "$FIXTURE/acl_spec" ] && spec=$(cat "$FIXTURE/acl_spec")
python3 -c 'import sys
spec = sys.argv[1]
print("user::rwx")
if not spec:
    print("group::---")
    print("other::---")
else:
    for entry in spec.split(","):
        key, _, value = entry.partition(":")
        label = {"u": "user", "g": "group", "m": "mask", "o": "other"}.get(key)
        if label:
            print(label + ":" + value)
' "$spec"''',
                "sha256sum": '''python3 -c 'import hashlib,sys; p=sys.argv[1]; print(hashlib.sha256(open(p,"rb").read()).hexdigest(), p)' "$1"''',
                "stat": '''if [ "$2" = "%u:%a" ]; then echo 0:755
elif [ "$2" = "%u:%g:%a" ]; then
    if [ "${STAT_DROP_SETUID:-0}" = 1 ]; then
        case "$3" in */vast-monitor-agent-helper) printf '0:0:700\\n'; exit 0 ;; esac
    fi
    printf '0:0:'
    python3 -c 'import os,sys; print(format(os.stat(sys.argv[1]).st_mode & 4095,"o"))' "$3"
else
    python3 -c 'import os,sys; print(format(os.stat(sys.argv[1]).st_mode & 4095,"o"))' "$3"
fi''',
                "sudo": 'if [ "$1" = -n ]; then shift; fi; "$@"',
                "loginctl": 'case "$1" in show-user) echo yes;; esac',
            }
            for name, body in fake.items():
                path = fakebin / name
                path.write_text("#!/bin/sh\n" + body + "\n")
                path.chmod(0o755)
            binary = bin_dir / "vast-monitor-agent"
            helper = helper_dir / "vast-monitor-agent-helper"
            old = b"old restricted helper"
            helper.write_bytes(old)
            helper.chmod(0o700)
            env["SIMULATE_USER"] = "1"
            env["VAST_AGENT_TRUSTED_SHA256"] = "0" * 64
            command = ["sh", str(stage / "install-user.sh")]
            failed = subprocess.run(command + ["--enable-controls"], env=env, capture_output=True, text=True)
            assert failed.returncode != 0 and helper.read_bytes() == old, failed.stderr
            (Path(root) / "setfacl.log").unlink(missing_ok=True)
            env["VAST_AGENT_TRUSTED_SHA256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
            enabled = subprocess.run(command + ["--enable-controls"], env=env, capture_output=True, text=True)
            assert enabled.returncode == 0, enabled.stdout + enabled.stderr
            assert helper.read_bytes() == binary.read_bytes()
            assert "VAST_AGENT_CONTROLS=1" in (config / "agent.env").read_text()
            acl_log = (Path(root) / "setfacl.log").read_text().splitlines()
            assert len(acl_log) >= 3 and acl_log[0].startswith("-b "), acl_log
            assert acl_log[1].startswith("-b ") and acl_log[1].endswith("/helper"), acl_log
            assert acl_log[2].startswith("-m "), acl_log
            # Without an independent digest, --update keeps the working
            # restricted helper and does not refresh it to the new binary.
            retained_binary = stage / "vast-monitor-agent"
            retained_binary.write_bytes(binary.read_bytes())
            retained_binary.chmod(0o755)
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            preserved = subprocess.run(command + ["--update"], env=env, capture_output=True, text=True)
            assert preserved.returncode == 0, preserved.stdout + preserved.stderr
            assert helper.read_bytes() == binary.read_bytes()
            assert "VAST_AGENT_CONTROLS=1" in unit.read_text()
            assert "Existing helper was not refreshed" in preserved.stderr
            assert helper.stat().st_mode & 0o007 == 0
            updated_binary = stage / "vast-monitor-agent"
            updated_binary.write_text("#!/bin/sh\n# newer binary\nexit 0\n")
            updated_binary.chmod(0o755)
            env["VAST_AGENT_TRUSTED_SHA256"] = hashlib.sha256(updated_binary.read_bytes()).hexdigest()
            env["SIMULATE_USER"] = "1"
            upgrade = subprocess.run(command + ["--update"], env=env, capture_output=True, text=True)
            assert upgrade.returncode == 0, upgrade.stdout + upgrade.stderr
            assert helper.read_bytes() == updated_binary.read_bytes()
            assert "VAST_AGENT_CONTROLS=1" in unit.read_text()
            disabled = subprocess.run(command + ["--disable-controls"], env=env, capture_output=True, text=True)
            assert disabled.returncode == 0, disabled.stdout + disabled.stderr
            assert not helper.exists() and "VAST_AGENT_CONTROLS=0" in unit.read_text()
            # An update with a legacy world-accessible helper and no trusted
            # digest revokes it without promoting controls.
            (config / "agent.env").write_text("VAST_AGENT_BIND=127.0.0.1:9455\nVAST_AGENT_DOCKER=0\nVAST_AGENT_CONTROLS=1\n")
            unit.write_text(unit.read_text().replace("Environment=VAST_AGENT_CONTROLS=0", "Environment=VAST_AGENT_CONTROLS=1"))
            helper.write_bytes(b"unsafe legacy")
            helper.chmod(0o4755)
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            revoked_update = subprocess.run(command + ["--update"], env=env, capture_output=True, text=True)
            assert revoked_update.returncode == 0, revoked_update.stdout + revoked_update.stderr
            assert not helper.exists()
            assert "VAST_AGENT_CONTROLS=0" in (config / "agent.env").read_text()
            assert "Environment=VAST_AGENT_CONTROLS=0" in unit.read_text()
            helper.write_bytes(b"unsafe legacy")
            helper.chmod(0o4755)
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            revoked = subprocess.run(command + ["--enable-controls"], env=env, capture_output=True, text=True)
            assert revoked.returncode != 0 and not helper.exists(), revoked.stdout + revoked.stderr
            # Group-writable legacy helpers are unsafe as well, on update and enable.
            (config / "agent.env").write_text("VAST_AGENT_BIND=127.0.0.1:9455\nVAST_AGENT_DOCKER=0\nVAST_AGENT_CONTROLS=1\n")
            unit.write_text(unit.read_text().replace("Environment=VAST_AGENT_CONTROLS=0", "Environment=VAST_AGENT_CONTROLS=1"))
            helper.write_bytes(b"group-writable legacy")
            helper.chmod(0o4770)
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            group_revoked = subprocess.run(command + ["--update"], env=env, capture_output=True, text=True)
            assert group_revoked.returncode == 0, group_revoked.stdout + group_revoked.stderr
            assert not helper.exists()
            assert "VAST_AGENT_CONTROLS=0" in (config / "agent.env").read_text()
            assert "Environment=VAST_AGENT_CONTROLS=0" in unit.read_text()
            helper.write_bytes(b"group-writable legacy")
            helper.chmod(0o4770)
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            group_enable = subprocess.run(command + ["--enable-controls"], env=env, capture_output=True, text=True)
            assert group_enable.returncode != 0 and not helper.exists(), group_enable.stdout + group_enable.stderr
            # Stale sudoers rules are removed when controls are disabled or the
            # helper is gone, even if --update otherwise keeps settings.
            sudoers_file = sudoers / "vast-monitor-agent"
            (config / "agent.env").write_text("VAST_AGENT_BIND=127.0.0.1:9455\nVAST_AGENT_DOCKER=0\nVAST_AGENT_CONTROLS=0\n")
            helper.write_bytes(b"restricted helper")
            helper.chmod(0o4700)
            sudoers_file.write_text("fixture stale sudoers rule\n")
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            stale_disabled = subprocess.run(command + ["--update"], env=env, capture_output=True, text=True)
            assert stale_disabled.returncode == 0, stale_disabled.stdout + stale_disabled.stderr
            assert not sudoers_file.exists()
            assert helper.exists()
            assert "VAST_AGENT_CONTROLS=0" in (config / "agent.env").read_text()
            helper.unlink()
            (config / "agent.env").write_text("VAST_AGENT_BIND=127.0.0.1:9455\nVAST_AGENT_DOCKER=0\nVAST_AGENT_CONTROLS=1\n")
            unit.write_text(unit.read_text().replace("Environment=VAST_AGENT_CONTROLS=0", "Environment=VAST_AGENT_CONTROLS=1"))
            sudoers_file.write_text("fixture stale sudoers rule\n")
            env.pop("VAST_AGENT_TRUSTED_SHA256", None)
            stale_missing = subprocess.run(command + ["--update"], env=env, capture_output=True, text=True)
            assert stale_missing.returncode == 0, stale_missing.stdout + stale_missing.stderr
            assert not sudoers_file.exists()
            # An unexpected inherited ACL entry fails verification and install.
            (config / "agent.env").write_text("VAST_AGENT_BIND=127.0.0.1:9455\nVAST_AGENT_DOCKER=0\nVAST_AGENT_CONTROLS=0\n")
            unit.write_text(unit.read_text().replace("Environment=VAST_AGENT_CONTROLS=1", "Environment=VAST_AGENT_CONTROLS=0"))
            env["VAST_AGENT_TRUSTED_SHA256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
            (Path(root) / "acl_override").write_text(
                f"user::rwx\nuser:{os.getuid()}:--x\nuser:4242:r--\ngroup::---\nmask::--x\nother::---\n"
            )
            acl_failed = subprocess.run(command + ["--enable-controls"], env=env, capture_output=True, text=True)
            assert acl_failed.returncode != 0 and not helper.exists(), acl_failed.stdout + acl_failed.stderr
            assert "Could not install restricted helper." in acl_failed.stderr
            assert "VAST_AGENT_CONTROLS=0" in (config / "agent.env").read_text()
            (Path(root) / "acl_override").unlink()
            # If the final setuid/mode verification fails after the move,
            # controls fail closed and the helper is removed.
            env["STAT_DROP_SETUID"] = "1"
            setuid_failed = subprocess.run(command + ["--enable-controls"], env=env, capture_output=True, text=True)
            assert setuid_failed.returncode != 0 and not helper.exists(), setuid_failed.stdout + setuid_failed.stderr
            assert "verification failed" in setuid_failed.stderr
            assert "VAST_AGENT_CONTROLS=0" in (config / "agent.env").read_text()
            assert "Environment=VAST_AGENT_CONTROLS=0" in unit.read_text()
            env.pop("STAT_DROP_SETUID")
            print("Controls lifecycle fixture passed: digest failure, enable, preserve, upgrade, disable, legacy/group-writable revoke, stale sudoers removal, ACL and setuid verification.")
    from unittest.mock import patch
    class Response:
        status = 200
        def __enter__(self): return self
        def __exit__(self, *args): pass
        def read(self): return b'{"salt":"' + b'0' * 64 + b'"}'
    def check_request(request, **kwargs):
        assert request.get_header("Authorization") == "Bearer " + "a" * 64
        return Response()
    with patch("urllib.request.urlopen", side_effect=check_request):
        assert auth_ok(12345, "a" * 64)
    print("Installer security contract passed (local only).")


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def auth_ok(port, token):
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    try:
        request = urllib.request.Request(f"https://127.0.0.1:{port}/v1/auth", headers={"Authorization": "Bearer " + token})
        with urllib.request.urlopen(request, context=context, timeout=5) as response:
            body = json.loads(response.read().decode())
            return response.status == 200 and len(body.get("salt", "")) == 64
    except (OSError, ValueError, urllib.error.URLError):
        return False


def wait_auth(port, token, expected=True, timeout=10):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if auth_ok(port, token) == expected:
            return True
        time.sleep(0.25)
    return False


def agent_pid(home):
    pid_file = os.path.join(home, ".config/vast-monitor-agent/agent.pid")
    if os.path.exists(pid_file):
        try:
            return int(open(pid_file).read().strip())
        except ValueError:
            pass
    result = subprocess.run(["pgrep", "-f", os.path.join(home, ".local/bin/vast-monitor-agent")],
                            capture_output=True, text=True)
    pids = [int(line) for line in result.stdout.split() if line.isdigit()]
    return pids[0] if pids else None


def alive(pid):
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def install_in_pty(stage, home, port):
    """Run install-user.sh in a pseudo-terminal and answer its password prompts."""
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(stage)
        os.environ["HOME"] = home
        os.execvp("sh", ["sh", "./install-user.sh", "127.0.0.1", str(port), "--no-docker", "--no-controls"])
    output = b""
    sent_first = sent_second = 0
    deadline = time.time() + 180
    status = None
    while True:
        if time.time() > deadline:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
            raise AssertionError("install timed out:\n" + output.decode(errors="replace"))
        ready, _, _ = select.select([fd], [], [], 0.2)
        chunk = b""
        if ready:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                chunk = b""
        output += chunk
        first = output.count(b"Agent password (at least")
        while sent_first < first:
            os.write(fd, (PASSWORD + "\n").encode())
            sent_first += 1
        second = output.count(b"Confirm agent password")
        while sent_second < second:
            os.write(fd, (PASSWORD + "\n").encode())
            sent_second += 1
        if not chunk:
            done, status = os.waitpid(pid, os.WNOHANG)
            if done:
                break
    os.close(fd)
    return os.waitstatus_to_exitcode(status), output.decode(errors="replace")


def main():
    if len(sys.argv) == 2 and sys.argv[1] == "--security-tests":
        security_contract()
        return 0
    if os.geteuid() == 0:
        raise SystemExit("Refusing to run installer smoke test as root")
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 agent/test-install.py Vast-Monitor-Agent-linux-<arch>.tar.gz")
    archive = os.path.abspath(sys.argv[1])
    temp = tempfile.mkdtemp(prefix="vast-agent-test-")
    home = os.path.join(temp, "home")
    os.makedirs(home)
    fakebin = os.path.join(temp, "fakebin")
    os.makedirs(fakebin)
    # The smoke test must never stop a real user service or invoke sudo.
    for program in ("sudo", "systemctl", "loginctl"):
        path = os.path.join(fakebin, program)
        with open(path, "w") as fh:
            fh.write("#!/bin/sh\nexit 1\n")
        os.chmod(path, 0o755)
    port = free_port()
    env = dict(os.environ, HOME=home, PATH=fakebin + os.pathsep + os.environ.get("PATH", ""))
    os.environ["PATH"] = env["PATH"]
    try:
        with tarfile.open(archive) as bundle:
            try:
                bundle.extractall(temp, filter="fully_trusted")
            except TypeError:
                bundle.extractall(temp)
        stage = os.path.join(temp, "agent")
        status, output = install_in_pty(stage, home, port)
        assert status == 0, "install failed (%s):\n%s" % (status, output)
        assert "Host ID" in output, output
        binary = os.path.join(home, ".local/bin/vast-monitor-agent")
        config = os.path.join(home, ".config/vast-monitor-agent")
        for path in (binary, os.path.join(config, "cert.pem"), os.path.join(config, "key.pem"),
                     os.path.join(config, "credential"), os.path.join(config, "agent.env")):
            assert os.path.exists(path), "missing " + path
        assert os.access(binary, os.X_OK), "agent binary is not executable"
        with open(os.path.join(config, "credential"), encoding="ascii") as credential:
            token = credential.read().strip().split(".", 1)[1]
        assert wait_auth(port, token), "agent is not answering authenticated HTTPS after install"

        before_pid = agent_pid(home)
        assert alive(before_pid), "agent process is not running after install"
        before_inode = os.stat(binary).st_ino
        update = subprocess.run(["sh", "./install-user.sh", "--update"], cwd=stage, env=env,
                                capture_output=True, text=True, timeout=180)
        assert update.returncode == 0, update.stdout + update.stderr
        assert "updated and restarted" in update.stdout, update.stdout + update.stderr
        after_pid = agent_pid(home)
        assert alive(after_pid) and after_pid != before_pid, (before_pid, after_pid)
        assert os.stat(binary).st_ino != before_inode, "binary was not replaced"
        assert wait_auth(port, token), "agent is not answering authenticated HTTPS after update"

        remove = subprocess.run(["sh", "./install-user.sh", "--uninstall"], cwd=stage, env=env,
                                capture_output=True, text=True, timeout=60)
        assert remove.returncode == 0, remove.stdout + remove.stderr
        assert not os.path.exists(binary) and not os.path.exists(config)
        assert wait_auth(port, token, expected=False), "agent still answering after uninstall"
        deadline = time.time() + 5
        while alive(after_pid) and time.time() < deadline:
            time.sleep(0.1)
        assert not alive(after_pid), "agent still running after uninstall"
        print("Agent installer smoke test passed: install, update and uninstall.")
        return 0
    finally:
        pid = agent_pid(home)
        if alive(pid):
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass
        shutil.rmtree(temp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
