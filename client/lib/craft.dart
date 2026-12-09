import 'package:flutter/material.dart';

import 'api.dart';
import 'price_alerts.dart';
import 'ui.dart';

class CraftScreen extends StatefulWidget {
  const CraftScreen({super.key, required this.api, this.selection});
  final MarketApi api;
  final MarketItem? selection;

  @override
  State<CraftScreen> createState() => _CraftScreenState();
}

class _CraftScreenState extends State<CraftScreen> {
  final batches = TextEditingController(text: '1');
  final returns = TextEditingController();
  final localBonus = TextEditingController();
  final fee = TextEditingController();
  final sale = TextEditingController();
  final prices = TextEditingController();
  late MarketItem? item = widget.selection;
  String city = 'Bridgewatch';
  String buyCity = 'Bridgewatch';
  String saleCity = 'Bridgewatch';
  String mode = 'instant';
  int quality = 1;
  int recipe = 0;
  int recipeCount = 1;
  List<Json> recipeOptions = [];
  bool focus = false;
  bool premium = true;
  String? error;
  Future<Json>? result;
  late Future<Json> bonuses = fetchBonuses();
  late Future<Json> rankings = fetchRankings();

  Future<Json> fetchBonuses() => widget.api.get('bonuses')..ignore();

  Future<Json> fetchRankings() => widget.api.get('craft-rankings', {
        'city': city,
        'quality': quality,
        'premium': premium,
        'limit': 20,
      })
        ..ignore();

