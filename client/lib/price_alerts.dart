import 'package:flutter/material.dart';

import 'api.dart';
import 'ui.dart';

class WatchPriceButton extends StatelessWidget {
  const WatchPriceButton({
    super.key,
    required this.api,
    required this.item,
    this.city,
    this.quality,
    this.premium = true,
  });

  final MarketApi api;
  final MarketItem item;
  final String? city;
  final int? quality;
  final bool premium;

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: () async {
          final saved = await showPriceWatchEditor(
            context,
            api,
            item: item,
            city: city,
            quality: quality,
            premium: premium,
          );
          if (saved == true && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                  content: Text('Товар добавлен в раздел «Мои товары».')),
            );
          }
        },
        icon: const Icon(Icons.bookmark_add_outlined),
        label: const Text('Следить за ценой'),
      );
}

class PriceWatchesScreen extends StatefulWidget {
  const PriceWatchesScreen({
    super.key,
    required this.api,
    required this.active,
    required this.onChart,
  });

  final MarketApi api;
  final bool active;
  final ValueChanged<Json> onChart;

  @override
  State<PriceWatchesScreen> createState() => _PriceWatchesScreenState();
}

class _PriceWatchesScreenState extends State<PriceWatchesScreen> {
  late Future<Json> data = widget.api.get('price-watches');
  final deleting = <Object?>{};

  void refresh() => setState(() {
        data = widget.api.get('price-watches');
      });

  @override
  void didUpdateWidget(PriceWatchesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active)
      data = widget.api.get('price-watches');
  }

  Future<void> open(Json watch) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _WatchDetails(
          api: widget.api,
          watch: watch,
          onChart: widget.onChart,
        ),
      ),
    );
    if (mounted) refresh();
  }

  Future<void> edit([Json? watch]) async {
    final saved =
        await showPriceWatchEditor(context, widget.api, existing: watch);
    if (saved == true && mounted) refresh();
  }

  Future<void> remove(Json watch, {bool all = false}) async {
    final id = all ? watch['item'] : watch['id'];
    if (all) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Прекратить отслеживание?'),
          content: Text(MarketItem.fromJson(watch).variantTitle),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Прекратить на всех рынках'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => deleting.add(id));
    try {
      await widget.api.post('price-watches/remove', {all ? 'item' : 'id': id});
      if (mounted) refresh();
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } finally {
      if (mounted) setState(() => deleting.remove(id));
    }
  }

  List<Widget> actions(Json watch) => [
        TextButton.icon(
          onPressed: () => open(watch),
          icon: const Icon(Icons.chevron_right),
          label: const Text('Открыть товар'),
        ),
        IconButton(
          tooltip: 'Изменить отслеживание',
          onPressed: deleting.contains(watch['id']) ? null : () => edit(watch),
          icon: const Icon(Icons.edit_outlined),
        ),
        IconButton(
          tooltip: 'Прекратить отслеживание',
          onPressed:
              deleting.contains(watch['id']) ? null : () => remove(watch),
          icon: const Icon(Icons.notifications_off_outlined),
        ),
      ];

  @override
  Widget build(BuildContext context) => PageBody(
        title: 'Мои товары',
        action: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            IconButton(
                tooltip: 'Обновить товары',
                onPressed: refresh,
                icon: const Icon(Icons.refresh)),
            FilledButton.icon(
              onPressed: edit,
              icon: const Icon(Icons.add),
              label: const Text('Добавить товар'),
            ),
          ],
        ),
        children: [
          Load<Json>(
            future: data,
            retry: refresh,
            builder: (result) {
              final watches = objects(result['watches']);
              final groups = <String, List<Json>>{};
              for (final watch in watches) {
                (groups[string(watch['item'])] ??= []).add(watch);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (watches.isEmpty)
                    const Empty(
                        'Добавьте предмет и укажите, сколько хотите продать.'),
                  for (final rows in groups.values)
                    if (rows.length == 1)
                      _WatchCard(
                        row: rows.single,
                        subtitle: _watchStatus(rows.single),
                        actions: actions(rows.single),
                      )
                    else
                      _WatchGroup(
                        rows: rows,
                        actions: actions,
                        remove: deleting.contains(rows.first['item'])
                            ? null
                            : () => remove(rows.first, all: true),
                      ),
                ],
              );
            },
          ),
        ],
      );
}

class _WatchGroup extends StatelessWidget {
  const _WatchGroup({required this.rows, required this.actions, this.remove});

  final List<Json> rows;
  final List<Widget> Function(Json) actions;
  final VoidCallback? remove;

