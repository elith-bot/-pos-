"""Validate that the packaged Windows UI belongs to the source being exported."""
import hashlib
import json


WINDOWS_RELEASE = 'frontend/build/windows/x64/runner/Release'


def frontend_fingerprint(frontend):
    files = [frontend / name for name in ('pubspec.yaml', 'pubspec.lock')]
    for directory in ('lib', 'assets', 'windows'):
        files.extend(path for path in (frontend / directory).rglob('*')
                     if path.is_file() and 'ephemeral' not in path.relative_to(frontend).parts)
    digest = hashlib.sha256()
    for path in sorted(files):
        digest.update(path.relative_to(frontend).as_posix().encode('utf-8') + b'\0')
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def validate_native_release(root):
    release = root / WINDOWS_RELEASE
    try:
        proof = json.loads((release / 'protection.json').read_text(encoding='utf-8'))
        payload = hashlib.sha256((release / 'data' / 'app.so').read_bytes()).hexdigest()
    except (OSError, ValueError) as error:
        raise RuntimeError('واجهة Windows الحالية غير جاهزة. أعد بناءها بواسطة packaging/build_native.py.') from error
    if not (release / 'starter_app.exe').is_file() or proof.get('obfuscated') is not True or proof.get('app_sha256') != payload:
        raise RuntimeError('ملفات واجهة Windows لا تطابق البناء. أعد بناء واجهة Windows قبل التصدير.')
    fingerprint = proof.get('frontend_sha256')
    if not fingerprint:
        raise RuntimeError('بناء واجهة Windows قديم. أعد بناء الواجهة وحدّث حزمة تصدير الأدمن.')
    if (root / 'frontend' / 'lib').is_dir():
        if fingerprint != frontend_fingerprint(root / 'frontend'):
            raise RuntimeError('تغيّر كود الواجهة منذ آخر بناء. شغّل packaging/build_native.py قبل التصدير.')
    else:
        version = json.loads((root / 'VERSION.json').read_text(encoding='utf-8'))
        try:
            kit = json.loads((release / 'kit-release.json').read_text(encoding='utf-8'))
        except (OSError, ValueError) as error:
            raise RuntimeError('حزمة تصدير الأدمن تحتاج إلى تحديث.') from error
        if kit != {'version': version['version'], 'step': version['step'], 'app_sha256': payload}:
            raise RuntimeError('واجهة Windows لا تطابق إصدار حزمة الأدمن. حدّث الحزمة قبل التصدير.')
        # When the admin kit lives inside a source checkout, detect a kit
        # that is internally valid but still belongs to an older checkout.
        for parent in root.parents:
            if not (parent / '.git').exists() or not (parent / 'frontend/lib').is_dir():
                continue
            current = json.loads((parent / 'VERSION.json').read_text(encoding='utf-8'))
            if (current['version'], current['step']) != (version['version'], version['step']):
                raise RuntimeError('حزمة الأدمن أقدم من إصدار المشروع الحالي. حدّث build-kit قبل التصدير.')
            if fingerprint != frontend_fingerprint(parent / 'frontend'):
                raise RuntimeError('تغيّرت الواجهة في المشروع. أعد بناء Windows وحدّث build-kit قبل التصدير.')
            break
    return release
