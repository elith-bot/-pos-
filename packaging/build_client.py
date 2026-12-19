"""Build a cashier client that connects to an already running POS backend."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
import zipfile

CLIENT_FORMATS = {
    'web': '.zip', 'android': '.apk', 'macos': '.zip', 'linux': '.zip', 'ios': '.ipa',
}
PLATFORMS = ('windows', *CLIENT_FORMATS)


def source_for(kit):
    return kit / ('frontend' if (kit / 'frontend/lib/main.dart').is_file() else 'client-source')


def copy_client_source(source, destination):
    destination.mkdir(parents=True, exist_ok=True)
    for name in ('pubspec.yaml', 'pubspec.lock'):
        shutil.copy2(source / name, destination / name)
    ignore = shutil.ignore_patterns(
        'build', '.dart_tool', '.git', '.gradle', 'ephemeral', '.plugin_symlinks',
        'local.properties', 'key.properties', 'Pods', '*.keystore', '*.jks', '*.p12',
        '*.mobileprovision', '.env*', '.DS_Store', 'xcuserdata',
    )
    for name in ('lib', 'assets', 'web', 'android', 'ios', 'macos', 'linux'):
        if (source / name).is_dir():
            shutil.copytree(source / name, destination / name, dirs_exist_ok=True, ignore=ignore)


def flutter_command():
    return shutil.which('flutter.bat' if sys.platform == 'win32' else 'flutter')


def unavailable(kit, platform):
    if platform == 'windows':
        return None if sys.platform == 'win32' else 'يتطلب جهاز بناء Windows.'
    if not (source_for(kit) / 'lib/main.dart').is_file():
        return 'مصدر الواجهة غير موجود لهذا الإصدار.'
    if not flutter_command():
        return 'ثبّت Flutter على جهاز البناء وأضفه إلى PATH.'
    if platform in ('macos', 'ios') and (sys.platform != 'darwin' or not shutil.which('xcodebuild')):
        return 'يتطلب جهاز macOS مثبت عليه Xcode.'
    if platform == 'linux' and not sys.platform.startswith('linux'):
        return 'يتطلب جهاز بناء Linux.'
    if platform == 'android':
        home = Path.home()
        candidates = [os.environ.get('ANDROID_HOME'), os.environ.get('ANDROID_SDK_ROOT'),
                      str(home / 'Android/Sdk'), str(home / 'Library/Android/sdk')]
        if os.environ.get('LOCALAPPDATA'):
            candidates.append(str(Path(os.environ['LOCALAPPDATA']) / 'Android/Sdk'))
        if not any(path and (Path(path) / 'platforms').is_dir() for path in candidates):
            return 'يتطلب Android SDK على جهاز البناء.'
    return None


def validate_server_url(value, platforms):
    if not set(platforms).intersection(CLIENT_FORMATS):
        return ''
    if not isinstance(value, str) or len(value) > 512:
        raise ValueError('عنوان باك إند الكاشير غير صالح.')
    value = value.strip().rstrip('/')
    if not value and set(platforms).intersection(CLIENT_FORMATS) == {'web'}:
        return ''
    try:
        parts = urlsplit(value)
        authority = r'(?:\[[0-9a-fA-F:.]+\]|[A-Za-z0-9][A-Za-z0-9.-]*)(?::[0-9]+)?'
        if (parts.scheme not in ('http', 'https') or not re.fullmatch(authority, parts.netloc)
                or parts.query or parts.fragment or parts.path or any(c.isspace() for c in value)
                or parts.port == 0):
            raise ValueError
    except ValueError:
        raise ValueError('أدخل أصل باك إند الكاشير، مثل http://192.168.1.10:5000.') from None
    if 'ios' in platforms and parts.scheme != 'https':
        raise ValueError('نسخة iOS تحتاج عنوان HTTPS صالحاً.')
    return f'{parts.scheme}://{parts.netloc}'


def build(kit, platform, server_url, output):
    if reason := unavailable(kit, platform):
        raise ValueError(reason)
    server_url = validate_server_url(server_url, [platform])
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='pos-client-') as temp:
        project = Path(temp) / 'frontend'
        copy_client_source(source_for(kit), project)
        if platform == 'android' and server_url.startswith('http://'):
            manifest = project / 'android/app/src/main/AndroidManifest.xml'
            manifest.write_text(manifest.read_text(encoding='utf-8').replace(
                '<application', '<application android:usesCleartextTraffic="true"', 1), encoding='utf-8')
        flutter = flutter_command()
        subprocess.run([flutter, 'pub', 'get'], cwd=project, check=True)
        print('POS_EXPORT_STEP 2', flush=True)
        command = {'android': 'apk', 'ios': 'ipa'}.get(platform, platform)
        flags = ['--no-web-resources-cdn'] if platform == 'web' else []
        subprocess.run([flutter, 'build', command, '--release', *flags,
                        '--dart-define=POS_CLIENT_EXPORT=true',
                        f'--dart-define=POS_SERVER_URL={server_url}'], cwd=project, check=True)
        print('POS_EXPORT_STEP 3', flush=True)
        target = project / 'build'
        name = f'MoonPOS-{platform}' + ('-test' if platform == 'android' else '')
        result = output / (name + CLIENT_FORMATS[platform])
        print('POS_EXPORT_STEP 4', flush=True)
        if platform == 'android':
            shutil.copyfile(target / 'app/outputs/flutter-apk/app-release.apk', result)
        elif platform == 'ios':
            files = list((target / 'ios/ipa').glob('*.ipa'))
            if len(files) != 1:
                raise ValueError('لم يتم العثور على ملف iOS الموقّع.')
            shutil.copyfile(files[0], result)
        elif platform == 'macos':
            files = list((target / 'macos/Build/Products/Release').glob('*.app'))
            if len(files) != 1:
                raise ValueError('لم يتم العثور على تطبيق macOS.')
            subprocess.run(['ditto', '-c', '-k', '--sequesterRsrc', '--keepParent',
                            str(files[0]), str(result)], check=True)
        else:
            if platform == 'web':
                bundle = target / 'web'
                if not (bundle / 'index.html').is_file():
                    raise ValueError('ملفات الويب غير مكتملة.')
                (bundle / 'README.txt').write_text(
                    'Serve this directory over HTTP(S) at the site root.\n'
                    + (f'Cashier backend: {server_url}\n' if server_url else
                       'Proxy /api/ to the cashier backend on the same origin.\n'), encoding='utf-8')
            else:
                bundles = list((target / 'linux').glob('*/release/bundle'))
                if len(bundles) != 1:
                    raise ValueError('لم يتم العثور على تطبيق Linux.')
                bundle = bundles[0]
            shutil.make_archive(str(result.with_suffix('')), 'zip', bundle)
        if not zipfile.is_zipfile(result):
            raise ValueError('ملف التصدير الناتج غير صالح.')
        return result


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    sys.stderr.reconfigure(encoding='utf-8', errors='replace')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=CLIENT_FORMATS)
    parser.add_argument('output', type=Path)
    parser.add_argument('--server-url', default='')
    args = parser.parse_args()
    print(build(Path(__file__).resolve().parents[1], args.platform, args.server_url, args.output))
