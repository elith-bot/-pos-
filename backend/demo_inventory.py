"""Initialize or serve isolated demo data for the inventory workflow."""
import argparse
import json
import os
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--init-only', action='store_true')
    args = parser.parse_args()
    path = Path(__file__).resolve().with_name('inventory-demo.sqlite3')
    # Never inherit the database path or database engine of the live server.
    os.environ.update(DATABASE_TYPE='sqlite', SQLITE_DB_PATH=str(path))

    from app import create_app
    from models import Product, ProductVariant, db

    app = create_app({'LICENSE_REQUIRED': False, 'TOPOLOGY': {}})
    with app.app_context():
        if not Product.query.filter_by(barcode='DEMO-TSHIRT').first():
            group = Product(
                name='تيشيرت قطن — تجربة', category='ملابس',
                barcode='DEMO-TSHIRT', has_variants=True,
                shared_stock=False, shared_prices=False, stock_quantity=14,
                variants=[
                    ProductVariant(name='M', barcode='20138625001', stock_quantity=9,
                                   purchase_price=5000, selling_price=8000,
                                   attributes_json=json.dumps({'اللون': 'أسود', 'القياس': 'M'})),
                    ProductVariant(name='XL', barcode='20138625002', stock_quantity=5,
                                   purchase_price=6000, selling_price=9500,
                                   attributes_json=json.dumps({'اللون': 'أسود', 'القياس': 'XL'})),
                ],
            )
            db.session.add(group)
            db.session.commit()
    print(f'Demo database: backend/{path.name}')
    if not args.init_only:
        app.run(host='127.0.0.1', port=5051)


if __name__ == '__main__':
    main()
