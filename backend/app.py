import os
import json
from catalog_search import catalog_search
import random
from datetime import datetime, timedelta
from time import time
from werkzeug.exceptions import BadRequest
from report_filters import report_window
from flask import Flask, request, jsonify, g
from flask_cors import CORS
from werkzeug.security import generate_password_hash, check_password_hash
from sqlalchemy.exc import OperationalError
from config import Config

from models import db, User, OTPCode, Product, ProductVariant, ProductCategory, VariantType, Sale, SaleItem, Expense, RestockHistory, Table, ActiveOrder, ActiveOrderItem
from core_system import core
import actions
from security import install_security, issue_session, manageable, revoke, failure, normalize_owner_phone
from transactions import (create_sale_transaction, get_checkout_target, save_table_transaction,
                          table_order_revision, transfer_account)
from transactions import number
from timed_games import GameTable, active_table_games, ensure_game_tables, install_timed_games, lock_game_table, upgrade_game_sessions
from hr_finance import install_hr_finance
from report_exports import install_exports
from roles_api import install_roles
from role_access import has_permission, role_exists, permissions_for, role_rank
from licensing import install_licensing
from system_settings import install_settings, get_settings
from kitchen import (KitchenLine, KitchenProduct, configure_product, install_kitchen, product_has_open_prep,
                     product_payloads)
from label_printing import available_printers, make_barcode, preview_data_url, print_stickers
from receipt_printing import E801M_RECEIPT_PRINTER, print_receipt, receipt_rows
from remote_support import support_bp
from peer_gateway import install_peer_gateway
from cashier_network import install_cashier_network
from db_replication import replication_bp
from electronic_menu import install_menu

