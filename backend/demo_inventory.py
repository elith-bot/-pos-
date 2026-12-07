"""Seed and serve a localhost-only database for POS testing."""
import argparse
from pathlib import Path


CATEGORY = 'تجربة الكاشير'
MATERIALS = {
    'milk': ('حليب كامل', 'ml', 3000, 7500),
    'coffee': ('بن مطحون', 'g', 450, 9000),
    'cups': ('أكواب سفري', 'piece', 24, 2400),
    'bun': ('خبز برغر', 'piece', 12, 3000),
    'beef': ('لحم برغر', 'g', 1500, 15000),
    'cheese': ('شرائح جبن', 'piece', 6, 2400),
    'dough': ('عجين بيتزا', 'g', 1200, 3600),
    'sauce': ('صلصة بيتزا', 'g', 75, 750),
    'mango': ('لبّ مانجو', 'g', 0, 0),
}


def products(materials):
    def variant(name, stock=0, sell=2500, buy=1300, **attributes):
        return dict(name=name, stock_quantity=stock, selling_price=sell,
                    purchase_price=buy, attributes=attributes)

    def group(*variants, shared_stock=True, shared_prices=True, **options):
        return dict(has_variants=True, variants=list(variants), shared_stock=shared_stock,
                    shared_prices=shared_prices, **options)

    def recipe(*portions, prep=True):
        return dict(prep_config=dict(recipe_stock=True, needs_prep=prep,
                    recipes={str(i): {str(materials[key]): quantity
                                      for key, quantity in portion.items()}
                             for i, portion in enumerate(portions)}))

    weight = dict(is_weight=True, weight_unit_grams=1000, weight_increment_step=100)
    prep = dict(prep_config=dict(recipe_stock=False, needs_prep=True))
    return [
        ('ماء معدني بالعدد', 'بع قطعتين وتأكد أن المخزون ينقص من 24 إلى 22.',
         dict(stock_quantity=24, selling_price=500, purchase_price=250)),
        ('عصير معلب نافد', 'تأكد أن زر البيع يتعطّل عند رصيد صفر.', dict(stock_quantity=0)),
        ('رز بالكيلو', 'بع 250 غم وتأكد أن السعر يساوي ربع سعر الكيلو.',
         dict(**weight, stock_quantity=6250, selling_price=4000, purchase_price=2400)),
        ('مكسرات نافدة بالوزن', 'جرّب اختيار الوزن مع مخزون صفر.', dict(**weight)),
        ('شراب بنكهات وسعر موحّد', 'كل النكهات تسحب من رصيد واحد وسعر موحّد.',
         group(variant('برتقال'), variant('تفاح'), stock_quantity=10)),
        ('كوب بقياسات وكميات منفصلة', 'الصغير متوفر والكبير نافد. السعر نفسه للاثنين.',
         group(variant('صغير', 8), variant('كبير'), shared_stock=False)),
        ('قهوة باردة بأسعار مختلفة', 'الصغير والكبير يستخدمان رصيد مشترك وأسعار مختلفة.',
         group(variant('صغير', sell=2000), variant('كبير', sell=3500),
               stock_quantity=9, shared_prices=False)),
        ('حذاء بقياسات مستقلة', 'كل قياس له سعر شراء وبيع وكمية مستقلة.',
         group(variant('40', 3, 25000, 17000), variant('42', 5, 28000, 19500),
               shared_stock=False, shared_prices=False)),
        ('قبعة بلون وقياس', 'جرّب البحث باللون والقياس وباركود كل تركيبة.',
         group(variant('أسود / M', 4, اللون='أسود', القياس='M'),
               variant('أسود / L', 3, اللون='أسود', القياس='L'),
               variant('أبيض / M', 2, اللون='أبيض', القياس='M'),
               variant('أبيض / L', 0, اللون='أبيض', القياس='L'),
               shared_stock=False)),
        ('جبن موزون بنوعين', 'جرّب بيع 100 غم من نوع ومراجعة وزن وسعر النوع الآخر.',
         group(variant('أبيض', 1800, 8000, 5500), variant('مدخن', 950, 12000, 8000),
               shared_stock=False, shared_prices=False, **weight)),
        ('ساندويچ جاهز للتحضير', 'ينرسل للمطبخ، وتُتابع الكمية من مخزون المنتج العددي.',
         dict(stock_quantity=9, **prep)),
        ('كباب موزون للتحضير', 'جرّب طلب سفري بوزن 300 غم، ثم ابدأ التحضير وجهّزه.',
         dict(**weight, stock_quantity=3000, selling_price=15000, purchase_price=9500, **prep)),
        ('لاتيه بوصفة واحدة', 'كل كوب يحتاج 200 مل حليب و18 غم بن وكوباً واحداً.',
         dict(selling_price=3500, **recipe(dict(milk=200, coffee=18, cups=1)))),
        ('كابتشينو صغير وكبير بوصفات', 'اختبر حجز المواد المشتركة بين الأحجام وبين هذا المنتج واللاتيه.',
         group(variant('صغير', sell=3000), variant('كبير', sell=4500),
               shared_prices=False, **recipe(dict(milk=150, coffee=16, cups=1),
                                              dict(milk=250, coffee=22, cups=1)))),
        ('برغر عادي أو بالجبن', 'قياس الجبن يستهلك مادة إضافية. قارن المتوفر والكلفة حسب النوع.',
         group(variant('عادي', sell=5000), variant('بالجبن', sell=6500),
               shared_prices=False, **recipe(dict(bun=1, beef=125), dict(bun=1, beef=125, cheese=2)))),
        ('بيتزا تكفي لحصة واحدة', 'الصلصة تكفي لحصة واحدة. بعها ثم جرّب طلب حصة ثانية أو ورّد صلصة.',
         dict(selling_price=6000, **recipe(dict(dough=240, sauce=50)))),
        ('سموذي مانجو بمواد نافدة', 'المتوفر صفر. ورّد 300 غم مانجو وتأكد أن المتوفر يصير حصتين.',
         dict(selling_price=3500, **recipe(dict(mango=150), prep=False))),
        ('كوكيز كمنتجات منفصلة', 'كل طعم يظهر كبطاقة مستقلة وسعر ومخزون وباركود خاص.',
         group(variant('شوكولاتة', 6, 1500, 800), variant('فانيلا', 4, 1250, 700),
               shared_stock=False, shared_prices=False, create_variants_as_products=True)),
    ]


