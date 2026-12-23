import hashlib
import io
import json
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import monitor


@unittest.skipUnless(shutil.which('openssl'), 'OpenSSL is required for signed update tests')
class UpdateSecurityTests(unittest.TestCase):
    def setUp(self):
        major, minor, patch = map(int, monitor.VERSION.split('.'))
        self.next_version = f'{major}.{minor}.{patch + 1}'
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.private = self.root / 'test-key.pem'
        subprocess.run(['openssl', 'ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', str(self.private)], check=True, capture_output=True)
        public = subprocess.run(['openssl', 'pkey', '-in', str(self.private), '-pubout'], check=True, capture_output=True).stdout
        patcher = mock.patch.object(monitor, 'UPDATE_PUBLIC_KEY', public)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.archive = self.make_archive([('app/monitor.py', b'python'), ('app/app.js', b'js'), ('vast-monitor', b'launcher')])

    def make_archive(self, entries):
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode='w:gz') as tar:
            for name, value in entries:
                info = tarfile.TarInfo(name)
                if isinstance(value, tuple):
                    info.type = value[0]
                    info.linkname = value[1]
                    tar.addfile(info)
                else:
                    info.size = len(value)
                    tar.addfile(info, io.BytesIO(value))
        return buf.getvalue()

    def signed(self, version=None, archive=None, entry=None):
        version = self.next_version if version is None else version
        archive = self.archive if archive is None else archive
        entry = entry if entry is not None else {'sha256': hashlib.sha256(archive).hexdigest(), 'size': len(archive)}
        raw = json.dumps({'version': version, 'assets': {monitor.UPDATE_ARCHIVE: entry}}).encode()
        signature = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(self.private)], input=raw, check=True, capture_output=True).stdout
        return raw, signature

    def attempt(self, raw, signature, archive=None, openssl=True):
        downloads = {'https://test/manifest': raw, 'https://test/signature': signature,
                     'https://test/archive': self.archive if archive is None else archive}
        def urlopen(request, timeout):
            return io.BytesIO(downloads[request.full_url])
        release = {'latest': self.next_version, 'asset': 'https://test/archive', 'manifest': 'https://test/manifest', 'signature': 'https://test/signature', 'retry': float('inf')}
        work = self.root / ('update-' + str(len(list(self.root.glob('update-*')))))
        work.mkdir()
        real_popen = subprocess.Popen
        launches = []
        def popen(args, *pos, **kwargs):
            if args[0] == '/bin/sh':
                launches.append(args)
                return mock.Mock()
            return real_popen(args, *pos, **kwargs)
        with mock.patch.dict(monitor.UPDATE, release, clear=True), \
             mock.patch.object(monitor, 'linux_packaged', return_value=True), \
             mock.patch.object(monitor.urllib.request, 'urlopen', side_effect=urlopen), \
             mock.patch.object(monitor.shutil, 'which', return_value='/usr/bin/openssl' if openssl else None), \
             mock.patch.object(monitor.tempfile, 'mkdtemp', return_value=str(work)), \
             mock.patch.object(monitor.subprocess, 'Popen', side_effect=popen):
            result = monitor.install_update()
            self.assertEqual(bool(result.get('restarting')), bool(launches), result)
            return result

    def test_unsigned_release_is_not_installable(self):
        with mock.patch.object(monitor, 'linux_packaged', return_value=True), \
             mock.patch.dict(monitor.UPDATE, {'retry': float('inf'), 'asset': 'https://example.test/a',
                                             'digest': 'sha256:' + 'a' * 64}, clear=True):
            self.assertFalse(monitor.latest_release()['installable'])

    def test_valid_signed_release_reaches_handoff(self):
        self.assertTrue(self.attempt(*self.signed()).get('restarting'))

    def test_modified_manifest_signature_and_wrong_version_fail(self):
        raw, sig = self.signed()
        for manifest, signature in ((raw + b' ', sig), (raw, sig[:-1] + bytes([sig[-1] ^ 1])), self.signed(version=monitor.VERSION)):
            with self.subTest(manifest=manifest):
                self.assertIn('error', self.attempt(manifest, signature))

    def test_archive_size_and_hash_checked_before_handoff(self):
        raw, sig = self.signed()
        self.assertIn('error', self.attempt(raw, sig, self.archive + b'x'))
        for entry in ({'sha256': '0' * 64, 'size': len(self.archive)},
                      {'sha256': hashlib.sha256(self.archive).hexdigest(), 'size': len(self.archive) + 1},
                      {'sha256': 'A' * 64, 'size': len(self.archive)},
                      {'sha256': 'a' * 64, 'size': True}):
            self.assertIn('error', self.attempt(*self.signed(entry=entry)))

    def test_missing_openssl_fails_closed(self):
        self.assertIn('error', self.attempt(*self.signed(), openssl=False))

    def test_missing_asset_and_duplicate_manifest_key_fail(self):
        version = json.dumps(self.next_version)
        for bad_manifest in (f'{{"version":{version},"assets":{{}}}}',
                             f'{{"version":{version},"version":{version},"assets":{{}}}}'):
            raw = bad_manifest.encode()
            signature = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(self.private)], input=raw, check=True, capture_output=True).stdout
            self.assertIn('error', self.attempt(raw, signature))

    def test_archive_traversal_and_links_rejected(self):
        for name, value in [('../escape', b'x'), ('/absolute', b'x'), ('app/link', (tarfile.SYMTYPE, '../../escape')), ('app/hard', (tarfile.LNKTYPE, '../escape'))]:
            with self.subTest(name=name):
                archive = self.make_archive([('app/monitor.py', b'x'), ('app/app.js', b'x'), (name, value)])
                self.assertIn('error', self.attempt(*self.signed(archive=archive), archive=archive))

    def test_wrong_key_rejected(self):
        raw, signature = self.signed()
        other = self.root / 'other.pem'
        subprocess.run(['openssl', 'ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', str(other)], check=True, capture_output=True)
        public = subprocess.run(['openssl', 'pkey', '-in', str(other), '-pubout'], check=True, capture_output=True).stdout
        with mock.patch.object(monitor, 'UPDATE_PUBLIC_KEY', public):
            self.assertIn('error', self.attempt(raw, signature))


if __name__ == '__main__':
    unittest.main()
