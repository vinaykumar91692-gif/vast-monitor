#!/usr/bin/env python3
"""Isolated TLS pairing test; never accesses a real agent or saved connections."""
import hashlib
import http.server
import json
import os
from pathlib import Path
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[3]
SALT = bytes(range(32))
TOKEN = hashlib.pbkdf2_hmac('sha256', 'café'.encode(), SALT, 600000).hex()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.server.requests.append(('POST', self.path, body, self.headers.get('Authorization')))
        if self.path != '/v1/auth' or self.headers.get('Authorization'):
            return self.reply(400, {})
        password = body.get('password')
        if password == 'wrong': return self.reply(401, {})
        if password == 'bad-salt': return self.reply(200, {'version': 1, 'salt': 'F' * 64})
        if password == 'bad-version': return self.reply(200, {'version': 2, 'salt': SALT.hex()})
        if password != 'café' or set(body) != {'password'}: return self.reply(401, {})
        return self.reply(200, {'version': 1, 'salt': SALT.hex()})
    def do_GET(self):
        auth = self.headers.get('Authorization')
        self.server.requests.append(('GET', self.path, auth))
        if auth != 'Bearer ' + TOKEN: return self.reply(401, {})
        if self.path == '/v1/history': return self.reply(200, {'version': 1, 'samples': []})
        if self.path == '/v1/latest':
            return self.reply(200, {'version': 1, 'name': 'fixture', 'sample': {'created': time.time(), 'stats': {'cpu': 10}}})
        self.reply(404, {})

class PairingTest(unittest.TestCase):
    def test_tls_discovery_pairing_and_saved_bearer(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as directory:
            p = Path(directory)
            subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                            '-keyout', str(p/'key.pem'), '-out', str(p/'cert.pem'), '-subj', '/CN=127.0.0.1',
                            '-addext', 'subjectAltName=IP:127.0.0.1', '-addext', 'extendedKeyUsage=serverAuth'],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            pem = (p/'cert.pem').read_text()
            fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
            server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
            server.requests = []
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(p/'cert.pem', p/'key.pem')
            server.socket = context.wrap_socket(server.socket, server_side=True)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                executable = p/'pairing-test'
                sources = ['Services.swift', 'MachineData.swift', 'Beszel.swift', 'DirectAgent.swift']
                subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    *[str(ROOT/'desktop/mac'/s) for s in sources], str(ROOT/'desktop/mac/tests/AgentPairingTests.swift'),
                    str(ROOT/'desktop/widgets/WidgetData.swift'), str(ROOT/'desktop/widgets/WidgetRefresh.swift'),
                    '-o', str(executable)], check=True)
                subprocess.run([str(executable), str(server.server_port), fingerprint, TOKEN], check=True, timeout=40)
                self.assertEqual(server.requests, [
                    ('POST', '/v1/auth', {'password': 'wrong'}, None),
                    ('POST', '/v1/auth', {'password': 'bad-salt'}, None),
                    ('POST', '/v1/auth', {'password': 'bad-version'}, None),
                    ('POST', '/v1/auth', {'password': 'café'}, None),
                    ('GET', '/v1/history', 'Bearer ' + '0'*64),
                    ('GET', '/v1/history', 'Bearer ' + TOKEN),
                    ('GET', '/v1/latest', 'Bearer ' + TOKEN),
                ])
            finally:
                server.shutdown()
                server.server_close()
                thread.join()

if __name__ == '__main__': unittest.main()
