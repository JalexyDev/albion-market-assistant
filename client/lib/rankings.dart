import 'package:flutter/material.dart';

import 'api.dart';
import 'catalog.dart';
import 'trades.dart';
import 'ui.dart';

class RankingsScreen extends StatefulWidget {
  const RankingsScreen({
    super.key,
    required this.api,
    required this.onItem,
    required this.onTrade,
  });
  final MarketApi api;
  final ValueChanged<CatalogSelection> onItem;
  final ValueChanged<TradeSelection> onTrade;

  @override
  State<RankingsScreen> createState() => _RankingsScreenState();
}

class _RankingsScreenState extends State<RankingsScreen> {
  String city = 'Bridgewatch';
  int quality = 1;
  String sort = 'change_pct';
  int period = 1;
  DateTimeRange? custom;
  bool stale = false;
  bool opportunities = false;
  bool drops = false;
  bool fewUpdatesFirst = false;
  int target = 30;
  final quantity = TextEditingController(text: '1');
  bool premium = false;
  DateTimeRange? fetchedRange;
  late Future<Json> results = fetch();
  late Future<Json> status = fetchStatus();
  bool get movementRanking => !opportunities && sort == 'change_pct';
  bool get observationRanking =>
      !opportunities && sort == 'price_observation_count';
  int get maxAge => stale ? 21 : 2;
  int? get routeQuantity {
    final count = int.tryParse(quantity.text.trim());
    return count == null || count < 1 || count > 1000000 ? null : count;
  }

  Future<Json> fetchStatus() => widget.api.get('status')..ignore();

  Future<Json> fetch() {
    if (opportunities) {
      final count = routeQuantity;
      if (count == null) return Future.value(const <String, dynamic>{});
      return widget.api.get('opportunities', {
        'roi_target_pct': target,
        'quality': quality,
        'quantity': count,
        'premium': premium,
        'limit': 50,
        'max_price_age_days': maxAge,
      })
        ..ignore();
    }
    final range = fetchedRange = periodRange(period, custom);
    return widget.api.get('rankings', {
      'city': city,
      'quality': quality,
      'sort': sort,
      'order':
          (movementRanking && drops) || (observationRanking && fewUpdatesFirst)
              ? 'asc'
              : 'desc',
      'from': range.start.toUtc().toIso8601String(),
      'to': range.end.toUtc().toIso8601String(),
      'include_stale': stale,
      'limit': 50,
    })
      ..ignore();
  }

  void change(VoidCallback update) => setState(() {
        update();
        results = fetch();
      });

  void openItem(Json entry) => widget.onItem(CatalogSelection(
        item: MarketItem.fromJson(entry),
        city: city,
        quality: quality,
        period: period,
        customPeriod: custom,
        range: fetchedRange!,
      ));

  void openOpportunity(Json entry) => widget.onTrade(TradeSelection(
        item: MarketItem.fromJson(entry),
        buyCity: string(entry['buy_city']),
        sellCity: string(entry['sell_city']),
        buyMode: string(entry['buy_mode'], 'instant'),
        sellMode: string(entry['sell_mode'], 'instant'),
        quality: number(entry['quality'])?.toInt() ?? quality,
        quantity: number(entry['quantity'])?.toInt() ?? routeQuantity,
        premium: premium,
        roiTarget: target,
        maxAge: maxAge,
      ));

