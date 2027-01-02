"""Compile and run YabCore's stock-CEF text input publisher on macOS."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class StockTextInputTests(unittest.TestCase):
    def test_stock_cef_publishes_native_text_input_state(self):
        # Stock CEF builds lack patch 0004 (YABCORE_TEXT_INPUT == 0), so pages
        # never emitted page.textInput and macOS IME stayed inactive.
        source = (ROOT / 'YabCore/src/owncef_native.inc').read_text()
        start = source.index('#if YABCORE_TEXT_INPUT')
        end = source.index('#if YABCORE_SELECT_MENU', start)
        with tempfile.TemporaryDirectory(dir=os.environ.get('YAB_FARM_OUT')) as directory:
            out = Path(directory)
            (out / 'stock_text_input.inc').write_text(source[start:end])
            binary = out / 'stock-text-input'
            subprocess.run([
                'clang++', '-std=c++20', '-fobjc-arc', '-Wall', '-Wextra', '-Werror', '-g',
                '-framework', 'AppKit', '-framework', 'Foundation',
                '-I', str(out), '-I', str(ROOT / 'YabCore/src'),
                str(ROOT / 'YabCore/tests/stock_text_input_test.mm'), '-o', str(binary),
            ], check=True)
            subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    unittest.main()
