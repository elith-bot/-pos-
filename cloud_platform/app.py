"""واجهة الحسابات والمتاجر الأولية لمنصة Moon POS السحابية."""

import hmac
import base64
import io
import json
import os
import re
import secrets
from datetime import timedelta
from pathlib import Path

from flask import Flask, jsonify, redirect, render_template_string, request, send_from_directory, session, url_for
from sqlalchemy import text
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from PIL import Image
from werkzeug.security import check_password_hash, generate_password_hash

from cloud_platform.database import create_database_engine, initialize_local_schema


USERNAME_RE = re.compile(r"[a-z0-9](?:[a-z0-9_-]{1,78}[a-z0-9])?\Z")
STORE_SLUG_RE = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,78}[a-z0-9])?\Z")
EMAIL_RE = re.compile(r"[^\s@]+@[^\s@]+\.[^\s@]+\Z")
PHONE_RE = re.compile(r"\+?[0-9]{6,20}\Z")
RESERVED_USERNAMES = {"admin", "api", "dashboard", "downloads", "login", "logout", "menu", "signup"}


def queue_store_activation(connection, store_id, account_id, note=""):
    existing = connection.execute(text("""SELECT id FROM cloud_activation_requests
        WHERE store_id=:store_id AND status IN ('requested','under_review') ORDER BY id DESC LIMIT 1"""),
        {"store_id": store_id}).scalar_one_or_none()
    if existing is not None:
        connection.execute(text("UPDATE cloud_stores SET status='requested' WHERE id=:store_id"),
                           {"store_id": store_id})
        return existing
    plan = connection.execute(text("SELECT requested_plan FROM cloud_accounts WHERE id=:account_id"),
                              {"account_id": account_id}).scalar_one()
    result = connection.execute(text("""INSERT INTO cloud_activation_requests
        (store_id,status,requested_plan,note) VALUES (:store_id,'requested',:plan,:note)"""),
        {"store_id": store_id, "plan": plan, "note": note})
    connection.execute(text("UPDATE cloud_stores SET status='requested' WHERE id=:store_id"),
                       {"store_id": store_id})
    return result.lastrowid

STORE_BRANDING_FIELDS = """
<div class="field"><label>شعار النشاط</label><input type="file" accept="image/png,image/jpeg" data-brand-logo>
<input type="hidden" name="branding_logo" data-brand-logo-value></div>
<label class="small"><input class="brand-toggle" type="checkbox" name="branding_from_logo" data-brand-colors>
اعتماد ألوان الشعار كهوية بصرية</label>
<input type="hidden" name="branding_primary" data-brand-primary>
<input type="hidden" name="branding_secondary" data-brand-secondary>
<input type="hidden" name="branding_accent" data-brand-accent>
<input type="hidden" name="branding_background" data-brand-background>
<div data-brand-preview class="small muted"></div>
"""

STORE_BRANDING_SCRIPT = """<script>
document.querySelectorAll('form[data-store-branding]').forEach(form=>{
 const file=form.querySelector('[data-brand-logo]'), encoded=form.querySelector('[data-brand-logo-value]');
 const toggle=form.querySelector('[data-brand-colors]'), preview=form.querySelector('[data-brand-preview]');
 file.addEventListener('change',()=>{const chosen=file.files&&file.files[0];if(!chosen)return;
  const reader=new FileReader();reader.onload=()=>{const url=String(reader.result||'');encoded.value=url.split(',')[1]||'';
   preview.innerHTML='';const img=document.createElement('img');img.src=url;img.alt='معاينة الشعار';img.style='max-width:100px;max-height:72px;object-fit:contain';preview.append(img);
   if(toggle.checked)palette(img);};reader.readAsDataURL(chosen);});
 function palette(img){const canvas=document.createElement('canvas');canvas.width=48;canvas.height=48;
  const ctx=canvas.getContext('2d',{willReadFrequently:true});if(!ctx)return;
  try{ctx.clearRect(0,0,48,48);ctx.drawImage(img,0,0,48,48);const pixels=ctx.getImageData(0,0,48,48).data,counts=new Map();
   for(let i=0;i<pixels.length;i+=4){let [r,g,b,a]=pixels.slice(i,i+4);if(a<128||(r>235&&g>235&&b>235))continue;
    r&=224;g&=224;b&=224;const key=(r<<16)|(g<<8)|b;counts.set(key,(counts.get(key)||0)+1);}
   const colors=[...counts].sort((a,b)=>b[1]-a[1]).map(([n])=>'#'+n.toString(16).padStart(6,'0').toUpperCase());
   ['primary','secondary','accent'].forEach((key,i)=>{if(colors.length)form.querySelector('[data-brand-'+key+']').value=colors[i%colors.length];});
   form.querySelector('[data-brand-background]').value='#F1F5F9';
  }catch(_){preview.textContent='تعذر استخراج ألوان الشعار.';}}
 toggle.addEventListener('change',()=>{if(toggle.checked&&file.files&&file.files[0]){const img=preview.querySelector('img');if(img&&img.complete)palette(img);}});
});
</script>
"""


def store_branding_from_form(form):
    logo = form.get("branding_logo", "").strip()
    branding = {"primary": "#0EA5E9", "secondary": "#176E65", "accent": "#D6AB67",
                "background": "#F1F5F9", "logo": logo}
    if logo:
        try:
            raw = base64.b64decode(logo, validate=True)
            with Image.open(io.BytesIO(raw)) as image:
                if image.format not in {"PNG", "JPEG"}:
                    raise ValueError()
                image.verify()
        except Exception as error:
            raise ValueError("اختر شعاراً صالحاً بصيغة PNG أو JPG.") from error
    if form.get("branding_from_logo") == "on":
        for key in ("primary", "secondary", "accent", "background"):
            color = form.get(f"branding_{key}", "")
            if not re.fullmatch(r"#[0-9a-fA-F]{6}", color):
                raise ValueError("تعذر استخراج ألوان صالحة من الشعار.")
            branding[key] = color.upper()
    return {"branding": branding}

