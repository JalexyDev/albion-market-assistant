"""Personal price watches and a durable notification queue."""
from contextlib import closing
from datetime import timedelta

if __package__:
    from .market import (ApiError, CITIES, book_execution, boolean, charge, choice, fee_policy,
                         fill, integer, iso, number, pct, quality, sql_time, string, three_months_ago,
                         volume_weighted_median)
else:
    from market import (ApiError, CITIES, book_execution, boolean, charge, choice, fee_policy,
                        fill, integer, iso, number, pct, quality, sql_time, string, three_months_ago,
                        volume_weighted_median)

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
        for watch in watches:
            item = market.lookup(watch['item'], required=False)
            watch.update(name_ru=item['name_ru'] if item else watch['item'], premium=bool(watch['premium']))
        return dict(watches=watches, alerts=alerts)

    def save(self, market, data):
        item = market.lookup(string(data, 'item', max_len=160))
        city = choice(data, 'city', CITIES)
        qual = quality(data)
        quantity = integer(data, 'quantity')
        threshold = number(data, 'threshold_pct', 30, 1, 10_000)
        premium = boolean(data, 'premium')
        key = (item['item'], city, qual)
        with closing(self.connect()) as db:
            db.execute('BEGIN IMMEDIATE')
            existing = db.execute('SELECT * FROM price_watches WHERE item=? AND city=? AND quality=?', key).fetchone()
            if existing is None:
                if db.execute('SELECT COUNT(*) FROM price_watches').fetchone()[0] >= 100:
                    raise ApiError('Watch limit reached', 'watch_limit', 409)
                watch_id = db.execute('''INSERT INTO price_watches(item, city, quality, quantity, threshold_pct, premium)
                                         VALUES (?, ?, ?, ?, ?, ?)''', (*key, quantity, threshold, premium)).lastrowid
            else:
                watch_id = existing['id']
                changed = (existing['quantity'], existing['threshold_pct']) != (quantity, threshold)
                db.execute('''UPDATE price_watches SET quantity=?, threshold_pct=?, premium=?,
                              above_threshold=CASE WHEN ? THEN 0 ELSE above_threshold END WHERE id=?''',
                           (quantity, threshold, premium, changed, watch_id))
            watch = db.execute('SELECT * FROM price_watches WHERE id=?', (watch_id,)).fetchone()
            self.evaluate_watch(db, market, watch)
            db.commit()
        return dict(id=watch_id)

    def remove(self, market, data):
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
