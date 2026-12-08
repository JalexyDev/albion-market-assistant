"""Collect observed Albion Asia prices and aggregated trade history into SQLite."""
import argparse
import calendar
from contextlib import closing
import ctypes
from datetime import UTC, datetime, timedelta
from email.utils import parsedate_to_datetime
import gzip
from itertools import batched
import json
from pathlib import Path
import sqlite3
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

if __package__:
    from .storage import CATALOG_VERSION, SCHEMA as EXTENSIONS, canonical_id, item_parts
else:
    from storage import CATALOG_VERSION, SCHEMA as EXTENSIONS, canonical_id, item_parts

HOST = 'https://east.albion-online-data.com/api/v2/stats/'
FREQUENT_REQUEST_TIMEOUT = 8
MARKET_COLLECTION_SECONDS = 25 * 60
FREQUENT_COLLECTION_SECONDS = 29 * 60
CITIES = 'Bridgewatch,Martlock,Thetford,Lymhurst,Fort Sterling,Caerleon,Brecilien,Black Market'
SCHEMA = '''
CREATE TABLE IF NOT EXISTS catalog (item TEXT PRIMARY KEY, name_ru TEXT NOT NULL, recipe TEXT);
CREATE TABLE IF NOT EXISTS quotes (
  item TEXT, city TEXT, quality INTEGER, side TEXT, observed TEXT, price INTEGER, received TEXT,
  PRIMARY KEY (item, city, quality, side, observed)
);
CREATE TABLE IF NOT EXISTS history (
  item TEXT, city TEXT, quality INTEGER, hours INTEGER, observed TEXT, price INTEGER, volume INTEGER,
  received TEXT, PRIMARY KEY (item, city, quality, hours, observed)
);
CREATE TABLE IF NOT EXISTS festivities (confirmed TEXT PRIMARY KEY, body TEXT);
CREATE TABLE IF NOT EXISTS collector_state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS batch_history (first_item TEXT PRIMARY KEY, last_success TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS intraday_batch_history (first_item TEXT PRIMARY KEY, last_success TEXT NOT NULL);
'''
UPSERT_HISTORY = '''INSERT INTO history VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT DO UPDATE SET price=excluded.price, volume=excluded.volume, received=excluded.received
    WHERE history.price<>excluded.price OR history.volume<>excluded.volume'''


