"""Personal price watches and a durable notification queue."""
from contextlib import closing
from datetime import timedelta
import json
from math import ceil

if __package__:
    from .crafting import as_int, bonuses, craft
    from .market import (ApiError, CITIES, ROUTE_CITIES, book_execution, boolean, charge, choice, fee_policy,
                         fill, integer, iso, item_parts, number, pct, sql_time, string, three_months_ago,
                         utc, volume_weighted_median)
else:
    from crafting import as_int, bonuses, craft
    from market import (ApiError, CITIES, ROUTE_CITIES, book_execution, boolean, charge, choice, fee_policy,
                        fill, integer, iso, item_parts, number, pct, sql_time, string, three_months_ago,
                        utc, volume_weighted_median)

SCHEMA = """
CREATE TABLE IF NOT EXISTS price_watches (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    item TEXT NOT NULL, city TEXT NOT NULL, quality INTEGER NOT NULL,
    quantity INTEGER NOT NULL, threshold_pct REAL NOT NULL, premium INTEGER NOT NULL,
    above_threshold INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT 'waiting',
    available INTEGER, unit_price REAL, baseline REAL, growth_pct REAL, observed_at TEXT,
    UNIQUE(item, city, quality)
);
CREATE TABLE IF NOT EXISTS price_alerts (
    id INTEGER PRIMARY KEY AUTOINCREMENT, watch_id INTEGER NOT NULL,
    item TEXT NOT NULL, name_ru TEXT NOT NULL, city TEXT NOT NULL, quality INTEGER NOT NULL,
    quantity INTEGER NOT NULL, unit_price REAL NOT NULL, baseline REAL NOT NULL,
    growth_pct REAL NOT NULL, proceeds INTEGER NOT NULL, observed_at TEXT NOT NULL,
    created_at TEXT NOT NULL, delivered_at TEXT,
    UNIQUE(watch_id, quantity, observed_at, unit_price)
);
CREATE INDEX IF NOT EXISTS pending_price_alerts ON price_alerts(id) WHERE delivered_at IS NULL;
"""