  @override
  Widget build(BuildContext context) {
    final item = MarketItem.fromJson(rows.first);
    final markets = rows.map((row) => row['city']).toSet();
    final byQuality = <int, List<Json>>{};
    for (final row in rows) {
      final quality = number(row['quality'])?.toInt() ?? 1;
      (byQuality[quality] ??= []).add(row);
    }
    final grades = byQuality.keys.toList()..sort();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Surface(
        padding: 6,
        child: ExpansionTile(
          key: PageStorageKey('watch-${item.id}'),
          leading: ItemIcon(item),
          title: Text(item.variantTitle),
          subtitle:
              Text('Рынков: ${markets.length} · качеств: ${grades.length}'),
          children: [
            for (final grade in grades)
              _WatchQuality(
                key: PageStorageKey('watch-${item.id}-$grade'),
                grade: grade,
                rows: byQuality[grade]!,
                actions: actions,
                expanded: grades.length == 1,
              ),
            TextButton(
              onPressed: remove,
              child: const Text('Прекратить отслеживание предмета'),
            ),
          ],
        ),
      ),
    );
  }
}

class _WatchQuality extends StatelessWidget {
  const _WatchQuality({
    super.key,
    required this.grade,
    required this.rows,
    required this.actions,
    required this.expanded,
  });

  final int grade;
  final List<Json> rows;
  final List<Widget> Function(Json) actions;
  final bool expanded;

  num? netUnit(Json row) {
    final proceeds = number(row['proceeds']);
    final quantity = number(row['quantity']);
    return proceeds != null && quantity != null && quantity > 0
        ? proceeds / quantity
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final ordered = [...rows]
      ..sort((a, b) => (netUnit(b) ?? -1).compareTo(netUnit(a) ?? -1));
    final best = ordered.first;
    final unit = netUnit(best);
    return ExpansionTile(
      initiallyExpanded: expanded,
      title: Text(qualityName(grade)),
      subtitle: Text(unit == null
          ? 'Нет свежей цены на всю партию'
          : '${cityName(best['city'])} · ${amount(unit)} за шт. после налога'),
      children: [
        for (final row in ordered)
          ListTile(
            title: Text(cityName(row['city'])),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${amount(row['quantity'])} шт. · ${_watchStatus(row)}'),
                if (row['proceeds'] != null)
                  Text('За партию после налога: ${amount(row['proceeds'])}'),
                Wrap(children: actions(row)),
              ],
            ),
          ),
      ],
    );
  }
}

class PriceNotificationsScreen extends StatefulWidget {
  const PriceNotificationsScreen({super.key, required this.api});

  final MarketApi api;

  @override
  State<PriceNotificationsScreen> createState() =>
      _PriceNotificationsScreenState();
}

class _PriceNotificationsScreenState extends State<PriceNotificationsScreen> {
  late Future<Json> data = widget.api.get('price-alerts');

  void refresh() => setState(() {
        data = widget.api.get('price-alerts');
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Уведомления'),
          actions: [
            IconButton(
                tooltip: 'Обновить уведомления',
                onPressed: refresh,
                icon: const Icon(Icons.refresh)),
          ],
        ),
        body: SafeArea(
          top: false,
          child: PageBody(
            title: 'Сигналы по ценам',
            children: [
              Load<Json>(
                future: data,
                retry: refresh,
                builder: (result) {
                  final alerts = objects(result['alerts']);
                  if (alerts.isEmpty) return const Empty('Сигналов пока нет.');
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final alert in alerts)
                        _WatchCard(
                          row: alert,
                          subtitle: '↑ +${percent(alert['growth_pct'])} · '
                              '${amount(alert['unit_price'])} за шт. · медиана ${amount(alert['baseline'])}\n'
                              '${amount(alert['proceeds'])} серебра за партию после налога\n'
                              'Снимок заявок от ${dateValue(alert['observed_at'], time: true)}',
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      );
}

String _watchStatus(Json watch) {
  final threshold = 'Порог +${percent(watch['threshold_pct'])}';
  final reading = switch (watch['status']) {
    'above' || 'below' => '${watch['status'] == 'above' ? '↑ +' : 'Изменение: '}'
        '${percent(watch['growth_pct'])} · ${amount(watch['unit_price'])} за шт.',
    'low_volume' => 'В свежих заявках только ${amount(watch['available'])} шт.',
    'no_orders' => 'Ждём свежие заявки на покупку.',
    'no_history' => 'Нужно хотя бы три дня с продажами за неделю.',
    _ => 'Ждём первую проверку.',
  };
  return '$threshold\n$reading';
}

class _WatchCard extends StatelessWidget {
  const _WatchCard(
      {required this.row, required this.subtitle, this.actions = const []});

  final Json row;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final item = MarketItem.fromJson(row);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Surface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ItemIcon(item),
                const SizedBox(width: 10),
                Expanded(
                    child: Text(item.variantTitle,
                        style: Theme.of(context).textTheme.titleMedium)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
                '${cityName(row['city'])} · ${qualityName(row['quality'])} · ${amount(row['quantity'])} шт.'),
            const SizedBox(height: 4),
            Text(subtitle),
            if (actions.isNotEmpty)
              Wrap(alignment: WrapAlignment.end, children: actions),
          ],
        ),
      ),
    );
  }
}

