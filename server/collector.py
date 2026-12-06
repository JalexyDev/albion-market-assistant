"""Collect observed Albion Asia prices and aggregated trade history into SQLite."""
import argparse
import calendar
from contextlib import closing
import ctypes
from datetime import UTC, datetime, timedelta
import gzip
from itertools import batched
import json
from pathlib import Path
import sqlite3
import time
from urllib.error import HTTPError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen


HOST = 'https://east.albion-online-data.com/api/v2/stats/'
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
'''


def array(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def import_catalog(db, runtime):
    data = json.loads((runtime / 'items.json').read_text(encoding='utf-8-sig'))['items']
    names = {row['UniqueName']: (row.get('LocalizedNames') or {}).get('RU-RU')
             for row in json.loads((runtime / 'names.json').read_text(encoding='utf-8-sig'))}
    recipes = {}
    ingredients = set()
    for group in data.values():
        for item in array(group):
            if not isinstance(item, dict) or '@uniquename' not in item:
                continue
            item_id = item['@uniquename']
            variants = [(item_id, item)]
            variants.extend((f"{item_id}@{variant['@enchantmentlevel']}", variant)
                            for variant in array((item.get('enchantments') or {}).get('enchantment')))
            for variant_id, variant in variants:
                requirements = array(variant.get('craftingrequirements'))
                if requirements:
                    recipes[variant_id] = json.dumps(requirements, ensure_ascii=False)
                    for requirement in requirements:
                        ingredients.update(resource['@uniquename']
                                           for resource in array(requirement.get('craftresource'))
                                           if '@uniquename' in resource)
    scope = sorted(recipes.keys() | ingredients)
    with db:
        db.executemany('INSERT OR REPLACE INTO catalog VALUES (?, ?, ?)',
                       ((item, names.get(item) or names.get(item.split('@')[0]) or item, recipes.get(item))
                        for item in scope))


def fetch(path, params=None):
    query = '?' + urlencode(params) if params else ''
    request = Request(HOST + path + query, headers={
        'Accept-Encoding': 'gzip', 'User-Agent': 'AlbionMarketAssistant/0.1',
    })
    with urlopen(request, timeout=45) as response:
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


def history(data, received):
    for row in data:
        for bucket in row['data']:
            yield (row['item_id'], row['location'], row['quality'], 24, bucket['timestamp'].removesuffix('Z'),
                   bucket['avg_price'], bucket['item_count'], received)


def three_months_ago(now):
    index = now.year * 12 + now.month - 4
    year, month = divmod(index, 12)
    month += 1
    return now.replace(year=year, month=month, day=min(now.day, calendar.monthrange(year, month)[1]))


def expire(db, now):
    cutoff = three_months_ago(now).replace(tzinfo=None).isoformat(timespec='seconds')
    db.execute('DELETE FROM history WHERE observed < ?', (cutoff,))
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


def collect(db, runtime, limit):
    started, cpu_started = time.monotonic(), time.process_time()
    db.executescript(SCHEMA)
    db.execute('PRAGMA journal_mode=WAL')
    if not db.execute('SELECT 1 FROM catalog LIMIT 1').fetchone():
        import_catalog(db, runtime)
    items = [row[0] for row in db.execute('SELECT item FROM catalog ORDER BY item')]
    batches = list(batched(items, 35))
    saved = db.execute("SELECT value FROM collector_state WHERE key='cursor'").fetchone()
    cursor = int(saved[0]) % len(batches) if saved else 0
    now = datetime.now(UTC)
    received = now.replace(tzinfo=None).isoformat(timespec='seconds')
    requests = downloaded = completed = 0
    status = 'ok'
    try:
        data, size = fetch('festivities')
        db.execute('INSERT OR IGNORE INTO festivities VALUES (?, ?)', (data['ConfirmedAt'], json.dumps(data)))
        db.commit()
        requests += 1
        downloaded += size
    except HTTPError as error:
        if error.code != 404:
            status = f'festivities HTTP {error.code}'
    for offset in range(min(limit or len(batches), len(batches))):
        if status == 'festivities HTTP 429':
            break
        index = (cursor + offset) % len(batches)
        ids = ','.join(quote(item, safe='') for item in batches[index]) + '.json'
        params = {'locations': CITIES}
        first_item = batches[index][0]
        previous = db.execute('SELECT last_success FROM batch_history WHERE first_item=?', (first_item,)).fetchone()
        start_date = three_months_ago(now).date()
        if previous:
            last_success = datetime.fromisoformat(previous[0]).date()
            start_date = max(start_date, last_success - timedelta(days=3))
        try:
            for endpoint in ('prices', 'history'):
                time.sleep(1)
                query = params if endpoint == 'prices' else {
                    **params, 'time-scale': 24, 'date': start_date.isoformat(), 'end_date': now.date().isoformat(),
                }
                data, size = fetch(f'{endpoint}/{ids}', query)
                requests += 1
                downloaded += size
                with db:
                    if endpoint == 'prices':
                        db.executemany('INSERT OR IGNORE INTO quotes VALUES (?, ?, ?, ?, ?, ?, ?)',
                                       quotes(data, received))
                    else:
                        db.executemany('''INSERT INTO history VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                          ON CONFLICT DO UPDATE SET price=excluded.price, volume=excluded.volume,
                          received=excluded.received
                          WHERE history.price<>excluded.price OR history.volume<>excluded.volume''', history(data, received))
            with db:
                db.execute("INSERT OR REPLACE INTO collector_state VALUES ('cursor', ?)", (str(index + 1),))
                db.execute('INSERT OR REPLACE INTO batch_history VALUES (?, ?)', (first_item, received))
            completed += 1
        except (OSError, ValueError) as error:
            if isinstance(error, HTTPError):
                status = f'HTTP {error.code}, retry after {error.headers.get("Retry-After", "next run")}'
            else:
                status = f'{type(error).__name__}: {error}'
            break
    with db:
        expire(db, now)
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)')
    metrics = dict(status=status, observed_at=received, wall_seconds=round(time.monotonic() - started, 2),
                   cpu_seconds=round(time.process_time() - cpu_started, 2), peak_ram_bytes=peak_memory_bytes(),
                   db_bytes=(runtime / 'market.sqlite3').stat().st_size, downloaded_bytes=downloaded,
                   requests=requests, batches_completed=completed, total_batches=len(batches),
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
    args = parser.parse_args()
    args.runtime.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(args.runtime / 'market.sqlite3', timeout=30)) as connection:
        collect(connection, args.runtime, args.limit_batches)
