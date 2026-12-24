import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
AGENT_VERSION = re.search(r'^version\s*=\s*"([0-9.]+)"$', (ROOT / 'agent/Cargo.toml').read_text(), re.M)[1]
PUBLIC_KEY = '''-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENzn4/jFuNcdkh9xke3F9dUw8sUwu
3KG5aGTEIJbRuRD3ahBPfb02wQZvmwZ0xKIXbVdoTrl0Jj0m4Ew8wU+Pow==
-----END PUBLIC KEY-----'''


class BootstrapSecurity(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        subprocess.run(['openssl', 'ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', str(self.root / 'key')], check=True)
        pub = subprocess.check_output(['openssl', 'pkey', '-in', str(self.root / 'key'), '-pubout'], text=True).strip()
        script = (ROOT / 'install-agent.sh').read_text()
        self.assertIn(PUBLIC_KEY, script)
        script = script.replace(PUBLIC_KEY, pub)
        (self.root / 'bootstrap.sh').write_text(script)
        (self.bin / 'uname').write_text('#!/bin/sh\ncase "$1" in -s) echo Linux;; -m) echo x86_64;; esac\n')
        (self.bin / 'tar').write_text('#!/bin/sh\nprintf yes > "$FIXTURE/extracted"\nexec "' + shutil.which('tar') + '" "$@"\n')
        (self.bin / 'curl').write_text('''#!/bin/sh
url= out=
while [ "$#" -gt 0 ]; do
 case "$1" in -o) out=$2; shift 2;; https://*) url=$1; shift;; --proto|--proto-redir|--connect-timeout|--max-time) shift 2;; *) shift;; esac
done
case "$url" in
 https://github.com/*/releases/download/"$AGENT_TAG"/*) cp "$FIXTURE/${url##*/}" "$out";;
 *) echo "unexpected URL: $url" >&2; exit 1;;
esac
''')
        for p in self.bin.iterdir(): p.chmod(0o755)
        self.asset = 'Vast-Monitor-Agent-linux-x86_64.tar.gz'
        self.binary_payload = b'#!/bin/sh\necho fixture agent binary\n'
        self.write_archive()
        self.manifest = self.root / 'Vast-Monitor-release-manifest.json'
        self.signature = self.root / 'Vast-Monitor-release-manifest.sig'
        self.make_manifest()

    def write_archive(self, *, include_binary=True, install_payload=None):
        if install_payload is None:
            install_payload = b'''#!/bin/sh
printf '%s' "${VAST_AGENT_TRUSTED_SHA256:-}" > "$FIXTURE/trusted"
printf '%s' "$*" > "$FIXTURE/args"
printf ran > "$MARKER"
'''
        with tarfile.open(self.root / self.asset, 'w:gz') as tf:
            for name, payload, mode in (
                ('agent/install-user.sh', install_payload, 0o755),
                ('agent/vast-monitor-agent', self.binary_payload, 0o755),
            ):
                if name.endswith('vast-monitor-agent') and not include_binary:
                    continue
                info = tarfile.TarInfo(name)
                info.size = len(payload)
                info.mode = mode
                tf.addfile(info, io.BytesIO(payload))

    def make_manifest(self, *, digest=None, size=None, version=AGENT_VERSION, channel='agent'):
        data = (self.root / self.asset).read_bytes()
        doc = {'version': version, 'assets': {self.asset: {'sha256': digest or hashlib.sha256(data).hexdigest(), 'size': len(data) if size is None else size}}}
        if channel is not None:
            doc['channel'] = channel
        self.manifest.write_text(json.dumps(doc))
        subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(self.root / 'key'), '-out', str(self.signature), str(self.manifest)], check=True)

    def run_bootstrap(self, args=('--update',), extra_env=None):
        env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ['PATH'], FIXTURE=str(self.root), MARKER=str(self.root / 'ran'), TMPDIR=str(self.root), AGENT_TAG='agent-v' + AGENT_VERSION)
        if extra_env:
            env.update(extra_env)
        return subprocess.run(['sh', str(self.root / 'bootstrap.sh'), *args], env=env, capture_output=True, text=True)

    def test_accepts_independently_signed_agent_release(self):
        result = self.run_bootstrap()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / 'ran').exists())

    def test_rejects_bad_signature_before_installer(self):
        self.signature.write_bytes(b'invalid')
        self.assertNotEqual(self.run_bootstrap().returncode, 0)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())

    def test_rejects_bad_digest_before_installer(self):
        self.make_manifest(digest='0' * 64)
        self.assertNotEqual(self.run_bootstrap().returncode, 0)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())
    def test_rejects_bad_size_before_installer(self):
        self.make_manifest(size=0)
        self.assertNotEqual(self.run_bootstrap().returncode, 0)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())

    def test_rejects_wrong_signed_version(self):
        self.make_manifest(version='0.2.30')
        self.assertNotEqual(self.run_bootstrap().returncode, 0)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())

    def test_rejects_signed_desktop_manifest_even_with_matching_version(self):
        self.make_manifest(channel=None)
        result = self.run_bootstrap(extra_env={'PYTHONOPTIMIZE': '1'})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('wrong release channel', result.stderr)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())

    def test_rejects_missing_manifest_without_fallback(self):
        self.manifest.unlink()
        self.assertNotEqual(self.run_bootstrap().returncode, 0)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())

    def test_aarch64_signed_release(self):
        (self.bin / 'uname').write_text('#!/bin/sh\ncase "$1" in -s) echo Linux;; -m) echo aarch64;; esac\n')
        new_asset = 'Vast-Monitor-Agent-linux-aarch64.tar.gz'
        (self.root / self.asset).rename(self.root / new_asset)
        self.asset = new_asset
        self.make_manifest()
        result = self.run_bootstrap()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / 'ran').exists())

    def test_unsupported_architecture_fails_closed(self):
        (self.bin / 'uname').write_text('#!/bin/sh\ncase "$1" in -s) echo Linux;; -m) echo riscv64;; esac\n')
        result = self.run_bootstrap()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Unsupported architecture', result.stderr)
        self.assertFalse((self.root / 'ran').exists())
        self.assertFalse((self.root / 'extracted').exists())

    def test_exports_verified_agent_digest_and_forwards_call(self):
        expected = hashlib.sha256(self.binary_payload).hexdigest()
        for args, expected_args in (
            (('--update',), '--update'),
            (('--enable-controls',), '--enable-controls'),
            (('--disable-controls',), '--disable-controls'),
        ):
            for name in ('trusted', 'args', 'ran', 'extracted'):
                (self.root / name).unlink(missing_ok=True)
            # A supplied value must be ignored in favour of the verified binary.
            result = self.run_bootstrap(args=args, extra_env={'VAST_AGENT_TRUSTED_SHA256': 'f' * 64})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((self.root / 'trusted').read_text(), expected)
            self.assertEqual((self.root / 'args').read_text(), expected_args)
            self.assertTrue((self.root / 'ran').exists())

    def test_rejects_signed_archive_missing_agent_binary(self):
        self.write_archive(include_binary=False)
        self.make_manifest()
        result = self.run_bootstrap()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('missing agent/vast-monitor-agent', result.stderr)
        self.assertFalse((self.root / 'ran').exists())


if __name__ == '__main__':
    unittest.main()
