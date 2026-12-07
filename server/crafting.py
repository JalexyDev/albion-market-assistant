"""Crafting estimates from recipes, confirmed festivities and local prices."""
from datetime import UTC, datetime, timedelta
import json
from math import ceil

if __package__:
    from .forecast import activity
    from .market import ApiError, BUY, SELL, CITIES, ROUTE_CITIES, boolean, charge, choice, fee_policy, fill, integer, iso, number, pct, quality, sql_time, string, utc
else:
    from forecast import activity
    from market import ApiError, BUY, SELL, CITIES, ROUTE_CITIES, boolean, charge, choice, fee_policy, fill, integer, iso, number, pct, quality, sql_time, string, utc

# Game data as summarized by https://albionmeta.net/tables/local-production-bonuses/
REFINING = {'Fort Sterling': 'wood', 'Thetford': 'ore', 'Lymhurst': 'fiber',
            'Bridgewatch': 'rock', 'Martlock': 'hide'}
SPECIALTIES = {
    'Fort Sterling': ('hammer', 'spear', 'holystaff', 'plate_helmet', 'cloth_armor'),
    'Thetford': ('mace', 'naturestaff', 'firestaff', 'leather_armor', 'cloth_helmet'),
    'Lymhurst': ('sword', 'bow', 'arcanestaff', 'leather_helmet', 'leather_shoes'),
    'Bridgewatch': ('crossbow', 'dagger', 'cursestaff', 'plate_armor', 'cloth_shoes'),
    'Martlock': ('axe', 'quarterstaff', 'froststaff', 'plate_shoes', 'offhand'),
    'Caerleon': ('gatherergear', 'tools', 'food', 'knuckles', 'shapeshifterstaff'),
    'Brecilien': ('cape', 'bag', 'potion'),
}
EVENT_CATEGORIES = set(REFINING.values()) | {category for group in SPECIALTIES.values() for category in group}


