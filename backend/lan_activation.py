"""Discover POS Admin locally and authenticate its TLS endpoint before sending a request."""
import hashlib
import hmac
import http.client
import ipaddress
import json
import re
import secrets
import socket
import ssl
import time

from license_protocol import verify

SERVICE = 'POS-Admin-Activation'
PORT = 42157
PACKET_LIMIT = 1400
LOCAL_NETWORKS = tuple(map(ipaddress.IPv4Network, (
    '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '169.254.0.0/16', '127.0.0.0/8',
)))


def local_address(address):
    return any(ipaddress.IPv4Address(address) in network for network in LOCAL_NETWORKS)


def poll_lan_activation(public_key, request_code, session, port=PORT, targets=('127.0.0.1', '255.255.255.255')):
    nonce = secrets.token_hex(32)
    probe = json.dumps(dict(service=SERVICE, nonce=nonce)).encode('ascii')
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
        udp.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        udp.setsockopt(socket.IPPROTO_IP, socket.IP_TTL, 1)
        sent = False
        for address in targets:
            try:
                udp.sendto(probe, (address, port))
                sent = True
            except OSError:
                continue
        if not sent:
            return None
        deadline = time.monotonic() + 1.2
        while (remaining := deadline - time.monotonic()) > 0:
            udp.settimeout(remaining)
            try:
                packet, (host, reply_port) = udp.recvfrom(PACKET_LIMIT + 1)
            except OSError:
                return None
            if reply_port != port or not local_address(host) or len(packet) > PACKET_LIMIT:
                continue
            try:
                proof = verify(packet.decode('ascii'), public_key, 'lan-activation')
            except ValueError:
                continue
            fingerprint = proof.get('tls_sha256')
            if (proof.get('service') == SERVICE and proof.get('nonce') == nonce
                    and isinstance(fingerprint, str) and re.fullmatch(r'[a-f0-9]{64}', fingerprint)):
                break
        else:
            return None

    # The trusted edition key authenticates the fingerprint before the HTTPS request is sent.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection(host, port, timeout=2, context=context)
    try:
        connection.connect()
        certificate = connection.sock.getpeercert(binary_form=True)
        if not certificate or not hmac.compare_digest(hashlib.sha256(certificate).hexdigest(), fingerprint):
            return None
        connection.request('POST', '/v1/device', json.dumps(dict(request=request_code, session=session)),
                           {'Content-Type': 'application/json'})
        with connection.getresponse() as response:
            if response.status != 200:
                return None
            body = response.read(70001)
            if len(body) <= 70000:
                result = json.loads(body)
                if isinstance(result, dict):
                    return result
    except (OSError, ValueError, http.client.HTTPException):
        return None
    finally:
        connection.close()
