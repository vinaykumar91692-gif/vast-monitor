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


    def test_memory_cache_disk_io_swap_and_container_rates_survive_normalization(self):
        import host_data
        stats = {'mem': [64 * 2**30, 24 * 2**30], 'mc': 17 * 2**30, 'dio': [820000, 310000],
                 'swap': [8 * 2**30, 0.4 * 2**30], 'd': 500, 'du': 205, 'dp': 41,
                 'la': [0.62, 0.55, 0.48], 't': {'CPU package': 55}, 'f': {'CPU fan': 1150}}
        containers = [{'n': 'jupyter', 'c': 12.4, 'm': 1600, 'b': [40000, 900000],
                       'i': 'jupyter/tensorflow-notebook:latest', 's': 'Up 3 hours', 'h': 'healthy'}]
        point = host_data.chart_point(stats, 123, containers)
        self.assertEqual(point['mc'], 17.0)
        self.assertAlmostEqual(point['read'], 0.82)
        self.assertAlmostEqual(point['write'], 0.31)
        self.assertEqual(point['s'], 8.0)
        self.assertEqual(point['su'], 0.4)
        self.assertEqual(point['temps'], {'CPU package': 55.0})
        self.assertEqual(point['fans'], {'CPU fan': 1150.0})
        self.assertEqual(point['containers'][0]['received'], 900000.0)
        self.assertEqual(point['containers'][0]['sent'], 40000.0)
        self.assertEqual(point['containers'][0]['image'], 'jupyter/tensorflow-notebook:latest')
        self.assertEqual(point['containers'][0]['status'], 'Up 3 hours')
        self.assertEqual(point['containers'][0]['health'], 'healthy')


if __name__ == '__main__':
    unittest.main()