  @override
  void dispose() {
    quantity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
        title: 'Рынок Albion Asia',
        action: OutlinedButton.icon(
          onPressed: () => change(() => status = fetchStatus()),
          icon: const Icon(Icons.refresh),
          label: const Text('Обновить'),
        ),
        children: [
          Surface(
            child: Load(
              future: status,
              retry: () => setState(() {
                status = fetchStatus();
              }),
              builder: (data) => Fields(
                minimum: 135,
                children: [
                  Metric(
                    'Последний сбор',
                    dateValue(data['last_collected_at'], time: true),
                  ),
                  Metric('Предметов', amount(data['catalog_count'])),
                  Metric('Котировок', amount(data['quote_count'])),
                  Metric('Уровней стакана', amount(data['depth_count'])),
                ],
              ),
            ),
          ),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('Движение цен'),
                      selected: !opportunities,
                      onSelected: (_) => change(() => opportunities = false),
                    ),
                    ChoiceChip(
                      label: const Text('Маршруты закупки'),
                      selected: opportunities,
                      onSelected: (_) => change(() => opportunities = true),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Fields(
                  children: [
                    if (opportunities) ...[
                      Select(
                        label: 'Цель ROI',
                        value: target,
                        options: {for (var n = 30; n <= 40; n++) n: '$n%'},
                        onChanged: (value) => change(() => target = value),
                      ),
                      NumField(
                        label: 'Количество',
                        controller: quantity,
                        onChanged: (_) => change(() {}),
                      ),
                    ] else ...[
                      Select(
                        label: 'Рынок',
                        value: city,
                        options: cities,
                        onChanged: (value) => change(() => city = value),
                      ),
                      Select(
                        label: 'Сортировка',
                        value: sort,
                        options: const {
                          'change_pct': 'Изменение цены',
                          'deviation_pct': 'Отклонение от средней',
                          'volume': 'Продано, шт.',
                          'price_observation_count': 'Обновления котировок',
                        },
                        onChanged: (value) => change(() => sort = value),
                      ),
                    ],
                    Select(
                      label: 'Качество',
                      value: quality,
                      options: qualities,
                      onChanged: (value) => change(() => quality = value),
                    ),
                  ],
                ),
                if (opportunities) ...[
                  SwitchListTile(
                    value: premium,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Premium'),
                    onChanged: (value) => change(() => premium = value),
                  ),
                  if (routeQuantity == null)
                    const Text(
                      'Введите целое количество от 1 до 1 000 000.',
                      style: TextStyle(color: negativeInk),
                    ),
                ],
                if (movementRanking) ...[
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    ChoiceChip(
                      label: const Text('Топ роста'),
                      selected: !drops,
                      onSelected: (_) => change(() => drops = false),
                    ),
                    ChoiceChip(
                      label: const Text('Топ падения'),
                      selected: drops,
                      onSelected: (_) => change(() => drops = true),
                    ),
                  ]),
                ],
                if (observationRanking) ...[
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    ChoiceChip(
                      label: const Text('Сначала больше обновлений'),
                      selected: !fewUpdatesFirst,
                      onSelected: (_) => change(() => fewUpdatesFirst = false),
                    ),
                    ChoiceChip(
                      label: const Text('Сначала меньше обновлений'),
                      selected: fewUpdatesFirst,
                      onSelected: (_) => change(() => fewUpdatesFirst = true),
                    ),
                  ]),
                ],
                if (!opportunities) ...[
                  const SizedBox(height: 10),
                  PeriodControl(
                    selected: period,
                    custom: custom,
                    onChanged: (index, range) => change(() {
                      period = index;
                      custom = range;
                    }),
                  ),
                ],
                const SizedBox(height: 12),
                FilterChip(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                  label: Text(
                    opportunities
                        ? 'Котировки старше 2 дней'
                        : 'Показывать устаревшие',
                  ),
                  selected: stale,
                  onSelected: (value) => change(() => stale = value),
                ),
              ],
            ),
          ),
          if (!opportunities || routeQuantity != null)
            Surface(
              padding: 8,
              child: Load(
                future: results,
                retry: () => change(() {}),
                builder: (data) {
                  final items = objects(data['items']).where((item) {
                    if (movementRanking) {
                      final change = marketChange(item);
                      if (change == null || (drops ? change >= 0 : change <= 0))
                        return false;
                    }
                    final time = stamp(
                      item['observed_at'] ?? item['latest_observed_at'],
                    );
                    final tooOld = time != null &&
                        DateTime.now().toUtc().difference(time) >
                            const Duration(days: 21);
                    return stale ||
                        (item['freshness'] != 'stale' &&
                            item['stale'] != true &&
                            !tooOld);
                  }).toList();
                  if (items.isEmpty) {
                    return Empty(
                        switch ((opportunities, movementRanking, drops)) {
                      (true, _, _) =>
                        'Для этих параметров подходящих маршрутов пока нет.',
                      (_, true, true) =>
                        'За выбранный период нет данных о падении цен.',
                      (_, true, false) =>
                        'За выбранный период нет данных о росте цен.',
                      _ => 'За выбранный период нет сопоставимых наблюдений.',
                    });
                  }
                  return Column(
                    children: [
                      for (final (index, entry) in items.indexed) ...[
                        if (index > 0) const Divider(height: 1),
                        _RankingRow(
                          entry,
                          opportunities: opportunities,
                          onTap: opportunities
                              ? () => openOpportunity(entry)
                              : () => openItem(entry),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
        ],
      );
}

class _RankingRow extends StatelessWidget {
  const _RankingRow(
    this.entry, {
    required this.opportunities,
    required this.onTap,
  });
  final Json entry;
  final bool opportunities;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final item = MarketItem.fromJson(entry);
    final buy = string(entry['buy_city']);
    final sell = string(entry['sell_city']);
    final delta = marketChange(entry);
    final old = entry['freshness'] == 'stale' || entry['stale'] == true;
    final confirmed = number(entry['confirmed_quantity'])?.toInt();
    final listing = entry['estimated_daily_listing_limit'];
    final dailyVolume = entry['typical_daily_volume'];
    final volumeDays = entry['recent_volume_days'];
    final volumeWindow = entry['recent_volume_window_days'];
    final historyCount = entry['history_point_count'];
    final volume = number(entry['volume']);
    final requested = number(entry['quantity']);
    final calculated = number(entry['calculated_quantity']);
    final saleTax = object(entry['fees'])['sale_tax'];
    final indicative = entry['depth_status'] == 'indicative';
    return ListTile(
      leading: ItemIcon(item),
      title: Text(item.title),
      subtitle: Text(
        opportunities
            ? [
                'Мгновенная покупка в ${cityName(buy)} · ${amount(entry['buy_unit'])}',
                'Мгновенная продажа в ${cityName(sell)} · ${amount(entry['sell_unit'])}',
                'Затраты на закупку ${amount(entry['cost'])} · налог с продажи ${amount(saleTax)} · чистая выручка ${amount(entry['proceeds'])}',
                if (calculated != null)
                  'Прибыль ${amount(entry['profit'])} · '
                      '${calculated == requested ? '${amount(calculated)} шт.' : 'расчёт на ${amount(calculated)} из ${amount(requested)} шт.'}',
                if (indicative) 'Ориентир по котировке',
                if (confirmed != null)
                  'Общая глубина двух стаканов ${amount(confirmed)} шт.'
                else
                  'Объём по стакану не подтверждён',
                if (sell != 'Black Market')
                  listing == null
                      ? 'Мало данных для оценки выставления'
                      : 'Оценка выставления ${amount(listing)} шт./день',
                if (dailyVolume != null)
                  'Оборот ${amount(dailyVolume)} шт./день'
                      '${volumeDays != null && volumeWindow != null ? ' · данные за ${amount(volumeDays)} из ${amount(volumeWindow)} дн.' : ''}',
              ].join('\n')
            : [
                'От средней ${percent(entry['deviation_pct'])}'
                    '${volume != null && historyCount != 0 ? ' · продано ${amount(volume)} шт.' : ''}'
                    '${old ? ' · устарело' : ''}',
                if (volume == null || historyCount == 0)
                  'Нет данных о продажах за период',
                'Обновлений котировок ${amount(entry['price_observation_count'])}',
                if (historyCount != null)
                  'Точек истории продаж ${amount(historyCount)}',
                if (entry['raw_change_pct'] is num)
                  'По первой и последней цене ${percent(entry['raw_change_pct'])}',
              ].join('\n'),
      ),
      trailing: opportunities
          ? Text(
              percent(entry['roi_pct']),
              style: TextStyle(
                color: movementColor(number(entry['roi_pct'])),
                fontWeight: FontWeight.w600,
              ),
            )
          : MovementValue(delta),
      onTap: onTap,
    );
  }
}
