"""Authenticated device links on the local network."""
import base64
import hashlib
import hmac
import http.client
import json
import re
import secrets
import socket
import ssl
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import quote, urlsplit

from cryptography import x509
from cryptography.fernet import Fernet
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
from flask import Flask, Response, current_app, jsonify, request
from sqlalchemy.engine import make_url
from werkzeug.serving import make_server
from werkzeug.security import check_password_hash, generate_password_hash

from lan_activation import local_address
from models import AuthSession, CustomRole, User, db
from peer_gateway import SHARED_API_PREFIXES
from role_access import has_permission
from security import failure, session_principal


SERVICE = 'POS-Cashier-Link/1'
DISCOVERY_PORT = 42158
LINK_PORT = 42159
MAX_HOPS = 6
HEX = re.compile(r'[0-9a-f]{32}')
HOST = 'network.host'
CONNECT = 'network.connect'
SHARED = (*(path for path in SHARED_API_PREFIXES if path != '/api/support'),
          '/api/auth', '/api/catalog', '/api/fixed-expenses', '/api/label-printers', '/api/sync')
LOCAL = {'127.0.0.1', '::1'}
HEADER_NAMES = {'authorization', 'content-type', 'accept', 'content-disposition'}
LINK_UNAVAILABLE = 520


def allowed_path(path):
    return any(path == prefix or path.startswith(prefix + '/') for prefix in SHARED)


def allowed_address(address):
    try:
        return local_address(address)
    except ValueError:
        return False


