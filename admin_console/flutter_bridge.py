"""Vendor Flutter console and authenticated bridge to the Windows build tools."""
import argparse
from base64 import b64encode
from getpass import getpass
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from contextlib import closing, ExitStack
from urllib.error import URLError

from flask import Flask, jsonify, redirect, request, send_from_directory, session, url_for
from cryptography.hazmat.primitives import serialization
from itsdangerous import BadSignature, URLSafeTimedSerializer
from waitress import create_server
from werkzeug.security import check_password_hash, generate_password_hash

FROZEN = getattr(sys, 'frozen', False)
ROOT = Path(sys.executable).resolve().parent / 'build-kit' if FROZEN else Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'backend'))
sys.path.insert(0, str(ROOT / 'packaging'))
from activation_transport import relay_call, relay_url
from build_client import CLIENT_FORMATS, PLATFORMS, unavailable, validate_server_url
from distribution_names import application_name
from key_store import managed_key
from lan_service import LocalRequests, serve_local
from license_protocol import check_binding, parse_request, public_pem, sign, verify
from native_release import validate_native_release
from role_access import BUILTINS, CAPABILITIES, DEFAULTS, GROUPS
from service import create_edition, issue_license, validate_roles
from system_settings import PRESETS, TAB_LABELS, preset, validate_settings


def web_credentials(data, replace=False):
    with closing(sqlite3.connect(data / 'admin-login.sqlite3')) as db, db:
        db.execute('''CREATE TABLE IF NOT EXISTS admin_login
            (id INTEGER PRIMARY KEY CHECK(id = 1), username TEXT NOT NULL, password_hash TEXT NOT NULL)''')
        saved = db.execute('SELECT username, password_hash FROM admin_login WHERE id = 1').fetchone()
        if saved and not replace:
            return saved
        if not sys.stdin.isatty():
            raise RuntimeError('Run local web setup from an interactive terminal.')
        username = input('Admin username: ').strip()
        password = getpass('Admin password (at least 12 characters): ')
        if not 1 <= len(username) <= 100 or not 12 <= len(password) <= 256:
            raise ValueError('Enter a username and a password of 12 to 256 characters.')
        if password != getpass('Confirm admin password: '):
            raise ValueError('Passwords do not match.')
        saved = (username, generate_password_hash(password))
        db.execute('INSERT OR REPLACE INTO admin_login VALUES (1, ?, ?)', saved)
        return saved


def follow_build_log(path, done, progress):
    with path.open(encoding='utf-8', errors='replace') as log:
        pending = ''
        while True:
            finished = done.is_set()
            pending += log.read()
            lines = pending.split('\n')
            pending = lines.pop()
            if finished and pending:
                lines.append(pending)
            for line in lines:
                if marker := re.fullmatch(r'POS_EXPORT_STEP ([1-4])', line):
                    progress(int(marker[1]))
                elif sys.stdout is not None:
                    try:
                        print(line, flush=True)
                    except UnicodeEncodeError:
                        print(line.encode('ascii', 'replace').decode(), flush=True)
            if finished:
                break
            done.wait(0.2)


