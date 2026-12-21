import contextlib
import http.client
import json
import tempfile
import threading
import unittest
from unittest.mock import patch

import credentials
import direct_agent
import monitor
from test_monitor import fake
import window


# A temporary directory does not isolate Secret Service: its records outlive
# the directory. Keep test vaults in memory, keyed by profile across restarts.
_test_vault_items = {}


def _fake_secret_tool(store, operation, name, data=None):
    key = (str(store.root.resolve()), name)
    if operation == "store":
        _test_vault_items[key] = data
        return b""
    if operation == "lookup":
        value = _test_vault_items.get(key)
        return None if value is None else value + b"\n"
    if operation == "clear":
        _test_vault_items.pop(key, None)
        return b""
    raise AssertionError("Unexpected Secret Service operation: " + operation)


@contextlib.contextmanager
def desktop(root):
    with patch.object(credentials.Credentials, "_secret_tool", _fake_secret_tool):
        with monitor.Server(("127.0.0.1", 0), window.WindowHandler) as server:
            window.configure(server, root)
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                yield server
            finally:
                server.shutdown()
                worker.join()


class Browser:
    def __init__(self, server):
        self.server = server
        self.cookies = {}

    def request(self, path, payload=None):
        port = self.server.server_port
        with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=5)) as client:
            headers = {"Cookie": "; ".join(f"{key}={value}" for key, value in self.cookies.items())}
            if payload is None:
                client.request("GET", path, headers=headers)
            else:
                headers.update({"Content-Type": "application/json", "Origin": f"http://127.0.0.1:{port}"})
                client.request("POST", path, json.dumps(payload), headers)
            with client.getresponse() as response:
                cookie = response.getheader("Set-Cookie")
                if cookie:
                    key, value = cookie.split(";")[0].split("=", 1)
                    self.cookies[key] = value
                raw = response.read()
                return response.status, json.loads(raw) if raw else {}

    def launch(self):
        return self.request("/launch/" + self.server.launch_token)[0]


class ConnectionTests(unittest.TestCase):
    def test_linux_fixture_vault_is_isolated_and_survives_restart(self):
        with tempfile.TemporaryDirectory() as root, tempfile.TemporaryDirectory() as other:
            with patch.object(credentials.sys, "platform", "linux"), \
                 patch("credentials.subprocess.run", side_effect=AssertionError("real keyring accessed")):
                with desktop(root) as first:
                    first.vault.write("test", {"key": "fixture"})
                with desktop(other) as separate:
                    self.assertIsNone(separate.vault.read("test"))
                with desktop(root) as restarted:
                    self.assertEqual(restarted.vault.read("test"), {"key": "fixture"})
                    restarted.vault.remove("test")
                    self.assertIsNone(restarted.vault.read("test"))

    @patch("credentials.transform", side_effect=lambda data, **_: data[::-1])
    @patch("monitor.read_api", fake)
    @patch("direct_agent.token_for_host", return_value="a" * 64)
    @patch("direct_agent.history")
    def test_restore_switch_and_forget(self, history, authenticate, encrypt):
        history.side_effect = lambda target, *_: {"name": "Host " + str(target[1]), "history": []}
        with tempfile.TemporaryDirectory() as root:
            with desktop(root) as first:
                browser = Browser(first)
                self.assertEqual(browser.request("/api/view", {"span": 7})[0], 403)
                self.assertEqual(browser.launch(), 303)
                self.assertEqual(browser.request("/api/connect", {"span": 7, "key": "secret-vast-key"})[0], 200)
                for port in (9455, 9456):
                    status, result = browser.request("/api/hub/connect", dict(
                        source="agent", ip="127.0.0.1", port=port, password="***", fingerprint="b" * 64
                    ))
                    self.assertEqual(status, 200)
                    self.assertNotIn("fingerprint", json.dumps(result))
                self.assertEqual(len(result["hosts"]), 2)

            with desktop(root) as next_launch:
                browser = Browser(next_launch)
                self.assertEqual(browser.launch(), 303)
                self.assertFalse(browser.request("/api/view", {"span": 7})[1]["demo"])
                restored = browser.request("/api/hub/view", {})[1]
                self.assertEqual(restored["name"], "Host 9456")
                first_id = restored["hosts"][0]["id"]
                selected = browser.request("/api/hub/select", {"id": first_id})[1]
                self.assertEqual(selected["name"], "Host 9455")
                remaining = browser.request("/api/hub/disconnect", {})[1]
                self.assertEqual(remaining["name"], "Host 9456")
                self.assertEqual(len(remaining["hosts"]), 1)
                self.assertFalse(browser.request("/api/hub/disconnect", {})[1]["saved"])
                self.assertTrue(browser.request("/api/disconnect", {"span": 7})[1]["demo"])

    def test_host_id_is_a_display_of_the_certificate(self):
        self.assertEqual(direct_agent.identification_code("0123456789abcdef5678" + "9" * 44),
                         "0123-4567-89AB-CDEF-5678")

    def test_gpu_temperature_keeps_duplicate_cards_distinct(self):
        import host_data
        point = host_data.chart_point({"t": {"RTX": 72}, "g": {
            "0": {"n": "RTX", "p": 180, "temp": 61},
            "1": {"n": "RTX", "p": 240},
        }}, 1)
        self.assertEqual([(card["p"], card["temp"]) for card in point["gpus"]], [(180, 61), (240, None)])

