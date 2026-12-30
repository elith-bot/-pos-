"""Validated table drafts and atomic sales; quantities are grams for weighted products."""
import json
import math
from hashlib import sha256
from uuid import uuid4
from flask import request, jsonify, g
from sqlalchemy.exc import IntegrityError, OperationalError
from models import db, Product, ProductVariant, Sale, SaleItem, Table, ActiveOrder, ActiveOrderItem
from security import failure
from role_access import has_permission
from kitchen import (KitchenTicket, current_ticket, ensure_sent_quantities, kitchen_enabled, lock_cart,
                     parked_snapshot, sent_lines, settle_recipe_costs)
from system_settings import get_settings
from timed_games import GameSession, active_table_games, add_game_line


def transfer_account(data):
    """Move selected lines and sessions between open accounts in one transaction."""
    source_id, destination_id = data.get('source_id'), data.get('destination_id')
    if (source_id is not None and (type(source_id) is not int or source_id < 1)
            or type(destination_id) is not int or destination_id < 1
            or source_id == destination_id):
        return failure('اختر حسابين مختلفين.', 400)
    if not has_permission('tables.edit'):
        return failure('لا تملك صلاحية نقل الحساب.', 403)
    try:
        for key in sorted({destination_id, *([source_id] if source_id else [])}):
            lock_cart(key)
        destination = db.session.get(Table, destination_id)
        source = db.session.get(Table, source_id) if source_id else None
        if not destination or (source_id and not source):
            raise ValueError('الحساب غير موجود.')
        orders = {key: ActiveOrder.query.filter_by(table_id=key).first()
                  for key in (source_id, destination_id) if key}
        for key in orders:
            if current_ticket(key)[0]:
                raise ValueError('يوجد طلب مرتبط بالمطبخ. أكمل طلب المطبخ قبل النقل.')
            table = source if key == source_id else destination
            if data.get('revisions', {}).get(str(key)) != table_order_revision(table, orders[key]):
                raise ValueError('تغيّر الحساب. حدّث البيانات وأعد المحاولة.')
        if source_id is None:
            lock_cart(None)
            if current_ticket(None)[0]:
                raise ValueError('أكمل طلب المطبخ قبل نقل الحساب.')

        def snapshot(order):
            return json.loads(order.cart_state) if order and order.cart_state else {
                'items': [], 'global_discount': 0}

        src = snapshot(orders.get(source_id)) if source_id else {
            'items': data.get('items', []), 'global_discount': data.get('global_discount', 0)}
        dst = snapshot(orders[destination_id])
        items = src.get('items', [])
        selected = data.get('indices')
        if selected is None:
            selected = list(range(len(items)))
        if (not isinstance(selected, list) or any(type(i) is not int or i < 0 or i >= len(items) for i in selected)
                or len(set(selected)) != len(selected)):
            raise ValueError('اختيار المنتجات غير صالح.')
        selected = set(selected)
        moved = [item for i, item in enumerate(items) if i in selected]
        left = [item for i, item in enumerate(items) if i not in selected]
        # Direct carts are supplied by the client and must pass normal price checks.
        if not source_id:
            normalized_items(src)
        def subtotal(lines):
            return sum((p-d)*q for _, _, _, p, d, q in normalized_items(
                {'items': lines}, saved_prices=True))
        total = subtotal(items)
        discount = number(src.get('global_discount', 0))
        if discount < 0 or discount > total:
            raise ValueError('خصم الحساب غير صالح.')
        moved_discount = discount if not left else (round(discount * subtotal(moved) / total, 2) if total else 0)
        dst = {'items': dst.get('items', []) + moved,
               'global_discount': number(dst.get('global_discount', 0)) + moved_discount}
        src = {'items': left, 'global_discount': round(discount - moved_discount, 2)}
        ids = data.get('session_ids')
        games = (GameSession.query.filter(GameSession.table_id == source_id,
                                          GameSession.state.in_(['running', 'paused', 'finished']))
                 .order_by(GameSession.id).with_for_update().all())
        if ids is None:
            ids = [game.id for game in games] if source_id else []
        if not isinstance(ids, list) or any(type(i) is not int for i in ids) or len(set(ids)) != len(ids):
            raise ValueError('اختيار الجلسات غير صالح.')
        if not set(ids).issubset({game.id for game in games}):
            raise ValueError('إحدى الجلسات لم تعد في الحساب.')
        if not moved and not ids:
            raise ValueError('اختر منتجات أو جلسات للنقل.')
        for game in games:
            if game.id in ids:
                game.table_id = destination_id

        def persist(table, order, state):
            lines = state['items']
            if not lines:
                if order:
                    db.session.delete(order)
                table.is_active = bool(active_table_games(table.id).first())
                return
            normalized = normalized_items(state, saved_prices=True)
            amount = subtotal(lines) - number(state.get('global_discount', 0))
            if amount < -0.000001:
                raise ValueError('الخصم أكبر من مجموع الطلب.')
            if not order:
                order = ActiveOrder(table_id=table.id)
                db.session.add(order)
                db.session.flush()
            else:
                for item in list(order.items):
                    db.session.delete(item)
            for product, variant, qty, price, discount, effective in normalized:
                name = f"{product.name} ({variant.name})" if variant else product.name
                db.session.add(ActiveOrderItem(active_order_id=order.id, product_id=product.id,
                    variant_id=variant.id if variant else None, variant_name=variant.name if variant else None,
                    product_name=name, quantity=qty, unit_price=price-discount,
                    total_price=(price-discount)*effective))
            order.cart_state = json.dumps(state)
            order.total_amount = max(0, amount)
            order.cashier_id = g.current_user.id
            table.is_active = True

        db.session.flush()
        persist(destination, orders[destination_id], dst)
        if source:
            persist(source, orders[source_id], src)
        db.session.commit()
        return jsonify(status='success', remaining_discount=src['global_discount'])
    except (ValueError, TypeError, AttributeError, IntegrityError, OperationalError) as error:
        db.session.rollback()
        return failure(str(error) if isinstance(error, ValueError) else 'تعذر نقل الحساب. حدّث البيانات وأعد المحاولة.', 409)


