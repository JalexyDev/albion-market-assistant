"""Chronological price validation against observations available at each cutoff."""
from collections import defaultdict
from datetime import timedelta
from math import ceil
from statistics import median

if __package__:
    from .market import ACTIVITY_DAYS, CITIES, LISTING_PARTICIPATION, choice, completed_daily_volumes, integer, number, quality, sql_time, string, utc
else:
    from market import ACTIVITY_DAYS, CITIES, LISTING_PARTICIPATION, choice, completed_daily_volumes, integer, number, quality, sql_time, string, utc

MODELS = ('last', 'weekly', 'ema')
HORIZONS = (7, 14, 30)


def estimates(points, target_date):
    if not points:
        return {}
    price = ema = points[-1][1]
    ema = points[0][1]
    for _, point in points[1:]:
        ema += 0.3 * (point - ema)
    seasonal = [point for when, point in points if when.weekday() == target_date.weekday()]
    return dict(last=price, weekly=median(seasonal[-4:]) if len(seasonal) >= 2 else price, ema=ema)


def activity(rows, now, position_quantity=None):
    days = completed_daily_volumes(rows, now)
    coverage = len(days) / ACTIVITY_DAYS
    daily = round(median(days.values()), 2) if days else None
    batch = max(1, int(daily * LISTING_PARTICIPATION)) if daily and len(days) >= 4 else None
    if batch and position_quantity is not None:
        batch = min(batch, position_quantity)
    return daily, batch, coverage


def spread(quantity, weights):
    expected = [quantity * weight / sum(weights) for weight in weights]
    counts = [int(part) for part in expected]
    remainder = quantity - sum(counts)
    by_fraction = sorted(range(len(weights)), key=lambda i: (-(expected[i] - counts[i]), i))
    for i in by_fraction[:remainder]:
        counts[i] += 1
    return counts


def suggested_schedule(market, item, city, qual, quantity):
    if not quantity:
        return None
    today = market.now.replace(hour=0, minute=0, second=0, microsecond=0)
    start = today - timedelta(days=14)
    rows = market.db.execute('''SELECT observed,volume FROM history WHERE item=? AND city=? AND quality=?
        AND hours=6 AND observed>? AND observed<=? AND volume>=0''', (item, city, qual, sql_time(start), sql_time(today)))
    groups = defaultdict(dict)
    for row in rows:
        end = utc(row['observed'])
        if end.hour % 6 or end.minute or end.second or end.microsecond:
            continue
        # Albion's daily API groups six-hour timestamps by subtracting one minute.
        # The timestamp denotes the bucket end, so midnight closes the previous day.
        begins = end - timedelta(hours=6)
        groups[begins.date()][begins.hour] = row['volume']
    complete = [daily for daily in groups.values() if len(daily) == 4 and sum(daily.values()) > 0]
    hours = [0, 6, 12, 18]
    if len(complete) >= 5:
        weights = [median(daily[hour] / sum(daily.values()) for daily in complete) for hour in hours]
    else:
        weights = []
    observed = any(weights)
    if observed:
        slots = [dict(order=i + 1, start_hour_utc=hours[i], end_hour_utc=hours[i] + 6, quantity=count,
                      volume_share=round(weights[i] / sum(weights), 4))
                 for i, count in enumerate(spread(quantity, weights)) if count]
    else:
        portions = min(quantity, 2) if quantity < 8 else 4
        slots = [dict(order=i + 1, quantity=count, volume_share=None)
                 for i, count in enumerate(spread(quantity, [1] * portions))]
    return dict(basis='observed_6h' if observed else 'equal_split_heuristic', timezone='UTC',
                covered_days=len(complete), window_days=14, slots=slots, total_quantity=quantity)


def revisions(market, item, city, qual):
    select_points = '''SELECT observed,price,volume,received FROM {table}
        WHERE item=? AND city=? AND quality=? AND hours=24 AND observed>=?
        AND observed<? AND price>0 AND volume>0'''
    params = (item, city, qual, market.cutoff, sql_time(market.now))
    result = defaultdict(list)
    tables = ('history_revisions', 'history') if 'history_revisions' in market.tables else ('history',)
    for table in tables:
        for row in market.db.execute(select_points.format(table=table), params):
            if not row['received']:
                continue
            observed, received = utc(row['observed']), utc(row['received'])
            # Midnight-style bins and 23:59 labels both remain hidden until that UTC day closes.
            available_at = max(received, observed.replace(hour=0, minute=0, second=0, microsecond=0) + timedelta(days=1))
            if available_at <= market.now:
                result[observed.date()].append((available_at, received, row['price']))
    return {day: sorted(versions) for day, versions in result.items()}


