"""أوامر تشغيل وترحيل خدمة Moon POS السحابية."""

import argparse
import os
from pathlib import Path

from waitress import serve

from cloud_platform.app import create_app
from cloud_platform.database import create_database_engine, migrate_database


def main():
    parser = argparse.ArgumentParser(prog="moon-pos-cloud")
    parser.add_argument("command", nargs="?", choices=("serve", "migrate"), default="serve")
    arguments = parser.parse_args()
    database_url = os.environ.get("CLOUD_DATABASE_URL") or os.environ.get("MYSQL_URL")
    if database_url:
        engine = create_database_engine(database_url)
    elif os.environ.get("RAILWAY_ENVIRONMENT_NAME"):
        engine = create_database_engine()
    else:
        local_database = Path(__file__).resolve().with_name("local-development.sqlite3")
        engine = create_database_engine(f"sqlite:///{local_database.as_posix()}")

    if arguments.command == "migrate":
        migrate_database(engine)
        print("اكتملت ترحيلات قاعدة Moon POS السحابية.")
        return

    if os.environ.get("CLOUD_AUTO_MIGRATE", "").strip().lower() in {"1", "true", "yes"}:
        migrate_database(engine)

    app = create_app({"CLOUD_ENGINE": engine})
    serve(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8080")), threads=8)


if __name__ == "__main__":
    main()

