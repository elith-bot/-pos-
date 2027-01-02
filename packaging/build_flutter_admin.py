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
parser.add_argument('--store-web-only', action='store_true')
args = parser.parse_args()
if not flutter:
    parser.error('Add Flutter to PATH before building the admin console.')

# Flutter runs Git inside its batch launcher. On managed Windows workspaces the
# SDK may be owned by Administrators, so pass a per-process safe.directory
# entry instead of changing the user's global Git configuration.
flutter_root = Path(flutter).resolve().parent.parent
flutter_env = dict(os.environ)
config_count = int(flutter_env.get('GIT_CONFIG_COUNT', '0'))
flutter_env[f'GIT_CONFIG_KEY_{config_count}'] = 'safe.directory'
flutter_env[f'GIT_CONFIG_VALUE_{config_count}'] = str(flutter_root).replace('\\', '/')
flutter_env['GIT_CONFIG_COUNT'] = str(config_count + 1)

def run_flutter(*arguments):
    subprocess.run([flutter, '--no-version-check', *arguments], cwd=stage, check=True, env=flutter_env)

with tempfile.TemporaryDirectory(prefix='pos-admin-flutter-') as directory:
    stage = Path(directory) / 'frontend'
    shutil.copytree(root / 'frontend', stage,
                    ignore=shutil.ignore_patterns('build', '.dart_tool', '.git', 'ephemeral', '.plugin_symlinks'))
    run_flutter('pub', 'get')
    if not args.store_web_only:
        for platform, source, target in (
            ('windows', 'build/windows/x64/runner/Release', 'admin-native'),
            ('web', 'build/web', 'admin-web'),
        ):
            if platform == 'windows' and (args.web_only or os.name != 'nt'):
                continue
            run_flutter('build', platform, '--release', '--target', 'lib/admin_main.dart')
            shutil.copytree(stage / source, output / target, dirs_exist_ok=True)
            if platform == 'web':
                # The cloud portal hosts the same Flutter admin source under /admin/ui/.
                run_flutter('build', 'web', '--release', '--target', 'lib/admin_main.dart',
                            '--base-href', '/admin/ui/', '--output', str(stage / 'cloud-admin-web'))
                shutil.copytree(stage / 'cloud-admin-web', output / 'cloud-admin-web', dirs_exist_ok=True)
    # Store POS uses one static bundle; the server derives the API tenant
    # from /<account>/<store>/pos and mounts the matching isolated backend.
    run_flutter('build', 'web', '--release', '--target', 'lib/main.dart',
                '--base-href', '/pos-assets/', '--output', str(stage / 'store-pos-web'))
    shutil.copytree(stage / 'store-pos-web', output / 'store-pos-web', dirs_exist_ok=True)
