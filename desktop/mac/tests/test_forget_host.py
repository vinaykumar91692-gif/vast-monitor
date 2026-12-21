#!/usr/bin/env python3
"""Exercise Dashboard forget with isolated files; never contacts a host."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]

class ForgetHostTest(unittest.TestCase):
    def test_forget(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as td:
            p = Path(td)
            sources = []
            for src in (ROOT / 'desktop/mac').glob('*.swift'):
                text = src.read_text()
                if src.name == 'Monitor.swift':
                    text = text.replace('@main\n', '')
                if src.name == 'SavedConnections.swift':
                    text = text.replace('FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?', 'URL(fileURLWithPath: "' + td + '", isDirectory: true)')
                    start = text.index('            // Best-effort cleanup of the legacy Keychain copies')
                    end = text.index('\n        }', start)
                    text = text[:start] + text[end:]
                if src.name == 'VitalsArchive.swift':
                    text = text.replace('FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]', 'URL(fileURLWithPath: "' + td + '", isDirectory: true)')
                dst = p / src.name; dst.write_text(text); sources.append(str(dst))
            widget = (ROOT / 'desktop/widgets/WidgetData.swift').read_text()
            widget = widget.replace('guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }\n        return URL(fileURLWithPath: String(cString: home), isDirectory: true)', 'return URL(fileURLWithPath: "' + td + '", isDirectory: true)')
            dst = p / 'WidgetData.swift'; dst.write_text(widget); sources.append(str(dst))
            exe = p / 'forget-host-fixture'
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *sources,
                            str(ROOT / 'desktop/mac/tests/ForgetHostTests.swift'), '-o', str(exe)], check=True)
            subprocess.run([str(exe)], check=True, timeout=30)

if __name__ == '__main__': unittest.main()