class CheckoutTarget(db.Model):
    id = db.Column(db.Integer, primary_key=True)
    identity = db.Column(db.String(32), nullable=False)


def get_checkout_target():
    target = db.session.get(CheckoutTarget, 1)
    if target is None:
        target = CheckoutTarget(id=1, identity=uuid4().hex)
        db.session.add(target)
        try:
            db.session.commit()
        except IntegrityError:
            db.session.rollback()
            target = db.session.get(CheckoutTarget, 1)
            if target is None:
                raise
    return target.identity


def table_order_revision(table, order):
    snapshot = [str(table.created_at), order.id if order else None,
                str(order.created_at) if order else None,
                order.cart_state if order else None]
    return sha256(json.dumps(snapshot).encode()).hexdigest()


def checkout_review(message):
    return jsonify(status='error', message=message, checkout_result='review'), 400


def number(value):
    try:
        result = float(value)
    except (TypeError, ValueError):
        raise ValueError('أدخل أرقاماً صحيحة للكميات والأسعار.')
    if not math.isfinite(result):
        raise ValueError('المبالغ والكميات يجب أن تكون أرقاماً محدودة.')
    return result

def normalized_items(data, *, saved_prices=False):
    items = data.get('items', [])
    if not isinstance(items, list) or len(items) > 1000:
        raise ValueError('قائمة المنتجات غير صالحة.')
    result = []
    for item in items:
        product = db.session.get(Product, item.get('product_id'))
        if not product:
            raise ValueError('أحد المنتجات لم يعد موجوداً. حدّث السلة.')
        variant_id = item.get('variant_id')
        variant = db.session.get(ProductVariant, variant_id) if variant_id else None
        if variant_id and (not variant or variant.product_id != product.id):
            raise ValueError('أحد القياسات المحددة لم يعد موجوداً. حدّث السلة.')
        expected_price = variant.selling_price if variant else product.selling_price
        qty = number(item.get('quantity', 0))
        price = number(item.get('unit_selling_price', expected_price))
        discount = number(item.get('discount', 0))
        if not saved_prices and not has_permission('sales.price') and abs(price-expected_price)>0.000001:
            raise ValueError('لا تملك صلاحية تغيير سعر البيع.')
        if not saved_prices and not has_permission('sales.discount') and discount != 0:
            raise ValueError('لا تملك صلاحية تطبيق الخصم.')
        if qty <= 0 or price < 0 or discount > price:
            raise ValueError('الكمية يجب أن تكون موجبة، والسعر النهائي لا يمكن أن يكون سالباً.')
        effective = qty / product.weight_unit_grams if product.is_weight and product.weight_unit_grams > 0 else qty
        result.append((product, variant, qty, price, discount, effective))
    if not saved_prices and not has_permission('sales.discount') and number(data.get('global_discount',0)) != 0:
        raise ValueError('لا تملك صلاحية تعديل مجموع الطلب.')
    return result

