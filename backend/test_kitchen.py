import unittest

from werkzeug.security import generate_password_hash

from app import create_app
from models import db, User
from system_settings import preset, validate_settings


class KitchenTests(unittest.TestCase):
    def setUp(self):
        app = create_app(dict(TESTING=True, SQLALCHEMY_DATABASE_URI='sqlite:///:memory:'))
        with app.app_context():
            db.session.add(User(username='test-owner', full_name='Test owner', role='owner',
                               is_active=True, password_hash=generate_password_hash('synthetic-test')))
            db.session.commit()
        self.client = app.test_client()
        token = self.client.post('/api/auth/login', json={'username': 'test-owner', 'password': 'synthetic-test'}).json['token']
        self.headers = {'Authorization': f'Bearer {token}'}
        self.call('put', '/api/settings', {'revision': 0, 'settings': preset('restaurant')})

    def call(self, method, path, data=None, status=200):
        result = self.client.open(path, method=method.upper(), json=data, headers=self.headers)
        self.assertEqual(result.status_code, status, result.json)
        return result.json

    def test_recipe_stock_supply_prep_checkout_and_waste(self):
        self.call('post', '/api/inventory/materials', {'name': 'Milk', 'unit': 'ml'}, 201)
        material = self.call('get', '/api/inventory/materials')['materials'][0]
        material_path = f"/api/inventory/materials/{material['id']}/supply"
        receipt = dict(quantity=1, unit='l', total_cost=5000, receipt_key='supply-test')
        self.call('post', material_path, receipt, 201)
        self.call('post', material_path, receipt, 201)
        self.assertEqual(len(self.call('get', '/api/expenses')['expenses']), 1)

        product = self.call('post', '/api/products', dict(name='Latte', selling_price=3000,
            has_variants=True, variants=[dict(name='Small', barcode='TEST-S', selling_price=3000),
                                        dict(name='Large', barcode='TEST-L', selling_price=3000)],
            prep_config=dict(recipe_stock=True, needs_prep=True, recipes={
                '0': {str(material['id']): 200}, '1': {str(material['id']): 400}})), 201)['product']
        small, large = product['variants']
        self.assertEqual((small['stock_quantity'], large['stock_quantity']), (5, 2))
        self.assertEqual(self.call('get', '/api/products/barcode/TEST-S')['variant']['stock_quantity'], 5)
        self.call('post', '/api/products/%d/restock' % product['id'], {'added_quantity': 1}, 409)

        table = self.call('post', '/api/tables', {'count': 1}, 201)['tables'][0]
        table_path = f"/api/tables/{table['id']}/order"
        items = [{'product_id': product['id'], 'variant_id': large['id'], 'quantity': 2}]
        self.call('post', table_path, {'items': items})
        send = dict(items=items, table_id=table['id'], note='No sugar')
        self.assertEqual(self.call('post', '/api/kitchen/send', send)['added'], 1)
        self.assertEqual(self.call('post', '/api/kitchen/send', send)['added'], 0)
        self.assertEqual(self.call('get', '/api/products/barcode/TEST-S')['variant']['stock_quantity'], 1)
        self.call('post', '/api/kitchen/send', {'items': [dict(product_id=product['id'], variant_id=small['id'], quantity=2)]}, 400)
        self.call('post', table_path, {'items': []}, 400)
        sale_body = dict(items=items, table_id=table['id'], checkout_key='kitchen-table-sale')
        self.call('post', '/api/sales', sale_body, 400)
        first = self.call('get', '/api/kitchen/orders')['orders'][0]['lines'][0]
        first_path = f"/api/kitchen/lines/{first['id']}"
        self.call('post', first_path, {'state': 'preparing'})
        self.call('post', first_path, {'state': 'preparing'})
        self.call('post', first_path, {'state': 'ready'})
        sold = self.call('post', '/api/sales', sale_body, 201)['sale']
        self.assertEqual(sold['total_purchase_cost'], 4000)
        self.assertEqual(self.call('post', '/api/sales', sale_body)['sale']['id'], sold['id'])

        direct = {'items': [{'product_id': product['id'], 'variant_id': small['id'], 'quantity': 1}]}
        self.call('post', '/api/kitchen/send', direct)
        new_line = self.call('get', '/api/kitchen/orders')['orders'][0]['lines'][0]
        new_path = f"/api/kitchen/lines/{new_line['id']}"
        off = self.call('get', '/api/settings')
        off['settings']['kitchen_enabled'] = False
        self.call('put', '/api/settings', off, 409)
        self.call('post', new_path, {'state': 'cancelled'})
        self.call('delete', '/api/kitchen/draft')
        self.assertEqual(self.call('get', '/api/products/barcode/TEST-S')['variant']['stock_quantity'], 1)
        self.call('post', '/api/kitchen/send', direct)
        new_line = self.call('get', '/api/kitchen/orders')['orders'][0]['lines'][0]
        new_path = f"/api/kitchen/lines/{new_line['id']}"
        self.call('post', new_path, {'state': 'preparing'})
        self.call('post', new_path, {'state': 'cancelled'})
        self.call('delete', '/api/kitchen/draft')
        self.assertEqual(self.call('get', '/api/products/barcode/TEST-S')['variant']['stock_quantity'], 0)
        stats = self.call('get', '/api/stats')['stats']
        self.assertEqual((stats['total_supply'], stats['kitchen_waste_cost'], stats['final_net_profit']), (5000, 1000, 1000))
        movement_path = f"/api/inventory/materials/{material['id']}/movements"
        self.assertEqual([row['action'] for row in self.call('get', movement_path)['movements']],
                         ['waste', 'start', 'reserve', 'release', 'reserve', 'start', 'reserve', 'supply'])
        self.call('put', '/api/settings', off)

    def test_update_quantity_mode_and_recipes_atomically(self):
        self.call('post', '/api/inventory/materials', {'name': 'Coffee', 'unit': 'g'}, 201)
        material_id = str(self.call('get', '/api/inventory/materials')['materials'][0]['id'])
        product = self.call('post', '/api/products', dict(name='Coffee portions', is_weight=True,
            stock_quantity=12, has_variants=True, shared_stock=True,
            shared_prices=False, variants=[dict(name='Small', selling_price=1000)]), 201)['product']
        path = f"/api/products/{product['id']}"
        small_id = product['variants'][0]['id']
        update = dict(is_weight=False, variants=[dict(name='Large', selling_price=2000),
                                                  dict(id=small_id, name='Small', selling_price=1000)],
                      prep_config=dict(recipe_stock=True, needs_prep=True,
                                       recipes={'0': {material_id: 40}}))
        self.call('put', path, update, 400)
        original = self.call('get', '/api/products')['products'][0]
        self.assertTrue(original['is_weight'])
        self.assertEqual(len(original['variants']), 1)

        update['prep_config']['recipes']['1'] = {material_id: 20}
        edited = self.call('put', path, update)['product']
        self.assertTrue(edited['recipe_stock'])
        self.assertEqual(edited['physical_stock_quantity'], 12)
        small, large = edited['variants']
        self.assertEqual((small['selling_price'], large['selling_price']), (1000, 2000))
        rules = self.call('get', f"/api/inventory/products/{product['id']}")
        self.assertEqual(rules['recipes'], {str(small_id): {material_id: 20},
                                            str(large['id']): {material_id: 40}})

        physical = self.call('put', path, dict(is_weight=True, stock_quantity=15,
            prep_config=dict(recipe_stock=False, needs_prep=True)))['product']
        self.assertTrue(physical['is_weight'])
        self.assertFalse(physical['recipe_stock'])
        self.assertTrue(physical['needs_prep'])
        self.assertEqual(physical['stock_quantity'], 15)

    def test_older_settings_and_regular_inventory(self):
        old = preset('general')
        del old['kitchen_enabled'], old['tabs']['inventory']
        self.assertFalse(validate_settings(old)['tabs']['inventory'])
        product = self.call('post', '/api/products', dict(name='Bottle', stock_quantity=3, selling_price=1000), 201)['product']
        self.call('post', '/api/sales', dict(checkout_key='regular-stock', items=[{'product_id': product['id'], 'quantity': 1}]), 201)
        self.assertEqual(self.call('get', '/api/products')['products'][0]['stock_quantity'], 2)
