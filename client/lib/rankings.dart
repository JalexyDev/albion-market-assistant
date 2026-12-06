import 'package:flutter/material.dart';

import 'api.dart';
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
  final ValueChanged<MarketItem> onItem;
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
  late Future<Json> results = fetch();
  late Future<Json> status = fetchStatus();
  bool get movementRanking => !opportunities && sort == 'change_pct';
  bool get observationRanking =>
      !opportunities && sort == 'price_observation_count';

  Future<Json> fetchStatus() => widget.api.get('status')..ignore();

  Future<Json> fetch() {
    if (opportunities) {
      return widget.api.get('opportunities', {
        'roi_target_pct': target,
        'quality': quality,
        'limit': 50,
        'max_price_age_days': stale ? 21 : 2,
      })
        ..ignore();
    }
    final range = periodRange(period, custom);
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
                    if (opportunities)
                      Select(
                        label: 'Минимум ROI',
                        value: target,
                        options: {for (var n = 30; n <= 40; n++) n: '$n%'},
                        onChanged: (value) => change(() => target = value),
                      )
                    else ...[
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
          Surface(
            padding: 8,
            child: Load(
              future: results,
              retry: () => change(() {}),
              builder: (data) {
                final items = objects(data['items']).where((item) {
                  if (movementRanking) {
                    final change = _rankingChange(item);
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
                    for (final entry in items)
                      _RankingRow(
                        entry,
                        opportunities: opportunities,
                        quality: quality,
                        onItem: widget.onItem,
                        onTrade: widget.onTrade,
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      );
}

num? _rankingChange(Json entry) =>
    entry['change_status'] == 'insufficient_history'
        ? null
        : number(entry['change_pct']);

class _RankingRow extends StatelessWidget {
  const _RankingRow(
    this.entry, {
    required this.opportunities,
    required this.quality,
    required this.onItem,
    required this.onTrade,
  });
  final Json entry;
  final bool opportunities;
  final int quality;
  final ValueChanged<MarketItem> onItem;
  final ValueChanged<TradeSelection> onTrade;

  @override
  Widget build(BuildContext context) {
    final item = MarketItem.fromJson(entry);
    final buy = string(entry['buy_city']);
    final sell = string(entry['sell_city']);
    final delta = _rankingChange(entry);
    final old = entry['freshness'] == 'stale' || entry['stale'] == true;
    final confirmed = number(entry['confirmed_quantity'])?.toInt();
    final listing = entry['estimated_daily_listing_limit'];
    final dailyVolume = entry['typical_daily_volume'];
    final volumeDays = entry['recent_volume_days'];
    final volumeWindow = entry['recent_volume_window_days'];
    final historyCount = entry['history_point_count'];
    return ListTile(
      leading: ItemIcon(item),
      title: Text(item.title),
      subtitle: Text(
        opportunities
            ? [
                'Покупка в ${cityName(buy)} · ${amount(entry['buy_unit'])}',
                'Мгновенная продажа в ${cityName(sell)} · ${amount(entry['sell_unit'])}',
                if (confirmed != null)
                  'Мгновенно по стакану ${amount(confirmed)} шт.'
                else
                  'Объём по стакану неизвестен',
                if (sell != 'Black Market')
                  listing == null
                      ? 'Мало данных для оценки выставления'
                      : 'Оценка выставления ${amount(listing)} шт./день',
                if (dailyVolume != null)
                  'Оборот ${amount(dailyVolume)} шт./день'
                      '${volumeDays != null && volumeWindow != null ? ' · данные за ${amount(volumeDays)} из ${amount(volumeWindow)} дн.' : ''}',
              ].join('\n')
            : [
                'От средней ${percent(entry['deviation_pct'])} · продано ${amount(entry['volume'])} шт.${old ? ' · устарело' : ''}',
                'Обновлений котировок ${amount(entry['price_observation_count'])}',
                if (historyCount != null)
                  'Точек истории продаж ${amount(historyCount)}',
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
      onTap: opportunities
          ? () => onTrade(TradeSelection(
                item: item,
                buyCity: buy,
                sellCity: sell,
                sellMode: 'instant',
                quality: quality,
                quantity: confirmed?.clamp(1, 1000000).toInt() ?? 1,
              ))
          : () => onItem(item),
    );
  }
}