def array(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def import_catalog(db, runtime):
    data = json.loads((runtime / 'items.json').read_text(encoding='utf-8-sig'))['items']
    names = {row['UniqueName']: (row.get('LocalizedNames') or {}).get('RU-RU')
             for row in json.loads((runtime / 'names.json').read_text(encoding='utf-8-sig'))}
    recipes, metadata, aliases, craft_categories = {}, {}, {}, {}
    ingredients = set()
    for group_name, group in data.items():
        for item in array(group):
            if not isinstance(item, dict) or '@uniquename' not in item:
                continue
            original_id = item['@uniquename']
            item_id = canonical_id(original_id, names)
            if original_id != item_id:
                aliases[original_id] = item_id
            variants = [(item_id, item)]
            variants.extend((f"{item_id}@{variant['@enchantmentlevel']}", variant)
                            for variant in array((item.get('enchantments') or {}).get('enchantment')))
            for variant_id, variant in variants:
                metadata[variant_id] = (*item_parts(variant_id), item.get('@shopcategory') or group_name)
                requirements = array(variant.get('craftingrequirements'))
                if requirements:
                    if crafting_category := item.get('@craftingcategory'):
                        craft_categories[variant_id] = crafting_category
                    for requirement in requirements:
                        for resource in array(requirement.get('craftresource')):
                            original_resource = resource.get('@uniquename')
                            if original_resource:
                                resource_id = canonical_id(original_resource, names)
                                resource['@uniquename'] = resource_id
                                ingredients.add(resource_id)
                                if original_resource != resource_id:
                                    aliases[original_resource] = resource_id
                    recipes[variant_id] = json.dumps(requirements, ensure_ascii=False)
    scope = sorted(recipes.keys() | ingredients)
    with db:
        db.execute('DELETE FROM catalog')
        db.execute('DELETE FROM catalog_meta')
        db.execute('DELETE FROM item_aliases')
        db.execute('DELETE FROM craft_categories')
        db.executemany('INSERT OR REPLACE INTO catalog VALUES (?, ?, ?)',
                       ((item, names.get(item) or names.get(item.split('@')[0]) or item, recipes.get(item))
                        for item in scope))
        db.executemany('INSERT INTO catalog_meta VALUES (?, ?, ?, ?)',
                       ((item, *metadata.get(item, (*item_parts(item), 'material'))) for item in scope))
        db.executemany('INSERT INTO item_aliases VALUES (?, ?)', aliases.items())
        db.executemany('INSERT INTO craft_categories VALUES (?, ?)', craft_categories.items())
        merge_aliases(db, aliases)
        db.execute("INSERT OR REPLACE INTO collector_state VALUES ('catalog_version', ?)", (CATALOG_VERSION,))
        db.execute("DELETE FROM collector_state WHERE key='cursor'")
        db.execute("DELETE FROM collector_state WHERE key='market_cursor'")
        db.execute("DELETE FROM collector_state WHERE key='intraday_cursor'")
        db.execute("""INSERT INTO collector_state (key,value)
            SELECT 'previous_collection',MAX(last_success) FROM batch_history HAVING COUNT(*)>0
            ON CONFLICT DO UPDATE SET value=MAX(value,excluded.value)""")
        db.execute('DELETE FROM batch_history')
        db.execute('DELETE FROM intraday_batch_history')


def merge_aliases(db, aliases):
    for alias, item in aliases.items():
        db.execute('''INSERT OR IGNORE INTO history_revisions
            SELECT ?,city,quality,hours,observed,price,volume,received FROM history_revisions WHERE item=?''',
                   (item, alias))
        db.execute('''INSERT OR IGNORE INTO history_revisions
            SELECT ?,city,quality,hours,observed,price,volume,received FROM history
            WHERE item IN (?,?) AND EXISTS (SELECT 1 FROM history h WHERE h.item=?)''',
                   (item, alias, item, alias))
        for table, columns, updates in (
            ('quotes', 'city,quality,side,observed,price,received', 'price=excluded.price,received=excluded.received'),
            ('history', 'city,quality,hours,observed,price,volume,received',
             'price=excluded.price,volume=excluded.volume,received=excluded.received'),
            ('depth_books', 'city,quality,received,body', 'received=excluded.received,body=excluded.body'),
        ):
            db.execute(f'''INSERT INTO {table} SELECT ?,{columns} FROM {table} WHERE item=?
                ON CONFLICT DO UPDATE SET {updates} WHERE excluded.received>{table}.received''', (item, alias))
            db.execute(f'DELETE FROM {table} WHERE item=?', (alias,))
        db.execute('DELETE FROM history_revisions WHERE item=?', (alias,))


def fetch(path, params=None, *, timeout=45):
    query = '?' + urlencode(params) if params else ''
    request = Request(HOST + path + query, headers={
        'Accept-Encoding': 'gzip', 'User-Agent': 'AlbionMarketAssistant/0.1',
    })
    with urlopen(request, timeout=timeout) as response:
        raw = response.read()
        payload = gzip.decompress(raw) if response.headers.get('Content-Encoding') == 'gzip' else raw
        return json.loads(payload), len(raw)


def quotes(data, received):
    for row in data:
        for side in ('sell_price_min', 'sell_price_max', 'buy_price_min', 'buy_price_max'):
            timestamp = row.get(side + '_date', '')
            if row.get(side, 0) > 0 and timestamp[:4] > '0001':
                yield (row['item_id'], row['city'], row['quality'], side, timestamp.removesuffix('Z'),
                       row[side], received)


def history(data, received, hours=24):
    for row in data:
        for bucket in row['data']:
            yield (row['item_id'], row['location'], row['quality'], hours, bucket['timestamp'].removesuffix('Z'),
                   bucket['avg_price'], bucket['item_count'], received)


def three_months_ago(now):
    index = now.year * 12 + now.month - 4
    year, month = divmod(index, 12)
    month += 1
    return now.replace(year=year, month=month, day=min(now.day, calendar.monthrange(year, month)[1]))


def expire(db, now):
    cutoff = three_months_ago(now).replace(tzinfo=None).isoformat(timespec='seconds')
    db.execute('DELETE FROM history WHERE observed < ?', (cutoff,))
    db.execute('DELETE FROM history_revisions WHERE observed < ?', (cutoff,))
    db.execute('DELETE FROM depth_books WHERE received < ?', (cutoff,))
    db.execute('DELETE FROM festivities WHERE confirmed < ?', (cutoff + 'Z',))
    db.execute('''DELETE FROM quotes AS old WHERE observed < ? AND EXISTS (
      SELECT 1 FROM quotes AS newer WHERE newer.item=old.item AND newer.city=old.city
      AND newer.quality=old.quality AND newer.side=old.side
      AND newer.observed>old.observed AND newer.observed<?)''', (cutoff, cutoff))


def peak_memory_bytes():
    if hasattr(ctypes, 'windll'):
        class Counters(ctypes.Structure):
            _fields_ = [('cb', ctypes.c_ulong), ('page_faults', ctypes.c_ulong)] + [
                (name, ctypes.c_size_t) for name in ('peak', 'working', 'quota_peak_paged', 'quota_paged',
                                                    'quota_peak_nonpaged', 'quota_nonpaged', 'pagefile', 'peak_pagefile')]
        counters = Counters()
        counters.cb = ctypes.sizeof(counters)
        current_process = ctypes.windll.kernel32.GetCurrentProcess
        current_process.restype = ctypes.c_void_p
        success = ctypes.windll.psapi.GetProcessMemoryInfo(
            ctypes.c_void_p(current_process()), ctypes.byref(counters), counters.cb)
        return counters.peak if success else None
    import resource
    import sys
    return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == 'darwin' else 1024)


