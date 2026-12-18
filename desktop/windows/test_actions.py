import http.client
import json
import time
import unittest
import threading
from unittest.mock import patch, MagicMock

import host_actions as actions
import monitor
from test_monitor import fake


class HostTests(unittest.TestCase):
    machine=dict(id='12',name='alpha',n=2,rate=.13,bid=.1)

    def test_all_actions(self):
        start=int(time.time())+86400
        for form,method,endpoint in [
            (dict(action='price',price_gpu='0.145'),'PUT','machines/create_asks/'),
            (dict(action='listing',price_gpu='.2',price_inetu='0',price_inetd='0',price_min_bid='.12',
                  min_chunk=2,price_disk='.1',end_date=start),'PUT','machines/create_asks/'),
            (dict(action='bid',price_min_bid='.12'),'PUT','machines/12/minbid/'),
            (dict(action='unlist'),'DELETE','machines/12/asks/'),
            (dict(action='schedule',sdate=start,duration=.5,category='gpu'),'PUT','machines/12/dnotify/'),
            (dict(action='cancel'),'PUT','machines/12/cancel_maint/')]:
            with self.subTest(form=form):
                change=actions.make_change(self.machine,form)
                opener=MagicMock()
                opener.open.return_value.__enter__.return_value.read.return_value=b'{"success":true}'
                actions.send_change('test',change,monitor.BASE,opener)
                req=opener.open.call_args.args[0]
                self.assertEqual(req.get_method(),method)
                self.assertEqual(req.full_url,monitor.BASE+endpoint)
                self.assertEqual(json.loads(req.data) if req.data else None,change['payload'])
                if form['action']=='price':
                    self.assertEqual(change['payload'],dict(machine=12,price_gpu=.145))

    def test_invalid(self):
        for draft in [dict(action='schedule',sdate=1,duration=1,category='gpu'),
                      dict(action='price',price_gpu=-1),dict(action='price',price_gpu='NaN'),
                      dict(action='delete'),dict(action='bid',price_min_bid='-1')]:
            with self.assertRaises(actions.ActionError):
                actions.make_change(self.machine,draft)

    @patch.object(monitor,'read_api',fake)
    @patch.object(actions,'send_change',return_value={'success':True})
    def test_one_shot(self,send):
        with monitor.Server(('127.0.0.1',0),monitor.Handler) as server:
            threading.Thread(target=server.serve_forever,daemon=True).start()
            port=server.server_port
            def post(path,cookie='',**values):
                c=http.client.HTTPConnection('127.0.0.1',port,timeout=5)
                c.request('POST','/api/'+path,json.dumps(dict(span=30,**values)),{
                 'Content-Type':'application/json','Origin':f'http://127.0.0.1:{port}','Cookie':cookie})
                r=c.getresponse()
                return r.status,json.loads(r.read()),r.getheader('Set-Cookie','').split(';')[0]
            try:
                cookie=post('connect',key='testdummy')[2]
                self.assertEqual(post('review',action='unlist',id='12',account='17')[0],401)
                self.assertNotEqual(post('review',cookie,action='unlist',id='999',account='17')[0],200)
                review=post('review',cookie,action='unlist',id='12',account='17')[1]
                self.assertEqual(review['id'],'12')
                token=review['token']
                self.assertNotEqual(post('confirm',cookie,token=token)[0],200)
                self.assertNotEqual(post('confirm',cookie,confirmed=True,token='no')[0],200)
                send.assert_not_called()
                self.assertEqual(post('confirm',cookie,confirmed=True,token=token,id='999')[0],200)
                self.assertEqual(send.call_args.args[1]['path'],'machines/12/asks/')
                self.assertNotEqual(post('confirm',cookie,confirmed=True,token=token)[0],200)
                send.assert_called_once()
                post('disconnect',cookie)
            finally:
                server.shutdown()

    @patch.object(monitor.urllib.request,'build_opener')
    def test_rate(self,opener):
        with patch.dict(monitor.RATE,{},clear=True):
            opener.return_value.open.return_value.__enter__.return_value.read.return_value=b'{"date":"2026-12-17","base":"USD","quote":"INR","rate":92.09}'
            self.assertEqual(monitor.exchange_rate()['rate'],92.09)
            self.assertEqual(monitor.exchange_rate()['date'],'2026-12-17')
            opener.return_value.open.assert_called_once_with('https://api.frankfurter.dev/v2/rate/usd/inr',timeout=5)
