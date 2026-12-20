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


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def auth_ok(port):
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    try:
        with urllib.request.urlopen(f"https://127.0.0.1:{port}/v1/auth", context=context, timeout=5) as response:
            body = json.loads(response.read().decode())
            return response.status == 200 and len(body.get("salt", "")) == 64
    except (OSError, ValueError, urllib.error.URLError):
        return False


def wait_auth(port, expected=True, timeout=10):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if auth_ok(port) == expected:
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
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 agent/test-install.py Vast-Monitor-Agent-linux-<arch>.tar.gz")
    archive = os.path.abspath(sys.argv[1])
    temp = tempfile.mkdtemp(prefix="vast-agent-test-")
    home = os.path.join(temp, "home")
    os.makedirs(home)
    port = free_port()
    env = dict(os.environ, HOME=home)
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
        assert wait_auth(port), "agent is not answering HTTPS after install"

        helper = "/usr/local/libexec/vast-monitor-agent-helper"
        sudoers = "/etc/sudoers.d/vast-monitor-agent"
        sudo_ok = subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0
        if sudo_ok:
            # An older unit carried NoNewPrivileges=yes, which blocks the setuid helper; enabling must strip it.
            unit_dir = os.path.join(home, ".config/systemd/user")
            os.makedirs(unit_dir, exist_ok=True)
            unit_path = os.path.join(unit_dir, "vast-monitor-agent.service")
            with open(unit_path, "w") as fh:
                fh.write("[Service]\nExecStart=%h/.local/bin/vast-monitor-agent\nNoNewPrivileges=yes\n")
            enable = subprocess.run(["sudo", "-n", "env", f"HOME={home}", "sh", "./install-user.sh", "--enable-controls"], cwd=stage, env=env,
                                    capture_output=True, text=True, timeout=60)
            assert enable.returncode == 0, enable.stdout + enable.stderr
            assert os.path.exists(helper) and os.stat(helper).st_mode & 0o4000, "control helper not installed setuid"
            assert "NoNewPrivileges" not in open(unit_path).read(), "enabling controls left NoNewPrivileges in the service unit"
            assert os.path.exists(sudoers), "sudoers rule missing"
            bad = subprocess.run(["sudo", "-n", helper, "--control", "fan-pwm", "../x", "1", "50"],
                                 capture_output=True, text=True, timeout=30)
            assert bad.returncode != 0 and "Invalid sensor name" in bad.stdout, bad.stdout + bad.stderr
            disable = subprocess.run(["sudo", "-n", "env", f"HOME={home}", "sh", "./install-user.sh", "--disable-controls"], cwd=stage, env=env,
                                     capture_output=True, text=True, timeout=60)
            assert disable.returncode == 0, disable.stdout + disable.stderr
            assert not os.path.exists(helper) and not os.path.exists(sudoers), "controls were not disabled"
            enable = subprocess.run(["sudo", "-n", "env", f"HOME={home}", "sh", "./install-user.sh", "--enable-controls"], cwd=stage, env=env,
                                    capture_output=True, text=True, timeout=60)
            assert enable.returncode == 0, enable.stdout + enable.stderr
            helper_before = (os.stat(helper).st_ino, os.stat(helper).st_mtime_ns)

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
        assert wait_auth(port), "agent is not answering HTTPS after update"
        if sudo_ok:
            assert os.path.exists(helper) and os.stat(helper).st_mode & 0o4000, "control helper missing after update"
            helper_after = (os.stat(helper).st_ino, os.stat(helper).st_mtime_ns)
            assert helper_after != helper_before, "control helper was not refreshed by --update"

        remove = subprocess.run(["sh", "./install-user.sh", "--uninstall"], cwd=stage, env=env,
                                capture_output=True, text=True, timeout=60)
        assert remove.returncode == 0, remove.stdout + remove.stderr
        assert not os.path.exists(binary) and not os.path.exists(config)
        assert wait_auth(port, expected=False), "agent still answering after uninstall"
        deadline = time.time() + 5
        while alive(after_pid) and time.time() < deadline:
            time.sleep(0.1)
        assert not alive(after_pid), "agent still running after uninstall"
        if sudo_ok:
            assert not os.path.exists(helper) and not os.path.exists(sudoers), "control helper not removed by uninstall"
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
