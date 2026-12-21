import json
import http.client
import threading
import time
import unittest
from unittest.mock import patch
import urllib.parse

import host_data
import monitor


class LiveTests(unittest.TestCase):
    def test_payouts(self):
        now=int(time.time())
        invoice=dict(start=now-120,end=now-30,type='payout',amount=17.2,
                     source='private',description='private',metadata={'service':'wise_manual','invoice_id':37})
        unpaid=dict(invoice,metadata={'invoice_id':45},amount=12.1,end=None)
        other=[dict(invoice,type=t) for t in ['credit','transfer','refund','reserved']]
        with patch.object(monitor,'read_api',side_effect=[
                {'results':other+[invoice],'next_token':'page2'},
                {'results':[unpaid,invoice],'next_token':None}]) as api:
            results=monitor.get_payouts('dummy',7)['records']
            self.assertEqual(api.call_args.kwargs['after_token'],'page2')
            self.assertEqual(api.call_args.args[1],'invoices')
            self.assertEqual(len(results),2)
            self.assertEqual(results[0]['amount'],17.2)
            self.assertEqual(results[0]['method'],'Wise')
            self.assertIsNone(results[1]['paid'])
            self.assertNotIn('private',json.dumps(results))

    @patch('monitor.urllib.request.build_opener')
    def test_api_path(self,opener):
        opener.return_value.open.return_value.__enter__.return_value.read.return_value=b'{"results":[]}'
        self.assertEqual(monitor.get_payouts('dummy',30)['records'],[])
        url=urllib.parse.urlsplit(opener.return_value.open.call_args.args[0].full_url)
        self.assertEqual(url.path,'/api/v1/invoices/')
        self.assertIn('when',json.loads(urllib.parse.parse_qs(url.query)['select_filters'][0]))

    def test_stream(self):
        samples = [{"stats": {"cpu": 42}}, {"stats": {"cpu": 48}}]
        with monitor.Server(('127.0.0.1', 0), monitor.Handler) as local:
            threading.Thread(target=local.serve_forever, daemon=True).start()
            try:
                port = local.server_port
                host = monitor.HostConnection('agent', ('127.0.0.1', 9455), '', 'token', 'fingerprint')
                with patch.object(monitor.direct_agent, 'live_samples', return_value=iter(samples)) as stream, \
                     patch.dict(monitor.HUB_SESSIONS, {'test': (host, time.monotonic())}):
                    def request(headers):
                        c = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
                        c.request('GET', '/api/hub/live', headers=headers)
                        return c.getresponse()
                    self.assertEqual(request({}).status, 401)
                    headers = {'Cookie': f'vmHub{port}=test'}
                    self.assertEqual(request(dict(headers, Origin='https://example.org')).status, 403)
                    with request(headers) as res:
                        self.assertEqual(res.status, 200)
                        messages = [json.loads(line[6:]) for line in res.read().decode().splitlines() if line.startswith('data: ')]
                    self.assertEqual(messages, samples)
                    stream.assert_called_once_with(host.target, host.fingerprint, host.token)
            finally:
                local.shutdown()

    def test_control_dispatch(self):
        conn = monitor.HostConnection("agent", ("192.168.1.10", 9455), "", "t" * 64, "f" * 64)
        with patch.object(monitor.direct_agent, "power", return_value={"version": 1, "gpus": []}) as read:
            self.assertEqual(conn.control("power", {}), {"version": 1, "gpus": []})
            read.assert_called_once_with(conn.target, conn.fingerprint, conn.token)
        with patch.object(monitor.direct_agent, "set_power", return_value={"version": 1, "gpus": []}) as write:
            conn.control("power", {"index": 0, "watts": 250})
            write.assert_called_once_with(conn.target, conn.fingerprint, conn.token, {"index": 0, "watts": 250})
            conn.control("power", {"index": 1, "default": True})
            write.assert_called_with(conn.target, conn.fingerprint, conn.token, {"index": 1, "default": True})
        with patch.object(monitor.direct_agent, "fans", return_value={"version": 1, "fans": []}):
            self.assertEqual(conn.control("fans", {}), {"version": 1, "fans": []})
        with patch.object(monitor.direct_agent, "set_fan", return_value={"version": 1, "fans": []}) as write:
            conn.control("fans", {"id": "gpu0/fan0", "mode": "manual", "percent": 60})
            write.assert_called_once_with(conn.target, conn.fingerprint, conn.token,
                                          {"id": "gpu0/fan0", "mode": "manual", "percent": 60})
            conn.control("fans", {"id": "gpu0/fan0", "mode": "auto"})
            write.assert_called_with(conn.target, conn.fingerprint, conn.token, {"id": "gpu0/fan0", "mode": "auto"})
            conn.control("fans", {"gpu": 0, "mode": "manual", "percent": 55})
            write.assert_called_with(conn.target, conn.fingerprint, conn.token, {"gpu": 0, "mode": "manual", "percent": 55})
        with self.assertRaises(host_data.HubError):
            conn.control("bogus", {})

    def test_control_routes(self):
        class Session:
            source = "agent"
            target = ("192.0.2.20", 9455)

            def __init__(self):
                self.calls = []

            def control(self, action, body):
                self.calls.append((action, body))
                if body.get("id") == "boom":
                    raise host_data.HubError("This fan is read-only on this host.")
                return {"version": 1, "fans": [], "gpus": [], "action": action}

        session = Session()
        with monitor.Server(("127.0.0.1", 0), monitor.Handler) as local:
            threading.Thread(target=local.serve_forever, daemon=True).start()
            try:
                port = local.server_port

                def post(path, body, cookie=True):
                    c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                    headers = {"Origin": f"http://127.0.0.1:{port}", "Content-Type": "application/json"}
                    if cookie:
                        headers["Cookie"] = f"vmHub{port}=test"
                    c.request("POST", path, body=json.dumps(body), headers=headers)
                    return c.getresponse()

                with patch.dict(monitor.HUB_SESSIONS, {"test": (session, time.monotonic())}):
                    with post("/api/hub/power", {"index": 0, "watts": 250,
                                                 "expected_host": {"source": "agent", "ip": "192.0.2.10", "port": 9455}}) as res:
                        self.assertEqual(res.status, 409)
                        self.assertEqual(session.calls, [])
                    with post("/api/hub/power", {"index": 0, "watts": 250,
                                                 "expected_host": {"source": "agent", "ip": "192.0.2.20", "port": 9455}}) as res:
                        self.assertEqual(res.status, 200)
                        self.assertEqual(json.loads(res.read())["action"], "power")
                    with post("/api/hub/fans", {"id": "gpu0/fan0", "mode": "manual", "percent": 60}) as res:
                        self.assertEqual(res.status, 200)
                    with post("/api/hub/fans", {"id": "boom"}) as res:
                        self.assertEqual(res.status, 502)
                        self.assertIn("read-only", json.loads(res.read())["error"])
                    self.assertEqual(post("/api/hub/power", {}, cookie=False).status, 401)
                    self.assertEqual(session.calls, [("power", {"index": 0, "watts": 250}),
                                                     ("fans", {"id": "gpu0/fan0", "mode": "manual", "percent": 60}),
                                                     ("fans", {"id": "boom"})])
            finally:
                local.shutdown()
