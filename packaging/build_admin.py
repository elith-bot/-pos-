"""Bundle the Flutter desktop window and its vendor-only Python bridge."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from native_release import validate_native_release
from refresh_build_kit import refresh_build_kit

root = Path(__file__).resolve().parents[1]
release = json.loads((root / 'VERSION.json').read_text(encoding='utf-8'))
release_name = f"moon-v{release['version']}-step-{release['step']:03d}-{release['slug']}"
executable_name = f"moon-admin-v{release['version']}-step-{release['step']:03d}"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output-root', type=Path, default=root / 'dist' / release_name)
parser.add_argument('--name', default=executable_name)
args = parser.parse_args()
if not args.name or Path(args.name).name != args.name:
    parser.error('Enter a plain folder and executable name.')

validate_native_release(root)
assets = root / 'release-build' / 'flutter-admin'
for name in ('admin-native/starter_app.exe', 'admin-web/index.html'):
    if not (assets / name).is_file():
        parser.error('Build the Flutter admin first with packaging/build_flutter_admin.py.')

env = dict(os.environ, PYTHONPATH=os.pathsep.join(str(root / name) for name in ('backend', 'admin_console')))
output = args.output_root.resolve() / args.name
with tempfile.TemporaryDirectory(prefix='admin-collection-', dir=root / 'release-build') as staging:
    stage = Path(staging)
    subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--onedir', '--windowed',
        '--name', args.name, '--distpath', str(stage / 'dist'), '--workpath', str(stage / 'work'),
        '--specpath', str(stage), '--paths', str(root / 'backend'), '--paths', str(root / 'packaging'),
        '--paths', str(root / 'admin_console'),
        '--add-data', str(assets / 'admin-native') + ';admin-native',
        '--add-data', str(assets / 'admin-web') + ';admin-web',
        str(root / 'admin_console' / 'flutter_bridge.py')], check=True, env=env, cwd=root)
    # Overlay a staged build so the existing build kit, exports and runtime files survive.
    shutil.copytree(stage / 'dist' / args.name, output, dirs_exist_ok=True)
refresh_build_kit(root, output / 'build-kit')
