#!/usr/bin/env python3
"""Real Dashboard restore against an isolated authenticated loopback TLS agent."""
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
TOKEN = 'a' * 64

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        self.server.requests.append((self.path, self.headers.get('Authorization')))
        auth = self.headers.get('Authorization')
        if auth not in ('Bearer ' + TOKEN, 'Bearer ' + 'b' * 64, 'Bearer ' + 'c' * 64):
            status, body = 401, {}
        elif auth == 'Bearer ' + 'c' * 64 and self.path == '/v1/latest' and self.server.retry_count == 0:
            self.server.retry_count += 1
            status, body = 503, {}
        elif self.path == '/v1/history':
            if auth == 'Bearer ' + TOKEN:
                self.server.history_count += 1
                status = 503 if self.server.history_count == 1 else 200
            else:
                status = 503
            body = {'version': 1, 'samples': [{'created': time.time() - 2, 'stats': {'cpu': 7}}]}
        else:
            status, body = 200, {'version': 1, 'name': 'fixture', 'sample': {'created': time.time(), 'stats': {'cpu': 10}}}
        data = json.dumps(body).encode()
        self.send_response(status); self.send_header('Content-Length', str(len(data))); self.end_headers()
        try: self.wfile.write(data)
        except (BrokenPipeError, ssl.SSLError): pass

class RestoreHistoryTest(unittest.TestCase):
    def test_restore_and_retry(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as td:
            p = Path(td)
            subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-keyout', str(p/'key'), '-out', str(p/'cert'), '-subj', '/CN=127.0.0.1', '-addext', 'subjectAltName=IP:127.0.0.1', '-addext', 'extendedKeyUsage=serverAuth'], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert((p/'cert').read_text())).hexdigest()
            server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
            server.requests = []; server.history_count = 0; server.retry_count = 0
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.load_cert_chain(p/'cert', p/'key')
            server.socket = context.wrap_socket(server.socket, server_side=True)
            thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
            try:
                sources = []
                for src in (ROOT/'desktop/mac').glob('*.swift'):
                    text = src.read_text()
                    if src.name == 'Monitor.swift': text = text.replace('@main\n', '')
                    if src.name == 'SavedConnections.swift':
                        text = text.replace('FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?', 'URL(fileURLWithPath: "' + td + '", isDirectory: true)')
                        start = text.index('    private static let liveEnvironment = SavedConnectionEnvironment(')
                        end = text.index('\n    private static func requireFileURL', start)
                        text = text[:start] + '''    private static let liveEnvironment = SavedConnectionEnvironment(
        fileURL: { SavedConnections.fileURL },
        interactionAllowed: { (errSecSuccess, false) },
        setInteractionAllowed: { _ in errSecSuccess },
        keychainCopy: { _, _ in fatalError("Keychain access forbidden in fixture") },
        keychainDelete: { _, _ in errSecItemNotFound }
    )\n''' + text[end:]
                    if src.name == 'VitalsArchive.swift': text = text.replace('FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]', 'URL(fileURLWithPath: "' + td + '", isDirectory: true)')
                    if src.name == 'Dashboard.swift':
                        text = text.replace('15_000_000_000) // history retry', '100_000_000) // history retry')
                        text = text.replace('15_000_000_000) // initial retry', '100_000_000) // initial retry')
                        text = text.replace('AnomalyNotifier.shared.evaluate(machines: self.snapshot.machines, reading: point, host: self.vitalsSource?.name)', '() // Notifications need an app bundle; unrelated to this fixture')
                    dst = p/src.name; dst.write_text(text); sources.append(str(dst))
                widget = (ROOT/'desktop/widgets/WidgetData.swift').read_text().replace('guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }\n        return URL(fileURLWithPath: String(cString: home), isDirectory: true)', 'return URL(fileURLWithPath: "' + td + '", isDirectory: true)')
                dst = p/'WidgetData.swift'; dst.write_text(widget); sources.append(str(dst))
                exe = p/'restore-test'
                subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *sources, str(ROOT/'desktop/mac/tests/RestoreHistoryTests.swift'), '-o', str(exe)], check=True)
                subprocess.run([str(exe), str(server.server_port), fingerprint, TOKEN], check=True, timeout=30)
                self.assertGreaterEqual(server.history_count, 2)
                self.assertTrue(all(auth and auth.startswith('Bearer ') for _, auth in server.requests))
                self.assertEqual(sum(path == '/v1/history' and auth == 'Bearer ' + 'b'*64 for path, auth in server.requests), 1)
                self.assertFalse(any(path == '/v1/history' and auth == 'Bearer ' + '0'*64 for path, auth in server.requests))
            finally:
                server.shutdown(); server.server_close(); thread.join()

if __name__ == '__main__': unittest.main()
