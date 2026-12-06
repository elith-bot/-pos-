import secrets
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.asymmetric import rsa

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'admin_console'))
from flutter_bridge import create_bridge
from lan_activation import poll_lan_activation
from lan_service import serve_local, tls_identity
from license_protocol import LicenseError, make_request
from licensing import LicenseManager


class LanActivationTests(unittest.TestCase):
    def test_authenticated_transport_and_explicit_approval(self):
        signer = rsa.generate_private_key(public_exponent=65537, key_size=3072)
        other_key = rsa.generate_private_key(public_exponent=65537, key_size=3072)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bridge = create_bridge(root, root / 'admin', 'admin-test', key_provider=lambda: signer)
            client = bridge.test_client()
            headers = {'Authorization': 'Bearer admin-test'}
            created = client.post('/admin-api/customers', headers=headers, json=dict(
                name='Synthetic store', customer_name='Synthetic customer', owner_name='Owner',
                owner_phone='07700000000', password='synthetic-password'))
            self.assertEqual(created.status_code, 201)
            edition_id = created.json['id']
            edition = root / 'admin' / 'editions' / edition_id
            customer = LicenseManager(edition, root / 'cashier', fingerprint=lambda: 'a' * 64)
            code = make_request(edition_id, customer.fingerprint())
            session = secrets.token_hex(32)
            service = bridge.extensions['local_activation']

            def poll(port, session_id=session):
                # Polls in production are spaced apart; honor the discovery responder's limit.
                time.sleep(0.06)
                return poll_lan_activation(customer.public_key, code, session_id, port=port,
                                           targets=('127.0.0.1',))

            with serve_local(service, other_key, address='127.0.0.1', port=0) as port:
                self.assertIsNone(poll(port))
            context, _ = tls_identity()
            with patch('lan_service.tls_identity', return_value=(context, '0' * 64)):
                with serve_local(service, signer, address='127.0.0.1', port=0) as port:
                    self.assertIsNone(poll(port))
            self.assertFalse(service.pending())

            with serve_local(service, signer, address='127.0.0.1', port=0) as port:
                self.assertEqual(poll(port), {'token': None, 'pending': True})
                pending = client.get('/admin-api/pending', headers=headers).json['requests']
                local_id = pending[0]['id']
                self.assertEqual(pending[0]['source'], 'lan')
                self.assertEqual(client.post('/admin-api/activation', json={'local_id': local_id}).status_code, 401)
                self.assertFalse(customer.status()['active'])
                self.assertEqual(client.post('/admin-api/activation', headers=headers,
                                             json={'local_id': local_id}).status_code, 200)
                result = poll(port)
                self.assertFalse(result['pending'])
                self.assertIsNone(poll(port, secrets.token_hex(32))['token'])
                wrong_device = LicenseManager(edition, root / 'other', fingerprint=lambda: 'b' * 64)
                with self.assertRaises(LicenseError):
                    wrong_device.activate(result['token'])
                customer.activate(result['token'])
                self.assertTrue(customer.status()['active'])
