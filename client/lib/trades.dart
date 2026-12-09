import 'package:flutter/material.dart';

import 'api.dart';
import 'ui.dart';

class TradeSelection {
  const TradeSelection({
    required this.item,
    this.buyCity,
    this.buyMode,
    this.sellCity,
    this.sellMode,
    this.quality,
    this.quantity,
    this.acquisition,
    this.premium,
    this.roiTarget,
    this.maxAge,
  });

  final MarketItem item;
  final String? buyCity;
  final String? buyMode;
  final String? sellCity;
  final String? sellMode;
  final int? quality;
  final int? quantity;
  final num? acquisition;
  final bool? premium;
  final int? roiTarget;
  final int? maxAge;
}

class TradesScreen extends StatefulWidget {
  const TradesScreen({super.key, required this.api, this.selection});
  final MarketApi api;
  final TradeSelection? selection;

  @override
  State<TradesScreen> createState() => _TradesScreenState();
}

class _TradesScreenState extends State<TradesScreen> {
  final quantity = TextEditingController(text: '1');
  final listing = TextEditingController();
  final acquisition = TextEditingController();
  final orderPrice = TextEditingController();
  final transport = TextEditingController();
  MarketItem? item;
  String buy = 'Bridgewatch';
  String sell = 'Martlock';
  String buyMode = 'instant';
  String sellMode = 'instant';
  int quality = 1;
  int target = 30;
  int maxAge = 2;
  bool premium = false;
  Future<Json>? trade;
  Future<Json>? forecast;
  String? formError;

  @override
  void initState() {
    super.initState();
    applySelection();
  }