class PriceAlerts:
    def __init__(self, portfolio):
        self.connect = portfolio.connect
        with closing(self.connect()) as db:
            db.executescript(SCHEMA)

    def list(self, market, _):
        with closing(self.connect()) as db:
            watches = [dict(row) for row in db.execute('SELECT * FROM price_watches ORDER BY id DESC')]
            alerts = [dict(row) for row in db.execute('SELECT * FROM price_alerts ORDER BY id DESC LIMIT 30')]
        names = {}
        recent = market.now - timedelta(days=2)
        for watch in watches:
            key = watch['item']
            if key not in names:
                item = market.lookup(key, required=False)
                names[key] = (item['name_ru'] or key) if item else key
            tier, enchantment = item_parts(key)
            proceeds = None
            if watch['unit_price'] is not None and watch['observed_at'] and utc(watch['observed_at']) >= recent:
                gross = round(watch['unit_price'] * watch['quantity'])
                proceeds = gross - charge(gross, fee_policy({'premium': bool(watch['premium'])})['tax'])
            watch.update(name_ru=names[key], premium=bool(watch['premium']),
                         tier=tier, enchantment=enchantment, proceeds=proceeds)
        return dict(watches=watches, alerts=alerts)

    def notifications(self, market, _):
        with closing(self.connect()) as db:
            return dict(alerts=[dict(row) for row in db.execute('SELECT * FROM price_alerts ORDER BY id DESC LIMIT 30')])

    def detail(self, market, data):
        watch_id = integer(data, 'id', high=2**53 - 1)
        with closing(self.connect()) as db:
            row = db.execute('SELECT * FROM price_watches WHERE id=?', (watch_id,)).fetchone()
        if row is None:
            raise ApiError('Watch not found', 'watch_not_found', 404)
        item = market.lookup(row['item'], required=False)
        craftable = bool(item and item['recipe'])
        watch = dict(row, name_ru=(item['name_ru'] or row['item']) if item else row['item'],
                     craftable=craftable, premium=bool(row['premium']))
        key = (row['item'], row['city'], row['quality'])
        execution = book_execution(market.depth(*key, 'buy') or [])
        quantity = row['quantity']
        current = observed_at = proceeds = None
        if execution.available >= quantity:
            gross = fill(execution.levels, quantity)
            current = gross / quantity
            observed_at = iso(sql_time(execution.oldest_fill(quantity)))
            proceeds = gross - charge(gross, fee_policy({'premium': watch['premium']})['tax'])
        end = market.now.replace(hour=0, minute=0, second=0, microsecond=0)
        history = market.series(*key, sql_time(end - timedelta(days=7)), sql_time(end))
        volume = sum(point['volume'] for point in history)
        prices = [point['price'] for point in history]
        average = sum(point['price'] * point['volume'] for point in history) / volume if volume else None
        market_stats = dict(unit_price=current, proceeds=proceeds, observed_at=observed_at, available=execution.available,
                            avg_price=average, min_price=min(prices, default=None), max_price=max(prices, default=None),
                            avg_change_pct=pct(current, average) if current is not None else None,
                            history_days=len(history), volume=volume)
        return dict(watch=watch, market=market_stats,
                    production=self.production(market, item, watch, data) if craftable else None)

    @staticmethod
    def production(market, item, watch, data):
        recipes = json.loads(item['recipe'])
        if isinstance(recipes, dict):
            recipes = [recipes]
        recipe_index = integer(data, 'recipe_index', 0, 0, len(recipes) - 1)
        output_per_batch = as_int(recipes[recipe_index], '@amountcrafted', 1)
        if output_per_batch < 1:
            return dict(status='unsupported')
        batches = ceil(watch['quantity'] / output_per_batch)
        if batches > 10_000:
            return dict(status='quantity_limit')
        default_city = watch['city'] if watch['city'] in ROUTE_CITIES else 'Caerleon'
        city = choice(data, 'craft_city', ROUTE_CITIES, default_city)
        buy_city = choice(data, 'buy_city', (*ROUTE_CITIES, 'best'), 'best')
        terms = dict(item=item['item'], city=city, buy_city=buy_city, sell_city=watch['city'],
                     quality=watch['quality'], premium=watch['premium'], batches=batches,
                     recipe_index=recipe_index, focus=boolean(data, 'focus'))
        if 'station_fee' in data:
            terms['station_fee'] = number(data, 'station_fee')
        active = bonuses(market)
        instant = craft(market, terms, confirmed=active, refining=False)
        order = craft(market, {**terms, 'buy_mode': 'order'}, confirmed=active, refining=False, include_options=False)
        return dict(status='ok', city=city, buy_city=buy_city, batches=batches,
                    instant=instant, order=order, recipe_options=instant['recipe_options'])

    def save(self, market, data):
        item = market.lookup(string(data, 'item', max_len=160))
        city = choice(data, 'city', (*CITIES, '*'))
        qual = integer(data, 'quality', 1, 0, 5)
        quantity = integer(data, 'quantity')
        threshold = number(data, 'threshold_pct', 30, 1, 10_000)
        premium = boolean(data, 'premium')
        cities = CITIES if city == '*' else (city,)
        qualities = range(1, 6) if qual == 0 else (qual,)
        ids = []
        with closing(self.connect()) as db:
            db.execute('BEGIN IMMEDIATE')
            existing = db.execute('SELECT 1 FROM price_watches WHERE item=? LIMIT 1', (item['item'],)).fetchone()
            if not existing and db.execute('SELECT COUNT(DISTINCT item) FROM price_watches').fetchone()[0] >= 100:
                raise ApiError('Watch limit reached', 'watch_limit', 409)
            for location in cities:
                for grade in qualities:
                    watch = db.execute('''INSERT INTO price_watches(item,city,quality,quantity,threshold_pct,premium)
                        VALUES (?,?,?,?,?,?)
                        ON CONFLICT(item,city,quality) DO UPDATE SET
                            above_threshold=CASE WHEN quantity<>excluded.quantity OR threshold_pct<>excluded.threshold_pct
                                                 THEN 0 ELSE above_threshold END,
                            quantity=excluded.quantity, threshold_pct=excluded.threshold_pct, premium=excluded.premium
                        RETURNING *''', (item['item'], location, grade, quantity, threshold, premium)).fetchone()
                    ids.append(watch['id'])
                    self.evaluate_watch(db, market, watch)
            db.commit()
        return dict(id=ids[0], count=len(ids))

    def remove(self, market, data):
        if 'item' in data:
            item = string(data, 'item', max_len=160)
            with closing(self.connect()) as db:
                removed = db.execute('DELETE FROM price_watches WHERE item=?', (item,)).rowcount
            return dict(item=item, count=removed)
        watch_id = integer(data, 'id', high=2**53 - 1)
        with closing(self.connect()) as db:
            db.execute('DELETE FROM price_watches WHERE id=?', (watch_id,))
        return dict(id=watch_id)

    def pending(self, market, data):
        limit = integer(data, 'limit', 20, 1, 100)
        fresh = iso(sql_time(market.now - timedelta(days=2)))
        with closing(self.connect()) as db:
            return dict(alerts=[dict(row) for row in db.execute(
                '''SELECT alert.* FROM price_alerts AS alert
                   JOIN price_watches AS watch ON watch.id=alert.watch_id AND watch.quantity=alert.quantity
                   WHERE alert.delivered_at IS NULL AND alert.observed_at>=? AND watch.status='above'
                   AND watch.observed_at>=? AND alert.growth_pct>=watch.threshold_pct
                   ORDER BY alert.id LIMIT ?''', (fresh, fresh, limit))])

    def delivered(self, market, data):
        ids = data.get('ids')
        if (not isinstance(ids, list) or not 1 <= len(ids) <= 100 or
                any(type(value) is not int or not 1 <= value < 2**53 for value in ids)):
            raise ApiError('ids must contain 1 to 100 alert IDs')
        with closing(self.connect()) as db:
            db.execute('BEGIN IMMEDIATE')
            db.executemany('UPDATE price_alerts SET delivered_at=? WHERE id=? AND delivered_at IS NULL',
                           ((iso(sql_time(market.now)), alert_id) for alert_id in ids))
            db.commit()
        return dict(ok=True)

    def evaluate(self, market):
        with closing(self.connect()) as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('DELETE FROM price_alerts WHERE created_at<?', (iso(sql_time(three_months_ago(market.now))),))
            for watch in db.execute('SELECT * FROM price_watches').fetchall():
                self.evaluate_watch(db, market, watch)
            db.commit()

    def evaluate_watch(self, db, market, watch):
        key = (watch['item'], watch['city'], watch['quality'])
        quantity = watch['quantity']
        levels = market.depth(*key, 'buy')
        execution = book_execution(levels or [])
        status, unit, baseline, growth, observed_at = 'no_orders', None, None, None, None
        if 0 < execution.available < quantity:
            status = 'low_volume'
        if execution.available >= quantity:
            gross = int(fill(execution.levels, quantity))
            unit = gross / quantity
            observed = execution.oldest_fill(quantity)
            observed_at = iso(sql_time(observed))
            end = observed.replace(hour=0, minute=0, second=0, microsecond=0)
            history = market.series(*key, sql_time(end - timedelta(days=7)), sql_time(end))
            status = 'no_history'
            if len(history) >= 3:
                baseline = volume_weighted_median({0: history}, (0,))
                growth = pct(unit, baseline)
                above = growth >= watch['threshold_pct']
                status = 'above' if above else 'below'
                if above and not watch['above_threshold']:
                    item = market.lookup(watch['item'], required=False)
                    proceeds = gross - charge(gross, fee_policy({'premium': bool(watch['premium'])})['tax'])
                    db.execute('''INSERT INTO price_alerts(watch_id,item,name_ru,city,quality,quantity,unit_price,
                                  baseline,growth_pct,proceeds,observed_at,created_at)
                                  VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                                  ON CONFLICT(watch_id,quantity,observed_at,unit_price) DO NOTHING''',
                               (watch['id'], key[0], item['name_ru'] if item else key[0], *key[1:], quantity, unit,
                                baseline, growth, proceeds, observed_at, iso(sql_time(market.now))))
                db.execute('UPDATE price_watches SET above_threshold=? WHERE id=?', (above, watch['id']))
        db.execute('''UPDATE price_watches SET status=?, available=?, unit_price=?, baseline=?, growth_pct=?,
                      observed_at=? WHERE id=?''',
                   (status, execution.available, unit, baseline, growth, observed_at, watch['id']))
