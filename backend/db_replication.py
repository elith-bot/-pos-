"""Event-Driven Database Replication & Startup Synchronization Gate.
Synchronizes local shadow databases on actual database modifications and enforces
a strict startup gate preventing split-brain transactions when the primary server is down.
"""
import hashlib
import json
import urllib.request
import urllib.error
from datetime import datetime, timezone
from flask import Blueprint, request, jsonify, current_app
from models import db, CustomRole, User, Product, ProductVariant, ProductCategory, VariantType, Table, Sale, Expense
from system_settings import SystemSettings

replication_bp = Blueprint('replication', __name__)


@replication_bp.route('/api/sync/snapshot', methods=['GET'])
def get_snapshot():
    """Primary server endpoint: returns complete state or delta changes since timestamp."""
    if current_app.config.get('CLOUD_TENANT'):
        link = current_app.extensions.get('cashier_link')
        raw = request.headers.get('X-Cashier-Link', '')
        if not link or not raw or hashlib.sha256(raw.encode()).hexdigest() not in link.state['clients']:
            return jsonify(status='error', message='اعتماد مزامنة هذا الكاشير غير صالح.'), 403
    since = request.args.get('since')
    group_id = request.headers.get('X-POS-Group-ID')

    topology = current_app.config.get('TOPOLOGY') or {}
    expected_group = topology.get('group_id')
    if expected_group and group_id != expected_group and not request.environ.get('pos.cashier_link'):
        return jsonify(status='error', code='unauthorized_group', message='مجموعة المحل غير متطابقة'), 403

    now_iso = datetime.now(timezone.utc).isoformat()

    products = [p.to_dict() for p in Product.query.all()]
    categories = [row.to_dict() for row in ProductCategory.query.all()]
    variant_types = [row.to_dict() for row in VariantType.query.all()]
    # The terminal's shadow database receives dining tables only. Device
    # carts and their station mappings are accessed through the primary.
    tables = [t.to_dict() for t in Table.query.filter(Table.table_number >= 0)]
    users = [dict(id=u.id, username=u.username, full_name=u.full_name, role=u.role, is_active=u.is_active)
             for u in User.query.all()]
    roles = [dict(id=r.id, name=r.name, permissions=json.loads(r.permissions_json or '[]'),
                  default_page=r.default_page) for r in CustomRole.query.all()]
    settings_row = SystemSettings.query.first()
    settings_data = json.loads(settings_row.value) if settings_row else {}
    link = current_app.extensions.get('cashier_link')
    try:
        store_id = link.path([])[-1] if link else None
    except Exception:
        store_id = link.state['id'] if link else None

    sales_q = Sale.query
    if since:
        try:
            since_dt = datetime.fromisoformat(since)
            sales_q = sales_q.filter(Sale.created_at >= since_dt)
        except Exception:
            pass
    sales = [s.to_dict() for s in sales_q.order_by(Sale.id.desc()).limit(200).all()]

    expenses_q = Expense.query
    if since:
        try:
            since_dt = datetime.fromisoformat(since)
            expenses_q = expenses_q.filter(Expense.created_at >= since_dt)
        except Exception:
            pass
    expenses = [e.to_dict() for e in expenses_q.order_by(Expense.id.desc()).limit(200).all()]

    return jsonify({
        'status': 'success',
        'store_id': store_id,
        'timestamp': now_iso,
        'products': products,
        'categories': categories,
        'variant_types': variant_types,
        'tables': tables,
        'users': users,
        'roles': roles,
        'sales': sales,
        'expenses': expenses,
        'settings': settings_data
    })


