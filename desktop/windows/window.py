"""Desktop lifetime for Vast Monitor on Windows and macOS."""
import copy
import http.client
import json
import os
import secrets
import re
import tempfile
from pathlib import Path
import subprocess
import sys
import threading
import time

import monitor
from credentials import CredentialError, Credentials


def browser():
    """Return the path of an installed Chromium-based browser, or None."""
    if sys.platform == "win32":
        roots = [Path(os.environ[k]) for k in ("ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA") if k in os.environ]
        paths = ["Microsoft/Edge/Application/msedge.exe", "Google/Chrome/Application/chrome.exe",
                 "BraveSoftware/Brave-Browser/Application/brave.exe"]
        return next((root / p for p in paths for root in roots if (root / p).is_file()), None)
    if sys.platform == "darwin":
        roots = [Path("/Applications"), Path.home() / "Applications"]
        paths = [f"{name}.app/Contents/MacOS/{name}" for name in ("Google Chrome", "Microsoft Edge", "Brave Browser")]
        return next((root / p for p in paths for root in roots if (root / p).is_file()), None)
    import shutil
    for name in ("chromium", "chromium-browser", "google-chrome", "google-chrome-stable",
                 "brave-browser", "microsoft-edge", "microsoft-edge-stable"):
        found = shutil.which(name)
        if found:
            return found
    return None


class WindowHandler(monitor.Handler):
    def desktop_authorized(self):
        supplied = self.session_cookie("vmDesktop")
        return self.valid_host() and secrets.compare_digest(supplied, self.server.desktop_token)

    def do_GET(self):
        launch = re.fullmatch(r"/launch/([\w-]+)", self.path)
        if launch and self.valid_host():
            with self.server.launch_lock:
                if self.server.launch_token and secrets.compare_digest(launch[1], self.server.launch_token):
                    self.server.launch_token = None
                    self.send_response(303)
                    self.send_header("Location", "/?desktop=1")
                    self.send_header("Set-Cookie", f"vmDesktop{self.server.server_port}={self.server.desktop_token}; "
                                     "Path=/; HttpOnly; SameSite=Strict")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Referrer-Policy", "no-referrer")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
        if not self.desktop_authorized():
            return self.reply({}, 403)
        super().do_GET()

    def do_POST(self):
        if not self.desktop_authorized():
            return self.reply({}, 403)
        if self.path != "/api/window":
            lock = self.server.host_lock if self.path.startswith("/api/hub/") else self.server.account_lock
            with lock:
                return super().do_POST()
        # End the server on window close even if the browser has background tasks.
        if not (self.headers.get("Origin") == "http://" + self.headers["Host"]
                and self.headers.get("Content-Type") == "application/json"
                and self.headers.get("Content-Length") in ("4", "5")):
            return self.reply({}, 403)
        self.connection.settimeout(5)
        value = self.rfile.read(int(self.headers["Content-Length"]))
        if value == b"true":
            self.server.closed = None
        elif value == b"false":
            self.server.closed = time.monotonic()
        self.reply({})


class _SelfTestVault:
    """Private in-memory vault used only by --self-test, never the OS keyring."""

    def __init__(self):
        self._items = {}

    @staticmethod
    def _name(name):
        if not isinstance(name, str) or not name or name in ('.', '..') or '/' in name or '\\' in name or '\x00' in name:
            raise CredentialError("Invalid saved connection name.")
        return name

    def read(self, name):
        record = self._items.get(self._name(name))
        return None if record is None else copy.deepcopy(record)

    def write(self, name, record):
        if not isinstance(record, dict):
            raise CredentialError("The saved connection must be a record.")
        self._items[self._name(name)] = copy.deepcopy(record)

    def remove(self, name):
        self._items.pop(self._name(name), None)


def configure(server, root, vault=None):
    server.closed = None
    server.launch_token = secrets.token_urlsafe(32)
    server.desktop_token = secrets.token_urlsafe(32)
    server.launch_lock = threading.Lock()
    server.host_lock = threading.Lock()
    server.account_lock = threading.Lock()
    server.vault = Credentials(root) if vault is None else vault


