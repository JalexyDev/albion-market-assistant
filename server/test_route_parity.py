from contextlib import closing
from datetime import UTC, datetime, timedelta
from pathlib import Path
import sqlite3
import tempfile
import unittest

from api import Application, Config
from collector import SCHEMA, store_depth
from market import BUY, SELL, sql_time
from storage import SCHEMA as EXTENSIONS


NOW = datetime(2026, 12, 6, 12, tzinfo=UTC)
ITEM = 'T4_ARMOR_PLATE_SET1'
SOURCE = 'Bridgewatch'
DESTINATION = 'Martlock'


class RouteParityTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        runtime = Path(directory.name)
        self.db_path = runtime / 'market.sqlite3'
        observed = sql_time(NOW - timedelta(hours=2))
        expired = sql_time(NOW - timedelta(days=3))
        future = sql_time(NOW + timedelta(hours=1))
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executescript(SCHEMA + EXTENSIONS)
            db.execute('INSERT INTO catalog VALUES (?,?,NULL)', (ITEM, 'Item'))
            db.executemany('INSERT INTO quotes VALUES (?,?,1,?,?,?,?)', [
                (ITEM, SOURCE, SELL, observed, 99, observed),
                (ITEM, DESTINATION, BUY, observed, 175, observed),
                (ITEM, 'Black Market', BUY, observed, 220, observed),
            ])
            store_depth(db, [
                dict(item_id=ITEM, city=SOURCE, quality=1, buy=[], sell=[
                    dict(price=115, amount=4, updated_at=observed),
                    dict(price=100, amount=2, updated_at=observed),
                    dict(price=3, amount=40, updated_at=expired),
                    dict(price=5, amount=40, updated_at=future),
                ]),
                dict(item_id=ITEM, city=DESTINATION, quality=1, sell=[], buy=[
                    dict(price=151, amount=2, updated_at=observed),
                    dict(price=171, amount=1, updated_at=observed),
                    dict(price=900, amount=40, updated_at=expired),
                ]),
            ], [ITEM], observed)
        self.app = Application(Config(runtime, frozenset({'localhost'})), clock=lambda: NOW)

    def opportunities(self, **options):
        return self.app.dispatch('GET', '/v1/opportunities', options)

    def trade(self, quantity, sell_city=DESTINATION, **options):
        return self.app.dispatch('POST', '/v1/trade',
                                 dict(item=ITEM, buy_city=SOURCE, sell_city=sell_city, quantity=quantity, **options))

    def assert_route_parity(self, quantity, sell_city=DESTINATION, **options):
        response = self.opportunities(quantity=str(quantity), **options)
        route = next(row for row in response['items'] if row['sell_city'] == sell_city)
        trade = self.trade(quantity, sell_city, **options)
        for key in ('quantity', 'calculated_quantity', 'filled_quantity', 'buy_source', 'sell_source',
                    'buy_unit', 'sell_unit', 'cost', 'proceeds', 'profit', 'roi_pct', 'meets_target',
                    'depth_status', 'fees'):
            self.assertEqual(route[key], trade[key], key)
        for key in ('quantity', 'premium', 'roi_target_pct', 'buy_mode', 'sell_mode'):
            self.assertEqual(response[key], route[key], key)
        return route

    def test_default_and_weighted_fills_share_trade_values(self):
        default = next(row for row in self.opportunities()['items'] if row['sell_city'] == DESTINATION)
        self.assertEqual(default, self.assert_route_parity(1))
        self.assertEqual((default['quantity'], default['cost'], default['proceeds']), (1, 100, 157))
        self.assertEqual(default['confirmed_quantity'], 3)
        self.assertEqual((default['premium'], default['buy_mode'], default['sell_mode']), (False, 'instant', 'instant'))
        for premium, tax, proceeds, roi in ((False, 38, 435, 38.095), (True, 19, 454, 44.127)):
            with self.subTest(premium=premium):
                route = self.assert_route_parity(3, premium=str(premium).lower())
                self.assertEqual((route['confirmed_quantity'], route['calculated_quantity']), (3, 3))
                self.assertEqual((route['cost'], route['proceeds'], route['profit']), (315, proceeds, proceeds - 315))
                self.assertEqual((route['fees']['sale_tax'], route['roi_pct'], route['premium']), (tax, roi, premium))
                self.assertTrue(route['meets_target'])

    def test_partial_routes_use_matched_amount_and_keep_request_terms(self):
        route = self.assert_route_parity(5, premium='true', roi_target_pct='40')
        self.assertEqual((route['quantity'], route['confirmed_quantity'], route['calculated_quantity']), (5, 3, 3))
        self.assertEqual((route['depth_status'], route['roi_target_pct'], route['roi_pct']), ('partial', 40, 44.127))
        self.assertFalse(route['meets_target'])
        self.assertFalse(any(row['sell_city'] == DESTINATION for row in
                             self.opportunities(quantity='5', premium='false', roi_target_pct='40')['items']))

    def test_quote_fallback_uses_one_indicative_unit(self):
        for expected_buy_source in ('orderbook', 'quote'):
            with self.subTest(buy_source=expected_buy_source):
                route = self.assert_route_parity(5, 'Black Market')
                self.assertEqual((route['buy_source'], route['sell_source']), (expected_buy_source, 'quote'))
                self.assertEqual((route['calculated_quantity'], route['filled_quantity']), (1, 0))
                self.assertEqual(route['depth_status'], 'indicative')
                self.assertIsNone(route['confirmed_quantity'])
                with closing(sqlite3.connect(self.db_path)) as db, db:
                    db.execute('UPDATE depth_books SET received=? WHERE city=?',
                               (sql_time(NOW - timedelta(days=3)), SOURCE))

    def test_fresh_empty_book_side_blocks_quote_fallback(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute("UPDATE depth_books SET body=json_set(body,'$.buy',json('[]')) WHERE city=?",
                       (DESTINATION,))
        trade = self.trade(1)
        self.assertEqual((trade['sell_source'], trade['calculated_quantity']), ('orderbook', 0))
        self.assertNotIn(DESTINATION, [row['sell_city'] for row in self.opportunities()['items']])

    def test_freshness_comes_from_consumed_levels_on_both_sides(self):
        fresh_buy = sql_time(NOW - timedelta(hours=2))
        fresh_sell = sql_time(NOW - timedelta(hours=3))
        older_bid = sql_time(NOW - timedelta(days=4))
        older_offer = sql_time(NOW - timedelta(days=5))
        with closing(sqlite3.connect(self.db_path)) as db, db:
            store_depth(db, [
                dict(item_id=ITEM, city=SOURCE, quality=1, buy=[], sell=[
                    dict(price=115, amount=4, updated_at=older_offer),
                    dict(price=100, amount=2, updated_at=fresh_buy),
                ]),
                dict(item_id=ITEM, city=DESTINATION, quality=1, sell=[], buy=[
                    dict(price=151, amount=1, updated_at=fresh_sell),
                    dict(price=151, amount=1, updated_at=older_bid),
                    dict(price=171, amount=1, updated_at=fresh_sell),
                ]),
            ], [ITEM], fresh_buy)
        for quantity, calculated, observed, freshness in (
            (1, 1, fresh_sell, 'fresh'),
            (2, 2, older_bid, 'aging'),
            (3, 3, older_offer, 'aging'),
            (5, 3, older_offer, 'aging'),
        ):
            with self.subTest(quantity=quantity):
                route = self.assert_route_parity(quantity, max_price_age_days='7')
                self.assertEqual((route['calculated_quantity'], route['observed_at'], route['freshness']),
                                 (calculated, observed + 'Z', freshness))

    def test_stale_source_offers_in_a_recent_book_do_not_enter_the_route_list(self):
        expired = sql_time(NOW - timedelta(days=3))
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute("""UPDATE depth_books
                SET body=json_set(body,'$.sell',json_array(json_object('price',100,'amount',2,'updated_at',?)))
                WHERE city=?""", (expired, SOURCE))
        trade = self.trade(1)
        self.assertEqual((trade['buy_source'], trade['calculated_quantity']), ('orderbook', 0))
        self.assertEqual(self.opportunities()['items'], [])

    def test_invalid_quantity_is_rejected(self):
        for quantity in ('0', '1000001', '1.5'):
            with self.subTest(quantity=quantity), self.assertRaisesRegex(ValueError, 'quantity must be an integer'):
                self.opportunities(quantity=quantity)
