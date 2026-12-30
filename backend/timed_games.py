"""Server-clock sessions for PlayStation and billiard stations."""
from time import time

from flask import g, jsonify, request
from sqlalchemy.exc import IntegrityError, OperationalError

from models import Sale, SaleItem, Table, db
from role_access import has_permission
from security import failure
from system_settings import get_settings


GAME_LABELS = {'playstation': 'بليستيشن', 'billiards': 'بليارد'}


class GameStation(db.Model):
    __tablename__ = 'game_stations'

    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(50), nullable=False)
    game = db.Column(db.String(20), nullable=False)
    hourly_rate = db.Column(db.Integer, nullable=False)


class GameTable(db.Model):
    __tablename__ = 'game_tables'

    station_id = db.Column(db.Integer, db.ForeignKey('game_stations.id'), primary_key=True)
    table_id = db.Column(db.Integer, db.ForeignKey('tables.id'), nullable=False, unique=True)
    table = db.relationship(Table)


class GameSession(db.Model):
    __tablename__ = 'game_sessions'

    id = db.Column(db.Integer, primary_key=True)
    station_id = db.Column(db.Integer)
    active_station_id = db.Column(db.Integer, db.ForeignKey('game_stations.id'), unique=True)
    station_name = db.Column(db.String(50), nullable=False)
    game = db.Column(db.String(20), nullable=False)
    hourly_rate = db.Column(db.Integer, nullable=False)
    started_at = db.Column(db.BigInteger, nullable=False)
    stopped_at = db.Column(db.BigInteger)
    limit_minutes = db.Column(db.Integer)
    sale_id = db.Column(db.Integer, db.ForeignKey('sales.id'))
    table_id = db.Column(db.Integer, index=True)

    def bill(self, now):
        end = self.stopped_at if self.stopped_at is not None else now
        elapsed = max(0, end - self.started_at)
        minutes = max(1, (elapsed + 59) // 60)
        return elapsed, minutes, (self.hourly_rate * minutes + 30) // 60

    def payload(self, now):
        seconds, minutes, amount = self.bill(now)
        remaining = max(0, self.limit_minutes * 60 - seconds) if self.limit_minutes is not None else None
        return dict(id=self.id, name=self.station_name, game=self.game, table_id=self.table_id,
                    hourly_rate=self.hourly_rate, seconds=seconds, minutes=minutes,
                    amount=amount, running=self.stopped_at is None,
                    remaining_seconds=remaining)


class GameNotificationRead(db.Model):
    __tablename__ = 'game_notification_reads'

    session_id = db.Column(db.Integer, db.ForeignKey('game_sessions.id'), primary_key=True)
    user_id = db.Column(db.Integer, db.ForeignKey('users.id'), primary_key=True)


def _expired_game_sessions(now):
    deadline = GameSession.started_at + GameSession.limit_minutes * 60
    return GameSession.query.filter(
        GameSession.limit_minutes.is_not(None),
        deadline <= db.func.coalesce(GameSession.stopped_at, now),
    )


def active_table_games(table_id):
    return GameSession.query.filter(GameSession.table_id == table_id,
                                   GameSession.active_station_id.is_not(None))


def add_game_line(sale, session):
    _, minutes, amount = session.bill(int(time()))
    db.session.add(SaleItem(sale_id=sale.id, is_weight=False, quantity=1,
                            product_name=f'{GAME_LABELS[session.game]} - {session.station_name} • {minutes} دقيقة',
                            unit_purchase_price=0, unit_selling_price=amount, discount=0,
                            total_price=amount, profit=amount))
    session.sale_id = sale.id
    session.station_id = session.station_id or session.active_station_id
    session.active_station_id = None


def lock_game_table(table_id):
    db.session.execute(db.update(Table).where(Table.id == table_id).values(id=Table.id))
    return db.session.get(Table, table_id, with_for_update=True)


def _validate_target_table(table_id):
    if type(table_id) is not int or table_id < 1:
        return failure('الطاولة غير صالحة.', 400)
    if not has_permission('tables.edit') or not get_settings()['tabs']['tables']:
        return failure('لا تملك صلاحية ربط الجلسة بطاولة.', 403)
    if not lock_game_table(table_id):
        return failure('الطاولة غير موجودة.', 404)
    return None


def _station_values():
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        raise ValueError('أدخل بيانات محطة اللعب.')
    name = body.get('name')
    game = body.get('game')
    rate = body.get('hourly_rate')
    if not isinstance(name, str) or not 1 <= len(name.strip()) <= 50:
        raise ValueError('اسم المحطة لازم يكون بين حرف واحد و50 حرفاً.')
    if not isinstance(game, str) or game not in GAME_LABELS:
        raise ValueError('اختر بليستيشن أو بليارد.')
    if type(rate) is not int or not 60 <= rate <= 100_000_000:
        raise ValueError('أدخل سعراً صحيحاً للساعة بين 60 و100,000,000 دينار.')
    return dict(name=name.strip(), game=game, hourly_rate=rate)


def _lock_station(station_id):
    db.session.execute(db.update(GameStation).where(GameStation.id == station_id)
                       .values(id=GameStation.id))
    return db.session.get(GameStation, station_id, with_for_update=True)


def _create_station_table(station):
    # Device accounts use the same cart model without taking restaurant numbers.
    table = Table(table_number=-station.id, name=station.name)
    account = GameTable(station_id=station.id, table=table)
    db.session.add(account)
    return account


def ensure_game_tables():
    missing = (db.session.query(GameStation.id).outerjoin(GameTable)
               .filter(GameTable.station_id.is_(None)).order_by(GameStation.id).all())
    for station_id, in missing:
        station = _lock_station(station_id)
        if station and not db.session.get(GameTable, station_id, with_for_update=True):
            _create_station_table(station)


def _session_for_update(session_id):
    # Lock by station before reloading the session, matching edits and starts.
    session = db.session.get(GameSession, session_id)
    if session and session.active_station_id:
        if session.table_id is not None:
            lock_game_table(session.table_id)
        _lock_station(session.active_station_id)
        db.session.refresh(session, with_for_update=True)
    return session


def install_timed_games(app):
    @app.get('/api/sales/games/notifications')
    def game_notifications():
        sessions = _expired_game_sessions(int(time())).outerjoin(
            GameNotificationRead,
            db.and_(GameNotificationRead.session_id == GameSession.id,
                    GameNotificationRead.user_id == g.current_user.id),
        ).add_columns(GameNotificationRead.user_id).order_by(
            (GameSession.started_at + GameSession.limit_minutes * 60).desc(),
            GameSession.id.desc(),
        ).all()
        return jsonify(notifications=[
            dict(id=session.id, type='game_time_expired', station_name=session.station_name,
                 station_id=session.station_id or session.active_station_id,
                 timestamp=session.started_at + session.limit_minutes * 60,
                 read=reader is not None)
            for session, reader in sessions
        ])

    @app.post('/api/sales/games/notifications/<int:session_id>/read')
    def read_game_notification(session_id):
        if _expired_game_sessions(int(time())).filter_by(id=session_id).first() is None:
            return failure('الإشعار غير موجود.', 404)
        key = (session_id, g.current_user.id)
        if db.session.get(GameNotificationRead, key) is None:
            try:
                db.session.add(GameNotificationRead(session_id=key[0], user_id=key[1]))
                db.session.commit()
            except IntegrityError:
                db.session.rollback()
                if db.session.get(GameNotificationRead, key) is None:
                    raise
        return jsonify(status='success')

    @app.get('/api/sales/games/stations')
    def game_stations():
        now = int(time())
        rows = (db.session.query(GameStation, GameSession, Table).select_from(GameStation)
                .join(GameTable, GameTable.station_id == GameStation.id)
                .join(Table, Table.id == GameTable.table_id)
                .outerjoin(GameSession, GameSession.active_station_id == GameStation.id)
                .order_by(GameStation.game, GameStation.id).all())
        return jsonify(stations=[
            dict(id=station.id, name=station.name, game=station.game,
                 hourly_rate=station.hourly_rate, session=session.payload(now) if session else None,
                 table=dict(table.to_dict(), game_station_id=station.id))
            for station, session, table in rows
        ])

    @app.post('/api/sales/games/stations')
    @app.put('/api/sales/games/stations/<int:station_id>')
    def save_game_station(station_id=None):
        try:
            values = _station_values()
            if station_id is None:
                station = GameStation(**values)
                db.session.add(station)
                db.session.flush()
                _create_station_table(station)
            else:
                account = db.session.get(GameTable, station_id)
                table = lock_game_table(account.table_id) if account else None
                station = _lock_station(station_id)
                if not station:
                    return failure('المحطة غير موجودة.', 404)
                if GameSession.query.filter_by(active_station_id=station_id).with_for_update().first():
                    return failure('سدّد أو ألغِ الجلسة قبل تعديل المحطة.', 409)
                station.name = values['name']
                station.game = values['game']
                station.hourly_rate = values['hourly_rate']
                if table:
                    table.name = station.name
            db.session.commit()
            return jsonify(id=station.id), 201 if station_id is None else 200
        except ValueError as error:
            return failure(str(error), 400)
        except (IntegrityError, OperationalError):
            db.session.rollback()
            return failure('تغيّرت المحطة على جهاز آخر. حدّث وأعد المحاولة.', 409)

    @app.post('/api/sales/games/stations/<int:station_id>/start')
    def start_game_session(station_id):
        try:
            body = request.get_json(silent=True)
            if body is not None and not isinstance(body, dict):
                return failure('طلب بدء الجلسة غير صالح.', 400)
            table_id = (body or {}).get('table_id')
            minutes = (body or {}).get('duration_minutes')
            limit_minutes = (body or {}).get('limit_minutes')
            if minutes is not None and (type(minutes) is not int or not 1 <= minutes <= 1440):
                return failure('أدخل مدة صحيحة من دقيقة إلى 24 ساعة.', 400)
            if limit_minutes is not None and (
                    type(limit_minutes) is not int or not 1 <= limit_minutes <= 1440 or minutes is not None):
                return failure('حدد وقتاً للعداد من دقيقة إلى 24 ساعة أو سجّل مدة لعب مباشرة.', 400)
            if table_id is not None:
                error = _validate_target_table(table_id)
                if error:
                    return error
                account = GameTable.query.filter_by(table_id=table_id).first()
                if account and account.station_id != station_id:
                    return failure('هذا الحساب خاص بجهاز لعب آخر.', 409)
            station = _lock_station(station_id)
            if not station:
                return failure('المحطة غير موجودة.', 404)
            now = int(time())
            session = GameSession(station_id=station.id, active_station_id=station.id,
                                  station_name=station.name,
                                  game=station.game, hourly_rate=station.hourly_rate,
                                  started_at=now - minutes * 60 if minutes is not None else now,
                                  stopped_at=now if minutes is not None else None,
                                  limit_minutes=limit_minutes,
                                  table_id=table_id)
            db.session.add(session)
            db.session.commit()
            return jsonify(session=session.payload(now)), 201
        except (IntegrityError, OperationalError):
            db.session.rollback()
            return failure('المحطة مشغولة أو تغيّرت على جهاز آخر. حدّث القائمة.', 409)

    @app.post('/api/sales/games/sessions/<int:session_id>/assign-table')
    def assign_game_table(session_id):
        body = request.get_json(silent=True)
        table_id = body.get('table_id') if isinstance(body, dict) else None
        try:
            error = _validate_target_table(table_id)
            if error:
                return error
            session = db.session.get(GameSession, session_id, with_for_update=True)
            if not session:
                return failure('الجلسة غير موجودة.', 404)
            if session.active_station_id is None or session.stopped_at is None:
                return failure('اربط جلسة منتهية وبانتظار الدفع.', 409)
            account = GameTable.query.filter_by(table_id=table_id).first()
            if account and account.station_id != session.active_station_id:
                return failure('هذا الحساب خاص بجهاز لعب آخر.', 409)
            if session.table_id is not None and session.table_id != table_id:
                return failure('الجلسة مرتبطة بطاولة ثانية.', 409)
            session.table_id = table_id
            db.session.commit()
            return jsonify(session=session.payload(int(time())))
        except OperationalError:
            db.session.rollback()
            return failure('تغيّرت الجلسة على جهاز آخر. حدّث القائمة.', 409)

    @app.post('/api/sales/games/sessions/<int:session_id>/<action>')
    def change_game_session(session_id, action):
        if action not in {'stop', 'pay', 'cancel'}:
            return failure('العملية غير معروفة.', 404)
        if action == 'cancel' and not has_permission('games.manage'):
            return failure('ليس لديك صلاحية لإلغاء الجلسة.', 403)
        try:
            session = _session_for_update(session_id)
            if not session:
                return failure('الجلسة غير موجودة.', 404)
            if action == 'pay' and session.sale_id:
                sale = db.session.get(Sale, session.sale_id, with_for_update=True)
                if sale.cashier_id == g.current_user.id or has_permission('sales.view_all'):
                    return jsonify(sale=sale.to_dict(), already_paid=True)
            if session.active_station_id is None:
                return failure('هذه الجلسة مغلقة.', 409)
            now = int(time())
            if action == 'stop':
                if session.stopped_at is None:
                    session.stopped_at = now
                    db.session.commit()
                return jsonify(session=session.payload(now))
            if action == 'cancel':
                session.stopped_at = session.stopped_at or now
                session.station_id = session.station_id or session.active_station_id
                session.active_station_id = None
                db.session.commit()
                return jsonify(status='success')
            if session.stopped_at is None:
                return failure('أوقف المؤقّت قبل تسديد الجلسة.', 409)
            if session.table_id is not None:
                return failure('سدّد هذه الجلسة من حساب الطاولة المرتبطة.', 409)
            _, _, amount = session.bill(now)
            cashier = g.current_user
            sale = Sale(checkout_key=f'game-session:{session.id}', order_type='game',
                        table_name=session.station_name, cashier_id=cashier.id,
                        cashier_name=cashier.full_name, payment_method='نقداً',
                        total_purchase_cost=0, total_selling_amount=amount, total_discount=0,
                        net_profit=amount)
            db.session.add(sale)
            db.session.flush()
            add_game_line(sale, session)
            db.session.commit()
            return jsonify(sale=sale.to_dict()), 201
        except (IntegrityError, OperationalError):
            db.session.rollback()
            return failure('تغيّرت الجلسة على جهاز آخر. حدّث القائمة.', 409)