def store_depth(db, data, ids, received):
    if not isinstance(data, list):
        raise ValueError('Invalid orderbook response')
    valid = set(ids)
    rows = []
    for book in data:
        item, city, quality = book['item_id'], book['city'], int(book['quality'])
        if item not in valid or city not in CITIES.split(',') or quality not in range(1, 6):
            continue
        body = {side: [dict(price=int(level['price']), amount=int(level['amount']), updated_at=level['updated_at'])
                       for level in book[side] if int(level['price']) > 0 and int(level['amount']) > 0]
                for side in ('buy', 'sell')}
        rows.append((item, city, quality, received, json.dumps(body, separators=(',', ':'))))
    if not valid:
        return
    db.executemany('DELETE FROM depth_books WHERE item=? AND received<=?', ((item, received) for item in valid))
    db.executemany('''INSERT INTO depth_books VALUES (?, ?, ?, ?, ?)
        ON CONFLICT DO UPDATE SET received=excluded.received,body=excluded.body
        WHERE excluded.received>=depth_books.received''', rows)


def source_timeout(error):
    return isinstance(error, TimeoutError) or (
        isinstance(error, URLError) and isinstance(error.reason, TimeoutError))


def collect_intraday(db, batches, now, budget, request=None, *, skip_timeout=False):
    if not budget:
        return 0, 0, 0, 'skipped'
    saved = db.execute("SELECT value FROM collector_state WHERE key='intraday_cursor'").fetchone()
    cursor = int(saved[0]) % len(batches) if saved else 0
    requests = downloaded = completed = 0
    status = 'ok'
    for offset in range(min(budget, len(batches))):
        index = (cursor + offset) % len(batches)
        first_item = batches[index][0]
        saved = db.execute('SELECT last_success FROM intraday_batch_history WHERE first_item=?', (first_item,)).fetchone()
        start = now.date() - timedelta(days=15)
        if saved:
            start = max(start, datetime.fromisoformat(saved[0]).date() - timedelta(days=2))
        ids = ','.join(quote(item, safe='') for item in batches[index]) + '.json'
        params = {'locations': CITIES, 'qualities': '1,2,3,4,5', 'time-scale': 6,
                  'date': start.isoformat(), 'end_date': now.date().isoformat()}
        try:
            time.sleep(1.1)
            data, size = (request or fetch)(f'history/{ids}', params)
            requests += 1
            downloaded += size
            received = datetime.now(UTC).replace(tzinfo=None).isoformat(timespec='microseconds')
            with db:
                db.executemany(UPSERT_HISTORY, history(data, received, hours=6))
                db.execute("INSERT OR REPLACE INTO collector_state VALUES ('intraday_cursor',?)", (str(index + 1),))
                db.execute('INSERT OR REPLACE INTO intraday_batch_history VALUES (?,?)', (first_item, received))
            completed += 1
        except (OSError, ValueError, KeyError, TypeError) as error:
            status = f'HTTP {error.code}' if isinstance(error, HTTPError) else f'{type(error).__name__}: {error}'
            if skip_timeout and source_timeout(error):
                with db:
                    db.execute("INSERT OR REPLACE INTO collector_state VALUES ('intraday_cursor',?)", (str(index + 1),))
                continue
            break
    return requests, downloaded, completed, status


def retry_at(headers, now):
    candidates = []
    if (reset := headers.get('RateLimit-Reset', '')).isdigit():
        candidates.append(int(reset))
    if (retry := headers.get('Retry-After', '')).isdigit():
        candidates.append(now.timestamp() + int(retry))
    elif retry:
        try:
            candidates.append(parsedate_to_datetime(retry).timestamp())
        except (ValueError, TypeError, OverflowError):
            pass
    return max(*candidates, now.timestamp() + 1) if candidates else now.timestamp() + 300


