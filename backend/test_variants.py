"""Unit tests for multi-attribute product variants, shared vs separate stock, and variant barcodes."""
import unittest
import uuid
from app import create_app
from models import db, Product, ProductVariant, User
from werkzeug.security import generate_password_hash


class ProductVariantsTestCase(unittest.TestCase):
    def setUp(self):
        self.app = create_app({
            'TESTING': True,
            'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:',
            'LICENSE_REQUIRED': False,
        })
        self.client = self.app.test_client()
        with self.app.app_context():
            owner = User(
                username='owner',
                password_hash=generate_password_hash('pass1234'),
                full_name='المالك',
                role='owner',
            )
            db.session.add(owner)
            db.session.commit()
        res = self.client.post('/api/auth/login', json={'username': 'owner', 'password': 'pass1234'})
        token = res.get_json()['token']
        self.headers = {'Authorization': f'Bearer {token}'}

    def test_create_product_with_separate_stock_variants_and_barcode_lookup(self):
        res = self.client.post('/api/products', headers=self.headers, json={
            'name': 'تيشيرت قطن',
            'purchase_price': 5000,
            'selling_price': 10000,
            'has_variants': True,
            'shared_stock': False,
            'variants': [
                {
                    'name': 'أحمر - XL',
                    'attributes': {'اللون': 'أحمر', 'القياس': 'XL'},
                    'barcode': 'TSH-RED-XL',
                    'purchase_price': 5000,
                    'selling_price': 10000,
                    'stock_quantity': 4,
                },
                {
                    'name': 'أزرق - 5XL',
                    'attributes': {'اللون': 'أزرق', 'القياس': '5XL'},
                    'barcode': '',
                    'purchase_price': 6000,
                    'selling_price': 12000,
                    'stock_quantity': 3,
                },
            ],
        })
        self.assertEqual(res.status_code, 201)
        prod = res.get_json()['product']
        self.assertTrue(prod['has_variants'])
        self.assertFalse(prod['shared_stock'])
        self.assertEqual(prod['stock_quantity'], 7)
        self.assertEqual(len(prod['variants']), 2)

        # Lookup by variant barcode
        b_res = self.client.get('/api/products/barcode/TSH-RED-XL', headers=self.headers)
        self.assertEqual(b_res.status_code, 200)
        b_data = b_res.get_json()
        self.assertEqual(b_data['product']['id'], prod['id'])
        self.assertEqual(b_data['variant']['name'], 'أحمر - XL')

        # Sell 2 of أحمر - XL
        v1_id = prod['variants'][0]['id']
        s_res = self.client.post('/api/sales', headers=self.headers, json={
            'checkout_key': uuid.uuid4().hex,
            'items': [{
                'product_id': prod['id'],
                'variant_id': v1_id,
                'quantity': 2,
                'unit_selling_price': 10000,
                'discount': 0,
            }],
        })
        self.assertEqual(s_res.status_code, 201)
        sale = s_res.get_json()['sale']
        self.assertEqual(sale['items'][0]['variant_id'], v1_id)
        self.assertIn('أحمر - XL', sale['items'][0]['product_name'])

        # Verify stock deducted from variant and product total
        p_after = self.client.get('/api/products', headers=self.headers).get_json()['products'][0]
        self.assertEqual(p_after['stock_quantity'], 5)
        self.assertEqual(p_after['variants'][0]['stock_quantity'], 2)
        self.assertEqual(p_after['variants'][1]['stock_quantity'], 3)

    def test_shared_stock_variants_deduct_from_product_stock(self):
        res = self.client.post('/api/products', headers=self.headers, json={
            'name': 'عصير طبيعي',
            'purchase_price': 1000,
            'selling_price': 2000,
            'stock_quantity': 10,
            'has_variants': True,
            'shared_stock': True,
            'variants': [
                {'name': 'فراولة', 'attributes': {'الطعم': 'فراولة'}, 'barcode': 'J-STR'},
                {'name': 'مانجو', 'attributes': {'الطعم': 'مانجو'}, 'barcode': ''},
            ],
        })
        self.assertEqual(res.status_code, 201)
        prod = res.get_json()['product']
        self.assertTrue(prod['shared_stock'])
        v2_id = prod['variants'][1]['id']

        s_res = self.client.post('/api/sales', headers=self.headers, json={
            'checkout_key': uuid.uuid4().hex,
            'items': [{
                'product_id': prod['id'],
                'variant_id': v2_id,
                'quantity': 3,
                'unit_selling_price': 2000,
                'discount': 0,
            }],
        })
        self.assertEqual(s_res.status_code, 201)
        p_after = self.client.get('/api/products', headers=self.headers).get_json()['products'][0]
        self.assertEqual(p_after['stock_quantity'], 7)

    def test_shared_or_separate_variant_prices_and_media_fallback(self):
        res = self.client.post('/api/products', headers=self.headers, json={
            'name': 'قميص رسمي',
            'image_url': 'main-image',
            'description': 'الوصف الرئيسي',
            'purchase_price': 5000,
            'selling_price': 9000,
            'has_variants': True,
            'shared_stock': True,
            'shared_prices': True,
            'variants': [
                {'name': 'M', 'purchase_price': 100, 'selling_price': 200},
                {'name': 'XL', 'image_url': 'xl-image', 'description': 'وصف XL'},
            ],
        })
        self.assertEqual(res.status_code, 201)
        product = res.get_json()['product']
        self.assertTrue(product['shared_prices'])
        self.assertEqual(product['variants'][0]['purchase_price'], 5000)
        self.assertEqual(product['variants'][0]['selling_price'], 9000)
        self.assertEqual(product['variants'][0]['image_url'], 'main-image')
        self.assertEqual(product['variants'][0]['description'], 'الوصف الرئيسي')
        self.assertEqual(product['variants'][1]['image_url'], 'xl-image')
        self.assertEqual(product['variants'][1]['description'], 'وصف XL')

        update = self.client.put(f"/api/products/{product['id']}", headers=self.headers, json={
            'shared_prices': False,
            'variants': [
                {**product['variants'][0], 'purchase_price': 5500, 'selling_price': 10000},
                {**product['variants'][1], 'purchase_price': 6500, 'selling_price': 12000},
            ],
        })
        self.assertEqual(update.status_code, 200)
        variants = update.get_json()['product']['variants']
        self.assertFalse(update.get_json()['product']['shared_prices'])
        self.assertEqual(variants[0]['selling_price'], 10000)
        self.assertEqual(variants[1]['selling_price'], 12000)

    def test_creates_separate_products_from_variants(self):
        res = self.client.post('/api/products', headers=self.headers, json={
            'name': 'عصير مانجو',
            'category': 'مشروبات',
            'image_url': 'main-image',
            'description': 'الوصف الرئيسي',
            'purchase_price': 500,
            'selling_price': 1000,
            'has_variants': True,
            'shared_stock': False,
            'shared_prices': False,
            'create_variants_as_products': True,
            'variants': [
                {'name': 'صغير', 'stock_quantity': 4, 'purchase_price': 500, 'selling_price': 1000},
                {'name': 'كبير', 'stock_quantity': 2, 'purchase_price': 700, 'selling_price': 1500,
                 'image_url': 'large-image', 'description': 'الوصف الكبير'},
            ],
        })
        self.assertEqual(res.status_code, 201)
        products = res.get_json()['products']
        self.assertEqual(len(products), 2)
        self.assertEqual(products[0]['name'], 'عصير مانجو - صغير')
        self.assertEqual(products[0]['image_url'], 'main-image')
        self.assertEqual(products[0]['description'], 'الوصف الرئيسي')
        self.assertEqual(products[1]['selling_price'], 1500)
        self.assertEqual(products[1]['image_url'], 'large-image')
        self.assertEqual(products[1]['description'], 'الوصف الكبير')

    def test_sticker_preview_assigns_a_barcode_without_printing(self):
        product = Product(name='منتج للستيكر', selling_price=1500, category='عام')
        with self.app.app_context():
            db.session.add(product)
            db.session.commit()
            product_id = product.id

        printers = self.client.get('/api/label-printers', headers=self.headers)
        self.assertEqual(printers.status_code, 200)
        preview = self.client.get(
            f'/api/products/{product_id}/sticker-preview', headers=self.headers,
        )
        self.assertEqual(preview.status_code, 200)
        data = preview.get_json()
        self.assertRegex(data['barcode'], r'^\d{17}000$')
        self.assertTrue(data['preview'].startswith('data:image/png;base64,'))
        lookup = self.client.get(f"/api/products/barcode/{data['barcode']}", headers=self.headers)
        self.assertEqual(lookup.get_json()['product']['id'], product_id)

    def test_generated_category_and_variant_codes(self):
        def generate(**options):
            response = self.client.post('/api/products/generate-barcode', headers=self.headers, json={
                'category': 'ملابس', **options,
            })
            self.assertEqual(response.status_code, 200)
            return response.get_json()['barcode']

        product_code = generate()
        other_category = generate(category='مشروبات')
        first = generate(variant=True, related=[product_code])
        second = generate(variant=True, related=[product_code, first])
        self.assertEqual(first, product_code[:17] + '001')
        self.assertEqual(second, product_code[:17] + '002')
        self.assertNotEqual(other_category[10:14], product_code[10:14])
        product = self.client.post('/api/products', headers=self.headers, json={
            'name': 'تيشيرت', 'category': 'ملابس', 'barcode': product_code,
            'has_variants': True, 'variants': [{'name': 'XL', 'barcode': first}],
        }).get_json()['product']
        self.assertEqual(generate(product_id=product['id'], related=[first]), product_code)
        other_product = generate()
        self.assertEqual(other_product[10:14], product_code[10:14])
        self.assertNotEqual(other_product[:17], product_code[:17])
        match = self.client.get(f'/api/products/barcode/{first}', headers=self.headers)
        self.assertEqual(match.get_json()['variant']['name'], 'XL')
        missing = self.client.get(f'/api/products/barcode/{second}', headers=self.headers)
        self.assertEqual(missing.status_code, 404)


if __name__ == '__main__':
    unittest.main()
