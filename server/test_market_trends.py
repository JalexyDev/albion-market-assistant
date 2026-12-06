from datetime import UTC, datetime, timedelta
import sqlite3
import unittest

from collector import SCHEMA
from market import Market, sql_time, summarize


NOW = datetime(2026, 12, 7, 12, tzinfo=UTC)
CAPE = 'T7_CAPEITEM_FW_BRIDGEWATCH'
QUOTE_ONLY = 'T4_METALBAR'
QUOTE_ONLY_CRAFTABLE = 'T4_CAPE'
CAPE_PRICES = ((2575, 1), (289999, 4), (338998, 1), (2601, 1), (330293, 10), (3015, 1))


def points(prices, start=NOW - timedelta(days=7), hours=24):
    return [dict(observed=sql_time(start + timedelta(hours=offset * hours)), price=price, volume=volume)
            for offset, (price, volume) in enumerate(prices)]


class MarketTrendTest(unittest.TestCase):
    def test_cape_movement_and_ranking_keep_reported_observations(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript(SCHEMA)
        db.executemany('INSERT INTO catalog VALUES (?,?,?)', [
            (CAPE, 'Bridgewatch cape', '[{}]'), (QUOTE_ONLY, 'Metal bar', ''),
            (QUOTE_ONLY_CRAFTABLE, 'Cape', '[{}]')])
        start = datetime(2026, 11, 30, tzinfo=UTC)
        db.executemany('INSERT INTO history VALUES (?,?,1,24,?,?,?,?)', [
            (CAPE, 'Bridgewatch', row['observed'], row['price'], row['volume'], '2026-12-06T12:38:08')
            for row in points(CAPE_PRICES, start)])
        db.executemany('INSERT INTO quotes VALUES (?,?,1,?,?,100,?)', [
            (item, 'Bridgewatch', 'sell_price_min', '2026-12-06T12:00:00', '2026-12-06T12:38:08')
            for item in (QUOTE_ONLY, QUOTE_ONLY_CRAFTABLE)])
        market = Market(db, NOW)
        window = {'from': '2026-11-30', 'to': '2026-12-07'}

        detail = market.market(dict(item=CAPE, **window))
        rank = market.rankings(window)['items'][0]
        for result in (detail, rank):
            self.assertEqual(result['change_pct'], 13.895)
            self.assertEqual(result['change_status'], 'supported')
            self.assertEqual(result['raw_change_pct'], 17.087)
            self.assertEqual(result['volume'], 18)
            self.assertAlmostEqual(result['weighted_avg'], 267228.6111111111)
        self.assertEqual([(point['avg_price'], point['volume']) for point in detail['history']], list(CAPE_PRICES))

        catalog = {item['item']: item['craftable'] for item in market.catalog({})['items']}
        self.assertIs(rank['craftable'], True)
        update_ranks = market.rankings(dict(sort='price_observation_count', **window))['items']
        activity = {item['item']: item for item in update_ranks}
        self.assertEqual({item: row['craftable'] for item, row in activity.items()}, catalog)
        self.assertIs(activity[QUOTE_ONLY]['craftable'], False)
        self.assertIs(activity[QUOTE_ONLY_CRAFTABLE]['craftable'], True)
        self.assertEqual(activity[QUOTE_ONLY]['history_point_count'], 0)

    def test_supported_decline_uses_volume_weighted_representatives(self):
        rows = points(((103, 1), (100, 8), (98, 1), (93, 2), (90, 7), (89, 1)))
        result = summarize(rows, 24, short=False)
        self.assertEqual(result['change_pct'], -10.0)
        self.assertEqual(result['change_status'], 'supported')

        rows = points(tuple((price, 1) for price in (105, 104, 103, 100, 101, 102)))
        result = summarize(rows, 24, short=False)
        self.assertEqual(result['change_pct'], -2.885)
        self.assertEqual(result['change_status'], 'supported')

    def test_single_contradictory_print_does_not_support_movement(self):
        for volume in (1, 100):
            with self.subTest(volume=volume):
                rows = points(((100, 1), (100, 1), (100, 1), (100, 1), (100, 1), (20, volume)))
                result = summarize(rows, 24, short=False)
                self.assertEqual(result['change_pct'], 0.0 if volume == 1 else None)
                self.assertEqual(result['raw_change_pct'], -80.0)
                self.assertEqual(result['movement_bucket_count'], 6)
                self.assertEqual(result['change_status'], 'supported' if volume == 1 else 'insufficient_history')

        rows = points(((20, 100), (100, 1), (100, 1), (100, 1), (100, 1), (100, 1)))
        self.assertIsNone(summarize(rows, 24, short=False)['change_pct'])

    def test_six_hour_support_and_half_volume_midpoint(self):
        rows = points(((100, 2), (120, 2), (130, 1), (160, 2)), hours=6)
        result = summarize(rows, 6, short=True)
        self.assertEqual(result['change_pct'], 45.455)
        self.assertEqual((result['early_bucket_count'], result['late_bucket_count']), (2, 2))
        sparse = summarize(rows[1:], 6, short=True)
        self.assertIsNone(sparse['change_pct'])
        self.assertEqual(sparse['change_status'], 'insufficient_history')

        rows = points(((100, 1), (100, 1), (100, 1), (160, 1)), hours=6)
        self.assertIsNone(summarize(rows, 6, short=True)['change_pct'])