class LegacyHostRemovalTests(unittest.TestCase):
    def test_reject_old_source_without_connecting(self):
        with patch.object(direct_agent, "token_for_host") as auth:
            with self.assertRaises(monitor.host_data.HubError):
                monitor.HostConnection.connect({"source": "beszel", "ip": "127.0.0.1", "port": 30333})
            with self.assertRaises(monitor.host_data.HubError):
                monitor.HostConnection.restore({"source": "beszel"})
            auth.assert_not_called()

    @patch("direct_agent.history", return_value={"name": "Agent", "history": []})
    def test_legacy_credentials_removed_agent_preserved(self, history):
        with tempfile.TemporaryDirectory() as root:
            with desktop(root) as server:
                agent = {"source": "agent", "ip": "127.0.0.1", "port": 9455,
                         "name": "Agent", "token": "a" * 64, "fingerprint": "b" * 64}
                server.vault.write("vitals", {"hosts": {"old": {"source": "beszel", "password": "secret"}, "agent": agent}, "selected": "old"})
                browser = Browser(server)
                self.assertEqual(browser.launch(), 303)
                status, result = browser.request("/api/hub/view", {})
                self.assertEqual(status, 200)
                self.assertTrue(result["connected"])
                self.assertEqual(result["selected"], "agent")
                self.assertEqual(server.vault.read("vitals"), {"hosts": {"agent": agent}, "selected": "agent"})

    def test_legacy_only_vault_removed(self):
        with tempfile.TemporaryDirectory() as root:
            with desktop(root) as server:
                server.vault.write("vitals", {"hosts": {"old": {"source": "beszel", "token": "secret"}}, "selected": "old"})
                browser = Browser(server)
                self.assertEqual(browser.launch(), 303)
                status, result = browser.request("/api/hub/view", {})
                self.assertEqual(status, 200)
                self.assertFalse(result["saved"])
                self.assertIsNone(server.vault.read("vitals"))

    def test_agent_endpoint_validation(self):
        endpoint = monitor.host_data.endpoint
        self.assertEqual(endpoint({}), ("127.0.0.1", 9455))
        for body in ({"ip": "8.8.8.8"}, {"ip": "invalid"}, {"port": 0}, {"port": True}):
            with self.subTest(body=body), self.assertRaises(monitor.host_data.HubError):
                endpoint(body)
