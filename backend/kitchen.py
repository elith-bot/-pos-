"""Ingredient stock, recipe availability, and kitchen orders on the POS database."""
import json
import re
from collections import defaultdict
from datetime import datetime
from decimal import Decimal, InvalidOperation

from flask import g, jsonify, request
from sqlalchemy.exc import IntegrityError, OperationalError

from models import db, Expense, Product, ProductVariant, Table, User
from role_access import has_permission
from security import failure


class Material(db.Model):
    __tablename__ = 'stock_materials'
    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(120), nullable=False, unique=True)
    unit = db.Column(db.String(8), nullable=False)
    quantity = db.Column(db.BigInteger, nullable=False, default=0)
    reserved = db.Column(db.BigInteger, nullable=False, default=0)
    unit_purchase_price = db.Column(db.Float, nullable=False, default=0)


class MaterialReceipt(db.Model):
    __tablename__ = 'stock_material_receipts'
    id = db.Column(db.Integer, primary_key=True)
    material_id = db.Column(db.Integer, db.ForeignKey('stock_materials.id'), nullable=False)
    expense_id = db.Column(db.Integer, db.ForeignKey('expenses.id'))
    receipt_key = db.Column(db.String(80), nullable=False, unique=True)
    quantity = db.Column(db.BigInteger, nullable=False)
    total_cost = db.Column(db.Float, nullable=False)
    note = db.Column(db.String(255), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=datetime.utcnow)


class MaterialMovement(db.Model):
    __tablename__ = 'stock_material_movements'
    id = db.Column(db.Integer, primary_key=True)
    material_id = db.Column(db.Integer, db.ForeignKey('stock_materials.id'), nullable=False, index=True)
    quantity = db.Column(db.BigInteger, nullable=False)
    action = db.Column(db.String(12), nullable=False)
    actor = db.Column(db.String(120), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=datetime.utcnow)


class KitchenProduct(db.Model):
    __tablename__ = 'kitchen_products'
    product_id = db.Column(db.Integer, db.ForeignKey('products.id', ondelete='CASCADE'), primary_key=True)
    recipe_stock = db.Column(db.Boolean, nullable=False, default=False)
    needs_prep = db.Column(db.Boolean, nullable=False, default=False)
    recipes = db.Column(db.Text, nullable=False, default='{}')


class KitchenTicket(db.Model):
    __tablename__ = 'kitchen_tickets'
    id = db.Column(db.Integer, primary_key=True)
    active_key = db.Column(db.String(60), unique=True)
    cashier_id = db.Column(db.Integer, nullable=False)
    label = db.Column(db.String(120), nullable=False)
    draft = db.Column(db.Text, nullable=False)
    sale_id = db.Column(db.Integer, db.ForeignKey('sales.id'))
    lines = db.relationship('KitchenLine', order_by='KitchenLine.id', lazy='selectin')


class KitchenLine(db.Model):
    __tablename__ = 'kitchen_lines'
    id = db.Column(db.Integer, primary_key=True)
    ticket_id = db.Column(db.Integer, db.ForeignKey('kitchen_tickets.id'), nullable=False, index=True)
    product_id = db.Column(db.Integer, nullable=False)
    variant_key = db.Column(db.Integer, nullable=False, default=0)
    title = db.Column(db.String(320), nullable=False)
    quantity = db.Column(db.Float, nullable=False)
    state = db.Column(db.String(12), nullable=False, default='queued')
    recipe = db.Column(db.Text, nullable=False)
    note = db.Column(db.String(255), nullable=False)
    total_cost = db.Column(db.Float, nullable=False, default=0)
    wasted_at = db.Column(db.DateTime)


UNITS = {'g': ('g', 1), 'kg': ('g', 1000), 'ml': ('ml', 1), 'l': ('ml', 1000), 'piece': ('piece', 1)}


