"""Refresh the installed vendor build kit without replacing the admin executable."""
import argparse
import json
import re
import shutil
import tempfile
from pathlib import Path

from native_release import WINDOWS_RELEASE, validate_native_release
from build_client import copy_client_source


def archive_previous_kit(kit, next_version):
    file = kit / 'VERSION.json'
    if not file.is_file():
        return
    current = json.loads(file.read_text(encoding='utf-8'))['version']
    if current == next_version or not re.fullmatch(r'\d+\.\d+\.\d+', current):
        return
    archive = kit / 'release-kits' / current
    if archive.exists():
        return
    archive.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='pos-kit-', dir=archive.parent) as directory:
        stage = Path(directory) / 'release'
        stage.mkdir()
        for name in ('backend', 'packaging'):
            (stage / name).mkdir()
            for source in (kit / name).iterdir():
                if source.is_file() and source.suffix in {'.py', '.txt', '.bat'}:
                    shutil.copy2(source, stage / name / source.name)
        for name in (WINDOWS_RELEASE, 'frontend/assets/fonts'):
            shutil.copytree(kit / name, stage / name)
        if (kit / 'client-source/lib/main.dart').is_file():
            copy_client_source(kit / 'client-source', stage / 'client-source')
        shutil.copy2(file, stage / file.name)
        try:
            stage.rename(archive)
        except PermissionError:
            # Windows can deny renaming a directory while a file scanner has
            # it open. Copy the complete staged archive in that case.
            shutil.copytree(stage, archive)


def refresh_build_kit(root, kit):
    release = validate_native_release(root)
    version_file = root / 'VERSION.json'
    version = json.loads(version_file.read_text(encoding='utf-8'))
    archive_previous_kit(kit, version['version'])
    proof = json.loads((release / 'protection.json').read_text(encoding='utf-8'))
    marker = kit / WINDOWS_RELEASE / 'kit-release.json'
    # A partial copy must not appear ready to the installer builder.
    marker.unlink(missing_ok=True)
    for folder in ('backend', 'packaging'):
        for source in (root / folder).glob('*.py'):
            if not source.name.startswith('test_') and source.name != 'demo_inventory.py':
                target = kit / folder / source.name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, target)
    launcher = 'packaging/run_migrate_legacy_cashier.bat'
    shutil.copy2(root / launcher, kit / launcher)
    shutil.copytree(release, kit / WINDOWS_RELEASE, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns('kit-release.json'))
    shutil.copytree(root / 'frontend/assets/fonts', kit / 'frontend/assets/fonts', dirs_exist_ok=True)
    copy_client_source(root / 'frontend', kit / 'client-source')
    shutil.copy2(root / 'backend/requirements.txt', kit / 'backend/requirements.txt')
    shutil.copy2(version_file, kit / 'VERSION.json')
    marker.write_text(json.dumps({
        'version': version['version'],
        'step': version['step'],
        'app_sha256': proof['app_sha256'],
    }), encoding='utf-8')
    validate_native_release(kit)
    print(f"Updated customer export kit to v{version['version']}")


if __name__ == '__main__':
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('admin_folder', type=Path)
    folder = parser.parse_args().admin_folder.resolve()
    kit = folder / 'build-kit'
    if ((root / 'dist').resolve() not in folder.parents or
            not (folder / 'POSAdmin.exe').is_file() or
            not kit.is_dir() or kit.resolve() != kit):
        parser.error('Select an existing POSAdmin folder under this project’s dist directory.')
    refresh_build_kit(root, kit)
