"""Unit tests for live database replication and shadow DB sync."""
import unittest
import json
from unittest.mock import patch, MagicMock
from app import create_app
from models import db, Product, Table, User
from db_replication import apply_snapshot_locally, BackgroundReplicationWorker


class DatabaseReplicationTestCase(unittest.TestCase):
    def setUp(self):
        self.group_id = 'group_sync_test_888'
        self.server_app = create_app({
            'TESTING': True,
            'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:',
            'LICENSE_REQUIRED': False,
            'TOPOLOGY': {'mode': 'server', 'group_id': self.group_id}
        })
        self.client = self.server_app.test_client()

        with self.server_app.app_context():
            p = Product(name='قهوة تركية', selling_price=2500, purchase_price=1000, stock_quantity=50)
            t = Table(table_number=5, name='طاولة العائلات', is_active=True)
            db.session.add_all([p, t])
            db.session.commit()

    def test_snapshot_endpoint_returns_data_with_valid_group(self):
        """Server returns entities in snapshot when X-POS-Group-ID is valid."""
        res = self.client.get('/api/sync/snapshot', headers={'X-POS-Group-ID': self.group_id})
        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        self.assertEqual(data.get('status'), 'success')
        self.assertTrue(len(data.get('products')) >= 1)
        self.assertTrue(len(data.get('tables')) >= 1)

    def test_snapshot_blocked_for_unauthorized_group(self):
        """Server rejects snapshot request if group_id does not match."""
        res = self.client.get('/api/sync/snapshot', headers={'X-POS-Group-ID': 'wrong_group'})
        self.assertEqual(res.status_code, 403)

    def test_apply_snapshot_locally_updates_sqlite_database(self):
        """Terminal node applies snapshot and mirrors products and tables into local DB."""
        terminal_app = create_app({
            'TESTING': True,
            'SQLALCHEMY_DATABASE_URI': 'sqlite:///:memory:',
            'LICENSE_REQUIRED': False,
            'TOPOLOGY': {'mode': 'terminal', 'group_id': self.group_id}
        })

        snapshot_data = {
            'products': [{'id': 101, 'name': 'عصير برتقال طبيعي', 'selling_price': 3000, 'purchase_price': 1500, 'stock_quantity': 20}],
            'tables': [{'id': 12, 'table_number': 12, 'name': 'طاولة VIP', 'is_active': False}]
        }

        success = apply_snapshot_locally(terminal_app, snapshot_data)
        self.assertTrue(success)

        with terminal_app.app_context():
            prod = db.session.get(Product, 101)
            self.assertIsNotNone(prod)
            self.assertEqual(prod.name, 'عصير برتقال طبيعي')
            self.assertEqual(prod.stock_quantity, 20)

            tbl = db.session.get(Table, 12)
            self.assertIsNotNone(tbl)
            self.assertEqual(tbl.name, 'طاولة VIP')


if __name__ == '__main__':
    unittest.main()