def ticks(value, unit, base):
    if not isinstance(unit, str) or unit not in UNITS or UNITS[unit][0] != base:
        raise ValueError('وحدة الكمية لا تطابق وحدة المادة.')
    try:
        scaled = Decimal(str(value)) * (UNITS[unit][1] * 1000)
        if not scaled.is_finite() or not 0 < scaled <= 10**12 or scaled != scaled.to_integral_value():
            raise ValueError()
        if base == 'piece' and scaled % 1000:
            raise ValueError()
        return int(scaled)
    except (InvalidOperation, ValueError):
        raise ValueError('أدخل كمية موجبة بالدقة المدعومة للمادة.') from None


def kitchen_enabled(settings):
    return settings['tabs']['inventory'] and settings['kitchen_enabled']


def open_kitchen_work():
    return db.session.query(KitchenLine.id).join(KitchenTicket).filter(
        db.or_(KitchenLine.state.in_(('queued', 'preparing')),
               db.and_(KitchenLine.state == 'ready', KitchenTicket.active_key.is_not(None)))).first() is not None


def product_payloads(products):
    """Serialize availability from one snapshot for both search and barcode lookup."""
    if not products:
        return []
    rules = {rule.product_id: rule for rule in KitchenProduct.query.filter(
        KitchenProduct.product_id.in_([product.id for product in products]))}
    materials = {str(row.id): row for row in Material.query.all()} if rules else {}

    def servings(recipe):
        return min((max(0, materials[key].quantity - materials[key].reserved) // qty
                    if key in materials else 0 for key, qty in recipe.items()), default=0)

    result = []
    for product in products:
        data = product.to_dict()
        rule = rules.get(product.id)
        if rule:
            data.update(recipe_stock=rule.recipe_stock, needs_prep=rule.needs_prep)
            if rule.recipe_stock:
                recipes = json.loads(rule.recipes)
                if data['variants']:
                    for variant in data['variants']:
                        variant['physical_stock_quantity'] = variant['stock_quantity']
                        variant['stock_quantity'] = servings(recipes.get(str(variant['id']), {}))
                    data['physical_shared_stock'] = data['shared_stock']
                    data['physical_stock_quantity'] = data['stock_quantity']
                    data['stock_quantity'] = max(variant['stock_quantity'] for variant in data['variants'])
                    data['shared_stock'] = False
                else:
                    data['physical_stock_quantity'] = data['stock_quantity']
                    data['stock_quantity'] = servings(recipes.get('0', {}))
        result.append(data)
    return result


def lock_cart(table_id):
    # A write lock shared by cart edits, sending and checkout. SQLite serializes writers;
    # server databases lock the relevant table/cashier row until commit.
    model, key = (Table, table_id) if table_id else (User, g.current_user.id)
    db.session.execute(db.update(model).where(model.id == key).values(id=model.id),
                       execution_options={'synchronize_session': False})


def current_ticket(table_id):
    key = f'table:{table_id}' if table_id else f'direct:{g.current_user.id}'
    return KitchenTicket.query.filter_by(active_key=key).first(), key


def bucket(items):
    quantities = defaultdict(float)
    for product, variant, qty, *_ in items:
        quantities[(product.id, variant.id if variant else 0)] += qty
    return quantities


def sent_lines(ticket):
    return [line for line in ticket.lines if line.state != 'cancelled'] if ticket else []


def parked_snapshot(ticket):
    """Use the saved prices and exclude only kitchen quantities that were cancelled."""
    snapshot = json.loads(ticket.draft)
    cancelled = defaultdict(float)
    for line in ticket.lines:
        if line.state == 'cancelled':
            cancelled[(line.product_id, line.variant_key)] += line.quantity
    if not cancelled:
        return snapshot
    subtotal = 0
    items = []
    for item in snapshot['items']:
        key = item['product_id'], item['variant_id'] or 0
        removed = min(item['quantity'], cancelled[key])
        cancelled[key] -= removed
        quantity = item['quantity'] - removed
        if quantity > 1e-8:
            items.append(dict(item, quantity=quantity))
            subtotal += ((item['unit_selling_price'] - item['discount']) * quantity /
                         item.get('sale_unit', 1))
    discount = min(snapshot['global_discount'], subtotal) if items else 0
    return dict(snapshot, items=items, global_discount=discount, total=subtotal - discount)


