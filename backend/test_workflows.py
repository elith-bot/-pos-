import unittest
from datetime import datetime
from unittest.mock import patch
from werkzeug.security import generate_password_hash
from app import create_app
from receipt_printing import _render_lines, _TableLine
from models import db, User, Product, Sale, Table, AuthSession

class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.app = create_app({'TESTING': True, 'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:'})
        self.ctx = self.app.app_context()
        self.ctx.push()
        self.client = self.app.test_client()
        for name, role in [('cash', 'cashier'), ('manager', 'admin'), ('owner', 'owner')]:
            db.session.add(User(username=name, full_name=name, role=role, is_active=True,
                password_hash=generate_password_hash('testpass123')))
        product = Product(name='Weighted', purchase_price=6000, selling_price=10000,
            stock_quantity=5000, is_weight=True, weight_unit_grams=1000)
        db.session.add(product)
        db.session.add(Table(table_number=1))
        db.session.commit()
        self.product = product.id
        self.tokens = {}
        for name in ['admin', 'cash', 'manager', 'owner']:
            response = self.client.post('/api/auth/login', json={'username':name,
                'password':'admin123' if name == 'admin' else 'testpass123'})
            self.tokens[name] = {'Authorization':'Bearer ' + response.json['token']}

    def tearDown(self):
        db.session.remove()
        db.drop_all()
        self.ctx.pop()

    def cart(self):
        return {'items':[{'product_id':self.product,'quantity':500,
            'unit_selling_price':10000,'unit_purchase_price':1,'discount':1000}],
            'global_discount':500}

    def test_permissions_and_private_costs(self):
        self.assertEqual(self.client.get('/api/products').status_code,401)
        for path in ['/api/users','/api/stats','/api/expenses','/api/sales']:
            self.assertEqual(self.client.get(path,headers=self.tokens['cash']).status_code,403)
        products=self.client.get('/api/products',headers=self.tokens['cash']).json['products']
        self.assertNotIn('purchase_price',products[0])
        self.assertEqual(self.client.post('/api/auth/request-otp',json={'username':'admin'}).status_code,401)

    def test_role_hierarchy_and_revocation(self):
        cash=User.query.filter_by(username='cash').first()
        owner=User.query.filter_by(username='owner').first()
        manager=User.query.filter_by(username='manager').first()
        self.assertEqual(self.client.put(f'/api/users/{owner.id}/role',headers=self.tokens['manager'],json={'role':'cashier'}).status_code,403)
        self.assertEqual(self.client.put(f'/api/users/{manager.id}/toggle-active',headers=self.tokens['manager']).status_code,403)
        self.assertEqual(self.client.put(f'/api/users/{cash.id}/toggle-active',headers=self.tokens['manager']).status_code,200)
        self.assertEqual(self.client.get('/api/products',headers=self.tokens['cash']).status_code,401)

    def test_weighted_table_checkout_and_idempotency(self):
        body=self.cart()
        self.assertEqual(self.client.post('/api/tables/1/order',headers=self.tokens['cash'],json=body).status_code,200)
        order=self.client.get('/api/tables/1/order',headers=self.tokens['cash']).json['order']
        self.assertEqual(order['total_amount'],4000)
        self.assertEqual(order['cart_state']['global_discount'],500)
        self.assertEqual(self.client.get('/api/tables',headers=self.tokens['cash']).json['tables'][0]['total_price'],4000)
        body.update(table_id=1,checkout_key='test-one',cashier_name='forged')
        response=self.client.post('/api/sales',headers=self.tokens['cash'],json=body)
        self.assertEqual(response.status_code,201,response.json)
        sale=Sale.query.one()
        self.assertEqual(sale.cashier_name,'cash')
        self.assertEqual(sale.total_purchase_cost,3000)
        self.assertEqual(sale.net_profit,1000)
        self.assertEqual(sale.order_type, 'table')
        self.assertEqual(sale.table_name, 'طاولة 1')
        # Sale metadata remains historical even if the catalogue unit changes.
        db.session.get(Product,self.product).weight_unit_grams = 500
        db.session.commit()
        detail = sale.to_dict()['items'][0]
        self.assertTrue(detail['is_weight'])
        self.assertEqual(detail['weight_unit_grams'], 1000)
        self.assertEqual(detail['gross_amount'], 5000)
        self.assertEqual(detail['discount_amount'], 1000)
        self.assertEqual(detail['total_purchase_cost'], 3000)
        self.assertNotIn('total_purchase_cost', response.json['sale'])
        self.assertNotIn('profit', response.json['sale']['items'][0])
        self.assertNotIn('total_purchase_cost', response.json['sale']['items'][0])
        for role in ['admin', 'manager', 'owner']:
            report = self.client.get('/api/stats?period=all', headers=self.tokens[role])
            self.assertEqual(report.status_code, 200)
            self.assertEqual(report.json['sales'][0]['items'][0]['gross_amount'], 5000)
            self.assertEqual(report.json['sales'][0]['net_profit'], 1000)
        self.assertEqual(sum(i.profit for i in sale.items),1000)
        self.assertEqual(db.session.get(Product,self.product).stock_quantity,4500)
        self.assertEqual(self.client.post('/api/sales',headers=self.tokens['cash'],json=body).status_code,200)
        self.assertEqual(Sale.query.count(),1)
        self.assertFalse(db.session.get(Table,1).is_active)

    def test_print_receipt_uses_confirmed_sale_and_respects_cashier_access(self):
        cash = self.tokens['cash']
        owner = self.tokens['owner']
        sale = self.client.post('/api/sales', headers=cash,
                                json=dict(self.cart(), checkout_key='printed-sale')).json['sale']
        other_sale = self.client.post('/api/sales', headers=owner,
                                      json=dict(self.cart(), checkout_key='other-sale')).json['sale']
        path = f"/api/sales/{sale['id']}/print-receipt"
        receipt = dict(printer_name='Thermal', paper_mm=58, tz_offset=180)
        with patch('app.available_printers', return_value=(['Thermal'], 'Thermal')), patch('app.print_receipt') as printer:
            self.assertEqual(self.client.get('/api/sales/receipt-printers', headers=cash).json['printers'], ['Thermal'])
            self.assertEqual(self.client.post(path, json=receipt).status_code, 401)
            self.assertEqual(self.client.post(f"/api/sales/{other_sale['id']}/print-receipt",
                                              headers=cash, json=receipt).status_code, 404)
            self.assertEqual(self.client.post(path, headers=cash, json=dict(receipt, paper_mm=100)).status_code, 400)
            self.assertEqual(self.client.post(path, headers=cash, json=dict(receipt, printer_name='Offline')).status_code, 503)
            printer.assert_not_called()
            self.assertEqual(self.client.post(path, headers=cash, json=receipt).status_code, 200)
            name, paper, rows, sale_id = printer.call_args.args
            self.assertEqual((name, paper, sale_id), ('Thermal', 58, sale['id']))
            self.assertEqual(rows[0], ('Moon POS', 'title'))
            self.assertEqual(rows[1][1], 'business')
            self.assertIn((('المنتج', 'الكمية', 'سعر الوحدة', 'الخصم', 'السعر الإجمالي'), 'table_heading'), rows)
            self.assertIn((('Weighted', '500 غ', '10,000/كغ', '1,000', '4,000'), 'table_row'), rows)
            for width in (384, 576):
                weighted = next(line for line in _render_lines(rows, width)
                                if isinstance(line, _TableLine) and line.cells[0] == 'Weighted')
                self.assertTrue(weighted.top_border and weighted.bottom_border)
            self.assertIn(('الإجمالي: 4,000 د.ع', 'strong'), rows)
            self.assertEqual(self.client.post(path, headers=owner, json=dict(receipt, paper_mm=80)).status_code, 200)
            self.assertEqual(printer.call_args.args[1], 80)
        self.assertEqual(Sale.query.count(), 2)

    def test_bad_amounts_and_stock_rollback(self):
        for qty in [-1,0,6000,float('nan')]:
            body=self.cart()
            body['items'][0]['quantity']=qty
            body['checkout_key']='bad'
            self.assertEqual(self.client.post('/api/sales',headers=self.tokens['cash'],json=body).status_code,400)
            self.assertEqual(Sale.query.count(),0)
            self.assertEqual(db.session.get(Product,self.product).stock_quantity,5000)

    def test_queued_table_checkout_is_bound_to_database_and_table_revision(self):
        headers = self.tokens['cash']
        path = '/api/sales/checkout-target'
        self.assertEqual(self.client.get(path).status_code, 401)
        target = self.client.get(path, headers=headers).json['target']
        self.assertEqual(self.client.get(path, headers=headers).json['target'], target)
        table_path = '/api/tables/1/order'
        first = self.client.get(table_path, headers=headers).json
        body = dict(self.cart(), table_id=1, checkout_key='pending-table',
                    table_revision=first['revision'], checkout_target='other-store')
        wrong_store = self.client.post('/api/sales', headers=headers, json=body)
        self.assertEqual(wrong_store.json['checkout_result'], 'different_target')
        self.assertEqual(Sale.query.count(), 0)

        saved = self.client.post(table_path, headers=headers, json=self.cart())
        body['checkout_target'] = target
        stale = self.client.post('/api/sales', headers=headers, json=body)
        self.assertEqual(stale.json['checkout_result'], 'review')
        self.assertEqual(Sale.query.count(), 0)
        self.assertTrue(db.session.get(Table, 1).is_active)

        body.update(table_revision=saved.json['revision'], checkout_key='fresh-table')
        sold = self.client.post('/api/sales', headers=headers, json=body)
        self.assertEqual(sold.status_code, 201, sold.json)
        replay = self.client.post('/api/sales', headers=headers, json=body)
        self.assertEqual(replay.status_code, 200, replay.json)
        self.assertEqual(replay.json['sale']['id'], sold.json['sale']['id'])
        self.assertEqual(db.session.get(Product, self.product).stock_quantity, 4500)
        self.assertFalse(db.session.get(Table, 1).is_active)

    def test_today_report_after_checkout_and_local_day_boundary(self):
        def report(period='today'):
            response = self.client.get('/api/stats', query_string={
                'period': period, 'tz_offset': 180}, headers=self.tokens['manager'])
            self.assertEqual(response.status_code, 200)
            return response.json

        self.assertEqual(report()['stats']['total_sales_count'], 0)
        body = self.cart()
        self.client.post('/api/tables/1/order', headers=self.tokens['cash'], json=body)
        self.assertEqual(report()['stats']['total_sales_count'], 0)
        body.update(table_id=1, checkout_key='report-sale')
        response = self.client.post('/api/sales', headers=self.tokens['cash'], json=body)
        self.assertEqual(response.status_code, 201)
        self.assertEqual(report()['stats']['total_revenue'], 4000)
        self.assertEqual(report()['stats']['total_sales_count'], 1)
        # 21:30 UTC belongs to the following day in Baghdad.
        Sale.query.one().created_at = datetime(2026, 10, 31, 21, 30)
        db.session.commit()
        with patch('report_filters.datetime') as clock:
            clock.utcnow.return_value = datetime(2026, 10, 31, 22)
            clock.side_effect = datetime
            today = report()
            self.assertEqual(today['start_date'], '2026-11-01')
            self.assertEqual(today['stats']['total_sales_count'], 1)
            self.assertEqual(today['timeline'][0]['revenue'], 4000)
            self.assertEqual(report('yesterday')['stats']['total_sales_count'], 0)

    def test_employee_creation_logout(self):
        body={'username':'new','password':'testpass123','full_name':'New User'}
        self.assertEqual(self.client.post('/api/auth/register',json=body).status_code,401)
        self.assertEqual(self.client.post('/api/auth/register',headers=self.tokens['manager'],json=body).status_code,201)
        self.assertEqual(self.client.post('/api/auth/logout',headers=self.tokens['manager']).status_code,200)
        self.assertEqual(self.client.get('/api/users',headers=self.tokens['manager']).status_code,401)

if __name__ == '__main__':
    unittest.main()

