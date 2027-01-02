"""إعداد اتصال قاعدة السحابة وترحيل مخطط MySQL."""

from pathlib import Path

from sqlalchemy import create_engine, event, text
from sqlalchemy.engine import make_url
from sqlalchemy.pool import StaticPool


ROOT = Path(__file__).resolve().parent
MIGRATIONS_DIR = ROOT / "migrations"
MIGRATION_LOCK = "moon_pos_cloud_schema_migrations"


def configured_database_url(environ=None):
    """اقرأ رابط MySQL من إعداد التطبيق أو متغير Railway MYSQL_URL."""
    import os

    environ = os.environ if environ is None else environ
    value = environ.get("CLOUD_DATABASE_URL") or environ.get("MYSQL_URL")
    if not value:
        raise RuntimeError(
            "يلزم ضبط CLOUD_DATABASE_URL أو ربط قاعدة MySQL من Railway (MYSQL_URL)."
        )

    url = make_url(value)
    if url.drivername in {"mysql", "mysql+pymysql"}:
        url = url.set(drivername="mysql+pymysql")
    else:
        raise RuntimeError("خدمة Moon POS السحابية تتطلب قاعدة MySQL.")
    return url


def create_database_engine(database_url=None):
    url = configured_database_url() if database_url is None else make_url(database_url)
    if url.drivername == "sqlite":
        in_memory = url.database in {None, "", ":memory:"}
        engine = create_engine(
            url,
            connect_args={"check_same_thread": False},
            poolclass=StaticPool if in_memory else None,
            pool_pre_ping=True,
        )

        @event.listens_for(engine, "connect")
        def enable_sqlite_foreign_keys(connection, _record):
            connection.execute("PRAGMA foreign_keys=ON")

        return engine
    if url.drivername == "mysql":
        url = url.set(drivername="mysql+pymysql")
    if url.drivername != "mysql+pymysql":
        raise RuntimeError("استخدم رابط MySQL للإنتاج أو SQLite للتطوير المحلي.")
    return create_engine(url, pool_pre_ping=True, pool_recycle=280)


