import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('release_manifest.py')


class ManifestTests(unittest.TestCase):
    def test_manifest_contains_sorted_artifacts_and_exact_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            dist = Path(tmp)
            (dist / 'z.txt').write_bytes(b'world')
            (dist / 'a.txt').write_bytes(b'hello')
            result = subprocess.run([sys.executable, str(SCRIPT), 'v0.2.31', str(dist)], capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            data = (dist / 'Vast-Monitor-release-manifest.json').read_bytes()
            self.assertEqual(data, json.dumps({'version': '0.2.31', 'assets': {
                name: {'sha256': hashlib.sha256(content).hexdigest(), 'size': len(content)}
                for name, content in [('a.txt', b'hello'), ('z.txt', b'world')]
            }}, separators=(',', ':')).encode())

    def test_agent_manifest_has_an_independent_signed_channel(self):
        with tempfile.TemporaryDirectory() as tmp:
            dist = Path(tmp)
            for arch in ('x86_64', 'aarch64'):
                for suffix in ('', '.sha256'):
                    (dist / f'Vast-Monitor-Agent-linux-{arch}.tar.gz{suffix}').write_bytes(b'x')
            result = subprocess.run([sys.executable, str(SCRIPT), 'agent-v0.1.1', tmp], capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            manifest = json.loads((dist / 'Vast-Monitor-release-manifest.json').read_bytes())
            self.assertEqual(manifest['channel'], 'agent')
            self.assertEqual(manifest['version'], '0.1.1')
            self.assertEqual(len(manifest['assets']), 4)

    def test_agent_manifest_rejects_desktop_artifacts(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / 'Vast-Monitor-macOS.zip').write_bytes(b'desktop')
            result = subprocess.run([sys.executable, str(SCRIPT), 'agent-v0.1.1', tmp], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((Path(tmp) / 'Vast-Monitor-release-manifest.json').exists())

    def test_rejects_invalid_tags(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / 'asset').write_bytes(b'x')
            for tag in ('0.2.31', 'v0.2.31-rc1', 'v0.2.31\n', 'v١.2.3'):
                with self.subTest(tag=tag):
                    result = subprocess.run([sys.executable, str(SCRIPT), tag, tmp], capture_output=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse((Path(tmp) / 'Vast-Monitor-release-manifest.json').exists())

    def test_rejects_empty_stale_or_nonregular_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            def rejected():
                result = subprocess.run([sys.executable, str(SCRIPT), 'v0.2.31', tmp], capture_output=True)
                self.assertNotEqual(result.returncode, 0)
            rejected()
            (directory / 'Vast-Monitor-release-manifest.sig').write_bytes(b'stale')
            rejected()
            (directory / 'Vast-Monitor-release-manifest.sig').unlink()
            (directory / 'nested').mkdir()
            rejected()
            (directory / 'nested').rmdir()
            (directory / 'link').symlink_to('missing')
            rejected()


if __name__ == '__main__':
    unittest.main()
