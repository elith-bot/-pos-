"""Electronic menu and staff review of customer requests."""
import base64
import io
import json
from datetime import datetime
from time import time
from uuid import uuid4
from flask import g, jsonify, request
from PIL import Image, ImageDraw, ImageFont
from reportlab.graphics.barcode import qrencoder
from sqlalchemy.exc import IntegrityError, OperationalError
from models import db, Product, ActiveOrder, ActiveOrderItem, Table
from timed_games import GameStation, GameTable, GameSession
from kitchen import lock_cart, current_ticket
from system_settings import get_settings
from security import failure
from role_access import has_permission
from transactions import normalized_items, table_order_revision
from menu_page import MENU_HTML


class MenuSettings(db.Model):
    id = db.Column(db.Integer, primary_key=True)
    enabled = db.Column(db.Boolean, nullable=False, default=True)
    games = db.Column(db.Boolean, nullable=False, default=False)
    hidden_products = db.Column(db.Text, nullable=False, default='[]')
    public_origin = db.Column(db.String(500), nullable=False, default='')


class MenuOrder(db.Model):
    id = db.Column(db.Integer, primary_key=True)
    request_key = db.Column(db.String(64), unique=True, nullable=False)
    table_id = db.Column(db.Integer, db.ForeignKey('tables.id'), nullable=False)
    items = db.Column(db.Text, nullable=False)
    games = db.Column(db.Text, nullable=False)
    state = db.Column(db.String(20), nullable=False, default='pending')
    created_at = db.Column(db.DateTime, default=datetime.utcnow)

    def payload(self, include_prices=True):
        table = db.session.get(Table, self.table_id)
        items = json.loads(self.items)
        games = json.loads(self.games)
        if not include_prices:
            for item in items:
                item.pop('unit_selling_price', None)
                item.pop('total', None)
            for game in games:
                game.pop('total', None)
        return dict(
            id=self.id,
            table_id=self.table_id,
            table_number=table.table_number if table else None,
            table_name=(table.name or f'طاولة {table.table_number}') if table else 'طاولة غير موجودة',
            items=items,
            games=games,
            state=self.state,
            created_at=(self.created_at.isoformat() + 'Z') if self.created_at else None,
        )


class MenuOrderNotificationRead(db.Model):
    __tablename__ = 'menu_order_notification_reads'

    order_id = db.Column(db.Integer, db.ForeignKey('menu_order.id'), primary_key=True)
    user_id = db.Column(db.Integer, db.ForeignKey('users.id'), primary_key=True)


def menu_settings():
    return db.session.get(MenuSettings, 1) or MenuSettings(
        id=1, enabled=True, games=False, hidden_products='[]', public_origin='')


