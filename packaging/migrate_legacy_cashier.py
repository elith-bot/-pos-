"""Convert a legacy 1 p SQLite database into a separate POS Cashier database."""
import argparse
import base64
from contextlib import closing
import hashlib
import json
import mimetypes
import os
from pathlib import Path
import secrets
import sqlite3
import sys
import tempfile


def open_readonly(path):
    connection = sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)
    connection.row_factory = sqlite3.Row
    connection.execute('PRAGMA query_only=ON')
    return connection


def rows(connection, table):
    return connection.execute(f'SELECT * FROM {table} ORDER BY id')


def password_hash(value):
    salt = secrets.token_hex(16)
    iterations = 1_000_000
    digest = hashlib.pbkdf2_hmac('sha256', value.encode(), salt.encode(), iterations)
    return f'pbkdf2:sha256:{iterations}\u0024{salt}\u0024{digest.hex()}'


def product_image(path, project):
    if not path:
        return ''
    name = Path(path).name
    for folder in (project / 'POS_Data/images', project / 'product_images', project / 'images', project):
        candidate = folder / name
        if candidate.is_file() and candidate.resolve().parent == folder.resolve():
            mime = mimetypes.guess_type(candidate.name)[0]
            if mime in {'image/jpeg', 'image/png', 'image/gif', 'image/webp', 'image/bmp'}:
                return f'data:{mime};base64,' + base64.b64encode(candidate.read_bytes()).decode('ascii')
    return ''


def record_details(db, kind, target_id, source_row):
    # Preserve historical fields that the new app does not display.
    db.execute('INSERT INTO legacy_migration_details VALUES (?, ?, ?)',
               (kind, target_id, json.dumps(dict(source_row), ensure_ascii=False)))


def validate_owner_credentials(username, password):
    username = username.strip()
    if not username and not password:
        return None
    if not 1 <= len(username) <= 80 or len(password) < 8 or not password.strip():
        raise ValueError('أدخل اسم مستخدم للمالك حتى 80 حرفاً وكلمة مرور من 8 أحرف على الأقل.')
    return username, password


def import_records(source, db, project, owner=None):
    db.execute('BEGIN')
    db.execute('''CREATE TABLE legacy_migration_details (
        kind TEXT NOT NULL, target_id INTEGER NOT NULL, source_data TEXT NOT NULL,
        PRIMARY KEY (kind, target_id))''')
    users, products, sales = {}, {}, {}
    names = {}
    inactive = 0
    missing_images = 0
    for user in rows(source, 'users'):
        name = user['username']
        role = {'admin': 'admin', 'cashier': 'cashier'}.get(user['role'])
        if role is None:
            raise ValueError('Unsupported legacy user role.')
        if db.execute('SELECT 1 FROM users WHERE username = ?', (name,)).fetchone():
            raise ValueError('A username already exists in the target. Resolve it before importing.')
        code = str(user['user_code'] or '').strip()
        password = str(user['password'] or '').strip()
        if code and password and code != password:
            raise ValueError('A legacy account has two different sign-in codes. Resolve it before importing.')
        secret = code or password
        inactive += not secret
        users[user['id']] = db.execute('''INSERT INTO users
            (username, full_name, role, is_active, password_hash, created_at)
            VALUES (?, ?, ?, ?, ?, ?)''',
            (name, name, role, bool(secret), password_hash(secret or secrets.token_urlsafe()),
             user['created_at'])).lastrowid
        names[user['id']] = name

    for product in rows(source, 'products'):
        barcode = product['barcode'] or None
        if barcode and db.execute('SELECT 1 FROM product_variants WHERE barcode = ?', (barcode,)).fetchone():
            raise ValueError('A barcode is already used by a measurement in the target.')
        image = product_image(product['image_path'], project)
        missing_images += bool(product['image_path'] and not image)
        target_id = db.execute('''INSERT INTO products
            (name, barcode, purchase_price, selling_price, stock_quantity, description, image_url,
             category, is_weight, weight_unit_grams, weight_increment_step,
             has_variants, shared_stock, shared_prices, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, 'عام', 0, 1000, 100, 0, 0, 1, ?)''',
            (product['name'], barcode, product['purchase_price'], product['selling_price'],
             product['quantity'], product['description'], image, product['created_at'])).lastrowid
        products[product['id']] = (target_id, product['name'])
        record_details(db, 'product', target_id,
                       {'legacy_id': product['id'], 'added_by': product['added_by'],
                        'image_path': product['image_path']})

    for order in rows(source, 'orders'):
        order_id = order['id']
        cost, line_net = source.execute('''SELECT coalesce(sum(quantity * purchase_price), 0),
            coalesce(sum(quantity * sell_price - discount), 0)
            FROM order_items WHERE order_id = ?''', (order_id,)).fetchone()
        gross, net = order['total_price'], order['final_price']
        user_id = order['user_id']
        target_id = db.execute('''INSERT INTO sales
            (order_type, cashier_id, cashier_name, total_purchase_cost, total_selling_amount,
             total_discount, net_profit, payment_method, created_at)
            VALUES ('direct', ?, ?, ?, ?, ?, ?, ?, ?)''',
            (users.get(user_id), names.get(user_id, 'غير مسجل'), cost, gross, gross - net, net - cost,
             'غير مسجل', order['created_at'])).lastrowid
        sales[order_id] = (target_id, net / line_net if line_net else 1)
        record_details(db, 'order', target_id, order)

    item_count = 0
    for item in rows(source, 'order_items'):
        sale_id, net_ratio = sales[item['order_id']]
        product_id, name = products.get(item['product_id'], (None, 'منتج محذوف'))
        qty = item['quantity']
        total = (qty * item['sell_price'] - item['discount']) * net_ratio
        unit_discount = item['sell_price'] - total / qty if qty else 0
        target_id = db.execute('''INSERT INTO sale_items
            (sale_id, product_id, product_name, quantity, is_weight, unit_purchase_price,
             unit_selling_price, discount, total_price, profit)
            VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?, ?)''',
            (sale_id, product_id, name, qty, item['purchase_price'], item['sell_price'],
             unit_discount, total, total - qty * item['purchase_price'])).lastrowid
        record_details(db, 'order_item', target_id, item)
        item_count += 1

    restocks = 0
    for purchase in rows(source, 'purchases_log'):
        product_id, name = products.get(purchase['product_id'], (None, 'منتج محذوف'))
        person = names.get(purchase['user_id'], 'غير مسجل')
        quantity, cost, date = purchase['quantity'], purchase['purchase_price'], purchase['created_at']
        if product_id is not None:
            db.execute('INSERT INTO restock_history (product_id, quantity, purchase_price, note, created_at) VALUES (?, ?, ?, ?, ?)',
                       (product_id, quantity, cost, f'سجل توريد قديم • {person}', date))
        expense_id = db.execute('''INSERT INTO expenses
            (title, amount, category, notes, created_at, created_by, source)
            VALUES (?, ?, ?, ?, ?, ?, 'inventory')''',
            (f'توريد سابق: {name}', round(quantity * cost, 2), 'مشتريات/بضاعة',
             f'كمية التوريد: {quantity}', date, person)).lastrowid
        record_details(db, 'purchase', expense_id, purchase)
        restocks += 1

    if owner is not None:
        username, password = owner
        if db.execute('SELECT 1 FROM users WHERE username = ?', (username,)).fetchone():
            raise ValueError('اسم مستخدم المالك موجود في القاعدة. اختر اسماً مختلفاً.')
        db.execute('''INSERT INTO users (username, full_name, role, is_active, password_hash, created_at)
            VALUES (?, ?, 'owner', 1, ?, CURRENT_TIMESTAMP)''',
            (username, username, password_hash(password)))

    if db.execute('PRAGMA foreign_key_check').fetchone():
        raise ValueError('The converted database has an invalid record reference.')
    if db.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
        raise ValueError('SQLite could not verify the converted database.')
    db.commit()
    return dict(products=len(products), accounts=len(users), inactive=inactive,
                orders=len(sales), items=item_count, restocks=restocks,
                missing_images=missing_images, owner_created=owner is not None)


