"""Public activation mailbox. Deploy over HTTPS; it never loads a private key."""
import hashlib
import hmac
import os
import re
import sqlite3
import sys
from contextlib import closing
from pathlib import Path
from flask import Flask, jsonify, request

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'backend'))
from license_protocol import parse_request


def create_relay(path, admin_secret):
    if len(admin_secret) < 32:
        raise ValueError('Set POS_RELAY_TOKEN to a random secret of at least 32 characters.')
    app = Flask(__name__)
    app.config['MAX_CONTENT_LENGTH'] = 70000
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript('''
            CREATE TABLE IF NOT EXISTS editions(id TEXT PRIMARY KEY, secret_hash TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS requests(edition TEXT NOT NULL, device TEXT NOT NULL,
                request_code TEXT NOT NULL, token TEXT, created_at TEXT DEFAULT CURRENT_TIMESTAMP,
                PRIMARY KEY(edition,device));
        ''')

    @app.after_request
    def no_cache(response):
        response.headers['Cache-Control'] = 'no-store'
        return response

    @app.post('/v1/device')
    def device():
        data = request.get_json(silent=True) or {}
        code = data.get('request') if isinstance(data, dict) else None
        try:
            identity = parse_request(code)
        except ValueError:
            return jsonify(error='invalid request'), 400
        edition, device_id = identity['edition_id'], identity['fingerprint']
        supplied = request.headers.get('Authorization', '').removeprefix('Bearer ')
        with closing(sqlite3.connect(path)) as db, db:
            digest = db.execute('SELECT secret_hash FROM editions WHERE id=?', (edition,)).fetchone()
            if not digest or not hmac.compare_digest(digest[0], hashlib.sha256(supplied.encode()).hexdigest()):
                return jsonify(error='unauthorized'), 403
            row = db.execute('SELECT token FROM requests WHERE edition=? AND device=?',
                             (edition, device_id)).fetchone()
            if row is None:
                pending = db.execute('SELECT count(*) FROM requests WHERE edition=? AND token IS NULL',
                                     (edition,)).fetchone()[0]
                if pending >= 20:
                    return jsonify(error='pending limit reached'), 429
                db.execute('INSERT OR IGNORE INTO requests(edition,device,request_code) VALUES(?,?,?)',
                           (edition, device_id, code))
            return jsonify(token=row[0] if row else None)

    @app.post('/v1/admin/<action>')
    def admin(action):
        supplied = request.headers.get('Authorization', '')
        if not hmac.compare_digest(supplied.encode(), ('Bearer ' + admin_secret).encode()):
            return jsonify(error='unauthorized'), 403
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            return jsonify(error='invalid input'), 400
        with closing(sqlite3.connect(path)) as db, db:
            if action == 'pending':
                return jsonify(requests=[dict(edition=r[0], request=r[1], created_at=r[2]) for r in
                    db.execute('SELECT edition,request_code,created_at FROM requests WHERE token IS NULL ORDER BY created_at LIMIT 500')])
            if action == 'register':
                edition, digest = data.get('edition'), data.get('secret_hash')
                if not re.fullmatch(r'[a-f0-9]{32}', str(edition)) or not re.fullmatch(r'[a-f0-9]{64}', str(digest)):
                    return jsonify(error='invalid edition'), 400
                db.execute('INSERT INTO editions VALUES(?,?) ON CONFLICT(id) DO UPDATE SET secret_hash=excluded.secret_hash',
                           (edition, digest))
                return jsonify(ok=True)
            if action == 'approve':
                try:
                    identity = parse_request(data.get('request'))
                except ValueError:
                    return jsonify(error='invalid request'), 400
                token = data.get('token')
                if not isinstance(token, str) or not token or len(token) > 65536:
                    return jsonify(error='invalid token'), 400
                updated = db.execute('UPDATE requests SET token=? WHERE edition=? AND device=?',
                                     (token, identity['edition_id'], identity['fingerprint']))
                if not updated.rowcount:
                    return jsonify(error='missing request'), 404
                return jsonify(ok=True)
        return jsonify(error='unknown action'), 404

    return app


if __name__ == '__main__':
    from waitress import serve
    serve(create_relay(os.environ['POS_RELAY_DB'], os.environ['POS_RELAY_TOKEN']),
          host=os.environ.get('POS_RELAY_BIND', '127.0.0.1'), port=int(os.environ.get('POS_RELAY_PORT', '8090')))
