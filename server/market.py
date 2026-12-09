"""Read models, validation and trades for the local Albion Asia assistant."""
from dataclasses import dataclass, field as dataclass_field
from datetime import UTC, datetime, timedelta
from decimal import Decimal, ROUND_CEILING
from itertools import groupby
import json
import math
import re
import sqlite3
from statistics import median

if __package__:
    from .collector import CITIES, three_months_ago
    from .storage import item_parts
else:
    from collector import CITIES, three_months_ago
    from storage import item_parts

CITIES = tuple(CITIES.split(','))
ROUTE_CITIES = tuple(city for city in CITIES if city != 'Black Market')
BUY = 'buy_price_max'
SELL = 'sell_price_min'
DEFAULT_TAX = Decimal('0.08')
PREMIUM_TAX = Decimal('0.04')
SETUP = Decimal('0.025')
ACTIVITY_DAYS = 14
LISTING_PARTICIPATION = 0.1
PRICE_FLOOR = 1
FLOOR_REFERENCE_PRICE = 10
DATE = re.compile(r'\d{4}-\d{2}-\d{2}(?:T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})?)?')


class ApiError(ValueError):
    def __init__(self, message, code='invalid_request', status=400):
        super().__init__(message)
        self.code = code
        self.status = status


def field(data, name, default=None):
    value = data.get(name, default)
    if value is None:
        raise ApiError(f'{name} is required')
    return value


def string(data, name, default=None, max_len=100):
    value = field(data, name, default)
    if not isinstance(value, str) or not value.strip() or len(value) > max_len:
        raise ApiError(f'{name} must be a nonempty string of at most {max_len} characters')
    return value.strip()


def integer(data, name, default=None, low=1, high=1_000_000):
    value = field(data, name, default)
    if isinstance(value, str) and re.fullmatch(r'[0-9]{1,15}', value):
        value = int(value)
    if type(value) is not int or not low <= value <= high:
        raise ApiError(f'{name} must be an integer between {low} and {high}')
    return value


def number(data, name, default=None, low=0, high=1_000_000_000):
    value = field(data, name, default)
    try:
        if type(value) not in (int, float, str):
            raise ValueError()
        result = float(value)
    except (ValueError, OverflowError):
        raise ApiError(f'{name} must be a number') from None
    if not math.isfinite(result) or not low <= result <= high:
        raise ApiError(f'{name} must be between {low} and {high}')
    return result


def boolean(data, name, default=False):
    value = data.get(name, default)
    if type(value) is bool:
        return value
    if isinstance(value, str) and value in ('true', 'false', '0', '1'):
        return value in ('true', '1')
    raise ApiError(f'{name} must be a boolean')


def choice(data, name, choices, default=None):
    value = string(data, name, default)
    if value not in choices:
        raise ApiError(f'{name} must be one of {", ".join(choices)}')
    return value


def quality(data):
    return integer(data, 'quality', 1, 1, 5)


GATHERING_TOOLS = {'picks', 'hammer', 'axes', 'sickle', 'knifes', 'fishingrods', 'toolkit'}
FILTER_SUBCATEGORIES = {
    'artefacts/fragments', 'artefacts/fragments/relics', 'artefacts/fragments/runes',
    'artefacts/fragments/souls', 'other/luxurygoods', 'other/maps',
    'other/maps/randomdungeons_fragments',
}


def load_shop_categories(path):
    if not path.is_file():
        return {}
    data = json.loads(path.read_text(encoding='utf-8-sig'))['items']
    result = {}
    for group in data.values():
        for item in group if isinstance(group, list) else [group]:
            if not isinstance(item, dict) or not item.get('@shopcategory') or '@uniquename' not in item:
                continue
            root = item['@shopcategory']
            branch = item.get('@shopsubcategory1')
            leaf = item.get('@shopsubcategory2')
            tags = {root}
            if branch:
                parent = f'{root}/{branch}'
                tags.add(parent)
                if leaf:
                    tags.add(f'{parent}/{leaf}')
            if root == 'gathering' and leaf in GATHERING_TOOLS:
                tags.add('tools')
            result[item['@uniquename']] = frozenset(tags)
    return result


def category_filter(data):
    include = string(data, 'category') if 'category' in data else None
    raw = data.get('exclude_categories', '')
    if not isinstance(raw, str) or len(raw) > 1000:
        raise ApiError('exclude_categories must be a comma-separated string')
    return include, set(filter(None, (value.strip() for value in raw.split(','))))


def utc(value):
    parsed = datetime.fromisoformat(value)
    return parsed.replace(tzinfo=UTC) if parsed.tzinfo is None else parsed.astimezone(UTC)


def sql_time(value):
    return value.astimezone(UTC).replace(tzinfo=None).isoformat()


