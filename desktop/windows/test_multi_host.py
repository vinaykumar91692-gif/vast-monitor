import http.client
import json
import threading
import time
import unittest
from unittest.mock import patch

import host_data
import monitor as vm


class FakeVault:
    def __init__(self, profiles):
        self.profiles = profiles

    def read(self, name):
        return self.profiles if name == "vitals" else None

    def write(self, name, data):
        if name == "vitals":
            self.profiles = data

    def remove(self, name):
        if name == "vitals":
            self.profiles = None


class MultiHostFleetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.vault = FakeVault({
            "selected": "agent|10.0.0.1:9455|",
            "hosts": {
                "agent|10.0.0.1:9455|": {
                    "source": "agent", "ip": "10.0.0.1", "port": 9455, "name": "alpha",
                    "fingerprint": "a" * 64, "token": "b" * 64,
                },
                "agent|10.0.0.2:9455|": {
                    "source": "agent", "ip": "10.0.0.2", "port": 9455, "name": "beta",
                    "fingerprint": "c" * 64, "token": "d" * 64,
                },
                "agent|10.0.0.3:9455|": {
                    "source": "agent", "ip": "10.0.0.3", "port": 9455, "name": "gamma",
                    "fingerprint": "e" * 64, "token": "f" * 64,
                },
            },
        })
        cls.server = vm.Server(("127.0.0.1", 0), vm.Handler)
        cls.server.vault = cls.vault
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        with vm.LOCK:
            vm.FLEET_CACHE.clear()
            vm.FLEET_LAST.clear()

    def get_fleet(self, headers=None):
        port = self.server.server_port
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("GET", "/api/hub/fleet", headers=headers or {
            "Host": f"127.0.0.1:{port}",
            "Origin": f"http://127.0.0.1:{port}",
            "Sec-Fetch-Site": "same-origin",
        })
        res = conn.getresponse()
        body = json.loads(res.read())
        conn.close()
        return res.status, body

    def test_rejects_cross_origin_requests(self):
        port = self.server.server_port
        status, _ = self.get_fleet({"Host": f"127.0.0.1:{port}", "Origin": "https://evil.example"})
        self.assertEqual(status, 403)
        status2, _ = self.get_fleet({"Host": f"127.0.0.1:{port}", "Sec-Fetch-Site": "cross-site"})
        self.assertEqual(status2, 403)

    def test_polls_non_selected_hosts_caches_and_preserves_last_reading_on_failure(self):
        calls = []
        fail_beta = False

        def fake_latest(target, fp, token):
            calls.append(target[0])
            if target[0] == "10.0.0.2":
                if fail_beta:
                    raise host_data.HubError("The agent did not respond.")
                return {"name": "beta-live", "updated": 1234, "stats": {"cpu": 42.0}, "gpus": []}
            raise host_data.HubError("Timed out.")

        with patch("direct_agent.latest", side_effect=fake_latest):
            status, body = self.get_fleet()
            self.assertEqual(status, 200)
            self.assertNotIn("10.0.0.1", calls)
            self.assertEqual(sorted(calls), ["10.0.0.2", "10.0.0.3"])
            by_ip = {row["ip"]: row for row in body["hosts"]}
            self.assertEqual(by_ip["10.0.0.2"]["name"], "beta-live")
            self.assertEqual(by_ip["10.0.0.2"]["reading"]["stats"]["cpu"], 42.0)
            self.assertEqual(by_ip["10.0.0.2"]["error"], "")
            self.assertIsNone(by_ip["10.0.0.3"]["reading"])
            self.assertIn("Timed out", by_ip["10.0.0.3"]["error"])

            # Cached within 10 s: no extra calls.
            calls.clear()
            status2, _ = self.get_fleet()
            self.assertEqual(status2, 200)
            self.assertEqual(calls, [])

            # When cache expires and beta fails, previous reading is preserved with error text.
            with vm.LOCK:
                vm.FLEET_CACHE.clear()
            fail_beta = True
            status3, body3 = self.get_fleet()
            self.assertEqual(status3, 200)
            beta = next(r for r in body3["hosts"] if r["ip"] == "10.0.0.2")
            self.assertEqual(beta["reading"]["stats"]["cpu"], 42.0)
            self.assertIn("did not respond", beta["error"])


if __name__ == "__main__":
    unittest.main()