def create_cashier_database(path):
    """Use the cashier's models without starting the server or creating demo data."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'backend'))
    from flask import Flask
    from sqlalchemy import URL
    import hr_models
    import system_settings
    from models import db

    app = Flask(__name__)
    app.config['SQLALCHEMY_DATABASE_URI'] = URL.create('sqlite', database=str(path.resolve()))
    db.init_app(app)
    with app.app_context():
        try:
            db.create_all()
        finally:
            db.engine.dispose()


def convert(source, template, output, project, *, owner=None):
    if owner is not None:
        owner = validate_owner_credentials(*owner)
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError('The output already exists. Choose a new file.')
    with tempfile.TemporaryDirectory(prefix='.cashier-migration-', dir=output.parent) as directory:
        staged = Path(directory) / 'cashier.db'
        with closing(open_readonly(source)) as legacy:
            if template is None:
                create_cashier_database(staged)
            with closing(sqlite3.connect(staged)) as result:
                if template is not None:
                    with closing(open_readonly(template)) as original:
                        original.backup(result)
                result.execute('PRAGMA foreign_keys=ON')
                result.execute('PRAGMA journal_mode=DELETE')
                legacy.execute('BEGIN')
                counts = import_records(legacy, result, project, owner)
        # Publish only a complete database and fail if another output already exists.
        os.link(staged, output)
    return counts


def legacy_project(source):
    folder = source.parent
    if folder.name.casefold() == 'database' and folder.parent.name.casefold() == 'pos_data':
        return folder.parent.parent
    return folder


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('database', nargs='?', type=Path, help='Original sales_system.db')
    parser.add_argument('--source', type=Path, help='Alternative to the positional database path')
    parser.add_argument('--template', type=Path, help='Optional current cashier.db to preserve accounts and settings')
    parser.add_argument('--output', type=Path, help='New output file (default: cashier.db beside the source)')
    parser.add_argument('--legacy-root', type=Path, help='Legacy project folder with its photos')
    args = parser.parse_args()
    if bool(args.database) == bool(args.source):
        parser.error('Provide one source database path.')
    source = (args.database or args.source).resolve()
    output = args.output or source.with_name('cashier.db')
    root = args.legacy_root or legacy_project(source)
    try:
        counts = convert(source, args.template, output, root)
    except ModuleNotFoundError as error:
        parser.exit(1, f'Missing Python dependency: {error.name}. Install backend/requirements.txt.\n')
    except (OSError, ValueError, sqlite3.Error, KeyError) as error:
        parser.exit(1, f'Migration failed: {error}\n')
    print(json.dumps(counts))


if __name__ == '__main__':
    main()
