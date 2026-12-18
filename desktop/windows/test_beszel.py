import datetime
import json
import http.client
import threading
import unittest
from unittest.mock import patch

import monitor
import beszel


def responses(path,token=None,credentials=None,**kwargs):
    if path=='users/auth-with-password':
        assert credentials['password']=='fake-password'
        return {'token':'fake-beszel-token'}
    assert token=='fake-beszel-token'
    assert 'filter' in kwargs
    now=datetime.datetime.now(datetime.timezone.utc).isoformat()
    if path=='systems/records':
        return {'items':[dict(id='mach1',name='sample-host',status='up',updated=now,info={'u':3600})]}
    if path == 'container_stats/records':
        return {'items': []}
    assert path=='system_stats/records'
    return {'items':[dict(created=now,stats=dict(cpu=54,mp=85,dp=45,d=400,du=180,
        mem=[64*2**30,55*2**30,0,0],b=[1000000,7500000],t={'GPU':72},f={'CPU':1200},
        g={'0':dict(n='3090',u=60,mu=1024,mt=24576,p=220),'1':dict(n='3090',u=80,p=260)}))]}


class TestBeszel(unittest.TestCase):
    @patch.object(beszel,'api',responses)
    def test_full_flow(self):
        with monitor.Server(('127.0.0.1',0),monitor.Handler) as server:
            threading.Thread(target=server.serve_forever,daemon=True).start()
            port=server.server_port
            def post(action,cookie='',payload={}):
                conn=http.client.HTTPConnection('127.0.0.1',port,timeout=5)
                conn.request('POST','/api/hub/'+action,json.dumps(payload),{'Origin':f'http://127.0.0.1:{port}',
                         'Content-Type':'application/json','Cookie':cookie})
                response=conn.getresponse()
                data=response.read()
                self.assertEqual(response.status,200,data)
                self.assertNotIn(b'fake-',data)
                return json.loads(data),response.getheader('Set-Cookie','').split(';')[0]
            try:
                hub,cookie=post('connect',payload={'ip':'10.2.3.4','port':8080,'name':'sample-host','email':'test@example.org','password':'fake-password'})
                self.assertTrue(cookie.startswith('vmHub'))
                self.assertEqual(hub['stats']['nr'],7.5)
                self.assertEqual(hub['stats']['mu'],55)
                self.assertEqual(hub['history'][0]['gpu'],70)
                self.assertEqual(hub['gpus'][1]['p'],260)
                self.assertEqual(hub['temps']['GPU'],72)
                self.assertEqual(hub['ip'],'10.2.3.4')
                self.assertEqual(post('view',cookie,{'port':81})[0]['port'],8080)
                with beszel.at(('10.2.3.4',8080)):
                    self.assertEqual(beszel.connection().host,'10.2.3.4')
                self.assertEqual(beszel.connection().host,beszel.HOST)
                self.assertFalse(post('view')[0]['connected'])
                self.assertFalse(post('disconnect',cookie)[0]['connected'])
                self.assertTrue(post('view',cookie)[0]['expired'])
            finally:
                server.shutdown()

    def test_missing_host(self):
        with beszel.at(('127.0.0.1', 30333), 'sample-host'), patch.object(beszel,'api',return_value={'items':[]}):
            with self.assertRaises(beszel.HubError):
                beszel.get_stats('token')

    def test_missing_history(self):
        with beszel.at(('127.0.0.1', 30333), 'sample-host'), patch.object(beszel,'api',side_effect=[responses('systems/records','fake-beszel-token',filter='test'),
                                                      {'items':[]}]):
            hub=beszel.get_stats('token')
            self.assertTrue(hub['warning'])
            self.assertIsNone(hub['stats']['cpu'])

    def test_endpoint_validation(self):
        self.assertEqual(beszel.endpoint({}),('127.0.0.1',30333))
        for ip in ['169.254.169.254','0.0.0.0','1.1.1.1','127.1','10.0.0.1:80','a@192.168.1.12','192.168.1.256']:
            with self.assertRaises(beszel.HubError):
                beszel.endpoint({'ip':ip})
        for port in [0,-1,65536,True,80.1,'']:
            with self.assertRaises(beszel.HubError):
                beszel.endpoint({'port':port})