class _WatchDetails extends StatefulWidget {
  const _WatchDetails(
      {required this.api, required this.watch, required this.onChart});

  final MarketApi api;
  final Json watch;
  final ValueChanged<Json> onChart;

  @override
  State<_WatchDetails> createState() => _WatchDetailsState();
}

class _WatchDetailsState extends State<_WatchDetails> {
  late Future<Json> detail = load();
  String? craftCity;
  String? buyCity;
  int recipe = 0;
  bool focus = false;
  num? stationFee;
  final station = TextEditingController();
  String? error;

  Future<Json> load() => widget.api.get('price-watches/detail', {
        'id': widget.watch['id'],
        'craft_city': craftCity,
        'buy_city': buyCity,
        'recipe_index': recipe,
        'focus': focus,
        'station_fee': stationFee,
      });

  void refresh() => setState(() {
        detail = load();
      });

  @override
  void dispose() {
    station.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(MarketItem.fromJson(widget.watch).title)),
        body: SafeArea(
          top: false,
          child: PageBody(
            title: 'Цена и производство',
            action: IconButton(
                tooltip: 'Обновить товар',
                onPressed: refresh,
                icon: const Icon(Icons.refresh)),
            children: [
              Load<Json>(
                future: detail,
                retry: refresh,
                builder: (result) {
                  final watch = object(result['watch']);
                  final market = object(result['market']);
                  final production = object(result['production']);
                  final change = number(market['avg_change_pct']);
                  final days = number(market['history_days']) ?? 0;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _WatchCard(
                        row: watch,
                        subtitle:
                            'Порог уведомления +${percent(watch['threshold_pct'])} к недельной медиане',
                        actions: [
                          TextButton.icon(
                            onPressed: () async {
                              final saved = await showPriceWatchEditor(
                                  context, widget.api,
                                  existing: watch);
                              if (saved == true && mounted) refresh();
                            },
                            icon: const Icon(Icons.edit_outlined),
                            label: const Text('Настройки подписки'),
                          ),
                        ],
                      ),
                      Surface(
                        title: 'Рынок продажи',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Fields(
                              minimum: 140,
                              children: [
                                Metric('Цена продажи за шт.',
                                    amount(market['unit_price'])),
                                Metric('Средняя за 7 дней',
                                    amount(market['avg_price'])),
                                Metric(
                                  'Отличие от средней',
                                  change == null
                                      ? '—'
                                      : '${change > 0 ? '↑ +' : change < 0 ? '↓ ' : ''}${percent(change)}',
                                  tone: change == null || change == 0
                                      ? accentInk
                                      : change > 0
                                          ? positiveInk
                                          : negativeInk,
                                ),
                                Metric('Выручка после налога',
                                    amount(market['proceeds'])),
                              ],
                            ),
                            const SizedBox(height: 10),
                            if (market['unit_price'] == null)
                              Text(
                                  'Свежих заявок хватает на ${amount(market['available'])} шт. из ${amount(watch['quantity'])}.')
                            else
                              Text(
                                  'Данные о заявках от ${dateValue(market['observed_at'], time: true)}.'),
                            if (days > 0)
                              Text(
                                  'Продажи за ${amount(days)} из 7 дней · ${amount(market['volume'])} шт. · '
                                  'мин.–макс. дневной цены ${amount(market['min_price'])}–${amount(market['max_price'])}.')
                            else
                              const Text('Нет наблюдений продаж за неделю.'),
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onChart(watch);
                              },
                              icon: const Icon(Icons.show_chart),
                              label: const Text('Открыть графики'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (production['status'] == 'ok')
                        productionView(production)
                      else if (production.isNotEmpty)
                        Empty(production['status'] == 'quantity_limit'
                            ? 'Для расчёта этой партии нужно больше 10 000 циклов крафта. Уменьшите размер партии.'
                            : 'Этот рецепт нельзя рассчитать по рыночным данным.')
                      else
                        const Text('Для этого предмета нет рецепта крафта.'),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      );

  Widget productionView(Json result) {
    final options = objects(result['recipe_options']);
    final availableCities = {...cities}..remove('Black Market');
    final instant = object(result['instant']);
    final order = object(result['order']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Surface(
          title: 'Производство',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '${amount(result['batches'])} циклов крафта · выход ${amount(instant['output_quantity'])} шт. · '
                  'возврат материалов ${percent((number(instant['applied_return_rate']) ?? 0) * 100)}'),
              const SizedBox(height: 12),
              Fields(
                minimum: 180,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Select<String>(
                    label: 'Город крафта',
                    value: craftCity ?? string(result['city']),
                    options: availableCities,
                    onChanged: (value) => setState(() {
                      buyCity ??= string(result['buy_city']);
                      craftCity = value;
                    }),
                  ),
                  Select<String>(
                    label: 'Рынок материалов',
                    value: buyCity ?? string(result['buy_city']),
                    options: {
                      'best': 'Лучшие цены по городам',
                      ...availableCities
                    },
                    onChanged: (value) => setState(() => buyCity = value),
                  ),
                  NumField(
                      label: 'Станция за цикл, серебро',
                      controller: station,
                      decimal: true),
                  if (options.length > 1)
                    Select<int>(
                      label: 'Рецепт',
                      value: recipe,
                      options: {
                        for (final option in options)
                          number(option['index'])?.toInt() ?? 0: objects(
                                  option['materials'])
                              .map((row) =>
                                  '${amount(row['quantity'])} × ${MarketItem.fromJson(row).title}')
                              .join(', '),
                      },
                      onChanged: (value) => setState(() => recipe = value),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  MarketSwitch(
                      label: 'Фокус',
                      value: focus,
                      onChanged: (value) => setState(() => focus = value)),
                  OutlinedButton(
                    onPressed: () {
                      final entered = station.text.trim();
                      final value = parseAmount(entered);
                      if (entered.isNotEmpty &&
                          (value == null ||
                              !value.isFinite ||
                              value < 0 ||
                              value > 1000000000)) {
                        setState(() => error =
                            'Введите плату за станцию от 0 до 1 000 000 000.');
                        return;
                      }
                      setState(() {
                        error = null;
                        stationFee = value;
                        detail = load();
                      });
                    },
                    child: const Text('Пересчитать'),
                  ),
                ],
              ),
              if (error != null) Text(error!),
              if (instant['station_fee_entered'] != true)
                const Text('Плата за станцию пока не указана.'),
              if (result['buy_city'] == 'best')
                const Text(
                    'Расчёт может закупать материалы в разных городах. Перевозка не включена.'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Fields(
          minimum: 340,
          children: [
            _ProductionEstimate(title: 'Купить материалы сразу', data: instant),
            _ProductionEstimate(
                title: 'Купить материалы по ордерам', data: order, order: true),
          ],
        ),
      ],
    );
  }
}

class _ProductionEstimate extends StatelessWidget {
  const _ProductionEstimate(
      {required this.title, required this.data, this.order = false});

  final String title;
  final Json data;
  final bool order;

  @override
  Widget build(BuildContext context) {
    final ingredients = objects(data['ingredients']);
    final profit = number(data['profit']);
    final indicative = data['sale_source'] == 'indicative' ||
        ingredients.any((item) => item['price_source'] == 'indicative');
    return Surface(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Metric('Серебро для закупки и крафта', amount(data['cash_required'])),
          Metric('Себестоимость с возвратом', amount(data['total_cost'])),
          if (order) Metric('Сбор за ордера', amount(data['buy_order_fee'])),
          Metric('Выручка после налога', amount(data['net_sale'])),
          Metric(
            order || indicative ? 'Ожидаемая прибыль' : 'Прибыль',
            amount(profit),
            tone: profit == null || profit == 0
                ? accentInk
                : profit > 0
                    ? positiveInk
                    : negativeInk,
          ),
          const SizedBox(height: 8),
          if (order)
            const Text(
                'Цена равна лучшей свежей заявке на покупку. Ордер может исполниться позже.'),
          if (indicative)
            const Text('Оценка по котировке без подтверждения объёма.'),
          if (data['sale_unit_price'] == null)
            const Text('Для объёма готовой продукции нет цены продажи.'),
          if (ingredients.any((row) => row['unit_price'] == null))
            const Text('По части материалов не хватает свежих цен или объёма.'),
          if ((data['unsupported_requirements'] as List?)?.isNotEmpty ?? false)
            const Text(
                'В рецепте есть затраты, которых нет в рыночных данных.'),
          for (final ingredient in ingredients)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: ItemIcon(MarketItem.fromJson(ingredient), size: 32),
              title: Text(MarketItem.fromJson(ingredient).title),
              subtitle: Text(
                  '${amount(ingredient['quantity'])} шт. · ${amount(ingredient['unit_price'])} за шт.'
                  '${ingredient['buy_city'] == null ? '' : ' · ${cityName(ingredient['buy_city'])}'}'),
            ),
        ],
      ),
    );
  }
}

Future<bool?> showPriceWatchEditor(
  BuildContext context,
  MarketApi api, {
  MarketItem? item,
  String? city,
  int? quality,
  bool premium = true,
  Json? existing,
}) =>
    showDialog<bool>(
      context: context,
      builder: (_) => _WatchEditor(
        api: api,
        initialItem: existing == null ? item : MarketItem.fromJson(existing),
        initialCity: existing == null ? city : string(existing['city']),
        initialQuality:
            existing == null ? quality : number(existing['quality'])?.toInt(),
        premium: existing == null ? premium : existing['premium'] == true,
        existing: existing,
      ),
    );

class _WatchEditor extends StatefulWidget {
  const _WatchEditor({
    required this.api,
    required this.initialItem,
    required this.initialCity,
    required this.initialQuality,
    required this.premium,
    required this.existing,
  });

  final MarketApi api;
  final MarketItem? initialItem;
  final String? initialCity;
  final int? initialQuality;
  final bool premium;
  final Json? existing;

  @override
  State<_WatchEditor> createState() => _WatchEditorState();
}

class _WatchEditorState extends State<_WatchEditor> {
  late MarketItem? item = widget.initialItem;
  late String city =
      cities.containsKey(widget.initialCity) ? widget.initialCity! : '*';
  late int quality =
      qualities.containsKey(widget.initialQuality) ? widget.initialQuality! : 0;
  late bool premium = widget.premium;
  late final quantity = TextEditingController(
      text: (widget.existing?['quantity'] ?? 1).toString());
  late final threshold = TextEditingController(
      text: (widget.existing?['threshold_pct'] ?? 30)
          .toString()
          .replaceAll('.', ','));
  bool saving = false;
  String? error;

  @override
  void dispose() {
    quantity.dispose();
    threshold.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final count = parseAmount(quantity.text);
    final target = parseAmount(threshold.text);
    if (item == null ||
        count is! int ||
        count < 1 ||
        count > 1000000 ||
        target == null ||
        !target.isFinite ||
        target < 1 ||
        target > 10000) {
      setState(() => error =
          'Выберите предмет. Количество — от 1 до 1 000 000, порог — от 1 до 10 000%.');
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.api.post('price-watches', {
        'item': item!.id,
        'city': city,
        'quality': quality,
        'quantity': count,
        'threshold_pct': target,
        'premium': premium,
      });
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (failure) {
      if (mounted) {
        setState(() {
          saving = false;
          error = failure.code == 'watch_limit'
              ? 'Можно отслеживать до 100 разных предметов.'
              : failure.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Следить за ценой'),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: saving || widget.existing != null
                    ? null
                    : () async {
                        final selected = await pickItem(context, widget.api);
                        if (selected != null && mounted)
                          setState(() => item = selected);
                      },
                icon: item == null
                    ? const Icon(Icons.search)
                    : ItemIcon(item!, size: 27),
                label: Text(item?.variantTitle ?? 'Выбрать предмет'),
              ),
              const SizedBox(height: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Select<String>(
                    label: 'Рынок продажи',
                    value: city,
                    options: {'*': 'Все рынки', ...cities},
                    onChanged: saving || widget.existing != null
                        ? null
                        : (value) => setState(() => city = value),
                  ),
                  Select<int>(
                    label: 'Качество',
                    value: quality,
                    options: {0: 'Все качества', ...qualities},
                    onChanged: saving || widget.existing != null
                        ? null
                        : (value) => setState(() => quality = value),
                  ),
                  NumField(label: 'Количество в партии', controller: quantity),
                  NumField(
                      label: 'Порог роста, %',
                      controller: threshold,
                      decimal: true),
                ],
              ),
              if (city == '*' || city == 'Black Market')
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text(
                      'На Чёрном рынке экипировку выкупает NPC в Карлеоне.'),
                ),
              const SizedBox(height: 10),
              MarketSwitch(
                  label: 'Премиум для расчёта налога',
                  value: premium,
                  onChanged: (value) {
                    if (!saving) setState(() => premium = value);
                  }),
              if (error != null)
                Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: const Text('Отмена')),
          FilledButton(
              onPressed: saving ? null : save,
              child: Text(saving ? 'Сохраняю…' : 'Сохранить')),
        ],
      );
}
