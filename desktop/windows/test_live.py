import io
import json
import http.client
import threading
import time
import unittest
from unittest.mock import patch
import urllib.parse

import beszel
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
        calls=[]
        class Hub(monitor.http.server.BaseHTTPRequestHandler):
            def log_message(self,*args):
                pass
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                if self.path.startswith('/api/collections/systems/records?'):
                    self.wfile.write(b'{"items":[{"id":"sys1","name":"sample-host"}]}')
                    return
                if self.path=='/api/realtime':
                    self.wfile.write(b'event: PB_CONNECT\ndata: {"clientId":"fake"}\n\n')
                    for i in [42,48]:
                        data={'info':{'u':500},'private':'secret','stats':{'cpu':i,'mp':50,
                            'g':{'0':{'n':'RTX 3090','u':i+2},'1':{'n':'RTX 3090','u':i+3}}}}
                        self.wfile.write(('event: rt_metrics\ndata: '+json.dumps(data)+'\n\n').encode())
            def do_POST(self):
                body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                calls.append((self.headers.get('Authorization'),body))
                self.send_response(204)
                self.end_headers()

        with monitor.Server(('127.0.0.1',0),Hub) as upstream, monitor.Server(('127.0.0.1',0),monitor.Handler) as local:
            for server in (upstream,local):
                threading.Thread(target=server.serve_forever,daemon=True).start()
            try:
                port=local.server_port
                with patch.dict(monitor.HUB_SESSIONS,{'test':(monitor.HostConnection('beszel', ('127.0.0.1', upstream.server_port), 'sample-host', 'token'), time.monotonic())}):
                    def request(headers):
                        c=http.client.HTTPConnection('127.0.0.1',port,timeout=5)
                        c.request('GET','/api/hub/live',headers=headers)
                        return c.getresponse()
                    self.assertEqual(request({}).status,401)
                    headers={'Cookie':f'vmHub{port}=test'}
                    self.assertEqual(request(dict(headers,Origin='https://example.org')).status,403)
                    with request(headers) as res:
                        self.assertEqual(res.status,200)
                        raw=res.read()
                        self.assertNotIn(b'secret',raw)
                        self.assertNotIn(b'token',raw)
                        messages=list(beszel.events(io.BytesIO(raw)))
                        self.assertEqual([m['stats']['cpu'] for m in messages],[42,48])
                        self.assertEqual(messages[1]['point']['loads'],{'0':50,'1':51})
                    self.assertEqual(calls[0][0],'token')
                    self.assertEqual(calls[0][1]['clientId'],'fake')
                    self.assertEqual(urllib.parse.unquote(calls[0][1]['subscriptions'][0]),'rt_metrics?options={"query":{"system":"sys1"}}')
            finally:
                upstream.shutdown()
                local.shutdown()