def iso(value):
    return utc(value).isoformat().replace('+00:00', 'Z') if value else None


def boundary(value, inclusive_end=False):
    if not isinstance(value, str) or not DATE.fullmatch(value):
        raise ApiError('Use an ISO date or UTC timestamp')
    try:
        result = utc(value)
        if inclusive_end and len(value) == 10:
            result += timedelta(days=1)
        return result
    except (ValueError, OverflowError):
        raise ApiError('Invalid ISO date or timestamp') from None


def period(data, now):
    lower = three_months_ago(now)
    start = max(lower, boundary(data['from'])) if 'from' in data else lower
    end = min(now, boundary(data['to'], True)) if 'to' in data else now
    if start >= end:
        raise ApiError('The interval must overlap the last three months')
    return sql_time(start), sql_time(end)


def freshness(value, now):
    age = now - utc(value)
    if age <= timedelta(days=2):
        return 'fresh'
    return 'stale' if age > timedelta(days=21) else 'aging'


def pct(value, reference):
    return round(100 * (value / reference - 1), 3) if reference else None


def history_window(start, end, short):
    clause = '(hours=24 AND observed>=? AND observed<?)'
    params = (start, end)
    if short:
        clause = f'({clause} OR (hours=6 AND observed>? AND observed<=?))'
        params += (start, end)
    return clause, params


def completed_daily_volumes(rows, now):
    today = now.astimezone(UTC).date()
    start = today - timedelta(days=ACTIVITY_DAYS)
    days = {}
    for row in rows:
        day = utc(row['observed']).date()
        if start <= day < today:
            days[day] = row['volume']
    return days


def listing_summary(rows, city, now):
    days = completed_daily_volumes(rows, now)
    daily = median(days.values()) if days else None
    limit = None
    if city != 'Black Market' and len(days) >= 4:
        limit = math.floor(daily * LISTING_PARTICIPATION)
    return dict(estimated_daily_listing_limit=limit, typical_daily_volume=daily,
                recent_volume_days=len(days), recent_volume_window_days=ACTIVITY_DAYS)


def volume_weighted_median(buckets, partition):
    prices = sorted((row['price'], row['volume']) for bucket in partition for row in buckets[bucket])
    total = sum(volume for _, volume in prices)
    cumulative = 0
    for index, (price, volume) in enumerate(prices):
        cumulative += volume
        if 2 * cumulative > total:
            return price
        if 2 * cumulative == total:
            return (price + prices[index + 1][0]) / 2


def unsupported_extreme(buckets, partition, endpoint, counterpart):
    direction = endpoint - counterpart
    if not direction:
        return False
    # A single extreme bucket needs other observations to support the movement direction.
    for bucket in partition:
        others = (row['price'] for other, rows in buckets.items() if other != bucket for row in rows)
        if all((endpoint - price) * direction > 0 for price in others):
            remaining = volume_weighted_median(buckets, [other for other in partition if other != bucket])
            return (remaining - counterpart) * direction <= 0
    return False


