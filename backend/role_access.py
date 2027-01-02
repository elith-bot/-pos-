"""Explicit capabilities shared by API authorization and role editor."""
import json
from flask import g
from models import db, CustomRole

BUILTINS = {'cashier': 'كاشير', 'admin': 'مدير', 'owner': 'مالك', 'developer': 'مطور'}
RANKS = {'cashier': 0, 'admin': 1, 'owner': 2, 'developer': 3}
GROUPS = {
 'المنيو الإلكتروني': {'menu.manage':'إدارة ظهور المنيو وأصنافه وروابطه', 'menu.orders':'مراجعة طلبات المنيو وإضافتها للحساب'},
 'ربط الكاشيرات': {'network.host':'إظهار وإدارة خيار الكاشير الرئيسي', 'network.connect':'إظهار وإدارة خيار الاتصال بكاشير رئيسي'},
 'ألعاب بالساعة': {'games.view':'عرض قسم الألعاب', 'games.manage':'إضافة محطات اللعب وتعديلها وإلغاء جلساتها'},
 'المخزن والمطبخ': {'inventory.view':'عرض المخزن والمواد', 'inventory.manage':'إضافة مواد أولية', 'inventory.supply':'توريد المواد وعرض التوريد', 'inventory.recipes':'تعديل وصفات وإعدادات تحضير المنتجات', 'kitchen.view':'عرض طلبات المطبخ', 'kitchen.send':'إرسال الطلبات للمطبخ', 'kitchen.prepare':'بدء التحضير وتجهيز الطلبات', 'kitchen.cancel':'إلغاء صنف من طلب مطبخ'},
 'المنتجات والمخزون': {'products.view':'عرض المنتجات', 'products.create':'إضافة منتج', 'products.edit':'تعديل منتج', 'products.delete':'حذف منتج', 'products.restock':'توريد المخزون', 'stock.history':'عرض سجل التوريد', 'products.print_labels':'طباعة ستيكرات الباركود', 'catalog.manage':'إدارة الفئات وأنواع القياسات'},
 'المبيعات والطاولات': {'sales.create':'إكمال البيع', 'sales.discount':'تطبيق الخصومات وتعديل المجاميع', 'sales.price':'تغيير سعر البيع', 'sales.view_all':'عرض طلبات جميع الموظفين', 'tables.view':'عرض الطاولات', 'tables.edit':'حفظ وتعديل طلب الطاولة', 'tables.create':'إضافة طاولات', 'tables.delete':'حذف طاولة'},
 'التقارير والتصدير': {'reports.view':'عرض الإحصائيات', 'financial.costs':'عرض أسعار الشراء والتكاليف', 'financial.profit':'عرض الأرباح والخسائر', 'exports.reports':'تصدير الإحصائيات', 'exports.orders':'تصدير الطلبات', 'exports.cart':'تصدير السلة'},
 'المصاريف': {'expenses.view':'عرض المصاريف', 'expenses.create':'إضافة مصروف', 'expenses.edit':'تعديل مصروف', 'expenses.delete':'حذف مصروف', 'fixed.view':'عرض الالتزامات الثابتة', 'fixed.edit':'إضافة وتعديل الالتزامات', 'fixed.pay':'دفع الالتزامات الثابتة'},
 'الحسابات والموظفون': {'employees.view':'عرض حسابات الموظفين', 'employees.create':'إنشاء حساب موظف', 'employees.roles':'تغيير دور الموظف', 'employees.password':'إعادة تعيين كلمة المرور', 'employees.status':'تفعيل وتعطيل الحساب'},
 'الموارد البشرية': {'hr.view':'عرض ملفات الموظفين والعقود', 'hr.edit':'إضافة وتعديل ملفات الموظفين والعقود', 'attendance.view':'عرض الحضور والإجازات', 'attendance.edit':'تسجيل وتعديل الحضور والإجازات', 'payroll.view':'عرض الرواتب', 'payroll.prepare':'إعداد الرواتب والمكافآت والخصومات', 'payroll.pay':'صرف الرواتب'},
}
CAPABILITIES = {key: label for group in GROUPS.values() for key, label in group.items()}
BASE = {'products.view','sales.create','sales.discount','sales.price','tables.view','tables.edit','exports.orders','exports.cart','kitchen.send','games.view','menu.orders'}
OWNER_ONLY = {'network.host','network.connect','hr.view','hr.edit','attendance.view','attendance.edit','payroll.view','payroll.prepare','payroll.pay','fixed.view','fixed.edit','fixed.pay'}
DEFAULTS = {'cashier': BASE, 'admin': set(CAPABILITIES)-OWNER_ONLY,
            'owner': set(CAPABILITIES)|{'roles.manage','settings.manage'},
            'developer': set(CAPABILITIES)|{'roles.manage','settings.manage','system.core'}}