def encoded(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf-8')


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def send(peer, method, path, body=None, headers=None):
    """Verify the exact local certificate or use the approved cloud device token."""
    if peer.get('kind') == 'cloud':
        req = urllib.request.Request(peer['base_url'].rstrip('/') + path, data=body,
            headers={**(headers or {}), 'X-Cashier-Link': peer['token']}, method=method)
        try:
            with urllib.request.urlopen(req, timeout=15) as response:
                return response.status, response.read(), [
                    (key, value) for key, value in response.getheaders() if key.lower() in HEADER_NAMES]
        except urllib.error.HTTPError as response:
            return response.code, response.read(), [
                (key, value) for key, value in response.headers.items() if key.lower() in HEADER_NAMES]
    if not allowed_address(peer['address']):
        raise ValueError('عنوان الكاشير يجب أن يكون داخل الشبكة المحلية.')
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection(peer['address'], peer['port'], timeout=10, context=context)
    try:
        connection.connect()
        fingerprint = hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest()
        if not hmac.compare_digest(fingerprint, peer['fingerprint']):
            raise ValueError('تعذر التحقق من هوية الكاشير الرئيسي.')
        connection.request(method, path, body, {
            **(headers or {}),
            'X-Cashier-Link': peer['token'],
        })
        with connection.getresponse() as response:
            return response.status, response.read(), [
                (key, value) for key, value in response.getheaders() if key.lower() in HEADER_NAMES
            ]
    finally:
        connection.close()


class CashierLink:
    def __init__(self, app):
        self.app = app
        self.lock = threading.RLock()
        self.server = None
        self.discovery_socket = None
        self.invite = None
        self.found = {}
        self.pending_link = None
        self.snapshot_syncing = False
        self.restored = False
        self.recovery_at = 0
        self.port = app.config.get('CASHIER_LINK_PORT', LINK_PORT)
        self.discovery_port = app.config.get('CASHIER_DISCOVERY_PORT', DISCOVERY_PORT)
        directory = app.config.get('CASHIER_LINK_DIR') or app.config.get('LICENSE_DATA_DIR')
        cloud_tenant = bool(app.config.get('CLOUD_TENANT'))
        if cloud_tenant:
            directory = Path(app.config.get('CLOUD_POS_DATA_DIR') or app.instance_path) / 'cashier-links' / str(
                app.config.get('CLOUD_STORE_ID', 'store'))
        if not directory:
            database = make_url(app.config['SQLALCHEMY_DATABASE_URI']).database
            directory = (Path(database).resolve().parent / 'instance' / f'{Path(database).name}-cashier-link'
                         if database and database != ':memory:' and not app.testing else None)
        self.directory = Path(directory) if directory else None
        self.state = dict(id=secrets.token_hex(16), name='كاشير سحابي' if cloud_tenant else 'كاشير',
                          host=cloud_tenant, upstream=None, clients={}, pending_requests={},
                          pair_results={}, offline_sales=False, managed=False)
        self.state.setdefault('pending_requests', {})
        self.state.setdefault('offline_sales', False)
        self.state.setdefault('pair_results', {})
        if self.directory and (self.directory / 'cashier-link.json').exists():
            self.state.update(json.loads((self.directory / 'cashier-link.json').read_text(encoding='utf-8')))

    def update(self, **changes):
        with self.lock:
            state = dict(self.state, **changes)
            if self.directory:
                self.directory.mkdir(parents=True, exist_ok=True)
                path = self.directory / 'cashier-link.json'
                temporary = path.with_suffix('.tmp')
                temporary.write_bytes(encoded(state))
                temporary.replace(path)
            self.state = state

    def protect_pair_token(self, token):
        key = base64.urlsafe_b64encode(hashlib.sha256(str(self.app.secret_key).encode() + b':cashier-pair').digest())
        return Fernet(key).encrypt(token.encode()).decode()

    def reveal_pair_token(self, token):
        key = base64.urlsafe_b64encode(hashlib.sha256(str(self.app.secret_key).encode() + b':cashier-pair').digest())
        return Fernet(key).decrypt(token.encode()).decode()

    def cache_login(self, payload):
        user_data, token = payload.get('user'), payload.get('token')
        if not isinstance(user_data, dict) or not isinstance(token, str) or not user_data.get('username'):
            return
        with self.app.app_context():
            user = User.query.filter_by(username=user_data['username']).first()
            role = str(user_data.get('role') or 'cashier')
            if role not in {'cashier', 'admin', 'owner', 'developer'} and not db.session.get(CustomRole, role):
                db.session.add(CustomRole(id=role, name=str(user_data.get('role_label') or role)[:80],
                    permissions_json=json.dumps(user_data.get('permissions') or []), default_page=''))
            if not user:
                user = User(username=user_data['username'],
                    full_name=str(user_data.get('full_name') or user_data['username']), role=role,
                    is_active=bool(user_data.get('is_active', True)),
                    password_hash=generate_password_hash(secrets.token_urlsafe(32)))
                db.session.add(user)
            else:
                user.full_name = str(user_data.get('full_name') or user.full_name)
                user.role = role
                user.is_active = bool(user_data.get('is_active', True))
            token_hash = hashlib.sha256(token.encode()).hexdigest()
            if not db.session.get(AuthSession, token_hash):
                db.session.flush()
                from system_settings import get_settings
                hours = int(get_settings().get('session_hours', 24))
                db.session.add(AuthSession(token_hash=token_hash, user_id=user.id,
                    expires_at=datetime.utcnow() + timedelta(hours=hours)))
            db.session.commit()

    def pull_snapshot(self):
        upstream = self.state.get('upstream')
        if not upstream:
            return
        try:
            status, body, _ = send(upstream, 'GET', '/api/sync/snapshot')
            if status == 200:
                data = json.loads(body)
                if data.get('status') == 'success':
                    from db_replication import apply_snapshot_locally
                    apply_snapshot_locally(self.app, data)
        except (OSError, ValueError, TypeError, http.client.HTTPException):
            return

    def schedule_snapshot(self):
        with self.lock:
            if self.snapshot_syncing or not self.state.get('upstream'):
                return
            self.snapshot_syncing = True

        def sync():
            try:
                self.pull_snapshot()
            finally:
                with self.lock:
                    self.snapshot_syncing = False
        threading.Thread(target=sync, daemon=True).start()

    def licensed(self):
        license_manager = self.app.extensions.get('pos_license')
        return license_manager.status().get('active') if license_manager else not self.app.config.get('LICENSE_REQUIRED')

    def certificate(self):
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'POS Cashier LAN')])
        now = datetime.now(timezone.utc)
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                .public_key(key.public_key()).serial_number(x509.random_serial_number())
                .not_valid_before(now - timedelta(minutes=1)).not_valid_after(now + timedelta(days=3650))
                .sign(key, hashes.SHA256()))
        return (cert.fingerprint(hashes.SHA256()).hex(), cert.public_bytes(serialization.Encoding.PEM),
                key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                  serialization.NoEncryption()))

    def start(self):
        if self.server:
            return
        import tempfile
        if not self.directory and not hasattr(self, '_temporary'):
            self._temporary = tempfile.TemporaryDirectory(prefix='pos-cashier-link-')
        folder = self.directory or Path(self._temporary.name)
        folder.mkdir(parents=True, exist_ok=True)
        certificate, private_key = folder / 'cashier-link-cert.pem', folder / 'cashier-link-key.pem'
        if not (certificate.is_file() and private_key.is_file()):
            _, public, private = self.certificate()
            private_key.write_bytes(private)
            certificate.write_bytes(public)
        self.fingerprint = x509.load_pem_x509_certificate(certificate.read_bytes()).fingerprint(hashes.SHA256()).hex()
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.minimum_version = ssl.TLSVersion.TLSv1_2
        tls.load_cert_chain(certificate, private_key)
        bind = self.app.config.get('CASHIER_LINK_BIND', '0.0.0.0')
        try:
            server = make_server(bind, self.port, self.transport(), threaded=True, ssl_context=tls)
        except SystemExit as error:
            raise OSError('تعذّر فتح منفذ الربط المحلي على هذا الجهاز.') from error
        self.port = server.server_port
        if self.app.config.get('CASHIER_LINK_DISCOVERY', not self.app.testing):
            udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                udp.bind((bind, self.discovery_port))
                udp.settimeout(0.5)
            except OSError:
                udp.close()
                server.server_close()
                raise
            self.discovery_socket = udp
            threading.Thread(target=self.advertise, args=(udp,), daemon=True).start()
        self.server = server
        threading.Thread(target=server.serve_forever, daemon=True).start()

    def stop(self):
        if self.discovery_socket:
            self.discovery_socket.close()
            self.discovery_socket = None
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None

    def advertise(self, udp):
        while self.discovery_socket is udp:
            try:
                packet, address = udp.recvfrom(512)
                probe = json.loads(packet)
                state = self.state
                if (state['host'] and self.licensed() and allowed_address(address[0])
                        and isinstance(probe, dict) and probe.get('service') == SERVICE
                        and HEX.fullmatch(str(probe.get('nonce', '')))):
                    message = dict(service=SERVICE, nonce=probe['nonce'], id=state['id'],
                                   name=state['name'], port=self.port)
                    udp.sendto(encoded(message), address)
            except (socket.timeout, ValueError):
                continue
            except OSError:
                break

    def discover(self):
        nonce = secrets.token_hex(16)
        found = {}
        deadline = time.monotonic() + 1.1
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            udp.setsockopt(socket.IPPROTO_IP, socket.IP_TTL, 1)
            udp.sendto(encoded(dict(service=SERVICE, nonce=nonce)), ('255.255.255.255', self.discovery_port))
            while (remaining := deadline - time.monotonic()) > 0 and len(found) < 50:
                udp.settimeout(remaining)
                try:
                    packet, (address, _) = udp.recvfrom(769)
                    data = json.loads(packet)
                    if (len(packet) > 768 or not allowed_address(address) or not isinstance(data, dict)
                            or data.get('service') != SERVICE or data.get('nonce') != nonce):
                        continue
                    key, name, port = data.get('id'), data.get('name'), data.get('port')
                    if (not isinstance(key, str) or not HEX.fullmatch(key) or key == self.state['id']
                            or not isinstance(name, str) or not 1 <= len(name) <= 60
                            or type(port) is not int or not 1 <= port <= 65535):
                        continue
                    found[key] = dict(id=key, name=name, address=address, port=port)
                except socket.timeout:
                    break
                except ValueError:
                    continue
        with self.lock:
            self.found = found
        return list(found.values())

    def path(self, visited):
        local_id = self.state['id']
        if local_id in visited or len(visited) >= MAX_HOPS:
            raise ValueError('الربط يكوّن حلقة أو يتجاوز عدد المستويات المسموح.')
        upstream = self.state['upstream']
        if not upstream:
            return [local_id]
        parent_path = '/api/cashier-link/path' if upstream.get('kind') == 'cloud' else '/link/path'
        status, body, _ = send(upstream, 'GET', parent_path, headers={
            'X-Cashier-Route': ','.join([*visited, local_id]),
        })
        if status != 200:
            raise ValueError('مسار الربط إلى الكاشير الرئيسي غير متاح.')
        return [local_id, *json.loads(body)['path']]

    def transport(self):
        bridge = Flask('cashier_link_transport')
        bridge.config['MAX_CONTENT_LENGTH'] = 12 * 1024 * 1024

        @bridge.before_request
        def verify_device():
            if not allowed_address(request.remote_addr) or not self.state['host'] or not self.licensed():
                return failure('الكاشير الرئيسي غير متاح.', LINK_UNAVAILABLE)
            if request.endpoint in {'pair', 'pair_status'}:
                return None
            raw = request.headers.get('X-Cashier-Link', '')
            if not raw or len(raw) > 128:
                return failure('هذا الجهاز يحتاج اقتران بالكاشير الرئيسي.', LINK_UNAVAILABLE)
            if request.endpoint == 'pair_status':
                return None
            if digest(raw) not in self.state['clients']:
                return failure('هذا الجهاز يحتاج اقتران بالكاشير الرئيسي.', LINK_UNAVAILABLE)
            return None

        @bridge.post('/link/pair')
        def pair():
            with self.lock:
                if (not self.invite or time.monotonic() > self.invite[1]
                        or not hmac.compare_digest(self.invite[0].encode(),
                                                   request.headers.get('X-Cashier-Link', '').encode())):
                    return failure('رمز الربط غير صالح أو انتهت مدته.')
                body = request.get_json(silent=True) or {}
                key = body.get('id') if isinstance(body, dict) else None
                if not isinstance(key, str) or not HEX.fullmatch(key):
                    return failure('معرّف الكاشير غير صالح.', 400)
                name = str(body.get('name') or 'كاشير فرعي').strip()[:60]
                request_id = self.request_approval(key, name, request.headers.get('X-Cashier-Link', ''))
                self.invite = None
                return jsonify(id=self.state['id'], request_id=request_id, state='pending'), 202

        @bridge.get('/link/pair-status/<request_id>')
        def pair_status(request_id):
            raw = request.headers.get('X-Cashier-Link', '')
            pending = self.state['pending_requests'].get(request_id)
            if not pending or not hmac.compare_digest(pending['secret_hash'], digest(raw)):
                result = self.state['pair_results'].get(request_id)
                if not result or not hmac.compare_digest(result['secret_hash'], digest(raw)):
                    return failure('طلب الربط غير موجود أو انتهت صلاحيته.', 404)
            else:
                return jsonify(state='pending'), 202
            results = dict(self.state['pair_results'])
            result = results.pop(request_id)
            self.update(pair_results=results)
            if result['state'] != 'approved':
                return jsonify(state='rejected'), 403
            return jsonify(state='approved', id=result['id'], path=result['path'],
                           token=self.reveal_pair_token(result['token']))

        @bridge.get('/link/path')
        def route_path():
            try:
                seen = request.headers.get('X-Cashier-Route', '').split(',')
                return jsonify(path=self.path([key for key in seen if HEX.fullmatch(key)]))
            except (OSError, ValueError, http.client.HTTPException) as error:
                return failure(str(error), 409)

        @bridge.route('/api/<path:api_path>', methods=['GET', 'POST', 'PUT', 'PATCH', 'DELETE'])
        def proxy(api_path):
            path = '/api/' + api_path
            if not allowed_path(path):
                return failure('المسار غير متاح عبر الربط المحلي.', 404)
            seen = [key for key in request.headers.get('X-Cashier-Route', '').split(',') if HEX.fullmatch(key)]
            if len(seen) >= MAX_HOPS or self.state['id'] in seen:
                return failure('تم إيقاف مسار ربط دائري.', 508)
            headers = {key: value for key, value in request.headers.items() if key.lower() in HEADER_NAMES}
            response = self.app.test_client(use_cookies=False).open(
                quote(path), method=request.method, query_string=request.query_string.decode('latin-1'),
                headers=headers, data=request.get_data(), environ_overrides={
                    'REMOTE_ADDR': request.remote_addr,
                    'pos.cashier_link': True, 'pos.cashier_route': seen,
                },
            )
            return Response(response.get_data(), status=response.status_code,
                            headers=[(key, value) for key, value in response.headers if key.lower() in HEADER_NAMES])
        return bridge

    def invite_code(self):
        with self.lock:
            cloud_tenant = bool(self.app.config.get('CLOUD_TENANT'))
            if not self.state['host'] or (not cloud_tenant and not self.server):
                raise ValueError('فعّل هذا الجهاز ككاشير رئيسي أولاً.')
            secret = secrets.token_urlsafe(24)
            self.invite = (secret, time.monotonic() + 180)
            code = {'id': self.state['id'], 'token': secret}
            if cloud_tenant:
                self.update(pair_invite_hash=digest(secret), pair_invite_expires=int(time.time()) + 180)
                code['mode'] = 'cloud'
            else:
                code['fingerprint'] = self.fingerprint
            return base64.urlsafe_b64encode(encoded(code)).decode('ascii')

    def decide_pair_request(self, request_id, approve):
        with self.lock:
            pending = dict(self.state['pending_requests'])
            item = pending.get(request_id)
            if not item:
                raise ValueError('طلب الربط غير موجود أو انتهت صلاحيته.')
            if approve:
                try:
                    path = self.path([item['id']])
                except (OSError, ValueError, http.client.HTTPException) as error:
                    raise ValueError('تعذر التحقق من مسار الكاشير المطلوب.') from error
                token = secrets.token_urlsafe(32)
                clients = {key: value for key, value in self.state['clients'].items()
                           if value != item['id'] and not (isinstance(value, dict) and value.get('id') == item['id'])}
                clients[digest(token)] = dict(id=item['id'], name=item['name'])
                self.update(clients=clients)
                result = dict(state='approved', secret_hash=item['secret_hash'],
                              id=self.state['id'], path=path, token=self.protect_pair_token(token))
            else:
                result = dict(state='rejected', secret_hash=item['secret_hash'])
            results = dict(self.state['pair_results'])
            results[request_id] = result
            pending.pop(request_id, None)
            self.update(pending_requests=pending, pair_results=results)

    def request_approval(self, key, name, raw_secret):
        if not isinstance(key, str) or not HEX.fullmatch(key):
            raise ValueError('معرّف الكاشير غير صالح.')
        name = str(name or 'كاشير فرعي').strip()[:60] or 'كاشير فرعي'
        request_id = secrets.token_hex(16)
        pending = dict(self.state['pending_requests'])
        pending[request_id] = dict(id=key, name=name, secret_hash=digest(raw_secret),
                                   requested_at=datetime.now(timezone.utc).isoformat())
        self.update(pending_requests=pending)
        return request_id

    def connect(self, key, code):
        candidate = self.found.get(key) if isinstance(key, str) else None
        if not candidate or not isinstance(code, str) or len(code) > 300:
            raise ValueError('ابحث عن الكاشير الرئيسي وأدخل رمز الربط.')
        try:
            secret = json.loads(base64.urlsafe_b64decode(code.strip()))
            if (secret['id'] != key or not re.fullmatch(r'[a-f0-9]{64}', secret['fingerprint'])
                    or not re.fullmatch(r'[a-zA-Z0-9_-]{32}', secret['token'])):
                raise ValueError('Invalid invitation')
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError('رمز الربط لا يخص الكاشير المحدد.') from error
        peer = dict(candidate, fingerprint=secret['fingerprint'], token=secret['token'])
        self.request_pair(key, peer)

    def connect_url(self, address, code):
        if not isinstance(code, str) or len(code) > 300 or not isinstance(address, str):
            raise ValueError('أدخل رابط الكاشير الرئيسي ورمز الربط.')
        try:
            parsed = urlsplit(address.strip())
            if (parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password
                    or parsed.query or parsed.fragment):
                raise ValueError('رابط الرئيسي يجب أن يبدأ بـ https:// ولا يحتوي بيانات دخول أو معاملات.')
            secret = json.loads(base64.urlsafe_b64decode(code.strip()))
            key, token = secret['id'], secret['token']
            fingerprint = secret.get('fingerprint', '')
            port = parsed.port or LINK_PORT
            if not HEX.fullmatch(key) or not re.fullmatch(r'[a-zA-Z0-9_-]{32}', token):
                raise ValueError('Invalid pairing code')
            if secret.get('mode') == 'cloud':
                if len([part for part in parsed.path.split('/') if part]) != 2:
                    raise ValueError('رابط السحابة يجب أن يتضمن مسار الحساب والمتجر.')
                peer = dict(id=key, name='الكاشير السحابي', kind='cloud',
                            base_url=f'{parsed.scheme}://{parsed.netloc}{parsed.path.rstrip('/')}', token=token)
                self.request_pair(key, peer)
                return
            if (not re.fullmatch(r'[a-f0-9]{64}', fingerprint)
                    or not allowed_address(parsed.hostname) or not 1 <= port <= 65535
                    or parsed.path not in {'', '/'}):
                raise ValueError('الرابط المحلي يجب أن يكون https://IP:42159 فقط.')
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError('الرابط أو رمز الربط المحلي غير صالح.') from error
        self.request_pair(key, dict(id=key, name='الكاشير الرئيسي', address=parsed.hostname,
                                    port=port, fingerprint=fingerprint, token=token))

    def request_pair(self, key, peer):
        path = '/api/cashier-link/pair-request' if peer.get('kind') == 'cloud' else '/link/pair'
        status, body, _ = send(peer, 'POST', path, encoded({'id': self.state['id'], 'name': self.state['name']}),
                               {'Content-Type': 'application/json'})
        result = json.loads(body)
        if not isinstance(result, dict):
            raise ValueError('الرد من الكاشير الرئيسي غير صالح.')
        if status != 202 or result.get('id') != key or not isinstance(result.get('request_id'), str):
            raise ValueError(result.get('message', 'تعذر إكمال ربط الكاشير.'))
        self.pending_link = dict(peer=peer, request_id=result['request_id'])

    def finish_connect(self):
        pending = self.pending_link
        if not pending:
            raise ValueError('ماكو طلب ربط بانتظار الموافقة.')
        peer, request_id = pending['peer'], pending['request_id']
        path = (f'/api/cashier-link/pair-status/{request_id}' if peer.get('kind') == 'cloud'
                else f'/link/pair-status/{request_id}')
        status, body, _ = send(peer, 'GET', path)
        result = json.loads(body)
        if status == 202 and result.get('state') == 'pending':
            return False
        self.pending_link = None
        if status != 200 or result.get('state') != 'approved':
            raise ValueError(result.get('message', 'تم رفض طلب الربط من الكاشير الرئيسي.'))
        path, token = result.get('path'), result.get('token')
        if (not isinstance(path, list) or not path or path[0] != peer.get('id') or len(path) >= MAX_HOPS
                or any(not isinstance(hop, str) or not HEX.fullmatch(hop) for hop in path)
                or not isinstance(token, str) or not re.fullmatch(r'[a-zA-Z0-9_-]{43}', token)):
            raise ValueError('مسار الربط من الكاشير الرئيسي غير صالح.')
        if self.state['id'] in path or len(set(path)) != len(path):
            raise ValueError('تم إيقاف مسار ربط دائري.')
        self.update(upstream=dict(peer, token=token), managed=True, clients={})
        self.schedule_snapshot()
        return True

    def permissions(self, header):
        upstream = self.state['upstream']
        if not upstream:
            _, user = session_principal(header)
            if user:
                return {key for key in (HOST, CONNECT) if has_permission(key, user)}
            topology = self.app.config.get('TOPOLOGY') or {}
            if not self.state['managed'] and topology.get('mode') == 'terminal' and header.startswith('Bearer '):
                # Resolve the session through the edition's existing signed upstream.
                response = self.app.test_client(use_cookies=False).get(
                    '/api/auth/me', headers={'Authorization': header},
                )
                if response.status_code != 401:
                    if response.status_code != 200:
                        raise ValueError('تعذّر التحقق من صلاحيات حساب الربط.')
                    return set(response.json['user']['permissions'])
            return None
        if not header.startswith('Bearer '):
            return None
        status, body, _ = send(upstream, 'GET', '/api/auth/me', headers={
            'Authorization': header, 'X-Cashier-Route': self.state['id'],
        })
        if status == 401:
            return None
        if status != 200:
            raise ValueError('تعذّر التحقق من صلاحيات حساب الربط.')
        return set(json.loads(body)['user']['permissions'])


