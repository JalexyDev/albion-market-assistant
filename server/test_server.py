import concurrent.futures
from contextlib import closing
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from email.message import Message
import http.client
from io import BytesIO
import json
from pathlib import Path
import sqlite3
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError
from urllib.parse import urlencode

from api import Application, Config, create_server
from collector import SCHEMA, collect, collect_intraday, expire, import_catalog, store_depth
from forecast import revisions
from market import CITIES, Market, market_connection, sql_time
from storage import CATALOG_VERSION, SCHEMA as EXTENSIONS

NOW = datetime(2026, 12, 6, 12, tzinfo=UTC)
ITEM = 'T4_ARMOR_PLATE_SET1'
MATERIAL = 'T4_METALBAR_LEVEL1@1'
DUMP_ID = 'T4_METALBAR_LEVEL1'
TOKEN = 'test-token-with-24-characters'


def stamp(days):
    return sql_time(NOW + timedelta(days=days))


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)
        self.db_path = self.path / 'market.sqlite3'
        recipe = [{'@amountcrafted': '2', '@silver': '5', '@craftingfocus': '300',
                   'craftresource': {'@uniquename': MATERIAL, '@count': '4', '@maxreturnamount': '1'}}]
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executescript(SCHEMA + EXTENSIONS)
            db.executemany('INSERT INTO catalog VALUES (?,?,?)',
                           [(ITEM, 'Стальные доспехи', json.dumps(recipe)), (MATERIAL, 'Необычный слиток', None)])
            db.execute('INSERT INTO item_aliases VALUES (?,?)', (DUMP_ID, MATERIAL))
            db.execute('INSERT INTO craft_categories VALUES (?,?)', (ITEM, 'plate_armor'))
            db.executemany('INSERT INTO quotes VALUES (?,?,1,?,?,?,?)', [
                (ITEM, 'Bridgewatch', 'sell_price_min', stamp(-100), 10, stamp(-100)),
                (ITEM, 'Bridgewatch', 'sell_price_min', stamp(-99), 11, stamp(-99)),
                (ITEM, 'Bridgewatch', 'sell_price_min', stamp(-0.2), 100, stamp(-0.1)),
                (ITEM, 'Martlock', 'buy_price_max', stamp(-0.2), 170, stamp(-0.1)),
                (ITEM, 'Black Market', 'buy_price_max', stamp(-0.2), 200, stamp(-0.1)),
            ])
            for age in range(45, 0, -1):
                db.execute('INSERT INTO history VALUES (?,?,1,24,?,?,?,?)',
                           (ITEM, 'Bridgewatch', stamp(-age), 100 + age, 100, stamp(1 - age)))
            store_depth(db, [
                dict(item_id=ITEM,city='Bridgewatch',quality=1,buy=[],sell=[
                    dict(price=100, amount=2, updated_at=stamp(-0.2)),
                    dict(price=110, amount=4, updated_at=stamp(-0.2))]),
                dict(item_id=ITEM,city='Martlock',quality=1,sell=[],buy=[
                    dict(price=170, amount=1, updated_at=stamp(-0.2)),
                    dict(price=150, amount=2, updated_at=stamp(-0.2))]),
            ], [ITEM], stamp(-0.1))
        self.app = Application(Config(self.path, frozenset({'localhost'}), token=TOKEN), clock=lambda: NOW)

    def get(self, resource, **data):
        return self.app.dispatch('GET', '/v1/' + resource, data)

    def send(self, resource, **data):
        return self.app.dispatch('POST', '/v1/' + resource, data)

    def test_catalog_alias_and_anchor(self):
        item = self.get('catalog', q='НЕОБЫЧНЫЙ', tier=4, enchantment=1)['items'][0]
        self.assertEqual(item['item'], MATERIAL)
        self.assertEqual(self.get('catalog', craftable=True, limit=1)['items'][0]['item'], ITEM)
        aliased = self.get('market', item=DUMP_ID, city='Bridgewatch')
        self.assertEqual(aliased['item'], MATERIAL)
        with closing(sqlite3.connect(self.db_path)) as db, db:
            expire(db, NOW)
            self.assertEqual(db.execute('SELECT COUNT(*) FROM quotes').fetchone()[0], 4)
        data = self.get('market', item=ITEM, city='Bridgewatch', **{'from': '2026-12-01', 'to': '2026-12-06'})
        self.assertEqual(data['anchor'][0]['price'], 11)
        self.assertEqual(len(data['history']), 5)
        self.assertEqual(data['quotes'][0]['freshness'], 'fresh')
        self.assertEqual(len(self.get('rankings', city='Bridgewatch')['items']), 1)

    def test_catalog_families_search_all_tier_names_and_keep_matching_variants(self):
        enchanted = ITEM + '@1'
        expert = ITEM.replace('T4_', 'T5_')
        other = 'T4_ARMOR_LEATHER_SET1'
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO catalog VALUES (?,?,NULL)', [
                (enchanted, 'Стальные доспехи'), (expert, 'Доспехи эксперта'),
                (other, 'Стальные доспехи')])
            db.execute('INSERT INTO quotes VALUES (?,?,5,?,?,?,?)',
                       (expert, 'Bridgewatch', 'sell_price_min', stamp(-1), 120, stamp(0)))
        result = self.get('catalog', grouped=True, q='стальные', limit=1)
        self.assertEqual(result['total'], 2)
        exact, = self.get('catalog', grouped=True, q=enchanted)['items']
        self.assertEqual(exact['item'], enchanted)
        self.assertEqual([row['item'] for row in exact['variants']], [ITEM, enchanted, expert])
        filtered, = self.get('catalog', grouped=True, q='стальные', tier=5, quality=5)['items']
        self.assertEqual(filtered['item'], expert)
        self.assertEqual([row['item'] for row in filtered['variants']], [expert])
        self.assertEqual(self.get('catalog', q='стальные', tier=5)['total'], 0)

    def test_category_exclusions_and_quality_groups_apply_before_ranking_limit(self):
        enchanted = ITEM + '@1'
        rock = 'T4_ROCK'
        artefact = 'T4_ARTEFACT'
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT OR IGNORE INTO catalog VALUES (?,?,NULL)', [
                (enchanted, 'Стальные доспехи'), (rock, 'Камень'), (artefact, 'Артефакт')])
            db.executemany('INSERT INTO catalog_meta VALUES (?,4,?,?)', [
                (ITEM, 0, 'armors'), (enchanted, 1, 'armors'),
                (rock, 0, 'crafting'), (artefact, 0, 'artefacts')])
            db.executemany('INSERT INTO history VALUES (?,?,?,24,?,100,?,?)', [
                (item, 'Bridgewatch', grade, stamp(-1), volume, stamp(0))
                for item, grade, volume in [(ITEM, 5, 900), (enchanted, 5, 800),
                                            (rock, 1, 9000), (artefact, 1, 8000)]])
        self.assertNotIn('stone', self.get('status')['categories'])
        self.assertEqual(self.get('catalog', category='crafting')['total'], 1)
        results = self.get('rankings', sort='volume', quality=0, exclude_categories='crafting,artefacts',
                           limit=2, **{'from': stamp(-2), 'to': stamp(0)})['items']
        self.assertEqual([(row['item'], row['tier'], row['enchantment']) for row in results],
                         [(ITEM, 4, 0), (enchanted, 4, 1)])
        self.assertEqual([(row['quality'], row['volume']) for row in results[0]['variants']],
                         [(1, 200), (5, 900)])
        self.assertTrue(self.get('opportunities', category='armors')['items'])
        self.assertEqual(self.get('opportunities', category='armors', exclude_categories='armors')['items'], [])

    def test_game_categories_expose_tools_and_loot_without_hiding_gathered_stone(self):
        items = [
            ('T4_2H_TOOL_PICK', 'Кирка', 'gathering', 'ore', 'picks'),
            ('T4_HEAD_GATHERER_ORE', 'Шапка шахтёра', 'gathering', 'ore', 'gathering_head'),
            ('T4_ROCK', 'Камень', 'crafting', 'resources', 'rock'),
            ('T4_STONEBLOCK', 'Блок', 'crafting', 'refinedresources', 'stoneblock'),
            ('T4_RUNE', 'Руна', 'artefacts', 'fragments', 'runes'),
            ('T6_SHARD_RANDOM_DUNGEON_ELITE_DRAGON_TOKEN', 'Фрагмент путевого камня',
             'other', 'maps', 'randomdungeons_fragments'),
        ]
        source = [{'@uniquename': item, '@shopcategory': root, '@shopsubcategory1': branch,
                   '@shopsubcategory2': leaf} for item, _, root, branch, leaf in items]
        (self.path / 'items.json').write_text(json.dumps({'items': {'equipmentitem': source}}), encoding='utf-8')
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO catalog VALUES (?,?,NULL)', [(item, name) for item, name, *_ in items])
            db.executemany('INSERT INTO catalog_meta VALUES (?,4,0,?)', [(item, root) for item, _, root, *_ in items])
        self.app = Application(self.app.config, clock=lambda: NOW)
        categories = self.get('status')['categories']
        self.assertIn('tools', categories)
        self.assertIn('other/maps/randomdungeons_fragments', categories)
        self.assertNotIn('stone', categories)
        tools = self.get('catalog', category='tools')['items']
        self.assertEqual([row['item'] for row in tools], ['T4_2H_TOOL_PICK'])
        gathering = self.get('catalog', category='gathering', exclude_categories='tools')['items']
        self.assertEqual([row['item'] for row in gathering], ['T4_HEAD_GATHERER_ORE'])
        filtered = self.get('catalog', exclude_categories='other/maps/randomdungeons_fragments,artefacts/fragments')
        self.assertTrue({'T4_ROCK', 'T4_STONEBLOCK'} <= {row['item'] for row in filtered['items']})
        self.assertTrue({items[4][0], items[5][0]}.isdisjoint(row['item'] for row in filtered['items']))

    def test_watch_all_markets_and_qualities_expands_without_duplicates(self):
        payload = dict(item=ITEM, city='*', quality=0, quantity=1)
        result = self.send('price-watches', **payload)
        self.assertEqual(result['count'], len(CITIES) * 5)
        self.assertEqual(self.send('price-watches', **payload), result)
        rows = self.get('price-watches')['watches']
        self.assertEqual({(row['city'], row['quality']) for row in rows},
                         {(city, quality) for city in CITIES for quality in range(1, 6)})
        by_scope = {(row['city'], row['quality']): row for row in rows}
        self.assertEqual(by_scope['Martlock', 1]['proceeds'], 156)
        self.assertIsNone(by_scope['Caerleon', 1]['proceeds'])
        self.assertIsNone(by_scope['Black Market', 1]['proceeds'])
        self.send('price-watches', item=MATERIAL, city='Martlock', quality=1, quantity=1)
        self.assertEqual(self.send('price-watches/remove', item=ITEM)['count'], len(rows))
        self.assertEqual([row['item'] for row in self.get('price-watches')['watches']], [MATERIAL])

    def test_frequent_collection_scans_market_rotates_history_and_honors_reset(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO catalog VALUES (?,?,NULL)',
                           ((f'TEST_{index:03}', '',) for index in range(40)))
            db.execute("INSERT INTO collector_state VALUES ('catalog_version',?)", (CATALOG_VERSION,))
        with closing(sqlite3.connect(self.db_path)) as db, patch('collector.time.sleep'), \
                patch('collector.fetch', side_effect=lambda path, _, **kwargs: (
                    {'ConfirmedAt': 'current'} if path == 'festivities' else [], 1)) as source:
            history_batches = []
            for _ in range(2):
                source.reset_mock()
                collect(db, self.path, 0, frequent=True)
                paths = [call.args[0] for call in source.call_args_list]
                self.assertEqual(sum(path.startswith('prices/') for path in paths), 2)
                self.assertEqual(sum(path.startswith('orderbook/') for path in paths), 2)
                history_batches.append([call.args[0] for call in source.call_args_list
                                        if (call.args[1] or {}).get('time-scale') == 24])
            self.assertEqual([len(result) for result in history_batches], [1, 1])
            self.assertNotEqual(history_batches[0], history_batches[1])
            headers = Message()
            headers['RateLimit-Reset'] = str(int(datetime.now(UTC).timestamp()) + 3600)
            source.reset_mock(side_effect=True)
            with closing(HTTPError('https://east.albion-online-data.com', 429, 'Throttled', headers, BytesIO())) as error:
                source.side_effect = error
                collect(db, self.path, 0, frequent=True)
            source.assert_called_once_with('festivities', None, timeout=8)
            source.reset_mock()
            collect(db, self.path, 0, frequent=True)
            source.assert_not_called()

    def test_collector_retries_a_read_timeout_within_the_same_run(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute("INSERT INTO collector_state VALUES ('catalog_version',?)", (CATALOG_VERSION,))
        results = [({'ConfirmedAt': 'current'}, 1), TimeoutError('read timed out'), ([], 1), ([], 1), ([], 1)]
        with closing(sqlite3.connect(self.db_path)) as db, patch('collector.time.sleep'), \
                patch('collector.fetch', side_effect=results) as source:
            collect(db, self.path, 1, intraday_batches=0)
            self.assertEqual(source.call_args_list[1], source.call_args_list[2])
            self.assertEqual(source.call_count, 5)
            self.assertEqual(db.execute("SELECT value FROM collector_state WHERE key='cursor'").fetchone()[0], '1')

    def test_frequent_collection_keeps_prices_and_history_moving_when_depth_times_out(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO catalog VALUES (?,?,NULL)',
                           ((f'TEST_{index:03}', '') for index in range(140)))
            db.execute("INSERT INTO collector_state VALUES ('catalog_version',?)", (CATALOG_VERSION,))

        timed_out = 0

        def fetch(path, _, **kwargs):
            nonlocal timed_out
            if path.startswith('orderbook/') and timed_out < 3:
                timed_out += 1
                raise TimeoutError('read timed out')
            return ({'ConfirmedAt': 'current'} if path == 'festivities' else [], 1)

        with closing(sqlite3.connect(self.db_path)) as db, patch('collector.time.sleep'), \
                patch('collector.fetch', side_effect=fetch) as source:
            collect(db, self.path, 0, frequent=True)
            paths = [call.args[0].split('/')[0] for call in source.call_args_list]
            self.assertEqual(paths.count('prices'), 5)
            self.assertEqual(paths.count('orderbook'), 5)
            self.assertEqual(paths.count('history'), 2)
            run = json.loads((self.path / 'metrics.jsonl').read_text().splitlines()[-1])
            self.assertEqual((run['price_batches_completed'], run['depth_batches_completed'],
                              run['history_batches_completed']), (5, 2, 1))
            self.assertEqual(run['endpoint_timeouts'], {'orderbook': 3})

    def test_depth_weighting_partial_fill_and_fallback(self):
        filled = self.send('trade', item=ITEM, buy_city='Bridgewatch', sell_city='Martlock', quantity=4,
                           premium=True)
        self.assertEqual(filled['filled_quantity'], 3)
        self.assertEqual(filled['cost'], 310)
        self.assertEqual(filled['proceeds'], 451)
        self.assertEqual(filled['depth_status'], 'partial')
        result = self.send('trade', item=ITEM, buy_city='Bridgewatch', sell_city='Black Market',
                           quantity=100)
        self.assertEqual(result['calculated_quantity'], 1)
        self.assertEqual(result['filled_quantity'], 0)
        self.assertEqual(result['depth_status'], 'indicative')
        with self.assertRaisesRegex(ValueError, 'Black Market'):
            self.send('trade', item=ITEM, buy_city='Bridgewatch', sell_city='Black Market',
                      quantity=1, sell_mode='list')
        routes = self.get('opportunities')['items']
        self.assertTrue(any(row['depth_status'] == 'full' and row['confirmed_quantity'] == 3
                            and row['calculated_quantity'] == 1 for row in routes))

    def test_price_watch_requires_a_fresh_fill_and_deduplicates_crossings(self):
        def update_book(*levels, observed=-0.2):
            with closing(sqlite3.connect(self.db_path)) as db, db:
                store_depth(db, [dict(item_id=ITEM, city='Black Market', quality=1, sell=[],
                                      buy=[dict(price=price, amount=qty, updated_at=stamp(observed))
                                           for price, qty in levels])], [ITEM], stamp(0))

        def evaluate():
            stop = Mock(spec=threading.Event)
            stop.is_set.side_effect = (False, True)
            self.app.monitor_prices(stop)
            stop.wait.assert_called_once_with(300)

        rule = dict(item=ITEM, city='Black Market', quantity=3, premium=True)
        update_book((200, 1))
        watch_id = self.send('price-watches', **rule)['id']
        self.assertEqual(self.get('price-watches')['watches'][0]['status'], 'low_volume')
        self.assertEqual(self.get('price-alerts/pending')['alerts'], [])
        update_book((200, 1), (160, 2))
        evaluate()
        self.assertEqual(self.get('price-watches')['watches'][0]['status'], 'no_history')
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO history VALUES (?,?,1,24,?,?,?,?)', [
                (ITEM, 'Black Market', stamp(-days).split('T')[0] + 'T00:00:00', price, volume, stamp(-days + 1))
                for days, price, volume in [(1, 100, 40), (2, 95, 1), (3, 140, 1)]])
        evaluate()
        alert, = self.get('price-alerts/pending')['alerts']
        self.assertEqual((alert['name_ru'], alert['growth_pct'], alert['proceeds']), ('Стальные доспехи', 73.333, 499))
        self.assertEqual(self.send('price-watches', **rule)['id'], watch_id)
        self.app = Application(self.app.config, clock=lambda: NOW)
        evaluate()
        self.assertEqual(self.get('price-alerts/pending')['alerts'], [alert])
        self.send('price-alerts/delivered', ids=[alert['id']])
        self.send('price-alerts/delivered', ids=[alert['id']])
        self.assertEqual(self.get('price-alerts/pending')['alerts'], [])
        update_book((500, 100), observed=-3)
        evaluate()
        self.assertEqual(self.get('price-watches')['watches'][0]['status'], 'no_orders')
        update_book((190, 3), observed=-0.15)
        evaluate()
        self.assertEqual(self.get('price-alerts/pending')['alerts'], [])
        update_book((110, 3), observed=-0.10)
        evaluate()
        update_book((195, 3), observed=-0.05)
        evaluate()
        self.assertEqual(len(self.get('price-alerts/pending')['alerts']), 1)
        self.send('price-watches/remove', id=watch_id)
        self.assertEqual(self.get('price-alerts/pending')['alerts'], [])
        self.assertEqual(len(self.get('price-watches')['alerts']), 2)

    def test_craft_return_caps_and_fees(self):
        result = self.send('craft', item=ITEM, city='Bridgewatch', batches=2, focus=True,
                           station_fee=50, material_prices={DUMP_ID: 100}, sale_unit_price=500)
        self.assertEqual(result['ingredients'][0]['expected_return'], 2)
        self.assertEqual(result['cash_required'], 910)
        self.assertEqual(result['total_cost'], 710)
        self.assertEqual(result['output_quantity'], 4)
        self.assertEqual(result['focus_points_base'], 600)
        self.assertGreater(result['roi_pct'], 100)
        self.assertEqual(result['station_fee_entered'], True)

    def test_watch_details_compare_volume_weighted_sales_and_real_material_costs(self):
        book = lambda price: dict(price=price, amount=4, updated_at=stamp(-0.2))
        with closing(sqlite3.connect(self.db_path)) as db, db:
            store_depth(db, [
                dict(item_id=MATERIAL, city='Bridgewatch', quality=1, buy=[book(20)], sell=[book(40)]),
                dict(item_id=MATERIAL, city='Martlock', quality=1, buy=[book(25)], sell=[book(31)]),
            ], [MATERIAL], stamp(-0.1))
            db.executemany('INSERT INTO history VALUES (?,?,1,24,?,?,?,?)', [
                (ITEM, 'Martlock', stamp(-2), 100, 20, stamp(-1)),
                (ITEM, 'Martlock', stamp(-1), 200, 10, stamp(0)),
                (ITEM, 'Martlock', stamp(0), 500, 100, stamp(0)),
            ])
        watch = self.send('price-watches', item=ITEM, city='Martlock', quantity=2, premium=True)
        detail = self.get('price-watches/detail', id=watch['id'], station_fee=3)
        market, production = detail['market'], detail['production']
        self.assertEqual((market['unit_price'], market['avg_change_pct'], market['history_days']), (160, 20, 2))
        self.assertEqual(market['proceeds'], 307)
        instant, order = production['instant'], production['order']
        self.assertEqual(instant['ingredients'][0]['buy_city'], 'Martlock')
        self.assertEqual(instant['cash_required'], 132)
        self.assertEqual(order['ingredients'][0]['buy_city'], 'Bridgewatch')
        self.assertEqual(order['ingredients'][0]['price_source'], 'planned')
        self.assertEqual((order['cash_required'], order['buy_order_fee'], order['net_sale']), (90, 2, 307))
        self.assertGreater(order['profit'], instant['profit'])
        self.assertEqual(self.get('price-alerts')['alerts'], [])

    def test_effective_orderbook_also_works_without_quotes(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('DELETE FROM quotes')
        routes = self.get('opportunities')['items']
        self.assertEqual([(r['buy_city'], r['sell_city']) for r in routes], [('Bridgewatch', 'Martlock')])
        with closing(sqlite3.connect(self.db_path)) as db, db:
            store_depth(db, [], [ITEM], stamp(0))
            self.assertEqual(db.execute('SELECT COUNT(*) FROM depth_books').fetchone()[0], 0)
        self.assertEqual(self.get('opportunities')['items'], [])

    def test_receipt_time_and_revisions(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('UPDATE history SET price=999,received=? WHERE observed=?', (stamp(-1), stamp(-20)))
        with closing(market_connection(self.db_path)) as db:
            rows = revisions(Market(db, NOW), ITEM, 'Bridgewatch', 1)
        day = (NOW - timedelta(days=20)).date()
        self.assertEqual([entry[2] for entry in rows[day]], [120, 999])
        result = self.get('forecast', item=ITEM, city='Bridgewatch', target_price=110)
        self.assertEqual([row['days'] for row in result['horizons']], [7, 14, 30])
        self.assertGreater(result['backtest']['horizons'][0]['samples'], 0)
        self.assertEqual(result['suggested_batch'], 10)
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('DELETE FROM history_revisions')
            db.execute('UPDATE history SET received=?', (stamp(0),))
            db.execute('DELETE FROM history_revisions')
        result = self.get('forecast', item=ITEM, city='Bridgewatch')
        self.assertEqual(result['backtest']['status'], 'insufficient_evidence')

    def test_idempotent_parallel_mutations_and_portfolio(self):
        args = dict(request_id='first', item=ITEM, city='Bridgewatch', quantity=7, unit_cost=100)
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as workers:
            created = list(workers.map(lambda _: self.send('portfolio', **args), range(8)))
        self.assertEqual(len({row['id'] for row in created}), 1)
        items = self.get('portfolio')['items']
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]['name_ru'], 'Стальные доспехи')
        self.assertIsNotNone(items[0]['recommendation'])
        position = items[0]['id']
        close = dict(request_id='partial', id=position, quantity=3, exit_unit_price=200)
        first = self.send('portfolio/close', **close)
        self.assertEqual(self.send('portfolio/close', **close), first)
        self.assertEqual(first['parent_id'], position)
        self.assertEqual(self.get('portfolio')['items'][0]['quantity'], 4)
        with self.assertRaisesRegex(ValueError, 'different operation or payload'):
            self.send('portfolio/close', **{**close, 'quantity': 2})

    def test_portfolio_threshold_and_hold_decision(self):
        self.send('portfolio', request_id='initial', item=ITEM, city='Bridgewatch', quantity=1, unit_cost=100)
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute("DELETE FROM quotes WHERE city='Black Market'")
            db.execute("UPDATE depth_books SET body=? WHERE city='Martlock'",
                       (json.dumps(dict(sell=[], buy=[dict(price=150, amount=2, updated_at=stamp(-0.1))])),))
        self.assertEqual(self.get('portfolio')['items'][0]['recommendation']['decision'], 'target_met')
        candidate = self.get('portfolio', roi_target_pct=40)['items'][0]['recommendation']
        self.assertEqual(candidate['decision'], 'below_target')
        position = self.send('portfolio', request_id='high', item=ITEM, city='Bridgewatch', quantity=1, unit_cost=200)
        by_id = {row['id']: row for row in self.get('portfolio')['items']}
        self.assertEqual(by_id[position['id']]['recommendation']['decision'], 'hold')

    def test_zero_volume_observations_keep_coverage(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('UPDATE history SET volume=0,price=0 WHERE observed>=?', (stamp(-14),))
        forecast = self.get('forecast', item=ITEM, city='Bridgewatch')
        self.assertEqual(forecast['daily_volume'], 0)
        self.assertEqual(forecast['recent_coverage'], 1)
        self.assertIsNone(forecast['suggested_batch'])
        self.assertTrue(all(entry['coverage'] <= 1 for entry in forecast['backtest']['horizons']))

    def test_intraday_empirical_profile_and_daily_heuristic(self):
        forecast = self.get('forecast', item=ITEM, city='Bridgewatch')
        heuristic = forecast['suggested_schedule']
        self.assertEqual(heuristic['basis'], 'equal_split_heuristic')
        self.assertEqual(sum(slot['quantity'] for slot in heuristic['slots']), 10)
        self.assertEqual({slot['volume_share'] for slot in heuristic['slots']}, {None})
        self.assertTrue(all('start_hour_utc' not in slot and 'end_hour_utc' not in slot for slot in heuristic['slots']))
        self.assertEqual([slot['order'] for slot in heuristic['slots']], [1, 2, 3, 4])
        with closing(sqlite3.connect(self.db_path)) as db, db:
            for days in range(1, 6):
                start = NOW.replace(hour=0) - timedelta(days=days)
                for end, volume in ((6, 10), (12, 20), (18, 30), (24, 40)):
                    db.execute('INSERT INTO history VALUES (?,?,1,6,?,150,?,?)',
                               (ITEM, 'Bridgewatch', sql_time(start + timedelta(hours=end)), volume, stamp(0)))
        forecast = self.get('forecast', item=ITEM, city='Bridgewatch')
        schedule = forecast['suggested_schedule']
        self.assertEqual(schedule['basis'], 'observed_6h')
        self.assertEqual(schedule['covered_days'], 5)
        self.assertEqual([slot['quantity'] for slot in schedule['slots']], [1, 2, 3, 4])
        self.assertEqual([slot['start_hour_utc'] for slot in schedule['slots']], [0, 6, 12, 18])
        self.assertEqual(forecast['daily_volume'], 100)

    def test_one_day_market_and_rankings_prefer_intraday_without_double_counting(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            for quarter, price in enumerate((100, 110, 120, 140), start=1):
                db.execute('INSERT INTO history VALUES (?,?,1,6,?,?,2,?)',
                           (ITEM, 'Bridgewatch', stamp(-1 + quarter / 4), price, stamp(0)))
        window = {'from': stamp(-1), 'to': stamp(0), 'city': 'Bridgewatch'}
        market = self.get('market', item=ITEM, **window)
        ranking = self.get('rankings', **window)['items'][0]
        self.assertEqual(market['granularity_hours'], 6)
        self.assertEqual([point['avg_price'] for point in market['history']], [100, 110, 120, 140])
        self.assertEqual((market['change_pct'], market['volume']), (23.81, 8))
        self.assertEqual((ranking['change_pct'], ranking['volume'], ranking['granularity_hours']), (23.81, 8, 6))
        self.assertEqual(market['raw_change_pct'], 40.0)
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('DELETE FROM history WHERE hours=6 AND observed<?', (stamp(0),))
        market = self.get('market', item=ITEM, **window)
        self.assertEqual(len(market['history']), 1)
        self.assertIsNone(market['change_pct'])
        self.assertEqual(self.get('rankings', **window)['items'], [])

    def test_price_update_ranking_counts_distinct_exchange_timestamps(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO quotes VALUES (?,?,?,?,?,?,?)', [
                (MATERIAL, 'Bridgewatch', 1, 'sell_price_min', stamp(-0.2), 100, stamp(-0.1)),
                (MATERIAL, 'Bridgewatch', 1, 'buy_price_max', stamp(-0.2), 99, stamp(0)),
                (MATERIAL, 'Bridgewatch', 1, 'sell_price_min', stamp(-0.4), 103, stamp(-0.3)),
                (MATERIAL, 'Bridgewatch', 2, 'sell_price_min', stamp(-0.3), 100, stamp(0)),
                (MATERIAL, 'Martlock', 1, 'sell_price_min', stamp(-0.3), 100, stamp(0)),
            ])
        ranks = self.get('rankings', sort='price_observation_count')['items']
        self.assertEqual([(row['item'], row['price_observation_count']) for row in ranks], [(MATERIAL, 2), (ITEM, 1)])
        self.assertEqual(ranks[0]['history_point_count'], 0)
        self.assertIsNone(ranks[0]['change_pct'])
        market = self.get('market', item=MATERIAL)
        self.assertEqual(market['price_observation_count'], 2)
        self.assertEqual(market['history_point_count'], 0)

    def test_movement_support_filters_thin_history_and_unsupported_floor_prints(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            for age, price in [(5, 20), (3, 100), (1, 30374)]:
                db.execute('INSERT INTO history VALUES (?,?,1,24,?,?,6,?)',
                           (MATERIAL, 'Bridgewatch', stamp(-age), price, stamp(0)))
        thin = self.get('market', item=MATERIAL)
        self.assertEqual(thin['raw_change_pct'], 151770.0)
        self.assertEqual(thin['history_point_count'], 3)
        self.assertIsNone(thin['change_pct'])
        self.assertEqual(thin['change_status'], 'insufficient_history')

        with closing(sqlite3.connect(self.db_path)) as db, db:
            for city, prices in [('Bridgewatch', [200, 200, 200, 60000, 60000, 60000]),
                                  ('Martlock', [100, 1, 1, 60000, 60000, 60000]),
                                  ('Lymhurst', [1, 1, 2, 2, 2, 3])]:
                db.execute('DELETE FROM history WHERE item=? AND city=?', (MATERIAL, city))
                db.executemany('INSERT INTO history VALUES (?,?,1,24,?,?,20,?)', [
                    (MATERIAL, city, stamp(-age), price, stamp(0))
                    for age, price in zip(range(6, 0, -1), prices)
                ])
        self.assertEqual(self.get('market', item=MATERIAL)['change_pct'], 29900.0)
        floor = self.get('market', item=MATERIAL, city='Martlock')
        self.assertEqual(floor['early_bucket_count'], 1)
        self.assertIsNone(floor['change_pct'])
        self.assertEqual(self.get('market', item=MATERIAL, city='Lymhurst')['change_pct'], 100.0)

    def test_deviation_from_weighted_price_is_independent_of_movement_support(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO history VALUES (?,?,1,24,?,?,?,?)', [
                (MATERIAL, 'Bridgewatch', stamp(-2), 100, 3, stamp(0)),
                (MATERIAL, 'Bridgewatch', stamp(-1), 200, 1, stamp(0)),
            ])
        market = self.get('market', item=MATERIAL)
        ranks = self.get('rankings', sort='deviation_pct')['items']
        row = next(row for row in ranks if row['item'] == MATERIAL)
        for result in (market, row):
            self.assertEqual(result['weighted_avg'], 125)
            self.assertEqual(result['deviation_pct'], 60)
            self.assertIsNone(result['change_pct'])
            self.assertEqual(result['change_status'], 'insufficient_history')

    def test_comparison_preserves_cities_qualities_and_independent_fallback(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO history VALUES (?,?,?,?,?,?,?,?)', [
                (ITEM, 'Bridgewatch', 1, 6, stamp(-0.25), 200, 3, stamp(0)),
                (ITEM, 'Bridgewatch', 2, 24, stamp(-1), 330, 4, stamp(0)),
                (ITEM, 'Martlock', 1, 24, stamp(-1), 450, 5, stamp(0)),
            ])
        result = self.get('market-comparison', item=ITEM, **{'from': stamp(-1), 'to': stamp(0)})
        self.assertEqual([row['city'] for row in result['cities']], list(CITIES))
        self.assertEqual([[(group['quality'], group['granularity_hours'], group['history'][0]['avg_price'])
                           for group in row['qualities']] for row in result['cities']],
                         [[(1, 6, 200), (2, 24, 330)], [(1, 24, 450)], [], [], [], [], [], []])

    def test_listing_estimate_uses_completed_destination_days_independent_of_depth(self):
        args = dict(item=ITEM, buy_city='Bridgewatch', sell_city='Martlock', quantity=4)
        empty = self.send('trade', **args)
        self.assertIsNone(empty['estimated_daily_listing_limit'])
        self.assertIsNone(empty['typical_daily_volume'])
        self.assertEqual(empty['confirmed_quantity'], 3)
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO history VALUES (?,?,?,?,?,?,?,?)', [
                (ITEM, city, qual, 24, stamp(-age), 200, volume, stamp(0))
                for city, qual, volumes in [('Martlock', 1, (40, 0, 20, 60)), ('Martlock', 2, (0, 0, 0, 0)),
                                            ('Black Market', 1, (100, 100, 100, 100))]
                for age, volume in enumerate((1000, *volumes))
            ])
        trade = self.send('trade', **args)
        opportunity = next(row for row in self.get('opportunities')['items'] if row['sell_city'] == 'Martlock')
        for result in (trade, opportunity):
            self.assertEqual(result['estimated_daily_listing_limit'], 3)
            self.assertEqual(result['typical_daily_volume'], 30)
            self.assertEqual(result['recent_volume_days'], 4)
        self.assertEqual(self.send('trade', **args, quality=2)['estimated_daily_listing_limit'], 0)
        black_market = self.send('trade', **{**args, 'sell_city': 'Black Market'})
        self.assertEqual(black_market['typical_daily_volume'], 100)
        self.assertIsNone(black_market['estimated_daily_listing_limit'])

    def test_opportunity_excludes_isolated_floor_offer_while_trade_exposes_it(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('UPDATE depth_books SET body=? WHERE city=?', (json.dumps(dict(buy=[], sell=[
                dict(price=1, amount=1, updated_at=stamp(-0.2))])), 'Bridgewatch'))
        self.assertEqual(self.get('opportunities')['items'], [])
        trade = self.send('trade', item=ITEM, buy_city='Bridgewatch', sell_city='Martlock', quantity=1)
        self.assertEqual((trade['buy_unit'], trade['confirmed_quantity']), (1, 1))
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('UPDATE history SET price=2')
        self.assertEqual(self.get('opportunities')['items'][0]['buy_unit'], 1)

    def test_catalog_technical_filter_and_craft_option_preview(self):
        technical = 'T4_UNTRANSLATED'
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('INSERT INTO catalog VALUES (?,?,?)', (technical, technical, None))
            recipes = json.loads(db.execute('SELECT recipe FROM catalog WHERE item=?', (ITEM,)).fetchone()[0])
            recipes.append({'@amountcrafted': '3', '@silver': '23',
                            'craftresource': [{'@uniquename': DUMP_ID, '@count': '5'}]})
            db.execute('UPDATE catalog SET recipe=? WHERE item=?', (json.dumps(recipes), ITEM))
            db.execute('INSERT INTO quotes VALUES (?,?,1,?,?,?,?)',
                       (MATERIAL, 'Bridgewatch', 'sell_price_min', stamp(-0.2), 11, stamp(-0.1)))
        self.assertEqual(self.get('catalog')['total'], 2)
        self.assertEqual(self.get('catalog', q='t4_untranslated')['items'][0]['item'], technical)
        result = self.send('craft', item=ITEM, recipe_index=1, batches=2, material_prices={MATERIAL: 11})
        self.assertEqual((result['recipe_index'], result['output_quantity']), (1, 6))
        self.assertEqual(result['recipe_options'][1], dict(index=1, output_quantity=3, silver_cost=23,
                         materials=[dict(item=MATERIAL, quantity=5, name_ru='Необычный слиток')]))
        ranked = self.get('craft-rankings', sell_city='Martlock')['items']
        self.assertEqual({row['recipe_index'] for row in ranked}, {0, 1})
        self.assertTrue(all(row['recipe_options'] == result['recipe_options'] for row in ranked))
        self.assertTrue(all(row['confirmed_quantity'] is None for row in ranked))

    def test_backtest_target_incidence_is_not_a_signal(self):
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.execute('UPDATE history SET price=100')
            db.execute('UPDATE history SET price=200 WHERE observed>=?', (stamp(-4),))
            db.execute('DELETE FROM history_revisions')
        result = self.get('forecast', item=ITEM, city='Bridgewatch', target_price=150)
        seven = result['backtest']['horizons'][0]
        self.assertGreater(seven['target_observed_windows'], 0)
        self.assertGreater(seven['target_observed_hits'], 0)
        self.assertEqual(seven['signal_count'], 0)
        self.assertEqual(seven['target_hits'], 0)
        self.assertIsNone(result['horizons'][0]['target_hit_rate'])
        self.assertGreater(result['horizons'][0]['target_incidence_rate'], 0)

    def test_intraday_cursor_is_independent_and_retries(self):
        response = [dict(item_id=ITEM, location='Bridgewatch', quality=1, data=[
            dict(timestamp='2026-12-06T00:00:00', avg_price=140, item_count=20)])]
        with closing(sqlite3.connect(self.db_path)) as db, patch('collector.time.sleep'):
            with db:
                db.execute("INSERT INTO collector_state VALUES ('cursor','15')")
            unavailable = HTTPError('https://example.test', 404, 'Not found', None, None)
            with patch('collector.fetch', side_effect=unavailable):
                self.assertEqual(collect_intraday(db, [(ITEM,)], NOW, 1), (0, 0, 0, 'HTTP 404'))
            with patch('collector.fetch', return_value=(response, 55)) as source:
                self.assertEqual(collect_intraday(db, [(ITEM,)], NOW, 1), (1, 55, 1, 'ok'))
                self.assertEqual(source.call_args.args[1]['time-scale'], 6)
            self.assertEqual(db.execute("SELECT value FROM collector_state WHERE key='cursor'").fetchone(), ('15',))
            self.assertEqual(db.execute('SELECT volume FROM history WHERE hours=6').fetchone(), (20,))

    def test_closed_portfolio_filter_is_applied_before_pagination(self):
        for index in range(3):
            result = self.send('portfolio', request_id=f'open-{index}', item=ITEM, city='Bridgewatch',
                               quantity=1, unit_cost=100)
            if index == 2:
                self.send('portfolio/close', request_id='close-one', id=result['id'], exit_unit_price=200)
        self.assertIsNone(self.get('portfolio', limit=1)['items'][0]['closed_at'])
        self.assertEqual(self.get('portfolio', state='open', limit=1)['total'], 2)
        closed = self.get('portfolio', state='closed', limit=1)
        self.assertEqual(closed['total'], 1)
        self.assertEqual(closed['items'][0]['id'], result['id'])
        self.assertEqual(closed['items'][0]['name_ru'], 'Стальные доспехи')

    def test_http_auth_cors_and_json(self):
        delivery_token = 'delivery-token-over-24-characters'
        web_root = self.path / 'web'
        web_root.mkdir()
        (web_root / 'index.html').write_text('{"web":true}', encoding='utf-8')
        self.app.config = replace(self.app.config, alert_delivery_token=delivery_token, private_web=True,
                                  web_root=web_root.resolve())
        with create_server(self.app, '127.0.0.1', 0) as server:
            thread = threading.Thread(target=server.serve_forever)
            thread.start()

            def raw_request(method, path, headers=None, body=None):
                with closing(http.client.HTTPConnection('127.0.0.1', server.server_port, timeout=5)) as conn:
                    conn.request(method, path, body=body, headers={'Host':'localhost', **(headers or {})})
                    response = conn.getresponse()
                    return response.status, dict(response.getheaders()), response.read()

            def request(method, path, headers=None, body=None):
                status, _, data = raw_request(method, path, headers, body)
                return status, json.loads(data)

            try:
                self.assertEqual(request('GET', '/health')[0], 200)
                status, response_headers, _ = raw_request('GET', '/')
                self.assertEqual((status, response_headers['Location']), (303, '/login'))
                self.assertNotIn('WWW-Authenticate', response_headers)
                status, _, page = raw_request('GET', '/login')
                self.assertEqual(status, 200)
                self.assertIn(b'autocomplete="username"', page)
                self.assertIn(b'autocomplete="current-password"', page)
                self.assertEqual(request('GET', '/v1/status')[0], 401)
                headers = {'Authorization': 'Bearer ' + TOKEN}
                form = {'Origin': 'http://localhost', 'Content-Type': 'application/x-www-form-urlencoded'}
                credentials = dict(username='albion', password=TOKEN, remember='yes')
                status, response_headers, _ = raw_request('POST', '/login', form,
                                                          urlencode({**credentials, 'password': 'incorrect'}))
                self.assertEqual(status, 401)
                self.assertNotIn('Set-Cookie', response_headers)
                self.assertEqual(raw_request('POST', '/login', {**form, 'Origin': 'https://outsider.test'},
                                             urlencode(credentials))[0], 403)
                status, response_headers, _ = raw_request('POST', '/login', form, urlencode(credentials))
                self.assertEqual((status, response_headers['Location']), (303, '/'))
                cookie = response_headers['Set-Cookie']
                self.assertIn('HttpOnly; SameSite=Lax; Max-Age=2592000', cookie)
                owner = {'Cookie': cookie.split(';')[0]}
                self.assertEqual(request('GET', '/', owner), (200, {'web': True}))
                self.assertEqual(request('GET', '/v1/status', owner)[0], 200)
                self.assertEqual(request('GET', '/v1/status', {'Cookie': owner['Cookie'] + 'a'})[0], 401)
                self.assertEqual(request('POST', '/v1/price-alerts/delivered',
                                         {**owner, 'Content-Type':'application/json'}, '{"ids":[1]}')[0], 401)
                self.assertEqual(request('POST', '/v1/price-alerts/delivered',
                                         {**owner, 'Origin':'http://localhost', 'Content-Type':'application/json'},
                                         '{"ids":[1]}')[0], 200)
                self.assertEqual(request('GET', '/v1/status', headers)[1]['depth_count'], 4)
                agent = {'Authorization': 'Bearer ' + delivery_token}
                self.assertEqual(raw_request('GET', '/', agent)[0], 303)
                self.assertEqual(request('GET', '/v1/price-alerts/pending', agent)[0], 200)
                self.assertEqual(request('POST', '/v1/price-alerts/delivered',
                                         {**agent, 'Content-Type': 'application/json'}, '{"ids":[1]}')[0], 200)
                for private in ('/v1/status', '/v1/portfolio', '/v1/price-watches'):
                    self.assertEqual(request('GET', private, agent)[0], 401)
                self.assertEqual(request('POST', '/v1/price-alerts/pending', agent, '{}')[0], 401)
                self.assertEqual(request('GET', '/v1/status', {**headers, 'Host':'untrusted'})[0], 403)
                self.assertEqual(request('POST', '/v1/portfolio', {**headers,'Origin':'https://untrusted.test'}, '{}')[0], 403)
                self.assertEqual(request('POST', '/v1/portfolio', headers, '{}')[0], 415)
                self.assertEqual(request('POST', '/v1/portfolio', {**headers,'Content-Type':'application/json'}, '{"item":NaN}')[0], 400)
                _, response_headers, _ = raw_request('POST', '/login', form,
                                                      urlencode(dict(username='albion', password=TOKEN)))
                temporary = {'Cookie': response_headers['Set-Cookie'].split(';')[0]}
                self.assertNotIn('Max-Age', response_headers['Set-Cookie'])
                self.assertNotIn('Set-Cookie', raw_request('GET', '/', temporary)[1])
                self.app.clock = lambda: NOW + timedelta(days=20)
                status, response_headers, _ = raw_request('GET', '/', owner)
                self.assertEqual(status, 200)
                self.assertIn('Max-Age=2592000', response_headers['Set-Cookie'])
                renewed = {'Cookie': response_headers['Set-Cookie'].split(';')[0]}
                self.assertNotEqual(renewed, owner)
                self.assertNotIn('Set-Cookie', raw_request('GET', '/v1/price-alerts/pending', agent)[1])
                self.app.clock = lambda: NOW + timedelta(days=31)
                self.assertEqual(request('GET', '/v1/status', owner)[0], 401)
                status, response_headers, _ = raw_request('GET', '/v1/status', renewed)
                self.assertEqual(status, 200)
                self.assertIn('Max-Age=2592000', response_headers['Set-Cookie'])
                self.app.clock = lambda: NOW + timedelta(days=50)
                self.assertEqual(request('GET', '/v1/status', renewed)[0], 401)
            finally:
                server.shutdown()
                thread.join()

    def test_catalog_migration_canonicalizes_recipes(self):
        source = {'items': {'equipmentitem': [{'@uniquename': ITEM, '@craftingcategory': 'plate_armor',
                                               'craftingrequirements': {'craftresource': {'@uniquename': DUMP_ID}}}],
                           'simpleitem': [{'@uniquename': DUMP_ID, '@shopcategory': 'crafting'}]}}
        names = [{'UniqueName': MATERIAL, 'LocalizedNames': {'RU-RU': 'Слиток'}}]
        (self.path / 'items.json').write_text(json.dumps(source), encoding='utf-8')
        (self.path / 'names.json').write_text(json.dumps(names), encoding='utf-8')
        with closing(sqlite3.connect(self.db_path)) as db, db:
            db.executemany('INSERT INTO history VALUES (?,?,1,24,?,?,?,?)', [
                (DUMP_ID, 'Bridgewatch', stamp(-2), 110, 5, stamp(-0.5)),
                (MATERIAL, 'Bridgewatch', stamp(-2), 100, 4, stamp(-1)),
            ])
            db.execute('INSERT INTO quotes VALUES (?,?,1,?,?,?,?)',
                       (DUMP_ID, 'Bridgewatch', 'sell_price_min', stamp(-1), 200, stamp(-0.5)))
        with closing(sqlite3.connect(self.db_path)) as db:
            import_catalog(db, self.path)
            import_catalog(db, self.path)
            self.assertEqual(db.execute('SELECT price FROM history WHERE item=?', (MATERIAL,)).fetchone()[0], 110)
            self.assertEqual(db.execute('SELECT price FROM quotes WHERE item=?', (MATERIAL,)).fetchone()[0], 200)
            self.assertEqual(db.execute('SELECT COUNT(*) FROM history WHERE item=?', (DUMP_ID,)).fetchone()[0], 0)
            prior = db.execute('SELECT DISTINCT price FROM history_revisions WHERE item=? ORDER BY price', (MATERIAL,))
            self.assertEqual([row[0] for row in prior], [100, 110])
        found = self.get('catalog', q='слиток')['items']
        self.assertEqual([row['item'] for row in found], [MATERIAL])
        self.assertEqual(found[0]['category'], 'crafting')


if __name__ == '__main__':
    unittest.main()