def save_table_transaction(table_id):
    table = db.session.get(Table, table_id)
    if not table:
        return failure('الطاولة غير موجودة.', 404)
    try:
        lock_cart(table_id)
        db.session.refresh(table)
        data = request.get_json() or {}
        if 'revision' in data:
            current = ActiveOrder.query.filter_by(table_id=table_id).first()
            if data['revision'] != table_order_revision(table, current):
                return failure('تغيّر حساب الطاولة. أعد فتحه قبل الحفظ.', 409)
        items = normalized_items(data)
        ticket, _ = current_ticket(table_id)
        ensure_sent_quantities(items, sent_lines(ticket))
        extra_discount = number(data.get('global_discount', 0))
        total = sum((p - d) * q for _, _, _, p, d, q in items) - extra_discount
        if total < 0:
            raise ValueError('الخصم أكبر من مجموع الطلب.')
        order = ActiveOrder.query.filter_by(table_id=table_id).first()
        if not items:
            if ticket:
                ticket.active_key = None
            if order:
                db.session.delete(order)
            table.is_active = False
            revision = table_order_revision(table, None)
            db.session.commit()
            return jsonify(status='success', revision=revision)
        if not order:
            order = ActiveOrder(table_id=table_id)
            db.session.add(order)
            db.session.flush()
        else:
            for item in list(order.items):
                db.session.delete(item)
        order.cashier_id = g.current_user.id
        snapshots = []
        for product, variant, qty, price, discount, effective in items:
            display_name = f"{product.name} ({variant.name})" if variant else product.name
            db.session.add(ActiveOrderItem(active_order_id=order.id, product_id=product.id,
                variant_id=variant.id if variant else None,
                variant_name=variant.name if variant else None,
                product_name=display_name, quantity=qty, unit_price=price - discount,
                total_price=(price - discount) * effective))
            snapshots.append({'product_id': product.id,
                'variant_id': variant.id if variant else None,
                'variant_name': variant.name if variant else None,
                'product_name': display_name,
                'quantity': qty, 'unit_selling_price': price, 'discount': discount,
                'is_weight': product.is_weight, 'weight_unit_grams': product.weight_unit_grams})
        order.cart_state = json.dumps({'items': snapshots, 'global_discount': extra_discount})
        order.total_amount = total
        table.is_active = True
        revision = table_order_revision(table, order)
        db.session.commit()
        return jsonify(status='success', revision=revision)
    except (OperationalError, IntegrityError):
        db.session.rollback()
        return failure('تغيّر الطلب على جهاز آخر. أعد المحاولة.', 409)
    except (ValueError, TypeError, AttributeError) as error:
        db.session.rollback()
        return failure(str(error), 400)

