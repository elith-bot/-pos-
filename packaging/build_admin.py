"""Build only the vendor desktop tool, with no private keys or customer files."""
import os
import argparse
import json
from pathlib import Path
import subprocess
import shutil
import sys
from native_release import validate_native_release
from refresh_build_kit import refresh_build_kit

root = Path(__file__).resolve().parents[1]
release = json.loads((root / 'VERSION.json').read_text(encoding='utf-8'))
release_name = f"moon-v{release['version']}-step-{release['step']:03d}-{release['slug']}"
executable_name = f"moon-admin-v{release['version']}-step-{release['step']:03d}"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output-root', type=Path, default=root / 'dist' / release_name)
parser.add_argument('--name', default=executable_name,
                    help='Name of the onedir application folder and executable.')
args = parser.parse_args()
output_root = args.output_root.resolve()
app_name = args.name
if not app_name or Path(app_name).name != app_name:
    raise ValueError('اسم مجلد الأدمن غير صالح.')
validate_native_release(root)

# A normal refresh must not discard customer exports embedded in the active
# vendor folder.  Stage them outside the PyInstaller target first, then restore
# them once the fresh build kit has been installed.
app_folder = output_root / app_name
staging = output_root / ('.' + app_name + '-customer-exports-staging')
customer_exports = app_folder / 'build-kit' / 'dist' / 'customers'
if staging.exists():
    shutil.rmtree(staging)
if customer_exports.is_dir():
    shutil.copytree(customer_exports, staging)
env = dict(os.environ)
# PyInstaller imports its own ``pefile`` package.  Do not add the release
# tooling directory here because its compatibility copy has the same name and
# could shadow PyInstaller's dependency during the build.
env['PYTHONPATH'] = os.pathsep.join([str(root / 'backend'), str(root / 'admin_console')])
subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--onedir', '--windowed', '--hidden-import=tkinter', '--add-data', "C:\\Users\\Mac-x77\\AppData\\Local\\Programs\\Python\\Python312\\tcl\\tcl8.6;tk", '--add-data', "C:\\Users\\Mac-x77\\AppData\\Local\\Programs\\Python\\Python312\\tcl\\tk8.6;tk",
    '--name', app_name, '--distpath', str(output_root), '--workpath', str(root / 'release-build' / 'admin'),
    '--specpath', str(root / 'release-build'), '--paths', str(root / 'backend'), '--paths', str(root / 'admin_console'),
    str(root / 'admin_console' / 'app.py')], check=True, env=env, cwd=root)

# Build kit belongs only to the vendor package. Allowlist source; never copy .env,
# business databases, exports, signing keys or the administrator's customer records.
kit = output_root / app_name / 'build-kit'
refresh_build_kit(root, kit)
if staging.is_dir():
    shutil.copytree(staging, kit / 'dist' / 'customers', dirs_exist_ok=True)
    shutil.rmtree(staging)
