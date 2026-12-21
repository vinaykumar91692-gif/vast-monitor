import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import credentials


class FakeSecretTool:
    def __init__(self):
        self.items = {}
        self.calls = []
        self.failure = None

    def __call__(self, args, **kwargs):
        self.calls.append((args, kwargs))
        if self.failure:
            raise self.failure
        operation = args[1]
        start = 3 if operation == 'store' else 2
        key = tuple(args[start:])
        if operation == 'store':
            self.items[key] = kwargs['input']
            return subprocess.CompletedProcess(args, 0, b'', b'')
        if key not in self.items:
            return subprocess.CompletedProcess(args, 1, b'', b'')
        if operation == 'lookup':
            return subprocess.CompletedProcess(args, 0, self.items[key] + b'\n', b'')
        del self.items[key]
        return subprocess.CompletedProcess(args, 0, b'', b'')


class SecretStoreTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.fake = FakeSecretTool()
        self.platform = patch.object(credentials.sys, 'platform', 'linux')
        self.platform.start()
        self.addCleanup(self.platform.stop)
        self.run = patch('subprocess.run', side_effect=self.fake)
        self.run.start()
        self.addCleanup(self.run.stop)
        self.root = Path(self.temp.name) / 'profile'
        self.store = credentials.Credentials(self.root)

    def test_write_read_and_remove_use_vault_not_plaintext(self):
        record = {'secret': 'sensitive credential', 'unicode': '🌟'}
        self.store.write('account', record)
        self.assertEqual(self.store.read('account'), record)
        self.assertFalse((self.root / 'account.dat').exists())
        for args, kwargs in self.fake.calls:
            self.assertNotIn(record['secret'], repr(args))
        self.store.remove('account')
        self.assertIsNone(self.store.read('account'))

    def test_profiles_and_names_are_isolated(self):
        other = credentials.Credentials(self.root.parent / 'other')
        self.store.write('account', {'key': 'one'})
        self.assertIsNone(other.read('account'))
        self.assertIsNone(self.store.read('host'))

    def test_unavailable_vault_fails_closed(self):
        self.fake.failure = FileNotFoundError('secret-tool')
        for action in (lambda: self.store.read('account'), lambda: self.store.write('account', {'key': 'x'}), lambda: self.store.remove('account')):
            with self.assertRaisesRegex(credentials.CredentialError, 'Secret Service'):
                action()
        self.assertFalse((self.root / 'account.dat').exists())

    def test_migrates_legacy_only_after_verified_readback(self):
        self.root.mkdir()
        path = self.root / 'account.dat'
        path.write_text(json.dumps({'key': 'legacy'}))
        path.chmod(0o600)
        self.assertEqual(self.store.read('account'), {'key': 'legacy'})
        self.assertFalse(path.exists())
        self.assertEqual(self.store.read('account'), {'key': 'legacy'})

    def test_migration_failure_preserves_plaintext(self):
        self.root.mkdir()
        path = self.root / 'account.dat'
        path.write_text('{"key":"legacy"}')
        path.chmod(0o600)
        self.fake.failure = FileNotFoundError('secret-tool')
        with self.assertRaises(credentials.CredentialError):
            self.store.read('account')
        self.assertTrue(path.exists())

    def test_failed_verification_preserves_legacy(self):
        self.root.mkdir()
        path = self.root / 'account.dat'
        path.write_text('{"key":"legacy"}')
        path.chmod(0o600)
        real = self.fake

        def changed_lookup(args, **kwargs):
            result = real(args, **kwargs)
            if args[1] == 'lookup' and result.returncode == 0:
                result.stdout = b'{"key":"wrong"}\n'
            return result

        with patch('subprocess.run', side_effect=changed_lookup):
            with self.assertRaisesRegex(credentials.CredentialError, 'verify'):
                self.store.read('account')
        self.assertTrue(path.exists())

    def test_conflicting_legacy_is_not_overwritten_or_deleted(self):
        self.store.write('account', {'key': 'vault'})
        self.root.mkdir(exist_ok=True)
        path = self.root / 'account.dat'
        path.write_text('{"key":"legacy"}')
        with self.assertRaisesRegex(credentials.CredentialError, 'differ'):
            self.store.read('account')
        self.assertTrue(path.exists())

    def test_invalid_legacy_is_retained(self):
        self.root.mkdir()
        path = self.root / 'account.dat'
        path.write_text('[]')
        with self.assertRaises(credentials.CredentialError):
            self.store.read('account')
        self.assertTrue(path.exists())
        self.assertFalse(self.fake.items)

    def test_diagnostic_from_vault_is_an_error_not_an_empty_result(self):
        with patch('subprocess.run', return_value=subprocess.CompletedProcess([], 1, b'', b'locked')):
            for action in (lambda: self.store.read('account'), lambda: self.store.write('account', {}), lambda: self.store.remove('account')):
                with self.assertRaisesRegex(credentials.CredentialError, 'Secret Service'):
                    action()

    def test_remove_clears_legacy_and_secure_item(self):
        self.store.write('account', {'key': 'vault'})
        self.root.mkdir(exist_ok=True)
        path = self.root / 'account.dat'
        path.write_text('{"key":"legacy"}')
        self.store.remove('account')
        self.assertFalse(path.exists())
        self.assertIsNone(self.store.read('account'))

    def test_invalid_names_cannot_escape_profile(self):
        for name in ('../other', '/tmp/x', '', '..', 'foo\\bar'):
            with self.subTest(name=name), self.assertRaises(credentials.CredentialError):
                self.store.read(name)


if __name__ == '__main__':
    unittest.main()