def store_batch(db, endpoint, data, batch, received):
    with db:
        if endpoint == 'prices':
            db.executemany('INSERT OR IGNORE INTO quotes VALUES (?, ?, ?, ?, ?, ?, ?)', quotes(data, received))
        elif endpoint == 'history':
            db.executemany(UPSERT_HISTORY, history(data, received))
        else:
            store_depth(db, data, batch, received)


def collect(db, runtime, limit, include_depth=True, intraday_batches=None, frequent=False):
    started, cpu_started = time.monotonic(), time.process_time()
    db.executescript(SCHEMA)
    db.execute('PRAGMA journal_mode=WAL')
    db.executescript(EXTENSIONS)
    version = db.execute("SELECT value FROM collector_state WHERE key='catalog_version'").fetchone()
    if version != (CATALOG_VERSION,):
        import_catalog(db, runtime)
    items = [row[0] for row in db.execute('SELECT item FROM catalog ORDER BY item')]
    batches = list(batched(items, 35))
    cursor_key = 'market_cursor' if frequent else 'cursor'
    saved = db.execute('SELECT value FROM collector_state WHERE key=?', (cursor_key,)).fetchone()
    if not batches:
        raise ValueError('Catalog is empty')
    cursor = int(saved[0]) % len(batches) if saved else 0
    now = datetime.now(UTC)
    received = now.replace(tzinfo=None).isoformat(timespec='seconds')
    requests = downloaded = completed = 0
    history_completed = 0
    price_completed = depth_completed = 0
    timeouts = {}
    status = 'ok'
    if intraday_batches is None:
        intraday_batches = 1 if frequent else 12
    backoff = db.execute("SELECT value FROM collector_state WHERE key='source_backoff_until'").fetchone()
    if backoff and float(backoff[0]) > now.timestamp():
        status = 'source backoff'

    def request(path, query=None):
        nonlocal requests, downloaded
        attempts = 1 if frequent else 2
        for attempt in range(attempts):
            requests += 1
            try:
                data, size = fetch(path, query, timeout=FREQUENT_REQUEST_TIMEOUT) if frequent else fetch(path, query)
            except HTTPError as error:
                if error.code == 429:
                    deadline = retry_at(error.headers, datetime.now(UTC))
                    with db:
                        db.execute("INSERT OR REPLACE INTO collector_state VALUES ('source_backoff_until', ?)",
                                   (str(deadline),))
                error.close()
                raise
            except OSError as error:
                if attempt + 1 == attempts or not source_timeout(error):
                    raise
                time.sleep(2)
            else:
                downloaded += size
                return data, size

    def batch_request(index, endpoint):
        batch = batches[index]
        ids = ','.join(quote(item, safe='') for item in batch) + '.json'
        query = {'locations': CITIES, 'qualities': '1,2,3,4,5'}
        if endpoint == 'history':
            previous = db.execute('SELECT last_success FROM batch_history WHERE first_item=?', (batch[0],)).fetchone()
            start = three_months_ago(now).date()
            if previous:
                start = max(start, datetime.fromisoformat(previous[0]).date() - timedelta(days=3))
            query = {'locations': CITIES, 'time-scale': 24,
                     'date': start.isoformat(), 'end_date': now.date().isoformat()}
        # Keep compressed traffic below 300 requests per five minutes.
        time.sleep(1.1)
        data, _ = request(f'{endpoint}/{ids}', query)
        store_batch(db, endpoint, data, batch, datetime.now(UTC).replace(tzinfo=None).isoformat())

    def record_history(index):
        db.execute("INSERT OR REPLACE INTO collector_state VALUES ('cursor', ?)", (str(index + 1),))
        db.execute('INSERT OR REPLACE INTO batch_history VALUES (?, ?)', (batches[index][0], received))

    def record_timeout(endpoint, index):
        nonlocal status
        timeouts[endpoint] = timeouts.get(endpoint, 0) + 1
        status = f'partial: {endpoint} timed out at batch {index + 1}'

    try:
        if status == 'ok':
            data, _ = request('festivities')
            with db:
                db.execute('INSERT OR IGNORE INTO festivities VALUES (?, ?)', (data['ConfirmedAt'], json.dumps(data)))
    except HTTPError as error:
        if error.code != 404:
            status = f'festivities HTTP {error.code}'
    except (OSError, ValueError, KeyError, TypeError) as error:
        status = f'festivities {type(error).__name__}: {error}'
    endpoints = ['prices'] if frequent else ['prices', 'history']
    if include_depth:
        endpoints.append('orderbook')
    for offset in range(min(limit or len(batches), len(batches))):
        if status in ('source backoff', 'festivities HTTP 429'):
            break
        if frequent and time.monotonic() - started >= MARKET_COLLECTION_SECONDS:
            status = 'partial: market time budget reached'
            break
        index = (cursor + offset) % len(batches)
        batch_complete = True
        try:
            for endpoint in endpoints:
                try:
                    batch_request(index, endpoint)
                except OSError as error:
                    if not frequent or not source_timeout(error):
                        raise
                    record_timeout(endpoint, index)
                    batch_complete = False
                    continue
                price_completed += endpoint == 'prices'
                depth_completed += endpoint == 'orderbook'
            with db:
                if frequent:
                    db.execute('INSERT OR REPLACE INTO collector_state VALUES (?, ?)', (cursor_key, str(index + 1)))
                else:
                    record_history(index)
                    history_completed += 1
            completed += batch_complete
        except (OSError, ValueError, KeyError, TypeError) as error:
            if isinstance(error, HTTPError):
                status = f'HTTP {error.code}, retry after {error.headers.get("Retry-After", "next run")}'
            else:
                status = f'{type(error).__name__}: {error}'
            break
    if price_completed:
        with db:
            db.execute("INSERT OR REPLACE INTO collector_state VALUES ('last_market_collection', ?)", (received,))
    if frequent and status != 'source backoff' and '429' not in status:
        saved_history = db.execute("SELECT value FROM collector_state WHERE key='cursor'").fetchone()
        history_cursor = int(saved_history[0]) % len(batches) if saved_history else 0
        budget = min((len(batches) + 11) // 12, limit or len(batches))
        for offset in range(budget):
            if time.monotonic() - started >= FREQUENT_COLLECTION_SECONDS:
                status = 'partial: history time budget reached'
                break
            index = (history_cursor + offset) % len(batches)
            try:
                batch_request(index, 'history')
                with db:
                    record_history(index)
                history_completed += 1
            except (OSError, ValueError, KeyError, TypeError) as error:
                if source_timeout(error):
                    record_timeout('history', index)
                    with db:
                        db.execute("INSERT OR REPLACE INTO collector_state VALUES ('cursor', ?)", (str(index + 1),))
                    continue
                status = f'history HTTP {error.code}' if isinstance(error, HTTPError) else f'history: {error}'
                break
    intraday = (0, 0, 0, 'skipped')
    if (frequent or completed) and status != 'source backoff' and '429' not in status and (
            not frequent or time.monotonic() - started < FREQUENT_COLLECTION_SECONDS):
        intraday = collect_intraday(db, batches, now, min(intraday_batches, limit) if limit else intraday_batches,
                                   request, skip_timeout=frequent)
    intraday_requests, _, intraday_completed, intraday_status = intraday
    with db:
        expire(db, now)
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)')
    metrics = dict(status=status, observed_at=received, wall_seconds=round(time.monotonic() - started, 2),
                   cpu_seconds=round(time.process_time() - cpu_started, 2), peak_ram_bytes=peak_memory_bytes(),
                   db_bytes=(runtime / 'market.sqlite3').stat().st_size, downloaded_bytes=downloaded,
                   requests=requests, batches_completed=completed, total_batches=len(batches),
                   price_batches_completed=price_completed, depth_batches_completed=depth_completed,
                   endpoint_timeouts=timeouts,
                   history_batches_completed=history_completed, mode='frequent' if frequent else 'full',
                   intraday_batches_completed=intraday_completed, intraday_requests=intraday_requests,
                   intraday_status=intraday_status,
                   rows={table: db.execute(f'SELECT count(*) FROM {table}').fetchone()[0]
                         for table in ('catalog', 'quotes', 'history', 'festivities')})
    line = json.dumps(metrics)
    with (runtime / 'metrics.jsonl').open('a', encoding='utf-8') as log:
        log.write(line + '\n')
    print(line)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--limit-batches', type=int, default=0, help='0 collects the entire catalogue')
    parser.add_argument('--no-depth', action='store_true', help='skip fetching orderbook snapshots')
    parser.add_argument('--intraday-batches', type=int,
                        help='additional batches of 6-hour history (default: 12 full or 1 frequent; 0 disables them)')
    parser.add_argument('--frequent', action='store_true',
                        help='fetch all current market data and rotate daily history across 12 half-hour runs')
    args = parser.parse_args()
    if args.limit_batches < 0 or (args.intraday_batches is not None and args.intraday_batches < 0):
        parser.error('batch limits must be nonnegative')
    args.runtime.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(args.runtime / 'market.sqlite3', timeout=30)) as connection:
        collect(connection, args.runtime, args.limit_batches, not args.no_depth, args.intraday_batches, args.frequent)