  @override
  void didUpdateWidget(CraftScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection != oldWidget.selection && widget.selection != null) {
      selectItem(widget.selection!);
      result = null;
      error = null;
    }
  }

  void selectItem(MarketItem selection, {Json? recommendation}) {
    item = selection;
    recipe = number(recommendation?['recipe_index'])?.toInt() ?? 0;
    recipeOptions = objects(recommendation?['recipe_options']);
    recipeCount = number(recommendation?['recipe_count'])?.toInt() ??
        (recipeOptions.isEmpty ? 1 : recipeOptions.length);
  }

  void edit(VoidCallback change, {bool reload = false}) => setState(() {
        change();
        result = null;
        error = null;
        if (reload) rankings = fetchRankings();
      });

  Map<String, num>? readPrices() {
    final values = <String, num>{};
    for (final row in prices.text.split('\n')) {
      if (row.trim().isEmpty) continue;
      final split = row.split('=');
      if (split.length != 2 || split[0].trim().isEmpty) return null;
      final value = parseAmount(split[1]);
      if (value == null || !value.isFinite || value <= 0) return null;
      values[split[0].trim().toUpperCase()] = value;
    }
    return values;
  }

  void calculate() {
    final count = int.tryParse(batches.text.trim());
    final rate = parseAmount(returns.text);
    final station = parseAmount(fee.text);
    final bonus = parseAmount(localBonus.text);
    final salePrice = parseAmount(sale.text);
    final overrides = readPrices();
    final message = switch ((item == null, count == null || count < 1)) {
      (true, _) => 'Выберите предмет.',
      (_, true) => 'Введите целое число партий больше нуля.',
      _
          when returns.text.trim().isNotEmpty &&
              (rate == null || !rate.isFinite || rate < 0 || rate > 95) =>
        'Возврат должен быть от 0 до 95%.',
      _
          when localBonus.text.trim().isNotEmpty &&
              (bonus == null || !bonus.isFinite || bonus < 0) =>
        'Введите неотрицательный местный бонус.',
      _
          when fee.text.trim().isNotEmpty &&
              (station == null || !station.isFinite || station < 0) =>
        'Введите неотрицательный сбор станции.',
      _
          when sale.text.trim().isNotEmpty &&
              (salePrice == null || !salePrice.isFinite || salePrice <= 0) =>
        'Введите положительную цену продажи.',
      _ when overrides == null =>
        'Для цены материала используйте формат «ID = цена», по одному материалу в строке.',
      _ => null,
    };
    if (message != null) {
      setState(() => error = message);
      return;
    }
    setState(() {
      error = null;
      late final Future<Json> request;
      request = widget.api.post('craft', {
        'item': item!.id,
        'city': city,
        'buy_city': buyCity,
        'sell_city': saleCity,
        'quality': quality,
        'batches': count,
        'recipe_index': recipe,
        'focus': focus,
        'premium': premium,
        'sell_mode': mode,
        if (rate != null) 'return_rate': rate / 100,
        if (bonus != null) 'local_bonus_pct': bonus,
        if (station != null) 'station_fee': station,
        if (salePrice != null) 'sale_unit_price': salePrice,
        if (overrides!.isNotEmpty) 'material_prices': overrides,
      }).then((data) {
        if (mounted && identical(result, request)) {
          final options = objects(data['recipe_options']);
          final found = number(data['recipe_count'])?.toInt();
          if (found != null || options.isNotEmpty) {
            setState(() {
              if (found != null && found > 0) recipeCount = found;
              if (options.isNotEmpty) recipeOptions = options;
            });
          }
        }
        return data;
      });
      result = request..ignore();
    });
  }

  @override
  void dispose() {
    for (final controller in [
      batches,
      returns,
      localBonus,
      fee,
      sale,
      prices,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
        title: 'Крафт и переработка',
        children: [
          Surface(
            title: 'Себестоимость',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final selected = await pickItem(
                      context,
                      widget.api,
                      craftableOnly: true,
                    );
                    if (selected != null && mounted) {
                      edit(() => selectItem(selected));
                    }
                  },
                  icon: item == null
                      ? const Icon(Icons.search)
                      : ItemIcon(item!, size: 27),
                  label: Text(item?.title ?? 'Выбрать предмет с рецептом'),
                ),
                if (item case final selected?)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: WatchPriceButton(
                      api: widget.api,
                      item: selected,
                      city: saleCity,
                      quality: quality,
                      premium: premium,
                    ),
                  ),
                const SizedBox(height: 16),
                Fields(
                  minimum: 155,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Select(
                      label: 'Город крафта',
                      value: city,
                      options: {...cities}..remove('Black Market'),
                      onChanged: (value) =>
                          edit(() => city = value, reload: true),
                    ),
                    Select(
                      label: 'Рынок материалов',
                      value: buyCity,
                      options: {...cities}..remove('Black Market'),
                      onChanged: (value) => edit(() => buyCity = value),
                    ),
                    Select(
                      label: 'Рынок продажи',
                      value: saleCity,
                      options: cities,
                      onChanged: (value) => edit(() {
                        saleCity = value;
                        if (saleCity == 'Black Market') mode = 'instant';
                      }),
                    ),
                    Select(
                      label: 'Качество',
                      value: quality,
                      options: qualities,
                      onChanged: (value) =>
                          edit(() => quality = value, reload: true),
                    ),
                    NumField(
                      label: 'Партий',
                      controller: batches,
                      onChanged: (_) => edit(() {}),
                    ),
                    NumField(
                      label: 'Возврат ресурсов, %',
                      controller: returns,
                      decimal: true,
                      onChanged: (_) => edit(() {}),
                    ),
                    NumField(
                      label: 'Местный бонус, %',
                      controller: localBonus,
                      decimal: true,
                      onChanged: (_) => edit(() {}),
                    ),
                    NumField(
                      label: 'Сбор станции за партию',
                      controller: fee,
                      decimal: true,
                      onChanged: (_) => edit(() {}),
                    ),
                    Select<String>(
                      label: 'Тип продажи',
                      value: mode,
                      options: sellModes,
                      onChanged: saleCity == 'Black Market'
                          ? null
                          : (value) => edit(() => mode = value),
                    ),
                    NumField(
                      label: 'Цена продажи за шт.',
                      controller: sale,
                      decimal: true,
                      onChanged: (_) => edit(() {}),
                    ),
                  ],
                ),
                if (recipeCount > 1 || recipeOptions.length > 1) ...[
                  const SizedBox(height: 16),
                  Text('Рецепт', style: Theme.of(context).textTheme.titleSmall),
                  RadioGroup<int>(
                    groupValue: recipe,
                    onChanged: (value) {
                      if (value != null) edit(() => recipe = value);
                    },
                    child: Column(
                      children: [
                        if (recipeOptions.isEmpty)
                          for (var index = 0; index < recipeCount; index++)
                            RadioListTile<int>(
                              contentPadding: EdgeInsets.zero,
                              value: index,
                              title: Text('Рецепт ${index + 1}'),
                            ),
                        for (final option in recipeOptions)
                          if (number(option['index']) case final index?)
                            RadioListTile<int>(
                              contentPadding: EdgeInsets.zero,
                              value: index.toInt(),
                              title: _RecipeMaterials(option),
                              subtitle: Text(_recipeOutput(option)),
                            ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [
                    MarketSwitch(
                      label: 'Фокус',
                      value: focus,
                      onChanged: (value) => edit(() => focus = value),
                    ),
                    MarketSwitch(
                      label: 'Премиум',
                      value: premium,
                      onChanged: (value) =>
                          edit(() => premium = value, reload: true),
                    ),
                  ],
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Свои цены материалов'),
                  children: [
                    FieldLabel(
                      'ID = цена',
                      child: TextField(
                        controller: prices,
                        onChanged: (_) => edit(() {}),
                        minLines: 2,
                        maxLines: 6,
                        decoration: const InputDecoration(
                          helperText: 'По одному материалу на строку',
                        ),
                      ),
                    ),
                  ],
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(error!,
                        style: const TextStyle(color: negativeInk)),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: calculate,
                    icon: const Icon(Icons.calculate_outlined),
                    label: const Text('Рассчитать крафт'),
                  ),
                ),
              ],
            ),
          ),
          if (result case final future?)
            Surface(
              title: 'Результат',
              child: Load(
                future: future,
                retry: calculate,
                builder: (data) => _CraftResult(data),
              ),
            ),
          Surface(
            title: 'Бонусы производства',
            child: Load(
              future: bonuses,
              retry: () => setState(() {
                bonuses = fetchBonuses();
              }),
              builder: (data) {
                final entries = objects(data['entries']);
                if (entries.isEmpty)
                  return const Empty('Подтверждённых бонусов пока нет.');
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Обновлено ${dateValue(data['confirmed_at'], time: true)}',
                      style: const TextStyle(color: muted),
                    ),
                    for (final row in entries)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          string(
                            row['name_ru'],
                            string(row['item'], string(row['category'])),
                          ),
                        ),
                        subtitle: Text(
                          '${dateValue(row['start_at'], time: true)} – ${dateValue(row['end_at'], time: true)}',
                        ),
                        trailing: Text(
                          percent(row['bonus_pct']),
                          style: const TextStyle(color: positiveInk),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          Surface(
            title: 'Выгодный крафт в городе',
            child: Load(
              future: rankings,
              retry: () => setState(() {
                rankings = fetchRankings();
              }),
              builder: (data) {
                final rows = objects(data['items']);
                if (rows.isEmpty)
                  return const Empty(
                    'Для рейтинга крафта пока недостаточно свежих цен.',
                  );
                return Column(
                  children: [
                    for (final entry in rows) recommendationTile(entry),
                  ],
                );
              },
            ),
          ),
        ],
      );

  Widget recommendationTile(Json entry) {
    final item = MarketItem.fromJson(entry);
    final options = objects(entry['recipe_options']);
    final selectedRecipe = options
        .where((option) => option['index'] == entry['recipe_index'])
        .firstOrNull;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: ItemIcon(item),
      title: Text(item.title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (selectedRecipe != null) _RecipeMaterials(selectedRecipe),
          Text(
            'Цена ${amount(entry['sell_unit'])} · себестоимость ${amount(entry['unit_cost'])} · в день ${amount(entry['daily_volume'])}',
          ),
        ],
      ),
      trailing: Text(percent(entry['roi_pct']),
          style: const TextStyle(color: positiveInk)),
      onTap: () => edit(() => selectItem(item, recommendation: entry)),
    );
  }
}