def seed_demo(app):
    client = app.test_client()
    login = client.post('/api/auth/login', json={'username': 'admin', 'password': 'admin123'})
    if login.status_code != 200:
        raise RuntimeError('تعذّر الدخول بحساب التجربة الافتراضي.')
    headers = {'Authorization': 'Bearer ' + login.json['token']}

    def call(method, path, body=None):
        response = client.open(path, method=method, json=body, headers=headers)
        if not 200 <= response.status_code < 300:
            raise RuntimeError(f'{method} {path} ({response.status_code}): {response.json}')
        return response.json

    settings = call('GET', '/api/settings')
    current = settings['settings']
    if (not current['kitchen_enabled'] or
            not all(current['tabs'][tab] for tab in ('inventory', 'sales', 'tables'))):
        current['tabs'].update(inventory=True, sales=True, tables=True)
        current['kitchen_enabled'] = True
        if settings['revision'] == 0:
            current.update(business_name='بيئة تجربة الكاشير', business_type='restaurant')
        call('PUT', '/api/settings', dict(settings=current, revision=settings['revision']))

    tables = call('GET', '/api/tables')['tables']
    if len(tables) < 3:
        call('POST', '/api/tables', dict(count=3 - len(tables)))

    def inventory():
        return {row['name']: row['id'] for row in call('GET', '/api/inventory/materials')['materials']}

    material_ids = {}
    known = inventory()
    for key, (name, unit, stock, cost) in MATERIALS.items():
        name = 'تجربة — ' + name
        if name not in known:
            call('POST', '/api/inventory/materials', dict(name=name, unit=unit))
            known = inventory()
        material_id = material_ids[key] = known[name]
        if stock:
            call('POST', f'/api/inventory/materials/{material_id}/supply',
                 dict(quantity=stock, unit=unit, total_cost=cost,
                      receipt_key=f'product-scenarios-v1-{key}', note='رصيد افتتاحي للتجربة'))

    scenarios = products(material_ids)
    cached = {row['barcode'] for row in call('GET', '/api/products')['products']}
    for number, (name, description, options) in enumerate(scenarios, 1):
        code = f'QA-{number:02}'
        options = dict(options)
        for index, variant in enumerate(options.get('variants', []), 1):
            variant['barcode'] = f'{code}-{index}'
        if options.get('create_variants_as_products'):
            options['variants'] = [v for v in options['variants'] if v['barcode'] not in cached]
            if not options['variants']:
                continue
        elif code in cached:
            continue
        body = dict(stock_quantity=0, selling_price=2500, purchase_price=1200)
        body.update(options)
        call('POST', '/api/products', dict(body, barcode=code, category=CATEGORY,
             name=f'تجربة {number:02} — {name}', description=description))

    return len(scenarios)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--init-only', action='store_true')
    args = parser.parse_args()
    path = Path(__file__).resolve().with_name('inventory-demo.sqlite3')

    from app import create_app

    app = create_app(dict(SQLALCHEMY_DATABASE_URI=f'sqlite:///{path.as_posix()}',
                          DATABASE_TYPE='sqlite', LICENSE_REQUIRED=False, TOPOLOGY={}))
    count = seed_demo(app)
    print(f'{count} scenarios ready in backend/{path.name}', flush=True)
    if not args.init_only:
        app.run(host='127.0.0.1', port=5051, debug=False)


if __name__ == '__main__':
    main()
