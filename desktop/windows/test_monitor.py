import http.client
import json
import threading
import time
import unittest
import urllib.error
import urllib.parse
from unittest.mock import patch

import monitor as vm


class RequestTests(unittest.TestCase):
    @patch("monitor.urllib.request.build_opener")
    def test_canonical_urls_for_every_host_request(self, build):
        opener = build.return_value
        opener.open.return_value.__enter__.return_value.read.side_effect = [
            b'{"id":17,"balance":27}', b'{"machines":[]}',
            b'{"per_day":[],"per_machine":[]}', b'{"results":[]}'
        ]
        data = vm.snapshot("dummy-key", 7)
        self.assertFalse(data["errors"])
        requests = [call.args[0] for call in opener.open.call_args_list]
        urls = [urllib.parse.urlsplit(req.full_url) for req in requests]
        self.assertEqual([url.path for url in urls], [
            "/api/v0/users/current/", "/api/v0/machines/",
            "/api/v0/users/17/machine-earnings/", "/api/v1/invoices/"
        ])
        for req, url in zip(requests, urls):
            self.assertEqual((url.scheme, url.netloc), ("https", "console.vast.ai"))
            self.assertEqual(req.get_header("Authorization"), "Bearer dummy-key")
            self.assertNotIn("dummy-key", req.full_url)
        self.assertEqual(urllib.parse.parse_qs(urls[1].query), {"owner":["me"],"user_id":["17"]})
        self.assertEqual(urllib.parse.parse_qs(urls[2].query), {
            "owner":["me"], "sday":[str(data["start"])], "eday":[str(data["end"])]
        })

    @patch("monitor.urllib.request.build_opener")
    def test_unexpected_redirect_is_blocked(self, build):
        opener = build.return_value
        opener.open.side_effect = urllib.error.HTTPError(
            vm.BASE+"users/current/", 301, "Moved", {"Location":"https://example.org/"}, None)
        with self.assertRaisesRegex(vm.Issue, "Unexpected Vast.ai redirect"):
            vm.read_api("dummy-key", "users/current/")
        build.assert_called_once_with(vm.NoRedirect)
        opener.open.assert_called_once()
        self.assertEqual(opener.open.call_args.args[0].full_url, vm.BASE+"users/current/")


def fake(key, path, **kwargs):
    if key == "rejected":
        raise vm.Issue("Key rejected")
    if path == "users/current":
        return {"id": 17, "balance": 27, "ssh_key": "private", "email": "private"}
    if path == "machines":
        if key == "empty-fleet":
            return {"machines": []}
        return {"machines":[dict(id=12, hostname="alpha", public_ipaddr="203.0.113.5", gpu_temp=86,
                    gpu_occupancy="D D", num_gpus=2, reliability2=.992)]}
    if path == "invoices":
        return {"results": [], "next_token": None}
    assert path == "users/17/machine-earnings"
    if key == "limited-key":
        raise vm.Issue("Permission denied")
    return {"taxinfo":"private","per_day":[dict(day=kwargs['eday'],gpu_earn=2,sto_earn=1,
            bwu_earn=.5,bwd_earn=.5)],"per_machine":[dict(machine_id=12,gpu_earn=2,sto_earn=1,bwu_earn=1)]}


@patch.object(vm, "read_api", fake)
class Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server=vm.Server(("127.0.0.1",0),vm.Handler)
        threading.Thread(target=cls.server.serve_forever,daemon=True).start()
    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def post(self, path, key="", cookie="", origin=None):
        port=self.server.server_port
        c=http.client.HTTPConnection("127.0.0.1",port,timeout=4)
        c.request("POST","/api/"+path,json.dumps(dict(key=key,span=7)),{
            "Content-Type":"application/json", "Cookie":cookie,
            "Origin": origin or f"http://127.0.0.1:{port}"})
        res=c.getresponse()
        self.assertEqual(res.getheader("X-Vast-Monitor-Version"), vm.VERSION)
        raw=res.read()
        self.assertNotIn(b"private",raw)
        self.assertNotIn(b"sample-key",raw)
        return res.status,json.loads(raw),res.getheader("Set-Cookie","").split(";")[0]

    def test_connect_and_disconnect(self):
        status,data,cookie=self.post("connect","sample-key")
        self.assertEqual(status,200)
        self.assertTrue(cookie)
        self.assertEqual(data["fleet"][0]["temp"],86)
        self.assertEqual(data["fleet"][0]["used"],2)
        self.assertEqual(data["report"]["machines"]["12"],[2,1,1])
        self.assertEqual(data["report"]["days"][str(data["end"])],[2,1,1])
        self.assertFalse(self.post("view",cookie=cookie)[1]["demo"])
        self.assertTrue(self.post("view")[1]["demo"])
        self.assertTrue(self.post("disconnect",cookie=cookie)[1]["demo"])
        self.assertEqual(self.post("view",cookie=cookie)[0],401)

    def test_rejected(self):
        self.assertEqual(self.post("connect","rejected")[0],502)
        self.assertEqual(self.post("connect","sample-key",origin="https://example.org")[0],403)

    def test_unknown(self):
        m=vm.machine(dict(num_gpus=2,gpu_occupancy="??"))
        self.assertIsNone(m["used"])
        self.assertIsNone(m["online"])
        self.assertIsNone(m["temp"])

    def test_limited(self):
        data=vm.snapshot("limited-key",14)
        self.assertTrue(data["errors"])
        self.assertIsNone(data["report"])
        self.assertEqual(vm.snapshot("empty-fleet",7)["fleet"],[])

    def test_ranges(self):
        for span in (7,14,30,90):
            report=vm.snapshot("",span)["report"]
            self.assertEqual(len(report["days"]),span)
            self.assertAlmostEqual(sum(map(sum,report["days"].values())),sum(map(sum,report["machines"].values())))

    def test_expiry(self):
        vm.SESSIONS["old"]=("sample-key",time.monotonic()-1810)
        vm.expire()
        self.assertNotIn("old",vm.SESSIONS)
