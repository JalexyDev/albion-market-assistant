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
                  content: Text(
                      'Отслеживание сохранено. Управление — в меню с колокольчиком.')),
            );
          }
        },
        icon: const Icon(Icons.notifications_outlined),
        label: const Text('Следить за ценой'),
      );
}

class PriceWatchesScreen extends StatefulWidget {
  const PriceWatchesScreen({super.key, required this.api});

  final MarketApi api;

  @override
  State<PriceWatchesScreen> createState() => _PriceWatchesScreenState();
}

class _PriceWatchesScreenState extends State<PriceWatchesScreen> {
  late Future<Json> data = widget.api.get('price-watches');
  final deleting = <Object?>{};

  void refresh() => setState(() => data = widget.api.get('price-watches'));

  Future<void> edit([Json? watch]) async {
    final saved =
        await showPriceWatchEditor(context, widget.api, existing: watch);
    if (saved == true && mounted) refresh();
  }

  Future<void> remove(Json watch) async {
    final id = watch['id'];
    setState(() => deleting.add(id));
    try {
      await widget.api.post('price-watches/remove', {'id': id});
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

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Отслеживание цен'),
          actions: [
            IconButton(
              tooltip: 'Обновить',
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: PageBody(
            title: 'Отслеживаемые товары',
            action: FilledButton.icon(
              onPressed: edit,
              icon: const Icon(Icons.add),
              label: const Text('Добавить товар'),
            ),
            children: [
              const Text(
                'Сигнал появляется, когда по заявкам рынка можно продать всю '
                'партию дороже обычного. База сравнения — медианная цена '
                'фактических продаж за предыдущие 7 дней с учётом объёма.',
              ),
              const SizedBox(height: 16),
              Load<Json>(
                future: data,
                retry: refresh,
                builder: (result) {
                  final watches = objects(result['watches']);
                  final alerts = objects(result['alerts']);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (watches.isEmpty)
                        const Empty(
                            'Добавьте предмет и укажите, сколько хотите продать.'),
                      for (final watch in watches)
                        _WatchCard(
                          row: watch,
                          subtitle: _watchStatus(watch),
                          actions: [
                            IconButton(
                              tooltip: 'Изменить отслеживание',
                              onPressed: deleting.contains(watch['id'])
                                  ? null
                                  : () => edit(watch),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: 'Прекратить отслеживание',
                              onPressed: deleting.contains(watch['id'])
                                  ? null
                                  : () => remove(watch),
                              icon:
                                  const Icon(Icons.notifications_off_outlined),
                            ),
                          ],
                        ),
                      const SizedBox(height: 20),
                      Text('История сигналов',
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 9),
                      if (alerts.isEmpty) const Text('Сигналов пока нет.'),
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
                    child: Text(item.title,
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
      cities.containsKey(widget.initialCity) ? widget.initialCity! : 'Caerleon';
  late int quality =
      qualities.containsKey(widget.initialQuality) ? widget.initialQuality! : 1;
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
              ? 'Можно отслеживать до 100 условий.'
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
                label: Text(item?.title ?? 'Выбрать предмет'),
              ),
              const SizedBox(height: 12),
              Fields(
                minimum: 180,
                children: [
                  Select<String>(
                    label: 'Рынок продажи',
                    value: city,
                    options: cities,
                    onChanged: saving || widget.existing != null
                        ? null
                        : (value) => setState(() => city = value),
                  ),
                  Select<int>(
                    label: 'Качество',
                    value: quality,
                    options: qualities,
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