def forecast(market, data):
    item = market.lookup(string(data, 'item'))['item']
    city, qual = choice(data, 'city', CITIES, 'Bridgewatch'), quality(data)
    target = number(data, 'target_price', low=1) if data.get('target_price') not in (None, '') else None
    position = integer(data, 'position_quantity') if data.get('position_quantity') not in (None, '') else None
    rows = market.volumes(item, city, qual)
    daily, batch, recent_coverage = activity(rows, market.now, position)
    points = revisions(market, item, city, qual)
    completed = sorted(points)
    current = [(day, points[day][-1][2]) for day in completed]
    validated = []
    horizons = []
    for horizon in HORIZONS:
        sums = {model: 0.0 for model in MODELS}
        signals = {model: dict(issued=0, scored=0, hits=0) for model in MODELS}
        samples = target_windows = target_outcomes = origins = 0
        for origin in completed:
            target_day = origin + timedelta(days=horizon)
            if target_day >= market.now.date():
                continue
            cutoff = market.now.replace(year=origin.year, month=origin.month, day=origin.day,
                                        hour=0, minute=0, second=0, microsecond=0) + timedelta(days=1)
            known = []
            for day in completed:
                if day > origin:
                    break
                versions = [version for version in points[day] if version[0] <= cutoff]
                if versions:
                    known.append((day, versions[-1][2]))
            if len(known) < 5 or origin - known[-1][0] > timedelta(days=3):
                continue
            origins += 1
            expected = estimates(known, target_day)
            if target_day in points:
                actual = points[target_day][0][2]
                for model, prediction in expected.items():
                    sums[model] += abs(actual - prediction)
                samples += 1
            if target is not None:
                interval = [points[origin + timedelta(days=i)][0][2] for i in range(1, horizon + 1)
                            if origin + timedelta(days=i) in points]
                has_outcome = len(interval) >= ceil(0.7 * horizon)
                hit = has_outcome and max(interval) >= target
                target_windows += has_outcome
                target_outcomes += hit
                for model, prediction in expected.items():
                    if prediction >= target:
                        signals[model]['issued'] += 1
                        signals[model]['scored'] += has_outcome
                        signals[model]['hits'] += hit
        metrics = {model: round(sums[model] / samples, 2) if samples else None for model in MODELS}
        best = min(MODELS, key=lambda model: sums[model]) if samples >= 5 else 'last'
        expected = estimates(current, market.now.date() + timedelta(days=horizon))
        prediction = expected.get(best)
        adequate = bool(current and (market.now.date() - current[-1][0]).days <= 3 and samples >= 5)
        baseline = signals['last']
        incidence = round(target_outcomes / target_windows, 3) if target_windows else None
        horizons.append(dict(days=horizon, predicted_price=round(prediction) if prediction is not None else None,
                             target_hit_rate=round(baseline['hits'] / baseline['scored'], 3)
                             if baseline['scored'] >= 5 else None,
                             target_incidence_rate=incidence, signal_model='last',
                             samples=baseline['scored'] if target is not None else samples, model=best,
                             status='validated' if adequate else 'insufficient_evidence'))
        validated.append(dict(days=horizon, samples=samples, eligible_origins=origins, mae=metrics,
                              signal_count=baseline['issued'], signal_samples=baseline['scored'],
                              target_hits=baseline['hits'], signal_model='last', model_signals=signals,
                              target_observed_windows=target_windows, target_observed_hits=target_outcomes,
                              target_incidence_rate=incidence,
                              coverage=round(samples / origins, 3) if origins else 0))
    prices = sorted(value for _, value in current[-30:])
    scenario = None if len(prices) < 5 else dict(days=90, low=prices[len(prices) // 10],
                                                 base=median(prices), high=prices[(len(prices) * 9) // 10],
                                                 status='scenario')
    return dict(item=item, city=city, quality=qual, horizons=horizons, daily_volume=daily, suggested_batch=batch,
                suggested_schedule=suggested_schedule(market, item, city, qual, batch),
                batch_basis='10_percent_of_typical_observed_daily_volume', recent_coverage=recent_coverage,
                backtest=dict(method='walk_forward_with_recorded_revisions', horizons=validated,
                              status='validated' if any(h['status'] == 'validated' for h in horizons)
                              else 'insufficient_evidence'),
                scenario_90d=scenario, target_price=target)
