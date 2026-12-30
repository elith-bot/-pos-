"""Shared ReportLab collection options and frozen barcode smoke test."""
import subprocess
import sys
import tempfile
from pathlib import Path

BARCODE_BUNDLE_ARGS = ('--collect-submodules', 'reportlab.graphics.barcode')


def smoke_test():
    with tempfile.TemporaryDirectory(prefix='moon-barcode-test-') as directory:
        root = Path(directory)
        source = root / 'barcode_smoke.py'
        source.write_text(
            "from reportlab.graphics.barcode import createBarcodeDrawing\n"
            "for kind in ('Code128', 'QR'):\n"
            "    assert createBarcodeDrawing(kind, value='123456').width > 0\n"
            "print('Barcode bundle OK')\n", encoding='utf-8')
        subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--onedir',
                        '--name', 'barcode_smoke', *BARCODE_BUNDLE_ARGS,
                        '--distpath', str(root/'dist'), '--workpath', str(root/'work'),
                        '--specpath', str(root), str(source)], check=True)
        executable = root/'dist'/'barcode_smoke'/('barcode_smoke.exe' if sys.platform == 'win32' else 'barcode_smoke')
        subprocess.run([str(executable)], check=True)


if __name__ == '__main__':
    smoke_test()
