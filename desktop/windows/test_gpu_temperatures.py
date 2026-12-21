import time
import unittest

import direct_agent


class GpuTemperatureTests(unittest.TestCase):
    def test_agent_temperatures_survive_latest_and_history_normalization(self):
        sample = {'created': time.time(), 'stats': {'g': {
            '0': {'n': 'GPU', 'temp': 70, 'hotspot_temp': 93, 'memory_temp': 96},
            '1': {'n': 'GPU', 'temp': 60},
        }}}
        result = direct_agent.reading({'name': 'fixture'}, sample, live=True)
        for devices in (result['gpus'], result['point']['gpus']):
            self.assertEqual(devices[0]['hotspot_temp'], 93)
            self.assertEqual(devices[0]['memory_temp'], 96)
            self.assertIsNone(devices[1]['hotspot_temp'])
            self.assertIsNone(devices[1]['memory_temp'])

    def test_mixed_vendor_ids_and_old_history_fields_survive_normalization(self):
        import host_data
        stats = {'g': {'0': {'n': 'NVIDIA', 'hotspot_temp': 101},
                       'amd-0000:03:00.0': {'n': 'AMD', 'memory_temp': 102},
                       '1': {'n': 'Old GPU'}}, 't': {'GPU 1': 71}}
        point = host_data.chart_point(stats, 123)
        devices = {device['id']: device for device in point['gpus']}
        self.assertEqual(devices['amd-0000:03:00.0']['memory_temp'], 102)
        self.assertEqual(devices['0']['hotspot_temp'], 101)
        self.assertEqual(devices['1']['temp'], 71)
        self.assertIsNone(devices['1']['hotspot_temp'])
        self.assertIsNone(devices['1']['memory_temp'])


if __name__ == '__main__':
    unittest.main()