  @override
  void didUpdateWidget(TradesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selection != widget.selection) applySelection();
  }

  void applySelection() {
    final selection = widget.selection;
    if (selection == null) return;
    item = selection.item;
    buy = selection.buyCity == 'Black Market'
        ? 'Bridgewatch'
        : selection.buyCity ?? 'Bridgewatch';
    sell = selection.sellCity ?? 'Martlock';
    sellMode =
        sell == 'Black Market' ? 'instant' : selection.sellMode ?? 'instant';
    buyMode = selection.buyMode ?? 'instant';
    quality = selection.quality ?? 1;
    quantity.text = (selection.quantity ?? 1).toString();
    premium = selection.premium ?? premium;
    target = selection.roiTarget ?? target;
    maxAge = selection.maxAge ?? maxAge;
    acquisition.text = selection.acquisition?.toString() ?? '';
    listing.clear();
    orderPrice.clear();
    transport.clear();
    invalidate();
  }

  void invalidate() {
    trade = null;
    forecast = null;
    formError = null;
  }

  void change(VoidCallback update) => setState(() {
        update();
        invalidate();
      });

  bool validate({required bool forTrade}) {
    final count = int.tryParse(quantity.text.trim());
    final listed = parseAmount(listing.text);
    final owned = parseAmount(acquisition.text);
    final order = parseAmount(orderPrice.text);
    final shipping = parseAmount(transport.text);
    final message =
        switch ((item == null, count == null || count < 1 || count > 1000000)) {
      (true, _) => 'Выберите предмет.',
      (_, true) => 'Введите целое количество от 1 до 1 000 000.',
      _
          when listing.text.trim().isNotEmpty &&
              (listed == null || !listed.isFinite || listed <= 0) =>
        'Введите положительную цену продажи.',
      _
          when forTrade &&
              acquisition.text.trim().isNotEmpty &&
              (owned == null || !owned.isFinite || owned <= 0) =>
        'Введите положительную цену закупки.',
      _
          when forTrade &&
              buyMode == 'order' &&
              owned == null &&
              (order == null || !order.isFinite || order < 1) =>
        'Укажите цену ордера на покупку.',
      _
          when forTrade &&
              transport.text.trim().isNotEmpty &&
              (shipping == null || !shipping.isFinite || shipping < 0) =>
        'Введите неотрицательную стоимость перевозки.',
      _ => null,
    };
    setState(() => formError = message);
    return message == null;
  }

  void calculateTrade() {
    if (!validate(forTrade: true)) return;
    setState(() {
      trade = widget.api.post('trade', {
        'item': item!.id,
        'quality': quality,
        'quantity': int.parse(quantity.text.trim()),
        'buy_city': buy,
        'sell_city': sell,
        'buy_mode': buyMode,
        'sell_mode': sellMode,
        if (sellMode == 'list' && listing.text.trim().isNotEmpty)
          'listing_price': parseAmount(listing.text),
        if (acquisition.text.trim().isNotEmpty)
          'acquisition_unit_cost': parseAmount(acquisition.text),
        if (buyMode == 'order' && acquisition.text.trim().isEmpty)
          'buy_order_price': parseAmount(orderPrice.text),
        if (transport.text.trim().isNotEmpty)
          'transport_cost': parseAmount(transport.text),
        'premium': premium,
        'roi_target_pct': target,
        'max_price_age_days': maxAge,
      })
        ..ignore();
    });
  }

  void calculateForecast() {
    if (!validate(forTrade: false)) return;
    setState(() {
      forecast = widget.api.get('forecast', {
        'item': item!.id,
        'city': sell,
        'quality': quality,
        'position_quantity': int.parse(quantity.text.trim()),
        'target_price': parseAmount(listing.text),
      })
        ..ignore();
    });
  }

  @override
  void dispose() {
    quantity.dispose();
    listing.dispose();
    acquisition.dispose();
    orderPrice.dispose();
    transport.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
        title: 'Сделки и прогноз',
        children: [
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await pickItem(context, widget.api);
                    if (mounted && picked != null) change(() => item = picked);
                  },
                  icon: item == null
                      ? const Icon(Icons.search)
                      : ItemIcon(item!, size: 27),
                  label: Text(item?.title ?? 'Выбрать предмет'),
                ),
                const SizedBox(height: 16),
                Fields(
                  minimum: 160,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Select(
                      label: 'Рынок закупки',
                      value: buy,
                      options: {...cities}..remove('Black Market'),
                      onChanged: (value) => change(() => buy = value),
                    ),
                    Select(
                      label: 'Рынок продажи',
                      value: sell,
                      options: cities,
                      onChanged: (value) => change(() {
                        sell = value;
                        if (sell == 'Black Market') sellMode = 'instant';
                      }),
                    ),
                    Select(
                      label: 'Качество',
                      value: quality,
                      options: qualities,
                      onChanged: (value) => change(() => quality = value),
                    ),
                    NumField(
                      label: 'Количество',
                      controller: quantity,
                      onChanged: (_) => change(() {}),
                    ),
                    Select(
                      label: 'Тип закупки',
                      value: buyMode,
                      options: buyModes,
                      onChanged: (value) => change(() => buyMode = value),
                    ),
                    Select<String>(
                      label: 'Тип продажи',
                      value: sellMode,
                      options: sellModes,
                      onChanged: sell == 'Black Market'
                          ? null
                          : (value) => change(() => sellMode = value),
                    ),
                    NumField(
                      label: 'Цена для ордера или прогноза',
                      controller: listing,
                      decimal: true,
                      onChanged: (_) => change(() {}),
                    ),
                    NumField(
                      label: 'Известная цена закупки',
                      controller: acquisition,
                      decimal: true,
                      onChanged: (_) => change(() {}),
                    ),
                    if (buyMode == 'order' && acquisition.text.trim().isEmpty)
                      NumField(
                        label: 'Цена ордера на покупку',
                        controller: orderPrice,
                        decimal: true,
                        onChanged: (_) => change(() {}),
                      ),
                    NumField(
                      label: 'Стоимость перевозки партии',
                      controller: transport,
                      decimal: true,
                      onChanged: (_) => change(() {}),
                    ),
                    Select(
                      label: 'Цель ROI',
                      value: target,
                      options: {for (var n = 30; n <= 40; n++) n: '$n%'},
                      onChanged: (value) => change(() => target = value),
                    ),
                    Select(
                      label: 'Возраст котировок',
                      value: maxAge,
                      options: const {
                        2: 'До 2 дней',
                        7: 'До 7 дней',
                        21: 'До 21 дня',
                      },
                      onChanged: (value) => change(() => maxAge = value),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                SwitchListTile(
                  value: premium,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Premium'),
                  onChanged: (value) => change(() => premium = value),
                ),
                if (formError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(formError!,
                        style: const TextStyle(color: negativeInk)),
                  ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: calculateTrade,
                      icon: const Icon(Icons.calculate_outlined),
                      label: const Text('Рассчитать сделку'),
                    ),
                    OutlinedButton.icon(
                      onPressed: calculateForecast,
                      icon: const Icon(Icons.auto_graph),
                      label: const Text('Запросить прогноз'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (trade case final result?)
            Surface(
              title: 'Расчёт сделки',
              child: Load(
                future: result,
                retry: calculateTrade,
                builder: (data) {
                  final profit = number(data['profit']);
                  final confirmed = data.containsKey('confirmed_quantity')
                      ? data['confirmed_quantity']
                      : data['filled_quantity'];
                  final listing = number(data['estimated_daily_listing_limit']);
                  final requested = number(data['quantity']);
                  final calculated =
                      number(data['calculated_quantity']) ?? requested;
                  final exceedsListingEstimate = sellMode == 'list' &&
                      listing != null &&
                      requested != null &&
                      requested > listing;
                  final volumeDays = data['recent_volume_days'];
                  final volumeWindow = data['recent_volume_window_days'];
                  final depth = switch (data['depth_status']) {
                    'full' => 'Доступен весь объём',
                    'partial' => 'Доступна часть объёма',
                    'indicative' => _indicativeTradeDescription(data),
                    'unavailable' =>
                      'Для выбранных условий данных недостаточно',
                    _ => 'Данных о глубине пока нет',
                  };
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(depth, style: const TextStyle(color: muted)),
                      const SizedBox(height: 14),
                      Fields(
                        minimum: 136,
                        children: [
                          if (sellMode == 'instant')
                            Metric('Подтверждено для расчёта, шт.',
                                amount(confirmed)),
                          if (sell != 'Black Market')
                            Metric('Оценка выставления, шт./день',
                                amount(listing)),
                          if (sell != 'Black Market' &&
                              data['typical_daily_volume'] != null)
                            Metric('Обычный объём продаж, шт./день',
                                amount(data['typical_daily_volume'])),
                          if (sell != 'Black Market' && volumeDays != null)
                            Metric(
                                'Дней с данными продаж',
                                volumeWindow == null
                                    ? amount(volumeDays)
                                    : '${amount(volumeDays)} из ${amount(volumeWindow)}'),
                          Metric(
                            'Учтено в расчёте, шт.',
                            amount(calculated),
                          ),
                          if (requested != null && requested != calculated)
                            Metric('Запрошено, шт.', amount(requested)),
                          Metric('Средняя закупка', amount(data['buy_unit'])),
                          Metric('Средняя продажа', amount(data['sell_unit'])),
                          Metric('Затраты', amount(data['cost'])),
                          Metric('Чистая выручка', amount(data['proceeds'])),
                          Metric(
                            'Чистая прибыль',
                            amount(profit),
                            tone: movementColor(profit),
                          ),
                          Metric(
                            'ROI',
                            percent(data['roi_pct']),
                            tone: data['meets_target'] == true
                                ? positiveInk
                                : accentInk,
                          ),
                        ],
                      ),
                      if (sellMode == 'list' || listing != null) ...[
                        const SizedBox(height: 12),
                        if (exceedsListingEstimate)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              'Партия ${amount(requested)} шт. превышает суточный ориентир ${amount(listing)} шт.',
                              style: const TextStyle(color: accentInk),
                            ),
                          ),
                        Text(
                          [
                            if (listing != null)
                              'Ориентир выставления рассчитан по истории продаж.',
                            if (listing == null && sellMode == 'list')
                              'Для оценки выставления пока мало данных о продажах.',
                            if (sellMode == 'list')
                              'Сбор за выставление берётся за весь ордер, налог начисляется на проданные предметы.',
                          ].join('\n'),
                          style: const TextStyle(color: muted),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          if (forecast case final result?)
            Surface(
              title: 'Прогноз продажи',
              child: Load(
                future: result,
                retry: calculateForecast,
                builder: (data) => ForecastView(data),
              ),
            ),
        ],
      );
}

String _indicativeTradeDescription(Json data) {
  final sources = {data['buy_source'], data['sell_source']};
  final known = sources.every(
    const {'quote', 'planned', 'orderbook', 'entered'}.contains,
  );
  final basis =
      switch ((known, sources.contains('quote'), sources.contains('planned'))) {
    (true, true, false) => 'Ориентир по котировке',
    (true, false, true) => 'Ориентир по плановой цене',
    _ => 'Ориентировочный расчёт',
  };
  return '$basis · объём не подтверждён';
}

class ForecastView extends StatelessWidget {
  const ForecastView(this.data, {super.key});
  final Json data;

  @override
  Widget build(BuildContext context) {
    final horizons = objects(data['horizons']);
    final backtest = object(data['backtest']);
    final validations = objects(backtest['horizons']);
    final scenario = object(data['scenario_90d']);
    final hasTarget = data['target_price'] != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Fields(
          children: [
            Metric('Средний оборот в день', amount(data['daily_volume'])),
            Metric('Размер партии, шт.', amount(data['suggested_batch'])),
          ],
        ),
        if (horizons.every((row) => row['predicted_price'] == null))
          const Empty('Для прогноза пока недостаточно наблюдений.'),
        if (backtest['status'] == 'insufficient_evidence' &&
            horizons.any((row) => row['predicted_price'] != null))
          const Text('Мало данных для проверки прогноза.',
              style: TextStyle(color: muted)),
        for (final horizon in horizons)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.calendar_today_outlined, size: 18),
            title: Text(
              '${amount(horizon['days'])} дн. · '
              '${horizon['status'] == 'insufficient_evidence' ? 'непроверенный ориентир' : 'цена'} '
              '${amount(horizon['predicted_price'])}',
            ),
            subtitle: Text([
              if (hasTarget) ...[
                'Достижение рыночной цели ${probability(horizon['target_incidence_rate'])}',
                'После сигнала последней цены ${probability(horizon['target_hit_rate'])} · сигналов с исходом ${amount(horizon['samples'])}',
              ] else
                'Проверенных цен ${amount(horizon['samples'])}',
              if (horizon['status'] == 'insufficient_evidence') 'Мало данных',
            ].join('\n')),
          ),
        if (validations.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Проверка на исторических данных'),
            children: [
              for (final row in validations)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                      '${amount(row['days'])} дн. · покрытие ${probability(row['coverage'])}'),
                  subtitle: Text([
                    'Окон проверки ${amount(row['eligible_origins'])} · проверенных цен ${amount(row['samples'])}',
                    if (hasTarget) ...[
                      'Достижения цели ${amount(row['target_observed_hits'])} из ${amount(row['target_observed_windows'])} окон с данными',
                      'Сигналов последней цены ${amount(row['signal_count'])} · с исходом ${amount(row['signal_samples'])} · достигли цели ${amount(row['target_hits'])}',
                    ],
                    'Средняя абсолютная ошибка, серебро',
                    'Последняя цена ${amount(object(row['mae'])['last'])} · сезонность ${amount(object(row['mae'])['weekly'])} · сглаживание ${amount(object(row['mae'])['ema'])}',
                  ].join('\n')),
                ),
            ],
          ),
        if (scenario.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Сценарий на 90 дней'),
            subtitle: Text(
              '${amount(scenario['low'])} / ${amount(scenario['base'] ?? scenario['mid'])} / ${amount(scenario['high'])}',
            ),
          ),
        ListingSchedule(object(data['suggested_schedule'])),
      ],
    );
  }
}

