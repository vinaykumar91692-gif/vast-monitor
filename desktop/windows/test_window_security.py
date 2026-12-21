import http.client
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
import unittest
from unittest import mock
from urllib.parse import unquote, urlsplit

import window


class WindowLaunchSecurityTests(unittest.TestCase):
    def test_self_test_does_not_call_secret_tool(self):
        calls = []

        def fail_secret_tool(args, **kwargs):
            calls.append(args)
            raise AssertionError('self-test must not call secret-tool')

        with mock.patch.object(window.sys, 'argv', ['window.py', '--self-test']), \
             mock.patch.object(window.sys, 'platform', 'linux'), \
             mock.patch('subprocess.run', side_effect=fail_secret_tool):
            self.assertEqual(window.main(), 0)
        self.assertEqual(calls, [])

    def test_production_configure_keeps_credentials_vault(self):
        server = mock.Mock()
        with mock.patch.object(window, 'Credentials') as credential_cls:
            window.configure(server, '/tmp/vast-profile')
            credential_cls.assert_called_once_with('/tmp/vast-profile')
        self.assertIs(server.vault, credential_cls.return_value)

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux launcher path test')
    def test_browser_receives_private_file_not_capability_and_can_authenticate(self):
        with tempfile.TemporaryDirectory() as root:
            observed = {}

            def spawn(command, **kwargs):
                app = next(arg[6:] for arg in command if arg.startswith('--app='))
                self.assertTrue(app.startswith('file://'), command)
                path = Path(unquote(urlsplit(app).path))
                observed['path'] = path
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
                self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
                content = path.read_text()
                target = re.search(r'http://127\.0\.0\.1:\d+/launch/[\w-]+', content).group()
                token = target.rsplit('/', 1)[1]
                self.assertNotIn(token, ' '.join(command))
                parts = urlsplit(target)
                conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=5)
                conn.request('GET', parts.path)
                response = conn.getresponse()
                self.assertEqual(response.status, 303)
                cookie = response.getheader('Set-Cookie').split(';')[0]
                response.read()
                conn.request('GET', '/')
                self.assertEqual(conn.getresponse().status, 403)
                conn.close()
                conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=5)
                conn.request('GET', '/', headers={'Cookie': cookie})
                response = conn.getresponse()
                self.assertEqual(response.status, 200)
                response.read()
                conn.request('GET', parts.path)
                self.assertEqual(conn.getresponse().status, 403)
                conn.close()
                process = mock.Mock()
                process.poll.return_value = 0
                process.returncode = 0
                return process

            with mock.patch.dict(os.environ, {'XDG_DATA_HOME': root}), \
                 mock.patch.object(window.sys, 'platform', 'linux'), \
                 mock.patch.object(window, 'browser', return_value='/browser'), \
                 mock.patch.object(window.subprocess, 'Popen', side_effect=spawn):
                self.assertEqual(window.main(), 0)
            self.assertFalse(observed['path'].exists())
            self.assertFalse(observed['path'].parent.exists())
    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux launcher path test')
    def test_launch_file_removed_while_browser_is_running_after_consumption(self):
        with tempfile.TemporaryDirectory() as root:
            observed = {}

            def spawn(command, **kwargs):
                app = next(arg[6:] for arg in command if arg.startswith('--app='))
                path = Path(unquote(urlsplit(app).path))
                observed['path'] = path
                target = re.search(r'http://127\.0\.0\.1:\d+/launch/[\w-]+', path.read_text()).group()
                parts = urlsplit(target)
                conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=5)
                conn.request('GET', parts.path)
                response = conn.getresponse()
                self.assertEqual(response.status, 303)
                response.read()
                conn.close()
                process = mock.Mock(returncode=0)
                def poll():
                    if not observed.get('polled'):
                        observed['polled'] = True
                        return None
                    self.assertFalse(path.exists())
                    return 0
                process.poll.side_effect = poll
                return process

            with mock.patch.dict(os.environ, {'XDG_DATA_HOME': root}), \
                 mock.patch.object(window.sys, 'platform', 'linux'), \
                 mock.patch.object(window, 'browser', return_value='/browser'), \
                 mock.patch.object(window.subprocess, 'Popen', side_effect=spawn):
                self.assertEqual(window.main(), 0)
            self.assertTrue(observed.get('polled'))

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux launcher path test')
    def test_unconsumed_launch_expires_and_is_cleaned_up(self):
        with tempfile.TemporaryDirectory() as root:
            observed = {}
            def spawn(command, **kwargs):
                path = Path(unquote(urlsplit(next(a[6:] for a in command if a.startswith('--app='))).path))
                target = re.search(r'http://127\.0\.0\.1:\d+/launch/[\w-]+', path.read_text()).group()
                parts = urlsplit(target)
                process = mock.Mock(returncode=0)
                def poll():
                    if not observed.get('polled'):
                        observed['polled'] = True
                        return None
                    self.assertFalse(path.exists())
                    conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=5)
                    conn.request('GET', parts.path)
                    response = conn.getresponse()
                    self.assertEqual(response.status, 403)
                    response.read()
                    conn.close()
                    return 0
                process.poll.side_effect = poll
                return process
            fake_time = mock.Mock()
            fake_time.monotonic.side_effect = [0, 121]
            with mock.patch.dict(os.environ, {'XDG_DATA_HOME': root}), \
                 mock.patch.object(window.sys, 'platform', 'linux'), \
                 mock.patch.object(window, 'time', fake_time), \
                 mock.patch.object(window, 'browser', return_value='/browser'), \
                 mock.patch.object(window.subprocess, 'Popen', side_effect=spawn):
                self.assertEqual(window.main(), 0)
            self.assertTrue(observed.get('polled'))

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux launcher path test')
    def test_launch_file_removed_when_spawn_fails(self):
        with tempfile.TemporaryDirectory() as root:
            observed = {}
            def spawn(command, **kwargs):
                app = next(arg[6:] for arg in command if arg.startswith('--app='))
                observed['path'] = Path(unquote(urlsplit(app).path))
                raise OSError('spawn failed')
            with mock.patch.dict(os.environ, {'XDG_DATA_HOME': root}), \
                 mock.patch.object(window.sys, 'platform', 'linux'), \
                 mock.patch.object(window, 'browser', return_value='/browser'), \
                 mock.patch.object(window.subprocess, 'Popen', side_effect=spawn):
                with self.assertRaises(OSError):
                    window.main()
            self.assertFalse(observed['path'].parent.exists())


if __name__ == '__main__':
    unittest.main()