DEFAULT_PAGES = {'cashier': 'sales', 'admin': 'sales', 'owner': 'analytics', 'developer': 'analytics'}
PAGE_PERMISSIONS = {
    'sales': {'products.view'}, 'tables': {'tables.view'},
    'inventory': {'inventory.view', 'kitchen.view'},
    'expenses': {'expenses.view', 'fixed.view'}, 'analytics': {'reports.view'},
    'employees': {'employees.view', 'hr.view', 'roles.manage'},
    'menu': {'menu.manage', 'menu.orders'}, 'settings': {'settings.manage'},
}
DEPENDENCIES = {
 'menu.orders': {'tables.edit'}, 'menu.manage': {'products.view'},
 'inventory.view': {'products.view'}, 'inventory.manage': {'inventory.view'}, 'inventory.supply': {'inventory.view','financial.costs'}, 'inventory.recipes': {'inventory.view','products.view'},
 'kitchen.send': {'products.view'}, 'kitchen.prepare': {'kitchen.view'}, 'kitchen.cancel': {'kitchen.view'},
 'products.create': {'products.view'}, 'products.edit': {'products.view'}, 'products.delete': {'products.view'}, 'products.restock': {'products.view','stock.history','financial.costs'}, 'products.print_labels': {'products.view'}, 'catalog.manage': {'products.view'},
 'sales.create': {'products.view'}, 'sales.discount': {'products.view'}, 'sales.price': {'products.view'},
 'games.manage': {'sales.create'},
 'tables.edit': {'tables.view','products.view'}, 'tables.create': {'tables.view'}, 'tables.delete': {'tables.view'},
 'reports.view': {'sales.view_all'}, 'exports.reports': {'reports.view','sales.view_all'},
 'exports.cart': {'products.view'}, 'expenses.create': {'expenses.view'}, 'expenses.edit': {'expenses.view'}, 'expenses.delete': {'expenses.view'},
 'employees.create': {'employees.view'}, 'employees.roles': {'employees.view'}, 'employees.password': {'employees.view'}, 'employees.status': {'employees.view'},
 'hr.edit': {'hr.view'}, 'attendance.view': {'hr.view'}, 'attendance.edit': {'hr.view','attendance.view'},
 'payroll.view': {'hr.view'}, 'payroll.prepare': {'hr.view','payroll.view','attendance.view'}, 'payroll.pay': {'hr.view','payroll.view'},
 'fixed.edit': {'fixed.view'}, 'fixed.pay': {'fixed.view'},
 # Profit combined with revenue reveals cost; disclose that dependency explicitly.
 'financial.profit': {'financial.costs'},
}

def permissions_for(role):
    row = db.session.get(CustomRole, role)
    if row:
        return (set(json.loads(row.permissions_json)) & set(CAPABILITIES)) | (set(DEFAULTS.get(role, set())) - set(CAPABILITIES))
    return set(DEFAULTS.get(role, set()))

def role_rank(role):
    return RANKS[role] if role in RANKS else 1 if db.session.get(CustomRole, role) else 99

def role_label(role):
    row = db.session.get(CustomRole, role)
    return row.name if row else BUILTINS.get(role, 'دور غير موجود')

def default_page_for(role):
    row = db.session.get(CustomRole, role)
    if row and row.default_page:
        return row.default_page
    if role in DEFAULT_PAGES:
        candidate = DEFAULT_PAGES[role]
        if PAGE_PERMISSIONS[candidate] & permissions_for(role):
            return candidate
    permissions = permissions_for(role)
    for page in ('sales', 'tables', 'inventory', 'expenses', 'analytics', 'employees', 'menu', 'settings'):
        if PAGE_PERMISSIONS[page] & permissions:
            return page
    return 'none'

def role_exists(role):
    return isinstance(role, str) and (role in BUILTINS or db.session.get(CustomRole, role) is not None)

def has_permission(key, user=None):
    user = user or getattr(g, 'current_user', None)
    return bool(user and user.is_active and key in permissions_for(user.role))

def role_descriptors():
    return [dict(id=k, name=role_label(k), rank=RANKS[k], builtin=True, default_page=default_page_for(k)) for k in BUILTINS] + [
        dict(id=r.id, name=r.name, rank=1, builtin=False, default_page=default_page_for(r.id)) for r in CustomRole.query.order_by(CustomRole.name).all() if r.id not in BUILTINS]