def ensure_sent_quantities(items, lines):
    remaining = bucket(items)
    for line in lines:
        key = (line.product_id, line.variant_key)
        remaining[key] -= line.quantity
        if remaining[key] < -1e-8:
            raise ValueError('ألغِ الكمية المرسلة من تبويب المطبخ قبل حذفها من السلة.')
    return remaining


def material_update(required, action):
    cost = 0.0
    for material_id, qty in sorted(required.items(), key=lambda entry: int(entry[0])):
        row = db.session.get(Material, int(material_id), with_for_update=True, populate_existing=True)
        if row is None:
            raise ValueError('إحدى مواد الوصفة غير موجودة.')
        condition = Material.reserved >= qty if action in ('release', 'start') else Material.quantity - Material.reserved >= qty
        values = {}
        if action == 'reserve':
            values['reserved'] = Material.reserved + qty
        if action in ('release', 'start'):
            values['reserved'] = Material.reserved - qty
        if action in ('start', 'consume'):
            values['quantity'] = Material.quantity - qty
            cost += qty / 1000 * row.unit_purchase_price
        result = db.session.execute(db.update(Material).where(Material.id == row.id, condition).values(**values))
        if result.rowcount != 1:
            raise ValueError(f'المخزون غير كافٍ للمادة: {row.name}')
        record_movement(row.id, qty, action)
    return cost


def record_movement(material_id, quantity, action):
    actor = g.current_user.full_name
    db.session.add(MaterialMovement(material_id=int(material_id), quantity=quantity, action=action, actor=actor))


def recipe_for(rule, variant_key, quantity):
    if not rule or not rule.recipe_stock:
        return {}
    if not float(quantity).is_integer() or not 1 <= quantity <= 100000:
        raise ValueError('الأصناف المحضّرة بالوصفة تُباع بحصص كاملة.')
    recipe = json.loads(rule.recipes).get(str(variant_key))
    if not recipe:
        raise ValueError('أكمل وصفة هذا الصنف أو القياس أولاً.')
    return {key: amount * int(quantity) for key, amount in recipe.items()}


def settle_recipe_costs(items, table_id, kitchen_on, *, parked_ticket=None):
    """Return actual recipe costs by line. A prepared line has already consumed stock."""
    ticket = parked_ticket if parked_ticket is not None else current_ticket(table_id)[0]
    lines = sent_lines(ticket)
    remaining = ensure_sent_quantities(items, lines)
    if any(line.state == 'queued' for line in lines):
        raise ValueError('ابدأ تحضير الأصناف المرسلة قبل إكمال الحساب.')
    costs = defaultdict(float)
    for line in lines:
        costs[(line.product_id, line.variant_key)] += line.total_cost
    quantities = bucket(items)
    unit_costs = {}
    for key, delta in remaining.items():
        rule = db.session.get(KitchenProduct, key[0])
        if delta > 1e-8 and kitchen_on and rule and rule.needs_prep:
            raise ValueError('أرسل الأصناف الجديدة للمطبخ وابدأ التحضير قبل إكمال الحساب.')
        if rule and rule.recipe_stock:
            if delta > 1e-8:
                costs[key] += material_update(recipe_for(rule, key[1], delta), 'consume')
            unit_costs[key] = costs[key] / quantities[key]
    return ticket, unit_costs


