"""إعداد اتصال قاعدة السحابة وترحيل مخطط MySQL."""

from pathlib import Path

from sqlalchemy import create_engine, text
from sqlalchemy.engine import make_url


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
    if url.drivername == "mysql":
        url = url.set(drivername="mysql+pymysql")
    if url.drivername != "mysql+pymysql":
        raise RuntimeError("خدمة Moon POS السحابية تتطلب رابط mysql+pymysql.")
    return create_engine(url, pool_pre_ping=True, pool_recycle=280)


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

