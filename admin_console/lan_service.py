"""Vendor-only discovery and TLS listener. Admin APIs remain on loopback."""
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import secrets
import socket
import ssl
import tempfile
import threading
import time

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

from lan_activation import PACKET_LIMIT, PORT, SERVICE, local_address
from license_protocol import parse_request, sign


class LocalRequests:
    def __init__(self, active_profile):
        self.active_profile = active_profile
        self.items = {}
        self.lock = threading.Lock()

    def prune(self):
        now = time.monotonic()
        self.items = {k: v for k, v in self.items.items() if v['until'] > now}

    def poll(self, code, session):
        identity = parse_request(code)
        if not isinstance(session, str) or not re.fullmatch(r'[a-f0-9]{64}', session):
            raise ValueError('جلسة غير صالحة.')
        profile = self.active_profile(identity['edition_id'])
        customer = profile.get('customer_name') or profile['name']
        key = (identity['edition_id'], identity['fingerprint'], session)
        with self.lock:
            self.prune()
            item = self.items.get(key)
            if item is None:
                if len(self.items) >= 128:
                    raise ValueError('قائمة طلبات التفعيل ممتلئة.')
                item = dict(id=secrets.token_hex(16), customer=customer, request=code,
                            edition=identity['edition_id'],
                            created_at=datetime.now(timezone.utc).isoformat(timespec='seconds'),
                            fingerprint=identity['fingerprint'][-8:], token=None)
                self.items[key] = item
            # Idle or completed sessions expire even if a device keeps polling after approval.
            if item['token'] is None:
                item['until'] = time.monotonic() + 900
            return dict(token=item['token'], pending=item['token'] is None)

    def pending(self):
        with self.lock:
            self.prune()
            return [{field: item[field] for field in ('id', 'customer', 'request', 'created_at', 'fingerprint', 'edition')}
                    | {'source': 'lan'} for item in self.items.values() if item['token'] is None]

    def request_for(self, identity):
        with self.lock:
            self.prune()
            for item in self.items.values():
                if item['id'] == identity and item['token'] is None:
                    return item['request']
        raise ValueError('انتهت صلاحية طلب الشبكة المحلية أو تمت الموافقة عليه.')

    def approve(self, identity, token):
        with self.lock:
            for item in self.items.values():
                if item['id'] == identity:
                    item.update(token=token, until=time.monotonic() + 120)
                    return
        raise ValueError('انتهت صلاحية طلب الشبكة المحلية.')


def tls_identity():
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, SERVICE)])
    now = datetime.now(timezone.utc)
    certificate = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                   .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=5))
                   .not_valid_after(now + timedelta(days=30)).sign(key, hashes.SHA256()))
    password = secrets.token_urlsafe(32).encode('ascii')
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    with tempfile.TemporaryDirectory(prefix='pos-lan-tls-') as work:
        certfile, keyfile = Path(work) / 'cert.pem', Path(work) / 'key.pem'
        certfile.write_bytes(certificate.public_bytes(serialization.Encoding.PEM))
        keyfile.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                              serialization.BestAvailableEncryption(password)))
        context.load_cert_chain(certfile, keyfile, password)
    return context, hashlib.sha256(certificate.public_bytes(serialization.Encoding.DER)).hexdigest()


@contextmanager
def serve_local(requests, signing_key, address='0.0.0.0', port=PORT):
    tls, fingerprint = tls_identity()
    slots = threading.BoundedSemaphore(12)

    class DeviceRequest(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            if self.path != '/v1/device':
                self.send_error(404)
                return
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 4096:
                    raise ValueError()
                body = json.loads(self.rfile.read(size))
                reply = json.dumps(requests.poll(body['request'], body['session'])).encode('utf-8')
            except (OSError, ValueError, KeyError, TypeError):
                self.send_error(400)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(reply)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(reply)

    class SecureServer(ThreadingHTTPServer):
        allow_reuse_address = False

        def process_request(self, connection, peer):
            if not local_address(peer[0]) or not slots.acquire(blocking=False):
                self.shutdown_request(connection)
                return
            try:
                super().process_request(connection, peer)
            except BaseException:
                slots.release()
                raise

        def process_request_thread(self, connection, peer):
            try:
                connection.settimeout(3)
                with tls.wrap_socket(connection, server_side=True) as encrypted:
                    super().process_request_thread(encrypted, peer)
            except OSError:
                self.shutdown_request(connection)
            finally:
                slots.release()

    stopped = threading.Event()
    with SecureServer((address, port), DeviceRequest) as server, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
        port = server.server_port
        udp.bind((address, port))
        udp.settimeout(0.25)
        udp.setsockopt(socket.IPPROTO_IP, socket.IP_TTL, 1)

        def announce():
            last_response = 0
            while not stopped.is_set():
                try:
                    packet, peer = udp.recvfrom(PACKET_LIMIT + 1)
                    if not local_address(peer[0]) or len(packet) > 256 or time.monotonic() - last_response < 0.04:
                        continue
                    probe = json.loads(packet)
                    nonce = probe.get('nonce') if isinstance(probe, dict) else None
                    if isinstance(nonce, str) and re.fullmatch(r'[a-f0-9]{64}', nonce) and probe.get('service') == SERVICE:
                        proof = sign(dict(kind='lan-activation', version=1, service=SERVICE,
                                          nonce=nonce, tls_sha256=fingerprint), signing_key)
                        udp.sendto(proof.encode('ascii'), peer)
                        last_response = time.monotonic()
                except (OSError, ValueError):
                    continue

        listener = threading.Thread(target=announce, daemon=True)
        listener.start()
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield port
        finally:
            stopped.set()
            listener.join()
            server.shutdown()
