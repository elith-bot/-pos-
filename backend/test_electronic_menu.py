import unittest
from werkzeug.security import generate_password_hash
from app import create_app
from models import db, User, Table, Product, ActiveOrder


class ElectronicMenuTests(unittest.TestCase):
    def setUp(self):
        self.app = create_app({'TESTING': True, 'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:'})
        self.ctx = self.app.app_context()
        self.ctx.push()
        self.client = self.app.test_client()
        product = Product(name='Menu tea', selling_price=2000, purchase_price=500, stock_quantity=20)
        table = Table(table_number=42, name='Menu table')
        db.session.add_all([product, table, User(username='menu_owner', full_name='Owner', role='owner',
                            is_active=True, password_hash=generate_password_hash('testpass123'))])
        db.session.commit()
        self.product, self.table = product.id, table.id
        token = self.client.post('/api/auth/login', json={'username': 'menu_owner', 'password': 'testpass123'}).json['token']
        self.headers = {'Authorization': 'Bearer ' + token}

    def tearDown(self):
        db.session.remove()
        db.drop_all()
        self.ctx.pop()

    def test_menu_order_review_and_shared_account(self):
        self.assertEqual(self.client.get('/menu').status_code, 200)
        data = self.client.get(f'/menu/data?table={self.table}').json
        self.assertEqual(data['table_id'], self.table)
        payload = dict(table_id=self.table, request_key='a'*32,
                       items=[dict(product_id=self.product, quantity=2, unit_selling_price=1)])
        response = self.client.post('/menu/order', json=payload)
        self.assertEqual(response.status_code, 201, response.json)
        self.assertEqual(self.client.post('/menu/order', json=payload).json['id'], response.json['id'])
        self.assertIsNone(ActiveOrder.query.filter_by(table_id=self.table).first())
        queue = self.client.get('/api/menu/orders', headers=self.headers).json['orders']
        self.assertEqual(queue[0]['items'][0]['total'], 4000)
        accepted = self.client.post('/api/menu/orders', headers=self.headers,
                                    json={'id': response.json['id'], 'action': 'accept'})
        self.assertEqual(accepted.status_code, 200, accepted.json)
        self.assertEqual(ActiveOrder.query.filter_by(table_id=self.table).first().total_amount, 4000)
        self.assertEqual(self.client.post('/api/menu/orders', headers=self.headers,
            json={'id': response.json['id'], 'action': 'accept'}).status_code, 409)

    def test_visibility_and_links(self):
        result = self.client.put('/api/menu/manage', headers=self.headers, json={
            'enabled': True, 'games': False, 'hidden_products': [self.product],
            'public_origin': 'https://example.com'})
        self.assertEqual(result.status_code, 200, result.json)
        link = next(t for t in result.json['links'] if t['id'] == self.table)
        self.assertEqual(link['url'], f'https://example.com/menu?table={self.table}')
        self.assertTrue(link['qr'])
        data = self.client.get(f'/menu/data?table={self.table}').json
        self.assertNotIn(self.product, [p['id'] for p in data['products']])
        rejected = self.client.post('/menu/order', json=dict(table_id=self.table, request_key='b'*32,
            items=[dict(product_id=self.product, quantity=1)]))
        self.assertEqual(rejected.status_code, 400)