def qr_png(url, center_label=None):
    code = qrencoder.QRCode(None, qrencoder.QRErrorCorrectLevel.H)
    code.addData(url)
    code.make()
    size = len(code.modules)
    image = Image.new('RGB', ((size + 8) * 5, (size + 8) * 5), 'white')
    draw = ImageDraw.Draw(image)
    for y, row in enumerate(code.modules):
        for x, dark in enumerate(row):
            if dark:
                draw.rectangle(((x + 4)*5, (y + 4)*5, (x + 5)*5-1, (y + 5)*5-1), fill='black')
    if center_label is not None:
        label = str(center_label)
        font = ImageFont.load_default()
        for font_path in ('C:/Windows/Fonts/arial.ttf', 'DejaVuSans.ttf'):
            try:
                font = ImageFont.truetype(font_path, 32)
                break
            except OSError:
                continue
        bounds = draw.textbbox((0, 0), label, font=font)
        text_width, text_height = bounds[2] - bounds[0], bounds[3] - bounds[1]
        cx, cy = image.width // 2, image.height // 2
        pad = 10
        draw.rounded_rectangle((cx-text_width//2-pad, cy-text_height//2-pad,
                                cx+(text_width+1)//2+pad, cy+(text_height+1)//2+pad),
                               radius=8, fill='white', outline='black', width=2)
        draw.text((cx-text_width//2-bounds[0], cy-text_height//2-bounds[1]),
                  label, font=font, fill='black')
    output = io.BytesIO()
    image.save(output, format='PNG')
    return base64.b64encode(output.getvalue()).decode()


def install_menu(app):
    @app.get('/menu')
    def electronic_menu_page():
        html = MENU_HTML.replace('__MENU_BASE__', request.script_root.rstrip('/'))
        return html, 200, {'Content-Type': 'text/html; charset=utf-8'}

    @app.get('/menu/data')
    def electronic_menu_data():
        settings = menu_settings()
        if not settings.enabled:
            return failure('المنيو غير متاح حالياً.', 404)
        table_id = request.args.get('table', type=int)
        table = db.session.get(Table, table_id) if table_id else None
        if table_id and not table:
            return failure('الطاولة غير موجودة.', 404)
        hidden = set(json.loads(settings.hidden_products))
        products = []
        for p in Product.query.order_by(Product.category, Product.name):
            if p.id in hidden:
                continue
            variants = [dict(id=v.id, name=v.name, price=v.selling_price,
                             available=(p.stock_quantity if p.shared_stock else v.stock_quantity) > 0)
                        for v in p.variants] if p.has_variants else []
            products.append(dict(id=p.id, name=p.name, category=p.category, description=p.description or '',
                                 image_url=p.image_url or '',
                                 price=p.selling_price, available=p.stock_quantity > 0,
                                 weight=bool(p.is_weight), unit=p.weight_unit_grams or 1000,
                                 variants=variants))
        games = []
        if settings.games and get_settings()['tabs']['games']:
            for station in GameStation.query.order_by(GameStation.id):
                games.append(dict(id=station.id, name=station.name, hourly_rate=station.hourly_rate,
                                  available=not bool(GameSession.query.filter_by(active_station_id=station.id).first())))
        activity = get_settings()
        tables = [t.to_dict() for t in Table.query.order_by(Table.table_number).all()]
        return jsonify(business_name=activity['business_name'], branding=activity['branding'], table_name=table.name if table else None,
                       table_id=table.id if table else None, tables=tables, products=products, games=games)

    @app.post('/menu/order')
    def electronic_menu_order():
        settings = menu_settings()
        data = request.get_json(silent=True) or {}
        if not settings.enabled:
            return failure('المنيو غير متاح حالياً.', 404)
        try:
            table_id = data.get('table_id')
            if type(table_id) is not int or not db.session.get(Table, table_id):
                raise ValueError('امسح رمز الطاولة أو الجهاز لإرسال الطلب.')
            key = data.get('request_key')
            if not isinstance(key, str) or len(key) != 32 or not all(c in '0123456789abcdef' for c in key):
                raise ValueError('معرّف الطلب غير صالح.')
            old = MenuOrder.query.filter_by(request_key=key).first()
            if old:
                return jsonify(id=old.id, state=old.state)
            hidden = set(json.loads(settings.hidden_products))
            raw = data.get('items', [])
            if not isinstance(raw, list) or len(raw) > 100:
                raise ValueError('قائمة المنتجات غير صالحة.')
            clean = []
            for item in raw:
                p = db.session.get(Product, item.get('product_id'))
                if not p or p.id in hidden:
                    raise ValueError('أحد الأصناف غير متاح.')
                clean.append(dict(product_id=p.id, variant_id=item.get('variant_id'),
                                  quantity=item.get('quantity')))
            normalized = normalized_items({'items': clean}, saved_prices=True)
            grouped = {}
            for p, v, qty, price, _, effective in normalized:
                line_key = (p.id, v.id if v else None)
                line = grouped.setdefault(line_key, {'product': p, 'variant': v,
                    'quantity': 0, 'total': 0})
                line['quantity'] += qty
                line['total'] = round(line['total'] + price * effective, 2)
            snapshots = []
            for line in grouped.values():
                p, v, qty = line['product'], line['variant'], line['quantity']
                stock = v.stock_quantity if v and not p.shared_stock else p.stock_quantity
                if qty > stock:
                    raise ValueError('الكمية المطلوبة غير متوفرة.')
                if p.has_variants and not v:
                    raise ValueError('اختر قياس المنتج.')
                snapshots.append(dict(product_id=p.id, variant_id=v.id if v else None,
                                      quantity=qty, unit_selling_price=v.selling_price if v else p.selling_price, discount=0,
                                      name=f'{p.name} ({v.name})' if v else p.name,
                                      is_weight=bool(p.is_weight),
                                      weight_unit_grams=p.weight_unit_grams if p.is_weight else None,
                                      total=line['total']))
            games = data.get('games', [])
            if not isinstance(games, list) or len(games) > 20 or (games and
                    not (settings.games and get_settings()['tabs']['games'])):
                raise ValueError('قسم الألعاب غير متاح.')
            game_rows = []
            for game in games:
                station = db.session.get(GameStation, game.get('station_id'))
                minutes = game.get('minutes')
                if not station or type(minutes) is not int or not 1 <= minutes <= 1440:
                    raise ValueError('مدة اللعب غير صالحة.')
                game_rows.append(dict(station_id=station.id, name=station.name, minutes=minutes,
                                      total=round(station.hourly_rate * minutes / 60)))
            if not snapshots and not game_rows:
                raise ValueError('السلة فارغة.')
            order = MenuOrder(request_key=key, table_id=table_id, items=json.dumps(snapshots),
                              games=json.dumps(game_rows), state='pending')
            db.session.add(order)
            db.session.commit()
            return jsonify(id=order.id, state=order.state), 201
        except (ValueError, TypeError, AttributeError, IntegrityError) as error:
            db.session.rollback()
            return failure(str(error) if isinstance(error, ValueError) else 'تعذر إرسال الطلب.', 400)

    @app.route('/api/menu/manage', methods=['GET', 'PUT'])
    def menu_management():
        row = menu_settings()
        if request.method == 'PUT':
            data = request.get_json() or {}
            hidden = data.get('hidden_products', [])
            origin = data.get('public_origin', '').strip().rstrip('/')
            if (type(data.get('enabled')) is not bool or type(data.get('games')) is not bool
                    or not isinstance(hidden, list) or any(type(i) is not int for i in hidden)
                    or len(origin) > 500 or (origin and not origin.startswith(('http://', 'https://')))):
                return failure('إعدادات المنيو غير صالحة.', 400)
            row.enabled, row.games = data['enabled'], data['games']
            row.hidden_products, row.public_origin = json.dumps(hidden), origin
            db.session.merge(row)
            db.session.commit()
        origin = row.public_origin or (request.host_url.rstrip('/') + request.script_root.rstrip('/'))
        links = []
        for table in Table.query.order_by(Table.table_number):
            url = f'{origin}/menu?table={table.id}'
            links.append(dict(id=table.id, table_number=table.table_number,
                              name=table.name or f'طاولة {table.table_number}',
                              url=url, qr=qr_png(url, table.table_number)))
        return jsonify(enabled=row.enabled, games=row.games, public_origin=row.public_origin,
                       hidden_products=json.loads(row.hidden_products), links=links,
                       url=f'{origin}/menu', products=[dict(id=p.id, name=p.name)
                       for p in Product.query.order_by(Product.name)])

    @app.route('/api/menu/orders', methods=['GET', 'POST'])
    def menu_staff_orders():
        if request.method == 'GET':
            include_prices = has_permission('sales.create') or has_permission('sales.view_all')
            return jsonify(orders=[o.payload(include_prices=include_prices)
                                  for o in MenuOrder.query.filter_by(state='pending')
                                  .order_by(MenuOrder.id).all()])
        data = request.get_json() or {}
        try:
            order = db.session.get(MenuOrder, data.get('id'), with_for_update=True)
            if not order or order.state != 'pending':
                raise ValueError('الطلب غير متاح للمراجعة.')
            if data.get('action') == 'reject':
                order.state = 'rejected'
            elif data.get('action') == 'accept':
                lock_cart(order.table_id)
                table = db.session.get(Table, order.table_id)
                if not table or current_ticket(order.table_id)[0]:
                    raise ValueError('أكمل طلب المطبخ المرتبط بالطاولة أولاً.')
                lines = json.loads(order.items)
                normalized = normalized_items({'items': lines}, saved_prices=True)
                active = ActiveOrder.query.filter_by(table_id=table.id).first()
                snapshot = json.loads(active.cart_state) if active and active.cart_state else {
                    'items': [], 'global_discount': 0}
                if not active and lines:
                    active = ActiveOrder(table_id=table.id, cashier_id=g.current_user.id)
                    db.session.add(active)
                    db.session.flush()
                for p, v, qty, price, discount, effective in normalized:
                    name = f'{p.name} ({v.name})' if v else p.name
                    snapshot['items'].append(dict(product_id=p.id, variant_id=v.id if v else None,
                        quantity=qty, unit_selling_price=price, discount=discount, product_name=name,
                        is_weight=p.is_weight, weight_unit_grams=p.weight_unit_grams))
                    db.session.add(ActiveOrderItem(active_order_id=active.id, product_id=p.id,
                        variant_id=v.id if v else None, variant_name=v.name if v else None,
                        product_name=name, quantity=qty, unit_price=price-discount,
                        total_price=(price-discount)*effective))
                    active.total_amount = (active.total_amount or 0) + (price-discount)*effective
                if active and lines:
                    active.cart_state = json.dumps(snapshot)
                    table.is_active = True
                for game in json.loads(order.games):
                    station = db.session.get(GameStation, game['station_id'], with_for_update=True)
                    if not station or GameSession.query.filter_by(active_station_id=station.id).first():
                        raise ValueError('جهاز اللعب مشغول أو غير موجود.')
                    now = int(time())
                    db.session.add(GameSession(station_id=station.id, active_station_id=station.id,
                        station_name=station.name, game=station.game, hourly_rate=station.hourly_rate,
                        started_at=now, limit_minutes=game['minutes'], state='running', table_id=table.id))
                order.state = 'accepted'
            else:
                raise ValueError('الإجراء غير صالح.')
            db.session.commit()
            return jsonify(status='success')
        except (ValueError, TypeError, IntegrityError, OperationalError) as error:
            db.session.rollback()
            return failure(str(error) if isinstance(error, ValueError) else 'تعذر تحديث الطلب.', 409)

    @app.get('/api/menu/notifications')
    def menu_order_notifications():
        reads = db.session.query(MenuOrderNotificationRead.order_id).filter_by(
            user_id=g.current_user.id).all()
        read_ids = {order_id for order_id, in reads}
        notifications = []
        for order in MenuOrder.query.filter_by(state='pending').order_by(
                MenuOrder.created_at.desc(), MenuOrder.id.desc()).all():
            table = db.session.get(Table, order.table_id)
            notifications.append(dict(
                id=order.id,
                type='menu_order',
                table_name=(table.name or f'طاولة {table.table_number}') if table else 'طاولة غير موجودة',
                table_number=table.table_number if table else None,
                timestamp=order.created_at.isoformat() + 'Z' if order.created_at else None,
                read=order.id in read_ids,
            ))
        return jsonify(notifications=notifications)

    @app.post('/api/menu/notifications/<int:order_id>/read')
    def read_menu_order_notification(order_id):
        if db.session.get(MenuOrder, order_id) is None:
            return failure('الإشعار غير موجود.', 404)
        key = (order_id, g.current_user.id)
        if db.session.get(MenuOrderNotificationRead, key) is None:
            try:
                db.session.add(MenuOrderNotificationRead(order_id=key[0], user_id=key[1]))
                db.session.commit()
            except IntegrityError:
                db.session.rollback()
                if db.session.get(MenuOrderNotificationRead, key) is None:
                    raise
        return jsonify(status='success')