PAGE = """<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>{{ title }} | Moon POS</title>
<style>
:root{font-family:Tahoma,Arial,sans-serif;color:#132b2b;background:#f1f5f9}*{box-sizing:border-box}
body{margin:0}.brand-toggle{width:auto;padding:0}.top{background:linear-gradient(120deg,#a5e8ef,#dff4f3);padding:20px max(24px,calc((100vw - 1120px)/2));display:flex;align-items:center;justify-content:space-between;gap:20px;border-bottom:1px solid #93c8c8}
.brand{font-weight:800;font-size:23px;color:#176e65}.nav{display:flex;gap:12px;align-items:center;flex-wrap:wrap}a{color:#176e65;text-decoration:none;font-weight:700}.nav .auth-link{padding:10px 14px;border:1px solid #a7d1ce;border-radius:10px;background:#f7fcfc}.nav .auth-link.active{background:#176e65;color:#fff}.wrap{max-width:1120px;margin:38px auto;padding:0 20px}.card{background:white;border:1px solid #bdd7d7;border-radius:18px;padding:28px;box-shadow:0 12px 35px #1232;margin-bottom:20px}h1{margin:0 0 10px;font-size:30px}h2{font-size:21px}.muted{color:#526b6b;line-height:1.8}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(250px,1fr));gap:16px}.row{padding:14px 0;border-bottom:1px solid #dce8e8}.field{margin:14px 0}label{display:block;font-weight:700;margin-bottom:7px}input,textarea,select{font:inherit;width:100%;padding:12px 14px;border:1px solid #aac4c4;border-radius:10px;background:#fff}textarea{min-height:90px}button,.button{font:inherit;border:0;border-radius:10px;background:#176e65;color:#fff;padding:12px 18px;cursor:pointer;font-weight:700;display:inline-block}.secondary{background:#eaf5f4;color:#176e65;border:1px solid #a7d1ce}.alert{background:#fff4df;border:1px solid #e2c382;padding:13px 16px;border-radius:10px;margin:14px 0}.pill{display:inline-block;border-radius:999px;background:#eef5f5;padding:5px 12px;font-size:13px}.actions{display:flex;align-items:center;gap:10px;flex-wrap:wrap}.inline{display:inline}.inline button{padding:8px 12px}.small{font-size:13px}.foot{margin-top:28px;color:#688080;font-size:13px}
@media(max-width:650px){.top{align-items:flex-start;flex-direction:column}.wrap{margin-top:20px}.card{padding:20px}h1{font-size:25px}}
</style></head><body><header class="top"><a class="brand" href="/">◐ Moon POS</a><nav class="nav">
{% if user_id %}<a href="{{ url_for('dashboard') }}">حسابي ومتاجري</a>
<form method="post" action="{{ url_for('logout') }}" class="inline"><input type="hidden" name="csrf_token" value="{{ csrf }}"><button class="secondary">تسجيل الخروج</button></form>
{% else %}<a class="auth-link{% if request.path == '/signup' %} active{% endif %}" href="{{ url_for('signup') }}"{% if request.path == '/signup' %} aria-current="page"{% endif %}>إنشاء حساب</a>
<a class="auth-link{% if request.path == '/login' %} active{% endif %}" href="{{ url_for('login') }}"{% if request.path == '/login' %} aria-current="page"{% endif %}>تسجيل الدخول</a>
{% endif %}
{% if is_admin %}<a href="{{ url_for('admin_home') }}">إدارة المنصة</a>{% endif %}</nav></header>
<main class="wrap">{% if message %}<div class="alert" role="status">{{ message }}</div>{% endif %}{{ body|safe }}
<div class="foot">Moon POS — إدارة الحسابات والمتاجر السحابية</div></main>{{ store_branding_script|safe }}</body></html>"""