def configure_product(product, data, *, indexed=False, variant_order=None):
    rule = db.session.get(KitchenProduct, product.id)
    recipe_stock, needs_prep = data.get('recipe_stock'), data.get('needs_prep')
    if type(recipe_stock) is not bool or type(needs_prep) is not bool:
        raise ValueError('اختر إعدادات المخزون والتحضير.')
    if recipe_stock != bool(rule and rule.recipe_stock) or needs_prep != bool(rule and rule.needs_prep):
        if db.session.query(KitchenLine.id).join(KitchenTicket).filter(
                KitchenLine.product_id == product.id, KitchenLine.state != 'cancelled',
                KitchenTicket.active_key.is_not(None)).first():
            raise ValueError('أكمل أو ألغِ الطلبات المفتوحة قبل تغيير طريقة المخزون والتحضير.')
    recipes = {}
    if recipe_stock:
        if product.is_weight:
            raise ValueError('غيّر المنتج إلى البيع بالحصص قبل ربطه بوصفة.')
        variants = product.variants if variant_order is None else variant_order
        keys = [str(v.id) for v in variants] or ['0']
        payload = data.get('recipes')
        if indexed and isinstance(payload, dict):
            payload = {keys[i]: payload[str(i)] for i in range(len(keys)) if str(i) in payload}
        expected = set(keys)
        if not isinstance(payload, dict) or set(payload) != expected:
            raise ValueError('أدخل وصفة لكل قياس.')
        for key, recipe in payload.items():
            if not isinstance(recipe, dict) or not 1 <= len(recipe) <= 100:
                raise ValueError('أدخل مواد الوصفة.')
            recipes[key] = {}
            for material_id, amount in recipe.items():
                if not material_id.isascii() or not material_id.isdigit() or len(material_id) > 10:
                    raise ValueError('معرّف المادة غير صالح.')
                row = db.session.get(Material, int(material_id))
                if row is None:
                    raise ValueError('إحدى مواد الوصفة غير موجودة.')
                recipes[key][str(row.id)] = ticks(amount, row.unit, row.unit)
    updated = rule or KitchenProduct(product_id=product.id)
    updated.recipe_stock, updated.needs_prep, updated.recipes = recipe_stock, needs_prep, json.dumps(recipes)
    db.session.add(updated)
    return {'ok': True}


def product_has_open_prep(product_id):
    return db.session.query(KitchenLine.id).join(KitchenTicket).filter(
        KitchenLine.product_id == product_id, KitchenLine.state != 'cancelled',
        KitchenTicket.active_key.is_not(None)).first() is not None


