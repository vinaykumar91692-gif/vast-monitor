import contextlib
import http.client
import json
import tempfile
import threading
import unittest
from unittest.mock import patch

import direct_agent
import monitor
from test_monitor import fake
import window


@contextlib.contextmanager
def desktop(root):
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
                        source="agent", ip="127.0.0.1", port=port, password="test-only", fingerprint="b" * 64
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
        import beszel
        point = beszel.chart_point({"t": {"RTX": 72}, "g": {
            "0": {"n": "RTX", "p": 180, "temp": 61},
            "1": {"n": "RTX", "p": 240},
        }}, 1)
        self.assertEqual([(card["p"], card["temp"]) for card in point["gpus"]], [(180, 61), (240, None)])
