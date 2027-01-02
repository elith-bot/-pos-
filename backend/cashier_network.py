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
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import quote, urlsplit

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
from flask import Flask, Response, jsonify, request
from sqlalchemy.engine import make_url
from werkzeug.serving import make_server
from werkzeug.security import check_password_hash

from lan_activation import local_address
from models import User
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
          '/api/auth', '/api/catalog', '/api/fixed-expenses', '/api/label-printers')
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
    """Verify the exact certificate before sending pairing or cashier credentials."""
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
        self.restored = False
        self.recovery_at = 0
        self.port = app.config.get('CASHIER_LINK_PORT', LINK_PORT)
        self.discovery_port = app.config.get('CASHIER_DISCOVERY_PORT', DISCOVERY_PORT)
        directory = app.config.get('CASHIER_LINK_DIR') or app.config.get('LICENSE_DATA_DIR')
        if not directory:
            database = make_url(app.config['SQLALCHEMY_DATABASE_URI']).database
            directory = (Path(database).resolve().parent / 'instance' / f'{Path(database).name}-cashier-link'
                         if database and database != ':memory:' and not app.testing else None)
        self.directory = Path(directory) if directory else None
        self.state = dict(id=secrets.token_hex(16), name='كاشير', host=False, upstream=None, clients={}, managed=False)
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
        status, body, _ = send(upstream, 'GET', '/link/path', headers={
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
            if request.endpoint == 'pair':
                return None
            raw = request.headers.get('X-Cashier-Link', '')
            if not raw or len(raw) > 128 or digest(raw) not in self.state['clients']:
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
                try:
                    path = self.path([key])
                except (OSError, ValueError, http.client.HTTPException) as error:
                    return failure(str(error), 409)
                token = secrets.token_urlsafe(32)
                clients = {key: value for key, value in self.state['clients'].items() if value != body['id']}
                clients[digest(token)] = body['id']
                self.update(clients=clients)
                self.invite = None
                return jsonify(id=self.state['id'], path=path, token=token)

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
            if not self.state['host'] or not self.server:
                raise ValueError('فعّل هذا الجهاز ككاشير رئيسي أولاً.')
            secret = secrets.token_urlsafe(24)
            self.invite = (secret, time.monotonic() + 180)
            return base64.urlsafe_b64encode(encoded({
                'id': self.state['id'], 'fingerprint': self.fingerprint, 'token': secret,
            })).decode('ascii')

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
        status, body, _ = send(peer, 'POST', '/link/pair', encoded({'id': self.state['id']}),
                               {'Content-Type': 'application/json'})
        result = json.loads(body)
        if not isinstance(result, dict):
            raise ValueError('الرد من الكاشير الرئيسي غير صالح.')
        if status != 200 or result.get('id') != key:
            raise ValueError(result.get('message', 'تعذر إكمال ربط الكاشير.'))
        path, token = result.get('path'), result.get('token')
        if (not isinstance(path, list) or not path or path[0] != key or len(path) >= MAX_HOPS
                or any(not isinstance(hop, str) or not HEX.fullmatch(hop) for hop in path)
                or not isinstance(token, str) or not re.fullmatch(r'[a-zA-Z0-9_-]{43}', token)):
            raise ValueError('مسار الربط من الكاشير الرئيسي غير صالح.')
        if self.state['id'] in path or len(set(path)) != len(path):
            raise ValueError('تم إيقاف مسار ربط دائري.')
        self.update(upstream=dict(peer, token=token), managed=True, clients={})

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
    try:
        return (request.remote_addr in LOCAL and not request.environ.get('pos.cashier_link')
                and (not origin or urlsplit(origin).hostname in {'localhost', *LOCAL}))
    except ValueError:
        return False


def install_cashier_network(app):
    # Cloud stores use browser sessions and an isolated store database. A
    # per-store instance must never start a host listener on the shared cloud
    # process or forward traffic through another store's local network link.
    if app.config.get('CLOUD_TENANT'):
        return
    link = CashierLink(app)
    app.extensions['cashier_link'] = link

    @app.before_request
    def forward_cashier_request():
        topology = app.config.get('TOPOLOGY') or {}
        if (request.method != 'OPTIONS' and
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
            status, data, headers = send(upstream, request.method, path, request.get_data(), headers)
            if status != LINK_UNAVAILABLE:
                return Response(data, status=status, headers=headers)
        except (OSError, ValueError, http.client.HTTPException):
            pass
        return jsonify(status='error', code='cashier_link_offline',
                       message='الاتصال بالكاشير الرئيسي منقطع. أعد المحاولة بعد رجوع الاتصال.'), 503

    @app.route('/api/cashier-link', methods=['GET', 'POST'])
    def cashier_link_settings():
        if not from_local_ui():
            return failure('إعدادات ربط الجهاز متاحة من الجهاز نفسه.')
        try:
            permissions = link.permissions(request.headers.get('Authorization', ''))
        except (OSError, ValueError, http.client.HTTPException):
            return failure('تعذّر التحقق من صلاحيات الربط. الكاشير الرئيسي غير متاح.', 503)
        if permissions is None:
            return failure('سجل الدخول لإدارة ربط الكاشيرات.', 401)
        if not {HOST, CONNECT} & permissions:
            return failure('ليس لديك صلاحية إدارة الربط.')
        state = link.state
        if request.method == 'GET':
            peer = state['upstream']
            result = {}
            if HOST in permissions:
                result.update(host=state['host'], name=state['name'], listening=link.server is not None)
            if CONNECT in permissions:
                result['upstream'] = peer['name'] if peer else None
                result['legacy_upstream'] = (not state['managed'] and
                    (app.config.get('TOPOLOGY') or {}).get('mode') == 'terminal')
            return jsonify(result)
        body = request.get_json(silent=True) or {}
        action = body.get('action') if isinstance(body, dict) else None
        if not isinstance(action, str) or action not in {'host', 'invite', 'discover', 'connect', 'disconnect'}:
            return failure('عملية الربط غير معروفة.', 400)
        permission = HOST if action in {'host', 'invite'} else CONNECT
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
                    if enabled:
                        link.start()
                    link.update(name=name, host=enabled)
                    if not enabled:
                        link.invite = None
                        link.stop()
            elif action == 'invite':
                return jsonify(code=link.invite_code())
            elif action == 'connect':
                with link.lock:
                    link.connect(body.get('id'), body.get('code'))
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
