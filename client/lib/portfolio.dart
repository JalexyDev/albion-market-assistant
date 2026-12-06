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
    if (changed == true && mounted) filter(closed);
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
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('Открытые'),
                      selected: !closed,
                      onSelected: (_) => filter(false),
                    ),
                    ChoiceChip(
                      label: const Text('Закрытые'),
                      selected: closed,
                      onSelected: (_) => filter(true),
                    ),
                    IconButton(
                      onPressed: reload,
                      tooltip: 'Обновить портфель',
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                if (!closed) ...[
                  const SizedBox(height: 12),
                  Fields(
                    children: [
                      Select(
                        label: 'Цель ROI',
                        value: target,
                        options: {for (var n = 30; n <= 40; n++) n: '$n%'},
                        onChanged: (value) => setState(() {
                          target = value;
                          positions = fetch();
                        }),
                      ),
                      SwitchListTile(
                        value: premium,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Premium'),
                        onChanged: (value) => setState(() {
                          premium = value;
                          positions = fetch();
                        }),
                      ),
                    ],
                  ),
                ],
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
                        ? 'Закрытых позиций пока нет.'
                        : 'Добавьте покупку, чтобы сравнить условия продажи.',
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
    final batch =
        number(recommendation['suggested_batch'] ?? recommendation['batch'])
            ?.toInt();
    final decision = switch (recommendation['decision']) {
      'hold' => 'Подождать · положительная прибыль не найдена',
      'target_met' => 'Цель по ROI достигнута',
      'below_target' => 'До цели по ROI пока не хватает',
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
              Metric('Количество', amount(quantity)),
              Metric('Закупка за шт.', amount(purchase)),
              if (sale != null) Metric('Продажа за шт.', amount(sale)),
              if (sale != null &&
                  purchase != null &&
                  purchase > 0 &&
                  quantity != null)
                Metric(
                  'ROI по введённым ценам',
                  percent((sale - purchase) / purchase * 100),
                ),
              if (sale != null)
                Metric('Дата закрытия', dateValue(row['closed_at'])),
            ],
          ),
          if (onClose != null) ...[
            const Divider(),
            Text(
              sellCity == null
                  ? 'Данных для рекомендации по продаже пока нет.'
                  : 'Маршрут продажи · ${cityName(sellCity)}',
              style: const TextStyle(color: mint),
            ),
            if (sellCity != null) ...[
              const SizedBox(height: 7),
              if (decision != null)
                Text(decision,
                    style: TextStyle(
                      color: recommendation['decision'] == 'target_met'
                          ? mint
                          : gold,
                    )),
              if (recommendation['status'] == 'indicative')
                const Text('Объём продажи по котировке не подтверждён.',
                    style: TextStyle(color: muted)),
              Fields(
                children: [
                  Metric('Продажа за шт.', amount(recommendation['sell_unit'])),
                  Metric('Чистая прибыль', amount(recommendation['profit'])),
                  Metric('ROI', percent(recommendation['roi_pct'])),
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
                            quantity: batch != null && batch > 0 ? batch : null,
                            acquisition: purchase,
                            premium: premium,
                            roiTarget: roiTarget,
                          )),
                  icon: const Icon(Icons.analytics_outlined),
                  label: const Text('Рассчитать продажу'),
                ),
                TextButton.icon(
                  onPressed: onClose,
                  icon: const Icon(Icons.check_circle_outline),
                  label: const Text('Закрыть позицию'),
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
  late final quantity = TextEditingController(
    text: widget.row?['quantity']?.toString() ?? '1',
  );
  MarketItem? item;
  String city = 'Bridgewatch';
  int quality = 1;
  bool sending = false;
  String? error;
  String? lastId;
  Json? lastPayload;
  bool get closing => widget.row != null;

  @override
  void dispose() {
    price.dispose();
    quantity.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (sending) return;
    final unit = parseAmount(price.text);
    final count = int.tryParse(quantity.text.trim());
    final maxCount = number(widget.row?['quantity']);
    if (unit == null ||
        !unit.isFinite ||
        unit <= 0 ||
        count == null ||
        count < 1 ||
        (maxCount != null && count > maxCount) ||
        (!closing && item == null)) {
      setState(
        () => error =
            'Укажите предмет, положительную цену и допустимое целое количество.',
      );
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
  Widget build(BuildContext context) => PopScope(
        canPop: !sending,
        child: AlertDialog(
          scrollable: true,
          title: Text(closing ? 'Закрыть позицию' : 'Добавить покупку'),
          content: SizedBox(
            width: 440,
            child: AbsorbPointer(
              absorbing: sending,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!closing) ...[
                    OutlinedButton.icon(
                      onPressed: () async {
                        final selected = await pickItem(context, widget.api);
                        if (mounted && selected != null)
                          setState(() => item = selected);
                      },
                      icon: const Icon(Icons.search),
                      label: Text(item?.title ?? 'Выбрать предмет'),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!closing) ...[
                        Select(
                          label: 'Рынок покупки',
                          value: city,
                          options: {...cities}..remove('Black Market'),
                          onChanged: (value) => setState(() => city = value),
                        ),
                        const SizedBox(height: 12),
                        Select(
                          label: 'Качество',
                          value: quality,
                          options: qualities,
                          onChanged: (value) => setState(() => quality = value),
                        ),
                        const SizedBox(height: 12),
                      ],
                      NumField(label: 'Количество', controller: quantity),
                      const SizedBox(height: 12),
                      NumField(
                        label: closing ? 'Продажа за шт.' : 'Закупка за шт.',
                        controller: price,
                        decimal: true,
                      ),
                    ],
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(error!, style: const TextStyle(color: coral)),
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
              child: Text(sending ? 'Сохранение…' : 'Сохранить'),
            ),
          ],
        ),
      );
}
