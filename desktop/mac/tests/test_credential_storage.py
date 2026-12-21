#!/usr/bin/env python3
"""Run SavedConnections fixtures with an in-memory Keychain; never touches real credentials."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]


class CredentialStorageTest(unittest.TestCase):
    def test_storage_copy_is_truthful(self):
        sign_in = (ROOT / 'desktop/mac/SignIn.swift').read_text()
        monitor = (ROOT / 'desktop/mac/Monitor.swift').read_text()
        for text in (sign_in, monitor):
            self.assertNotIn('saved in Keychain', text)
            self.assertNotIn('stored in Keychain', text)
        self.assertIn('private container file', sign_in)
        self.assertIn('private container file', monitor)

    def test_credential_storage(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as td:
            exe = Path(td) / 'credential-storage-tests'
            subprocess.run([
                'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                str(ROOT / 'desktop/mac/SavedConnections.swift'),
                str(ROOT / 'desktop/mac/tests/CredentialStorageTests.swift'),
                '-o', str(exe),
            ], check=True)
            subprocess.run([str(exe)], check=True, timeout=30)


if __name__ == '__main__':
    unittest.main()
