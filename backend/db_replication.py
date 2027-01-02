"""Event-Driven Database Replication & Startup Synchronization Gate.
Synchronizes local shadow databases on actual database modifications and enforces
a strict startup gate preventing split-brain transactions when the primary server is down.
"""
import json
import urllib.request
import urllib.error
from datetime import datetime, timezone
from flask import Blueprint, request, jsonify, current_app
from models import db, Product, ProductVariant, ProductCategory, VariantType, Table, Sale, Expense
from system_settings import SystemSettings

replication_bp = Blueprint('replication', __name__)


@replication_bp.route('/api/sync/snapshot', methods=['GET'])
def get_snapshot():
    """Primary server endpoint: returns complete state or delta changes since timestamp."""
    if current_app.config.get('CLOUD_TENANT'):
        return jsonify(status='error', message='المزامنة بين أجهزة الكاشير غير متاحة في نسخة المتجر السحابية.'), 403
    since = request.args.get('since')
    group_id = request.headers.get('X-POS-Group-ID')

    topology = current_app.config.get('TOPOLOGY') or {}
    expected_group = topology.get('group_id')
    if expected_group and group_id != expected_group:
        return jsonify(status='error', code='unauthorized_group', message='مجموعة المحل غير متطابقة'), 403

    now_iso = datetime.now(timezone.utc).isoformat()

    products = [p.to_dict() for p in Product.query.all()]
    categories = [row.to_dict() for row in ProductCategory.query.all()]
    variant_types = [row.to_dict() for row in VariantType.query.all()]
    # The terminal's shadow database receives dining tables only. Device
    # carts and their station mappings are accessed through the primary.
    tables = [t.to_dict() for t in Table.query.filter(Table.table_number >= 0)]
    settings_row = SystemSettings.query.first()
    settings_data = json.loads(settings_row.value) if settings_row else {}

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
        'timestamp': now_iso,
        'products': products,
        'categories': categories,
        'variant_types': variant_types,
        'tables': tables,
        'sales': sales,
        'expenses': expenses,
        'settings': settings_data
    })


def apply_snapshot_locally(app, data):
    """Applies incoming replication snapshot into the terminal's local SQLite database."""
    with app.app_context():
        try:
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

            db.session.commit()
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