def summarize(rows, hours, short):
    volume = sum(row['volume'] for row in rows)
    weighted = sum(row['price'] * row['volume'] for row in rows) / volume if volume else None
    raw_change = pct(rows[-1]['price'], rows[0]['price']) if len(rows) >= 2 else None
    buckets = {}
    for row in rows:
        timestamp = utc(row['observed'])
        if hours == 6:
            timestamp -= timedelta(microseconds=1)
        bucket = timestamp.date().toordinal() * (24 // hours) + timestamp.hour // hours
        buckets.setdefault(bucket, []).append(row)
    # Floor prints remain visible but do not support movement against non-floor prices.
    prices = {bucket: median(row['price'] for row in values) for bucket, values in buckets.items()}
    usable = buckets
    if prices and median(prices.values()) >= FLOOR_REFERENCE_PRICE:
        usable = {bucket: buckets[bucket] for bucket, price in prices.items() if price > PRICE_FLOOR}
    changes = dict(change_pct=None, raw_change_pct=raw_change, change_status='insufficient_history',
                   deviation_pct=pct(rows[-1]['price'], weighted) if rows else None,
                   history_point_count=len(rows), volume=volume, weighted_avg=weighted,
                   movement_bucket_count=len(usable), early_bucket_count=0, late_bucket_count=0)
    if not prices:
        return changes
    first, last = min(prices), max(prices)
    width = min(3, (last - first + 1) // 2)
    early = [bucket for bucket in range(first, first + width) if bucket in usable]
    late = [bucket for bucket in range(last - width + 1, last + 1) if bucket in usable]
    changes.update(early_bucket_count=len(early), late_bucket_count=len(late))
    enough = hours == 6 and len(usable) >= 4 if short else len(usable) >= 6
    if enough and len(early) >= 2 and len(late) >= 2:
        baseline = volume_weighted_median(usable, early)
        recent = volume_weighted_median(usable, late)
        if not (unsupported_extreme(usable, early, baseline, recent) or
                unsupported_extreme(usable, late, recent, baseline)):
            changes.update(change_pct=pct(recent, baseline), change_status='supported')
    return changes


def market_connection(path):
    db = sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True, timeout=5)
    db.row_factory = sqlite3.Row
    db.execute('PRAGMA query_only=ON')
    db.execute('BEGIN')
    return db


class Market:
    def __init__(self, db, now, shop_categories=None):
        self.db = db
        self.now = now
        self.shop_categories = shop_categories or {}
        self.tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        self.cutoff = sql_time(three_months_ago(now))

    def lookup(self, item, required=True):
        if 'item_aliases' in self.tables:
            alias = self.db.execute('SELECT item FROM item_aliases WHERE alias=?', (item,)).fetchone()
            if alias:
                item = alias[0]
        row = self.db.execute('SELECT * FROM catalog WHERE item=?', (item,)).fetchone()
        if row is None and required:
            raise ApiError('Unknown item', 'item_not_found', 404)
        return row

    def status(self, data):
        # Counts expose actual stored records; latest times use local receipt timestamps.
        counts = {}
        for table in ('catalog', 'quotes', 'depth_books'):
            counts[table] = self.db.execute(f'SELECT COUNT(*) FROM {table}').fetchone()[0] if table in self.tables else 0
        levels = 0
        if counts['depth_books']:
            levels = self.db.execute("""SELECT COALESCE(SUM(json_array_length(body,'$.buy')+
                json_array_length(body,'$.sell')),0) FROM depth_books""").fetchone()[0]
        collector = self.db.execute("""SELECT MAX(value) FROM (
            SELECT last_success AS value FROM batch_history
            UNION ALL SELECT value FROM collector_state WHERE key='previous_collection'
        )""").fetchone()[0]
        market_run = self.db.execute(
            "SELECT value FROM collector_state WHERE key='last_market_collection'").fetchone()
        return dict(region='Asia', last_collected_at=iso(max(collector or '', market_run[0]) if market_run else collector),
                    last_history_at=iso(collector),
                    catalog_count=counts['catalog'], quote_count=counts['quotes'], depth_count=levels,
                    depth_book_count=counts['depth_books'],
                    cities=CITIES, categories=self.categories())

    def categories(self):
        if 'catalog_meta' not in self.tables:
            return ['craft', 'material']
        categories = set()
        for item, category in self.db.execute('SELECT item,category FROM catalog_meta'):
            tags = self.category_tags(item, category)
            categories.update(tag for tag in tags if '/' not in tag or tag in FILTER_SUBCATEGORIES)
        return sorted(categories)

    def category_tags(self, item, category):
        return (self.shop_categories.get(item) or self.shop_categories.get(item.split('@', 1)[0])
                or {category})

    def category_matches(self, item, category, included, excluded):
        if included is None and not excluded:
            return True
        tags = self.category_tags(item, category)
        return (included is None or included in tags) and not (excluded & tags)

    def category_scope(self, data):
        included, excluded = category_filter(data)
        if included is None and not excluded:
            return None
        query = ('SELECT c.item,c.recipe,m.category FROM catalog c LEFT JOIN catalog_meta m USING(item)'
                 if 'catalog_meta' in self.tables else 'SELECT item,recipe,NULL category FROM catalog')
        return {row['item'] for row in self.db.execute(query)
                if self.category_matches(row['item'], row['category'] or ('craft' if row['recipe'] else 'material'),
                                         included, excluded)}

    def catalog(self, data):
        q = data.get('q', '')
        if not isinstance(q, str) or len(q) > 100:
            raise ApiError('Invalid search text')
        q = q.strip().casefold().replace('ё', 'е')
        grouped = boolean(data, 'grouped')
        tier = integer(data, 'tier', low=1, high=8) if 'tier' in data else None
        enchantment = integer(data, 'enchantment', low=0, high=4) if 'enchantment' in data else None
        included, excluded = category_filter(data)
        craftable = boolean(data, 'craftable') if 'craftable' in data else None
        item_quality = quality(data) if 'quality' in data else None
        limit, offset = integer(data, 'limit', 50, 1, 500), integer(data, 'offset', 0, 0, 100_000)
        sql = ('SELECT c.*,m.tier,m.enchantment,m.category FROM catalog c LEFT JOIN catalog_meta m USING(item)'
               if 'catalog_meta' in self.tables else 'SELECT c.*,NULL tier,NULL enchantment,NULL category FROM catalog c')
        items = []
        families = {}
        matching = set()
        for row in self.db.execute(sql):
            item, name, recipe = row['item'], row['name_ru'], row['recipe']
            if not name or not name.strip() or name.strip().casefold() == item.casefold():
                if not q or q not in item.casefold():
                    continue
                name = item
            matches = not q or all(term in f'{name} {item}'.casefold().replace('ё', 'е') for term in q.split())
            if not grouped and not matches:
                continue
            item_tier, item_enchantment = item_parts(item)
            item_category = row['category'] or ('craft' if recipe else 'material')
            if not self.category_matches(item, item_category, included, excluded):
                continue
            if grouped:
                family = re.sub(r'^T[1-8]_', '', item)
                if item_tier is not None:
                    family = re.sub(r'(?:_LEVEL[1-4])?(?:@[1-4])$|_LEVEL[1-4]$', '', family)
                family = (item_tier is not None, family)
                if matches:
                    matching.add(family)
            if ((tier is not None and tier != item_tier) or
                (enchantment is not None and enchantment != item_enchantment) or
                (craftable is not None and craftable != bool(recipe))):
                continue
            if item_quality is not None and not self.db.execute('''
                SELECT EXISTS(SELECT 1 FROM quotes WHERE item=?1 AND quality=?2)
                    OR EXISTS(SELECT 1 FROM history WHERE item=?1 AND quality=?2)
                ''', (item, item_quality)).fetchone()[0]:
                continue
            variant = dict(item=item, name_ru=name, tier=item_tier, enchantment=item_enchantment,
                           category=item_category, craftable=bool(recipe))
            if grouped:
                families.setdefault(family, []).append((matches, variant))
            else:
                items.append(variant)
        if grouped:
            for family, eligible_variants in families.items():
                if family not in matching:
                    continue
                variants = sorted(eligible_variants, key=lambda candidate: (
                    candidate[1]['tier'] or 0, candidate[1]['enchantment'], candidate[1]['item']))
                default = min(variants, key=lambda candidate: (
                    candidate[1]['item'].casefold() != q, not candidate[0]))
                items.append(dict(default[1], variants=[variant for _, variant in variants]))
        items.sort(key=lambda row: (row['name_ru'].casefold(), row['item']))
        return dict(items=items[offset:offset + limit], total=len(items), categories=self.categories())

    def series(self, item, city, qual, start=None, end=None, hours=24):
        observed = 'observed>? AND observed<=?' if hours == 6 else 'observed>=? AND observed<?'
        return list(self.db.execute(f'''SELECT observed,price,volume,received FROM history
            WHERE item=? AND city=? AND quality=? AND hours=? AND {observed}
            AND price>0 AND volume>0 ORDER BY observed''',
            (item, city, qual, hours, start or self.cutoff, end or sql_time(self.now))))

    def volumes(self, item, city, qual):
        return list(self.db.execute('''SELECT observed,volume FROM history
            WHERE item=? AND city=? AND quality=? AND hours=24 AND observed>=? AND observed<?
            AND volume>=0 ORDER BY observed''',
            (item, city, qual, sql_time(self.now - timedelta(days=ACTIVITY_DAYS + 1)), sql_time(self.now))))

    def listing_activity(self, item, city, qual):
        return listing_summary(self.volumes(item, city, qual), city, self.now)

    def latest_quote(self, item, city, qual, side, max_age=2):
        since = max(self.cutoff, sql_time(self.now - timedelta(days=max_age)))
        return self.db.execute('''SELECT * FROM quotes WHERE item=? AND city=? AND quality=? AND side=?
            AND observed>=? AND observed<=? AND price>0 ORDER BY observed DESC LIMIT 1''',
            (item, city, qual, side, since, sql_time(self.now))).fetchone()

    def book(self, item, city, qual, side, max_age=2):
        return self.depth(item, city, qual, side, max_age) or []

    def depth(self, item, city, qual, side, max_age=2):
        if 'depth_books' not in self.tables:
            return None
        row = self.db.execute('SELECT received,body FROM depth_books WHERE item=? AND city=? AND quality=?',
                              (item, city, qual)).fetchone()
        if row is None or not self.depth_is_fresh(row, max_age):
            return None
        return self.fresh_levels(json.loads(row['body']), side, max_age)

    def depth_is_fresh(self, row, age):
        return self.now - timedelta(days=age) <= utc(row['received']) <= self.now

    def fresh_levels(self, book, side, age):
        since = self.now - timedelta(days=age)
        levels = [level for level in book.get(side, [])
                  if since <= utc(level['updated_at']) <= self.now]
        return sorted(levels, key=lambda level: level['price'], reverse=side == 'buy')

    def market(self, data):
        item_row = self.lookup(string(data, 'item'))
        item, city, qual = item_row['item'], choice(data, 'city', CITIES, 'Bridgewatch'), quality(data)
        start, end = period(data, self.now)
        quotes, anchor = [], []
        sides = ('sell_price_min', 'sell_price_max', 'buy_price_min', 'buy_price_max')
        for side in sides:
            for origin, sql in ((quotes, 'observed>=? AND observed<?'), (anchor, 'observed<?')):
                args = (start, end) if origin is quotes else (self.cutoff,)
                row = self.db.execute(f'''SELECT * FROM quotes WHERE item=? AND city=? AND quality=? AND side=?
                    AND {sql} ORDER BY observed DESC LIMIT 1''', (item, city, qual, side, *args)).fetchone()
                if row:
                    origin.append(dict(side=side, price=row['price'], observed_at=iso(row['observed']),
                                       received_at=iso(row['received']), freshness=freshness(row['observed'], self.now)))
        short = utc(end) - utc(start) <= timedelta(days=1)
        granularity = 24
        rows = []
        if short:
            rows = self.series(item, city, qual, start, end, hours=6)
            if rows:
                granularity = 6
        if not rows:
            rows = self.series(item, city, qual, start, end)
        count = self.db.execute('''SELECT COUNT(DISTINCT observed) FROM quotes
            WHERE item=? AND city=? AND quality=? AND observed>=? AND observed<?''',
            (item, city, qual, start, end)).fetchone()[0]
        return dict(item=item, name_ru=item_row['name_ru'], city=city, quality=qual, quotes=quotes,
                    history=[dict(observed_at=iso(r['observed']), avg_price=r['price'], volume=r['volume'],
                                  received_at=iso(r['received'])) for r in rows],
                    anchor=anchor, granularity_hours=granularity, price_observation_count=count,
                    depth={side: self.book(item, city, qual, side) for side in ('buy', 'sell')},
                    **summarize(rows, granularity, short))

    def market_comparison(self, data):
        item = self.lookup(string(data, 'item'))['item']
        start, end = period(data, self.now)
        window, params = history_window(start, end, utc(end) - utc(start) <= timedelta(days=1))
        city_parameters = ','.join('?' for _ in CITIES)
        rows = self.db.execute(f'''SELECT city,quality,hours,observed,price,volume FROM history
            WHERE item=? AND city IN ({city_parameters}) AND {window} AND price>0 AND volume>0
            ORDER BY city,quality,hours,observed''', (item, *CITIES, *params))
        qualities = {city: [] for city in CITIES}
        for (city, qual), points in groupby(rows, key=lambda row: (row['city'], row['quality'])):
            first, *remaining = points
            granularity = first['hours']
            qualities[city].append(dict(quality=qual, granularity_hours=granularity, history=[
                dict(observed_at=iso(row['observed']), avg_price=row['price'], volume=row['volume'])
                for row in (first, *remaining) if row['hours'] == granularity]))
        return dict(item=item, cities=[dict(city=city, qualities=qualities[city]) for city in CITIES])

    def rankings(self, data):
        city = choice(data, 'city', CITIES, 'Bridgewatch')
        qual = integer(data, 'quality', 1, 0, 5)
        grouped = qual == 0
        first_quality, last_quality = (1, 5) if grouped else (qual, qual)
        scope = self.category_scope(data)
        start, end = period(data, self.now)
        sort = choice(data, 'sort', ('change_pct', 'deviation_pct', 'volume', 'price_observation_count'), 'change_pct')
        order = choice(data, 'order', ('asc', 'desc'), 'desc')
        include_stale = boolean(data, 'include_stale')
        limit = integer(data, 'limit', 50, 1, 250)
        short = utc(end) - utc(start) <= timedelta(days=1)
        window, window_parameters = history_window(start, end, short)
        observations = {(row['item'], row['quality']): row for row in self.db.execute('''SELECT q.item,q.quality,c.name_ru,
            c.recipe IS NOT NULL AND c.recipe<>'' AS craftable,
            COUNT(DISTINCT q.observed) AS count,MAX(q.observed) AS observed FROM quotes q
            JOIN catalog c USING(item) WHERE q.city=? AND q.quality BETWEEN ? AND ? AND q.observed>=? AND q.observed<?
            GROUP BY q.item,q.quality''', (city, first_quality, last_quality, start, end))
                        if scope is None or row['item'] in scope}
        # Stream in primary-key order to keep working memory proportional to the output.
        rows = self.db.execute(f'''SELECT h.item,c.name_ru,c.recipe IS NOT NULL AND c.recipe<>'' AS craftable,
             h.quality,h.price,h.volume,h.observed,h.hours FROM history h
             JOIN catalog c USING(item) WHERE h.city=? AND h.quality BETWEEN ? AND ? AND {window}
             AND h.price>0 AND h.volume>0 ORDER BY h.item,h.quality,h.hours,h.observed''',
             (city, first_quality, last_quality, *window_parameters))
        items = []
        for (item, item_quality), points in groupby(rows, key=lambda row: (row['item'], row['quality'])):
            if scope is not None and item not in scope:
                continue
            values = list(points)
            granularity = values[0]['hours']
            values = [value for value in values if value['hours'] == granularity]
            quotes = observations.pop((item, item_quality), None)
            observed = quotes['observed'] if sort == 'price_observation_count' and quotes else values[-1]['observed']
            age = freshness(observed, self.now)
            if age == 'stale' and not include_stale:
                continue
            result = dict(item=item, name_ru=values[0]['name_ru'], craftable=bool(values[0]['craftable']),
                          city=city, quality=item_quality,
                          price_observation_count=quotes['count'] if quotes else 0,
                          observed_at=iso(observed), freshness=age, granularity_hours=granularity,
                          **summarize(values, granularity, short))
            if grouped or result[sort] is not None:
                items.append(result)
        if sort == 'price_observation_count':
            for (item, item_quality), quotes in observations.items():
                age = freshness(quotes['observed'], self.now)
                if include_stale or age != 'stale':
                    items.append(dict(item=item, name_ru=quotes['name_ru'], craftable=bool(quotes['craftable']),
                                      city=city, quality=item_quality,
                                      observed_at=iso(quotes['observed']), freshness=age, granularity_hours=None,
                                      price_observation_count=quotes['count'], **summarize([], 24, short)))
        def ranking_key(row):
            return row[sort] * (-1 if order == 'desc' else 1), row['item'], row['quality']

        if grouped:
            groups = []
            for item, variants in groupby(sorted(items, key=lambda row: row['item']), key=lambda row: row['item']):
                variants = sorted(variants, key=lambda row: row['quality'])
                ranked = [row for row in variants if row[sort] is not None]
                if ranked:
                    tier, enchantment = item_parts(item)
                    groups.append(dict(min(ranked, key=ranking_key), tier=tier, enchantment=enchantment,
                                       variants=variants))
            items = groups
        items.sort(key=ranking_key)
        return dict(items=items[:limit])

    def trade(self, data):
        item = self.lookup(string(data, 'item'))['item']
        qual, qty = quality(data), integer(data, 'quantity')
        buy_city = choice(data, 'buy_city', ROUTE_CITIES)
        sell_city = choice(data, 'sell_city', CITIES)
        sell_mode = choice(data, 'sell_mode', ('instant', 'list'), 'instant')
        if sell_city == 'Black Market' and sell_mode == 'list':
            raise ApiError('Black Market accepts immediate sales into buy orders')
        buy_mode = choice(data, 'buy_mode', ('instant', 'order'), 'instant')
        age = number(data, 'max_price_age_days', 2, 0, 21)
        target = number(data, 'roi_target_pct', 30, 30, 40)
        fees = fee_policy(data)
        entered = 'acquisition_unit_cost' in data and data['acquisition_unit_cost'] is not None
        if entered:
            buy = ExecutionSide([(number(data, 'acquisition_unit_cost', low=1), qty)], 'entered')
        elif buy_mode == 'order':
            levels = [(number(data, 'buy_order_price', low=1), qty)] if 'buy_order_price' in data else []
            buy = ExecutionSide(levels, 'planned')
        else:
            buy = self.execution_side(item, buy_city, qual, 'sell', age)
        if sell_mode == 'list':
            if 'listing_price' in data and data['listing_price'] is not None:
                sell = ExecutionSide([(number(data, 'listing_price', low=1), qty)], 'planned')
            else:
                quote = self.latest_quote(item, sell_city, qual, SELL, age)
                sell = ExecutionSide([(quote['price'], qty)], 'planned') if quote else ExecutionSide([], 'unavailable')
        else:
            sell = self.execution_side(item, sell_city, qual, 'buy', age)
        logistics = number(data, 'transport_cost', 0) if buy.available and sell.available else 0
        result = calculate_trade(buy, sell, qty, target, fees, buy_order=buy_mode == 'order' and not entered,
                                 sell_listing=sell_mode == 'list', logistics=logistics)
        return dict(result, **self.listing_activity(item, sell_city, qual))

    def execution_side(self, item, city, qual, side, age):
        levels = self.depth(item, city, qual, side, age)
        if levels is not None:
            return book_execution(levels)
        quote = self.latest_quote(item, city, qual, SELL if side == 'sell' else BUY, age)
        return quote_execution(quote) if quote else ExecutionSide([], 'unavailable')

    def route_history(self, pairs, qual, start, end):
        history = {pair: [] for pair in pairs}
        if history:
            rows = self.db.execute('''SELECT h.item,h.city,h.observed,h.price,h.volume
                FROM json_each(?) AS pairs CROSS JOIN history h
                WHERE h.item=json_extract(pairs.value,'$[0]') AND h.city=json_extract(pairs.value,'$[1]')
                AND h.quality=? AND h.hours=24 AND h.observed>=? AND h.observed<? AND h.volume>=0
                ORDER BY h.observed''', (json.dumps(list(history)), qual, start, end))
            for row in rows:
                history[row['item'], row['city']].append(row)
        return history

    def opportunities(self, data):
        qual, limit = quality(data), integer(data, 'limit', 50, 1, 250)
        scope = self.category_scope(data)
        qty = integer(data, 'quantity', 1)
        target = number(data, 'roi_target_pct', 30, 30, 40)
        age = number(data, 'max_price_age_days', 2, 0, 21)
        premium = boolean(data, 'premium')
        terms = dict(quantity=qty, premium=premium, roi_target_pct=target, buy_mode='instant', sell_mode='instant')
        now, start = sql_time(self.now), sql_time(self.now - timedelta(days=age))
        fees = fee_policy(data)
        sql = '''WITH recent AS (SELECT q.*,ROW_NUMBER() OVER (
                PARTITION BY q.item,q.city,q.side ORDER BY observed DESC) AS n
                FROM quotes q JOIN catalog c USING(item)
                WHERE q.quality=? AND q.side IN (?,?) AND observed>=? AND observed<=? AND price>0)
                SELECT r.*,c.name_ru FROM recent r JOIN catalog c USING(item) WHERE n=1 ORDER BY r.item'''
        by_item = {}
        for row in self.db.execute(sql, (qual, BUY, SELL, start, now)):
            if scope is not None and row['item'] not in scope:
                continue
            result = by_item.setdefault(row['item'], (row['name_ru'], {}))[1]
            side = 'buy' if row['side'] == BUY else 'sell'
            result[row['city'], side] = quote_execution(row)
        if 'depth_books' in self.tables:
            books = self.db.execute('''SELECT b.*,c.name_ru FROM depth_books b JOIN catalog c USING(item)
                WHERE b.quality=? AND b.received>=? AND b.received<=?''', (qual, start, now))
            for row in books:
                if scope is not None and row['item'] not in scope:
                    continue
                result = by_item.setdefault(row['item'], (row['name_ru'], {}))[1]
                book = json.loads(row['body'])
                for side in ('buy', 'sell'):
                    key = row['city'], side
                    levels = self.fresh_levels(book, side, age)
                    if levels:
                        result[key] = book_execution(levels)
                    else:
                        result.pop(key, None)
        items = []
        today = self.now.astimezone(UTC).replace(hour=0, minute=0, second=0, microsecond=0)
        activity_start, activity_end = sql_time(today - timedelta(days=ACTIVITY_DAYS)), sql_time(today)
        # Isolated floor offers are actionable only in an observed low-price market.
        floor_offers = {(item, city) for item, (_, prices) in by_item.items()
                        for (city, side), offer in prices.items()
                        if side == 'sell' and city in ROUTE_CITIES and offer.levels[0][0] == PRICE_FLOOR
                        and sum(amount for price, amount in offer.levels if price == PRICE_FLOOR) <= 1}
        floor_history = self.route_history(floor_offers, qual, activity_start, activity_end)
        for (item, city), history in floor_history.items():
            prices = [row['price'] for row in history if row['price'] > 0 and row['volume'] > 0]
            if len(prices) < 4 or median(prices) >= FLOOR_REFERENCE_PRICE:
                by_item[item][1].pop((city, 'sell'))
        for item, (name, prices) in by_item.items():
            offers = [(city, value) for (city, side), value in prices.items() if side == 'sell' and city in ROUTE_CITIES]
            bids = [(city, value) for (city, side), value in prices.items() if side == 'buy' and city in CITIES]
            for buy_city, buy in offers:
                for sell_city, sell in bids:
                    if buy_city == sell_city:
                        continue
                    result = calculate_trade(buy, sell, qty, target, fees)
                    if result['roi_pct'] is not None and result['roi_pct'] >= target:
                        matched = result['calculated_quantity']
                        observed = min(buy.oldest_fill(matched), sell.oldest_fill(matched)).isoformat()
                        if result['confirmed_quantity'] is not None:
                            result['confirmed_quantity'] = min(buy.available, sell.available)
                        items.append(dict(result, item=item, name_ru=name, buy_city=buy_city,
                                          sell_city=sell_city, quality=qual, freshness=freshness(observed, self.now),
                                          observed_at=iso(observed), **terms))
        items.sort(key=lambda row: (-row['roi_pct'], -row['profit'], row['item'], row['buy_city'], row['sell_city']))
        items = items[:limit]
        destinations = {(row['item'], row['sell_city']) for row in items}
        history = self.route_history(destinations, qual, activity_start, activity_end)
        activity = {pair: listing_summary(rows, pair[1], self.now) for pair, rows in history.items()}
        for row in items:
            row.update(activity[row['item'], row['sell_city']])
        return dict(items=items, **terms)


@dataclass(frozen=True, slots=True)
class ExecutionSide:
    levels: list[tuple[int | float, int]]
    source: str
    observations: tuple[datetime, ...] = ()
    available: int = dataclass_field(init=False)

    def __post_init__(self):
        object.__setattr__(self, 'available', sum(amount for _, amount in self.levels))

    def oldest_fill(self, quantity):
        return min(self.observations[index] for index, _, _ in matched_levels(self.levels, quantity))


def book_execution(levels):
    priced = [(level['price'], level['amount'], utc(level['updated_at'])) for level in levels]
    # Fresh levels arrive in execution price order. Fill older orders first at each price.
    ordered = [level for _, group in groupby(priced, key=lambda level: level[0])
               for level in sorted(group, key=lambda level: level[2])]
    return ExecutionSide([(price, amount) for price, amount, _ in ordered], 'orderbook',
                         tuple(observed for _, _, observed in ordered))


def quote_execution(quote):
    return ExecutionSide([(quote['price'], 1)], 'quote', (utc(quote['observed']),))


def calculate_trade(buy, sell, quantity, target, fees, *, buy_order=False, sell_listing=False, logistics=0):
    buy_fill, sell_fill = min(quantity, buy.available), min(quantity, sell.available)
    matched = min(buy_fill, sell_fill)
    gross_cost, gross_sale = fill(buy.levels, matched), fill(sell.levels, matched)
    buy_setup = charge(gross_cost, fees['setup']) if buy_order else 0
    sell_setup = charge(gross_sale, fees['setup']) if sell_listing else 0
    sale_tax = charge(gross_sale, fees['tax'])
    cost = gross_cost + buy_setup + logistics if matched else None
    proceeds = gross_sale - sell_setup - sale_tax if matched else None
    profit = proceeds - cost if matched else None
    roi = pct(proceeds, cost) if matched else None
    estimated = any(side.source in ('quote', 'planned') for side in (buy, sell))
    known = 0 if estimated else matched
    confirmed = known if sell.source == 'orderbook' and buy.source in ('orderbook', 'entered') else None
    status = ('unavailable' if not matched else 'indicative' if estimated else
              'full' if matched == quantity else 'partial')
    return dict(
        quantity=quantity, filled_quantity=known, calculated_quantity=matched,
        buy_depth=buy_fill if buy.source == 'orderbook' else None,
        sell_depth=sell_fill if sell.source == 'orderbook' else None,
        buy_source=buy.source, sell_source=sell.source,
        buy_unit=gross_cost / matched if matched else None, sell_unit=gross_sale / matched if matched else None,
        cost=cost, proceeds=proceeds, profit=profit, roi_pct=roi,
        meets_target=bool(matched == quantity and roi is not None and roi >= target),
        confirmed_quantity=confirmed, depth_status=status,
        fees=dict(buy_setup=buy_setup, sell_setup=sell_setup, sale_tax=sale_tax,
                  setup_pct=float(fees['setup'] * 100), sales_tax_pct=float(fees['tax'] * 100),
                  rules_version='albion-fees-v1'))


def fee_policy(data):
    custom = data.get('fees')
    if custom is None:
        custom = {}
    if not isinstance(custom, dict):
        raise ApiError('fees must be an object with percentage values')
    tax = PREMIUM_TAX if boolean(data, 'premium', False) else DEFAULT_TAX
    return dict(tax=Decimal(str(number(custom, 'sales_tax_pct', float(tax * 100), 0, 50))) / 100,
                setup=Decimal(str(number(custom, 'setup_pct', float(SETUP * 100), 0, 20))) / 100)


def charge(gross, rate):
    return int((Decimal(str(gross)) * rate).to_integral_value(rounding=ROUND_CEILING))


def fill(levels, quantity):
    return sum(price * amount for _, price, amount in matched_levels(levels, quantity))


def matched_levels(levels, quantity):
    for index, (price, available) in enumerate(levels):
        if quantity <= 0:
            break
        take = min(quantity, available)
        yield index, price, take
        quantity -= take
