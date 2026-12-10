"""Exercise a root, a floor cashier and an ordinary cashier over pinned TLS."""
import json
import socket
import unittest

from werkzeug.security import generate_password_hash

from app import create_app
from cashier_network import SERVICE
from models import Product, User, db


class CashierNetworkTest(unittest.TestCase):
    def make_device(self, **overrides):
        app = create_app({
            'TESTING': True,
            'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:',
            'CASHIER_LINK_BIND': '127.0.0.1',
            'CASHIER_LINK_PORT': 0,
            **overrides,
        })
        link = app.extensions['cashier_link']
        self.addCleanup(link.stop)
        return app, app.test_client(), link

    def login(self, client, username='admin'):
        result = client.post('/api/auth/login', json={'username': username, 'password': 'admin123'})
        self.assertEqual(result.status_code, 200, result.json)
        return {'Authorization': 'Bearer ' + result.json['token']}

    def settings(self, client, headers, action, expected=200, **data):
        response = client.post('/api/cashier-link', headers=headers,
                               json=dict(action=action, **data))
        self.assertEqual(response.status_code, expected, response.json)
        return response.json

    def pair(self, child, child_headers, main, main_headers, expected=200):
        _, cashier, link = child
        _, main_cashier, main_link = main
        code = self.settings(main_cashier, main_headers, 'invite')['code']
        main_id = main_link.state['id']
        link.found[main_id] = dict(id=main_id, name=main_link.state['name'],
                                   address='127.0.0.1', port=main_link.port)
        return self.settings(cashier, child_headers, 'connect', expected, id=main_id, code=code)

    def test_three_levels_share_the_root_database_and_block_circular_connections(self):
        main = self.make_device()
        floor = self.make_device()
        till = self.make_device()
        main_headers, floor_headers, till_headers = [self.login(device[1]) for device in (main, floor, till)]
        self.settings(main[1], main_headers, 'host', name='الإدارة', enabled=True)
        self.pair(floor, floor_headers, main, main_headers)
        floor_headers = self.login(floor[1])
        self.settings(floor[1], floor_headers, 'host', name='الطابق الأول', enabled=True)
        self.pair(till, till_headers, floor, floor_headers)
        till_headers = self.login(till[1])

        response = till[1].post('/api/products', headers=till_headers, json={
            'name': 'قطعة اختبار', 'barcode': 'FLOOR-TEST-1',
            'selling_price': 500, 'stock_quantity': 1,
        })
        self.assertEqual(response.status_code, 201, response.json)
        product = response.json.get('id') or response.json['product']['id']
        for device, headers in ((main, main_headers), (floor, floor_headers)):
            self.assertEqual(device[1].get('/api/products/barcode/FLOOR-TEST-1',
                                           headers=headers).status_code, 200)
        target_path = '/api/sales/checkout-target'
        target = main[1].get(target_path, headers=main_headers).json['target']
        for device, headers in ((floor, floor_headers), (till, till_headers)):
            self.assertEqual(device[1].get(target_path, headers=headers).json['target'], target)
        checkout = {
            'items': [{'product_id': product, 'quantity': 1}], 'checkout_key': 'network-floor-test',
            'checkout_target': target,
        }
        sale = till[1].post('/api/sales', headers=till_headers, json=checkout)
        self.assertEqual(sale.status_code, 201, sale.json)
        retry = till[1].post('/api/sales', headers=till_headers, json=checkout)
        self.assertEqual(retry.status_code, 200, retry.json)
        self.assertEqual(retry.json['sale']['id'], sale.json['sale']['id'])
        with main[0].app_context():
            self.assertEqual(db.session.get(Product, product).stock_quantity, 0)
        self.assertEqual(main[1].put(f'/api/products/{product}', headers=main_headers,
                                    json={'stock_quantity': 7}).status_code, 200)
        from_root = till[1].get('/api/products/barcode/FLOOR-TEST-1', headers=till_headers)
        self.assertEqual(from_root.json['product']['stock_quantity'], 7)
        for app, _, _ in (floor, till):
            with app.app_context():
                self.assertIsNone(Product.query.filter_by(barcode='FLOOR-TEST-1').first())

        self.pair(main, main_headers, floor, floor_headers, expected=409)
        self.assertIsNone(main[2].state['upstream'])
        blocked = main[1].get('/api/products', headers=main_headers,
                              environ_overrides={'REMOTE_ADDR': '192.168.1.31'})
        self.assertEqual(blocked.status_code, 403)
        snapshot = main[1].get('/api/sync/snapshot', environ_overrides={'REMOTE_ADDR': '192.168.1.31'})
        self.assertEqual(snapshot.status_code, 403)

        main[2].stop()
        offline = till[1].post('/api/sales', headers=till_headers, json={
            'items': [{'product_id': product, 'quantity': 1}], 'checkout_key': 'network-offline-test',
        })
        self.assertEqual(offline.status_code, 503, offline.json)

    def test_roles_can_have_each_option_independently(self):
        app, client, _ = self.make_device()
        owner = self.login(client)
        for name, permission in [('host-only', 'network.host'), ('connect-only', 'network.connect')]:
            role = client.post('/api/roles', headers=owner, json={'name': name, 'permissions': [permission]})
            self.assertEqual(role.status_code, 201, role.json)
            with app.app_context():
                db.session.add(User(username=name, full_name=name, role=role.json['role']['id'], is_active=True,
                                    password_hash=generate_password_hash('admin123')))
                db.session.commit()
        host, connect = self.login(client, 'host-only'), self.login(client, 'connect-only')
        self.assertNotIn('upstream', client.get('/api/cashier-link', headers=host).json)
        self.assertNotIn('host', client.get('/api/cashier-link', headers=connect).json)
        self.settings(client, host, 'discover', expected=403)
        self.settings(client, connect, 'host', expected=403, enabled=True, name='اختبار')

    def test_only_enabled_cashiers_advertise_on_the_local_network(self):
        _, client, link = self.make_device(CASHIER_LINK_DISCOVERY=True, CASHIER_DISCOVERY_PORT=0)
        headers = self.login(client)
        self.settings(client, headers, 'host', name='كاشير الطابق', enabled=True)
        address = link.discovery_socket.getsockname()
        nonce = '9' * 32
        probe = json.dumps({'service': SERVICE, 'nonce': nonce}).encode()
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.settimeout(1)
            udp.sendto(probe, address)
            message = json.loads(udp.recv(768))
            self.assertEqual(message, {
                'service': SERVICE, 'nonce': nonce, 'id': link.state['id'],
                'name': 'كاشير الطابق', 'port': link.port,
            })
            self.settings(client, headers, 'host', name='كاشير الطابق', enabled=False)
            self.assertIsNone(link.discovery_socket)
            self.assertIsNone(link.server)