def create_app(test_config=None):
    app = Flask(__name__)
    app.config.from_object(Config)
    if test_config:
        app.config.update(test_config)

    CORS(app)
    db.init_app(app)
    install_licensing(app)
    install_cashier_network(app)
    install_peer_gateway(app)
    install_security(app)
    install_settings(app)
    install_kitchen(app)
    install_roles(app)
    install_hr_finance(app)
    install_timed_games(app)
    install_menu(app)
    app.register_blueprint(support_bp)
    app.register_blueprint(replication_bp)

    with app.app_context():
        try:
            db.create_all()
            category_order_migrated = False
            try:
                db.session.execute(db.text('ALTER TABLE product_categories ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0'))
                db.session.commit()
                category_order_migrated = True
            except Exception:
                db.session.rollback()
            if category_order_migrated:
                db.session.execute(db.text('UPDATE product_categories SET sort_order = id'))
                db.session.commit()
            ensure_game_tables()
            if ProductCategory.query.count() == 0:
                db.session.add_all(ProductCategory(name=name, sort_order=index) for index, name in enumerate(['مشروبات', 'حلويات', 'سناكس', 'ملابس', 'أحذية']))
            if VariantType.query.count() == 0:
                db.session.add_all([
                    VariantType(name='القياس', values_json=json.dumps(['S', 'M', 'L', 'XL', 'XXL'], ensure_ascii=False)),
                    VariantType(name='اللون', values_json=json.dumps(['أحمر', 'أزرق', 'أسود', 'أبيض'], ensure_ascii=False)),
                    VariantType(name='الحجم', values_json=json.dumps(['صغير', 'وسط', 'كبير'], ensure_ascii=False)),
                    VariantType(name='الطعم', values_json='[]'),
                    VariantType(name='النوع', values_json='[]'),
                ])
            db.session.commit()
            for statement in [
                'ALTER TABLE hr_staff ADD COLUMN user_id INTEGER REFERENCES users(id)',
                'CREATE UNIQUE INDEX IF NOT EXISTS ix_hr_staff_user ON hr_staff (user_id)',
                "ALTER TABLE hr_payroll ADD COLUMN calculation TEXT DEFAULT '{}'",
                "ALTER TABLE expenses ADD COLUMN source VARCHAR(20) DEFAULT 'manual'",
                'ALTER TABLE expenses ADD COLUMN source_key VARCHAR(100)',
                'CREATE UNIQUE INDEX IF NOT EXISTS ix_expenses_source_key ON expenses (source_key)',
                'ALTER TABLE active_orders ADD COLUMN cart_state TEXT',
                "ALTER TABLE custom_roles ADD COLUMN default_page VARCHAR(24) NOT NULL DEFAULT ''",
                'ALTER TABLE game_sessions ADD COLUMN limit_minutes INTEGER',
                'ALTER TABLE game_sessions ADD COLUMN station_id INTEGER',
                'ALTER TABLE game_sessions ADD COLUMN state VARCHAR(12)',
                'ALTER TABLE game_sessions ADD COLUMN paused_at BIGINT',
                'ALTER TABLE game_sessions ADD COLUMN paused_seconds BIGINT',
                'ALTER TABLE game_sessions ADD COLUMN limit_reached_at BIGINT',
                'ALTER TABLE game_sessions ADD COLUMN billed_minutes INTEGER',
                'ALTER TABLE sales ADD COLUMN checkout_key VARCHAR(80)',
                'ALTER TABLE sales ADD COLUMN order_type VARCHAR(20)',
                'ALTER TABLE sales ADD COLUMN table_name VARCHAR(50)',
                'ALTER TABLE sale_items ADD COLUMN is_weight BOOLEAN',
                'ALTER TABLE sale_items ADD COLUMN weight_unit_grams INTEGER',
                'ALTER TABLE products ADD COLUMN has_variants BOOLEAN DEFAULT FALSE',
                'ALTER TABLE products ADD COLUMN shared_stock BOOLEAN DEFAULT FALSE',
                'ALTER TABLE products ADD COLUMN shared_prices BOOLEAN DEFAULT TRUE',
                "ALTER TABLE products ADD COLUMN description TEXT DEFAULT ''",
                'ALTER TABLE product_variants ADD COLUMN image_url VARCHAR(500)',
                "ALTER TABLE product_variants ADD COLUMN description TEXT DEFAULT ''",
                'ALTER TABLE sale_items ADD COLUMN variant_id INTEGER REFERENCES product_variants(id)',
                'ALTER TABLE sale_items ADD COLUMN variant_name VARCHAR(150)',
                'ALTER TABLE active_order_items ADD COLUMN variant_id INTEGER REFERENCES product_variants(id)',
                'ALTER TABLE active_order_items ADD COLUMN variant_name VARCHAR(150)',
                'CREATE UNIQUE INDEX IF NOT EXISTS ix_sales_checkout_key ON sales (checkout_key)',
            ]:
                try:
                    db.session.execute(db.text(statement))
                    db.session.commit()
                except Exception:
                    db.session.rollback()
            
            upgrade_game_sessions()
            # Simple migration to add columns if they don't exist
            try:
                db.session.execute(db.text('ALTER TABLE products ADD COLUMN is_weight BOOLEAN DEFAULT FALSE'))
                db.session.commit()
            except Exception:
                db.session.rollback()

            try:
                db.session.execute(db.text('ALTER TABLE products ADD COLUMN weight_unit_grams INTEGER DEFAULT 1000'))
                db.session.commit()
            except Exception:
                db.session.rollback()

            try:
                db.session.execute(db.text('ALTER TABLE products ADD COLUMN weight_increment_step FLOAT DEFAULT 100.0'))
                db.session.commit()
            except Exception:
                db.session.rollback()
                
            try:
                db.session.execute(db.text('ALTER TABLE products ADD COLUMN barcode VARCHAR(100) DEFAULT NULL'))
                db.session.commit()
            except Exception:
                db.session.rollback()

            try:
                db.session.execute(db.text('ALTER TABLE restock_history ADD COLUMN note VARCHAR(255) DEFAULT NULL'))
                db.session.commit()
            except Exception:
                db.session.rollback()

            # Seed initial Developer account if users table is empty
            manager = app.extensions.get('pos_license')
            if manager:
                from customer_bootstrap import bootstrap_customer
                bootstrap_customer(manager.deployment)
            if (User.query.count() == 0 and not app.config.get('LICENSE_REQUIRED')
                    and not app.config.get('CLOUD_TENANT')
                    and not getattr(__import__('sys'), 'frozen', False)):
                dev = User(
                    username='admin',
                    password_hash=generate_password_hash('admin123'),
                    full_name='المطور الرئيسي',
                    role='developer',
                    is_active=True
                )
                db.session.add(dev)
     
                # Seed sample products
                sample_products = [
                    Product(name='مشروب بيبسي 330 مل', purchase_price=500, selling_price=750, stock_quantity=50, category='مشروبات'),
                    Product(name='شيبس ليز بالملح 50غم', purchase_price=750, selling_price=1000, stock_quantity=40, category='سناكس'),
                    Product(name='ماء معدني 500 مل', purchase_price=250, selling_price=500, stock_quantity=100, category='مشروبات'),
                    Product(name='شوكولاتة جالاكسي سادة', purchase_price=1000, selling_price=1500, stock_quantity=30, category='حلويات'),
                ]
                for p in sample_products:
                    db.session.add(p)
                    db.session.flush()
                    db.session.add(RestockHistory(
                        product_id=p.id,
                        quantity=p.stock_quantity,
                        purchase_price=p.purchase_price,
                        note='أول عملية شراء (إضافة المنتج)',
                        created_at=p.created_at or datetime.utcnow()
                    ))

                db.session.commit()
                print("Seeded default developer user and sample products.")

            # Ensure all existing products have an initial purchase record in RestockHistory
            all_prods = Product.query.all()
            for p in all_prods:
                if RestockHistory.query.filter_by(product_id=p.id).count() == 0:
                    db.session.add(RestockHistory(
                        product_id=p.id,
                        quantity=p.stock_quantity,
                        purchase_price=p.purchase_price,
                        note='أول عملية شراء (إضافة المنتج)',
                        created_at=p.created_at or datetime.utcnow()
                    ))
            db.session.commit()
        except Exception as initialization_error:
            print(f"Database initialization warning: {initialization_error}")

    @app.route('/api/health', methods=['GET'])
    def health_check():
        db_connected = False
        try:
            db.session.execute(db.select(1))
            db_connected = True
        except Exception as e:
            pass

        return jsonify({
            'status': 'success',
            'server': 'online',
            'db_type': app.config['DATABASE_TYPE'],
            'db_connected': db_connected
        })

    @app.errorhandler(BadRequest)
    def bad_report_request(error):
        return failure(error.description, 400)

    @app.errorhandler(OperationalError)
    def handle_db_error(e):
        try:
            db.session.rollback()
        except Exception:
            pass
        return jsonify({
            'status': 'error',
            'message': 'تعذر فتح بيانات النظام. أعد تشغيل البرنامج، وإذا استمرت المشكلة تواصل مع الدعم.'
        }), 503


    # ================= AUTHENTICATION APIs =================
    @app.route('/api/auth/register', methods=['POST'])
    def register():
        if role_rank(g.current_user.role) <= 0 or not permissions_for("cashier") <= permissions_for(g.current_user.role):
            return jsonify(message="لا يمكنك إنشاء حساب بصلاحيات تتجاوز صلاحياتك."), 403
        data = request.get_json() or {}
        username = data.get('username', '').strip()
        password = data.get('password', '')
        full_name = data.get('full_name', '').strip()

        if not username or len(password) < 8 or not full_name:
            return jsonify({'status': 'error', 'message': 'الاسم واسم المستخدم مطلوبان وكلمة المرور 8 أحرف على الأقل'}), 400

        if User.query.filter_by(username=username).first():
            return jsonify({'status': 'error', 'message': 'اسم المستخدم مسجل مسبقاً'}), 400

        # Default role for new signups is cashier
        new_user = User(
            username=username,
            password_hash=generate_password_hash(password),
            full_name=full_name,
            role='cashier',
            is_active=True
        )
        db.session.add(new_user)
        db.session.commit()

        return jsonify({
            'status': 'success',
            'message': 'تم إنشاء الحساب بنجاح كـ "كاشير"',
            'user': new_user.to_dict()
        }), 201

    @app.route('/api/auth/login', methods=['POST'])
    def login():
        data = request.get_json() or {}
        username = data.get('username', '').strip()
        password = data.get('password', '')

        user = User.query.filter_by(username=username).first()
        if user is None:
            normalized = normalize_owner_phone(username)
            if normalized and normalized != username:
                user = User.query.filter_by(username=normalized, role='owner').first()
        if not user or not check_password_hash(user.password_hash, password):
            return jsonify({'status': 'error', 'message': 'اسم المستخدم أو كلمة المرور غير صحيحة'}), 401

        if not user.is_active:
            return jsonify({'status': 'error', 'message': 'الحساب معطل من قبل الإدارة'}), 403

        return jsonify({
            'status': 'success',
            'message': 'تم تسجيل الدخول بنجاح',
            'token': issue_session(user),
            'user': user.to_dict()
        })

    @app.route('/api/auth/request-otp', methods=['POST'])
    def request_otp():
        data = request.get_json() or {}
        username = data.get('username', '').strip()

        user = User.query.filter_by(username=username).first()
        if not user:
            return jsonify({'status': 'error', 'message': 'اسم المستخدم غير موجود'}), 44

        code = str(random.randint(100000, 999999))
        expires_at = datetime.utcnow() + timedelta(minutes=10)

        otp = OTPCode(username=username, code=code, expires_at=expires_at)
        db.session.add(otp)
        db.session.commit()

        return jsonify({
            'status': 'success',
            'message': f'رمز التحقق OTP الخاص بك هو: {code} (صالح لمدة 10 دقائق)',
            'otp_code': code
        })

    @app.route('/api/auth/reset-password', methods=['POST'])
    def reset_password():
        data = request.get_json() or {}
        username = data.get('username', '').strip()
        code = data.get('code', '').strip()
        new_password = data.get('new_password', '')

        otp = OTPCode.query.filter_by(username=username, code=code, is_used=False).order_by(OTPCode.id.desc()).first()
        if not otp or otp.expires_at < datetime.utcnow():
            return jsonify({'status': 'error', 'message': 'رمز التحقق غير صحيح أو منتهي الصلاحية'}), 400

        user = User.query.filter_by(username=username).first()
        if not user:
            return jsonify({'status': 'error', 'message': 'المستخدم غير موجود'}), 404

        user.password_hash = generate_password_hash(new_password)
        otp.is_used = True
        db.session.commit()

        return jsonify({'status': 'success', 'message': 'تم إعادة تعيين كلمة المرور بنجاح'})

    # ================= EMPLOYEES & USERS APIs =================
    @app.route('/api/users', methods=['GET'])
    def get_users():
        users = User.query.order_by(User.id.asc()).all()
        return jsonify({'status': 'success', 'users': [u.to_dict() for u in users]})

    @app.route('/api/users/<int:user_id>/role', methods=['PUT'])
    def update_user_role(user_id):
        data = request.get_json() or {}
        new_role = data.get('role')
        if not role_exists(new_role):
            return jsonify({'status': 'error', 'message': 'دور غير صالح'}), 400

        user = User.query.get(user_id)
        if not user:
            return jsonify({'status': 'error', 'message': 'المستخدم غير موجود'}), 404

        if not manageable(user, new_role):
            return failure('لا يمكنك تعديل حسابك أو إدارة دور مساوٍ أو أعلى من دورك.')
        revoke(user.id)
        user.role = new_role
        db.session.commit()
        return jsonify({'status': 'success', 'message': f'تم تغيير دور المستخدم إلى {new_role}', 'user': user.to_dict()})

    @app.route('/api/users/<int:user_id>/toggle-active', methods=['PUT'])
    def toggle_user_active(user_id):
        user = User.query.get(user_id)
        if not user:
            return jsonify({'status': 'error', 'message': 'المستخدم غير موجود'}), 404

        if not manageable(user):
            return failure('لا يمكنك تعطيل حسابك أو إدارة دور مساوٍ أو أعلى من دورك.')
        revoke(user.id)
        user.is_active = not user.is_active
        db.session.commit()
        return jsonify({'status': 'success', 'message': 'تم تغيير حالة الحساب', 'user': user.to_dict()})

    # ================= PRODUCT CATALOG APIs =================
    def _catalog_name(data):
        name = str((data or {}).get('name') or '').strip()
        if not name or len(name) > 80:
            raise ValueError('اكتب اسماً للفئة أو لنوع القياس (حتى 80 حرفاً).')
        return name

    def _catalog_values(data):
        values = (data or {}).get('values') or []
        if not isinstance(values, list):
            raise ValueError('قيم نوع القياس يجب أن تكون قائمة.')
        cleaned = []
        for value in values:
            text = str(value or '').strip()
            if text and text not in cleaned:
                cleaned.append(text[:80])
        return cleaned

    @app.route('/api/catalog/categories', methods=['GET', 'POST'])
    def catalog_categories():
        if request.method == 'GET':
            rows = ProductCategory.query.order_by(ProductCategory.sort_order, ProductCategory.id).all()
            return jsonify({'status': 'success', 'categories': [row.to_dict() for row in rows]})
        try:
            name = _catalog_name(request.get_json())
            if name == 'عام':
                raise ValueError('فئة «عام» موجودة تلقائياً ولا تحتاج إلى إنشاء.')
            if ProductCategory.query.filter_by(name=name).first():
                raise ValueError('هذه الفئة موجودة مسبقاً.')
            max_order = db.session.query(db.func.max(ProductCategory.sort_order)).scalar() or 0
            row = ProductCategory(name=name, sort_order=max_order + 1)
            db.session.add(row)
            db.session.commit()
            return jsonify({'status': 'success', 'category': row.to_dict()}), 201
        except ValueError as error:
            db.session.rollback()
            return failure(str(error), 400)

    @app.route('/api/catalog/categories/<int:category_id>', methods=['PUT', 'DELETE'])
    def catalog_category(category_id):
        row = db.session.get(ProductCategory, category_id)
        if not row:
            return failure('الفئة غير موجودة.', 404)
        if request.method == 'DELETE':
            if Product.query.filter_by(category=row.name).first():
                return failure('لا يمكن حذف فئة مرتبطة بمنتجات. انقل منتجاتها إلى فئة أخرى أولاً.', 400)
            db.session.delete(row)
            db.session.commit()
            return jsonify({'status': 'success', 'message': 'تم حذف الفئة.'})
        try:
            data = request.get_json() or {}
            if 'name' in data:
                name = _catalog_name(data)
                if name == 'عام':
                    raise ValueError('فئة «عام» محفوظة تلقائياً.')
                duplicate = ProductCategory.query.filter_by(name=name).first()
                if duplicate and duplicate.id != row.id:
                    raise ValueError('هذه الفئة موجودة مسبقاً.')
                Product.query.filter_by(category=row.name).update({'category': name})
                row.name = name
            if 'sort_order' in data:
                try:
                    row.sort_order = max(0, int(data['sort_order']))
                except (TypeError, ValueError):
                    raise ValueError('ترتيب الفئة غير صالح.')
            db.session.commit()
            return jsonify({'status': 'success', 'category': row.to_dict()})
        except ValueError as error:
            db.session.rollback()
            return failure(str(error), 400)

    @app.route('/api/catalog/variant-types', methods=['GET', 'POST'])
    def catalog_variant_types():
        if request.method == 'GET':
            rows = VariantType.query.order_by(VariantType.name).all()
            return jsonify({'status': 'success', 'variant_types': [row.to_dict() for row in rows]})
        try:
            name = _catalog_name(request.get_json())
            row = VariantType.query.filter_by(name=name).first()
            values = _catalog_values(request.get_json())
            if row:
                existing = row.to_dict()['values']
                values = existing + [value for value in values if value not in existing]
            else:
                row = VariantType(name=name)
                db.session.add(row)
            row.values_json = json.dumps(values, ensure_ascii=False)
            db.session.commit()
            return jsonify({'status': 'success', 'variant_type': row.to_dict()}), 201
        except ValueError as error:
            db.session.rollback()
            return failure(str(error), 400)

    @app.route('/api/catalog/variant-types/<int:type_id>', methods=['PUT', 'DELETE'])
    def catalog_variant_type(type_id):
        row = db.session.get(VariantType, type_id)
        if not row:
            return failure('نوع القياس غير موجود.', 404)
        if request.method == 'DELETE':
            db.session.delete(row)
            db.session.commit()
            return jsonify({'status': 'success', 'message': 'تم حذف نوع القياس. القياسات الموجودة لا تتأثر.'})
        try:
            data = request.get_json()
            name = _catalog_name(data)
            duplicate = VariantType.query.filter_by(name=name).first()
            if duplicate and duplicate.id != row.id:
                raise ValueError('نوع القياس موجود مسبقاً.')
            row.name = name
            row.values_json = json.dumps(_catalog_values(data), ensure_ascii=False)
            db.session.commit()
            return jsonify({'status': 'success', 'variant_type': row.to_dict()})
        except ValueError as error:
            db.session.rollback()
            return failure(str(error), 400)

    # ================= PRODUCTS & INVENTORY APIs =================
    def _check_unique_barcode(barcode, ignore_product_id=None, ignore_variant_id=None):
        if not barcode:
            return
        prod_match = Product.query.filter_by(barcode=barcode).first()
        if prod_match and prod_match.id != ignore_product_id:
            raise ValueError(f'الباركود ({barcode}) مستخدم بالفعل للمنتج: {prod_match.name}')
        var_match = ProductVariant.query.filter_by(barcode=barcode).first()
        if var_match and var_match.id != ignore_variant_id:
            raise ValueError(f'الباركود ({barcode}) مستخدم بالفعل للقياس: {var_match.name}')

    def _sync_product_variants(product, variants_data, shared_stock, shared_prices=True):
        if not isinstance(variants_data, list):
            return
        existing_by_id = {v.id: v for v in product.variants}
        keep_ids = set()
        seen_barcodes = set()
        if product.barcode:
            seen_barcodes.add(product.barcode)
        total_variant_stock = 0.0
        synced_variants = []

        for v_data in variants_data:
            v_name = str(v_data.get('name') or '').strip()
            if not v_name:
                continue
            v_id = v_data.get('id')
            v_barcode = str(v_data.get('barcode') or '').strip() or None
            if v_barcode:
                if v_barcode in seen_barcodes:
                    raise ValueError(f'الباركود ({v_barcode}) مكرر ضمن قياسات نفس المنتج.')
                seen_barcodes.add(v_barcode)
                _check_unique_barcode(v_barcode, ignore_product_id=product.id, ignore_variant_id=v_id)

            attrs = v_data.get('attributes')
            attrs_json = json.dumps(attrs if isinstance(attrs, dict) else {}, ensure_ascii=False)
            p_price = float(product.purchase_price if shared_prices else v_data.get('purchase_price', product.purchase_price))
            s_price = float(product.selling_price if shared_prices else v_data.get('selling_price', product.selling_price))
            v_stock = 0.0 if shared_stock else float(v_data.get('stock_quantity') or 0)
            v_image = str(v_data.get('image_url') or '').strip()
            v_description = str(v_data.get('description') or '').strip()
            total_variant_stock += v_stock

            if v_id and v_id in existing_by_id:
                variant = existing_by_id[v_id]
                variant.name = v_name
                variant.attributes_json = attrs_json
                variant.barcode = v_barcode
                variant.purchase_price = p_price
                variant.selling_price = s_price
                variant.stock_quantity = v_stock
                variant.image_url = v_image or None
                variant.description = v_description
                keep_ids.add(v_id)
            else:
                variant = ProductVariant(
                    product_id=product.id,
                    name=v_name,
                    attributes_json=attrs_json,
                    barcode=v_barcode,
                    purchase_price=p_price,
                    selling_price=s_price,
                    stock_quantity=v_stock,
                    image_url=v_image or None,
                    description=v_description,
                )
                db.session.add(variant)
            synced_variants.append(variant)

        for v_id, variant in existing_by_id.items():
            if v_id not in keep_ids:
                db.session.delete(variant)

        db.session.flush()
        if not shared_stock and product.has_variants:
            product.stock_quantity = total_variant_stock
        return synced_variants

    @app.route('/api/products', methods=['GET'])
    def get_products():
        query_str = request.args.get('search', '').strip()
        min_price = request.args.get('min_price', type=float)
        max_price = request.args.get('max_price', type=float)
        min_stock = request.args.get('min_stock', type=int)

        q = Product.query

        if min_price is not None:
            q = q.filter(Product.selling_price >= min_price)
        if max_price is not None:
            q = q.filter(Product.selling_price <= max_price)
        products = product_payloads(q.order_by(Product.id.desc()).all())
        if min_stock is not None:
            products = [p for p in products if p['stock_quantity'] >= min_stock]
        if query_str:
            products = catalog_search(products, query_str, view_costs=has_permission('financial.costs'))
        return jsonify({'status': 'success', 'count': len(products), 'products': products})

    @app.route('/api/products', methods=['POST'])
    def create_product():
        data = request.get_json() or {}
        name = data.get('name', '').strip()
        if not name:
            return jsonify({'status': 'error', 'message': 'اسم المنتج مطلوب'}), 400
            
        barcode = (data.get('barcode') or '').strip() or None
        has_variants = bool(data.get('has_variants', False))
        shared_stock = bool(data.get('shared_stock', False))
        shared_prices = bool(data.get('shared_prices', True))
        variants_data = data.get('variants') or []
        create_as_separate = bool(data.get('create_variants_as_products', False))
        prep_config = data.get('prep_config')

        try:
            if prep_config is not None and (not isinstance(prep_config, dict) or not has_permission('inventory.recipes')):
                raise ValueError('ليس لديك صلاحية حفظ إعدادات الوصفة.')
            recipe_stock = bool(prep_config and prep_config.get('recipe_stock') is True)
            if recipe_stock:
                data['stock_quantity'] = 0
                for draft in variants_data:
                    draft['stock_quantity'] = 0
            _check_unique_barcode(barcode)
            if create_as_separate and (not has_variants or not variants_data):
                raise ValueError('أضف قياساً واحداً على الأقل لإنشاء منتجات منفصلة.')
            if create_as_separate and shared_stock:
                raise ValueError('المنتجات المنفصلة تحتاج كمية مستقلة لكل قياس.')
            if create_as_separate:
                created = []
                seen_barcodes = set()
                for index, variant_data in enumerate(variants_data):
                    variant_name = str(variant_data.get('name') or '').strip()
                    if not variant_name:
                        continue
                    variant_barcode = str(variant_data.get('barcode') or '').strip() or None
                    if variant_barcode and variant_barcode in seen_barcodes:
                        raise ValueError('الباركود مكرر ضمن القياسات.')
                    if variant_barcode:
                        seen_barcodes.add(variant_barcode)
                    _check_unique_barcode(variant_barcode)
                    variant_purchase = float(data.get('purchase_price', 0) if shared_prices else variant_data.get('purchase_price', 0))
                    variant_selling = float(data.get('selling_price', 0) if shared_prices else variant_data.get('selling_price', 0))
                    item = Product(
                        name=f"{name} - {variant_name}", category=data.get('category', 'عام'),
                        barcode=variant_barcode, image_url=str(variant_data.get('image_url') or data.get('image_url', '')),
                        description=str(variant_data.get('description') or data.get('description', '')),
                        purchase_price=variant_purchase, selling_price=variant_selling,
                        stock_quantity=float(variant_data.get('stock_quantity') or 0),
                        is_weight=bool(data.get('is_weight', False)),
                        weight_unit_grams=int(data.get('weight_unit_grams', 1000)),
                        weight_increment_step=float(data.get('weight_increment_step', 100.0)),
                    )
                    db.session.add(item)
                    db.session.flush()
                    if prep_config is not None:
                        recipes = prep_config.get('recipes') or {}
                        configure_product(item, dict(prep_config, recipes={'0': recipes.get(str(index))}))
                    db.session.add(RestockHistory(product_id=item.id, quantity=item.stock_quantity,
                        purchase_price=item.purchase_price, note=f'رصيد أولي للقياس: {variant_name}',
                        created_at=item.created_at or datetime.utcnow()))
                    if item.stock_quantity > 0 and item.purchase_price > 0:
                        db.session.add(Expense(
                            title=f'رصيد بضاعة أولي: {item.name}',
                            amount=round(item.stock_quantity / (item.weight_unit_grams if item.is_weight and item.weight_unit_grams > 0 else 1) * item.purchase_price, 2),
                            source='inventory',
                            category='مشتريات/بضاعة',
                            notes=f'رصيد أولي للقياس: {variant_name}',
                            created_by='النظام',
                        ))
                    created.append(item)
                if not created:
                    raise ValueError('أدخل أسماء القياسات قبل الحفظ.')
                db.session.commit()
                return jsonify({'status': 'success', 'message': f'تم إنشاء {len(created)} منتج منفصل للقياسات بنجاح',
                                'products': product_payloads(created)}), 201

            product = Product(
                name=name,
                image_url=data.get('image_url', ''),
                description=data.get('description', ''),
                purchase_price=float(data.get('purchase_price', 0)),
                selling_price=float(data.get('selling_price', 0)),
                stock_quantity=float(data.get('stock_quantity', 0)),
                category=data.get('category', 'عام'),
                barcode=barcode,
                is_weight=bool(data.get('is_weight', False)),
                weight_unit_grams=int(data.get('weight_unit_grams', 1000)),
                weight_increment_step=float(data.get('weight_increment_step', 100.0)),
                has_variants=has_variants,
                shared_stock=shared_stock,
                shared_prices=shared_prices,
            )
            db.session.add(product)
            db.session.flush() # To get product.id

            if has_variants and variants_data:
                _sync_product_variants(product, variants_data, shared_stock, shared_prices)
            if prep_config is not None:
                db.session.flush()
                db.session.expire(product, ['variants'])
                configure_product(product, prep_config, indexed=True)
        except (ValueError, TypeError, AttributeError) as error:
            db.session.rollback()
            return failure(str(error), 400)

        # Always log initial purchase record (سجل أول عملية شراء للمنتج)
        restock_log = RestockHistory(
            product_id=product.id,
            quantity=product.stock_quantity,
            purchase_price=product.purchase_price,
            note='أول عملية شراء (إضافة المنتج)',
            created_at=product.created_at or datetime.utcnow()
        )
        db.session.add(restock_log)

        if product.stock_quantity > 0 and product.purchase_price > 0:
            expense = Expense(
                title=f'رصيد بضاعة أولي: {product.name}',
                amount=round(product.stock_quantity / (product.weight_unit_grams if product.is_weight and product.weight_unit_grams > 0 else 1) * product.purchase_price, 2),
                source='inventory',
                category='مشتريات/بضاعة',
                notes=f'رصيد أولي لعدد {product.stock_quantity}',
                created_by='النظام'
            )
            db.session.add(expense)

        db.session.commit()
        return jsonify({'status': 'success', 'message': 'تم إضافة المنتج بنجاح', 'product': product_payloads([product])[0]}), 201

    @app.route('/api/products/<int:product_id>', methods=['PUT'])
    def update_product(product_id):
        product = Product.query.get(product_id)
        if not product:
            return jsonify({'status': 'error', 'message': 'المنتج غير موجود'}), 404

        data = request.get_json() or {}
        try:
            prep_config = data.get('prep_config')
            if prep_config is not None and (not isinstance(prep_config, dict) or not has_permission('inventory.recipes')):
                raise ValueError('ليس لديك صلاحية حفظ إعدادات الوصفة.')
            previous_variant_ids = {v.id for v in product.variants}
            previous_is_weight = product.is_weight
            previous_stock = product.stock_quantity
            had_individual_stock = product.has_variants and not product.shared_stock and bool(product.variants)
            product.name = data.get('name', product.name)
            product.image_url = data.get('image_url', product.image_url)
            product.description = data.get('description', product.description)
            product.purchase_price = float(data.get('purchase_price', product.purchase_price))
            product.selling_price = float(data.get('selling_price', product.selling_price))
            product.stock_quantity = float(data.get('stock_quantity', product.stock_quantity))
            product.category = data.get('category', product.category)
            if 'is_weight' in data:
                product.is_weight = bool(data.get('is_weight'))
            if 'weight_unit_grams' in data:
                product.weight_unit_grams = int(data.get('weight_unit_grams'))
            if 'weight_increment_step' in data:
                product.weight_increment_step = float(data.get('weight_increment_step'))
            if 'barcode' in data:
                barcode = (data.get('barcode') or '').strip() or None
                _check_unique_barcode(barcode, ignore_product_id=product.id)
                product.barcode = barcode
            if 'has_variants' in data:
                product.has_variants = bool(data.get('has_variants'))
            if 'shared_stock' in data:
                product.shared_stock = bool(data.get('shared_stock'))
            if 'shared_prices' in data:
                product.shared_prices = bool(data.get('shared_prices'))
            if product.has_variants and product.shared_prices:
                for variant in product.variants:
                    variant.purchase_price = product.purchase_price
                    variant.selling_price = product.selling_price
            synced_variants = None
            if 'variants' in data:
                synced_variants = _sync_product_variants(product, data.get('variants') or [], bool(product.shared_stock), bool(product.shared_prices))
                db.session.expire(product, ['variants'])
            if previous_variant_ids != {v.id for v in product.variants} or previous_is_weight != product.is_weight:
                rule = db.session.get(KitchenProduct, product.id)
                if rule and rule.recipe_stock and prep_config is None:
                    raise ValueError('أوقف الاحتساب حسب الوصفة أولاً قبل تغيير القياسات أو وحدة البيع.')
                if product_has_open_prep(product.id):
                    raise ValueError('أكمل طلبات التحضير قبل تغيير القياسات أو وحدة البيع.')
            if product.has_variants and not product.shared_stock and not had_individual_stock:
                if not product.variants:
                    raise ValueError('أضف قياساً واحداً على الأقل للمجموعة.')
                if abs(product.stock_quantity - previous_stock) > 0.000001:
                    raise ValueError(f'وزّع كامل الرصيد الحالي ({previous_stock:g}) على القياسات قبل الحفظ. استخدم التوريد لإضافة كمية جديدة.')
            if prep_config is not None:
                configure_product(product, prep_config, indexed=True, variant_order=synced_variants)

            db.session.commit()
            return jsonify({'status': 'success', 'message': 'تم تحديث بيانات المنتج', 'product': product_payloads([product])[0]})
        except (ValueError, TypeError, AttributeError) as error:
            db.session.rollback()
            return failure(str(error), 400)

    @app.route('/api/products/<int:product_id>/restock', methods=['POST'])
    def restock_product(product_id):
        product = Product.query.get(product_id)
        if not product:
            return jsonify({'status': 'error', 'message': 'المنتج غير موجود'}), 404
        rule = db.session.get(KitchenProduct, product_id)
        if rule and rule.recipe_stock:
            return failure('هذا المنتج يعتمد على الوصفة. ورّد المواد الأولية من المخزن.', 409)

        data = request.get_json() or {}
        try:
            added_qty = number(data.get('added_quantity', 0))
            for key in ['purchase_price', 'selling_price']:
                if data.get(key) is not None and number(data[key]) < 0:
                    raise ValueError('الأسعار لا يمكن أن تكون سالبة.')
        except ValueError as error:
            return failure(str(error), 400)
        new_purchase_price = data.get('purchase_price')
        new_selling_price = data.get('selling_price')

        if added_qty <= 0:
            return jsonify({'status': 'error', 'message': 'يجب إدخال كمية موجبة للتوريد'}), 400

        variant_id = data.get('variant_id')
        if variant_id is not None and (type(variant_id) is not int or variant_id <= 0):
            return failure('معرّف القياس غير صالح.', 400)
        variant = db.session.get(ProductVariant, variant_id) if variant_id is not None else None
        if variant_id is not None and (not variant or not product.has_variants or variant.product_id != product.id):
            return failure('القياس المحدد لا يتبع هذا المنتج.', 400)
        if product.has_variants and product.variants and not product.shared_stock and not variant:
            return failure('اختر القياس المراد توريده.', 400)
        if product.has_variants and product.variants and not product.shared_prices and not variant and (
            new_purchase_price is not None or new_selling_price is not None
        ):
            return failure('اختر القياس لتحديث أسعاره.', 400)

        if variant and not product.shared_stock:
            variant.stock_quantity += added_qty
            product.stock_quantity = sum(v.stock_quantity for v in product.variants)
        else:
            product.stock_quantity += added_qty

        price_item = variant if variant and not product.shared_prices else product
        if new_purchase_price is not None:
            price_item.purchase_price = float(new_purchase_price)
        if new_selling_price is not None:
            price_item.selling_price = float(new_selling_price)
        if product.has_variants and product.shared_prices:
            for item in product.variants:
                item.purchase_price = product.purchase_price
                item.selling_price = product.selling_price

        label = f'{product.name} - {variant.name}' if variant else product.name
        unit_cost = price_item.purchase_price

        restock_log = RestockHistory(
            product_id=product.id,
            quantity=added_qty,
            purchase_price=unit_cost,
            note=f'توريد القياس: {variant.name}' if variant else 'توريد شحنة إضافية',
        )
        db.session.add(restock_log)
        
        expense = Expense(
            title=f'توريد بضاعة: {label}',
            amount=round(added_qty / (product.weight_unit_grams if product.is_weight and product.weight_unit_grams > 0 else 1) * unit_cost, 2),
            source='inventory',
            category='مشتريات/بضاعة',
            notes=f'توريد عدد {added_qty}',
            created_by='النظام'
        )
        db.session.add(expense)

        db.session.commit()
        return jsonify({'status': 'success', 'message': f'تم توريد {added_qty} قطعة للمخزن بنجاح', 'product': product.to_dict()})

    @app.route('/api/products/<int:product_id>', methods=['DELETE'])
    def delete_product(product_id):
        product = Product.query.get(product_id)
        if not product:
            return jsonify({'status': 'error', 'message': 'المنتج غير موجود'}), 404

        if product_has_open_prep(product_id):
            return failure('أكمل أو ألغِ طلبات التحضير المفتوحة قبل حذف المنتج.', 409)
        KitchenProduct.query.filter_by(product_id=product_id).delete()
        RestockHistory.query.filter_by(product_id=product_id).delete()
        db.session.delete(product)
        db.session.commit()
        return jsonify({'status': 'success', 'message': 'تم حذف المنتج بنجاح'})

    @app.route('/api/products/<int:product_id>/restock-history', methods=['GET'])
    def get_restock_history(product_id):
        product = Product.query.get(product_id)
        if not product:
            return jsonify({'status': 'error', 'message': 'المنتج غير موجود'}), 404

        history = RestockHistory.query.filter_by(product_id=product_id).order_by(RestockHistory.id.desc()).all()
        if not history:
            initial_log = RestockHistory(
                product_id=product.id,
                quantity=product.stock_quantity,
                purchase_price=product.purchase_price,
                note='أول عملية شراء (إضافة المنتج)',
                created_at=product.created_at or datetime.utcnow()
            )
            db.session.add(initial_log)
            db.session.commit()
            history = [initial_log]

        return jsonify({'status': 'success', 'history': [h.to_dict() for h in history]})

    @app.route('/api/products/barcode/<path:barcode>', methods=['GET'])
    def get_product_by_barcode(barcode):
        variant = ProductVariant.query.filter_by(barcode=barcode).first()
        if variant and variant.product:
            data = product_payloads([variant.product])[0]
            selected = next(row for row in data['variants'] if row['id'] == variant.id)
            return jsonify({'status': 'success', 'product': data, 'variant': selected})
        product = Product.query.filter_by(barcode=barcode).first()
        if product:
            return jsonify({'status': 'success', 'product': product_payloads([product])[0]})
        return jsonify({'status': 'error', 'message': 'المنتج غير موجود'}), 404

    def _generate_product_barcode(category, *, variant=False, related=(), product_id=None):
        def in_use(code, *, family=False):
            for model in (Product, ProductVariant):
                expression = model.barcode.startswith(code) if family else model.barcode == code
                query = model.query.filter(expression)
                if not family and not variant and model is Product and product_id is not None:
                    query = query.filter(Product.id != product_id)
                if query.first():
                    return True
            return False

        return make_barcode(category, in_use, lambda family: in_use(family, family=True),
                            variant=variant, related=related)

    @app.post('/api/products/generate-barcode')
    def generate_product_barcode():
        data = request.get_json() or {}
        category = str(data.get('category') or 'عام')[:80]
        related = data.get('related') or []
        if not isinstance(related, list) or any(not isinstance(code, str) for code in related):
            return failure('قائمة الباركودات غير صالحة.', 400)
        product_id = data.get('product_id')
        if product_id is not None and (type(product_id) is not int or not has_permission('products.edit')):
            return failure('تعذر توليد باركود لهذا المنتج.', 403)
        try:
            return jsonify(status='success', barcode=_generate_product_barcode(
                category, variant=data.get('variant') is True, related=related, product_id=product_id,
            ))
        except ValueError as error:
            return failure(str(error), 400)

    def _sticker_details(product_id, variant_id):
        product = db.session.get(Product, product_id)
        if not product:
            return None, failure('المنتج غير موجود', 404)
        item = product
        if variant_id is not None:
            if type(variant_id) is not int or variant_id <= 0:
                return None, failure('معرّف القياس غير صالح.', 400)
            item = db.session.get(ProductVariant, variant_id)
            if not product.has_variants or not item or item.product_id != product.id:
                return None, failure('القياس غير موجود ضمن هذا المنتج.', 404)
        elif product.has_variants and product.variants:
            return None, failure('اختر القياس لطباعة باركوده.', 400)
        if not item.barcode:
            related = [code for code in (product.barcode, *(v.barcode for v in product.variants)) if code]
            try:
                item.barcode = _generate_product_barcode(
                    product.category or 'عام', variant=item is not product, related=related,
                )
            except ValueError as error:
                return None, failure(str(error), 400)
            db.session.commit()
        business_name = get_settings().get('business_name') or 'نظام الكاشير والمبيعات'
        name = product.name if item is product else f'{product.name} - {item.name}'
        price = product.selling_price if item is product or product.shared_prices else item.selling_price
        return (business_name, name, price, item.barcode), None

    @app.route('/api/label-printers', methods=['GET'])
    def label_printers():
        printers, default = available_printers()
        return jsonify({'status': 'success', 'printers': printers, 'default_printer': default})

    @app.route('/api/products/<int:product_id>/sticker-preview', methods=['GET'])
    def preview_product_sticker(product_id):
        variant_id = request.args.get('variant_id', type=int)
        if 'variant_id' in request.args and variant_id is None:
            return failure('معرّف القياس غير صالح.', 400)
        details, error = _sticker_details(product_id, variant_id)
        if error is not None:
            return error
        return jsonify({
            'status': 'success',
            'barcode': details[3],
            'label_name': details[1],
            'preview': preview_data_url(*details),
        })

    @app.route('/api/products/<int:product_id>/print-stickers', methods=['POST'])
    def print_product_stickers(product_id):
        data = request.get_json() or {}
        try:
            copies = int(data.get('copies', 1))
            if not 1 <= copies <= 1000:
                raise ValueError
        except (TypeError, ValueError):
            return failure('عدد الستيكرات يجب أن يكون من 1 إلى 1000.', 400)
        details, error = _sticker_details(product_id, data.get('variant_id'))
        if error is not None:
            return error
        ok, message = print_stickers(str(data.get('printer_name') or '').strip(), *details, copies)
        if not ok:
            return failure(message, 503)
        return jsonify({'status': 'success', 'message': message, 'barcode': details[3]})

    # ================= SALES & POS APIs =================
    @app.get('/api/sales/checkout-target')
    def checkout_target():
        return jsonify(target=get_checkout_target())

    @app.route('/api/sales', methods=['POST'])
    def create_sale():
        return create_sale_transaction()

    @app.get('/api/sales/receipt-printers')
    def receipt_printers():
        printers, default = available_printers()
        if E801M_RECEIPT_PRINTER in printers:
            default = E801M_RECEIPT_PRINTER
        return jsonify(printers=printers, default_printer=default)

    @app.post('/api/sales/<int:sale_id>/print-receipt')
    def print_sale_receipt(sale_id):
        sale = db.session.get(Sale, sale_id)
        if sale is None or (sale.cashier_id != g.current_user.id and not has_permission('sales.view_all')):
            return failure('وصل البيع غير موجود.', 404)
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            return failure('إعدادات الوصل غير صالحة.', 400)
        printer, paper, offset = data.get('printer_name'), data.get('paper_mm'), data.get('tz_offset', 0)
        if (not isinstance(printer, str) or paper not in (58, 80) or
                type(offset) is not int or not -720 <= offset <= 840):
            return failure('إعدادات الوصل غير صالحة.', 400)
        printers, _ = available_printers()
        if printer not in printers:
            return failure('طابعة الوصولات غير متاحة على الكاشير الرئيسي.', 503)
        try:
            print_receipt(printer, paper, receipt_rows(sale, get_settings(), offset), sale.id)
        except Exception:
            app.logger.exception('Receipt printing failed for sale %d', sale.id)
            return failure('تعذرت طباعة الوصل. تحقق من الطابعة وحاول مرة ثانية.', 503)
        return jsonify(status='success')

    def _filter_sales_and_expenses(args):
        try:
            period, display_start, display_end, utc_start, utc_end, tz_delta, resolved = report_window(args)
        except (ValueError, TypeError, KeyError) as error:
            raise BadRequest(str(error))

        # Filter Sales
        sales_q = Sale.query
        if utc_start and utc_end:
            sales_q = sales_q.filter(Sale.created_at >= utc_start, Sale.created_at < utc_end)

        payment_method = args.get('payment_method')
        if payment_method and payment_method != 'all':
            sales_q = sales_q.filter(Sale.payment_method == payment_method)

        cashier = args.get('cashier')
        if cashier and cashier != 'all':
            sales_q = sales_q.filter(Sale.cashier_name == cashier)

        search = (args.get('search') or '').strip()
        if search:
            sales_q = sales_q.filter(
                db.or_(
                    Sale.cashier_name.ilike(f'%{search}%'),
                    Sale.payment_method.ilike(f'%{search}%'),
                    db.cast(Sale.id, db.String).ilike(f'%{search}%')
                )
            )

        all_sales = sales_q.order_by(Sale.id.desc()).all()

        # Filter Expenses
        exp_q = Expense.query
        if utc_start and utc_end:
            exp_q = exp_q.filter(Expense.created_at >= utc_start, Expense.created_at < utc_end)
        all_expenses = exp_q.order_by(Expense.id.desc()).all()

        return period, display_start, display_end, all_sales, all_expenses, tz_delta, resolved

    @app.route('/api/sales', methods=['GET'])
    def get_sales():
        period, display_start, display_end, all_sales, all_expenses, tz_delta, resolved = _filter_sales_and_expenses(request.args)
        sales_dicts = []
        for s in all_sales:
            d = s.to_dict()
            if s.created_at:
                d['created_at'] = (s.created_at + tz_delta).strftime('%Y-%m-%d %H:%M:%S')
            sales_dicts.append(d)
        return jsonify({'status': 'success', 'sales': sales_dicts, 'count': len(sales_dicts)})


    # ================= TABLES & ACTIVE ORDERS APIs =================
    
    @app.route('/api/tables', methods=['GET'])
    def get_tables():
        # Using Core System
        return jsonify({'status': 'success', 'tables': core.execute('get_tables', {})})

    
    @app.route('/api/tables', methods=['POST'])
    def create_tables():
        data = request.get_json() or {}
        count = data.get('count', 1)
        
        try:
            count = int(count)
        except ValueError:
            return jsonify({'status': 'error', 'message': 'العدد غير صحيح'}), 400

        if count <= 0:
            return jsonify({'status': 'error', 'message': 'العدد يجب أن يكون أكبر من صفر'}), 400

        max_table = db.session.query(db.func.max(Table.table_number)).filter(Table.table_number > 0).scalar() or 0
        
        new_tables = []
        for i in range(1, count + 1):
            new_table = Table(table_number=max_table + i)
            db.session.add(new_table)
            new_tables.append(new_table)
            
        db.session.commit()
        
        return jsonify({'status': 'success', 'message': f'تمت إضافة {count} طاولة بنجاح', 'tables': [t.to_dict() for t in new_tables]}), 201

    @app.route('/api/tables/<int:table_id>', methods=['DELETE'])
    def delete_table(table_id):
        table = lock_game_table(table_id)
        if not table:
            return jsonify({'status': 'error', 'message': 'الطاولة غير موجودة'}), 404
        if GameTable.query.filter_by(table_id=table_id).first():
            return failure('حساب الجهاز مرتبط بمحطة اللعب.', 409)
            
        if table.is_active or active_table_games(table_id).with_for_update().first():
            return jsonify({'status': 'error', 'message': 'لا يمكن حذف طاولة مشغولة بطلبات حالياً'}), 400
            
        db.session.delete(table)
        db.session.commit()
        return jsonify({'status': 'success', 'message': 'تم حذف الطاولة بنجاح'})

    @app.route('/api/tables/<int:table_id>/order', methods=['GET'])
    def get_table_order(table_id):
        table = Table.query.get(table_id)
        if not table:
            return jsonify({'status': 'error', 'message': 'الطاولة غير موجودة'}), 404
            
        active_order = ActiveOrder.query.filter_by(table_id=table_id).first()
        return jsonify(status='success', has_order=active_order is not None,
                       order=active_order.to_dict() if active_order else None,
                       revision=table_order_revision(table, active_order),
                       game_sessions=[session.payload(int(time()))
                                      for session in active_table_games(table_id).order_by('id')])

    @app.route('/api/tables/<int:table_id>/order', methods=['POST'])
    def save_table_order(table_id):
        data = request.get_json() or {}
        if data.get('operation') == 'transfer':
            return transfer_account(data)
        return save_table_transaction(table_id)

    # ================= EXPENSES APIs =================
    @app.route('/api/expenses', methods=['GET'])
    def get_expenses():
        expenses = Expense.query.order_by(Expense.id.desc()).all()
        total_expense = sum(e.amount for e in expenses)
        return jsonify({'status': 'success', 'total_amount': round(total_expense, 2), 'expenses': [e.to_dict() for e in expenses]})

    @app.route('/api/expenses', methods=['POST'])
    def create_expense():
        data = request.get_json() or {}
        title = data.get('title', '').strip()
        try:
            amount = number(data.get('amount', 0))
        except ValueError as error:
            return failure(str(error), 400)

        if not title or amount <= 0:
            return jsonify({'status': 'error', 'message': 'العنوان والمبلغ الجاري مطلوبان'}), 400

        expense = Expense(
            title=title,
            amount=amount,
            category=data.get('category', 'عام'),
            notes=data.get('notes', ''),
            created_by=g.current_user.full_name
        )
        db.session.add(expense)
        db.session.commit()

        return jsonify({'status': 'success', 'message': 'تم تسجيل المصروف بنجاح', 'expense': expense.to_dict()}), 201

    @app.route('/api/expenses/<int:expense_id>', methods=['DELETE'])
    def delete_expense(expense_id):
        exp = Expense.query.get(expense_id)
        if not exp:
            return jsonify({'status': 'error', 'message': 'المصروف غير موجود'}), 404
        if exp.source in ['payroll', 'fixed', 'inventory'] or exp.category == 'مشتريات/بضاعة':
            return failure('مصروف مرتبط بسجل مالي؛ لا يمكن حذفه من المصاريف.', 409)
        db.session.delete(exp)
        db.session.commit()
        return jsonify({'status': 'success', 'message': 'تم حذف المصروف بنجاح'})

    @app.put('/api/expenses/<int:expense_id>')
    def update_expense(expense_id):
        expense = db.session.get(Expense, expense_id)
        if not expense: return failure('المصروف غير موجود.', 404)
        if expense.source in ['payroll', 'fixed', 'inventory'] or expense.category == 'مشتريات/بضاعة':
            return failure('السجل مرتبط بعملية مالية ولا يُعدل من هنا.', 409)
        d = request.get_json() or {}
        try:
            amount = number(d.get('amount', expense.amount))
            title = str(d.get('title', expense.title)).strip()
            category = str(d.get('category', expense.category)).strip()
            if amount <= 0 or not title or len(title) > 150 or len(category) > 80:
                raise ValueError('تحقق من العنوان والمبلغ والتصنيف.')
            if category == 'مشتريات/بضاعة': raise ValueError('سجّل توريد البضاعة من صفحة المنتجات.')
            expense.title, expense.amount, expense.category = title, round(amount, 2), category or 'عام'
            expense.notes = str(d.get('notes', expense.notes))[:255]
            db.session.commit()
            return jsonify(expense=expense.to_dict())
        except ValueError as error:
            return failure(str(error), 400)

    # ================= ANALYTICS APIs =================
    @app.route('/api/stats', methods=['GET'])
    def get_stats():
        period, display_start, display_end, all_sales, all_expenses, tz_delta, resolved = _filter_sales_and_expenses(request.args)

        total_sales_count = len(all_sales)
        gross_sales = sum(s.total_selling_amount for s in all_sales)
        total_discount = sum(s.total_discount for s in all_sales)
        total_revenue = sum(s.total_selling_amount - s.total_discount for s in all_sales)
        total_cost = sum(s.total_purchase_cost for s in all_sales)
        gross_profit = sum(s.net_profit for s in all_sales)
        inventory_expenses = [e for e in all_expenses if e.source == 'inventory' or e.category == 'مشتريات/بضاعة']
        operating_expenses = [e for e in all_expenses if e not in inventory_expenses]
        total_supply = sum(e.amount for e in inventory_expenses)
        total_expenses = sum(e.amount for e in operating_expenses)
        expense_categories = {}
        for e in operating_expenses:
            category = e.category or 'عام'
            expense_categories[category] = expense_categories.get(category, 0) + e.amount
        _, _, _, utc_start, utc_end, _, _ = report_window(request.args)
        wasted = KitchenLine.query.filter(KitchenLine.wasted_at.is_not(None))
        if utc_start and utc_end:
            wasted = wasted.filter(KitchenLine.wasted_at >= utc_start, KitchenLine.wasted_at < utc_end)
        waste_cost = wasted.with_entities(db.func.sum(KitchenLine.total_cost)).scalar() or 0
        final_net_profit = gross_profit - total_expenses - waste_cost
        avg_order_value = (total_revenue / total_sales_count) if total_sales_count > 0 else 0.0
        profit_margin = ((gross_profit / total_revenue) * 100) if total_revenue > 0 else 0.0

        # Payment methods breakdown
        pm_dict = {}
        for s in all_sales:
            pm = s.payment_method or 'نقداً'
            if pm not in pm_dict:
                pm_dict[pm] = {'amount': 0.0, 'count': 0}
            pm_dict[pm]['amount'] += (s.total_selling_amount - s.total_discount)
            pm_dict[pm]['count'] += 1

        # Products ranking & total items sold
        prod_map = {}
        total_items_sold = 0.0
        for s in all_sales:
            for item in s.items:
                pname = item.product_name
                qty = item.quantity or 0.0
                total_items_sold += qty
                if pname not in prod_map:
                    prod_map[pname] = {
                        'product_name': pname,
                        'quantity': 0.0,
                        'total_revenue': 0.0,
                        'total_profit': 0.0
                    }
                prod_map[pname]['quantity'] += qty
                prod_map[pname]['total_revenue'] += (item.total_price or 0.0)
                prod_map[pname]['total_profit'] += (item.profit or 0.0)

        top_products = sorted(prod_map.values(), key=lambda x: x['quantity'], reverse=True)[:10]
        for p in top_products:
            p['quantity'] = round(p['quantity'], 2)
            p['total_revenue'] = round(p['total_revenue'], 2)
            p['total_profit'] = round(p['total_profit'], 2)

        # Timeline grouping for chart
        timeline_buckets = {}
        if period in ['today', 'yesterday']:
            for h in range(24):
                lbl = f"{h:02d}:00"
                timeline_buckets[lbl] = {'label': lbl, 'revenue': 0.0, 'profit': 0.0, 'orders': 0}
            for s in all_sales:
                if s.created_at:
                    local_t = s.created_at + tz_delta
                    lbl = f"{local_t.hour:02d}:00"
                    if lbl in timeline_buckets:
                        timeline_buckets[lbl]['revenue'] += (s.total_selling_amount - s.total_discount)
                        timeline_buckets[lbl]['profit'] += s.net_profit
                        timeline_buckets[lbl]['orders'] += 1
        elif period in ['week', 'month', 'custom', 'hours', 'custom_time']:
            for s in all_sales:
                if s.created_at:
                    local_t = s.created_at + tz_delta
                    lbl = local_t.strftime('%Y-%m-%d %H:00' if period in ['hours', 'custom_time'] and (datetime.fromisoformat(resolved['end_at'].replace('Z', '+00:00')) - datetime.fromisoformat(resolved['start_at'].replace('Z', '+00:00'))).total_seconds() <= 172800 else '%Y-%m-%d')
                    if lbl not in timeline_buckets:
                        timeline_buckets[lbl] = {'label': lbl, 'revenue': 0.0, 'profit': 0.0, 'orders': 0}
                    timeline_buckets[lbl]['revenue'] += (s.total_selling_amount - s.total_discount)
                    timeline_buckets[lbl]['profit'] += s.net_profit
                    timeline_buckets[lbl]['orders'] += 1
        else: # year or all
            for s in all_sales:
                if s.created_at:
                    local_t = s.created_at + tz_delta
                    lbl = local_t.strftime('%Y-%m')
                    if lbl not in timeline_buckets:
                        timeline_buckets[lbl] = {'label': lbl, 'revenue': 0.0, 'profit': 0.0, 'orders': 0}
                    timeline_buckets[lbl]['revenue'] += (s.total_selling_amount - s.total_discount)
                    timeline_buckets[lbl]['profit'] += s.net_profit
                    timeline_buckets[lbl]['orders'] += 1

        timeline = list(timeline_buckets.values())
        if period not in ['today', 'yesterday']:
            timeline.sort(key=lambda x: x['label'])
        for pt in timeline:
            pt['revenue'] = round(pt['revenue'], 2)
            pt['profit'] = round(pt['profit'], 2)

        # Sales with local formatted date
        sales_dicts = []
        for s in all_sales:
            d = s.to_dict()
            if s.created_at:
                d['created_at'] = (s.created_at + tz_delta).strftime('%Y-%m-%d %H:%M:%S')
            d['items_count'] = len(s.items)
            sales_dicts.append(d)

        total_products_count = Product.query.count()

        return jsonify({
            'status': 'success',
            'period': period,
            'resolved_filter': resolved,
            'start_date': display_start,
            'end_date': display_end,
            'stats': {
                'total_sales_count': total_sales_count,
                'total_revenue': round(total_revenue, 2),
                'gross_sales': round(gross_sales, 2),
                'total_cost': round(total_cost, 2),
                'total_discount': round(total_discount, 2),
                'gross_profit': round(gross_profit, 2),
                'total_expenses': round(total_expenses, 2),
                'total_supply': round(total_supply, 2),
                'total_outflows': round(total_supply + total_expenses, 2),
                'sales_less_outflows': round(total_revenue - total_supply - total_expenses, 2),
                'profit': round(max(final_net_profit, 0), 2),
                'loss': round(max(-final_net_profit, 0), 2),
                'salary_expenses': round(expense_categories.get('رواتب', 0), 2),
                'rent_expenses': round(expense_categories.get('إيجار', 0) + expense_categories.get('إيجارات', 0), 2),
                'subscription_expenses': round(expense_categories.get('اشتراكات', 0), 2),
                'fixed_expenses': round(sum(e.amount for e in operating_expenses if e.source == 'fixed'), 2),
                'final_net_profit': round(final_net_profit, 2),
                'kitchen_waste_cost': round(waste_cost, 2),
                'average_order_value': round(avg_order_value, 2),
                'profit_margin_pct': round(profit_margin, 1),
                'total_items_sold': round(total_items_sold, 2),
                'total_products': total_products_count
            },
            'payment_methods': {k: {'amount': round(v['amount'], 2), 'count': v['count']} for k, v in pm_dict.items()},
            'expenses': [dict(e.to_dict(), created_at=(e.created_at + tz_delta).strftime('%Y-%m-%d %H:%M:%S')) for e in all_expenses],
            'expense_categories': {k: round(v, 2) for k, v in expense_categories.items()},
            'legacy_inventory_expenses': sum(1 for e in inventory_expenses if e.source != 'inventory'),
            'top_products': top_products,
            'timeline': timeline,
            'sales': sales_dicts
        })

    # ================= DB SWITCHER API =================
    @app.route('/api/switch-db', methods=['POST'])
    def switch_db():
        data = request.get_json() or {}
        new_type = data.get('db_type', '').lower()
        if new_type not in ['sqlite', 'mysql']:
            return jsonify({'status': 'error', 'message': 'Invalid db_type'}), 400

        env_file = os.path.join(os.path.dirname(__file__), '.env')
        lines = []
        if os.path.exists(env_file):
            with open(env_file, 'r', encoding='utf-8') as f:
                lines = f.readlines()

        new_lines = []
        found = False
        for line in lines:
            if line.startswith('DATABASE_TYPE='):
                new_lines.append(f'DATABASE_TYPE={new_type}\n')
                found = True
            else:
                new_lines.append(line)
        if not found:
            new_lines.append(f'DATABASE_TYPE={new_type}\n')

        with open(env_file, 'w', encoding='utf-8') as f:
            f.writelines(new_lines)

        return jsonify({'status': 'success', 'message': f'تم حفظ اختيار {new_type}. يلزم إعادة تشغيل السيرفر لتطبيقه؛ البيانات لا تُنقل تلقائياً', 'db_type': new_type})


    @app.route('/api/action/<action_name>', methods=['POST'])
    def api_core_action(action_name):
        try:
            data = request.json or {}
            result = core.execute(action_name, data)
            return jsonify({'status': 'success', 'data': result})
        except Exception as e:
            return jsonify({'status': 'error', 'message': str(e)}), 400

    install_exports(app, get_stats)
    return app

if __name__ == '__main__':
    app = create_app()
    app.run(host='0.0.0.0', port=5000, debug=True)
