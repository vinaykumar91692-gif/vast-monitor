import pathlib
import unittest

MAC = pathlib.Path(__file__).resolve().parents[1]


class RamChartHeadlineTests(unittest.TestCase):
    def test_ram_opt_in_preserves_single_series_headline_with_cache(self):
        charts = (MAC / 'VitalsCharts.swift').read_text()
        vitals = (MAC / 'Vitals.swift').read_text()
        memory = vitals.split('private var memoryChart: some View {', 1)[1].split('private var gpuSection:', 1)[0]
        self.assertIn('showPrimaryReadout: true', memory)
        self.assertIn('series.append(hostSeries("Cache / Buffers"', memory)
        self.assertIn('(series.count == 1 || showPrimaryReadout)', charts)
        self.assertIn('Text(unit.format(reading(curve)))', charts)
        self.assertIn('Text("/ " + unit.format(capacity))', charts)
        self.assertEqual(vitals.count('showPrimaryReadout: true'), 1)


if __name__ == '__main__':
    unittest.main()