String probability(Object? value) => value is num ? percent(value * 100) : '—';

class ListingSchedule extends StatelessWidget {
  const ListingSchedule(this.schedule, {super.key});
  final Json schedule;

  @override
  Widget build(BuildContext context) {
    final slots = objects(schedule['slots']);
    if (slots.isEmpty) return const SizedBox.shrink();
    final observed = schedule['basis'] == 'observed_6h';
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title:
          Text(observed ? 'График выставления' : 'Партии по суточному обороту'),
      subtitle: Text(observed
          ? 'Окна UTC · дней с наблюдениями ${amount(schedule['covered_days'])} из ${amount(schedule['window_days'])}'
          : 'Равные партии · время выбираете вы'),
      children: [
        for (final (index, slot) in slots.indexed)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(observed &&
                    slot['start_hour_utc'] is num &&
                    slot['end_hour_utc'] is num
                ? '${hour(slot['start_hour_utc'])}–${hour(slot['end_hour_utc'])} UTC'
                : 'Партия ${amount(slot['order'] ?? index + 1)}'),
            trailing: Text('${amount(slot['quantity'])} шт.'),
          ),
      ],
    );
  }

  String hour(Object? value) =>
      '${(number(value)?.toInt().toString() ?? '—').padLeft(2, '0')}:00';
}
