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
    for folder in (project / 'POS_Data/images', project / 'product_images'):
        candidate = folder / name
        if candidate.is_file() and candidate.resolve().parent == folder.resolve():
            mime = mimetypes.guess_type(candidate.name)[0]
            if mime in {'image/jpeg', 'image/png', 'image/gif', 'image/webp', 'image/bmp'}:
                return f'data:{mime};base64,' + base64.b64encode(candidate.read_bytes()).decode('ascii')
    raise ValueError('A product image is missing or unsupported. Supply the original --legacy-root.')


def record_details(db, kind, target_id, source_row):
    # Preserve historical fields that the new app does not display.
    db.execute('INSERT INTO legacy_migration_details VALUES (?, ?, ?)',
               (kind, target_id, json.dumps(dict(source_row), ensure_ascii=False)))


def import_records(source, db, project):
    db.execute('BEGIN')
    db.execute('''CREATE TABLE legacy_migration_details (
        kind TEXT NOT NULL, target_id INTEGER NOT NULL, source_data TEXT NOT NULL,
        PRIMARY KEY (kind, target_id))''')
    users, products, sales = {}, {}, {}
    names = {}
    inactive = 0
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
        target_id = db.execute('''INSERT INTO products
            (name, barcode, purchase_price, selling_price, stock_quantity, description, image_url,
             category, is_weight, weight_unit_grams, weight_increment_step,
             has_variants, shared_stock, shared_prices, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, 'عام', 0, 1000, 100, 0, 0, 1, ?)''',
            (product['name'], barcode, product['purchase_price'], product['selling_price'],
             product['quantity'], product['description'], image, product['created_at'])).lastrowid
        products[product['id']] = (target_id, product['name'])
        record_details(db, 'product', target_id,
                       {'legacy_id': product['id'], 'added_by': product['added_by']})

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

    if db.execute('PRAGMA foreign_key_check').fetchone():
        raise ValueError('The converted database has an invalid record reference.')
    if db.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
        raise ValueError('SQLite could not verify the converted database.')
    db.commit()
    return dict(products=len(products), accounts=len(users), inactive=inactive,
                orders=len(sales), items=item_count, restocks=restocks)


def convert(source, template, output, project):
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError('The output already exists. Choose a new file.')
    with tempfile.TemporaryDirectory(prefix='.cashier-migration-', dir=output.parent) as directory:
        staged = Path(directory) / 'cashier.db'
        with closing(open_readonly(source)) as legacy, closing(open_readonly(template)) as original:
            with closing(sqlite3.connect(staged)) as result:
                original.backup(result)
                result.execute('PRAGMA foreign_keys=ON')
                result.execute('PRAGMA journal_mode=DELETE')
                legacy.execute('BEGIN')
                counts = import_records(legacy, result, project)
        # Publish only a complete database and fail if another output already exists.
        os.link(staged, output)
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', required=True, type=Path, help='Original sales_system.db')
    parser.add_argument('--template', required=True, type=Path, help='Existing POS Cashier cashier.db (read-only)')
    parser.add_argument('--output', required=True, type=Path, help='New output file. Existing files are refused.')
    parser.add_argument('--legacy-root', type=Path, help='Legacy project folder with its photos')
    args = parser.parse_args()
    root = args.legacy_root or args.source.resolve().parents[2]
    try:
        counts = convert(args.source, args.template, args.output, root)
    except (OSError, ValueError, sqlite3.Error, KeyError) as error:
        parser.exit(1, f'Migration failed: {error}\n')
    print(json.dumps(counts))


if __name__ == '__main__':
    main()
