"""Isolated POS application and storage for each active cloud store."""

from __future__ import annotations

import hashlib
import importlib
import json
import os
import re
import sys
import threading
from pathlib import Path

from sqlalchemy import create_engine, text
from sqlalchemy.engine import make_url


_STORE_KEY = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,78}[a-z0-9])?$")


class StoreTenantRuntime:
    """Mount store-specific instances of the existing POS app under store URLs."""

    def __init__(self, platform_app, platform_engine, pos_web_root):
        self.platform_app = platform_app
        self.platform_wsgi = platform_app.wsgi_app
        self.platform_engine = platform_engine
        self.pos_web_root = Path(pos_web_root)
        self.cache = {}
        self.lock = threading.RLock()

    def store_record(self, username, slug):
        if not _STORE_KEY.fullmatch(username) or not _STORE_KEY.fullmatch(slug):
            return None
        with self.platform_engine.connect() as connection:
            row = connection.execute(text("""SELECT s.id,s.slug,s.display_name,s.status,s.settings_json,
                    a.username,a.display_name AS account_name,u.username AS owner_username,
                    u.phone AS owner_phone,
                    u.password_hash AS owner_password,u.display_name AS owner_name
                FROM cloud_stores s JOIN cloud_accounts a ON a.id=s.account_id
                JOIN cloud_account_memberships m ON m.account_id=a.id AND m.role='owner'
                JOIN cloud_users u ON u.id=m.user_id
                WHERE a.username_key=:username AND s.slug_key=:slug AND a.status='active'
                ORDER BY m.created_at LIMIT 1"""), {"username": username, "slug": slug}).mappings().first()
        return dict(row) if row else None

    def database_url(self, store):
        template = os.environ.get("CLOUD_POS_DATABASE_URL_TEMPLATE", "").strip()
        if template:
            return (template.replace("{store_id}", str(store["id"]))
                    .replace("{account_username}", store["username"])
                    .replace("{store_slug}", store["slug"]))

        railway = bool(os.environ.get("RAILWAY_ENVIRONMENT_NAME"))
        data_dir = os.environ.get("CLOUD_POS_DATA_DIR", "").strip()
        if railway and not data_dir:
            raise RuntimeError("اضبط CLOUD_POS_DATA_DIR على مسار Volume دائم أو CLOUD_POS_DATABASE_URL_TEMPLATE قبل تشغيل الكاشير السحابي.")
        root = Path(data_dir) if data_dir else Path(__file__).resolve().parent / "store-data"
        root.mkdir(parents=True, exist_ok=True)
        return "sqlite:///" + (root / f"store-{store['id']}.sqlite3").resolve().as_posix()

    def build_app(self, store):
        url = self.database_url(store)
        if "{store_id}" in url or "{store_slug}" in url or "{account_username}" in url:
            raise RuntimeError("صيغة CLOUD_POS_DATABASE_URL_TEMPLATE غير مكتملة.")
        parsed = make_url(url)
        if parsed.drivername.startswith("mysql"):
            database_name = parsed.database or ""
            if not re.fullmatch(r"[A-Za-z0-9_]+", database_name):
                raise RuntimeError("اسم قاعدة متجر MySQL غير صالح.")
            server = create_engine(parsed.set(database="mysql"), pool_pre_ping=True)
            try:
                with server.begin() as connection:
                    connection.exec_driver_sql(
                        f"CREATE DATABASE IF NOT EXISTS `{database_name}` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
                    )
            finally:
                server.dispose()

        backend_dir = Path(__file__).resolve().parent.parent / "backend"
        backend_path = str(backend_dir)
        if backend_path not in sys.path:
            sys.path.insert(0, backend_path)
        backend_app = importlib.import_module("app")
        stable_secret = hashlib.sha256(
            f"{self.platform_app.secret_key}:store:{store['id']}".encode()
        ).hexdigest()
        pos_app = backend_app.create_app({
            "SQLALCHEMY_DATABASE_URI": url,
            "SECRET_KEY": stable_secret,
            "LICENSE_REQUIRED": False,
            "CLOUD_TENANT": True,
            "CLOUD_STORE_ID": store["id"],
            "CLOUD_POS_DATA_DIR": os.environ.get("CLOUD_POS_DATA_DIR", ""),
        })
        self.configure_store(pos_app, store)
        return pos_app

    @staticmethod
    def store_settings(store):
        try:
            raw = json.loads(store.get("settings_json") or "{}")
        except (TypeError, ValueError):
            raw = {}
        from system_settings import DEFAULTS, validate_settings

        settings = dict(DEFAULTS)
        settings["tabs"] = dict(DEFAULTS["tabs"])
        settings["branding"] = dict(DEFAULTS["branding"])
        settings["business_name"] = str(raw.get("name") or raw.get("customer_name") or store["display_name"]).strip()
        settings["business_phone"] = str(raw.get("phone") or "").strip()
        settings["business_address"] = str(raw.get("address") or "").strip()
        preset = raw.get("preset", "general")
        settings["business_type"] = preset if preset in {"general", "restaurant", "supermarket", "retail"} else "general"
        settings["session_hours"] = raw.get("session_hours", 24)
        settings["tabs"].update(raw.get("tabs") if isinstance(raw.get("tabs"), dict) else {})
        settings["kitchen_enabled"] = raw.get("kitchen_enabled") is True
        settings["branding"].update(raw.get("branding") if isinstance(raw.get("branding"), dict) else {})
        return validate_settings(settings), raw.get("roles") if isinstance(raw.get("roles"), list) else []

    def configure_store(self, pos_app, store):
        from models import CustomRole, User, db
        from role_access import normalize_permissions
        from system_settings import SystemSettings

        settings, roles = self.store_settings(store)
        with pos_app.app_context():
            owner_login = str(store.get("owner_phone") or "").strip() or store["owner_username"]
            user = User.query.filter_by(role="owner").order_by(User.id).first()
            if user is None:
                user = User.query.filter_by(username=store["owner_username"]).first()
            if user is None:
                db.session.add(User(username=owner_login,
                    password_hash=store["owner_password"], full_name=store["owner_name"],
                    role="owner", is_active=True))
            elif user.username != owner_login:
                username_taken = User.query.filter(
                    User.username == owner_login, User.id != user.id
                ).first()
                if username_taken is None:
                    user.username = owner_login
                else:
                    self.platform_app.logger.warning(
                        "Owner phone cannot replace the existing tenant login because it is already assigned."
                    )

            for role in roles:
                if not isinstance(role, dict):
                    continue
                role_id, role_name = role.get("id"), role.get("name")
                permissions = role.get("permissions")
                if (not isinstance(role_id, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,20}", role_id)
                        or not isinstance(role_name, str) or not role_name.strip()
                        or not isinstance(permissions, list)):
                    continue
                try:
                    normalized = sorted(normalize_permissions(permissions))
                except ValueError:
                    self.platform_app.logger.warning(
                        "Ignoring custom role %s with invalid permissions for store %s.",
                        role_id, store["id"],
                    )
                    continue
                saved_role = db.session.get(CustomRole, role_id) or CustomRole(id=role_id, name=role_name.strip())
                saved_role.name = role_name.strip()
                saved_role.permissions_json = json.dumps(normalized, ensure_ascii=False)
                db.session.add(saved_role)

            row = db.session.get(SystemSettings, 1)
            if row is None:
                db.session.add(SystemSettings(id=1, value=json.dumps(settings, ensure_ascii=False), revision=1))
            else:
                current = json.loads(row.value or "{}")
                # Platform-created settings are authoritative for the initial store setup.
                if current.get("business_name") in {"نظام الكاشير والمبيعات", "نظام الكاشير والمبيعات المتكامل"}:
                    row.value = json.dumps(settings, ensure_ascii=False)
                    row.revision += 1
            db.session.commit()

    def get_app(self, store):
        with self.lock:
            cached = self.cache.get(store["id"])
            if cached:
                return cached
            pos_app = self.build_app(store)
            self.cache[store["id"]] = pos_app
            return pos_app

    def __call__(self, environ, start_response):
        path = environ.get("PATH_INFO", "")
        parts = [part for part in path.split("/") if part]
        if len(parts) < 3:
            return self.platform_wsgi(environ, start_response)
        username, slug, route = parts[:3]
        if route not in {"pos", "menu", "api", "branding"}:
            return self.platform_wsgi(environ, start_response)
        store = self.store_record(username.lower(), slug.lower())
        if not store or store["status"] != "active":
            return self.platform_wsgi(environ, start_response)

        prefix = f"/{parts[0]}/{parts[1]}"
        remaining = "/".join(parts[2:])
        if route == "pos":
            if remaining not in {"pos", "pos/"}:
                return self.platform_wsgi(environ, start_response)
            mapped = dict(environ)
            mapped["SCRIPT_NAME"] = environ.get("SCRIPT_NAME", "")
            mapped["PATH_INFO"] = f"/_cloud-pos/{store['id']}"
            return self.platform_wsgi(mapped, start_response)

        pos_app = self.get_app(store)
        mapped = dict(environ)
        mapped["SCRIPT_NAME"] = environ.get("SCRIPT_NAME", "") + prefix
        mapped["PATH_INFO"] = "/" + remaining
        return pos_app.wsgi_app(mapped, start_response)
