import unittest
from unittest.mock import patch

from werkzeug.security import generate_password_hash

from app import create_app
from models import Product, Sale, Table, User, db
from timed_games import GameSession, GameStation, GameTable, ensure_game_tables, upgrade_game_sessions


class TimedGameTests(unittest.TestCase):
    def setUp(self):
        self.app = create_app({'TESTING': True, 'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:'})
        self.context = self.app.app_context()
        self.context.push()
        self.client = self.app.test_client()
        product = Product(name='Tea', stock_quantity=20, selling_price=1500, purchase_price=500)
        db.session.add_all([
            User(username='games_owner', full_name='Owner', role='owner',
                 is_active=True, password_hash=generate_password_hash('games-test-password')),
            User(username='games_cash', full_name='Cashier', role='cashier',
                 is_active=True, password_hash=generate_password_hash('games-test-password')),
            Table(table_number=1),
            product,
        ])
        db.session.commit()
        self.product_id = product.id
        self.cookies = {}
        for role in ('owner', 'cash'):
            login = self.client.post('/api/auth/login', json={
                'username': f'games_{role}', 'password': 'games-test-password',
            })
            self.cookies[role] = {'Authorization': 'Bearer ' + login.json['token']}

    def tearDown(self):
        db.session.remove()
        self.context.pop()

    def post_game(self, path, body=None, role='cash'):
        return self.client.post(f'/api/sales/games/{path}', json=body, headers=self.cookies[role])

    def start(self, table_id=None, game='billiards'):
        station = self.post_game('stations', {
            'name': 'Station 1', 'game': game, 'hourly_rate': 6000,
        }, role='owner')
        self.assertEqual(station.status_code, 201, station.json)
        station_path = f"stations/{station.json['id']}/start"
        with patch('timed_games.time', return_value=1000):
            started = self.post_game(station_path, {'table_id': table_id})
        self.assertEqual(started.status_code, 201, started.json)
        self.assertEqual(self.post_game(station_path).status_code, 409)
        return started.json['session']['id']

    def stop(self, session_id, now=1061):
        with patch('timed_games.time', return_value=now):
            stopped = self.post_game(f'sessions/{session_id}/stop')
        self.assertEqual(stopped.status_code, 200, stopped.json)
        return stopped.json['session']

    def checkout(self, key, **body):
        return self.client.post('/api/sales', json=dict(checkout_key=key, **body),
                                headers=self.cookies['cash'])

    def test_clock_freezes_and_direct_payment_is_idempotent(self):
        self.assertEqual(self.post_game('stations', {}).status_code, 403)
        session = self.start(game='playstation')
        self.assertEqual(self.post_game(f'sessions/{session}/pay').status_code, 409)
        self.assertEqual(self.stop(session)['amount'], 200)
        self.assertEqual(self.stop(session, now=4500)['seconds'], 61)
        url = f'sessions/{session}/pay'
        paid = self.post_game(url)
        self.assertEqual(paid.status_code, 201, paid.json)
        self.assertEqual(paid.json['sale']['total_selling_amount'], 200)
        self.assertEqual(self.post_game(url).json['sale']['id'], paid.json['sale']['id'])
        self.assertEqual(Sale.query.count(), 1)
        self.assertIsNone(db.session.get(GameSession, session).active_station_id)

    def test_table_sessions_require_current_quote_and_settle_with_food(self):
        first = self.start(table_id=1)
        second = self.start(table_id=1)
        self.stop(first)
        body = dict(table_id=1, items=[{'product_id': self.product_id, 'quantity': 2}])
        self.assertEqual(self.checkout('no-quote', **body).status_code, 400)
        self.assertEqual(self.checkout('running', game_session_ids=[first, second], **body).status_code, 400)
        self.stop(second, now=1001)
        self.assertEqual(self.post_game(f'sessions/{first}/pay').status_code, 409)
        sale = self.checkout('with-games', game_session_ids=[first, second], **body)
        self.assertEqual(sale.status_code, 201, sale.json)
        self.assertEqual(sale.json['sale']['total_selling_amount'], 3300)
        self.assertEqual(len(sale.json['sale']['items']), 3)
        self.assertEqual(db.session.get(Product, self.product_id).stock_quantity, 18)
        self.assertEqual(self.checkout('with-games', game_session_ids=[first, second], **body).status_code, 200)
        self.assertEqual(Sale.query.count(), 1)

    def test_direct_cart_cannot_take_a_session_twice(self):
        session = self.start()
        self.stop(session)
        result = self.checkout('direct', items=[], game_session_ids=[session])
        self.assertEqual(result.status_code, 201, result.json)
        self.assertEqual(self.checkout('second', items=[], game_session_ids=[session]).status_code, 400)
        self.assertEqual(Sale.query.count(), 1)

    def test_device_carts_hold_food_and_play_time_independently(self):
        for name in ('PlayStation 1', 'PlayStation 2'):
            created = self.post_game('stations', {
                'name': name, 'game': 'playstation', 'hourly_rate': 6000,
            }, role='owner')
            self.assertEqual(created.status_code, 201, created.json)
        headers = self.cookies['cash']
        stations = self.client.get('/api/sales/games/stations', headers=headers).json['stations']
        first, second = stations
        first_table, second_table = [station['table']['id'] for station in stations]
        self.assertNotEqual(first_table, second_table)
        self.assertEqual(first['table']['game_station_id'], first['id'])
        first_order = f'/api/tables/{first_table}/order'
        second_order = f'/api/tables/{second_table}/order'
        for path, quantity in ((first_order, 2), (second_order, 1)):
            saved = self.client.post(path, headers=headers, json={
                'items': [{'product_id': self.product_id, 'quantity': quantity}],
            })
            self.assertEqual(saved.status_code, 200, saved.json)
        start = f"stations/{first['id']}/start"
        self.assertEqual(self.post_game(start, {'table_id': second_table}).status_code, 409)
        booked = self.post_game(start, {'table_id': first_table, 'duration_minutes': 60})
        self.assertEqual(booked.status_code, 201, booked.json)
        session = booked.json['session']
        first_cart = self.client.get(first_order, headers=headers).json
        self.assertEqual(first_cart['game_sessions'], [session])
        self.assertEqual(first_cart['order']['total_amount'], 3000)
        sale = self.checkout('device-account', table_id=first_table, game_session_ids=[session['id']],
                             items=[{'product_id': self.product_id, 'quantity': 2}])
        self.assertEqual(sale.status_code, 201, sale.json)
        self.assertEqual(sale.json['sale']['total_selling_amount'], 9000)
        self.assertEqual(sale.json['sale']['table_name'], first['name'])
        second_cart = self.client.get(second_order, headers=headers).json
        self.assertEqual(second_cart['order']['total_amount'], 1500)
        self.assertEqual(second_cart['game_sessions'], [])

    def test_existing_device_gets_one_table_without_moving_its_open_session(self):
        station = GameStation(name='Legacy billiards', game='billiards', hourly_rate=6000)
        db.session.add(station)
        db.session.flush()
        session = GameSession(active_station_id=station.id, station_name=station.name,
                              game=station.game, table_id=1, hourly_rate=6000, started_at=1000)
        db.session.add(session)
        db.session.commit()
        ensure_game_tables()
        ensure_game_tables()
        db.session.commit()
        mapping = GameTable.query.filter_by(station_id=station.id).one()
        self.assertEqual(mapping.table.name, station.name)
        self.assertEqual(session.table_id, 1)

    def test_linked_table_cannot_be_deleted_and_cancel_requires_permission(self):
        session = self.start(table_id=1)
        self.assertEqual(self.client.delete('/api/tables/1', headers=self.cookies['owner']).status_code, 400)
        self.assertEqual(self.post_game(f'sessions/{session}/cancel').status_code, 403)
        self.assertEqual(self.post_game(f'sessions/{session}/cancel', role='owner').status_code, 200)
        self.assertEqual(self.client.delete('/api/tables/1', headers=self.cookies['owner']).status_code, 200)
        self.assertEqual(Sale.query.count(), 0)

    def test_finished_direct_session_can_move_to_table_once(self):
        table_two = Table(table_number=2)
        db.session.add(table_two)
        db.session.commit()
        session = self.start()
        assign = f'sessions/{session}/assign-table'
        self.assertEqual(self.post_game(assign, {'table_id': 1}).status_code, 409)
        stopped = self.stop(session)
        linked = self.post_game(assign, {'table_id': 1})
        self.assertEqual(linked.status_code, 200, linked.json)
        self.assertEqual(linked.json['session']['amount'], stopped['amount'])
        self.assertEqual(self.post_game(assign, {'table_id': 1}).status_code, 200)
        self.assertEqual(self.post_game(assign, {'table_id': table_two.id}).status_code, 409)
        self.assertEqual(self.checkout('wrong-cart', game_session_ids=[session]).status_code, 400)
        self.assertEqual(self.checkout('table-cart', table_id=1, game_session_ids=[session]).status_code, 201)
        self.assertEqual(self.post_game(assign, {'table_id': 1}).status_code, 409)

    def test_record_duration_enters_the_table_cart_already_stopped(self):
        station = self.post_game('stations', {
            'name': 'Station 2', 'game': 'playstation', 'hourly_rate': 5000,
        }, role='owner').json['id']
        start = f'stations/{station}/start'
        for minutes in (0, 1441, 1.5, True):
            self.assertEqual(self.post_game(start, {'table_id': 1, 'duration_minutes': minutes}).status_code, 400)
        result = self.post_game(start, {'table_id': 1, 'duration_minutes': 90})
        self.assertEqual(result.status_code, 201, result.json)
        game = result.json['session']
        self.assertFalse(game['running'])
        self.assertEqual((game['seconds'], game['amount']), (5400, 7500))
        order = self.client.get('/api/tables/1/order', headers=self.cookies['cash'])
        self.assertEqual(order.json['game_sessions'], [game])
        self.assertEqual(self.checkout('recorded', table_id=1, game_session_ids=[game['id']]).status_code, 201)

    def test_completed_duration_can_be_recorded_for_direct_sale(self):
        station = self.post_game('stations', {
            'name': 'Station 3', 'game': 'billiards', 'hourly_rate': 6000,
        }, role='owner').json['id']
        result = self.post_game(f'stations/{station}/start', {'duration_minutes': 20})
        self.assertEqual(result.status_code, 201, result.json)
        game = result.json['session']
        self.assertIsNone(game['table_id'])
        self.assertFalse(game['running'])
        self.assertEqual(game['amount'], 2000)
        self.assertEqual(Sale.query.count(), 0)
        self.assertEqual(self.checkout('duration-direct', game_session_ids=[game['id']]).status_code, 201)

    def test_timed_limit_counts_down_and_keeps_the_session_open_for_manual_stop(self):
        station = self.post_game('stations', {
            'name': 'Timed PlayStation', 'game': 'playstation', 'hourly_rate': 6000,
        }, role='owner').json['id']
        start = f'stations/{station}/start'
        for limit in (0, 1441, 1.5, True):
            self.assertEqual(self.post_game(start, {'limit_minutes': limit}).status_code, 400)
        self.assertEqual(self.post_game(start, {'duration_minutes': 60, 'limit_minutes': 60}).status_code, 400)
        with patch('timed_games.time', return_value=1000):
            result = self.post_game(start, {'table_id': 1, 'limit_minutes': 60})
        self.assertEqual(result.status_code, 201, result.json)
        game = result.json['session']
        self.assertEqual(game['remaining_seconds'], 3600)
        for now, remaining in ((4599, 1), (4600, 0), (4660, 0)):
            with patch('timed_games.time', return_value=now):
                response = self.client.get('/api/sales/games/stations', headers=self.cookies['cash'])
                game = response.json['stations'][0]['session']
            self.assertTrue(game['running'])
            self.assertEqual(game['remaining_seconds'], remaining)
        stopped = self.stop(game['id'], now=4660)
        self.assertFalse(stopped['running'])
        self.assertEqual(stopped['amount'], 6100)

    def test_game_notification_is_read_per_cashier_and_keeps_its_destination_after_payment(self):
        station = self.post_game('stations', {
            'name': 'Timed device', 'game': 'playstation', 'hourly_rate': 6000,
        }, role='owner').json['id']
        feed = '/api/sales/games/notifications'
        with patch('timed_games.time', return_value=1000):
            result = self.post_game(f'stations/{station}/start', {'limit_minutes': 1})
            session_id = result.json['session']['id']
            read = f'{feed}/{session_id}/read'
            self.assertEqual(self.client.get(feed, headers=self.cookies['cash']).json['notifications'], [])
            self.assertEqual(self.client.post(read, headers=self.cookies['cash']).status_code, 404)
        self.stop(session_id, now=1060)
        self.assertEqual(self.post_game(f'sessions/{session_id}/pay').status_code, 201)
        for role in ('cash', 'owner'):
            notification, = self.client.get(feed, headers=self.cookies[role]).json['notifications']
            self.assertEqual(notification['station_id'], station)
            self.assertEqual(notification['timestamp'], 1060)
            self.assertFalse(notification['read'])
        for _ in range(2):
            self.assertEqual(self.client.post(read, headers=self.cookies['cash']).status_code, 200)
        self.assertTrue(self.client.get(feed, headers=self.cookies['cash']).json['notifications'][0]['read'])
        self.assertFalse(self.client.get(feed, headers=self.cookies['owner']).json['notifications'][0]['read'])

    def test_paused_clock_holds_station_without_billing_and_finish_releases_it(self):
        station = self.post_game('stations', {
            'name': 'PlayStation', 'game': 'playstation', 'hourly_rate': 6000,
        }, role='owner').json['id']
        start = f'stations/{station}/start'
        with patch('timed_games.time', return_value=1000):
            first = self.post_game(start, {'table_id': 1, 'limit_minutes': 1}).json['session']['id']
        path = f'sessions/{first}'
        with patch('timed_games.time', return_value=1030):
            paused = self.post_game(f'{path}/pause').json['session']
        self.assertTrue(paused['paused'])
        self.assertEqual((paused['seconds'], paused['remaining_seconds']), (30, 30))
        self.assertEqual(self.post_game(start, {'table_id': 1}).status_code, 409)
        self.assertEqual(self.checkout('paused', table_id=1, game_session_ids=[first]).status_code, 400)
        with patch('timed_games.time', return_value=1130):
            resumed = self.post_game(f'{path}/resume').json['session']
        self.assertTrue(resumed['running'])
        self.assertEqual(resumed['remaining_seconds'], 30)
        stopped = self.stop(first, now=1160)
        self.assertEqual((stopped['seconds'], stopped['amount']), (60, 100))
        second = self.post_game(start, {'table_id': 1, 'duration_minutes': 15}).json['session']['id']
        third = self.post_game(start, {'table_id': 1, 'duration_minutes': 20}).json['session']['id']
        edited = self.post_game(f'{path}/edit', {'duration_minutes': 10}).json['session']
        self.assertEqual((edited['seconds'], edited['minutes'], edited['amount']), (60, 10, 1000))
        self.assertEqual(self.post_game(f'sessions/{third}/cancel').status_code, 200)
        device, = self.client.get('/api/sales/games/stations', headers=self.cookies['cash']).json['stations']
        self.assertIsNone(device['session'])
        self.assertEqual([row['id'] for row in device['finished_sessions']], [first, second])
        order = self.client.get('/api/tables/1/order', headers=self.cookies['cash']).json
        self.assertEqual([row['id'] for row in order['game_sessions']], [first, second])
        stale = self.checkout('stale-game', table_id=1, game_session_ids=[first, second],
                              game_session_minutes={str(first): 1, str(second): 15})
        self.assertEqual(stale.status_code, 400)
        sale = self.checkout('two-games', table_id=1, game_session_ids=[first, second],
                             game_session_minutes={str(first): 10, str(second): 15})
        self.assertEqual(sale.status_code, 201, sale.json)
        self.assertEqual(sale.json['sale']['total_selling_amount'], 2500)

    def test_upgrade_releases_a_finished_legacy_session_without_reviving_cancelled_ones(self):
        session_id = self.start(table_id=1)
        db.session.execute(db.text(
            'UPDATE game_sessions SET state=NULL, stopped_at=1060 WHERE id=:id'
        ), {'id': session_id})
        db.session.execute(db.text("""
            INSERT INTO game_sessions (station_name, game, hourly_rate, started_at, stopped_at, table_id)
            VALUES ('Cancelled', 'billiards', 6000, 1000, 1060, 1)
        """))
        db.session.commit()
        upgrade_game_sessions()
        upgrade_game_sessions()
        rows = GameSession.query.order_by(GameSession.id).all()
        self.assertEqual([game.state for game in rows], ['finished', 'cancelled'])
        self.assertIsNone(rows[0].active_station_id)
        self.assertIsNotNone(rows[0].station_id)
