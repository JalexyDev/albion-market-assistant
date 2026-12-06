"""Personal positions and idempotent mutations in a separate local database."""
from contextlib import closing
import json
import sqlite3
from uuid import uuid4

if __package__:
    from .forecast import activity, suggested_schedule
    from .market import ApiError, CITIES, boolean, choice, integer, iso, number, quality, sql_time, string
else:
    from forecast import activity, suggested_schedule
    from market import ApiError, CITIES, boolean, choice, integer, iso, number, quality, sql_time, string

SCHEMA = """
CREATE TABLE IF NOT EXISTS positions (
    id TEXT PRIMARY KEY, item TEXT NOT NULL, city TEXT NOT NULL, quality INTEGER NOT NULL,
    quantity INTEGER NOT NULL CHECK(quantity>0), unit_cost REAL NOT NULL CHECK(unit_cost>0),
    opened_at TEXT NOT NULL, closed_at TEXT, exit_unit_price REAL, parent_id TEXT REFERENCES positions(id)
);
CREATE TABLE IF NOT EXISTS requests (
    request_id TEXT PRIMARY KEY, operation TEXT NOT NULL, payload TEXT NOT NULL, response TEXT NOT NULL
);
"""


class Portfolio:
    def __init__(self, path):
        self.path = path
        with closing(self.connect()) as db:
            db.execute('PRAGMA journal_mode=WAL')
            db.executescript(SCHEMA)

    def connect(self):
        db = sqlite3.connect(self.path, timeout=10, isolation_level=None)
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA foreign_keys=ON')
        return db

    def list(self, market, data):
        limit = integer(data, 'limit', 100, 1, 200)
        offset = integer(data, 'offset', 0, 0, 100_000)
        premium = boolean(data, 'premium')
        target = number(data, 'roi_target_pct', 30, 30, 40)
        state = choice(data, 'state', ('all', 'open', 'closed'), 'all')
        conditions = {'all': '', 'open': 'WHERE closed_at IS NULL', 'closed': 'WHERE closed_at IS NOT NULL'}
        where = conditions[state]
        with closing(self.connect()) as db:
            db.execute('BEGIN')
            rows = db.execute(f'''SELECT * FROM positions {where} ORDER BY closed_at IS NOT NULL, opened_at DESC, id
                                 LIMIT ? OFFSET ?''', (limit, offset)).fetchall()
            total = db.execute(f'SELECT COUNT(*) FROM positions {where}').fetchone()[0]
        items = []
        for row in rows:
            entry = dict(row)
            item = market.lookup(entry['item'], required=False)
            if item is not None:
                entry.update(item=item['item'], name_ru=item['name_ru'])
            if not entry['closed_at']:
                entry['recommendation'] = recommend(market, entry, premium, target) if item is not None else None
            items.append(entry)
        return dict(items=items, total=total)

    def mutate(self, action, market, data):
        request_id = string(data, 'request_id', max_len=128)
        if action == 'open':
            item = market.lookup(string(data, 'item'))['item']
            payload = dict(item=item, city=choice(data, 'city', CITIES), quality=quality(data),
                           quantity=integer(data, 'quantity'), unit_cost=number(data, 'unit_cost', low=1))
        else:
            payload = dict(id=string(data, 'id'), exit_unit_price=number(data, 'exit_unit_price', low=1),
                           quantity=integer(data, 'quantity') if data.get('quantity') is not None else None)
        encoded = json.dumps(payload, sort_keys=True)
        with closing(self.connect()) as db:
            db.execute('BEGIN IMMEDIATE')
            with db:
                existing = db.execute('SELECT * FROM requests WHERE request_id=?', (request_id,)).fetchone()
                if existing:
                    if existing['operation'] != action or existing['payload'] != encoded:
                        raise ApiError('request_id was already used with a different operation or payload',
                                       'idempotency_conflict', 409)
                    return json.loads(existing['response'])
                stamp = iso(sql_time(market.now))
                if action == 'open':
                    position_id = str(uuid4())
                    db.execute('''INSERT INTO positions(id,item,city,quality,quantity,unit_cost,opened_at)
                                  VALUES(:id,:item,:city,:quality,:quantity,:unit_cost,:opened_at)''',
                               dict(id=position_id, opened_at=stamp, **payload))
                else:
                    position_id = self.close(db, payload, stamp)
                result = dict(db.execute('SELECT * FROM positions WHERE id=?', (position_id,)).fetchone())
                db.execute('INSERT INTO requests VALUES (?, ?, ?, ?)',
                           (request_id, action, encoded, json.dumps(result)))
                return result

    @staticmethod
    def close(db, payload, stamp):
        row = db.execute('SELECT * FROM positions WHERE id=?', (payload['id'],)).fetchone()
        if row is None:
            raise ApiError('Unknown position', 'position_not_found', 404)
        if row['closed_at']:
            raise ApiError('Position already closed', 'position_closed', 409)
        quantity = payload['quantity'] or row['quantity']
        if quantity > row['quantity']:
            raise ApiError('Cannot close more than the open quantity', 'insufficient_quantity', 409)
        if quantity == row['quantity']:
            db.execute('UPDATE positions SET closed_at=?,exit_unit_price=? WHERE id=?',
                       (stamp, payload['exit_unit_price'], row['id']))
            return row['id']
        closed_id = str(uuid4())
        db.execute('UPDATE positions SET quantity=quantity-? WHERE id=?', (quantity, row['id']))
        db.execute('''INSERT INTO positions(id,item,city,quality,quantity,unit_cost,opened_at,
                         closed_at,exit_unit_price,parent_id)
                      VALUES(?,?,?,?,?,?,?,?,?,?)''',
                   (closed_id, row['item'], row['city'], row['quality'], quantity, row['unit_cost'], row['opened_at'],
                    stamp, payload['exit_unit_price'], row['id']))
        return closed_id


def recommend(market, entry, premium, target):
    item, qual = entry['item'], entry['quality']
    options = []
    for city in CITIES:
        rows = market.volumes(item, city, qual)
        daily, batch, coverage = activity(rows, market.now, entry['quantity'])
        buy_city = 'Caerleon' if entry['city'] == 'Black Market' else entry['city']
        for mode in ('instant', 'list') if city != 'Black Market' else ('instant',):
            if mode == 'list' and not batch:
                continue
            qty = batch if mode == 'list' else entry['quantity']
            trade = market.trade(dict(item=item, quality=qual, quantity=qty, sell_mode=mode,
                                      buy_city=buy_city, sell_city=city, premium=premium,
                                      acquisition_unit_cost=entry['unit_cost'], roi_target_pct=target))
            if trade['profit'] is None:
                continue
            options.append(dict(city=city, sell_city=city, sell_mode=mode, batch=trade['calculated_quantity'],
                                suggested_batch=trade['calculated_quantity'], daily_volume=daily,
                                coverage=coverage, net_profit=trade['profit'], profit=trade['profit'],
                                roi_pct=trade['roi_pct'], sell_unit=trade['sell_unit'],
                                status=trade['depth_status'], meets_target=trade['meets_target']))
    options.sort(key=lambda route: (not route['meets_target'], -route['profit'], -route['batch'],
                                    route['city'], route['sell_mode']))
    if not options:
        return None
    best = options[0]
    decision = ('hold' if best['profit'] <= 0 else 'target_met' if best['meets_target'] else 'below_target')
    schedule = None
    if best['sell_mode'] == 'list' and decision != 'hold':
        schedule = suggested_schedule(market, item, best['city'], qual, best['batch'])
    return dict(best, decision=decision, roi_target_pct=target, suggested_schedule=schedule)
