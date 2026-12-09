import 'package:flutter/material.dart';

import 'api.dart';
import 'trades.dart';
import 'ui.dart';

class PortfolioScreen extends StatefulWidget {
  const PortfolioScreen({super.key, required this.api, required this.onTrade});
  final MarketApi api;
  final ValueChanged<TradeSelection> onTrade;

  @override
  State<PortfolioScreen> createState() => _PortfolioScreenState();
}

class _PortfolioScreenState extends State<PortfolioScreen> {
  static const pageSize = 20;
  late Future<Json> positions = fetch();
  bool closed = false;
  bool premium = true;
  int target = 30;
  int offset = 0;

  Future<Json> fetch() => widget.api.get('portfolio', {
        'premium': premium,
        'roi_target_pct': target,
        'state': closed ? 'closed' : 'open',
        'limit': pageSize,
        'offset': offset,
      });

  void reload() => setState(() => positions = fetch());

  void filter(bool showClosed) => setState(() {
        closed = showClosed;
        offset = 0;
        positions = fetch();
      });

  Future<void> edit([Json? row]) async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PositionDialog(api: widget.api, row: row),
    );
    if (changed != true || !mounted) return;
    filter(false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(row == null ? 'Покупка добавлена' : 'Продажа записана'),
        action: row == null
            ? null
            : SnackBarAction(
                label: 'История',
                onPressed: () {
                  if (mounted) filter(true);
                },
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PageBody(
        title: 'Портфель',
        action: FilledButton.icon(
          onPressed: () => edit(),
          icon: const Icon(Icons.add),
          label: const Text('Добавить покупку'),
        ),
        children: [
          const Text(
            'Записывайте покупки из игры. По каждой позиции можно посмотреть, где и каким объёмом её выгоднее продать.',
            style: TextStyle(color: muted),
          ),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        showSelectedIcon: false,
                        style: const ButtonStyle(
                          padding: WidgetStatePropertyAll(
                            EdgeInsets.symmetric(horizontal: 8),
                          ),
                        ),
                        segments: const [
                          ButtonSegment(value: false, label: Text('В наличии')),
                          ButtonSegment(
                              value: true, label: Text('История продаж')),
                        ],
                        selected: {closed},
                        onSelectionChanged: (value) => filter(value.single),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      onPressed: reload,
                      tooltip: 'Обновить портфель',
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                if (!closed)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(top: 8),
                    title: const Text('Настройки рекомендаций'),
                    subtitle: Text(
                      'Цель +$target% · ${premium ? 'с премиумом' : 'без премиума'}',
                    ),
                    children: [
                      Fields(
                        crossAxisAlignment: WrapCrossAlignment.end,
                        children: [
                          Select(
                            label: 'Цель чистой доходности',
                            value: target,
                            options: {for (var n = 30; n <= 40; n++) n: '$n%'},
                            onChanged: (value) => setState(() {
                              target = value;
                              positions = fetch();
                            }),
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: MarketSwitch(
                              label: 'Премиум',
                              value: premium,
                              onChanged: (value) => setState(() {
                                premium = value;
                                positions = fetch();
                              }),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
              ],
            ),
          ),
          Load(
            future: positions,
            retry: reload,
            builder: (data) {
              final rows = objects(data['items']);
              final total = number(data['total'])?.toInt() ?? rows.length;
              if (rows.isEmpty)
                return Surface(
                  child: Empty(
                    closed
                        ? 'После продажи в игре нажмите «Записать продажу» на карточке предмета. Запись появится здесь.'
                        : 'В наличии пока пусто. Нажмите «Добавить покупку» и укажите предмет, количество и цену за штуку.',
                  ),
                );
              final recommendations = object(data['recommendations']);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final row in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _PositionCard(
                        row,
                        recommendation: object(
                          row['recommendation'] ??
                              recommendations[row['id'].toString()],
                        ),
                        onClose: closed ? null : () => edit(row),
                        onTrade: closed ? null : widget.onTrade,
                        premium: premium,
                        roiTarget: target,
                      ),
                    ),
                  if (total > pageSize)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: 'Предыдущая страница',
                          icon: const Icon(Icons.chevron_left),
                          onPressed: offset == 0
                              ? null
                              : () => setState(() {
                                    offset -= pageSize;
                                    positions = fetch();
                                  }),
                        ),
                        Text(
                            '${amount(offset + 1)}–${amount(offset + rows.length)} / ${amount(total)}'),
                        IconButton(
                          tooltip: 'Следующая страница',
                          icon: const Icon(Icons.chevron_right),
                          onPressed: offset + rows.length >= total
                              ? null
                              : () => setState(() {
                                    offset += pageSize;
                                    positions = fetch();
                                  }),
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
        ],
      );
}

class _PositionCard extends StatelessWidget {
  const _PositionCard(
    this.row, {
    required this.recommendation,
    this.onClose,
    this.onTrade,
    required this.premium,
    required this.roiTarget,
  });
  final Json row;
  final Json recommendation;
  final VoidCallback? onClose;
  final ValueChanged<TradeSelection>? onTrade;
  final bool premium;
  final int roiTarget;

  @override
  Widget build(BuildContext context) {
    final item = MarketItem.fromJson(row);
    final purchase = number(row['unit_cost']);
    final sale = number(row['exit_unit_price']);
    final quantity = number(row['quantity']);
    final sellCity = recommendation['sell_city'] ?? recommendation['city'];
    final sellMode = recommendation['sell_mode'];
    final batch =
        number(recommendation['suggested_batch'] ?? recommendation['batch'])
            ?.toInt();
    final decision = switch (recommendation['decision']) {
      'hold' => 'Подождать: прибыльной продажи пока не видно',
      'target_met' => 'Цель по доходности достигнута',
      'below_target' => 'Прибыль ниже вашей цели',
      _ => null,
    };
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: ItemIcon(item),
            title: Text(item.title),
            subtitle: Text(
              '${cityName(row['city'])} · ${qualityName(row['quality'])} · ${dateValue(row['opened_at'])}',
            ),
          ),
          Fields(
            children: [
              Metric(sale == null ? 'В наличии, шт.' : 'Продано, шт.',
                  amount(quantity)),
              Metric('Закупка за шт.', amount(purchase)),
              if (purchase != null && quantity != null)
                Metric('Вложено серебра', amount(purchase * quantity)),
              if (sale != null) Metric('Продажа за шт.', amount(sale)),
              if (sale != null &&
                  purchase != null &&
                  purchase > 0 &&
                  quantity != null)
                Metric(
                  'Доходность до комиссий',
                  percent((sale - purchase) / purchase * 100),
                ),
              if (sale != null)
                Metric('Дата продажи', dateValue(row['closed_at'])),
            ],
          ),
          if (onClose != null) ...[
            const Divider(),
            Text(
              sellCity == null
                  ? 'Данных для рекомендации по продаже пока нет.'
                  : 'Продажа · ${cityName(sellCity)}',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(color: accentInk),
            ),
            if (sellCity != null) ...[
              const SizedBox(height: 7),
              if (sellModes[sellMode] case final method?)
                Text(method, style: const TextStyle(color: muted)),
              if (decision != null)
                Text(decision,
                    style: TextStyle(
                      color: recommendation['decision'] == 'target_met'
                          ? positiveInk
                          : accentInk,
                    )),
              if (recommendation['status'] == 'indicative')
                Text(
                  sellMode == 'list'
                      ? 'Объём для ордера оценён по прошлым продажам.'
                      : 'Заявки на выкуп нужного объёма пока не подтверждены.',
                  style: const TextStyle(color: muted),
                ),
              Fields(
                children: [
                  Metric('Продажа за шт.', amount(recommendation['sell_unit'])),
                  Metric('Чистая прибыль', amount(recommendation['profit'])),
                  Metric('Доходность', percent(recommendation['roi_pct'])),
                  Metric(
                    'Размер партии',
                    amount(
                      recommendation['suggested_batch'] ??
                          recommendation['batch'],
                    ),
                  ),
                ],
              ),
              ListingSchedule(object(recommendation['suggested_schedule'])),
            ],
            Wrap(
              spacing: 6,
              children: [
                TextButton.icon(
                  onPressed: onTrade == null
                      ? null
                      : () => onTrade!(TradeSelection(
                            item: item,
                            buyCity: string(row['city']),
                            sellCity: sellCity is String ? sellCity : null,
                            sellMode: recommendation['sell_mode'] as String?,
                            quality: number(row['quality'])?.toInt(),
                            quantity: batch != null && batch > 0
                                ? batch
                                : quantity?.toInt(),
                            acquisition: purchase,
                            premium: premium,
                            roiTarget: roiTarget,
                          )),
                  icon: const Icon(Icons.analytics_outlined),
                  label: const Text('Рассчитать продажу'),
                ),
                TextButton.icon(
                  onPressed: onClose,
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: const Text('Записать продажу'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PositionDialog extends StatefulWidget {
  const _PositionDialog({required this.api, this.row});
  final MarketApi api;
  final Json? row;

  @override
  State<_PositionDialog> createState() => _PositionDialogState();
}

class _PositionDialogState extends State<_PositionDialog> {
  final price = TextEditingController();
  late final quantity = TextEditingController(text: closing ? '' : '1');
  MarketItem? item;
  String city = 'Bridgewatch';
  int quality = 1;
  bool sending = false;
  String? error;
  String? lastId;
  Json? lastPayload;
  bool get closing => widget.row != null;
  int get maxQuantity => number(widget.row?['quantity'])?.toInt() ?? 1000000;
  int? get count => int.tryParse(quantity.text.trim());
  num? get unit => parseAmount(price.text);

  String? validate() {
    if (!closing && item == null) return 'Выберите предмет.';
    if (count case final value? when value > 0 && value <= maxQuantity) {
      if (unit case final value? when value.isFinite && value >= 1) return null;
      return 'Цена за штуку должна быть не меньше 1 серебра.';
    }
    return 'Укажите целое количество от 1 до ${amount(maxQuantity)} шт.';
  }

  void updateForm([VoidCallback? change]) => setState(() {
        change?.call();
        error = null;
      });

  @override
  void dispose() {
    price.dispose();
    quantity.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (sending) return;
    final problem = validate();
    if (problem != null) {
      setState(() => error = problem);
      return;
    }
    final payload = closing
        ? {'id': widget.row!['id'], 'exit_unit_price': unit, 'quantity': count}
        : {
            'item': item!.id,
            'city': city,
            'quality': quality,
            'quantity': count,
            'unit_cost': unit,
          };
    if (lastPayload == null ||
        payload.entries.any(
          (field) => lastPayload![field.key] != field.value,
        )) {
      lastId = requestId();
      lastPayload = payload;
    }
    setState(() {
      sending = true;
      error = null;
    });
    try {
      await widget.api.post(closing ? 'portfolio/close' : 'portfolio', {
        ...payload,
        'request_id': lastId,
      });
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (problem) {
      if (mounted)
        setState(() {
          sending = false;
          error = problem.message;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pricePerUnit = unit;
    final quantityEntered = count;
    final total = pricePerUnit != null &&
            pricePerUnit.isFinite &&
            pricePerUnit >= 1 &&
            quantityEntered != null &&
            quantityEntered >= 1 &&
            quantityEntered <= maxQuantity
        ? pricePerUnit * quantityEntered
        : null;
    final recordedItem = closing ? MarketItem.fromJson(widget.row!) : item;
    return PopScope(
      canPop: !sending,
      child: AlertDialog(
        scrollable: true,
        title: Text(closing ? 'Записать продажу' : 'Добавить покупку'),
        content: SizedBox(
          width: 440,
          child: AbsorbPointer(
            absorbing: sending,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(closing
                    ? 'Укажите фактические цену и количество. Непроданные предметы останутся в наличии.'
                    : 'Укажите цену и количество из покупки в игре.'),
                const SizedBox(height: 12),
                if (closing) ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: ItemIcon(recordedItem!),
                    title: Text(recordedItem.title),
                    subtitle: Text('В наличии ${amount(maxQuantity)} шт.'),
                  ),
                  const SizedBox(height: 8),
                ],
                if (!closing) ...[
                  OutlinedButton.icon(
                    onPressed: () async {
                      final selected = await pickItem(context, widget.api);
                      if (mounted && selected != null)
                        updateForm(() => item = selected);
                    },
                    icon: item == null
                        ? const Icon(Icons.search)
                        : ItemIcon(item!),
                    label: Text(item?.title ?? 'Выбрать предмет'),
                  ),
                  const SizedBox(height: 10),
                ],
                if (!closing) ...[
                  Select(
                    label: 'Рынок покупки',
                    value: city,
                    options: {...cities}..remove('Black Market'),
                    onChanged: (value) => updateForm(() => city = value),
                  ),
                  const SizedBox(height: 12),
                  Select(
                    label: 'Качество',
                    value: quality,
                    options: qualities,
                    onChanged: (value) => updateForm(() => quality = value),
                  ),
                  const SizedBox(height: 12),
                ],
                NumField(
                  label: closing ? 'Продано, шт.' : 'Куплено, шт.',
                  controller: quantity,
                  onChanged: (_) => updateForm(),
                ),
                const SizedBox(height: 12),
                NumField(
                  label:
                      closing ? 'Цена продажи за шт.' : 'Цена покупки за шт.',
                  controller: price,
                  decimal: true,
                  onChanged: (_) => updateForm(),
                ),
                const SizedBox(height: 12),
                Text(
                  '${closing ? 'Выручка до комиссий' : 'Всего потрачено'} · ${total == null ? '—' : '${amount(total)} серебра'}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      error!,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: sending ? null : () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: sending ? null : submit,
            child: Text(sending
                ? 'Сохранение…'
                : closing
                    ? 'Сохранить продажу'
                    : 'Сохранить покупку'),
          ),
        ],
      ),
    );
  }
}
