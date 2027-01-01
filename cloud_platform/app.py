"""تطبيق HTTP منفصل للمنصة السحابية؛ لا يهيّئ قاعدة SQLite المحلية."""

from flask import Flask, jsonify
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError

from cloud_platform.database import create_database_engine


def create_app(test_config=None):
    app = Flask(__name__)
    app.config.update(test_config or {})

    engine = app.config.get("CLOUD_ENGINE")
    if engine is None:
        database_url = app.config.get("CLOUD_DATABASE_URL")
        engine = create_database_engine(database_url) if database_url else create_database_engine()
    app.extensions["cloud_database_engine"] = engine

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

    return app

