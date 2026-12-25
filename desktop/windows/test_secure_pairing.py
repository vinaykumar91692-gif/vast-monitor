import contextlib
import hashlib
import http.server
import json
import os
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

import direct_agent
import host_data
from test_connections import Browser, desktop

PASSWORD = 'caf\u00e9 password'
SALT = '12' * 32
TOKEN = hashlib.pbkdf2_hmac('sha256', PASSWORD.encode(), bytes.fromhex(SALT), 600000).hex()


@contextlib.contextmanager
def agent():
    with tempfile.TemporaryDirectory() as root:
        cert, key = os.path.join(root, 'cert.pem'), os.path.join(root, 'key.pem')
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key,
                        '-out', cert, '-days', '1', '-subj', '/CN=fixture'], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_GET(self): self.handle_request()
            def do_POST(self): self.handle_request()
            def handle_request(self):
                body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
                self.server.requests.append((self.command, self.path, self.headers.get('Authorization'), body))
                if self.path == '/v1/auth' and self.command == 'POST':
                    ok = json.loads(body).get('password') == PASSWORD
                    status, data = (200, self.server.auth_response) if ok else (401, {})
                elif self.headers.get('Authorization') != 'Bearer ' + TOKEN:
                    status, data = 401, {}
                elif self.path == '/v1/latest':
                    status, data = 200, {'version': 1, 'name': 'Fixture', 'sample': {'created': time.time(), 'stats': {}}}
                elif self.path == '/v1/history':
                    status, data = 200, {'version': 1, 'samples': []}
                else:
                    status, data = 200, {'version': 1, 'gpus': [], 'fans': []}
                raw = json.dumps(data).encode()
                self.send_response(status); self.send_header('Content-Length', str(len(raw))); self.end_headers(); self.wfile.write(raw)
        with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
            server.requests = []
            server.auth_response = {'version': 1, 'salt': SALT}
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.load_cert_chain(cert, key)
            server.socket = context.wrap_socket(server.socket, server_side=True)
            worker = threading.Thread(target=server.serve_forever, daemon=True); worker.start()
            try: yield server
            finally: server.shutdown(); worker.join()


