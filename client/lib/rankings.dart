import 'package:flutter/material.dart';

import 'api.dart';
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
  final void Function(MarketItem, String, String, int) onTrade;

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
  int target = 30;
  late Future<Json> results = fetch();
  late Future<Json> status = widget.api.get('status');
  bool get movementRanking => !opportunities && sort == 'change_pct';

  Future<Json> fetch() {
    if (opportunities) {
      return widget.api.get('opportunities', {
        'roi_target_pct': target,
        'quality': quality,
        'limit': 50,
        'max_price_age_days': stale ? 21 : 2,
      });
    }
    final range = periodRange(period, custom);
    return widget.api.get('rankings', {
      'city': city,
      'quality': quality,
      'sort': sort,
      'order': movementRanking && drops ? 'asc' : 'desc',
      'from': range.start.toUtc().toIso8601String(),
      'to': range.end.toUtc().toIso8601String(),
      'include_stale': stale,
      'limit': 50,
    });
  }

  void change(VoidCallback update) => setState(() {
        update();
        results = fetch();
      });

  @override
  Widget build(BuildContext context) => PageBody(
        title: 'Рынок Albion Asia',
        action: OutlinedButton.icon(
          onPressed: () => change(() => status = widget.api.get('status')),
          icon: const Icon(Icons.refresh),
          label: const Text('Обновить'),
        ),
        children: [
          Surface(
            child: Load(
              future: status,
              retry: () => setState(() => status = widget.api.get('status')),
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
                    final change = number(item['change_pct']);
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
                      'За выбранный период падения цен не наблюдалось.',
                    (_, true, false) =>
                      'За выбранный период роста цен не наблюдалось.',
                    _ => 'За выбранный период нет сопоставимых наблюдений.',
                  });
                }
                return Column(
                  children: [
                    for (final entry in items)
                      _RankingRow(
                        entry,
                        opportunities: opportunities,
                        onItem: widget.onItem,
                        onTrade: (item, buy, sell) =>
                            widget.onTrade(item, buy, sell, quality),
                      ),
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
    required this.onItem,
    required this.onTrade,
  });
  final Json entry;
  final bool opportunities;
  final ValueChanged<MarketItem> onItem;
  final void Function(MarketItem, String, String) onTrade;

  @override
  Widget build(BuildContext context) {
    final item = MarketItem.fromJson(entry);
    final buy = string(entry['buy_city']);
    final sell = string(entry['sell_city']);
    final delta = number(entry['change_pct']);
    final old = entry['freshness'] == 'stale' || entry['stale'] == true;
    return ListTile(
      leading: ItemIcon(item),
      title: Text(item.title),
      subtitle: Text(
        opportunities
            ? 'Покупка в ${cityName(buy)} · ${amount(entry['buy_unit'])}\nПродажа в ${cityName(sell)} · ${amount(entry['sell_unit'])}'
            : 'От средней ${percent(entry['deviation_pct'])} · продано ${amount(entry['volume'])}${old ? ' · устарело' : ''}',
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
      onTap: () => opportunities ? onTrade(item, buy, sell) : onItem(item),
    );
  }
}
