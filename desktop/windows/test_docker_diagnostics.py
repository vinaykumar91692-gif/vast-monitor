import time
import unittest
import direct_agent


class DockerDiagnosticsTests(unittest.TestCase):
    def test_status_is_preserved_and_unknown_is_not_trusted(self):
        for status, expected in [('failed', 'failed'), ('disabled', 'disabled'), ('ok', 'ok'),
                                 ('starting', 'starting'), ('private secret', None), (None, None)]:
            row = {'created': time.time(), 'stats': {'cpu': 1, 'docker_status': status}}
            result = direct_agent.reading({'name': 'fixture'}, row, live=True)
            self.assertEqual(result.get('dockerStatus'), expected)

    def test_metadata_failure_is_safe_and_optional(self):
        for status, expected in [('failed', 'failed'), ('ok', 'ok'), ('<secret>', None), (None, None)]:
            row = {'created': time.time(), 'stats': {'cpu': 1, 'docker_status': 'ok', 'docker_metadata_status': status}}
            result = direct_agent.reading({'name': 'fixture'}, row, live=True)
            self.assertEqual(result.get('dockerMetadataStatus'), expected)
