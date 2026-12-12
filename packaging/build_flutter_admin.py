"""Build the vendor Flutter application for Windows and mobile web."""
import argparse
import shutil
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
flutter = shutil.which('flutter.bat') or 'C:/flutter/bin/flutter.bat'
output = root / 'release-build' / 'flutter-admin'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--web-only', action='store_true')
args = parser.parse_args()

with tempfile.TemporaryDirectory(prefix='pos-admin-flutter-') as directory:
    stage = Path(directory) / 'frontend'
    shutil.copytree(root / 'frontend', stage,
                    ignore=shutil.ignore_patterns('build', '.dart_tool', '.git', 'ephemeral', '.plugin_symlinks'))
    subprocess.run([flutter, '--no-version-check', 'pub', 'get'], cwd=stage, check=True)
    for platform, source, target in (
        ('windows', 'build/windows/x64/runner/Release', 'admin-native'),
        ('web', 'build/web', 'admin-web'),
    ):
        if args.web_only and platform != 'web':
            continue
        subprocess.run([flutter, '--no-version-check', 'build', platform, '--release',
                        '--target', 'lib/admin_main.dart'], cwd=stage, check=True)
        shutil.copytree(stage / source, output / target, dirs_exist_ok=True)