def apply_snapshot_locally(app, data):
    """Applies incoming replication snapshot into the terminal's local SQLite database."""
    with app.app_context():
        try:
            link = app.extensions.get('cashier_link')
            source_id = data.get('store_id')
            if link:
                if (not isinstance(source_id, str) or len(source_id) != 32
                        or any(char not in '0123456789abcdef' for char in source_id)):
                    return False
                current_source = link.state.get('sync_source_id')
                if current_source and current_source != source_id:
                    return False
            # Catalog data is shared too, so every cashier offers the same
            # category and measurement choices as the main server.
            for category_data in data.get('categories', []):
                row_id = category_data.get('id')
                if not row_id:
                    continue
                row = db.session.get(ProductCategory, row_id)
                if not row:
                    row = ProductCategory(id=row_id, name=category_data.get('name', ''))
                    db.session.add(row)
                row.name = category_data.get('name', row.name)
            for type_data in data.get('variant_types', []):
                row_id = type_data.get('id')
                if not row_id:
                    continue
                row = db.session.get(VariantType, row_id)
                if not row:
                    row = VariantType(id=row_id, name=type_data.get('name', ''))
                    db.session.add(row)
                row.name = type_data.get('name', row.name)
                row.values_json = json.dumps(type_data.get('values') or [], ensure_ascii=False)

            # Sync Products
            for p_data in data.get('products', []):
                prod_id = p_data.get('id')
                if not prod_id:
                    continue
                prod = db.session.get(Product, prod_id)
                if not prod:
                    prod = Product(id=prod_id)
                    db.session.add(prod)
                prod.name = p_data.get('name', prod.name)
                prod.selling_price = p_data.get('selling_price') or p_data.get('price', prod.selling_price)
                prod.purchase_price = p_data.get('purchase_price', prod.purchase_price)
                prod.stock_quantity = p_data.get('stock_quantity', prod.stock_quantity)
                prod.barcode = p_data.get('barcode', prod.barcode)
                prod.category = p_data.get('category', prod.category)
                prod.image_url = p_data.get('image_url', prod.image_url)
                prod.description = p_data.get('description', prod.description)
                prod.has_variants = bool(p_data.get('has_variants', prod.has_variants))
                prod.shared_stock = bool(p_data.get('shared_stock', prod.shared_stock))
                prod.shared_prices = bool(p_data.get('shared_prices', prod.shared_prices))

                for v_data in p_data.get('variants', []):
                    v_id = v_data.get('id')
                    if not v_id:
                        continue
                    var = db.session.get(ProductVariant, v_id)
                    if not var:
                        var = ProductVariant(id=v_id, product_id=prod_id, name=v_data.get('name', ''))
                        db.session.add(var)
                    var.name = v_data.get('name', var.name)
                    var.attributes_json = json.dumps(v_data.get('attributes') or {}, ensure_ascii=False)
                    var.barcode = v_data.get('barcode') or None
                    var.purchase_price = v_data.get('purchase_price', var.purchase_price)
                    var.selling_price = v_data.get('selling_price', var.selling_price)
                    var.stock_quantity = v_data.get('stock_quantity', var.stock_quantity)
                    var.image_url = v_data.get('image_url') or None
                    var.description = v_data.get('description', var.description)

            # Sync Tables
            for t_data in data.get('tables', []):
                t_id = t_data.get('id')
                if not t_id:
                    continue
                tbl = db.session.get(Table, t_id)
                if not tbl:
                    tbl = Table(id=t_id, table_number=t_data.get('table_number', t_id))
                    db.session.add(tbl)
                tbl.name = t_data.get('name')
                tbl.is_active = t_data.get('is_active', False)

            # Mirror users and custom permissions so cached sessions remain
            # usable for read-only work while an upstream is unavailable.
            for role_data in data.get('roles', []):
                role_id = role_data.get('id')
                if not role_id:
                    continue
                role = db.session.get(CustomRole, role_id)
                if not role:
                    role = CustomRole(id=role_id, name=role_data.get('name') or role_id)
                    db.session.add(role)
                role.name = role_data.get('name') or role.name
                role.permissions_json = json.dumps(role_data.get('permissions') or [])
                role.default_page = role_data.get('default_page') or ''
            for user_data in data.get('users', []):
                username = user_data.get('username')
                if not username:
                    continue
                user = User.query.filter_by(username=username).first()
                if not user:
                    continue
                user.full_name = user_data.get('full_name') or user.full_name
                user.role = user_data.get('role') or user.role
                user.is_active = bool(user_data.get('is_active', True))

            if isinstance(data.get('settings'), dict):
                settings_row = SystemSettings.query.first()
                if settings_row:
                    settings_row.value = json.dumps(data['settings'], ensure_ascii=False)
                    settings_row.revision = max(settings_row.revision or 1, int(data.get('settings_revision') or 1))

            db.session.commit()
            if link and not link.state.get('sync_source_id'):
                link.update(sync_source_id=source_id)
            return True
        except Exception:
            db.session.rollback()
            return False


def perform_startup_sync(app, server_address, group_id):
    """Initial synchronization on terminal startup. Must succeed before cashier launches."""
    target_url = f"{server_address.rstrip('/')}/api/sync/snapshot"
    req = urllib.request.Request(
        target_url,
        headers={'X-POS-Group-ID': group_id},
        method='GET'
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as response:
            if response.status == 200:
                payload = json.loads(response.read().decode('utf-8'))
                if payload.get('status') == 'success':
                    apply_snapshot_locally(app, payload)
                    return True, "تمت المزامنة بنجاح مع السيرفر الرئيسي"
        return False, "السيرفر الرئيسي أرجع استجابة غير صالحة"
    except Exception as error:
        return False, f"تعذر الاتصال بالسيرفر الرئيسي ({server_address}): {error}"