def create_bridge(root, data, token, web_root=None, key_provider=None, *,
                  download_exports=False, request_relay=relay_call, relay_settings=None,
                  credentials=None):
    data.mkdir(parents=True, exist_ok=True)
    editions = data / 'editions'
    editions.mkdir(exist_ok=True)
    database = data / 'customer-catalog.sqlite3'
    log = data / 'last-flutter-build.log'
    with closing(sqlite3.connect(database)) as db, db:
        db.execute('''CREATE TABLE IF NOT EXISTS customers
            (id TEXT PRIMARY KEY, profile TEXT NOT NULL, archived INTEGER NOT NULL DEFAULT 0)''')
        db.execute('''CREATE TABLE IF NOT EXISTS customer_exports
            (id TEXT PRIMARY KEY, customer_id TEXT NOT NULL, version TEXT, filename TEXT NOT NULL,
             local_path TEXT, created_at INTEGER NOT NULL, platform TEXT NOT NULL DEFAULT 'windows')''')
        if not any(column[1] == 'platform' for column in db.execute('PRAGMA table_info(customer_exports)')):
            db.execute("ALTER TABLE customer_exports ADD COLUMN platform TEXT NOT NULL DEFAULT 'windows'")
        if download_exports and log.is_file():
            previous_log = log.read_text(encoding='utf-8', errors='replace')
            editions_in_log = set(re.findall(r'[\\/]release-build[\\/]([a-f0-9]{32})-[a-f0-9]{8}[\\/]', previous_log))
            exports_in_log = set(re.findall(r'[\\/]exports[\\/]([a-f0-9]{32})[\\/]', previous_log))
            if len(editions_in_log) == len(exports_in_log) == 1:
                customer_id, previous_id = next(iter(editions_in_log)), next(iter(exports_in_log))
                if (editions / customer_id / 'deployment.pos').is_file():
                    saved_files = list((data / 'exports' / previous_id).glob('*-Setup.exe'))
                    if len(saved_files) == 1 and saved_files[0].is_file():
                        saved = saved_files[0]
                        db.execute('''INSERT OR IGNORE INTO customer_exports
                                   (id, customer_id, version, filename, local_path, created_at) VALUES (?, ?, ?, ?, ?, ?)''',
                                   (previous_id, customer_id, None, saved.name, None, int(saved.stat().st_mtime)))
    app = Flask(__name__)
    app.config.update(MAX_CONTENT_LENGTH=150000, SECRET_KEY=token,
                      SESSION_COOKIE_NAME='pos_admin_session', SESSION_COOKIE_HTTPONLY=True,
                      SESSION_COOKIE_PATH='/admin-api', SESSION_COOKIE_SAMESITE='Strict',
                      PERMANENT_SESSION_LIFETIME=12 * 3600)
    download_grant = URLSafeTimedSerializer(token, salt='pos-admin-export')
    download_cookie = 'pos_installer'
    download_expiry = 300
    build_lock = threading.Lock()
    export_jobs = {}
    jobs_lock = threading.Lock()
    sign_lock = threading.Lock()
    key_provider = key_provider or (lambda: managed_key(data))
    online_url, relay_token = relay_settings or (
        os.environ.get('POS_RELAY_URL', ''), os.environ.get('POS_RELAY_TOKEN', ''))
    default_roles = [dict(id=k, name=v, permissions=sorted(DEFAULTS[k] & set(CAPABILITIES)))
                     for k, v in BUILTINS.items()]

    def payload(folder, key=None):
        pem = public_pem(key) if key else (folder / 'license-public.pem').read_bytes()
        edition = verify((folder / 'deployment.pos').read_text(encoding='utf-8'), pem, 'deployment')
        if edition['edition_id'] != folder.name:
            raise ValueError('هوية النسخة لا تطابق ملفها.')
        return edition

    def folder_for(identity):
        if not re.fullmatch(r'[a-f0-9]{32}', identity):
            raise ValueError('معرّف الزبون غير صالح.')
        return editions / identity

    def release_catalog():
        candidates = [root]
        archives = root / 'release-kits'
        if archives.is_dir():
            candidates.extend(archives.iterdir())
        catalog = {}
        for candidate in candidates:
            try:
                version = json.loads((candidate / 'VERSION.json').read_text(encoding='utf-8'))['version']
                if re.fullmatch(r'\d+\.\d+\.\d+', version):
                    catalog.setdefault(version, candidate)
            except (OSError, ValueError, KeyError):
                continue
        return dict(sorted(catalog.items(), key=lambda entry: tuple(map(int, entry[0].split('.'))), reverse=True))

    def profile_from(data):
        fields = ('name', 'customer_name', 'phone', 'address', 'notes', 'email', 'subscription')
        profile = {field: str(data.get(field, '')).strip() for field in fields}
        if not profile['name'] or not profile['customer_name'] or any(len(v) > 2000 for v in profile.values()):
            raise ValueError('اسم الزبون والنشاط مطلوبان. تحقق من طول الحقول.')
        return profile

    def set_profile(identity, profile):
        with closing(sqlite3.connect(database)) as db, db:
            db.execute('INSERT INTO customers(id,profile) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET profile=excluded.profile',
                       (identity, json.dumps(profile, ensure_ascii=False)))

    def public_customer(profile):
        return {field: profile.get(field, '') for field in ('name', 'customer_name', 'phone', 'address')} | {'notes': ''}

    def activity_settings(info, profile, previous=None):
        previous = previous or (preset('supermarket') | {'session_hours': 24})
        mode = info.get('preset', previous['business_type'])
        if not isinstance(mode, str) or mode not in PRESETS:
            raise ValueError('نوع النشاط غير صالح.')
        settings = preset(mode)
        saved_tabs = previous['tabs'] if mode == previous['business_type'] else settings['tabs']
        tabs = info.get('tabs', saved_tabs)
        if not isinstance(tabs, dict):
            raise ValueError('إعدادات التبويبات غير صالحة.')
        hours = info.get('session_hours', previous['session_hours'])
        if isinstance(hours, str) and re.fullmatch(r'[0-9]{1,2}', hours.strip()):
            hours = int(hours)
        settings.update(business_name=profile['name'], business_phone=profile['phone'],
                        business_address=profile['address'], tabs=settings['tabs'] | tabs,
                        kitchen_enabled=info.get('kitchen_enabled', previous.get('kitchen_enabled', settings['kitchen_enabled'])
                                                 if mode == previous['business_type'] else settings['kitchen_enabled']),
                        session_hours=hours, branding=info.get('branding', previous.get('branding', {})))
        return validate_settings(settings)

    def active_profile(identity):
        with closing(sqlite3.connect(database)) as db:
            row = db.execute('SELECT profile, archived FROM customers WHERE id=?', (identity,)).fetchone()
        if row is not None and row[1]:
            raise ValueError('هذا الزبون مؤرشف.')
        return json.loads(row[0]) if row else payload(folder_for(identity))['customer']

    local = LocalRequests(active_profile)
    app.extensions['local_activation'] = local
    app.extensions['local_signing_key'] = key_provider
    app.config['LAN_ACTIVATION_ACTIVE'] = False

    def edition_relay(edition, action, body):
        config = edition.get('activation_relay')
        if not relay_token or not config:
            raise ValueError('خدمة التفعيل غير مهيأة لهذه النسخة.')
        return request_relay(config['url'], '/v1/admin/' + action, body, relay_token)

    @app.get('/admin-api/login-mode')
    def login_mode():
        return jsonify(password_login=credentials is not None, signed_in=bool(session.get('admin')))

    if credentials is not None:
        login_attempts = {}
        login_lock = threading.Lock()
        username, password_hash = credentials

        @app.post('/admin-api/login')
        def login():
            info = request.get_json(silent=True)
            if not isinstance(info, dict):
                return jsonify(message='أدخل اسم المستخدم وكلمة المرور.'), 400
            name, password = info.get('username'), info.get('password')
            if not (isinstance(name, str) and isinstance(password, str) and
                    1 <= len(name.strip()) <= 100 and 1 <= len(password) <= 256):
                return jsonify(message='أدخل اسم المستخدم وكلمة المرور.'), 400
            address = request.remote_addr
            with login_lock:
                now = time.monotonic()
                for expired in [ip for ip, (_, until) in login_attempts.items() if now >= until]:
                    del login_attempts[expired]
                count, until = login_attempts.get(address, (0, now + 60))
                if count >= 8:
                    return jsonify(message='محاولات دخول كثيرة. جرّب بعد دقيقة.'), 429
                login_attempts[address] = (count + 1, until)
            valid_password = check_password_hash(password_hash, password)
            if not valid_password or not hmac.compare_digest(name.strip().encode(), username.encode()):
                return jsonify(message='اسم المستخدم أو كلمة المرور غير صحيحة.'), 401
            with login_lock:
                login_attempts.pop(address, None)
            session.clear()
            session['admin'] = True
            return jsonify(ok=True)

        @app.post('/admin-api/logout')
        def logout():
            session.clear()
            return jsonify(ok=True)

    @app.before_request
    def protect():
        if request.path.startswith('/admin-api/') and request.endpoint not in ('login_mode', 'login'):
            if credentials is not None:
                if not session.get('admin'):
                    return jsonify(message='سجّل الدخول إلى لوحة الأدمن.'), 401
                if request.method not in ('GET', 'HEAD') and not request.is_json:
                    return jsonify(message='صيغة الطلب غير صالحة.'), 415
                return None
            auth = request.headers.get('Authorization', '')
            if (download_exports and request.endpoint == 'download_export' and
                    request.method == 'POST' and not auth):
                auth = 'Bearer ' + request.form.get('download_token', '')
            if (download_exports and request.endpoint == 'download_export' and
                    request.method in ('GET', 'HEAD') and not auth):
                grant = request.cookies.get(download_cookie)
                if grant:
                    try:
                        if download_grant.loads(grant, max_age=download_expiry) == request.view_args['export_id']:
                            return None
                    except BadSignature:
                        pass
            if not hmac.compare_digest(auth.encode(), ('Bearer ' + token).encode()):
                return jsonify(message='رمز دخول لوحة الأدمن غير صالح.'), 401

    @app.after_request
    def headers(response):
        response.headers['Cache-Control'] = 'no-store'
        response.headers['X-Content-Type-Options'] = 'nosniff'
        return response

    @app.errorhandler(ValueError)
    @app.errorhandler(OSError)
    @app.errorhandler(URLError)
    def failure(error):
        return jsonify(message=str(error)), 400

    @app.get('/admin-api/customers')
    def list_customers():
        with closing(sqlite3.connect(database)) as db:
            stored = {r[0]: (json.loads(r[1]), r[2]) for r in db.execute('SELECT id,profile,archived FROM customers')}
        result = []
        for folder in editions.iterdir():
            if not folder.is_dir() or not re.fullmatch(r'[a-f0-9]{32}', folder.name):
                continue
            try:
                edition = payload(folder)
            except (OSError, ValueError):
                continue
            profile, archived = stored.get(folder.name, (edition['customer'], 0))
            result.append(dict(id=folder.name, profile=profile, archived=bool(archived),
                               owner_name=edition['owner']['name'], owner_phone=edition['owner']['phone'],
                               vendor_name=edition.get('vendor_name', ''),
                               settings=profile.get('settings', edition['settings']),
                               roles=profile.get('roles', edition.get('roles', default_roles)),
                               online=bool(edition.get('activation_relay')), topology=edition.get('topology')))
        return jsonify(customers=result, versions=list(release_catalog()), presets=list(PRESETS),
                       activity=dict(presets=[dict(id=k, label=v, tabs=preset(k)['tabs'], kitchen_enabled=k == 'restaurant') for k, v in PRESETS.items()],
                                     tabs=[dict(id=k, label=v) for k, v in TAB_LABELS.items()],
                                     role_groups=[dict(label=k, permissions=v) for k, v in GROUPS.items()],
                                     roles=default_roles),
                       online=bool(online_url and relay_token), customer_exports=True,
                       export_platforms={version: {platform: unavailable(kit, platform) for platform in PLATFORMS}
                                         for version, kit in release_catalog().items()})

    @app.get('/admin-api/customers/<identity>/exports')
    def customer_exports(identity):
        folder_for(identity)
        with closing(sqlite3.connect(database)) as db:
            rows = db.execute('''SELECT id, version, filename, local_path, created_at, platform FROM customer_exports
                WHERE customer_id = ? AND (local_path IS NULL) = ?
                ORDER BY created_at DESC, rowid DESC''', (identity, download_exports)).fetchall()
        with jobs_lock:
            job = export_jobs.get(identity, {}).copy()
            if 'targets' in job:
                job['targets'] = [entry.copy() for entry in job['targets']]
        return jsonify(exports=[dict(download_id=None if path else export_id, version=version,
                                     filename=filename, file=path, created_at=created, platform=platform)
                                for export_id, version, filename, path, created, platform in rows], job=job)

    @app.post('/admin-api/customers')
    def create_customer():
        info = request.get_json() or {}
        profile = profile_from(info)
        settings = activity_settings(info, profile)
        roles = info.get('roles', default_roles)
        wants_online = info.get('online') is True
        if wants_online and not (online_url and relay_token):
            raise ValueError('اضبط عنوان خدمة HTTPS ورمزها قبل إنشاء نسخة أونلاين.')
        with sign_lock:
            key = key_provider()
            folder = create_edition(editions, key, public_customer(profile),
                dict(name=info.get('owner_name', ''), phone=info.get('owner_phone', ''), password=info.get('password', '')),
                settings, roles, vendor_name=info.get('vendor_name', ''), topology=info.get('topology'),
                online_url=online_url if wants_online else None)
        set_profile(folder.name, profile)
        return jsonify(id=folder.name), 201

    @app.put('/admin-api/customers/<identity>')
    def update_customer(identity):
        previous = active_profile(identity)
        edition = payload(folder_for(identity))
        info = request.get_json() or {}
        profile = profile_from(info)
        profile['settings'] = activity_settings(info, profile, previous.get('settings', edition['settings']))
        profile['roles'] = validate_roles(info.get('roles', previous.get('roles', edition.get('roles', default_roles))))
        set_profile(identity, profile)
        return jsonify(ok=True)

    @app.post('/admin-api/key-backup')
    def key_backup():
        password = (request.get_json() or {}).get('password', '')
        if not isinstance(password, str) or not 12 <= len(password) <= 1024:
            raise ValueError('كلمة مرور النسخة الاحتياطية يجب أن تكون من 12 إلى 1024 حرفاً.')
        with sign_lock:
            encrypted = key_provider().private_bytes(
                serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                serialization.BestAvailableEncryption(password.encode('utf-8')))
        return jsonify(pem=encrypted.decode('ascii'))

    @app.post('/admin-api/customers/<identity>/archive')
    def archive_customer(identity):
        edition = payload(folder_for(identity))
        archived = bool((request.get_json() or {}).get('archived'))
        with closing(sqlite3.connect(database)) as db, db:
            db.execute('INSERT INTO customers VALUES (?,?,?) ON CONFLICT(id) DO UPDATE SET archived=excluded.archived',
                       (identity, json.dumps(edition['customer'], ensure_ascii=False), int(archived)))
        return jsonify(ok=True)

    def run_logged_build(command, kit, build_log, progress, timeout):
        progress(1)
        with build_log.open('w', encoding='utf-8') as output:
            done = threading.Event()
            watcher = threading.Thread(target=follow_build_log, args=(build_log, done, progress), daemon=True)
            watcher.start()
            try:
                return subprocess.run(command, cwd=kit, stdout=output, stderr=subprocess.STDOUT,
                                      env=dict(os.environ, PYTHONIOENCODING='utf-8:replace'),
                                      creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0),
                                      timeout=timeout, check=False)
            finally:
                done.set()
                watcher.join()

    def build_export(folder, profile, catalog, version, progress):
        identity = folder.name
        try:
            with sign_lock:
                key = key_provider()
                edition = payload(folder, key)
                upgrade_online = (not edition.get('activation_relay') and online_url and relay_token
                                  and catalog[version] == root)
                if upgrade_online:
                    edition['activation_relay'] = {'url': relay_url(online_url),
                                                   'secret': secrets.token_urlsafe(32)}
                if edition.get('activation_relay') and catalog[version] != root:
                    raise ValueError('اختر الإصدار الحالي للنسخة المهيأة للتفعيل أونلاين.')
                if edition.get('activation_relay'):
                    config = edition['activation_relay']
                    edition_relay(edition, 'register', dict(edition=identity,
                        secret_hash=hashlib.sha256(config['secret'].encode()).hexdigest()))
                    if upgrade_online:
                        updated = folder / 'deployment.pos.tmp'
                        updated.write_text(sign(edition, key), encoding='utf-8')
                        updated.replace(folder / 'deployment.pos')
                # Updating descriptive details leaves the installer name and identity stable.
                customer = public_customer(dict(profile, name=edition['customer']['name']))
                manifest = dict(edition, customer=customer,
                                settings=profile.get('settings', edition['settings']),
                                roles=profile.get('roles', edition.get('roles', default_roles)))
                if tuple(map(int, version.split('.'))) < (1, 25, 0):
                    settings = {k: v for k, v in manifest['settings'].items() if k != 'kitchen_enabled'}
                    settings['tabs'] = {k: v for k, v in settings['tabs'].items() if k != 'inventory'}
                    manifest['settings'] = settings
                    manifest['roles'] = [dict(role, permissions=[p for p in role['permissions']
                        if not p.startswith(('inventory.', 'kitchen.'))]) for role in manifest['roles']]
            python = shutil.which('python') if FROZEN else sys.executable
            if not python:
                raise ValueError('يلزم Python وأدوات البناء على جهاز التصدير.')
            with tempfile.TemporaryDirectory(prefix='pos-edition-') as work:
                work = Path(work)
                (work / 'deployment.pos').write_text(sign(manifest, key), encoding='utf-8')
                (work / 'license-public.pem').write_bytes(public_pem(key))
                kit = catalog[version]
                if kit != root:
                    shutil.copytree(kit, work / 'release')
                    kit = work / 'release'
                else:
                    validate_native_release(root)
                name = application_name(manifest)
                export_id = uuid.uuid4().hex
                export_dir = (data / 'exports' / export_id if download_exports else
                              root / 'dist' / 'customers' / name / version / export_id[:12])
                command = [python, str(kit / 'packaging/build_customer.py'), str(work)]
                if kit == root:
                    command.extend(['--output-dir', str(export_dir)])
                built = run_logged_build(command, kit, log, progress, 20 * 60 if download_exports else None)
                if built.returncode:
                    raise ValueError('تعذر بناء ملف التنصيب. راجع سجل البناء على جهاز الأدمن.')
                result = export_dir / (name + '-Setup.exe')
                if kit != root:
                    installer = kit / 'dist' / 'customers' / name / result.name
                    export_dir.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(installer, result)
                if not result.is_file():
                    raise ValueError('لم يتم العثور على ملف التنصيب الناتج.')
                with result.open('rb') as binary:
                    if binary.read(2) != b'MZ' or result.stat().st_size <= 2:
                        raise ValueError('ملف التنصيب غير مكتمل.')
                with closing(sqlite3.connect(database)) as db, db:
                    db.execute('''INSERT INTO customer_exports
                               (id, customer_id, version, filename, local_path, created_at) VALUES (?, ?, ?, ?, ?, ?)''',
                               (export_id, identity, version, result.name,
                                None if download_exports else str(result), int(time.time())))
                if download_exports:
                    return dict(download_id=export_id, filename=result.name)
                return dict(file=str(result))
        except subprocess.TimeoutExpired as error:
            raise TimeoutError('تجاوز بناء النسخة الوقت المحدد.') from error

    def build_client_export(identity, kit, version, platform, server_url, progress):
        python = shutil.which('python') if FROZEN else sys.executable
        if not python:
            raise ValueError('يلزم Python على جهاز البناء.')
        export_id = uuid.uuid4().hex
        directory = (data / 'exports' / export_id if download_exports else
                     root / 'dist' / 'customers' / identity / version / export_id)
        client_log = data / f'last-{platform}-build.log'
        try:
            command = [python, str(kit / 'packaging/build_client.py'),
                       platform, str(directory), '--server-url', server_url]
            built = run_logged_build(command, kit, client_log, progress, 30 * 60)
        except subprocess.TimeoutExpired as error:
            raise TimeoutError('تجاوز بناء المنصة الوقت المحدد.') from error
        files = list(directory.glob('*' + CLIENT_FORMATS[platform]))
        if built.returncode or len(files) != 1 or not files[0].is_file():
            raise ValueError(f'تعذر بناء المنصة. راجع سجل {client_log.name} على جهاز الأدمن.')
        result = files[0]
        with closing(sqlite3.connect(database)) as db, db:
            db.execute('INSERT INTO customer_exports VALUES (?, ?, ?, ?, ?, ?, ?)',
                       (export_id, identity, version, result.name, None if download_exports else str(result),
                        int(time.time()), platform))
        return dict(download_id=export_id, filename=result.name) if download_exports else dict(file=str(result))

    @app.post('/admin-api/customers/<identity>/export')
    def export_customer(identity):
        profile = active_profile(identity)
        info = request.get_json() or {}
        catalog = release_catalog()
        version = info.get('version') or next(iter(catalog), None)
        if not isinstance(version, str) or version not in catalog:
            raise ValueError('الإصدار المختار غير موجود في حزمة البناء.')
        folder = folder_for(identity)
        platforms = info.get('platforms')
        if platforms is not None:
            if (not isinstance(platforms, list) or not platforms or len(platforms) > len(PLATFORMS)
                    or any(platform not in PLATFORMS for platform in platforms)
                    or len(set(platforms)) != len(platforms)):
                raise ValueError('اختر منصة واحدة أو أكثر من القائمة.')
            for platform in platforms:
                if reason := unavailable(catalog[version], platform):
                    raise ValueError(reason)
            server_url = validate_server_url(info.get('server_url', ''), platforms)
        if not build_lock.acquire(blocking=False):
            return jsonify(message='يوجد تصدير جارٍ.'), 409
        if platforms is not None:
            targets = [dict(platform=platform, status='queued', step=0) for platform in platforms]
            with jobs_lock:
                export_jobs[identity] = dict(status='running', version=version, targets=targets)

            def batch_worker():
                try:
                    for target in targets:
                        def update_target(**changes):
                            with jobs_lock:
                                target.update(changes)

                        platform = target['platform']
                        update_target(status='running')
                        try:
                            progress = lambda step: update_target(step=step)
                            result = (build_export(folder, profile, catalog, version, progress)
                                      if platform == 'windows' else
                                      build_client_export(identity, catalog[version], version, platform, server_url, progress))
                            update_target(status='complete', step=5, **result)
                        except (ValueError, OSError) as error:
                            update_target(status='failed', message=str(error))
                        except Exception:
                            app.logger.exception('Export failed for platform %s', platform)
                            update_target(status='failed', message='تعذر التصدير. راجع سجل البناء.')
                    with jobs_lock:
                        complete = sum(target['status'] == 'complete' for target in targets)
                        export_jobs[identity]['status'] = ('complete' if complete == len(targets)
                                                          else 'partial' if complete else 'failed')
                finally:
                    build_lock.release()

            try:
                threading.Thread(target=batch_worker, daemon=True).start()
            except RuntimeError:
                with jobs_lock:
                    export_jobs[identity].update(status='failed', message='تعذّر بدء التصدير.')
                build_lock.release()
                return jsonify(message='تعذّر بدء التصدير.'), 503
            return jsonify(status='running', version=version), 202
        if info.get('background') is not True:
            try:
                return jsonify(build_export(folder, profile, catalog, version, lambda _: None))
            except TimeoutError as error:
                return jsonify(message=str(error)), 504
            finally:
                build_lock.release()

        def update_job(**changes):
            with jobs_lock:
                export_jobs[identity].update(changes)

        job = dict(status='running', step=0, version=version)
        with jobs_lock:
            export_jobs[identity] = job

        def worker():
            try:
                result = build_export(folder, profile, catalog, version,
                                      lambda step: update_job(step=step))
                update_job(status='complete', step=5, **result)
            except (OSError, ValueError) as error:
                update_job(status='failed', message=str(error))
            except Exception:
                app.logger.exception('Customer export failed')
                update_job(status='failed', message='تعذّر بناء ملف التنصيب. راجع سجل البناء.')
            finally:
                build_lock.release()

        try:
            threading.Thread(target=worker, daemon=True).start()
        except RuntimeError:
            build_lock.release()
            update_job(status='failed', message='تعذّر بدء التصدير.')
            return jsonify(message='تعذّر بدء التصدير.'), 503
        return jsonify(status='running', step=0, version=version), 202

    if download_exports:
        @app.route('/admin-api/exports/<export_id>', methods=['GET', 'POST'])
        def download_export(export_id):
            if re.fullmatch(r'[a-f0-9]{32}', export_id):
                directory = data / 'exports' / export_id
                with closing(sqlite3.connect(database)) as db:
                    entry = db.execute('SELECT filename, platform FROM customer_exports WHERE id = ? AND local_path IS NULL',
                                       (export_id,)).fetchone()
                if entry and Path(entry[0]).name == entry[0]:
                    candidate = directory / entry[0]
                    files = [candidate] if candidate.is_file() else []
                else:
                    files = [p for p in directory.glob('*-Setup.exe') if p.is_file()]
                if len(files) == 1:
                    installer = files[0]
                    with installer.open('rb') as binary:
                        size = installer.stat().st_size
                        magic = b'MZ' if not entry or entry[1] == 'windows' else b'PK'
                        if binary.read(2) != magic or size <= 2:
                            return jsonify(message='ملف التنصيب غير مكتمل. أعد تصدير النسخة.'), 409
                        if request.method == 'GET' and 'part' in request.args:
                            offset = request.args.get('part', type=int)
                            if offset is None or offset < 0 or offset >= size or offset % (1024 * 1024):
                                return jsonify(message='نطاق ملف التنصيب غير صالح.'), 416
                            binary.seek(offset)
                            return jsonify(offset=offset, total=size,
                                           data=b64encode(binary.read(1024 * 1024)).decode('ascii'))
                    if request.method == 'POST':
                        path = url_for('download_export', export_id=export_id)
                        response = redirect(path, 303)
                        response.set_cookie(download_cookie, download_grant.dumps(export_id),
                                            max_age=download_expiry, path=path, httponly=True,
                                            secure=request.is_secure, samesite='Strict')
                        return response
                    raw = request.headers.get('X-POS-Installer') == 'binary'
                    response = send_from_directory(directory, installer.name,
                                                   mimetype='application/octet-stream', as_attachment=not raw,
                                                   conditional=not raw)
                    if raw:
                        response.headers.pop('Content-Disposition', None)
                    return response
            return jsonify(message='ملف التنصيب غير موجود.'), 404

    @app.post('/admin-api/activation')
    def activation():
        info = request.get_json() or {}
        local_id = info.get('local_id')
        code = info.get('request') if local_id is None else local.request_for(local_id)
        identity = parse_request(code)
        if 'customer_id' in info and info['customer_id'] != identity['edition_id']:
            raise ValueError('طلب التفعيل يخص زبوناً آخر.')
        folder = folder_for(identity['edition_id'])
        active_profile(folder.name)
        with sign_lock:
            key = key_provider()
            edition = payload(folder, key)
            license_token = None
            if info.get('reuse'):
                paths = sorted((folder / 'issued-licenses').glob('*.lic'), key=lambda p: p.stat().st_mtime, reverse=True)
                for path in paths:
                    existing = path.read_text(encoding='utf-8')
                    try:
                        check_binding(verify(existing, public_pem(key), 'license'), folder.name, identity['fingerprint'])
                    except ValueError:
                        continue
                    license_token = existing
                    break
            license_token = license_token or issue_license(folder, code, key, info.get('expires_at') or None)
            if local_id is not None:
                local.approve(local_id, license_token)
        if local_id is None and info.get('online'):
            edition_relay(edition, 'approve', {'request': code, 'token': license_token})
        return jsonify(token=license_token)

    @app.get('/admin-api/pending')
    def pending():
        requests = local.pending()
        if not online_url or not relay_token:
            return jsonify(requests=requests, lan=app.config['LAN_ACTIVATION_ACTIVE'])
        try:
            cloud = request_relay(online_url, '/v1/admin/pending', {}, relay_token).get('requests', [])
        except (OSError, ValueError):
            return jsonify(requests=requests, lan=app.config['LAN_ACTIVATION_ACTIVE'], cloud_unavailable=True)
        for item in cloud:
            try:
                item['customer'] = active_profile(item['edition'])['customer_name']
            except (OSError, ValueError, KeyError):
                item['customer'] = ''
        return jsonify(requests=requests + [item for item in cloud if item['customer']], lan=app.config['LAN_ACTIVATION_ACTIVE'])

    if web_root:
        @app.get('/')
        @app.get('/<path:filename>')
        def web(filename='index.html'):
            return send_from_directory(web_root, filename)
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--web', action='store_true', help='Serve the local browser admin.')
    parser.add_argument('--host', default='127.0.0.1', help='Listen address for --web.')
    parser.add_argument('--port', type=int, default=8093, help='Listen port for --web.')
    parser.add_argument('--reset-login', action='store_true', help='Replace the saved local web login.')
    args = parser.parse_args()
    if args.reset_login and not args.web:
        parser.error('--reset-login requires --web.')
    bundle = Path(sys._MEIPASS) if FROZEN else ROOT / 'release-build' / 'flutter-admin'
    data = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'POS Admin'
    web_token = os.environ.get('POS_ADMIN_WEB_TOKEN', '')
    token = secrets.token_urlsafe(48) if args.web else web_token or secrets.token_urlsafe(48)
    host = '127.0.0.1'
    if not args.web and web_token and len(web_token) < 32:
        raise ValueError('POS_ADMIN_WEB_TOKEN must contain at least 32 characters.')
    web_enabled = args.web or bool(web_token)
    web_root = bundle / 'admin-web' if web_enabled else None
    if args.web and not (web_root / 'index.html').is_file():
        parser.error('Build the Flutter admin web interface first.')
    credentials = None
    if args.web:
        data.mkdir(parents=True, exist_ok=True)
        credentials = web_credentials(data, replace=args.reset_login)
    app = create_bridge(ROOT, data, token, web_root,
                        download_exports=web_enabled, credentials=credentials)
    with ExitStack() as running:
        try:
            running.enter_context(serve_local(app.extensions['local_activation'], app.extensions['local_signing_key']()))
            app.config['LAN_ACTIVATION_ACTIVE'] = True
        except (OSError, ValueError, RuntimeError) as error:
            app.logger.warning('LAN activation unavailable: %s', type(error).__name__)
        if web_enabled:
            from waitress import serve
            if args.web:
                print(f'POS Admin: http://localhost:{args.port}/', flush=True)
                serve(app, host=args.host, port=args.port)
            else:
                serve(app, host=host, port=int(os.environ.get('POS_ADMIN_WEB_PORT', '8091')))
            return
        server = create_server(app, host=host, port=0)
        running.callback(server.close)
        threading.Thread(target=server.run, daemon=True).start()
        env = dict(os.environ, POS_ADMIN_URL=f'http://{host}:{server.effective_port}', POS_ADMIN_SESSION=token)
        subprocess.run([str(bundle / 'admin-native' / 'starter_app.exe')], env=env, check=True)


if __name__ == '__main__':
    main()