class _RecipeMaterials extends StatelessWidget {
  const _RecipeMaterials(this.option);

  final Json option;

  @override
  Widget build(BuildContext context) {
    final materials = objects(option['materials']);
    if (materials.isEmpty) return Text('${_recipeOutput(option)} за партию');
    return Wrap(
      spacing: 9,
      runSpacing: 3,
      children: materials.map((row) {
        final material = MarketItem.fromJson(row);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ItemIcon(material, size: 23),
            const SizedBox(width: 5),
            Flexible(
              child: Text('${material.title} × ${amount(row['quantity'])}'),
            ),
          ],
        );
      }).toList(),
    );
  }
}

String _recipeOutput(Json option) {
  final silver = number(option['silver_cost']);
  return [
    'Выход ${amount(option['output_quantity'])} шт.',
    if (silver != null && silver > 0) 'серебро ${amount(silver)}',
  ].join(' · ');
}

class _CraftResult extends StatelessWidget {
  const _CraftResult(this.data);
  final Json data;

  @override
  Widget build(BuildContext context) {
    final rate = number(data['applied_return_rate']);
    final profit = number(data['profit']);
    final missing = data['missing_items'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Fields(
          minimum: 135,
          children: [
            Metric('Выход, шт.', amount(data['output_quantity'])),
            Metric(
              'Возврат ресурсов',
              percent(rate == null ? null : rate * 100),
            ),
            Metric('Местный бонус', percent(data['local_bonus_pct'])),
            Metric('Ежедневный бонус', percent(data['daily_bonus_pct'])),
            if (data['focus_points_base'] != null)
              Metric('Базовый Focus', amount(data['focus_points_base'])),
            Metric('Полная стоимость', amount(data['total_cost'])),
            Metric('Нужно серебра на закупку', amount(data['cash_required'])),
            Metric('Крафт за шт.', amount(data['unit_cost'])),
            Metric('Готовый предмет', amount(data['ready_unit_price'])),
            if (data['refine_and_craft_total'] != null)
              Metric(
                'Переработка и крафт',
                amount(data['refine_and_craft_total']),
              ),
            Metric('Безубыточность за шт.', amount(data['break_even'])),
            Metric(
              'Чистая прибыль',
              amount(profit),
              tone: movementColor(profit),
            ),
            Metric(
              'ROI',
              percent(data['roi_pct']),
              tone: movementColor(number(data['roi_pct'])),
            ),
          ],
        ),
        if (data['station_fee_entered'] == false)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Сбор станции не указан.',
              style: TextStyle(color: muted),
            ),
          ),
        if (missing is List && missing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Нет цены для ${missing.join(', ')}',
              style: const TextStyle(color: negativeInk),
            ),
          ),
        for (final ingredient in objects(data['ingredients']))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: ItemIcon(MarketItem.fromJson(ingredient), size: 35),
            title: Text(MarketItem.fromJson(ingredient).title),
            subtitle: Text(
              '${amount(ingredient['quantity'])} шт. × ${amount(ingredient['unit_price'])}',
            ),
            trailing: Text(amount(ingredient['cost'])),
          ),
      ],
    );
  }
}
