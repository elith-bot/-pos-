import unittest

from app import create_app
from demo_inventory import CATEGORY, seed_demo


class DemoInventoryTests(unittest.TestCase):
    def setUp(self):
        app = create_app(dict(TESTING=True, SQLALCHEMY_DATABASE_URI='sqlite:///:memory:',
                              DATABASE_TYPE='sqlite', LICENSE_REQUIRED=False, TOPOLOGY={}))
        self.app = app
        self.assertEqual(seed_demo(app), 18)
        self.client = app.test_client()
        token = self.client.post('/api/auth/login', json={'username': 'admin', 'password': 'admin123'}).json['token']
        self.headers = {'Authorization': f'Bearer {token}'}

    def call(self, method, path, data=None, status=200):
        result = self.client.open(path, method=method, json=data, headers=self.headers)
        self.assertEqual(result.status_code, status, result.json)
        return result.json

    def product(self, number):
        return self.call('GET', f'/api/products/barcode/QA-{number:02}')['product']

    def item(self, number, quantity, variant=None):
        product = self.product(number)
        item = dict(product_id=product['id'], quantity=quantity)
        if variant is not None:
            item['variant_id'] = product['variants'][variant]['id']
        return item

    def sell(self, key, item, status=201):
        return self.call('POST', '/api/sales', dict(items=[item], checkout_key=key), status)

    def test_number_weight_measurements_and_repeat_seed(self):
        rows = self.call('GET', '/api/products')['products']
        self.assertEqual(sum(row['category'] == CATEGORY for row in rows), 19)
        for number, quantity, variant, price in [
            (1, 2, None, 1000), (3, 250, None, 1000),
            (5, 1, 0, 2500), (6, 1, 0, 2500), (7, 1, 1, 3500),
            (8, 1, 0, 25000), (9, 1, 2, 2500), (10, 100, 1, 1200),
        ]:
            with self.subTest(number=number):
                result = self.sell(f'scenario-{number}', self.item(number, quantity, variant))
                self.assertEqual(result['sale']['total_selling_amount'], price)
        for number, variant in [(2, None), (4, None), (6, 1), (9, 3)]:
            self.sell(f'empty-{number}', self.item(number, 1, variant), status=400)
        for index, price in [(1, 1500), (2, 1250)]:
            split = self.call('GET', f'/api/products/barcode/QA-18-{index}')['product']
            self.assertFalse(split['has_variants'])
            self.assertEqual(split['selling_price'], price)

        seed_demo(self.app)
        self.assertEqual(self.product(1)['stock_quantity'], 22)
        self.assertEqual(self.product(3)['stock_quantity'], 6000)
        self.assertEqual(self.product(5)['stock_quantity'], 9)
        self.assertEqual(self.product(10)['variants'][1]['stock_quantity'], 850)
        self.assertEqual(len(self.call('GET', '/api/inventory/receipts')['receipts']), 8)

    def test_kitchen_table_takeaway_and_recipe_shortages(self):
        table = self.call('GET', '/api/tables')['tables'][0]
        items = [self.item(11, 1), self.item(13, 1), self.item(14, 1, 1), self.item(15, 1, 1)]
        order = dict(items=items, table_id=table['id'])
        self.call('POST', f"/api/tables/{table['id']}/order", {'items': items})
        sent = self.call('POST', '/api/kitchen/send', order)
        self.assertEqual(sent['added'], 4)
        self.assertEqual(self.call('POST', '/api/kitchen/send', order)['added'], 0)
        self.assertEqual(self.product(13)['stock_quantity'], 12)
        ticket = next(row for row in self.call('GET', '/api/kitchen/orders')['orders']
                      if row['id'] == sent['id'])
        for line in ticket['lines']:
            path = f"/api/kitchen/lines/{line['id']}"
            self.call('POST', path, {'state': 'preparing'})
            self.call('POST', path, {'state': 'ready'})
        sale = self.call('POST', '/api/sales', dict(order, checkout_key='demo-table'), 201)['sale']
        self.assertEqual(sale['order_type'], 'table')
        self.assertGreater(sale['total_purchase_cost'], 0)

        self.assertEqual(self.product(16)['stock_quantity'], 1)
        self.assertEqual(self.product(17)['stock_quantity'], 0)
        takeaway = dict(items=[self.item(12, 300), self.item(16, 1)])
        sent = self.call('POST', '/api/kitchen/send', takeaway)
        self.assertEqual(self.product(16)['stock_quantity'], 0)
        ticket = next(row for row in self.call('GET', '/api/kitchen/orders')['orders']
                      if row['id'] == sent['id'])
        for line in ticket['lines']:
            self.call('POST', f"/api/kitchen/lines/{line['id']}", {'state': 'cancelled'})
        self.call('DELETE', '/api/kitchen/draft')
        self.assertEqual(self.product(16)['stock_quantity'], 1)
        mango = next(row for row in self.call('GET', '/api/inventory/materials')['materials']
                     if row['name'] == 'تجربة — لبّ مانجو')
        self.call('POST', f"/api/inventory/materials/{mango['id']}/supply",
                  dict(quantity=300, unit='g', total_cost=1500, receipt_key='demo-mango'), 201)
        self.assertEqual(self.product(17)['stock_quantity'], 2)
        self.sell('demo-mango-sale', self.item(17, 1))
        self.assertEqual(self.product(17)['stock_quantity'], 1)

    def test_queue_handles_two_unpaid_takeaway_orders_and_idempotent_checkout(self):
        first = dict(items=[self.item(13, 1), self.item(1, 2)],
                     request_id='firstorder01', global_discount=100)
        second = dict(items=[self.item(13, 2)], request_id='secondorder2')
        first_id = self.call('POST', '/api/kitchen/send', first)['id']
        second_id = self.call('POST', '/api/kitchen/send', second)['id']
        self.assertNotEqual(first_id, second_id)
        self.assertEqual(self.call('POST', '/api/kitchen/send', first)['id'], first_id)
        self.assertIsNone(self.call('GET', '/api/kitchen/draft')['draft'])
        self.assertEqual(self.product(13)['stock_quantity'], 12)
        queue = self.call('GET', '/api/kitchen/checkout-queue')['orders']
        self.assertEqual([row['id'] for row in queue], [second_id, first_id])
        self.assertEqual((queue[1]['total'], queue[1]['extras'][0]['quantity']), (4400, 2))
        self.call('POST', '/api/sales', {'kitchen_ticket_id': first_id}, 400)

        ticket = next(row for row in self.call('GET', '/api/kitchen/orders')['orders']
                      if row['id'] == first_id)
        line = f"/api/kitchen/lines/{ticket['lines'][0]['id']}"
        self.call('POST', line, {'state': 'preparing'})
        body = {'kitchen_ticket_id': first_id, 'items': [self.item(1, 1)], 'global_discount': 0}
        sale = self.call('POST', '/api/sales', body, 201)['sale']
        self.assertEqual(sale['total_selling_amount'], 4500)
        self.assertEqual(sale['total_discount'], 100)
        self.assertEqual(self.product(1)['stock_quantity'], 22)
        self.assertEqual(self.call('POST', '/api/sales', body)['sale']['id'], sale['id'])
        self.assertEqual(self.call('POST', '/api/kitchen/send', first)['id'], first_id)
        self.assertEqual(self.product(13)['stock_quantity'], 12)
        self.call('POST', line, {'state': 'ready'})
        self.assertEqual([row['id'] for row in self.call('GET', '/api/kitchen/checkout-queue')['orders']],
                         [second_id])

        ticket = next(row for row in self.call('GET', '/api/kitchen/orders')['orders']
                      if row['id'] == second_id)
        self.call('POST', f"/api/kitchen/lines/{ticket['lines'][0]['id']}", {'state': 'cancelled'})
        self.call('DELETE', f'/api/kitchen/checkout-queue/{second_id}')
        self.assertEqual(self.call('GET', '/api/kitchen/checkout-queue')['orders'], [])
        self.assertEqual(self.product(13)['stock_quantity'], 14)

        third = dict(items=[self.item(13, 1), self.item(1, 1)], request_id='thirdorder03')
        third_id = self.call('POST', '/api/kitchen/send', third)['id']
        line = next(row for row in self.call('GET', '/api/kitchen/orders')['orders']
                    if row['id'] == third_id)['lines'][0]
        self.call('POST', f"/api/kitchen/lines/{line['id']}", {'state': 'cancelled'})
        remaining = self.call('GET', '/api/kitchen/checkout-queue')['orders'][0]
        self.assertTrue(remaining['payable'])
        self.assertEqual(remaining['total'], 500)
        paid = self.call('POST', '/api/sales', {'kitchen_ticket_id': third_id}, 201)['sale']
        self.assertEqual((paid['total_selling_amount'], len(paid['items'])), (500, 1))
        self.assertEqual(self.product(1)['stock_quantity'], 21)

    def test_catalog_combines_arabic_words_variant_attributes_and_price(self):
        def search(query):
            from urllib.parse import urlencode
            return [row['barcode'] for row in self.call('GET', '/api/products?' + urlencode({'search': query}))['products']]

        self.assertEqual(search('فانيلا كوكيز بسعر ١٬٢٥٠'), ['QA-18-2'])
        self.assertEqual(search('M أسود قبعة'), ['QA-09'])
        self.assertEqual(search('أبيض أسود قبعة'), [])
        self.assertEqual(search('كابتشينو كببير ٤٥٠٠'), ['QA-14'])
        self.assertEqual(search('أقل من ٣١٠٠ صغير كابتشينو'), ['QA-14'])
        self.assertEqual(search('حذاء ٤٠ ٢٨٠٠٠'), [])
        self.assertEqual(search('مانجو نافد'), ['QA-17'])
        self.assertEqual(search('QA-10-2'), ['QA-10'])