class SecurePairingTests(unittest.TestCase):
    def test_discovery_is_handshake_only_and_confirmed_password_is_normalized(self):
        with agent() as server:
            target = server.server_address
            fingerprint = direct_agent.discover(target)
            self.assertEqual(server.requests, [])
            token = direct_agent.token_for_host(target, 'cafe\u0301 password', fingerprint)
            self.assertEqual(token, TOKEN)
            self.assertEqual(server.requests, [('POST', '/v1/auth', None, json.dumps({'password': PASSWORD}).encode())])
            direct_agent.history(target, fingerprint, token)
            direct_agent.power(target, fingerprint, token)
            direct_agent.set_power(target, fingerprint, token, {'index': 0, 'watts': 200})
            direct_agent.fans(target, fingerprint, token)
            direct_agent.set_fan(target, fingerprint, token, {'gpu': 0, 'mode': 'auto'})
            self.assertTrue(all(r[2] == 'Bearer ' + TOKEN for r in server.requests[1:]))

    def test_wrong_password_and_mismatched_certificate_send_no_credentials(self):
        with agent() as server:
            fingerprint = direct_agent.discover(server.server_address)
            with self.assertRaises(host_data.HubError):
                direct_agent.token_for_host(server.server_address, PASSWORD, 'f' * 64)
            self.assertEqual(server.requests, [])
            with self.assertRaises(host_data.AccessDenied):
                direct_agent.token_for_host(server.server_address, 'wrong', fingerprint)
            self.assertEqual(len(server.requests), 1)
            with self.assertRaises(host_data.HubError):
                direct_agent.latest(server.server_address, 'f' * 64, TOKEN)
            self.assertEqual(len(server.requests), 1)

    def test_bad_auth_responses_and_missing_token_fail_closed(self):
        with agent() as server:
            target = server.server_address
            fingerprint = direct_agent.discover(target)
            for response in ({'version': 1, 'salt': 'AB' * 32}, {'version': 1, 'salt': 'a' * 63},
                             {'version': 2, 'salt': SALT}, {'version': True, 'salt': SALT}):
                server.auth_response = response
                with self.subTest(response=response), self.assertRaises(host_data.HubError):
                    direct_agent.token_for_host(target, PASSWORD, fingerprint)
            count = len(server.requests)
            with self.assertRaises(host_data.HubError):
                direct_agent.latest(target, fingerprint, None)
            self.assertEqual(len(server.requests), count)

    def test_pair_and_restart_restore_saved_token_without_password(self):
        with agent() as server, tempfile.TemporaryDirectory() as root:
            with desktop(root) as app:
                browser = Browser(app); self.assertEqual(browser.launch(), 303)
                address = {'ip': '127.0.0.1', 'port': server.server_port}
                status, identified = browser.request('/api/hub/discover', address)
                self.assertEqual(status, 200); self.assertEqual(server.requests, [])
                status, result = browser.request('/api/hub/connect', dict(address, fingerprint=identified['fingerprint'], password=PASSWORD))
                self.assertEqual(status, 200); self.assertTrue(result['connected'])
                saved = app.vault.read('vitals'); record = next(iter(saved['hosts'].values()))
                self.assertEqual(record['token'], TOKEN); self.assertNotIn('password', record)
            server.requests.clear()
            with desktop(root) as app:
                browser = Browser(app); self.assertEqual(browser.launch(), 303)
                status, result = browser.request('/api/hub/view', {})
                self.assertEqual(status, 200); self.assertTrue(result['connected'])
                self.assertTrue(server.requests)
                self.assertTrue(all(r[2] == 'Bearer ' + TOKEN for r in server.requests))

    def test_preexisting_saved_token_restores_without_authentication(self):
        with agent() as server, tempfile.TemporaryDirectory() as root:
            fingerprint = direct_agent.discover(server.server_address)
            record = {'source': 'agent', 'ip': '127.0.0.1', 'port': server.server_port,
                      'name': 'Fixture', 'fingerprint': fingerprint, 'token': TOKEN}
            with desktop(root) as app:
                app.vault.write('vitals', {'hosts': {'old': record}, 'selected': 'old'})
                browser = Browser(app); self.assertEqual(browser.launch(), 303)
                status, result = browser.request('/api/hub/view', {})
                self.assertEqual(status, 200); self.assertTrue(result['connected'])
                self.assertEqual(app.vault.read('vitals')['hosts']['old'], record)
                self.assertTrue(server.requests)
                self.assertTrue(all(r[2] == 'Bearer ' + TOKEN for r in server.requests))


class ControlStateTests(unittest.TestCase):
    def test_rejects_malformed_agent_control_payloads(self):
        self.assertEqual(direct_agent.control_state({'gpus': []}, 'gpus'), {'gpus': []})
        for bad in [
            {'gpus': 'nope'},
            {'gpus': [{'index': '0', 'limit': 300, 'default': 300, 'min': 100, 'max': 400}]},
            {'gpus': [{'index': 0, 'limit': '300', 'default': 300, 'min': 100, 'max': 400}]},
            {'gpus': [{'index': 0, 'limit': 300, 'default': 300, 'min': 100, 'max': float('nan')}]},
        ]:
            with self.assertRaises(host_data.HubError):
                direct_agent.control_state(bad, 'gpus')
        for bad in [{'fans': [{}]}, {'fans': [{'id': ''}]}, {'fans': [{'id': 5}]}]:
            with self.assertRaises(host_data.HubError):
                direct_agent.control_state(bad, 'fans')
        ok = {'fans': [{'id': 'gpu0/fan0', 'mode': 'auto'}]}
        self.assertEqual(direct_agent.control_state(ok, 'fans'), ok)