def from_local_ui():
    origin = request.headers.get('Origin')
    if current_app.config.get('CLOUD_TENANT'):
        return not request.environ.get('pos.cashier_link')
    try:
        return (request.remote_addr in LOCAL and not request.environ.get('pos.cashier_link')
                and (not origin or urlsplit(origin).hostname in {'localhost', *LOCAL}))
    except ValueError:
        return False


def install_cashier_network(app):
    cloud_tenant = bool(app.config.get('CLOUD_TENANT'))
    link = CashierLink(app)
    app.extensions['cashier_link'] = link

    if cloud_tenant:
        @app.before_request
        def verify_cloud_cashier_link():
            endpoint = request.endpoint
            raw = request.headers.get('X-Cashier-Link', '')
            if endpoint in {'cloud_pair_request', 'cloud_pair_status'}:
                return None
            if raw and digest(raw) not in link.state['clients']:
                return failure('اعتماد هذا الكاشير غير صالح أو تم فصله.', 403)

        @app.post('/api/cashier-link/pair-request')
        def cloud_pair_request():
            body = request.get_json(silent=True) or {}
            raw = request.headers.get('X-Cashier-Link', '')
            expires = link.state.get('pair_invite_expires', 0)
            if (not link.state['host'] or not raw or time.time() > expires
                    or not hmac.compare_digest(link.state.get('pair_invite_hash', ''), digest(raw))):
                return failure('رمز الربط غير صالح أو انتهت مدته.', 409)
            try:
                request_id = link.request_approval(body.get('id'), body.get('name'), raw)
            except ValueError as error:
                return failure(str(error), 400)
            link.update(pair_invite_hash='', pair_invite_expires=0)
            return jsonify(id=link.state['id'], request_id=request_id, state='pending'), 202

        @app.get('/api/cashier-link/pair-status/<request_id>')
        def cloud_pair_status(request_id):
            raw = request.headers.get('X-Cashier-Link', '')
            pending = link.state['pending_requests'].get(request_id)
            if pending and hmac.compare_digest(pending['secret_hash'], digest(raw)):
                return jsonify(state='pending'), 202
            result = link.state['pair_results'].get(request_id)
            if not result or not hmac.compare_digest(result['secret_hash'], digest(raw)):
                return failure('طلب الربط غير موجود أو انتهت صلاحيته.', 404)
            results = dict(link.state['pair_results'])
            results.pop(request_id, None)
            link.update(pair_results=results)
            if result['state'] != 'approved':
                return jsonify(state='rejected'), 403
            return jsonify(state='approved', id=result['id'], path=result['path'],
                           token=link.reveal_pair_token(result['token']))

        @app.get('/api/cashier-link/path')
        def cloud_cashier_path():
            raw = request.headers.get('X-Cashier-Link', '')
            if not raw or digest(raw) not in link.state['clients']:
                return failure('هذا الجهاز يحتاج موافقة رئيسي المتجر.', 403)
            return jsonify(path=[link.state['id']])

    @app.before_request
    def forward_cashier_request():
        topology = app.config.get('TOPOLOGY') or {}
        if (not cloud_tenant and request.method != 'OPTIONS' and
                (allowed_path(request.path) or request.path.startswith('/api/sync/'))
                and not request.environ.get('pos.cashier_link') and request.remote_addr not in LOCAL
                and (link.state['upstream'] or
                     (link.state['host'] and topology.get('mode') != 'server'))):
            return failure('اربط جهازك من إعدادات الكاشير للوصول إلى بيانات المحل.', 403)
        if not link.restored and link.state['host'] and link.licensed():
            with link.lock:
                if not link.restored:
                    try:
                        link.start()
                    except OSError:
                        app.logger.warning('Could not restore cashier network listener')
                    link.restored = True
        upstream = link.state['upstream']
        if not upstream or request.method == 'OPTIONS' or not request.path.startswith('/api/'):
            return None
        if request.path in {'/api/health', '/api/cashier-link', '/api/cashier-link/recover'} or request.path.startswith('/api/license'):
            return None
        if not allowed_path(request.path):
            return failure('هذه العملية تُدار من الكاشير الرئيسي.')
        seen = request.environ.get('pos.cashier_route', [])
        local_id = link.state['id']
        if local_id in seen or len(seen) >= MAX_HOPS:
            return failure('تم إيقاف مسار ربط دائري.', 508)
        headers = {key: value for key, value in request.headers.items() if key.lower() in HEADER_NAMES}
        headers['X-Cashier-Route'] = ','.join([*seen, local_id])
        path = quote(request.path)
        if request.query_string:
            path += '?' + quote(request.query_string, safe='!$&\'()*+,-./:;=?@_%~')
        try:
            status, data, response_headers = send(upstream, request.method, path, request.get_data(), headers)
            if status != LINK_UNAVAILABLE and status < 500:
                if status == 200 and request.path == '/api/auth/login':
                    try:
                        link.cache_login(json.loads(data))
                        link.schedule_snapshot()
                    except (ValueError, TypeError):
                        pass
                elif status == 200 and request.path == '/api/auth/logout':
                    token = request.headers.get('Authorization', '')
                    if token.startswith('Bearer '):
                        row = db.session.get(AuthSession, hashlib.sha256(token[7:].encode()).hexdigest())
                        if row:
                            db.session.delete(row)
                            db.session.commit()
                if status < 400 and request.method in {'POST', 'PUT', 'PATCH', 'DELETE'}:
                    link.schedule_snapshot()
                return Response(data, status=status, headers=response_headers)
        except (OSError, ValueError, http.client.HTTPException):
            pass
        if request.method == 'GET':
            return None
        return jsonify(status='error', code='cashier_link_offline',
                       message='الاتصال بالكاشير الرئيسي منقطع. أعد المحاولة بعد رجوع الاتصال.'), 503

    @app.route('/api/cashier-link', methods=['GET', 'POST'])
    def cashier_link_settings():
        if not from_local_ui():
            return failure('إعدادات ربط الجهاز متاحة من الجهاز نفسه.')
        try:
            permissions = link.permissions(request.headers.get('Authorization', ''))
        except (OSError, ValueError, http.client.HTTPException):
            if request.method == 'GET' and from_local_ui():
                return jsonify(offline_sales=bool(link.state['offline_sales']),
                               upstream=(link.state['upstream'] or {}).get('name'),
                               connection_state='offline')
            if request.method == 'POST' and from_local_ui():
                body = request.get_json(silent=True) or {}
                action = body.get('action') if isinstance(body, dict) else None
                _, local_user = session_principal(request.headers.get('Authorization', ''))
                if action in {'connect_url', 'disconnect'} and local_user and has_permission(CONNECT, local_user):
                    permissions = {CONNECT}
                else:
                    return failure('تعذّر التحقق من صلاحيات الربط. الكاشير الرئيسي غير متاح.', 503)
            else:
                return failure('تعذّر التحقق من صلاحيات الربط. الكاشير الرئيسي غير متاح.', 503)
        if permissions is None:
            return failure('سجل الدخول لإدارة ربط الكاشيرات.', 401)
        if request.method == 'GET' and not {HOST, CONNECT} & permissions:
            return jsonify(offline_sales=bool(link.state['offline_sales']))
        if not {HOST, CONNECT} & permissions:
            return failure('ليس لديك صلاحية إدارة الربط.')
        state = link.state
        if request.method == 'GET':
            peer = state['upstream']
            result = {}
            if HOST in permissions:
                children, seen = [], set()
                for value in state['clients'].values():
                    child_id = value.get('id') if isinstance(value, dict) else value
                    child_name = value.get('name', 'كاشير فرعي') if isinstance(value, dict) else 'كاشير فرعي'
                    if child_id not in seen:
                        children.append(dict(id=child_id, name=child_name))
                        seen.add(child_id)
                result.update(host=state['host'], name=state['name'], listening=link.server is not None,
                              children=children, pending_requests=[
                                  dict(request_id=request_id, id=item['id'], name=item['name'],
                                       requested_at=item['requested_at'])
                                  for request_id, item in state['pending_requests'].items()
                              ])
            if CONNECT in permissions:
                result['upstream'] = peer['name'] if peer else None
                if peer and peer.get('address') and peer.get('port'):
                    result['upstream_url'] = f"https://{peer['address']}:{peer['port']}"
                elif peer and peer.get('kind') == 'cloud':
                    result['upstream_url'] = peer['base_url']
                result['legacy_upstream'] = (not state['managed'] and
                    (app.config.get('TOPOLOGY') or {}).get('mode') == 'terminal')
                result['pair_pending'] = bool(link.pending_link)
            result['offline_sales'] = bool(state['offline_sales'])
            return jsonify(result)
        body = request.get_json(silent=True) or {}
        action = body.get('action') if isinstance(body, dict) else None
        if not isinstance(action, str) or action not in {
                'host', 'invite', 'discover', 'connect', 'disconnect',
                'approve', 'reject', 'revoke', 'offline_sales', 'pair_status', 'connect_url'}:
            return failure('عملية الربط غير معروفة.', 400)
        permission = HOST if action in {'host', 'invite', 'approve', 'reject', 'revoke'} else CONNECT
        if permission not in permissions:
            return failure('ليس لديك صلاحية لهذا الخيار.')
        try:
            if action == 'discover':
                return jsonify(devices=link.discover())
            if action == 'host':
                name = str(body.get('name', '')).strip()
                enabled = body.get('enabled')
                if not 1 <= len(name) <= 60 or type(enabled) is not bool:
                    raise ValueError('أدخل اسم الكاشير واختر حالة التفعيل.')
                with link.lock:
                    topology = app.config.get('TOPOLOGY') or {}
                    if enabled and topology.get('mode') == 'terminal' and not state['managed']:
                        raise ValueError('اضبط الاتصال من هذه الصفحة قبل تفعيل الرئيسي على هذا الجهاز.')
                    if cloud_tenant and not enabled:
                        raise ValueError('المتجر السحابي هو الرئيسي الأعلى ولا يمكن تعطيل استقباله للربط.')
                    if enabled and not cloud_tenant:
                        link.start()
                    link.update(name=name, host=enabled)
                    if not enabled and not cloud_tenant:
                        link.invite = None
                        link.stop()
            elif action == 'invite':
                return jsonify(code=link.invite_code())
            elif action in {'approve', 'reject'}:
                request_id = body.get('request_id')
                if not isinstance(request_id, str) or not HEX.fullmatch(request_id):
                    raise ValueError('طلب الربط غير صالح.')
                link.decide_pair_request(request_id, action == 'approve')
            elif action == 'revoke':
                child_id = body.get('id')
                if not isinstance(child_id, str) or not HEX.fullmatch(child_id):
                    raise ValueError('معرّف الكاشير غير صالح.')
                clients = {key: value for key, value in state['clients'].items()
                           if (value.get('id') if isinstance(value, dict) else value) != child_id}
                link.update(clients=clients)
            elif action == 'offline_sales':
                enabled = body.get('enabled')
                if type(enabled) is not bool:
                    raise ValueError('اختر حالة البيع عند انقطاع الاتصال.')
                link.update(offline_sales=enabled)
            elif action == 'connect':
                with link.lock:
                    link.connect(body.get('id'), body.get('code'))
                return jsonify(ok=True, state='pending'), 202
            elif action == 'connect_url':
                with link.lock:
                    link.connect_url(body.get('url'), body.get('code'))
                return jsonify(ok=True, state='pending'), 202
            elif action == 'pair_status':
                connected = link.finish_connect()
                if not connected:
                    return jsonify(ok=True, state='pending'), 202
            else:
                link.update(upstream=None, managed=True, clients={})
            return jsonify(ok=True)
        except (OSError, ValueError, http.client.HTTPException) as error:
            return failure(str(error), 409)

    @app.post('/api/cashier-link/recover')
    def cashier_link_recover():
        if not from_local_ui() or not link.state['upstream']:
            return failure('الربط قابل للفصل من الجهاز نفسه فقط.')
        body = request.get_json(silent=True) or {}
        if not isinstance(body, dict):
            return failure('بيانات الحساب غير صالحة.', 400)
        username, password = body.get('username'), body.get('password')
        if not isinstance(username, str) or not isinstance(password, str) or len(username) > 80 or len(password) > 256:
            return failure('بيانات الحساب غير صالحة.', 400)
        with link.lock:
            now = time.monotonic()
            if now - link.recovery_at < 3:
                return failure('انتظر قليلاً قبل إعادة المحاولة.', 429)
            link.recovery_at = now
            user = User.query.filter_by(username=username.strip()).first()
            if not user or not has_permission(CONNECT, user) or not check_password_hash(user.password_hash, password):
                return failure('بيانات حساب الجهاز غير صحيحة أو الحساب غير مخوّل.')
            link.update(upstream=None, managed=True, clients={})
        return jsonify(ok=True)

    return link
