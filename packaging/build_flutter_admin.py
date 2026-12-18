"""Build the vendor Flutter application for Windows and mobile web."""
import argparse
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
flutter = shutil.which('flutter.bat' if os.name == 'nt' else 'flutter')
output = root / 'release-build' / 'flutter-admin'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--web-only', action='store_true')
args = parser.parse_args()
if not flutter:
    parser.error('Add Flutter to PATH before building the admin console.')

with tempfile.TemporaryDirectory(prefix='pos-admin-flutter-') as directory:
    stage = Path(directory) / 'frontend'
    shutil.copytree(root / 'frontend', stage,
                    ignore=shutil.ignore_patterns('build', '.dart_tool', '.git', 'ephemeral', '.plugin_symlinks'))
    subprocess.run([flutter, '--no-version-check', 'pub', 'get'], cwd=stage, check=True)
    for platform, source, target in (
        ('windows', 'build/windows/x64/runner/Release', 'admin-native'),
        ('web', 'build/web', 'admin-web'),
    ):
        if platform == 'windows' and (args.web_only or os.name != 'nt'):
            continue
        subprocess.run([flutter, '--no-version-check', 'build', platform, '--release',
                        '--target', 'lib/admin_main.dart'], cwd=stage, check=True)
        shutil.copytree(stage / source, output / target, dirs_exist_ok=True)
