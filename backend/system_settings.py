"""Shared, validated settings used by the POS and customer edition builder."""
import copy
import json
import base64
import io
import re
from PIL import Image
from flask import jsonify, request
from sqlalchemy.exc import IntegrityError
from models import db, ActiveOrder, ActiveOrderItem
from security import failure

DEFAULTS = {
    'business_name': 'نظام الكاشير والمبيعات', 'business_phone': '', 'business_address': '',
    'business_type': 'general',
    'tabs': {'sales': True, 'tables': True, 'expenses': True, 'analytics': True, 'employees': True, 'inventory': False, 'games': False},
    'kitchen_enabled': False,
    'session_hours': 12,
    'branding': {'primary': '#0EA5E9', 'secondary': '#176E65',
                 'accent': '#D6AB67', 'background': '#F1F5F9',
                 'primary_opacity': 14, 'secondary_opacity': 100,
                 'accent_opacity': 100, 'background_opacity': 100,
                 'logo': '', 'app_icon': ''},
}
TAB_LABELS = {'sales':'المبيعات', 'tables':'الطاولات', 'expenses':'المصاريف', 'analytics':'الإحصائيات', 'employees':'الموظفون', 'inventory':'المخزن والمطبخ', 'games':'الألعاب'}
PRESETS = {'general': 'نشاط عام', 'restaurant': 'مطعم أو مقهى', 'supermarket': 'سوبر ماركت', 'retail': 'متجر تجزئة'}


class SystemSettings(db.Model):
    __tablename__ = 'system_settings'
    id = db.Column(db.Integer, primary_key=True)
    value = db.Column(db.Text, nullable=False)
    revision = db.Column(db.Integer, nullable=False, default=1)


def preset(name):
    if name not in PRESETS:
        raise ValueError('نوع النشاط غير معروف.')
    value = copy.deepcopy(DEFAULTS)
    value['business_type'] = name
    value['tabs']['tables'] = name in {'general', 'restaurant'}
    value['tabs']['inventory'] = name == 'restaurant'
    value['kitchen_enabled'] = name == 'restaurant'
    return value


def validate_settings(value):
    if not isinstance(value, dict) or set(value) - set(DEFAULTS):
        raise ValueError('توجد إعدادات غير معروفة.')
    result = copy.deepcopy(DEFAULTS)
    result.update(value)
    result['branding'] = validate_branding(result['branding'])
    for key, limit in [('business_name', 120), ('business_phone', 40), ('business_address', 300)]:
        if not isinstance(result[key], str) or len(result[key].strip()) > limit:
            raise ValueError('بيانات النشاط أطول من الحد المسموح أو غير صالحة.')
        result[key] = result[key].strip()
    if not result['business_name'] or result['business_type'] not in PRESETS:
        raise ValueError('اسم النشاط ونوعه مطلوبان.')
    tabs = result['tabs']
    if not isinstance(tabs, dict) or set(tabs) - set(TAB_LABELS) or not (set(TAB_LABELS) - {'inventory', 'games'} <= set(tabs)) or any(type(v) is not bool for v in tabs.values()):
        raise ValueError('إعدادات التبويبات غير صالحة.')
    result['tabs'] = {'inventory': False, 'games': False, **tabs}
    if type(result['kitchen_enabled']) is not bool:
        raise ValueError('إعداد المطبخ غير صالح.')
    if tabs['tables'] and not tabs['sales']:
        raise ValueError('أظهر تبويب المبيعات لاستخدام الطاولات.')
    if type(result['session_hours']) is not int or not 1 <= result['session_hours'] <= 72:
        raise ValueError('مدة الجلسة يجب أن تكون من 1 إلى 72 ساعة.')
    return result


def validate_branding(value):
    defaults = DEFAULTS['branding']
    if not isinstance(value, dict) or set(value) - set(defaults):
        raise ValueError('الهوية البصرية غير صالحة.')
    result = {**defaults, **value}
    for key in ('primary', 'secondary', 'accent', 'background'):
        if not isinstance(result[key], str) or not re.fullmatch(r'#[0-9a-fA-F]{6}', result[key]):
            raise ValueError('أدخل لوناً بصيغة HEX.')
        result[key] = result[key].upper()
        opacity = result[key + '_opacity']
        if type(opacity) is not int or not 0 <= opacity <= 100:
            raise ValueError('شفافية اللون يجب أن تكون بين 0 و100.')
    for key in ('logo', 'app_icon'):
        encoded = result[key]
        if not isinstance(encoded, str) or len(encoded) > 2_000_000:
            raise ValueError('الصورة أكبر من الحجم المسموح.')
        if encoded:
            try:
                raw = base64.b64decode(encoded, validate=True)
                with Image.open(io.BytesIO(raw)) as image:
                    if image.format not in ('PNG', 'JPEG') or max(image.size) > 4096:
                        raise ValueError()
                    image.verify()
            except Exception as exc:
                raise ValueError('اختر صورة PNG أو JPG بأبعاد لا تتجاوز 4096.') from exc
    return result


def get_settings():
    row = db.session.get(SystemSettings, 1)
    return validate_settings(json.loads(row.value)) if row else copy.deepcopy(DEFAULTS)


def install_settings(app):
    @app.get('/branding')
    def public_branding():
        settings = get_settings()
        return jsonify(settings={'branding': settings['branding'],
                                 'business_name': settings['business_name']})

    @app.route('/api/settings', methods=['GET', 'PUT'])
    def system_settings():
        row = db.session.get(SystemSettings, 1)
        if request.method == 'GET':
            return jsonify(settings=get_settings(), revision=row.revision if row else 0, presets=PRESETS, tabs=TAB_LABELS)
        try:
            data = request.get_json() or {}
            value = validate_settings(data.get('settings'))
            # Compare-and-swap also protects simultaneous editors on different terminals.
            expected = data.get('revision')
            if type(expected) is not int or expected != (row.revision if row else 0):
                return failure('تغيرت الإعدادات بجهاز آخر. أعد تحميلها قبل الحفظ.', 409)
            if not value['tabs']['tables'] and ActiveOrder.query.join(ActiveOrderItem).filter(ActiveOrder.table_id.isnot(None)).first():
                return failure('أكمل طلبات الطاولات المفتوحة قبل إخفائها.', 409)
            from timed_games import GameSession
            if not value['tabs']['tables'] and GameSession.query.filter(
                    GameSession.active_station_id.is_not(None)).first():
                return failure('أكمل جلسات اللعب المفتوحة قبل إخفاء الطاولات.', 409)
            if row:
                changed = SystemSettings.query.filter_by(id=1, revision=expected).update(
                    {'value': json.dumps(value), 'revision': expected + 1})
                if changed != 1:
                    db.session.rollback()
                    return failure('تغيرت الإعدادات. أعد تحميلها.', 409)
            else:
                db.session.add(SystemSettings(id=1, value=json.dumps(value), revision=1))
            from kitchen import kitchen_enabled, open_kitchen_work
            if not kitchen_enabled(value) and open_kitchen_work():
                db.session.rollback()
                return failure('أكمل أو ألغِ طلبات المطبخ قبل إخفائه.', 409)
            db.session.commit()
            return jsonify(settings=value, revision=expected + 1)
        except (ValueError, TypeError) as error:
            db.session.rollback()
            return failure(str(error), 400)
        except IntegrityError:
            db.session.rollback()
            return failure('تغيرت الإعدادات. أعد تحميلها قبل الحفظ.', 409)