def event_time(value):
    if type(value) is int:
        return datetime(1, 1, 1, tzinfo=UTC) + timedelta(microseconds=value // 10)
    return utc(value)


def bonuses(market):
    row = market.db.execute('SELECT confirmed,body FROM festivities ORDER BY confirmed DESC LIMIT 1').fetchone()
    if row is None:
        return dict(confirmed_at=None, entries=[], source='AODP Asia', status='unavailable')
    body = json.loads(row['body'])
    expires = body.get('ExpiresAt')
    if expires and event_time(expires) <= market.now:
        return dict(confirmed_at=iso(row['confirmed']), entries=[], source='AODP Asia', status='expired')
    entries = []
    for event in body.get('Events', []):
        code = event.get('UniqueName', '')
        prefix, _, category = code.lower().partition('_')
        if prefix not in ('common', 'rare') or category not in EVENT_CATEGORIES:
            continue
        try:
            start, end = event_time(event['StartTime']), event_time(event['EndTime'])
        except (ValueError, KeyError, TypeError, OverflowError):
            continue
        if start <= market.now < end:
            entries.append(dict(item=category, category=category, bonus_pct=10 if prefix == 'common' else 20,
                                code=code, start_at=iso(start.isoformat()), end_at=iso(end.isoformat())))
    return dict(confirmed_at=iso(row['confirmed']), entries=entries, source='AODP Asia',
                status='confirmed' if entries else 'no_active_confirmed_bonus')


def crafting_category(market, item):
    if 'craft_categories' not in market.tables:
        return ''
    row = market.db.execute('SELECT category FROM craft_categories WHERE item=?', (item,)).fetchone()
    return row[0] if row else ''


def price_for(market, item, city, qual, qty, overrides):
    if item in overrides:
        return overrides[item], 'entered'
    book = market.depth(item, city, qual, 'sell')
    if book is not None:
        if sum(level['amount'] for level in book) < qty:
            return None, 'insufficient_depth'
        levels = [(level['price'], level['amount']) for level in book]
        return fill(levels, qty) / qty, 'orderbook'
    quote = market.latest_quote(item, city, qual, SELL)
    return (quote['price'], 'indicative') if quote else (None, 'unavailable')


def as_int(data, key, default=0):
    return int(data.get(key, default))


def recipe_resources(recipe):
    resources = recipe.get('craftresource') or []
    return [resources] if isinstance(resources, dict) else resources


def recipe_options(market, recipes):
    options = []
    for index, recipe in enumerate(recipes):
        materials = []
        for resource in recipe_resources(recipe):
            item = resource.get('@uniquename')
            quantity = as_int(resource, '@count', 1)
            if item and quantity > 0:
                linked = market.lookup(item, required=False)
                materials.append(dict(item=linked['item'] if linked else item,
                                      name_ru=(linked['name_ru'] or item) if linked else item, quantity=quantity))
        options.append(dict(index=index, output_quantity=as_int(recipe, '@amountcrafted', 1),
                            materials=materials, silver_cost=as_int(recipe, '@silver')))
    return options


def order_price(market, item, city, overrides):
    if item in overrides:
        return overrides[item], 'entered'
    bids = market.depth(item, city, 1, 'buy')
    if bids:
        return bids[0]['price'], 'planned'
    if bids is None:
        quote = market.latest_quote(item, city, 1, BUY)
        if quote:
            return quote['price'], 'planned'
    return None, 'unavailable'


def material_plan(market, recipe, city, batches, rate, overrides, buy_mode, setup_rate):
    materials = []
    unsupported = [key for key in ('currency', 'standing', 'playerfactionstanding', 'vanityunlocked')
                   if recipe.get(key)]
    if as_int(recipe, '@gold') or as_int(recipe, '@compensategold'):
        unsupported.append('gold')
    if recipe.get('@returnproductnotresource') == 'true':
        unsupported.append('return_product_not_resource')
    for resource in recipe_resources(recipe):
        item = resource.get('@uniquename')
        if not item:
            unsupported.append('unknown_resource')
            continue
        linked = market.lookup(item, required=False)
        if linked:
            item = linked['item']
        qty = as_int(resource, '@count', 1) * batches
        if qty < 1:
            continue
        limit = as_int(resource, '@maxreturnamount', as_int(resource, '@count', 1)) * batches
        returned = min(qty * rate, max(0, limit))
        candidates = []
        for location in ROUTE_CITIES if city == 'best' else (city,):
            if buy_mode == 'order':
                unit, source = order_price(market, item, location, overrides)
            else:
                unit, source = price_for(market, item, location, 1, qty, overrides)
            if unit is not None:
                candidates.append((source == 'indicative', unit, location, source))
        _, unit, location, source = min(candidates, default=(False, None, city, 'unavailable'))
        gross = round(unit * qty, 2) if unit is not None else None
        setup = charge(gross, setup_rate) if gross is not None else 0
        materials.append(dict(item=item, name_ru=(linked['name_ru'] or item) if linked else item,
                              quantity=qty, unit_price=unit, buy_city=location if unit is not None else None,
                              cost=round(unit * (qty - returned) + setup, 2) if unit is not None else None,
                              gross_cost=gross, order_fee=setup,
                              expected_return=round(returned, 4), price_source=source))
    return materials, unsupported


def craft(market, data, *, confirmed=None, refining=True, include_options=True):
    row = market.lookup(string(data, 'item'))
    if not row['recipe']:
        raise ApiError('This item has no recorded recipe', 'recipe_not_found', 404)
    recipes = json.loads(row['recipe'])
    if isinstance(recipes, dict):
        recipes = [recipes]
    choice_index = integer(data, 'recipe_index', 0, 0, len(recipes) - 1)
    recipe = recipes[choice_index]
    city, qual = choice(data, 'city', ROUTE_CITIES, 'Bridgewatch'), quality(data)
    buy_city = choice(data, 'buy_city', (*ROUTE_CITIES, 'best'), city)
    buy_mode = choice(data, 'buy_mode', ('instant', 'order'), 'instant')
    sell_city = choice(data, 'sell_city', CITIES, city)
    sell_mode = choice(data, 'sell_mode', ('instant', 'list'), 'instant')
    if sell_city == 'Black Market' and sell_mode == 'list':
        raise ApiError('Black Market accepts immediate sales into buy orders')
    batch = integer(data, 'batches', 1, 1, 10_000)
    fee = number(data, 'station_fee', 0) * batch
    focus = boolean(data, 'focus')
    category = crafting_category(market, row['item'])
    local = 0.18 + (0.4 if category and REFINING.get(city) == category else
                    0.15 if category in SPECIALTIES.get(city, ()) else 0)
    if confirmed is None:
        confirmed = bonuses(market)
    active = [event['bonus_pct'] for event in confirmed['entries'] if event['category'] == category]
    daily = max(active, default=0) / 100
    if 'local_bonus_pct' in data:
        local = number(data, 'local_bonus_pct', low=0, high=300) / 100
    total_bonus = local + daily + (0.59 if focus else 0)
    rate = number(data, 'return_rate', 1 - 1 / (1 + total_bonus), 0, 0.95)
    overrides = data.get('material_prices', {})
    if not isinstance(overrides, dict):
        raise ApiError('material_prices must be an object keyed by item identifier')
    normalized = {}
    for item in overrides:
        linked = market.lookup(item, required=False)
        normalized[linked['item'] if linked else item] = number(overrides, item, low=1)
    fees = fee_policy(data)
    setup_rate = fees['setup'] if buy_mode == 'order' else 0
    materials, unsupported = material_plan(market, recipe, buy_city, batch, rate, normalized, buy_mode, setup_rate)
    missing = [material['item'] for material in materials if material['cost'] is None]
    quantity = as_int(recipe, '@amountcrafted', 1) * batch
    recipe_silver = as_int(recipe, '@silver') * batch
    order_fee = sum(material['order_fee'] for material in materials)
    cash = (None if missing or unsupported else
            sum(material['gross_cost'] for material in materials) + recipe_silver + fee + order_fee)
    total = None if missing or unsupported else sum(material['cost'] for material in materials) + recipe_silver + fee
    sell_setup = fees['setup'] if sell_mode == 'list' else 0
    sale_price = number(data, 'sale_unit_price', low=1) if data.get('sale_unit_price') is not None else None
    gross_sale = None
    sale_source = 'entered' if sale_price is not None else 'unavailable'
    if sale_price is None and sell_mode == 'instant':
        levels = market.depth(row['item'], sell_city, qual, 'buy')
        if levels and sum(level['amount'] for level in levels) >= quantity:
            gross_sale = fill([(level['price'], level['amount']) for level in levels], quantity)
            sale_price = gross_sale / quantity
            sale_source = 'orderbook'
        elif levels is None:
            quote = market.latest_quote(row['item'], sell_city, qual, BUY)
            if quote:
                sale_price, sale_source = quote['price'], 'indicative'
    elif sale_price is None:
        quote = market.latest_quote(row['item'], sell_city, qual, SELL)
        if quote:
            sale_price, sale_source = quote['price'], 'indicative'
    if gross_sale is None and sale_price is not None:
        gross_sale = quantity * sale_price
    net = None if gross_sale is None else gross_sale - charge(gross_sale, fees['tax']) - charge(gross_sale, sell_setup)
    break_even = None
    if total is not None and quantity and total >= 0:
        break_even = ceil(total / (quantity * (1 - float(fees['tax'] + sell_setup))))
        while break_even * quantity - charge(break_even * quantity, fees['tax']) - charge(break_even * quantity, sell_setup) < total:
            break_even += 1
    ready, ready_source = price_for(market, row['item'], city if buy_city == 'best' else buy_city,
                                    qual, quantity, normalized)
    savings = 0
    refinements = []
    if refining:
        for material in materials:
            child = market.lookup(material['item'], required=False)
            subcategory = crafting_category(market, material['item'])
            if not child or not child['recipe'] or subcategory not in REFINING.values():
                continue
            options = json.loads(child['recipe'])
            child_recipe = options[0] if isinstance(options, list) else options
            sub_batches = ceil(material['quantity'] / as_int(child_recipe, '@amountcrafted', 1))
            # Evaluate a single refining stage at the chosen city; its own inputs use market prices.
            sub_data = dict(item=material['item'], city=city, buy_city=material['buy_city'] or city, batches=sub_batches,
                            material_prices=normalized, station_fee=number(data, 'refining_station_fee', 0))
            estimate = craft(market, sub_data, confirmed=confirmed, refining=False, include_options=False)
            base = material['gross_cost']
            alternate = estimate['total_cost']
            if base is not None and alternate is not None:
                savings += max(0, base - alternate) * (1 - material['expected_return'] / material['quantity'])
            refinements.append(dict(item=material['item'], quantity=material['quantity'], buy_cost=base,
                                    refine_cost=alternate, station_fee_entered='refining_station_fee' in data))
    result = dict(item=row['item'], ingredients=materials, output_quantity=quantity,
                total_cost=None if total is None else round(total, 2),
                cash_required=None if cash is None else round(cash, 2),
                buy_order_fee=order_fee, net_sale=None if net is None else round(net, 2),
                unit_cost=round(total / quantity, 2) if total is not None and quantity else None,
                break_even=break_even, missing_items=missing, unsupported_requirements=unsupported,
                recipe_count=len(recipes), recipe_index=choice_index, applied_return_rate=round(rate, 5),
                station_fee=fee, station_fee_entered='station_fee' in data,
                focus_points_base=as_int(recipe, '@craftingfocus') * batch if focus else 0,
                local_bonus_pct=round(local * 100, 3), daily_bonus_pct=round(daily * 100, 3),
                ready_unit_price=ready, ready_price_source=ready_source, sale_unit_price=sale_price, sale_source=sale_source,
                profit=round(net - total, 2) if net is not None and total is not None else None,
                roi_pct=pct(net, total) if net is not None and total is not None else None, refinements=refinements,
                refine_and_craft_total=round(total - savings, 2) if total is not None and refinements else None)
    if include_options:
        result['recipe_options'] = recipe_options(market, recipes)
    return result


def craft_rankings(market, data):
    city, qual = choice(data, 'city', ROUTE_CITIES, 'Bridgewatch'), quality(data)
    sell_city = choice(data, 'sell_city', CITIES, city)
    limit = integer(data, 'limit', 25, 1, 100)
    premium = boolean(data, 'premium')
    confirmed = bonuses(market)
    cutoff = sql_time(market.now - timedelta(days=2))
    depth_filter = '''OR EXISTS (SELECT 1 FROM depth_books b WHERE b.item=c.item AND b.city=? AND b.quality=?
                        AND b.received>=? AND json_array_length(b.body,'$.buy')>0)''' if 'depth_books' in market.tables else ''
    params = (sell_city, qual, BUY, cutoff)
    if depth_filter:
        params += (sell_city, qual, cutoff)
    candidates = market.db.execute(f'''SELECT c.item,c.name_ru,c.recipe FROM catalog c WHERE c.recipe IS NOT NULL
          AND (EXISTS (SELECT 1 FROM quotes q WHERE q.item=c.item AND q.city=? AND q.quality=?
                       AND q.side=? AND q.observed>=?) {depth_filter})''', params)
    results = []
    for row in candidates:
        args = dict(item=row['item'], city=city, sell_city=sell_city, quality=qual, premium=premium)
        if 'station_fee' in data:
            args['station_fee'] = data['station_fee']
        recipes = json.loads(row['recipe'])
        for index in range(len(recipes) if isinstance(recipes, list) else 1):
            estimate = craft(market, {**args, 'recipe_index': index}, confirmed=confirmed,
                             refining=False, include_options=False)
            if estimate['profit'] is None or estimate['profit'] <= 0:
                continue
            daily, _, coverage = activity(market.volumes(row['item'], sell_city, qual), market.now)
            confirmed_quantity = None
            if estimate['sale_source'] == 'orderbook' and all(
                material['price_source'] == 'orderbook' for material in estimate['ingredients']
            ):
                confirmed_quantity = estimate['output_quantity']
            results.append(dict(item=row['item'], name_ru=row['name_ru'], recipe_index=index,
                                unit_cost=estimate['unit_cost'], sell_unit=estimate['sale_unit_price'],
                                roi_pct=estimate['roi_pct'], profit=estimate['profit'],
                                unit_profit=estimate['profit'] / estimate['output_quantity'], daily_volume=daily,
                                recent_coverage=coverage, sale_source=estimate['sale_source'],
                                confirmed_quantity=confirmed_quantity,
                                station_fee_entered=estimate['station_fee_entered']))
    results.sort(key=lambda row: (-(row['daily_volume'] or 0) * row['unit_profit'], -row['unit_profit'], row['item']))
    items = results[:limit]
    options_by_item = {}
    for row in items:
        item = row['item']
        if item not in options_by_item:
            recipes = json.loads(market.lookup(item)['recipe'])
            options_by_item[item] = recipe_options(market, recipes if isinstance(recipes, list) else [recipes])
        row['recipe_options'] = options_by_item[item]
    return dict(items=items)