def initialize_local_schema(engine):
    """أنشئ مخطط SQLite النهائي للتطوير المحلي فقط."""
    if engine.dialect.name != "sqlite":
        return
    statements = (
        """CREATE TABLE IF NOT EXISTS cloud_accounts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            username VARCHAR(80) NOT NULL,
            username_key VARCHAR(80) NOT NULL UNIQUE,
            display_name VARCHAR(160) NOT NULL,
            contact_name VARCHAR(160) NOT NULL DEFAULT '',
            email VARCHAR(254), phone VARCHAR(32),
            address VARCHAR(500) NOT NULL DEFAULT '',
            notes VARCHAR(1000) NOT NULL DEFAULT '',
            requested_plan VARCHAR(48) NOT NULL DEFAULT 'unassigned',
            status VARCHAR(24) NOT NULL DEFAULT 'active',
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
            updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        )""",
        """CREATE TABLE IF NOT EXISTS cloud_users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            username VARCHAR(80) NOT NULL,
            username_key VARCHAR(80) NOT NULL UNIQUE,
            email VARCHAR(254), email_key VARCHAR(254) UNIQUE,
            phone VARCHAR(32), phone_key VARCHAR(32) UNIQUE,
            display_name VARCHAR(160) NOT NULL,
            password_hash VARCHAR(255) NOT NULL,
            status VARCHAR(24) NOT NULL DEFAULT 'active',
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        )""",
        """CREATE TABLE IF NOT EXISTS cloud_stores (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            account_id INTEGER NOT NULL REFERENCES cloud_accounts(id) ON DELETE RESTRICT,
            slug VARCHAR(80) NOT NULL, slug_key VARCHAR(80) NOT NULL,
            display_name VARCHAR(160) NOT NULL,
            settings_json TEXT,
            status VARCHAR(24) NOT NULL DEFAULT 'pending',
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
            updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
            UNIQUE(account_id, slug_key)
        )""",
        """CREATE TABLE IF NOT EXISTS cloud_account_memberships (
            account_id INTEGER NOT NULL REFERENCES cloud_accounts(id) ON DELETE CASCADE,
            user_id INTEGER NOT NULL REFERENCES cloud_users(id) ON DELETE CASCADE,
            role VARCHAR(24) NOT NULL DEFAULT 'owner',
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY(account_id, user_id)
        )""",
        """CREATE TABLE IF NOT EXISTS cloud_platform_admins (
            user_id INTEGER PRIMARY KEY REFERENCES cloud_users(id) ON DELETE CASCADE,
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        )""",
        """CREATE TABLE IF NOT EXISTS cloud_activation_requests (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            store_id INTEGER NOT NULL REFERENCES cloud_stores(id) ON DELETE CASCADE,
            status VARCHAR(24) NOT NULL DEFAULT 'requested',
            requested_plan VARCHAR(48) NOT NULL DEFAULT 'standard',
            note VARCHAR(1000) NOT NULL DEFAULT '',
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
            reviewed_at TEXT,
            reviewed_by INTEGER REFERENCES cloud_users(id) ON DELETE SET NULL
        )""",
        "CREATE INDEX IF NOT EXISTS ix_cloud_stores_account_status ON cloud_stores(account_id, status)",
        "CREATE INDEX IF NOT EXISTS ix_cloud_memberships_user ON cloud_account_memberships(user_id)",
        "CREATE INDEX IF NOT EXISTS ix_cloud_activation_status ON cloud_activation_requests(status, created_at)",
        "CREATE INDEX IF NOT EXISTS ix_cloud_activation_store ON cloud_activation_requests(store_id, status)",
    )
    with engine.begin() as connection:
        for statement in statements:
            connection.exec_driver_sql(statement)
        columns = {row[1] for row in connection.exec_driver_sql("PRAGMA table_info(cloud_stores)")}
        if "settings_json" not in columns:
            connection.exec_driver_sql("ALTER TABLE cloud_stores ADD COLUMN settings_json TEXT")


def _migration_files():
    return sorted(MIGRATIONS_DIR.glob("[0-9][0-9][0-9]_*.sql"))


def migrate_database(engine):
    """طبّق ملفات SQL المرقّمة مرة واحدة مع قفل MySQL يمنع التزامن."""
    if engine.dialect.name != "mysql":
        raise RuntimeError("ترحيلات منصة السحابة مخصصة لـMySQL.")

    with engine.connect() as connection:
        lock_result = connection.execute(
            text("SELECT GET_LOCK(:lock_name, :wait_seconds)"),
            {"lock_name": MIGRATION_LOCK, "wait_seconds": 30},
        ).scalar_one()
        if lock_result != 1:
            raise RuntimeError("تعذر الحصول على قفل ترحيلات قاعدة السحابة.")

        try:
            connection.execute(text(
                "CREATE TABLE IF NOT EXISTS cloud_schema_migrations ("
                "version VARCHAR(120) NOT NULL PRIMARY KEY, "
                "applied_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)"
                ") ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci"
            ))
            connection.commit()

            applied = set(connection.execute(
                text("SELECT version FROM cloud_schema_migrations")
            ).scalars())

            for path in _migration_files():
                version = path.name
                if version in applied:
                    continue
                statements = [part.strip() for part in path.read_text(encoding="utf-8").split(";")]
                for statement in statements:
                    if statement:
                        connection.exec_driver_sql(statement)
                connection.execute(
                    text("INSERT INTO cloud_schema_migrations (version) VALUES (:version)"),
                    {"version": version},
                )
                connection.commit()
        finally:
            connection.execute(text("SELECT RELEASE_LOCK(:lock_name)"),
                               {"lock_name": MIGRATION_LOCK})
            connection.commit()

