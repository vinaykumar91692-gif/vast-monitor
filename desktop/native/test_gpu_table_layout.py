import pathlib
import unittest

ROOT = pathlib.Path(__file__).parent


class GpuTableLayoutTests(unittest.TestCase):
    def test_both_gpu_tables_use_shared_horizontal_scroll(self):
        overview = (ROOT / 'MainWindow.cs').read_text()
        vitals = (ROOT / 'VitalsPage.cs').read_text()
        self.assertIn('sp.Children.Add(GpuTableScroll(g));', overview)
        self.assertIn('sp.Children.Add(GpuTableScroll(g));', vitals)

    def test_refresh_preserves_table_scroll_offset(self):
        overview = (ROOT / 'MainWindow.cs').read_text()
        self.assertIn('gpuTableOffsets[lastRenderedPage] = gpuTableScroll.Offset.X;', overview)
        self.assertIn('scroll.Offset = new Vector(offset, 0)', overview)

    def test_gpu_columns_size_to_content_including_pci_ids(self):
        overview = (ROOT / 'MainWindow.cs').read_text()
        vitals = (ROOT / 'VitalsPage.cs').read_text()
        self.assertIn('Ui.GpuTableColumns()', overview)
        self.assertIn('Ui.GpuTableColumns()', vitals)
        ui = (ROOT / 'Ui.cs').read_text()
        self.assertIn('HorizontalScrollBarVisibility = ScrollBarVisibility.Auto', ui)
        self.assertIn('new ColumnDefinitions("*,Auto,Auto,Auto,Auto,Auto,Auto,Auto")', ui)
        self.assertIn('scroll.Viewport.Width', ui)

    def test_gpu_tables_share_mac_spacing_metrics(self):
        overview = (ROOT / 'MainWindow.cs').read_text()
        vitals = (ROOT / 'VitalsPage.cs').read_text()
        ui = (ROOT / 'Ui.cs').read_text()
        self.assertIn('Ui.GpuTable(Ui.GpuTableColumns(), Ui.GpuHeaders', overview)
        self.assertIn('Ui.GpuTable(Ui.GpuTableColumns(), Ui.GpuHeaders', vitals)
        self.assertIn('GpuColumnSpacing = 20', ui)
        self.assertIn('GpuRowSpacing = 10', ui)
        self.assertIn('GpuColumnWidths = { 220, 88, 116, 92, 76, 96, 60, 72 }', ui)
        self.assertIn('"Device", "Utilization", "VRAM", "Temperature", "Hotspot", "Memory temp", "Delta", "Power"', ui)
        self.assertIn('Grid.SetColumnSpan(divider, headers.Count)', ui)
        self.assertIn('ToolTip.SetTip(tb, "GPU hotspot minus core temperature")', ui)

    def test_gpu_table_no_longer_uses_cramped_inline_margins(self):
        for name in ('MainWindow.cs', 'VitalsPage.cs'):
            source = (ROOT / name).read_text()
            self.assertNotIn('new Thickness(i == 0 ? 0 : 12', source)

    def test_overview_shows_table_heading_timestamp_and_draw(self):
        overview = (ROOT / 'MainWindow.cs').read_text()
        self.assertIn('GpuReadingsHeader(r, r.Gpus', overview)

    def test_gpu_table_temperatures_use_tenths(self):
        for name in ('MainWindow.cs', 'VitalsPage.cs'):
            source = (ROOT / name).read_text()
            for field in ('Temp', 'HotspotTemp', 'MemoryTemp', 'HotspotDelta'):
                self.assertIn(f'Ui.Temp1(gpu.{field})', source)

    def test_temperature_chart_values_and_axis_have_distinct_formats(self):
        source = (ROOT / 'VitalsPage.cs').read_text()
        self.assertIn('AxisFormat = axisFmt', source)
        self.assertIn('Ui.Temp1(v), null, null, axisFmt: axisNumber', source)


if __name__ == '__main__':
    unittest.main()