def create_sale_transaction():
    data = request.get_json() or {}
    target = data.get('checkout_target')
    if 'checkout_target' in data and target != get_checkout_target():
        return jsonify(status='error', checkout_result='different_target',
                       message='هذا الطلب محفوظ لكاشير رئيسي مختلف.'), 409
    ticket_id = data.get('kitchen_ticket_id')
    if ticket_id is not None:
        if type(ticket_id) is not int or ticket_id < 1 or data.get('table_id') is not None:
            return failure('معرّف طلب التحضير غير صالح.', 400)
        if not has_permission('kitchen.send'):
            return failure('ليس لديك صلاحية إكمال هذا الطلب.', 403)
        data['checkout_key'] = f'kitchen-queue:{ticket_id}'
    key = data.get('checkout_key')
    if not isinstance(key, str) or not key or len(key) > 80:
        return failure('حدّث الواجهة ثم أعد المحاولة.', 400)
    if ticket_id is None and key.startswith('kitchen-queue:'):
        return failure('معرّف البيع محجوز لطلبات التحضير.', 400)
    if key.startswith('game-session:'):
        return failure('معرّف البيع محجوز لجلسات اللعب.', 400)
    existing = Sale.query.filter_by(checkout_key=key).first()
    if existing:
        if existing.cashier_id != g.current_user.id:
            return failure('معرّف البيع مستخدم بالفعل.', 409)
        return jsonify(status='success', sale=existing.to_dict())
    try:
        table_id = data.get('table_id')
        if table_id is not None and (type(table_id) is not int or table_id < 1):
            raise ValueError('الطاولة غير صالحة.')
        lock_cart(table_id)
        existing = Sale.query.filter_by(checkout_key=key).first()
        if existing:
            db.session.rollback()
            if existing.cashier_id != g.current_user.id:
                return failure('معرّف البيع مستخدم بالفعل.', 409)
            return jsonify(status='success', sale=existing.to_dict())
        parked_ticket = None
        if ticket_id is not None:
            parked_ticket = db.session.get(KitchenTicket, ticket_id, with_for_update=True)
            if (not parked_ticket or parked_ticket.cashier_id != g.current_user.id or
                    not (parked_ticket.active_key or '').startswith('queue:')):
                raise ValueError('طلب التحضير غير موجود.')
            snapshot = parked_snapshot(parked_ticket)
            data.update(items=snapshot['items'], global_discount=snapshot['global_discount'])
        items = normalized_items(data, saved_prices=parked_ticket is not None)
        discount = number(data.get('global_discount', 0))
        table = db.session.get(Table, table_id) if table_id else None
        order = ActiveOrder.query.filter_by(table_id=table_id).first() if table else None
        if table_id:
            if target is not None:
                if not has_permission('tables.edit'):
                    return checkout_review('ليس لديك صلاحية تعديل الطاولة.')
                if not table or data.get('table_revision') != table_order_revision(table, order):
                    return checkout_review('تغيّر طلب الطاولة على جهاز آخر. أعد فتح الطاولة وراجع طلبها.')
            elif not table:
                return failure('هذه الطاولة غير نشطة. أعد فتح الطاولة.', 409)
        game_ids = data.get('game_session_ids', [])
        if (not isinstance(game_ids, list) or len(game_ids) > 1000 or
                any(type(session_id) is not int or session_id < 1 for session_id in game_ids) or
                len(set(game_ids)) != len(game_ids) or (parked_ticket and game_ids)):
            raise ValueError('قائمة جلسات اللعب غير صالحة.')
        if table:
            games = active_table_games(table_id).order_by(GameSession.id).with_for_update().all()
            if {session.id for session in games} != set(game_ids):
                raise ValueError('تغيّرت جلسات اللعب. حدّث حساب الطاولة وراجعه.')
            if target is None and not table.is_active and not games:
                return failure('هذه الطاولة غير نشطة. أعد فتح الطاولة.', 409)
        elif game_ids:
            games = (GameSession.query.filter(GameSession.id.in_(game_ids),
                     GameSession.table_id.is_(None), GameSession.state == 'finished')
                     .order_by(GameSession.id).with_for_update().all())
            if len(games) != len(game_ids):
                raise ValueError('إحدى جلسات اللعب غير متاحة. حدّث السلة.')
        else:
            games = []
        if any(session.state != 'finished' for session in games):
            raise ValueError('أنه كل جلسات اللعب قبل تسديد الطلب.')
        game_session_minutes = data.get('game_session_minutes')
        if game_session_minutes is not None and (
                not isinstance(game_session_minutes, dict) or
                game_session_minutes != {str(game.id): game.bill(game.stopped_at)[1] for game in games}):
            raise ValueError('تغيّرت مدة إحدى جلسات اللعب. حدّث السلة وراجع المبلغ.')
        if not items and not games:
            raise ValueError('السلة فارغة.')
        game_total = sum(session.bill(session.stopped_at)[2] for session in games)
        gross = sum(price * effective for _, _, _, price, _, effective in items)
        item_discounts = sum(d * q for _, _, _, _, d, q in items)
        revenue = gross - item_discounts - discount
        if gross == item_discounts and discount != 0:
            raise ValueError('لا يمكن توزيع تعديل المجموع على طلب قيمته صفر.')
        if revenue < 0:
            raise ValueError('الخصم أكبر من مجموع الطلب.')
        ticket, recipe_costs = settle_recipe_costs(items, table_id, kitchen_enabled(get_settings()),
                                                   parked_ticket=parked_ticket)
        def unit_cost(product, variant):
            return recipe_costs.get((product.id, variant.id if variant else 0),
                                    variant.purchase_price if variant else product.purchase_price)
        cost = sum(unit_cost(product, variant) * q for product, variant, _, _, _, q in items)
        sale = Sale(checkout_key=key, cashier_id=g.current_user.id,
            order_type='table' if table else 'direct',
            table_name=(table.name or f'طاولة {table.table_number}') if table else None,
            cashier_name=g.current_user.full_name, payment_method=data.get('payment_method') or 'نقداً',
            total_purchase_cost=cost, total_selling_amount=gross + game_total,
            total_discount=item_discounts + discount, net_profit=revenue - cost + game_total)
        db.session.add(sale)
        db.session.flush()
        for session in games:
            add_game_line(sale, session)
        if ticket:
            ticket.sale_id = sale.id
            ticket.active_key = None
        for product, variant, qty, price, line_discount, effective in items:
            display_name = f"{product.name} ({variant.name})" if variant else product.name
            purchase_price = unit_cost(product, variant)
            if (product.id, variant.id if variant else 0) in recipe_costs:
                pass
            elif variant and not product.shared_stock:
                changed = db.session.execute(db.update(ProductVariant).where(
                    ProductVariant.id == variant.id, ProductVariant.stock_quantity >= qty
                ).values(stock_quantity=ProductVariant.stock_quantity - qty))
                if changed.rowcount != 1:
                    raise ValueError(f'المخزون غير كافٍ للقياس: {display_name}')
                db.session.execute(db.update(Product).where(Product.id == product.id).values(
                    stock_quantity=db.func.max(0.0, Product.stock_quantity - qty)
                ))
            else:
                changed = db.session.execute(db.update(Product).where(
                    Product.id == product.id, Product.stock_quantity >= qty
                ).values(stock_quantity=Product.stock_quantity - qty))
                if changed.rowcount != 1:
                    raise ValueError(f'المخزون غير كافٍ للمنتج: {display_name}')
            line_total = (price - line_discount) * effective
            # Allocate order-level discounts to lines so product reports sum to the sale.
            share = discount * (line_total / (gross - item_discounts)) if gross != item_discounts else 0
            db.session.add(SaleItem(sale_id=sale.id, product_id=product.id,
                variant_id=variant.id if variant else None,
                variant_name=variant.name if variant else None,
                is_weight=product.is_weight, weight_unit_grams=product.weight_unit_grams if product.is_weight else None,
                product_name=display_name, quantity=qty, unit_purchase_price=purchase_price,
                unit_selling_price=price, discount=line_discount + share / effective,
                total_price=line_total - share, profit=line_total - share - purchase_price * effective))
        if table:
            if order:
                db.session.delete(order)
            table.is_active = False
        db.session.commit()
        return jsonify(status='success', sale=sale.to_dict()), 201
    except (IntegrityError, OperationalError):
        db.session.rollback()
        existing = Sale.query.filter_by(checkout_key=key, cashier_id=g.current_user.id).first()
        if existing:
            return jsonify(status='success', sale=existing.to_dict())
        return failure('تعارض أثناء حفظ البيع. أعد المحاولة.', 409)
    except (ValueError, TypeError, AttributeError) as error:
        db.session.rollback()
        return checkout_review(str(error))

