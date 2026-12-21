import pathlib
import unittest

SOURCE = pathlib.Path(__file__).resolve().parents[1] / 'Vitals.swift'


class GPUTableLayoutTests(unittest.TestCase):
    def test_both_gpu_tables_fill_the_scroll_viewport_and_keep_minimum_width(self):
        source = SOURCE.read_text()
        for start, end in [('private func gpuReadings(', 'private func vramDetail('),
                           ('private func gpuTable(', 'private func gpuTitle(')]:
            with self.subTest(table=start):
                table = source.split(start, 1)[1].split(end, 1)[0]
                self.assertIn('ScrollView(.horizontal)', table)
                self.assertIn('.containerRelativeFrame(.horizontal)', table)
                self.assertIn('max(width, 800)', table)


if __name__ == '__main__':
    unittest.main()