def normalize_permissions(values):
    if not isinstance(values, list) or any(not isinstance(v,str) or v not in CAPABILITIES for v in values):
        raise ValueError('توجد صلاحية غير معروفة أو غير قابلة للتفويض.')
    selected = set(values)
    while True:
        expanded = selected | set().union(*(DEPENDENCIES.get(v,set()) for v in selected))
        if expanded == selected: return selected
        selected = expanded

ENDPOINTS = {
 'menu_management':'menu.manage', 'menu_staff_orders':'menu.orders',
 'menu_order_notifications':'menu.orders', 'read_menu_order_notification':'menu.orders',
 'inventory_materials':'inventory.view', 'inventory_add_material':'inventory.manage', 'inventory_supply':'inventory.supply', 'inventory_receipts':'inventory.supply', 'inventory_movements':'inventory.view', 'inventory_product':'inventory.recipes',
 'kitchen_send':'kitchen.send', 'kitchen_draft':'kitchen.send', 'kitchen_clear_draft':'kitchen.send', 'kitchen_orders':'kitchen.view',
 'kitchen_checkout_queue':'kitchen.send', 'kitchen_dismiss_cancelled':'kitchen.send',
 'register':'employees.create','get_users':'employees.view','update_user_role':'employees.roles','toggle_user_active':'employees.status','reset_employee_password':'employees.password',
 'get_products':'products.view','get_product_by_barcode':'products.view','create_product':'products.create','update_product':'products.edit','delete_product':'products.delete','restock_product':'products.restock','get_restock_history':'stock.history','label_printers':'products.print_labels','preview_product_sticker':'products.print_labels','print_product_stickers':'products.print_labels','catalog_categories':{'GET':'products.view','POST':'catalog.manage'},'catalog_category':{'PUT':'catalog.manage','DELETE':'catalog.manage'},'catalog_variant_types':{'GET':'products.view','POST':'catalog.manage'},'catalog_variant_type':{'PUT':'catalog.manage','DELETE':'catalog.manage'},
 'create_sale':'sales.create','checkout_target':'sales.create','get_sales':'sales.view_all','get_stats':'reports.view',
 'game_stations':'sales.create','start_game_session':'sales.create','change_game_session':'sales.create','assign_game_table':'sales.create',
 'game_notifications':'sales.create','read_game_notification':'sales.create',
 'save_game_station':'games.manage',
 'get_tables':'tables.view','get_table_order':'tables.view','save_table_order':'tables.edit','create_tables':'tables.create','delete_table':'tables.delete',
 'get_expenses':'expenses.view','create_expense':'expenses.create','update_expense':'expenses.edit','delete_expense':'expenses.delete',
 'hr_staff':{'GET':'hr.view','POST':'hr.edit'},'hr_update_staff':'hr.edit',
 'hr_attendance':{'GET':'attendance.view','POST':'attendance.edit'},'hr_payroll':{'GET':'payroll.view','POST':'payroll.prepare'},'hr_payroll_preview':'payroll.prepare','hr_payroll_pay':'payroll.pay',
 'fixed_expenses':{'GET':'fixed.view','POST':'fixed.edit'},'fixed_expense_update':'fixed.edit','fixed_expense_pay':'fixed.pay',
 'export_report':'exports.reports','export_sale':'exports.orders','export_cart':'exports.cart',
 'switch_db':'settings.manage','api_core_action':'system.core',
}

def allowed_endpoint(endpoint, method):
    if endpoint and endpoint.startswith('replication.'):
        return True
    if endpoint == 'system_settings': return method == 'GET' or has_permission('settings.manage')
    if endpoint == 'kitchen_line': return has_permission('kitchen.prepare') or has_permission('kitchen.cancel')
    if endpoint in {'receipt_printers', 'print_sale_receipt'}:
        return has_permission('sales.create') or has_permission('sales.view_all')
    if endpoint and endpoint.startswith('remote_support.'):
        return has_permission('settings.manage')
    if endpoint in {'current_session','logout','change_password','my_contract','roles_catalog'}: return True
    if endpoint == 'manage_roles': return has_permission('roles.manage')
    if endpoint == 'generate_product_barcode':
        return has_permission('products.create') or has_permission('products.edit')
    permission = ENDPOINTS.get(endpoint)
    if isinstance(permission,dict): permission = permission.get(method)
    return bool(permission and has_permission(permission))