def install_kitchen(app):
    from system_settings import get_settings
    from transactions import normalized_items, number

    def materials_data():
        return [dict(id=row.id, name=row.name, unit=row.unit, quantity=row.quantity/1000,
                     reserved=row.reserved/1000, unit_purchase_price=row.unit_purchase_price)
                for row in Material.query.order_by(Material.name).all()]

    def change(operation, status=200):
        try:
            data = request.get_json(silent=True) if request.data else {}
            if not isinstance(data, dict):
                raise ValueError('البيانات غير صالحة.')
            result = operation(data)
            db.session.commit()
            return jsonify(result), status
        except (ValueError, TypeError, AttributeError, KeyError) as error:
            db.session.rollback()
            return failure(str(error), 400)
        except (IntegrityError, OperationalError):
            db.session.rollback()
            return failure('تغيّرت البيانات من جهاز آخر. حدّث الصفحة وأعد المحاولة.', 409)

    @app.get('/api/inventory/materials')
    def inventory_materials():
        return jsonify(materials=materials_data())

    @app.post('/api/inventory/materials')
    def inventory_add_material():
        def add(data):
            name, unit = str(data.get('name', '')).strip(), data.get('unit')
            if not 1 <= len(name) <= 120 or unit not in ('g', 'ml', 'piece'):
                raise ValueError('أدخل اسم المادة ووحدتها.')
            db.session.add(Material(name=name, unit=unit))
            return {'ok': True}
        return change(add, 201)

    @app.post('/api/inventory/materials/<int:material_id>/supply')
    def inventory_supply(material_id):
        def supply(data):
            key = data.get('receipt_key')
            if not isinstance(key, str) or not 1 <= len(key) <= 80:
                raise ValueError('معرّف التوريد غير صالح.')
            row = db.session.get(Material, material_id, with_for_update=True)
            if row is None:
                raise ValueError('المادة غير موجودة.')
            qty = ticks(data.get('quantity'), data.get('unit', row.unit), row.unit)
            cost = round(number(data.get('total_cost', 0)), 2)
            if not 0 <= cost <= 10**12:
                raise ValueError('كلفة التوريد غير صالحة.')
            existing = MaterialReceipt.query.filter_by(receipt_key=key).first()
            if existing:
                if (existing.material_id, existing.quantity, existing.total_cost) != (material_id, qty, cost):
                    raise ValueError('معرّف التوريد مستخدم لعملية أخرى.')
                return {'ok': True}
            note = str(data.get('note', ''))[:255]
            if cost:
                expense = Expense(title=f'توريد مادة: {row.name}', amount=cost, category='مشتريات/بضاعة',
                                  source='inventory', created_by=g.current_user.full_name, notes=note)
                db.session.add(expense)
                db.session.flush()
            db.session.execute(db.update(Material).where(Material.id == material_id).values(
                unit_purchase_price=(Material.unit_purchase_price * Material.quantity + cost * 1000) / (Material.quantity + qty),
                quantity=Material.quantity + qty))
            db.session.add(MaterialReceipt(material_id=material_id, receipt_key=key, quantity=qty,
                                           total_cost=cost, note=note, expense_id=expense.id if cost else None))
            record_movement(material_id, qty, 'supply')
            return {'ok': True}
        return change(supply, 201)

    @app.get('/api/inventory/receipts')
    def inventory_receipts():
        rows = (db.session.query(MaterialReceipt, Material).join(Material).order_by(MaterialReceipt.id.desc()).limit(100))
        return jsonify(receipts=[dict(name=material.name, unit=material.unit, quantity=row.quantity/1000,
                                      total_cost=row.total_cost, note=row.note, created_at=row.created_at.isoformat())
                                 for row, material in rows])

    @app.get('/api/inventory/materials/<int:material_id>/movements')
    def inventory_movements(material_id):
        material = db.session.get(Material, material_id)
        if not material:
            return failure('المادة غير موجودة.', 404)
        rows = MaterialMovement.query.filter_by(material_id=material_id).order_by(MaterialMovement.id.desc()).limit(100)
        return jsonify(movements=[dict(quantity=row.quantity/1000, action=row.action,
                                       actor=row.actor, created_at=row.created_at.isoformat()) for row in rows])

    @app.route('/api/inventory/products/<int:product_id>', methods=['GET', 'PUT'])
    def inventory_product(product_id):
        product = db.session.get(Product, product_id)
        if product is None:
            return failure('المنتج غير موجود.', 404)
        rule = db.session.get(KitchenProduct, product_id)
        if request.method == 'GET':
            return jsonify(recipe_stock=bool(rule and rule.recipe_stock), needs_prep=bool(rule and rule.needs_prep),
                           recipes={key: {mid: amount/1000 for mid, amount in recipe.items()}
                                    for key, recipe in json.loads(rule.recipes if rule else '{}').items()},
                           materials=[{k: m[k] for k in ('id', 'name', 'unit')} for m in materials_data()])

        return change(lambda data: configure_product(product, data))

    @app.get('/api/kitchen/draft')
    def kitchen_draft():
        table_id = request.args.get('table_id', type=int)
        if table_id and not has_permission('tables.view'):
            return failure('ليس لديك صلاحية عرض هذه الطاولة.', 403)
        ticket, _ = current_ticket(table_id)
        return jsonify(draft=json.loads(ticket.draft) if ticket and not table_id else None,
                       ticket_id=ticket.id if ticket else None,
                       sent=[dict(product_id=line.product_id, variant_id=line.variant_key,
                                  quantity=line.quantity, state=line.state) for line in sent_lines(ticket)])

    @app.delete('/api/kitchen/draft')
    def kitchen_clear_draft():
        def clear(_):
            lock_cart(None)
            ticket, _ = current_ticket(None)
            if sent_lines(ticket):
                raise ValueError('ألغِ أصناف الطلب من المطبخ قبل مسح السلة.')
            if ticket:
                ticket.active_key = None
            return {'ok': True}
        return change(clear)

    @app.post('/api/kitchen/send')
    def kitchen_send():
        def send(data):
            if not kitchen_enabled(get_settings()):
                raise ValueError('قسم المطبخ مخفي من الإعدادات.')
            table_id = data.get('table_id')
            request_id = data.get('request_id')
            if table_id is not None and (type(table_id) is not int or table_id < 1):
                raise ValueError('الطاولة غير صالحة.')
            if request_id is not None and (table_id is not None or not isinstance(request_id, str)
                                           or not re.fullmatch(r'[a-z0-9]{12,32}', request_id)):
                raise ValueError('معرّف الطلب السفري غير صالح.')
            if table_id and not has_permission('tables.edit'):
                raise ValueError('ليس لديك صلاحية تعديل طلبات الطاولات.')
            lock_cart(table_id)
            parked = request_id is not None
            if parked:
                key = f'queue:{g.current_user.id}:{request_id}'
                # Keep the request key in the saved draft after checkout for late retries.
                existing = KitchenTicket.query.filter_by(cashier_id=g.current_user.id, active_key=key).first()
                if existing is None:
                    existing = KitchenTicket.query.filter_by(cashier_id=g.current_user.id).filter(
                        KitchenTicket.draft.like(f'{{"request_key": "{key}",%')).first()
                if existing:
                    return dict(id=existing.id, added=0, parked=True)
            table = db.session.get(Table, table_id) if table_id else None
            if table_id and (not table or not table.is_active):
                raise ValueError('احفظ طلب الطاولة أولاً.')
            items = normalized_items(data)
            if parked:
                ticket = current_ticket(None)[0] if data.get('park_existing') is True else None
            else:
                ticket, key = current_ticket(table_id)
            remaining = ensure_sent_quantities(items, sent_lines(ticket))
            additions = []
            for product, variant, *_ in items:
                variant_key = variant.id if variant else 0
                delta = remaining.pop((product.id, variant_key), 0)
                rule = db.session.get(KitchenProduct, product.id)
                if delta > 1e-8 and rule and rule.needs_prep:
                    recipe = recipe_for(rule, variant_key, delta)
                    material_update(recipe, 'reserve')
                    additions.append(KitchenLine(product_id=product.id, variant_key=variant_key,
                        title=f'{product.name} ({variant.name})' if variant else product.name,
                        quantity=delta, recipe=json.dumps(recipe), note=str(data.get('note', ''))[:255]))
            if not ticket and not additions:
                raise ValueError('لا توجد أصناف تحتاج تحضيراً في الطلب.')
            discount = number(data.get('global_discount', 0))
            total = sum((price - line_discount) * effective
                        for _, _, _, price, line_discount, effective in items) - discount
            if total < 0:
                raise ValueError('الخصم أكبر من مجموع الطلب.')
            if ticket is None:
                ticket = KitchenTicket(active_key=key, cashier_id=g.current_user.id,
                                       label=(table.name or f'طاولة {table.table_number}') if table else 'سفري')
                db.session.add(ticket)
            if parked:
                ticket.active_key = key
                snapshots = [
                    dict(product_id=product.id, variant_id=variant.id if variant else None,
                         title=f'{product.name} ({variant.name})' if variant else product.name,
                         quantity=quantity, unit_selling_price=price, discount=line_discount,
                         sale_unit=product.weight_unit_grams if product.is_weight and
                         product.weight_unit_grams > 0 else 1)
                    for product, variant, quantity, price, line_discount, _ in items
                ]
                ticket.draft = json.dumps(dict(request_key=key, items=snapshots,
                                               global_discount=discount, total=total))
            else:
                ticket.draft = json.dumps({'items': data['items'], 'global_discount': discount})
            ticket.lines.extend(additions)
            db.session.flush()
            return dict(id=ticket.id, added=len(additions), parked=parked)
        return change(send)

    @app.get('/api/kitchen/checkout-queue')
    def kitchen_checkout_queue():
        can_view_tables = has_permission('tables.view')
        own = KitchenTicket.cashier_id == g.current_user.id
        visibility = db.or_(own, KitchenTicket.active_key.like('table:%')) if can_view_tables else own
        paid_preparing = db.and_(own, KitchenTicket.sale_id.is_not(None),
                                 KitchenTicket.lines.any(KitchenLine.state == 'preparing'))
        tickets = KitchenTicket.query.filter(
            db.or_(db.and_(KitchenTicket.active_key.is_not(None), visibility), paid_preparing)
        ).order_by(KitchenTicket.id.desc()).all()
        rows = []
        for ticket in tickets:
            key = ticket.active_key or ''
            if key.startswith('table:') and not can_view_tables:
                continue
            lines = [dict(title=line.title, quantity=line.quantity, state=line.state)
                     for line in ticket.lines]
            states = {line['state'] for line in lines} - {'cancelled'}
            state = next((s for s in ('queued', 'preparing', 'ready') if s in states), 'cancelled')
            parked = key.startswith('queue:')
            draft = parked_snapshot(ticket) if parked else {}
            prep_keys = {(line.product_id, line.variant_key) for line in ticket.lines}
            extras = [dict(title=item['title'], quantity=item['quantity'])
                      for item in draft.get('items', [])
                      if (item['product_id'], item['variant_id'] or 0) not in prep_keys]
            rows.append(dict(id=ticket.id, label=ticket.label, state=state, lines=lines,
                             paid=ticket.sale_id is not None,
                             table_id=int(key.split(':')[1]) if key.startswith('table:') else None,
                             parked=parked, total=draft.get('total'), extras=extras,
                             payable=bool(draft.get('items'))))
        return jsonify(orders=rows)

    @app.delete('/api/kitchen/checkout-queue/<int:ticket_id>')
    def kitchen_dismiss_cancelled(ticket_id):
        def dismiss(_):
            lock_cart(None)
            ticket = db.session.get(KitchenTicket, ticket_id, with_for_update=True)
            if not ticket or ticket.cashier_id != g.current_user.id or not (ticket.active_key or '').startswith('queue:'):
                raise ValueError('طلب التحضير غير موجود.')
            if sent_lines(ticket):
                raise ValueError('ألغِ جميع الأصناف من المطبخ قبل إغلاق الطلب.')
            ticket.active_key = None
            return {'ok': True}
        return change(dismiss)

    @app.get('/api/kitchen/orders')
    def kitchen_orders():
        tickets = KitchenTicket.query.filter(db.or_(KitchenTicket.active_key.is_not(None),
            KitchenTicket.lines.any(KitchenLine.state == 'preparing'))).order_by(KitchenTicket.id.desc()).all()
        return jsonify(orders=[dict(id=t.id, label=t.label, paid=t.sale_id is not None,
            lines=[dict(id=line.id, title=line.title, quantity=line.quantity, state=line.state,
                        note=line.note) for line in t.lines]) for t in tickets])

    @app.post('/api/kitchen/lines/<int:line_id>')
    def kitchen_line(line_id):
        def transition(data):
            line = db.session.get(KitchenLine, line_id)
            if not line:
                raise ValueError('الصنف غير موجود في طلب المطبخ.')
            updated = data.get('state')
            if updated not in ('preparing', 'ready', 'cancelled'):
                raise ValueError('حالة التحضير غير صالحة.')
            if not has_permission('kitchen.cancel' if updated == 'cancelled' else 'kitchen.prepare'):
                raise ValueError('ليس لديك صلاحية تغيير حالة الصنف.')
            if updated == line.state:
                return {'ok': True}
            ticket = db.session.get(KitchenTicket, line.ticket_id)
            # Take the same lock as checkout before testing paid status or changing reservations.
            key = ticket.active_key
            if key and key.startswith('table:'):
                lock_cart(int(key.split(':')[1]))
            else:
                db.session.execute(db.update(User).where(User.id == ticket.cashier_id).values(id=User.id),
                                   execution_options={'synchronize_session': False})
            db.session.refresh(ticket)
            db.session.refresh(line)
            if updated == line.state:
                return {'ok': True}
            recipe = json.loads(line.recipe)
            if updated == 'preparing' and line.state == 'queued':
                line.total_cost = material_update(recipe, 'start')
            elif updated == 'ready' and line.state == 'preparing':
                pass
            elif updated == 'cancelled' and line.state in ('queued', 'preparing', 'ready') and not ticket.sale_id:
                if line.state == 'queued':
                    material_update(recipe, 'release')
                else:
                    line.wasted_at = datetime.utcnow()
                    for material_id, quantity in recipe.items():
                        record_movement(material_id, quantity, 'waste')
            else:
                raise ValueError('هذا الانتقال غير متاح لحالة الصنف الحالية.')
            line.state = updated
            return {'ok': True}
        return change(transition)
