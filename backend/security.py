"""Server-enforced sessions and role policy for the POS."""
import hashlib
import re
import secrets
from datetime import datetime, timedelta
from flask import request, jsonify, g, current_app
from werkzeug.security import check_password_hash, generate_password_hash
from models import db, User, AuthSession
from role_access import role_rank, permissions_for, has_permission, allowed_endpoint

RANK = {'cashier': 0, 'admin': 1, 'owner': 2, 'developer': 3}
MANAGERS = {'admin', 'owner', 'developer'}
POLICY = {
    'register': MANAGERS, 'get_users': MANAGERS,
    'update_user_role': MANAGERS, 'toggle_user_active': MANAGERS,
    'reset_employee_password': MANAGERS,
    'create_product': MANAGERS, 'update_product': MANAGERS,
    'restock_product': MANAGERS, 'delete_product': MANAGERS,
    'get_restock_history': MANAGERS, 'get_expenses': MANAGERS,
    'create_expense': MANAGERS, 'delete_expense': MANAGERS,
    'update_expense': MANAGERS,
    'get_stats': MANAGERS, 'get_sales': MANAGERS,
    'create_tables': MANAGERS, 'delete_table': MANAGERS,
    'switch_db': {'owner', 'developer'}, 'api_core_action': {'developer'},
    'get_products': set(RANK), 'get_product_by_barcode': set(RANK),
    'create_sale': set(RANK), 'get_tables': set(RANK),
    'get_table_order': set(RANK), 'save_table_order': set(RANK),
    'current_session': set(RANK), 'logout': set(RANK), 'change_password': set(RANK),
}


PHONE_DIGITS = str.maketrans('٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789')
PHONE_FORMATTING = re.compile(r'[\s().\-\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]')


def normalize_owner_phone(value):
    if not isinstance(value, str):
        return None
    phone = PHONE_FORMATTING.sub('', value.translate(PHONE_DIGITS))
    return phone if re.fullmatch(r'\+?[0-9]{7,20}', phone) else None

def failure(message, status=403):
    return jsonify(status='error', message=message), status

def issue_session(user):
    from system_settings import get_settings
    token = secrets.token_urlsafe(32)
    db.session.add(AuthSession(token_hash=hashlib.sha256(token.encode()).hexdigest(),
        user_id=user.id, expires_at=datetime.utcnow() + timedelta(hours=get_settings()['session_hours'])))
    db.session.commit()
    return token

def manageable(user, new_role=None):
    actor = g.current_user
    if actor.id == user.id:
        return False
    rank = role_rank(actor.role)
    return rank > role_rank(user.role) and permissions_for(user.role) <= permissions_for(actor.role) and (
        new_role is None or (rank > role_rank(new_role) and permissions_for(new_role) <= permissions_for(actor.role)))

def revoke(user_id):
    AuthSession.query.filter_by(user_id=user_id).delete()


def session_principal(header):
    token = header[7:] if header.startswith('Bearer ') else ''
    session = db.session.get(AuthSession, hashlib.sha256(token.encode()).hexdigest()) if token else None
    if not session or session.expires_at <= datetime.utcnow():
        return None, None
    user = db.session.get(User, session.user_id)
    return (session, user) if user and user.is_active else (session, None)


def install_security(app):
    @app.before_request
    def authenticate():
        if request.method == 'OPTIONS' or request.endpoint in {
                'health_check', 'login', 'license_status', 'activate_license', 'activate_license_online',
                'replication.get_snapshot', 'cashier_link_settings', 'cashier_link_recover',
                'cloud_pair_request', 'cloud_pair_status', 'cloud_cashier_path'}:
            return None
        if not request.path.startswith('/api/') or request.endpoint is None:
            return None
        header = request.headers.get('Authorization', '')
        session, user = session_principal(header)
        if not session:
            return failure('انتهت الجلسة أو لم تسجل الدخول. سجل الدخول مجدداً.', 401)
        if not user:
            return failure('الحساب معطل. راجع الإدارة.', 401)
        g.current_user = user
        g.auth_session = session
        if current_app.config.get('CLOUD_TENANT') and request.endpoint == 'switch_db':
            return failure('تبديل قاعدة البيانات يُدار من المنصة ولا يتاح داخل متجر سحابي.')
        if not allowed_endpoint(request.endpoint, request.method):
            return failure('ليس لديك صلاحية لتنفيذ هذا الإجراء.')
        return None

    @app.after_request
    def redact_costs(response):
        if getattr(g, 'current_user', None) and response.is_json:
            hidden = set()
            if not has_permission('financial.costs'):
                hidden.update({'purchase_price','unit_purchase_price','total_purchase_cost','total_cost','total_supply','total_outflows','sales_less_outflows','kitchen_waste_cost'})
            if not has_permission('financial.profit'):
                hidden.update({'unit_profit','profit','net_profit','gross_profit','final_net_profit','profit_margin_pct','loss'})
            def clean(value):
                if isinstance(value, dict):
                    return {k: clean(v) for k, v in value.items() if k not in hidden}
                if isinstance(value, list):
                    return [clean(v) for v in value]
                return value
            response.set_data(app.json.dumps(clean(response.get_json())))
        return response

    @app.get('/api/auth/me')
    def current_session():
        return jsonify(status='success', user=g.current_user.to_dict())

    @app.post('/api/auth/logout')
    def logout():
        db.session.delete(g.auth_session)
        db.session.commit()
        return jsonify(status='success')

    @app.post('/api/auth/password')
    def change_password():
        data = request.get_json() or {}
        user = g.current_user
        if not check_password_hash(user.password_hash, data.get('current_password', '')):
            return failure('كلمة المرور الحالية غير صحيحة.', 400)
        password = data.get('new_password', '')
        if len(password) < 8:
            return failure('كلمة المرور الجديدة يجب أن تكون 8 أحرف على الأقل.', 400)
        user.password_hash = generate_password_hash(password)
        revoke(user.id)
        db.session.commit()
        return jsonify(status='success', message='تم تغيير كلمة المرور. سجل الدخول مجدداً.')

    @app.put('/api/users/<int:user_id>/password')
    def reset_employee_password(user_id):
        user = db.session.get(User, user_id)
        if not user:
            return failure('الموظف غير موجود.', 404)
        if not manageable(user):
            return failure('يمكنك إدارة الموظفين ذوي الأدوار الأدنى فقط.')
        password = (request.get_json() or {}).get('new_password', '')
        if len(password) < 8:
            return failure('كلمة المرور يجب أن تكون 8 أحرف على الأقل.', 400)
        user.password_hash = generate_password_hash(password)
        revoke(user.id)
        db.session.commit()
        return jsonify(status='success')