def self_test(server, url):
    import ssl
    ssl.create_default_context()
    conn = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=6)
    try:
        conn.request("GET", "/launch/" + server.launch_token)
        reply = conn.getresponse()
        assert reply.status == 303
        cookie = reply.getheader("Set-Cookie").split(";")[0]
        reply.read()
        for path in ("/", "/app.js", "/motion.js", "/vitals.js", "/style.css", "/icon.svg", "/api/view"):
            headers = {"Cookie": cookie}
            if path == "/api/view":
                headers.update({"Origin": url.rstrip("/"), "Content-Type": "application/json"})
                conn.request("POST", path, '{"span":7}', headers)
            else:
                conn.request("GET", path, headers=headers)
            response = conn.getresponse()
            body = response.read()
            assert response.status == 200 and len(body) > 32
            if path == "/api/view":
                assert json.loads(body)["demo"]
        server.vault.write("test", {"key": "sample"})
        assert server.vault.read("test") == {"key": "sample"}
        server.vault.remove("test")
        assert server.vault.read("test") is None
    finally:
        conn.close()


def main():
    test = "--self-test" in sys.argv
    with monitor.Server(("127.0.0.1", 0), WindowHandler) as server:
        if test:
            with tempfile.TemporaryDirectory() as settings:
                configure(server, settings, vault=_SelfTestVault())
                threading.Thread(target=server.serve_forever, daemon=True).start()
                try:
                    self_test(server, f"http://127.0.0.1:{server.server_port}/")
                finally:
                    server.shutdown()
            return 0
        if sys.platform == "win32":
            root = Path(os.environ["LOCALAPPDATA"])
        elif sys.platform == "darwin":
            root = Path.home() / "Library/Application Support"
        else:
            root = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))
        configure(server, root / "Vast Monitor" / "Connections")
        url = f"http://127.0.0.1:{server.server_port}/"
        threading.Thread(target=server.serve_forever, daemon=True).start()
        launch_dir = None
        try:
            binary = browser()
            if not binary:
                return 2
            profile = root / "Vast Monitor" / "Window"
            profile.mkdir(parents=True,exist_ok=True)
            prefs = profile / "Default/Preferences"
            if not prefs.exists():
                prefs.parent.mkdir(exist_ok=True)
                prefs.write_text(json.dumps({"credentials_enable_service":False,"profile":{"password_manager_enabled":False}}))
            launch_url = url + "launch/" + server.launch_token
            if sys.platform.startswith("linux"):
                # Chromium's argv is visible to other local users. Keep the one-use
                # capability in an owner-only file instead, never in its arguments.
                launch_dir = tempfile.TemporaryDirectory(prefix="vast-monitor-launch-")
                launch_file = Path(launch_dir.name) / "launch.html"
                fd = os.open(launch_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, "w", encoding="utf-8") as page:
                    page.write('<meta name="referrer" content="no-referrer">'
                               f'<meta http-equiv="refresh" content="0;url={launch_url}">')
                launch_url = launch_file.as_uri()
                launch_deadline = time.monotonic() + 120
            command = [str(binary), "--user-data-dir="+str(profile), "--no-first-run",
                "--no-default-browser-check", "--disable-sync", "--disable-background-mode",
                "--app="+launch_url,"--window-size=1376,940"]
            if sys.platform.startswith("linux"):
                command.append("--class=VastMonitor")
            process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            while process.poll() is None:
                if launch_dir is not None:
                    with server.launch_lock:
                        expired = time.monotonic() >= launch_deadline
                        if expired:
                            server.launch_token = None
                        consumed = server.launch_token is None
                    if consumed:
                        launch_dir.cleanup()
                        launch_dir = None
                closed = server.closed
                if closed is not None and time.monotonic()-closed > 3:
                    return 0
                time.sleep(.35)
            return process.returncode
        finally:
            if launch_dir is not None:
                launch_dir.cleanup()
            server.shutdown()


if __name__ == "__main__":
    sys.exit(main())
