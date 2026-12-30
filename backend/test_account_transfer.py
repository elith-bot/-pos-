import unittest
from werkzeug.security import generate_password_hash
from app import create_app
from models import db, User, Table, Product
from timed_games import GameSession


class AccountTransferTests(unittest.TestCase):
    def setUp(self):
        self.app = create_app({'TESTING': True, 'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:'})
        self.ctx = self.app.app_context()
        self.ctx.push()
        self.client = self.app.test_client()
        db.session.add(User(username='transfer_owner', full_name='Owner', role='owner',
                            is_active=True, password_hash=generate_password_hash('testpass123')))
        product = Product(name='Transfer tea', selling_price=1000, purchase_price=300, stock_quantity=50)
        db.session.add_all([Table(table_number=1), Table(table_number=2), product])
        db.session.commit()
        self.product = product.id
        token = self.client.post('/api/auth/login', json={'username': 'transfer_owner', 'password': 'testpass123'}).json['token']
        self.headers = {'Authorization': 'Bearer ' + token}

    def tearDown(self):
        db.session.remove()
        db.drop_all()
        self.ctx.pop()

    def save(self, table, quantities, discount=0):
        result = self.client.post(f'/api/tables/{table}/order', headers=self.headers, json={
            'items': [{'product_id': self.product, 'quantity': q} for q in quantities],
            'global_discount': discount})
        self.assertEqual(result.status_code, 200, result.json)

    def order(self, table):
        return self.client.get(f'/api/tables/{table}/order', headers=self.headers).json

    def transfer(self, **options):
        revisions = {str(i): self.order(i)['revision'] for i in (1, 2)}
        return self.client.post('/api/tables/2/order', headers=self.headers,
                                json=dict(operation='transfer', source_id=1, destination_id=2, revisions=revisions, **options))

    def test_partial_merge_preserves_discount_and_game(self):
        self.save(1, [1, 3], 400)
        self.save(2, [2], 100)
        game = GameSession(station_name='Device', game='billiards', hourly_rate=6000,
                           started_at=1000, state='finished', stopped_at=1060, table_id=1)
        db.session.add(game)
        db.session.commit()
        result = self.transfer(indices=[0], session_ids=[game.id])
        self.assertEqual(result.status_code, 200, result.json)
        self.assertEqual(self.order(1)['order']['total_amount'], 2700)
        self.assertEqual(self.order(2)['order']['total_amount'], 2800)
        self.assertEqual(db.session.get(GameSession, game.id).table_id, 2)

    def test_full_merge_and_stale_revision(self):
        self.save(1, [1])
        self.save(2, [2])
        stale = {str(i): self.order(i)['revision'] for i in (1, 2)}
        self.save(2, [3])
        rejected = self.client.post('/api/tables/2/order', headers=self.headers,
            json={'operation': 'transfer', 'source_id': 1, 'destination_id': 2, 'revisions': stale})
        self.assertEqual(rejected.status_code, 409)
        result = self.transfer()
        self.assertEqual(result.status_code, 200, result.json)
        self.assertFalse(self.order(1)['has_order'])
        self.assertEqual(self.order(2)['order']['total_amount'], 4000)

    def test_direct_cart_partial_transfer(self):
        self.save(2, [2])
        result = self.client.post('/api/tables/2/order', headers=self.headers, json={
            'operation': 'transfer', 'source_id': None, 'destination_id': 2,
            'revisions': {'2': self.order(2)['revision']},
            'items': [{'product_id': self.product, 'quantity': 1},
                      {'product_id': self.product, 'quantity': 3}],
            'global_discount': 400, 'indices': [0], 'session_ids': []})
        self.assertEqual(result.status_code, 200, result.json)
        self.assertEqual(result.json['remaining_discount'], 300)
        self.assertEqual(self.order(2)['order']['total_amount'], 2900)