def create_app(test_config=None):
    app = Flask(__name__)
    app.config.update(test_config or {})

    session_secret = app.config.get("CLOUD_SESSION_SECRET") or os.environ.get("CLOUD_SESSION_SECRET")
    if not session_secret:
        if os.environ.get("RAILWAY_ENVIRONMENT_NAME"):
            raise RuntimeError("يلزم ضبط CLOUD_SESSION_SECRET في متغيرات Railway.")
        secret_path = Path(__file__).resolve().with_name("local-session.secret")
        try:
            session_secret = secret_path.read_text(encoding="utf-8").strip()
        except FileNotFoundError:
            generated_secret = secrets.token_urlsafe(48)
            try:
                with secret_path.open("x", encoding="utf-8") as secret_file:
                    secret_file.write(generated_secret)
                session_secret = generated_secret
            except FileExistsError:
                session_secret = secret_path.read_text(encoding="utf-8").strip()
            except OSError:
                app.logger.warning("Could not persist the local session key; sessions may reset after restart.")
                session_secret = generated_secret
    app.secret_key = session_secret
    app.config.update(
        SESSION_COOKIE_HTTPONLY=True,
        SESSION_COOKIE_SECURE=bool(os.environ.get("RAILWAY_ENVIRONMENT_NAME")),
        SESSION_COOKIE_SAMESITE="Lax",
        PERMANENT_SESSION_LIFETIME=timedelta(hours=12),
        # Store branding images are sent as base64 in JSON. Base64 adds roughly
        # one third to the original file size, so leave room for large logos.
        MAX_CONTENT_LENGTH=64 * 1024 * 1024,
    )

    engine = app.config.get("CLOUD_ENGINE")
    if engine is None:
        database_url = (app.config.get("CLOUD_DATABASE_URL")
                        or os.environ.get("CLOUD_DATABASE_URL")
                        or os.environ.get("MYSQL_URL"))
        if database_url:
            engine = create_database_engine(database_url)
        elif os.environ.get("RAILWAY_ENVIRONMENT_NAME"):
            engine = create_database_engine()
        else:
            local_database = Path(__file__).resolve().with_name("local-development.sqlite3")
            engine = create_database_engine(f"sqlite:///{local_database.as_posix()}")
    initialize_local_schema(engine)
    app.extensions["cloud_database_engine"] = engine

    @app.errorhandler(413)
    def request_too_large(_error):
        if request.path.startswith("/admin-api/"):
            return jsonify(message="حجم الطلب أكبر من الحد الذي يقبله الخادم. جرّب صورة أصغر."), 413
        return "حجم الطلب أكبر من الحد الذي يقبله الخادم.", 413

    def current_user():
        user_id = session.get("user_id")
        if not user_id:
            return None
        with engine.connect() as connection:
            row = connection.execute(text(
                "SELECT id, email, display_name FROM cloud_users WHERE id = :id AND status = 'active'"
            ), {"id": user_id}).mappings().first()
        return dict(row) if row else None

    def is_platform_admin(user_id=None):
        user_id = user_id or session.get("user_id")
        if not user_id:
            return False
        with engine.connect() as connection:
            return connection.execute(text(
                "SELECT 1 FROM cloud_platform_admins WHERE user_id = :id"
            ), {"id": user_id}).first() is not None

    def csrf_value():
        token = session.get("_csrf")
        if not token:
            token = secrets.token_urlsafe(32)
            session["_csrf"] = token
        return token

    @app.before_request
    def protect_forms():
        if request.method != "POST":
            return None
        expected = session.get("_csrf", "")
        supplied = (request.get_json(silent=True) or {}).get("csrf_token", "") if request.is_json else request.form.get("csrf_token", "")
        if not expected or not hmac.compare_digest(expected, supplied):
            return "انتهت صلاحية النموذج. حدّث الصفحة وحاول مرة ثانية.", 400
        return None

    def page(title, template, message="", **values):
        user = current_user()
        body = render_template_string(template, csrf=csrf_value(), **values)
        return render_template_string(PAGE, title=title, body=body, message=message,
                                      user_id=user["id"] if user else None,
                                      is_admin=is_platform_admin(user["id"]) if user else False,
                                      csrf=csrf_value(), store_branding_script=STORE_BRANDING_SCRIPT)

    def require_platform_admin():
        user = current_user()
        if not user:
            return None, (jsonify(message="سجّل الدخول أولاً."), 401)
        if not is_platform_admin(user["id"]):
            return None, (jsonify(message="هذه العملية لأدمن المنصة فقط."), 403)
        return user, None

    @app.get("/admin-api/platform")
    def platform_admin_data():
        _, error = require_platform_admin()
        if error:
            return error
        with engine.connect() as connection:
            accounts = [dict(row) for row in connection.execute(text("""SELECT id,username,display_name,
                contact_name,email,phone,address,notes,requested_plan FROM cloud_accounts ORDER BY id DESC""")).mappings()]
            stores = [dict(row) for row in connection.execute(text("""SELECT id,account_id,slug,display_name,
                status,settings_json FROM cloud_stores ORDER BY account_id,id DESC""")).mappings()]
            requests_rows = [dict(row) for row in connection.execute(text("""SELECT r.id,r.store_id,r.status,r.requested_plan,
                s.display_name AS store_name,s.slug,a.username FROM cloud_activation_requests r
                JOIN cloud_stores s ON s.id=r.store_id JOIN cloud_accounts a ON a.id=s.account_id
                WHERE r.status IN ('requested','under_review') ORDER BY r.id""")).mappings()]
        for store in stores:
            raw = store.pop("settings_json", None)
            try:
                store["settings"] = json.loads(raw) if raw else {}
            except (TypeError, ValueError):
                store["settings"] = {}
        return jsonify(csrf_token=csrf_value(), accounts=accounts, stores=stores, requests=requests_rows,
            activity={
                "presets": [
                    {"id":"general","label":"نشاط عام","tabs":{"sales":True,"tables":True,"expenses":True,"analytics":True,"employees":True,"inventory":False,"games":False}},
                    {"id":"restaurant","label":"مطعم أو مقهى","tabs":{"sales":True,"tables":True,"expenses":True,"analytics":True,"employees":True,"inventory":True,"games":False}},
                    {"id":"supermarket","label":"سوبر ماركت","tabs":{"sales":True,"tables":False,"expenses":True,"analytics":True,"employees":True,"inventory":False,"games":False}},
                    {"id":"retail","label":"متجر تجزئة","tabs":{"sales":True,"tables":False,"expenses":True,"analytics":True,"employees":True,"inventory":False,"games":False}},
                ],
                "tabs":[{"id":"sales","label":"المبيعات"},{"id":"tables","label":"الطاولات"},
                        {"id":"expenses","label":"المصاريف"},{"id":"analytics","label":"الإحصائيات"},
                        {"id":"employees","label":"الموظفون"},{"id":"inventory","label":"المخزن والمطبخ"},
                        {"id":"games","label":"الألعاب"}],
                "role_groups":[
                    {"label":"المنيو الإلكتروني","permissions":{"menu.manage":"إدارة ظهور المنيو وأصنافه وروابطه","menu.orders":"مراجعة طلبات المنيو وإضافتها للحساب"}},
                    {"label":"ربط الكاشيرات","permissions":{"network.host":"إظهار وإدارة خيار الكاشير الرئيسي","network.connect":"إظهار وإدارة خيار الاتصال بكاشير رئيسي"}},
                    {"label":"ألعاب بالساعة","permissions":{"games.view":"عرض قسم الألعاب","games.manage":"إضافة محطات اللعب وتعديلها وإلغاء جلساتها"}},
                    {"label":"المخزن والمطبخ","permissions":{"inventory.view":"عرض المخزن والمواد","inventory.manage":"إضافة مواد أولية","inventory.supply":"توريد المواد وعرض التوريد","inventory.recipes":"تعديل وصفات وإعدادات تحضير المنتجات","kitchen.view":"عرض طلبات المطبخ","kitchen.send":"إرسال الطلبات للمطبخ","kitchen.prepare":"بدء التحضير وتجهيز الطلبات","kitchen.cancel":"إلغاء صنف من طلب مطبخ"}},
                    {"label":"المنتجات والمخزون","permissions":{"products.view":"عرض المنتجات","products.create":"إضافة منتج","products.edit":"تعديل منتج","products.delete":"حذف منتج","products.restock":"توريد المخزون","stock.history":"عرض سجل التوريد","products.print_labels":"طباعة ستيكرات الباركود","catalog.manage":"إدارة الفئات وأنواع القياسات"}},
                    {"label":"المبيعات والطاولات","permissions":{"sales.create":"إكمال البيع","sales.discount":"تطبيق الخصومات وتعديل المجاميع","sales.price":"تغيير سعر البيع","sales.view_all":"عرض طلبات جميع الموظفين","tables.view":"عرض الطاولات","tables.edit":"حفظ وتعديل طلب الطاولة","tables.create":"إضافة طاولات","tables.delete":"حذف طاولة"}},
                    {"label":"التقارير والتصدير","permissions":{"reports.view":"عرض الإحصائيات","financial.costs":"عرض أسعار الشراء والتكاليف","financial.profit":"عرض الأرباح والخسائر","exports.reports":"تصدير الإحصائيات","exports.orders":"تصدير الطلبات","exports.cart":"تصدير السلة"}},
                    {"label":"المصاريف","permissions":{"expenses.view":"عرض المصاريف","expenses.create":"إضافة مصروف","expenses.edit":"تعديل مصروف","expenses.delete":"حذف مصروف","fixed.view":"عرض الالتزامات الثابتة","fixed.edit":"إضافة وتعديل الالتزامات","fixed.pay":"دفع الالتزامات الثابتة"}},
                    {"label":"الحسابات والموظفون","permissions":{"employees.view":"عرض حسابات الموظفين","employees.create":"إنشاء حساب موظف","employees.roles":"تغيير دور الموظف","employees.password":"إعادة تعيين كلمة المرور","employees.status":"تفعيل وتعطيل الحساب"}},
                    {"label":"الموارد البشرية","permissions":{"hr.view":"عرض ملفات الموظفين والعقود","hr.edit":"إضافة وتعديل ملفات الموظفين والعقود","attendance.view":"عرض الحضور والإجازات","attendance.edit":"تسجيل وتعديل الحضور والإجازات","payroll.view":"عرض الرواتب","payroll.prepare":"إعداد الرواتب والمكافآت والخصومات","payroll.pay":"صرف الرواتب"}},
                ],
                "roles":[{"id":"cashier","name":"كاشير","permissions":["products.view","sales.create","sales.discount","sales.price","tables.view","tables.edit","exports.orders","exports.cart","kitchen.send","games.view","menu.orders"]},
                         {"id":"admin","name":"مدير","permissions":["products.view","products.create","products.edit","products.delete","products.restock","stock.history","products.print_labels","catalog.manage","sales.create","sales.discount","sales.price","sales.view_all","tables.view","tables.edit","tables.create","tables.delete","reports.view","financial.costs","financial.profit","exports.reports","exports.orders","exports.cart","expenses.view","expenses.create","expenses.edit","expenses.delete","employees.view","employees.create","employees.roles","employees.password","employees.status","inventory.view","inventory.manage","inventory.supply","inventory.recipes","kitchen.view","kitchen.send","kitchen.prepare","kitchen.cancel","games.view","games.manage","menu.manage","menu.orders"]},
                         {"id":"owner","name":"مالك","permissions":["products.view","products.create","products.edit","products.delete","products.restock","stock.history","products.print_labels","catalog.manage","sales.create","sales.discount","sales.price","sales.view_all","tables.view","tables.edit","tables.create","tables.delete","reports.view","financial.costs","financial.profit","exports.reports","exports.orders","exports.cart","expenses.view","expenses.create","expenses.edit","expenses.delete","fixed.view","fixed.edit","fixed.pay","employees.view","employees.create","employees.roles","employees.password","employees.status","hr.view","hr.edit","attendance.view","attendance.edit","payroll.view","payroll.prepare","payroll.pay","inventory.view","inventory.manage","inventory.supply","inventory.recipes","kitchen.view","kitchen.send","kitchen.prepare","kitchen.cancel","games.view","games.manage","menu.manage","menu.orders","network.host","network.connect","roles.manage","settings.manage"]}],
            })

    @app.post("/admin-api/platform/accounts")
    def platform_create_account():
        _, error = require_platform_admin()
        if error:
            return error
        info = request.get_json(silent=True) or {}
        try:
            with engine.begin() as connection:
                create_account(connection, info.get("username", ""), info.get("display_name", ""),
                    info.get("contact_name", ""), info.get("email", ""), info.get("phone", ""),
                    info.get("address", ""), info.get("notes", ""),
                    requested_plan(info.get("requested_plan", "unassigned")), info.get("password", ""))
        except (IntegrityError, ValueError) as exception:
            return jsonify(message=str(exception)), 400
        return jsonify(ok=True), 201

    @app.post("/admin-api/platform/accounts/<int:account_id>/stores")
    def platform_create_store(account_id):
        _, error = require_platform_admin()
        if error:
            return error
        info = request.get_json(silent=True) or {}
        slug = str(info.get("store_slug", "")).strip().lower()
        display_name = str(info.get("name", info.get("customer_name", ""))).strip()
        settings = {key: info.get(key) for key in ("customer_name", "email", "phone", "address", "notes", "subscription",
            "vendor_name", "preset", "session_hours", "tabs", "kitchen_enabled", "branding", "roles")}
        if not STORE_SLUG_RE.fullmatch(slug) or not display_name or len(display_name) > 160:
            return jsonify(message="أدخل اسم المتجر ومعرّف رابط إنجليزياً صالحاً."), 400
        try:
            with engine.begin() as connection:
                if not connection.execute(text("SELECT 1 FROM cloud_accounts WHERE id=:id"), {"id": account_id}).first():
                    return jsonify(message="الحساب غير موجود."), 404
                connection.execute(text("""INSERT INTO cloud_stores
                    (account_id,slug,slug_key,display_name,settings_json,status)
                    VALUES (:account_id,:slug,:slug_key,:display_name,:settings_json,'pending')"""),
                    {"account_id":account_id,"slug":slug,"slug_key":slug,"display_name":display_name,
                     "settings_json":json.dumps(settings,ensure_ascii=False,separators=(",",":"))})
                store_id = connection.execute(text("SELECT id FROM cloud_stores WHERE account_id=:account_id AND slug_key=:slug"),
                    {"account_id": account_id, "slug": slug}).scalar_one()
                queue_store_activation(connection, store_id, account_id)
        except IntegrityError:
            return jsonify(message="معرّف المتجر مستخدم لهذا الحساب. اختر معرّفاً آخر."), 409
        return jsonify(ok=True), 201

    @app.post("/admin-api/platform/activation/<int:request_id>/<decision>")
    def platform_review_activation(request_id, decision):
        user, error = require_platform_admin()
        if error:
            return error
        if decision not in {"approve", "reject"}:
            return jsonify(message="قرار غير صالح."), 400
        next_status = "approved" if decision == "approve" else "rejected"
        store_status = "active" if decision == "approve" else "rejected"
        with engine.begin() as connection:
            row = connection.execute(text("""SELECT store_id FROM cloud_activation_requests
                WHERE id=:id AND status IN ('requested','under_review')"""), {"id": request_id}).first()
            if not row:
                return jsonify(message="طلب التفعيل غير موجود أو تمت مراجعته."), 404
            connection.execute(text("""UPDATE cloud_activation_requests SET status=:status,
                reviewed_by=:reviewed_by, reviewed_at=CURRENT_TIMESTAMP WHERE id=:id"""),
                {"status": next_status, "reviewed_by": user["id"], "id": request_id})
            connection.execute(text("UPDATE cloud_stores SET status=:status WHERE id=:store_id"),
                               {"status": store_status, "store_id": row.store_id})
        return jsonify(ok=True)

    @app.post("/admin-api/platform/stores/<int:store_id>/activation-request")
    def platform_request_activation(store_id):
        _, error = require_platform_admin()
        if error:
            return error
        with engine.begin() as connection:
            store = connection.execute(text("SELECT account_id,status FROM cloud_stores WHERE id=:id"),
                                       {"id": store_id}).mappings().first()
            if not store:
                return jsonify(message="المتجر غير موجود."), 404
            if store["status"] == "active":
                return jsonify(message="المتجر مفعّل مسبقاً."), 409
            request_id = queue_store_activation(connection, store_id, store["account_id"])
        return jsonify(ok=True, request_id=request_id), 201

    @app.post("/admin-api/platform/logout")
    def platform_admin_logout():
        _, error = require_platform_admin()
        if error:
            return error
        session.clear()
        return jsonify(ok=True)

    def account_for(user_id):
        with engine.connect() as connection:
            row = connection.execute(text("""SELECT a.id, a.username, a.display_name, m.role
                FROM cloud_accounts a JOIN cloud_account_memberships m ON m.account_id = a.id
                WHERE m.user_id = :user_id ORDER BY a.id LIMIT 1"""), {"user_id": user_id}).mappings().first()
        return dict(row) if row else None

    def valid_account_fields(username, display_name, contact_name, email, phone, password):
        username = username.strip().lower()
        display_name = display_name.strip()
        contact_name = contact_name.strip()
        email = (email or "").strip().lower()
        phone = re.sub(r"[\s()-]", "", (phone or "").strip())
        if len(username) < 3 or not USERNAME_RE.fullmatch(username) or username in RESERVED_USERNAMES:
            raise ValueError("اسم المستخدم يجب أن يكون إنجليزياً من 3 إلى 80 حرفاً، وغير محجوز.")
        if not display_name or len(display_name) > 160:
            raise ValueError("أدخل اسم الحساب بطول لا يتجاوز 160 حرفاً.")
        if not contact_name or len(contact_name) > 160:
            raise ValueError("أدخل اسم الزبون بطول لا يتجاوز 160 حرفاً.")
        if email and (not EMAIL_RE.fullmatch(email) or len(email) > 254):
            raise ValueError("البريد الإلكتروني غير صالح.")
        if phone and not PHONE_RE.fullmatch(phone):
            raise ValueError("رقم الهاتف غير صالح. استخدم أرقاماً مع رمز الدولة اختيارياً.")
        if not email and not phone:
            raise ValueError("أدخل البريد الإلكتروني أو رقم الهاتف على الأقل.")
        if not isinstance(password, str) or len(password) < 12 or len(password) > 256:
            raise ValueError("كلمة المرور يجب أن تكون بين 12 و256 حرفاً.")
        return username, display_name, contact_name, email or None, phone or None, password

    def create_account(connection, username, display_name, contact_name, email, phone,
                       address, notes, requested_plan, password):
        username, display_name, contact_name, email, phone, password = valid_account_fields(
            username, display_name, contact_name, email, phone, password)
        existing_user = connection.execute(text("""SELECT id FROM cloud_users
            WHERE username_key=:username OR (:email IS NOT NULL AND email_key=:email)
            OR (:phone IS NOT NULL AND phone_key=:phone)"""),
            {"username": username, "email": email, "phone": phone}).first()
        if existing_user:
            raise ValueError("اسم المستخدم أو البريد أو الهاتف مسجل مسبقاً.")
        result = connection.execute(text("""INSERT INTO cloud_accounts
            (username, username_key, display_name, contact_name, email, phone, address, notes, requested_plan, status)
            VALUES (:username, :username_key, :display_name, :contact_name, :email, :phone,
                    :address, :notes, :requested_plan, 'active')"""),
            {"username": username, "username_key": username, "display_name": display_name,
             "contact_name": contact_name, "email": email, "phone": phone,
             "address": address.strip()[:500], "notes": notes.strip()[:1000],
             "requested_plan": requested_plan})
        account_id = result.lastrowid
        user_result = connection.execute(text("""INSERT INTO cloud_users
            (username, username_key, email, email_key, phone, phone_key, display_name, password_hash, status)
            VALUES (:username, :username_key, :email, :email, :phone, :phone, :display_name, :password_hash, 'active')"""),
            {"username": username, "username_key": username, "email": email, "phone": phone,
             "display_name": contact_name,
             "password_hash": generate_password_hash(password)})
        user_id = user_result.lastrowid
        connection.execute(text("""INSERT INTO cloud_account_memberships
            (account_id, user_id, role) VALUES (:account_id, :user_id, 'owner')"""),
            {"account_id": account_id, "user_id": user_id})
        return account_id, user_id

    def requested_plan(value):
        value = value.strip().lower()
        if value not in {"unassigned", "trial", "basic", "pro"}:
            raise ValueError("اختيار الباقة غير صالح.")
        return value

    @app.get("/health/live")
    def live():
        return jsonify(status="alive", service="moon-pos-cloud")

    @app.get("/health/ready")
    def ready():
        try:
            with engine.connect() as connection:
                connection.execute(text("SELECT 1"))
        except SQLAlchemyError:
            app.logger.exception("Cloud database readiness check failed")
            return jsonify(status="not_ready", service="moon-pos-cloud"), 503
        return jsonify(status="ready", service="moon-pos-cloud")

    @app.get("/")
    def home():
        return page("المنصة", """<section class="card"><h1>منصة Moon POS</h1>
        <p class="muted">حساب واحد لإدارة متاجرك. كل متجر له رابط كاشير ومنيو مستقل.</p>
        <div class="actions"><a class="button" href="{{ url_for('signup') }}">إنشاء حساب</a>
        <a class="button secondary" href="{{ url_for('login') }}">تسجيل الدخول</a></div>
        {% if user_id %}<p class="alert">يوجد حساب مسجّل في هذا المتصفح حالياً. افتح وجهته أو سجّل الخروج أولاً لتبديل الحساب.</p>
        <div class="actions"><a class="button secondary" href="{{ url_for('dashboard') if not is_admin else url_for('admin_home') }}">فتح {{ 'إدارة المنصة' if is_admin else 'حسابي ومتاجري' }}</a>
        <form method="post" action="{{ url_for('logout') }}"><input type="hidden" name="csrf_token" value="{{ csrf }}"><button class="secondary">تسجيل الخروج</button></form></div>{% endif %}</section>""")

    @app.route("/signup", methods=["GET", "POST"])
    def signup():
        signed_in_user = current_user()
        if signed_in_user:
            destination = "admin_home" if is_platform_admin(signed_in_user["id"]) else "dashboard"
            return page("الحساب مسجّل", """<section class="card"><h1>يوجد حساب مسجّل بهذا المتصفح</h1>
            <p class="muted">لم يبدأ إنشاء حساب جديد لأن الجلسة الحالية ما زالت فعّالة.</p><div class="actions">
            <a class="button" href="{{ destination }}">فتح الحساب الحالي</a>
            <form method="post" action="{{ url_for('logout') }}"><input type="hidden" name="csrf_token" value="{{ csrf }}"><button class="secondary">تسجيل الخروج والتبديل</button></form></div></section>""",
                        destination=url_for(destination))
        if request.method == "GET":
            return page("إنشاء حساب", """<section class="card"><h1>إنشاء حساب زبون</h1>
            <p class="muted">بعد إنشاء الحساب، أضف متاجرك واطلب تفعيل كل متجر.</p>
            <form method="post"><input type="hidden" name="csrf_token" value="{{ csrf }}">
            <div class="field"><label>اسم المستخدم</label><input name="username" required minlength="3" maxlength="80" placeholder="مثال: lithjasim"></div>
            <div class="field"><label>اسم الحساب أو النشاط</label><input name="display_name" required maxlength="160"></div>
            <div class="field"><label>اسم الزبون الكامل</label><input name="contact_name" required maxlength="160"></div>
            <div class="field"><label>البريد الإلكتروني (اختياري إذا أُدخل الهاتف)</label><input type="email" name="email" maxlength="254" autocomplete="email"></div>
            <div class="field"><label>رقم الهاتف (اختياري إذا أُدخل البريد)</label><input type="tel" name="phone" maxlength="32" autocomplete="tel"></div>
            <div class="field"><label>العنوان</label><input name="address" maxlength="500"></div>
            <div class="field"><label>ملاحظات</label><textarea name="notes" maxlength="1000"></textarea></div>
            <div class="field"><label>الباقة المطلوبة</label><select name="requested_plan"><option value="unassigned">غير محددة</option><option value="trial">تجريبية</option><option value="basic">أساسية</option><option value="pro">احترافية</option></select></div>
            <div class="field"><label>كلمة المرور (12 حرفاً على الأقل)</label><input type="password" name="password" required minlength="12" autocomplete="new-password"></div>
            <button>إنشاء الحساب</button></form></section>""")
        try:
            username, display_name, contact_name, email, phone, password = valid_account_fields(
                request.form.get("username", ""), request.form.get("display_name", ""),
                request.form.get("contact_name", ""), request.form.get("email", ""),
                request.form.get("phone", ""), request.form.get("password", ""))
            with engine.begin() as connection:
                account_id, user_id = create_account(connection, username, display_name, contact_name,
                    email, phone, request.form.get("address", ""), request.form.get("notes", ""),
                    requested_plan(request.form.get("requested_plan", "unassigned")), password)
        except ValueError as error:
            return page("إنشاء حساب", """<section class="card"><h1>تعذر إنشاء الحساب</h1><p>{{ error }}</p><a href="{{ url_for('signup') }}">رجوع</a></section>""", error=str(error)), 400
        except IntegrityError:
            return page("إنشاء حساب", """<section class="card"><h1>الاسم مستخدم</h1><p>اسم الحساب أو البريد الإلكتروني مسجل مسبقاً. جرّب قيمة ثانية أو سجّل الدخول.</p><a class="button" href="{{ url_for('login') }}">تسجيل الدخول</a></section>""", "تعذر إكمال التسجيل."), 409
        session.clear()
        session["user_id"] = user_id
        session["account_id"] = account_id
        session.permanent = True
        return redirect(url_for("dashboard"))

    @app.route("/login", methods=["GET", "POST"])
    def login():
        signed_in_user = current_user()
        if signed_in_user:
            destination = "admin_home" if is_platform_admin(signed_in_user["id"]) else "dashboard"
            return page("الحساب مسجّل", """<section class="card"><h1>أنت مسجّل الدخول بالفعل</h1>
            <p class="muted">المتصفح يحتفظ بجلسة {{ 'أدمن المنصة' if is_admin else 'الزبون' }}. لذلك لم نطلب كلمة المرور مرة ثانية.</p>
            <div class="actions"><a class="button" href="{{ destination }}">فتح {{ 'إدارة المنصة' if is_admin else 'حسابي ومتاجري' }}</a>
            <form method="post" action="{{ url_for('logout') }}"><input type="hidden" name="csrf_token" value="{{ csrf }}"><button class="secondary">تسجيل الخروج ثم الدخول بحساب آخر</button></form></div></section>""",
                        destination=url_for(destination))
        if request.method == "GET":
            return page("تسجيل الدخول", """<section class="card"><h1>تسجيل الدخول</h1>
            <form method="post"><input type="hidden" name="csrf_token" value="{{ csrf }}">
            <div class="field"><label>اسم المستخدم أو البريد أو الهاتف</label><input name="login" required autocomplete="username"></div>
            <div class="field"><label>كلمة المرور</label><input type="password" name="password" required autocomplete="current-password"></div>
            <button>دخول</button></form></section>""")
        login_key = request.form.get("login", "").strip().lower()
        if "@" not in login_key and re.fullmatch(r"\+?[0-9\s()-]+", login_key):
            login_key = re.sub(r"[\s()-]", "", login_key)
        password = request.form.get("password", "")
        with engine.connect() as connection:
            row = connection.execute(text("""SELECT id, password_hash FROM cloud_users
                WHERE (username_key=:login OR email_key=:login OR phone_key=:login) AND status = 'active'"""),
                {"login": login_key}).mappings().first()
        if not row or not check_password_hash(row["password_hash"], password):
            return page("تسجيل الدخول", """<section class="card"><h1>تعذر تسجيل الدخول</h1>
            <p>تحقق من البريد وكلمة المرور.</p><a href="{{ url_for('login') }}">المحاولة مرة ثانية</a></section>""", "بيانات الدخول غير صحيحة."), 401
        session.clear()
        session["user_id"] = row["id"]
        session.permanent = True
        return redirect(url_for("admin_home" if is_platform_admin(row["id"]) else "dashboard"))

    @app.post("/logout")
    def logout():
        session.clear()
        return redirect(url_for("home"))

    @app.get("/dashboard")
    def dashboard():
        user = current_user()
        if not user:
            return redirect(url_for("login"))
        account = account_for(user["id"])
        if not account:
            return page("حسابي", """<section class="card"><h1>لا يوجد حساب مرتبط</h1></section>"""), 403
        with engine.connect() as connection:
            stores = [dict(row) for row in connection.execute(text("""SELECT id, slug, display_name, status
                FROM cloud_stores WHERE account_id = :account_id ORDER BY id DESC"""),
                {"account_id": account["id"]}).mappings()]
            requests_by_store = {row.store_id: row.status for row in connection.execute(text("""SELECT r.store_id, r.status
                FROM cloud_activation_requests r JOIN cloud_stores s ON s.id = r.store_id
                WHERE s.account_id = :account_id AND r.status IN ('requested','under_review')"""),
                {"account_id": account["id"]})}
        status_labels = {"pending": "بانتظار التفعيل", "requested": "طلب التفعيل قيد المراجعة",
                         "under_review": "قيد المراجعة", "active": "فعال", "rejected": "مرفوض"}
        return page("حسابي ومتاجري", """<section class="card"><h1>حساب {{ account.display_name }}</h1>
        <p class="muted">رابط الحساب: <code>/{{ account.username }}/اسم-المتجر</code></p>
        <h2>إضافة متجر</h2><form data-store-branding method="post" action="{{ url_for('create_store') }}">
        <input type="hidden" name="csrf_token" value="{{ csrf }}"><div class="grid">
        <div class="field"><label>اسم المتجر</label><input name="display_name" required maxlength="160"></div>
        <div class="field"><label>معرّف المتجر بالرابط</label><input name="slug" required maxlength="80" placeholder="moon-cafe"></div></div>
        {{ branding_fields|safe }}
        <button>إضافة المتجر</button></form></section><section class="card"><h2>متاجري</h2>
        {% if stores %}{% for store in stores %}<div class="row"><strong>{{ store.display_name }}</strong>
        <span class="pill">{{ status_labels.get(store.status, store.status) }}</span><p class="muted">/{{ account.username }}/{{ store.slug }}/pos</p>
        {% if store.status == 'active' %}<a class="button secondary" href="{{ url_for('store_pos', account_username=account.username, store_slug=store.slug) }}">فتح المتجر</a>
        {% elif store.id not in requests_by_store %}<form method="post" action="{{ url_for('request_activation', store_id=store.id) }}" class="inline">
        <input type="hidden" name="csrf_token" value="{{ csrf }}"><button class="secondary">طلب تفعيل المتجر</button></form>
        {% else %}<span class="muted">طلب التفعيل {{ requests_by_store[store.id] }}</span>{% endif %}</div>{% endfor %}
        {% else %}<p class="muted">ما أضفت متاجر بعد.</p>{% endif %}</section>""",
                    account=account, stores=stores, requests_by_store=requests_by_store,
                    status_labels=status_labels, branding_fields=STORE_BRANDING_FIELDS)

    @app.post("/stores")
    def create_store():
        user = current_user()
        account = account_for(user["id"]) if user else None
        if not account:
            return redirect(url_for("login"))
        slug = request.form.get("slug", "").strip().lower()
        display_name = request.form.get("display_name", "").strip()
        if not STORE_SLUG_RE.fullmatch(slug) or not display_name or len(display_name) > 160:
            return page("إضافة متجر", """<section class="card"><h1>بيانات المتجر غير صالحة</h1><p>استخدم معرّفاً إنجليزياً من دون مسافات واسم عرض واضحاً.</p><a href="{{ url_for('dashboard') }}">رجوع للحساب</a></section>"""), 400
        try:
            settings = store_branding_from_form(request.form)
            with engine.begin() as connection:
                connection.execute(text("""INSERT INTO cloud_stores
                    (account_id, slug, slug_key, display_name, settings_json, status)
                    VALUES (:account_id, :slug, :slug_key, :display_name, :settings_json, 'pending')"""),
                    {"account_id": account["id"], "slug": slug, "slug_key": slug,
                     "display_name": display_name,
                     "settings_json": json.dumps(settings, ensure_ascii=False, separators=(",", ":"))})
        except IntegrityError:
            return page("إضافة متجر", """<section class="card"><h1>معرّف المتجر مستخدم</h1><p>اختر معرّفاً آخر لهذا الحساب.</p><a href="{{ url_for('dashboard') }}">رجوع للحساب</a></section>"""), 409
        except ValueError as error:
            return page("إضافة متجر", """<section class="card"><h1>تعذر حفظ الشعار</h1><p>{{ reason }}</p><a href="{{ url_for('dashboard') }}">رجوع للحساب</a></section>""", reason=str(error)), 400
        return redirect(url_for("dashboard"))

    @app.post("/stores/<int:store_id>/activation-request")
    def request_activation(store_id):
        user = current_user()
        account = account_for(user["id"]) if user else None
        if not account:
            return redirect(url_for("login"))
        try:
            with engine.begin() as connection:
                store = connection.execute(text("SELECT id, status FROM cloud_stores WHERE id=:id AND account_id=:account_id"),
                                           {"id": store_id, "account_id": account["id"]}).first()
                if not store:
                    return "المتجر غير موجود.", 404
                if store.status == "active":
                    return redirect(url_for("dashboard"))
                queue_store_activation(connection, store_id, account["id"])
        except IntegrityError:
            return redirect(url_for("dashboard"))
        return redirect(url_for("dashboard"))

    @app.route("/admin/claim", methods=["GET", "POST"])
    def claim_admin():
        with engine.connect() as connection:
            admin_exists = connection.execute(text("SELECT 1 FROM cloud_platform_admins LIMIT 1")).first() is not None
        if admin_exists:
            return page("إعداد الأدمن", """<section class="card"><h1>تم إعداد أدمن المنصة</h1><a href="{{ url_for('login') }}">تسجيل الدخول</a></section>"""), 410
        bootstrap_token = os.environ.get("CLOUD_ADMIN_BOOTSTRAP_TOKEN", "")
        if not bootstrap_token:
            return page("إعداد الأدمن", """<section class="card"><h1>إعداد أدمن المنصة غير مفعّل</h1>
                <p>أضف CLOUD_ADMIN_BOOTSTRAP_TOKEN إلى إعدادات الخدمة المحلية أو السحابية.</p></section>"""), 503
        if request.method == "GET":
            return page("إعداد أدمن المنصة", """<section class="card"><h1>تسجيل أدمن Moon POS</h1>
            <p class="muted">هذه الخطوة متاحة لمرة واحدة فقط.</p><form method="post">
            <input type="hidden" name="csrf_token" value="{{ csrf }}">
            <div class="field"><label>مفتاح التهيئة</label><input type="password" name="bootstrap_token" required></div>
            <div class="field"><label>البريد الإلكتروني</label><input type="email" name="email" required></div>
            <div class="field"><label>اسم الأدمن</label><input name="display_name" required maxlength="120"></div>
            <div class="field"><label>كلمة المرور</label><input type="password" name="password" required minlength="12"></div>
            <button>إنشاء حساب الأدمن</button></form></section>""")
        supplied = request.form.get("bootstrap_token", "")
        email = request.form.get("email", "").strip().lower()
        name = request.form.get("display_name", "").strip()
        password = request.form.get("password", "")
        if not hmac.compare_digest(bootstrap_token, supplied):
            return "مفتاح التهيئة غير صحيح.", 403
        if not EMAIL_RE.fullmatch(email) or len(name) < 1 or len(name) > 160 or len(password) < 12 or len(password) > 256:
            return "تحقق من البريد والاسم وكلمة المرور.", 400
        try:
            with engine.begin() as connection:
                admin_username = "moon-admin-" + secrets.token_hex(8)
                user_result = connection.execute(text("""INSERT INTO cloud_users
                    (username,username_key,email,email_key,display_name,password_hash,status)
                    VALUES (:username,:username_key,:email,:email,:name,:password_hash,'active')"""),
                    {"username": admin_username, "username_key": admin_username,
                     "email": email, "name": name,
                     "password_hash": generate_password_hash(password)})
                user_id = user_result.lastrowid
                connection.execute(text("INSERT INTO cloud_platform_admins (user_id) VALUES (:user_id)"),
                                   {"user_id": user_id})
        except IntegrityError:
            return "البريد مستخدم مسبقاً. سجّل الدخول بهذا الحساب أو استخدم بريداً آخر.", 409
        session.clear()
        session["user_id"] = user_id
        session.permanent = True
        return redirect(url_for("admin_home"))

    @app.get("/admin")
    def admin_home():
        user = current_user()
        if not user:
            return redirect(url_for("login"))
        if not is_platform_admin(user["id"]):
            return page("صلاحيات المنصة", """<section class="card"><h1>هذه الصفحة لأدمن المنصة فقط</h1>
                <p class="muted">أنت داخل بحساب زبون. ارجع لإدارة متاجرك أو سجّل الخروج حتى تدخل بحساب أدمن المنصة.</p>
                <div class="actions"><a class="button secondary" href="{{ url_for('dashboard') }}">حسابي ومتاجري</a>
                <form method="post" action="{{ url_for('logout') }}"><input type="hidden" name="csrf_token" value="{{ csrf }}">
                <button>تسجيل الخروج</button></form></div></section>"""), 403
        web_root = Path(app.config.get("CLOUD_ADMIN_WEB_ROOT") or
                        Path(__file__).resolve().parent.parent / "release-build" / "flutter-admin" / "cloud-admin-web")
        if (web_root / "index.html").is_file():
            return send_from_directory(web_root, "index.html")
        with engine.connect() as connection:
            accounts = [dict(row) for row in connection.execute(text("""SELECT a.id,a.username,a.display_name,
                a.contact_name,a.email,a.phone,a.address,a.notes,a.requested_plan,
                COUNT(s.id) AS store_count FROM cloud_accounts a LEFT JOIN cloud_stores s ON s.account_id=a.id
                GROUP BY a.id,a.username,a.display_name,a.contact_name,a.email,a.phone,a.address,a.notes,a.requested_plan
                ORDER BY a.id DESC""")).mappings()]
            stores_by_account = {}
            for row in connection.execute(text("""SELECT id,account_id,slug,display_name,status
                FROM cloud_stores ORDER BY account_id,id DESC""")).mappings():
                stores_by_account.setdefault(row["account_id"], []).append(dict(row))
            requests_rows = [dict(row) for row in connection.execute(text("""SELECT r.id,r.status,r.requested_plan,
                r.created_at,s.display_name AS store_name,s.slug,a.username FROM cloud_activation_requests r
                JOIN cloud_stores s ON s.id=r.store_id JOIN cloud_accounts a ON a.id=s.account_id
                WHERE r.status IN ('requested','under_review') ORDER BY r.id""")).mappings()]
        return page("إدارة المنصة", """<section class="card"><h1>إدارة Moon POS</h1>
        <p class="muted">إنشاء حسابات الزبائن ومتاجرهم، ومراجعة طلبات التفعيل.</p><h2>إنشاء حساب زبون</h2>
        <form method="post" action="{{ url_for('admin_create_account') }}"><input type="hidden" name="csrf_token" value="{{ csrf }}">
        <div class="grid"><div class="field"><label>اسم المستخدم</label><input name="username" required></div>
        <div class="field"><label>اسم الحساب</label><input name="display_name" required></div>
        <div class="field"><label>اسم الزبون الكامل</label><input name="contact_name" required maxlength="160"></div>
        <div class="field"><label>البريد الإلكتروني (اختياري)</label><input type="email" name="email" maxlength="254"></div>
        <div class="field"><label>رقم الهاتف (اختياري)</label><input type="tel" name="phone" maxlength="32"></div>
        <div class="field"><label>العنوان</label><input name="address" maxlength="500"></div>
        <div class="field"><label>ملاحظات</label><textarea name="notes" maxlength="1000"></textarea></div>
        <div class="field"><label>الباقة المطلوبة</label><select name="requested_plan"><option value="unassigned">غير محددة</option><option value="trial">تجريبية</option><option value="basic">أساسية</option><option value="pro">احترافية</option></select></div>
        <div class="field"><label>كلمة مرور أولية للمالك</label><input type="password" name="password" minlength="12" required></div></div>
        <p class="muted">أدخل البريد أو الهاتف على الأقل. اختيار الباقة لا يفعّل اشتراكاً بحد ذاته؛ التحقق برمز OTP سيضاف بمرحلة لاحقة.</p><button>إنشاء حساب الزبون</button></form></section>
        <section class="card"><h2>طلبات التفعيل</h2>{% if requests_rows %}{% for item in requests_rows %}
        <div class="row"><strong>{{ item.store_name }}</strong> — {{ item.username }}/{{ item.slug }}
        <span class="pill">{{ item.status }}</span><div class="actions"><form method="post" action="{{ url_for('review_activation', request_id=item.id, decision='approve') }}">
        <input type="hidden" name="csrf_token" value="{{ csrf }}"><button>موافقة وتفعيل</button></form>
        <form method="post" action="{{ url_for('review_activation', request_id=item.id, decision='reject') }}">
        <input type="hidden" name="csrf_token" value="{{ csrf }}"><button class="secondary">رفض الطلب</button></form></div></div>{% endfor %}
        {% else %}<p class="muted">ماكو طلبات تفعيل معلقة.</p>{% endif %}</section>
        <section class="card"><h2>الحسابات والزبائن والمتاجر</h2>{% for account in accounts %}<div class="row"><strong>{{ account.display_name }}</strong>
        <span class="pill">/{{ account.username }}</span> — {{ account.store_count }} متجر
        <p class="muted">الزبون: {{ account.contact_name }} · البريد: {{ account.email or 'غير مسجل' }} · الهاتف: {{ account.phone or 'غير مسجل' }}</p>
        <p class="muted">العنوان: {{ account.address or 'غير مسجل' }} · الباقة المطلوبة: {{ account.requested_plan }}</p>
        {% if account.notes %}<p class="muted">ملاحظات: {{ account.notes }}</p>{% endif %}
        <h3>المتاجر</h3>{% for store in stores_by_account.get(account.id, []) %}<p>
        <strong>{{ store.display_name }}</strong> <span class="pill">{{ store.status }}</span>
        <code>/{{ account.username }}/{{ store.slug }}/pos</code></p>{% else %}<p class="muted">ماكو متاجر.</p>{% endfor %}
        <form data-store-branding method="post" action="{{ url_for('admin_create_store', account_id=account.id) }}">
        <input type="hidden" name="csrf_token" value="{{ csrf }}"><div class="grid">
        <div class="field"><label>اسم متجر جديد لهذا الحساب</label><input name="display_name" required maxlength="160"></div>
        <div class="field"><label>معرّف المتجر بالرابط</label><input name="slug" required maxlength="80" placeholder="moon-cafe"></div></div>
        {{ branding_fields|safe }}
        <button class="secondary">إضافة متجر للحساب</button></form></div>{% else %}<p>ماكو حسابات.</p>{% endfor %}</section>""",
                    accounts=accounts, stores_by_account=stores_by_account, requests_rows=requests_rows,
                    branding_fields=STORE_BRANDING_FIELDS)

    @app.get("/admin/ui/<path:filename>")
    def admin_web_asset(filename):
        web_root = Path(app.config.get("CLOUD_ADMIN_WEB_ROOT") or
                        Path(__file__).resolve().parent.parent / "release-build" / "flutter-admin" / "cloud-admin-web")
        if not (web_root / "index.html").is_file():
            return "واجهة الأدمن غير مبنية بعد.", 404
        return send_from_directory(web_root, filename)

    @app.post("/admin/accounts")
    def admin_create_account():
        user = current_user()
        if not user or not is_platform_admin(user["id"]):
            return "هذه العملية لأدمن المنصة فقط.", 403
        try:
            with engine.begin() as connection:
                create_account(connection, request.form.get("username", ""),
                    request.form.get("display_name", ""), request.form.get("contact_name", ""),
                    request.form.get("email", ""), request.form.get("phone", ""),
                    request.form.get("address", ""), request.form.get("notes", ""),
                    requested_plan(request.form.get("requested_plan", "unassigned")),
                    request.form.get("password", ""))
        except (IntegrityError, ValueError) as error:
            return page("إنشاء حساب", """<section class="card"><h1>تعذر إنشاء الحساب</h1><p>{{ reason }}</p><a href="{{ url_for('admin_home') }}">رجوع للإدارة</a></section>""",
                        reason=str(error)), 400
        return redirect(url_for("admin_home"))

    @app.post("/admin/accounts/<int:account_id>/stores")
    def admin_create_store(account_id):
        user = current_user()
        if not user or not is_platform_admin(user["id"]):
            return "هذه العملية لأدمن المنصة فقط.", 403
        slug = request.form.get("slug", "").strip().lower()
        display_name = request.form.get("display_name", "").strip()
        if not STORE_SLUG_RE.fullmatch(slug) or not display_name or len(display_name) > 160:
            return page("إضافة متجر", """<section class="card"><h1>بيانات المتجر غير صالحة</h1>
                <p>استخدم معرّفاً إنجليزياً من دون مسافات واسم عرض واضحاً.</p>
                <a href="{{ url_for('admin_home') }}">رجوع للإدارة</a></section>"""), 400
        try:
            settings = store_branding_from_form(request.form)
            with engine.begin() as connection:
                account_exists = connection.execute(text("SELECT 1 FROM cloud_accounts WHERE id=:id"),
                                                    {"id": account_id}).first()
                if not account_exists:
                    return "الحساب غير موجود.", 404
                connection.execute(text("""INSERT INTO cloud_stores
                    (account_id,slug,slug_key,display_name,settings_json,status)
                    VALUES (:account_id,:slug,:slug_key,:display_name,:settings_json,'pending')"""),
                    {"account_id": account_id, "slug": slug, "slug_key": slug,
                     "display_name": display_name,
                     "settings_json": json.dumps(settings, ensure_ascii=False, separators=(",", ":"))})
                store_id = connection.execute(text("SELECT id FROM cloud_stores WHERE account_id=:account_id AND slug_key=:slug"),
                    {"account_id": account_id, "slug": slug}).scalar_one()
                queue_store_activation(connection, store_id, account_id)
        except IntegrityError:
            return page("إضافة متجر", """<section class="card"><h1>معرّف المتجر مستخدم</h1>
                <p>اختر معرّفاً آخر لهذا الحساب.</p><a href="{{ url_for('admin_home') }}">رجوع للإدارة</a></section>"""), 409
        except ValueError as error:
            return page("إضافة متجر", """<section class="card"><h1>تعذر حفظ الشعار</h1>
                <p>{{ reason }}</p><a href="{{ url_for('admin_home') }}">رجوع للإدارة</a></section>""",
                        reason=str(error)), 400
        return redirect(url_for("admin_home"))

    @app.post("/admin/activation/<int:request_id>/<decision>")
    def review_activation(request_id, decision):
        user = current_user()
        if not user or not is_platform_admin(user["id"]):
            return "هذه العملية لأدمن المنصة فقط.", 403
        if decision not in {"approve", "reject"}:
            return "قرار غير صالح.", 400
        next_status = "approved" if decision == "approve" else "rejected"
        store_status = "active" if decision == "approve" else "rejected"
        with engine.begin() as connection:
            row = connection.execute(text("""SELECT store_id FROM cloud_activation_requests
                WHERE id=:id AND status IN ('requested','under_review')"""), {"id": request_id}).first()
            if not row:
                return "طلب التفعيل غير موجود أو تمت مراجعته.", 404
            connection.execute(text("""UPDATE cloud_activation_requests SET status=:status,
                reviewed_by=:reviewed_by, reviewed_at=CURRENT_TIMESTAMP WHERE id=:id"""),
                {"status": next_status, "reviewed_by": user["id"], "id": request_id})
            connection.execute(text("UPDATE cloud_stores SET status=:status WHERE id=:store_id"),
                               {"status": store_status, "store_id": row.store_id})
        return redirect(url_for("admin_home"))

    @app.get("/<account_username>/<store_slug>/pos")
    def store_pos(account_username, store_slug):
        with engine.connect() as connection:
            store = connection.execute(text("""SELECT a.username,s.slug,s.display_name,s.status FROM cloud_accounts a
                JOIN cloud_stores s ON s.account_id=a.id WHERE a.username_key=:username AND s.slug_key=:slug"""),
                {"username": account_username.lower(), "slug": store_slug.lower()}).mappings().first()
        if not store:
            return "المتجر غير موجود.", 404
        if store["status"] != "active":
            return page(store["display_name"], """<section class="card"><h1>{{ name }}</h1>
            <p class="muted">هذا المتجر ينتظر موافقة التفعيل من Moon POS.</p></section>""", name=store["display_name"]), 403
        return page(store["display_name"], """<section class="card"><h1>{{ name }}</h1>
            <p class="muted">تعذر تجهيز بيانات نقطة البيع. تأكد من وجود مالك مرتبط بحساب المتجر ثم أعد فتح الرابط.</p></section>""",
                    name=store["display_name"]), 503

    @app.get("/_cloud-pos/<int:store_id>")
    def cloud_pos_web(store_id):
        with engine.connect() as connection:
            store = connection.execute(text("SELECT display_name,status FROM cloud_stores WHERE id=:id"),
                                       {"id": store_id}).mappings().first()
        if not store or store["status"] != "active":
            return "المتجر غير متاح.", 404
        web_root = Path(app.config.get("CLOUD_POS_WEB_ROOT") or
                        Path(__file__).resolve().parent.parent / "release-build" / "flutter-admin" / "store-pos-web")
        index = web_root / "index.html"
        if not index.is_file():
            return "واجهة الكاشير السحابي غير مبنية بعد.", 503
        response = app.response_class(index.read_text(encoding="utf-8"), mimetype="text/html")
        response.headers["Cache-Control"] = "no-cache"
        return response

    @app.get("/pos-assets/<path:filename>")
    def cloud_pos_asset(filename):
        web_root = Path(app.config.get("CLOUD_POS_WEB_ROOT") or
                        Path(__file__).resolve().parent.parent / "release-build" / "flutter-admin" / "store-pos-web")
        if not (web_root / "index.html").is_file():
            return "واجهة الكاشير السحابي غير مبنية بعد.", 404
        return send_from_directory(web_root, filename)

    from cloud_platform.tenant_runtime import StoreTenantRuntime
    pos_web_root = Path(app.config.get("CLOUD_POS_WEB_ROOT") or
                        Path(__file__).resolve().parent.parent / "release-build" / "flutter-admin" / "store-pos-web")
    app.wsgi_app = StoreTenantRuntime(app, engine, pos_web_root)

    return app

