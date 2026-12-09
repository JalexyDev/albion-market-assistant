import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import 'api.dart';
import 'price_alerts.dart';
import 'trades.dart';
import 'ui.dart';

const categoryNames = {
  'weapon': 'Оружие',
  'weapons': 'Оружие',
  'armor': 'Доспехи',
  'armors': 'Доспехи',
  'accessories': 'Аксессуары',
  'artefacts': 'Артефакты',
  'artefacts/fragments': 'Руны, души и реликвии',
  'artefacts/fragments/runes': 'Руны',
  'artefacts/fragments/souls': 'Души',
  'artefacts/fragments/relics': 'Реликвии',
  'bags': 'Сумки',
  'capes': 'Плащи',
  'craft': 'Предметы для крафта',
  'crafting': 'Материалы для крафта',
  'farming': 'Фермерство',
  'furniture': 'Мебель',
  'gathering': 'Сбор ресурсов',
  'head': 'Головные уборы',
  'material': 'Материалы',
  'materials': 'Материалы',
  'resources': 'Ресурсы',
  'resource': 'Ресурсы',
  'consumables': 'Расходники',
  'consumable': 'Расходники',
  'mount': 'Ездовые животные',
  'mounts': 'Ездовые животные',
  'mountskin': 'Облики ездовых животных',
  'offhands': 'Предметы для второй руки',
  'shoes': 'Обувь',
  'shopcategories': 'Торговые категории',
  'tool': 'Инструменты',
  'tools': 'Инструменты',
  'vanity': 'Косметические предметы',
  'other': 'Другое',
  'other/luxurygoods': 'Предметы роскоши',
  'other/maps': 'Карты и путевые камни',
  'other/maps/randomdungeons_fragments': 'Фрагменты путевых камней',
};

String categoryName(String value) =>
    categoryNames[value] ?? categoryNames['other']!;

class CategoryExclusions extends StatelessWidget {
  const CategoryExclusions({
    super.key,
    required this.categories,
    required this.excluded,
    required this.onChanged,
  });

  final List<String> categories;
  final Set<String> excluded;
  final ValueChanged<Set<String>> onChanged;

  @override
  Widget build(BuildContext context) => OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, formControlHeight),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
        ),
        onPressed: categories.isEmpty
            ? null
            : () async {
                final selected = {...excluded};
                final result = await showDialog<Set<String>>(
                  context: context,
                  builder: (context) => StatefulBuilder(
                    builder: (context, update) => AlertDialog(
                      title: const Text('Скрыть категории'),
                      scrollable: true,
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final category in categories)
                            CheckboxListTile(
                              title: Text(categoryName(category)),
                              value: selected.contains(category),
                              onChanged: (checked) => update(() {
                                if (checked == true) {
                                  selected.add(category);
                                } else {
                                  selected.remove(category);
                                }
                              }),
                            ),
                        ],
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => update(selected.clear),
                          child: const Text('Сбросить'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Отмена'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(context, selected),
                          child: const Text('Применить'),
                        ),
                      ],
                    ),
                  ),
                );
                if (result != null && context.mounted) onChanged(result);
              },
        child: Text(
          excluded.isEmpty ? 'Скрыть категории' : 'Скрыто: ${excluded.length}',
          textAlign: TextAlign.center,
        ),
      );
}

class CatalogSelection {
  const CatalogSelection({
    required this.item,
    required this.city,
    required this.quality,
    required this.period,
    required this.customPeriod,
    required this.range,
  });

  final MarketItem item;
  final String city;
  final int quality;
  final int period;
  final DateTimeRange? customPeriod;
  final DateTimeRange range;
}

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({
    super.key,
    required this.api,
    this.initialSelection,
    this.onTrade,
    this.onCraft,
  });
  final MarketApi api;
  final CatalogSelection? initialSelection;
  final ValueChanged<TradeSelection>? onTrade;
  final ValueChanged<MarketItem>? onCraft;

  @override
  State<CatalogScreen> createState() => CatalogScreenState();
}

class CatalogScreenState extends State<CatalogScreen> {
  static const pageSize = 24;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  Timer? debounce;
  String category = '';
  Set<String> excluded = {};
  String query = '';
  int tier = 0;
  int enchantment = -1;
  int quality = 0;
  int offset = 0;
  int period = 1;
  DateTimeRange? customPeriod;
  late DateTimeRange range = periodRange(period, customPeriod);
  late Future<CatalogPage> results = fetch();
  MarketItem? selection;
  MarketItem? family;
  CatalogSelection? rankedSelection;
  List<String> categories = [];

  Future<CatalogPage> fetch() => widget.api.catalog({
        'q': query,
        'grouped': true,
        'category': category,
        'exclude_categories': excluded.join(','),
        'tier': tier == 0 ? null : tier,
        'enchantment': enchantment == -1 ? null : enchantment,
        'quality': quality == 0 ? null : quality,
        'limit': pageSize,
        'offset': offset,
      }).then((page) {
        if (page.categories.isNotEmpty && mounted) {
          setState(() => categories = [...page.categories]
            ..sort((a, b) => categoryName(a).compareTo(categoryName(b))));
        }
        return page;
      });

  void filter(VoidCallback mutation) => setState(() {
        mutation();
        offset = 0;
        selection = null;
        family = null;
        rankedSelection = null;
        results = fetch();
      });

  void changePeriod(int index, DateTimeRange? dates) {
    if (!mounted) return;
    setState(() {
      period = index;
      customPeriod = dates;
      range = periodRange(period, customPeriod);
    });
  }

  void focusSearch() {
    if (selection != null && !searchFocus.hasFocus) {
      setState(() => selection = null);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchFocus.requestFocus();
      });
    } else {
      searchFocus.requestFocus();
    }
  }

  @override
  void initState() {
    super.initState();
    applySelection();
  }

  void applySelection() {
    final link = widget.initialSelection;
    if (link == null) return;
    selection = link.item;
    family = null;
    rankedSelection = link;
    period = link.period;
    customPeriod = link.customPeriod;
    range = link.range;
  }

  @override
  void didUpdateWidget(CatalogScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSelection != oldWidget.initialSelection) applySelection();
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  Widget catalog() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                searchFilters(),
                const SizedBox(height: 12),
                Fields(
                  minimum: 130,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Select(
                      label: 'Категория',
                      value: category,
                      options: {
                        '': 'Все',
                        for (final value in categories)
                          value: categoryName(value),
                      },
                      onChanged: (value) => filter(() => category = value),
                    ),
                    Select(
                      label: 'Зачарование',
                      value: enchantment,
                      options: {
                        -1: 'Все',
                        0: 'Без зачарования',
                        for (var n = 1; n <= 4; n++) n: '+$n',
                      },
                      onChanged: (value) => filter(() => enchantment = value),
                    ),
                    CategoryExclusions(
                      categories: categories,
                      excluded: excluded,
                      onChanged: (value) => filter(() => excluded = value),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Surface(
            padding: 6,
            child: Load(
              future: results,
              retry: () => setState(() {
                results = fetch();
              }),
              builder: (page) {
                if (page.items.isEmpty)
                  return const Empty('Предметы не найдены.');
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in page.items)
                      ListTile(
                        leading: ItemIcon(item),
                        title: Text(item.title),
                        subtitle: Text(
                          [
                            if (item.variants.length <= 1 && item.tier != null)
                              'T${item.tier}${item.enchantment == null || item.enchantment == 0 ? '' : '.${item.enchantment}'}',
                            if (item.category.isNotEmpty)
                              categoryName(item.category),
                            if (item.variants.length > 1)
                              'Вариантов: ${item.variants.length}',
                          ].join(' · '),
                        ),
                        selected: selection != null &&
                            (family?.id == item.id || selection?.id == item.id),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 18),
                        onTap: () => setState(() {
                          rankedSelection = null;
                          family = item;
                          selection = item;
                        }),
                      ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          onPressed: offset == 0
                              ? null
                              : () => setState(() {
                                    offset -= pageSize;
                                    results = fetch();
                                  }),
                          tooltip: 'Предыдущая страница',
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text(
                          '${amount(offset + 1)}–${amount(offset + page.items.length)} / ${amount(page.total)}',
                        ),
                        IconButton(
                          onPressed: offset + page.items.length >= page.total
                              ? null
                              : () => setState(() {
                                    offset += pageSize;
                                    results = fetch();
                                  }),
                          tooltip: 'Следующая страница',
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      );

  Widget searchFilters() {
    final name = FieldLabel(
      'Название или ID',
      child: TextField(
        controller: search,
        focusNode: searchFocus,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(
          prefixIcon: Icon(Icons.search),
        ),
        onChanged: (value) {
          debounce?.cancel();
          debounce = Timer(
            const Duration(milliseconds: 250),
            () => filter(() => query = value.trim()),
          );
        },
        onSubmitted: (value) {
          debounce?.cancel();
          filter(() => query = value.trim());
        },
      ),
    );
    final variants = [
      Select<int>(
        label: 'Тир',
        value: tier,
        options: {0: 'Все', for (var n = 1; n <= 8; n++) n: 'T$n'},
        onChanged: (value) => filter(() => tier = value),
      ),
      Select<int>(
        label: 'Качество',
        value: quality,
        options: {0: 'Все', ...qualities},
        onChanged: (value) => filter(() => quality = value),
      ),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final filters = Row(
        spacing: 10,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final field in variants) Expanded(child: field),
        ],
      );
      if (constraints.maxWidth < 460) {
        return Column(spacing: 12, children: [name, filters]);
      }
      return Row(
        spacing: 10,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(child: name),
          SizedBox(width: 245, child: filters),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              focusSearch,
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
              focusSearch,
        },
        child: Focus(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final item = selection;
              final wide = constraints.maxWidth >= 860;
              if (item != null && !wide) {
                return PageBody(
                  title: item.title,
                  action: TextButton.icon(
                    onPressed: () => setState(() => selection = null),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('Каталог'),
                  ),
                  children: [details(item, heading: false)],
                );
              }
              final list = catalog();
              return PageBody(
                title: 'Каталог',
                children: [
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 4, child: list),
                        const SizedBox(width: 16),
                        Expanded(
                          flex: 6,
                          child: item == null
                              ? const Surface(
                                  child: Empty(
                                    'Выберите предмет, чтобы увидеть его рынок.',
                                    icon: Icons.bar_chart,
                                  ),
                                )
                              : details(item, heading: true),
                        ),
                      ],
                    )
                  else
                    list,
                ],
              );
            },
          ),
        ),
      );

  Widget details(MarketItem item, {required bool heading}) => ItemMarket(
        key: ValueKey((item.id, rankedSelection)),
        api: widget.api,
        item: item,
        quality: rankedSelection?.quality ?? (quality == 0 ? 1 : quality),
        onlyQuality: rankedSelection == null && quality != 0 ? quality : null,
        variants: family?.variants ?? const [],
        onVariantChanged: (variant) => setState(() => selection = variant),
        activeCity: rankedSelection?.city,
        heading: heading,
        period: period,
        customPeriod: customPeriod,
        range: range,
        onPeriodChanged: changePeriod,
        onTrade: widget.onTrade,
        onCraft: widget.onCraft,
      );
}

class ItemMarket extends StatefulWidget {
  const ItemMarket({
    super.key,
    required this.api,
    required this.item,
    required this.quality,
    this.onlyQuality,
    this.variants = const [],
    this.onVariantChanged,
    this.activeCity,
    required this.heading,
    required this.period,
    required this.customPeriod,
    required this.range,
    required this.onPeriodChanged,
    this.onTrade,
    this.onCraft,
  });
  final MarketApi api;
  final MarketItem item;
  final int quality;
  final int? onlyQuality;
  final List<MarketItem> variants;
  final ValueChanged<MarketItem>? onVariantChanged;
  final String? activeCity;
  final bool heading;
  final int period;
  final DateTimeRange? customPeriod;
  final DateTimeRange range;
  final void Function(int, DateTimeRange?) onPeriodChanged;
  final ValueChanged<TradeSelection>? onTrade;
  final ValueChanged<MarketItem>? onCraft;

  @override
  State<ItemMarket> createState() => _ItemMarketState();
}

class _ItemMarketState extends State<ItemMarket> {
  late Future<List<_CityHistory>> comparison = fetch();
  final expansionOverrides = <String, bool>{};

  Future<List<_CityHistory>> fetch() async {
    final result = await widget.api.get('market-comparison', {
      'item': widget.item.id,
      'from': widget.range.start.toUtc().toIso8601String(),
      'to': widget.range.end.toUtc().toIso8601String(),
    });
    return objects(result['cities'])
        .map((city) =>
            _CityHistory.fromJson(city, onlyQuality: widget.onlyQuality))
        .toList();
  }

  @override
  void didUpdateWidget(ItemMarket oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.range != widget.range ||
        oldWidget.api != widget.api ||
        oldWidget.onlyQuality != widget.onlyQuality) {
      comparison = fetch();
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ItemIcon(widget.item, size: 52),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.heading)
                            Text(
                              widget.item.variantTitle,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          SelectableText(
                            widget.item.id,
                            style: const TextStyle(color: muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (widget.variants.length > 1) ...[
                  Select<MarketItem>(
                    label: 'Тир и зачарование',
                    value: widget.variants
                        .firstWhere((item) => item.id == widget.item.id),
                    options: {
                      for (final item in widget.variants)
                        item: item.tier == null
                            ? item.title
                            : 'T${item.tier}.${item.enchantment ?? 0}',
                    },
                    onChanged: widget.onVariantChanged,
                  ),
                  const SizedBox(height: 14),
                ],
                PeriodControl(
                  selected: widget.period,
                  custom: widget.customPeriod,
                  onChanged: widget.onPeriodChanged,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    WatchPriceButton(
                      api: widget.api,
                      item: widget.item,
                      city: widget.activeCity,
                      quality: widget.onlyQuality ??
                          (widget.activeCity == null ? null : widget.quality),
                    ),
                    if (widget.onTrade != null)
                      TextButton.icon(
                        onPressed: () => widget.onTrade!(TradeSelection(
                          item: widget.item,
                          sellCity: widget.activeCity,
                          quality: widget.quality,
                        )),
                        icon: const Icon(Icons.swap_horiz),
                        label: const Text('Рассчитать сделку'),
                      ),
                    if (widget.onCraft != null && widget.item.craftable)
                      TextButton.icon(
                        onPressed: () => widget.onCraft!(widget.item),
                        icon: const Icon(Icons.handyman_outlined),
                        label: const Text('Рассчитать крафт'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Load(
            future: comparison,
            retry: () => setState(() {
              comparison = fetch();
            }),
            builder: (data) {
              if (data.isEmpty) {
                return const Surface(
                  child: Empty('Нет данных о продажах за период'),
                );
              }
              final activeCity = widget.activeCity;
              final orderedCities = [
                ...data.where((city) => city.city == activeCity),
                ...data.where((city) => city.city != activeCity),
              ];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Surface(
                    title: 'Продажи по городам',
                    child: Wrap(
                      spacing: 16,
                      runSpacing: 8,
                      children: [
                        for (final quality in qualities.keys)
                          if (widget.onlyQuality == null ||
                              widget.onlyQuality == quality)
                            _QualityLabel(quality,
                                active: (activeCity != null ||
                                        widget.onlyQuality != null) &&
                                    quality == widget.quality),
                      ],
                    ),
                  ),
                  for (final city in orderedCities)
                    Padding(
                      key: ValueKey(city.city),
                      padding: const EdgeInsets.only(top: 8),
                      child: _CityMarket(
                        city: city,
                        range: widget.range,
                        initiallyExpanded: expansionOverrides[city.city] ??
                            (city.city == activeCity || city.hasSales),
                        onExpansionChanged: (expanded) =>
                            expansionOverrides[city.city] = expanded,
                        item: widget.item,
                        api: widget.api,
                        initialQuality: widget.quality,
                        active: city.city == activeCity,
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      );
}

class _CityHistory {
  _CityHistory.fromJson(Json row, {int? onlyQuality})
      : city = string(row['city']),
        histories = objects(row['qualities'])
            .map(_QualityHistory.fromJson)
            .where((history) =>
                qualities.containsKey(history.quality) &&
                (onlyQuality == null || history.quality == onlyQuality))
            .toList()
          ..sort((a, b) => a.quality.compareTo(b.quality));

  final String city;
  final List<_QualityHistory> histories;

  bool get hasSales => histories.any((history) => history.points.isNotEmpty);
}

class _QualityHistory {
  _QualityHistory.fromJson(Json row)
      : quality = number(row['quality'])?.toInt() ?? 0,
        interval = Duration(
          hours: math.max(1, number(row['granularity_hours'])?.toInt() ?? 24),
        ),
        points = (objects(row['history'])
            .map(SalePoint.fromJson)
            .whereType<SalePoint>()
            .toList()
          ..sort((a, b) => a.time.compareTo(b.time)));

  final int quality;
  final Duration interval;
  final List<SalePoint> points;

  Color get color => _qualityColors[quality]!;
}

const _qualityColors = {
  1: Color(0xff285854),
  2: Color(0xff245285),
  3: Color(0xff805107),
  4: Color(0xff694476),
  5: Color(0xff932d35),
};

class _QualityLabel extends StatelessWidget {
  const _QualityLabel(this.quality, {this.value, this.active = false});

  final int quality;
  final String? value;
  final bool active;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: active ? true : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, color: _qualityColors[quality], size: 10),
            const SizedBox(width: 6),
            Text(
              value == null
                  ? qualityName(quality)
                  : '${qualityName(quality)} · $value',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: active ? accentInk : null,
                    fontWeight: active ? FontWeight.w700 : null,
                  ),
            ),
          ],
        ),
      );
}

class _CityMarket extends StatelessWidget {
  const _CityMarket({
    required this.city,
    required this.range,
    required this.initiallyExpanded,
    required this.onExpansionChanged,
    required this.item,
    required this.api,
    required this.initialQuality,
    required this.active,
  });

  final _CityHistory city;
  final DateTimeRange range;
  final bool initiallyExpanded;
  final ValueChanged<bool> onExpansionChanged;
  final MarketItem item;
  final MarketApi api;
  final int initialQuality;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final intervals = {
      for (final history in city.histories)
        if (history.points.isNotEmpty) history.interval.inHours,
    };
    return Surface(
      padding: 0,
      child: ExpansionTile(
        initiallyExpanded: initiallyExpanded,
        onExpansionChanged: onExpansionChanged,
        title: Text(
          cityName(city.city),
          style: active ? const TextStyle(color: accentInk) : null,
        ),
        subtitle: Text(
          switch (intervals.length) {
            0 => 'Нет данных о продажах за период',
            1 => 'Интервал данных: ${intervals.single} ч',
            _ => 'Интервал данных зависит от качества',
          },
          style: const TextStyle(color: muted),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        children: [
          if (city.hasSales) ...[
            if (intervals.length > 1)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    for (final history in city.histories)
                      if (history.points.isNotEmpty)
                        _QualityLabel(
                          history.quality,
                          value: '${history.interval.inHours} ч',
                        ),
                  ],
                ),
              ),
            _SaleChart(
              histories: city.histories,
              range: range,
              volume: false,
            ),
            const SizedBox(height: 14),
            _SaleChart(
              histories: city.histories,
              range: range,
              volume: true,
            ),
            const SizedBox(height: 10),
          ],
          _CityQuotes(
            item: item,
            api: api,
            city: city.city,
            range: range,
            initialQuality: initialQuality,
            initiallyExpanded: active,
          ),
        ],
      ),
    );
  }
}

class _CityQuotes extends StatefulWidget {
  const _CityQuotes({
    required this.item,
    required this.api,
    required this.city,
    required this.range,
    required this.initialQuality,
    required this.initiallyExpanded,
  });

  final MarketItem item;
  final MarketApi api;
  final String city;
  final DateTimeRange range;
  final int initialQuality;
  final bool initiallyExpanded;

  @override
  State<_CityQuotes> createState() => _CityQuotesState();
}

class _CityQuotesState extends State<_CityQuotes> {
  late int quality = widget.initialQuality;
  Future<MarketSeries>? quotes;

  @override
  void initState() {
    super.initState();
    if (widget.initiallyExpanded) quotes = load();
  }

  Future<MarketSeries> load() => widget.api.market(
        widget.item.id,
        widget.city,
        quality,
        widget.range.start,
        widget.range.end,
      )..ignore();

  void fetch() => setState(() {
        quotes = load();
      });

  @override
  void didUpdateWidget(_CityQuotes oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previousQuality = quality;
    if (oldWidget.initialQuality != widget.initialQuality &&
        quality == oldWidget.initialQuality) {
      quality = widget.initialQuality;
    }
    if (quotes != null &&
        (quality != previousQuality ||
            oldWidget.range != widget.range ||
            oldWidget.api != widget.api)) quotes = load();
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
        initiallyExpanded: widget.initiallyExpanded,
        title: const Text('Котировки'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 4),
        onExpansionChanged: (expanded) {
          if (expanded && quotes == null) fetch();
        },
        children: [
          Select(
            label: 'Качество для котировок',
            value: quality,
            options: qualities,
            onChanged: (value) {
              quality = value;
              fetch();
            },
          ),
          const SizedBox(height: 10),
          if (quotes case final request?)
            Load(
              future: request,
              retry: fetch,
              builder: (data) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Quotes(data),
                  if (data.history.isNotEmpty) ...[
                    const Divider(),
                    Fields(
                      minimum: 140,
                      children: [
                        Metric('Средняя цена за период', amount(data.average)),
                        MovementValue(data.change,
                            label: 'Устойчивое изменение цены'),
                        MovementValue(data.rawChange,
                            label: 'По первой и последней цене'),
                        Metric(
                            'Отклонение от средней', percent(data.deviation)),
                        Metric('Продано за период, шт.', amount(data.volume)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
}

class _Quotes extends StatelessWidget {
  const _Quotes(this.data);
  final MarketSeries data;

  @override
  Widget build(BuildContext context) {
    final depth = [
      for (final side in ['sell', 'buy'])
        for (final level in objects(data.depth[side])) (side, level),
    ];
    if (data.quotes.isEmpty && depth.isEmpty && data.anchor == null) {
      return const Empty('На этом рынке котировок пока нет.');
    }
    final anchors =
        data.anchor is List ? objects(data.anchor) : [object(data.anchor)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final quote in data.quotes)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              quote.stale ? Icons.history : Icons.schedule,
              color: quote.stale ? negativeInk : muted,
            ),
            title: Text(switch (quote.side) {
              'sell' || 'sell_price_min' || 'ask' => 'Предложение продажи',
              'buy' || 'buy_price_max' || 'bid' => 'Спрос на покупку',
              _ => 'Рыночная цена',
            }),
            subtitle: Text(
              quote.stale
                  ? 'Устарела · ${dateText(quote.observedAt, time: true)}'
                  : dateText(quote.observedAt, time: true),
            ),
            trailing: Text(
              amount(quote.price),
              style: const TextStyle(color: accentInk, fontSize: 16),
            ),
          ),
        for (final anchor in anchors.where((value) => value.isNotEmpty))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.history, color: negativeInk),
            title: const Text('Исторический снимок'),
            subtitle: Text(dateValue(anchor['observed_at'], time: true)),
            trailing: Text(amount(anchor['price'])),
          ),
        if (depth.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Уровни стакана'),
            children: [
              for (final (side, level) in depth.take(24))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${side == 'buy' ? 'Покупка' : 'Продажа'} · ${amount(level['amount'])} шт.',
                  ),
                  subtitle: Text(dateValue(level['updated_at'], time: true)),
                  trailing: Text(amount(level['price'])),
                ),
            ],
          ),
      ],
    );
  }
}

class _SaleChart extends StatefulWidget {
  const _SaleChart({
    required this.histories,
    required this.range,
    required this.volume,
  });

  final List<_QualityHistory> histories;
  final DateTimeRange range;
  final bool volume;

  @override
  State<_SaleChart> createState() => _SaleChartState();
}

class _SaleChartState extends State<_SaleChart> {
  DateTime? cursor;

  @override
  void didUpdateWidget(_SaleChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.histories != widget.histories ||
        oldWidget.range != widget.range) {
      cursor = null;
    }
  }

  num? valueOf(SalePoint point) => widget.volume ? point.volume : point.price;

  @override
  Widget build(BuildContext context) {
    final label = widget.volume ? 'Объём продаж, шт.' : 'Средняя цена, серебро';
    final valuesAt = <DateTime, List<(_QualityHistory, num)>>{};
    for (final history in widget.histories) {
      for (final point in history.points) {
        if (valueOf(point) case final value?) {
          (valuesAt[point.time] ??= []).add((history, value));
        }
      }
    }
    if (valuesAt.isEmpty) {
      return Text('$label · нет наблюдений',
          style: const TextStyle(color: muted));
    }
    final selection = valuesAt[cursor];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 5),
        LayoutBuilder(
          builder: (context, constraints) {
            void select(Offset position) {
              final proportion = ((position.dx - _Plot.left) /
                      math.max(1,
                          constraints.maxWidth - _Plot.left - _Plot.rightInset))
                  .clamp(0, 1);
              final target = widget.range.start.millisecondsSinceEpoch +
                  proportion * widget.range.duration.inMilliseconds;
              DateTime? nearest;
              num nearestDistance = double.infinity;
              for (final entry in valuesAt.entries) {
                final distance =
                    (entry.key.millisecondsSinceEpoch - target).abs();
                // Limit snapping to adjacent buckets so gaps remain inspectable.
                final neighbourhood = entry.value
                        .map((value) => value.$1.interval.inMilliseconds)
                        .reduce(math.min) /
                    2;
                if (distance <= neighbourhood && distance < nearestDistance) {
                  nearest = entry.key;
                  nearestDistance = distance;
                }
              }
              if (cursor != nearest) setState(() => cursor = nearest);
            }

            return Semantics(
              label: '$label. Интервалов с данными: ${valuesAt.length}.',
              child: MouseRegion(
                onHover: (event) => select(event.localPosition),
                onExit: (_) {
                  if (cursor != null) setState(() => cursor = null);
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (event) => select(event.localPosition),
                  onHorizontalDragUpdate: (event) =>
                      select(event.localPosition),
                  child: SizedBox(
                    height: 148,
                    width: double.infinity,
                    child: CustomPaint(
                      painter: _Plot(
                        widget.histories,
                        widget.range,
                        widget.volume,
                        cursor,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        if (selection != null) ...[
          Text(
            dateText(cursor, time: true),
            style: const TextStyle(fontSize: 12, color: muted),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              for (final (history, value) in selection)
                _QualityLabel(history.quality, value: amount(value)),
            ],
          ),
        ],
      ],
    );
  }
}

class _Plot extends CustomPainter {
  const _Plot(this.histories, this.range, this.volume, this.cursor);

  static const left = 52.0;
  static const rightInset = 11.0;
  final List<_QualityHistory> histories;
  final DateTimeRange range;
  final bool volume;
  final DateTime? cursor;

  num? valueOf(SalePoint point) => volume ? point.volume : point.price;

  @override
  void paint(Canvas canvas, Size size) {
    const top = 9.0;
    final right = size.width - rightInset;
    final floor = size.height - 20;
    if (right <= left) return;
    final values = histories
        .expand((history) => history.points)
        .map(valueOf)
        .whereType<num>();
    if (values.isEmpty) return;
    final minimum = volume ? 0.0 : values.reduce(math.min).toDouble();
    final maximum = values.reduce(math.max).toDouble();
    final span = math.max(maximum - minimum, 1.0);
    final width = right - left;
    final duration = math.max(1, range.duration.inMilliseconds);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTRB(left, top, right, floor), const Radius.circular(4)),
      Paint()..color = paperInset,
    );
    final grid = Paint()..color = warmBorder.withValues(alpha: .46);

    double xAt(DateTime time) {
      final ratio =
          ((time.millisecondsSinceEpoch - range.start.millisecondsSinceEpoch) /
                  duration)
              .clamp(0, 1);
      return left + width * ratio;
    }

    void label(String value, double x, double y, {bool rightAligned = false}) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: const TextStyle(fontSize: 10, color: muted),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 80);
      painter.paint(canvas, Offset(rightAligned ? x - painter.width : x, y));
      painter.dispose();
    }

    for (var tick = 0; tick < 4; tick++) {
      final y = floor - (floor - top) * tick / 3;
      canvas.drawLine(Offset(left, y), Offset(right, y), grid);
      label(compactAmount(minimum + span * tick / 3), 0, y - 6);
    }
    final dateFormat = DateFormat(
      range.duration <= const Duration(hours: 36) ? 'dd.MM HH:mm' : 'dd.MM',
    );
    label(dateFormat.format(range.start.toLocal()), left, floor + 4);
    if (width > 100) {
      label(dateFormat.format(range.end.toLocal()), right, floor + 4,
          rightAligned: true);
    }

    if (cursor case final time?) {
      final x = xAt(time);
      canvas.drawLine(Offset(x, top), Offset(x, floor), Paint()..color = muted);
    }

    final intervalCounts = <DateTime, int>{};
    final renderedBars = <DateTime, int>{};
    if (volume) {
      for (final history in histories) {
        for (final point in history.points) {
          if (point.volume != null) {
            intervalCounts.update(point.time, (count) => count + 1,
                ifAbsent: () => 1);
          }
        }
      }
    }
    for (final history in histories) {
      final stroke = Paint()
        ..color = history.color
        ..strokeWidth = volume ? 3 : 2;
      Offset? previous;
      DateTime? previousTime;
      for (final point in history.points) {
        final value = valueOf(point);
        if (value == null) {
          previous = null;
          previousTime = null;
          continue;
        }
        final marker = Offset(
          xAt(point.time),
          floor - (value - minimum) / span * (floor - top),
        );
        if (volume) {
          final count = intervalCounts[point.time]!;
          final slot = renderedBars.update(point.time, (index) => index + 1,
              ifAbsent: () => 0);
          final x = marker.dx + (slot - (count - 1) / 2) * 4;
          canvas.drawLine(Offset(x, floor), Offset(x, marker.dy), stroke);
        } else {
          if (previous != null &&
              point.time.difference(previousTime!) <= history.interval) {
            canvas.drawLine(previous, marker, stroke);
          }
          canvas.drawCircle(marker, point.time == cursor ? 4 : 2.5, stroke);
        }
        previous = marker;
        previousTime = point.time;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _Plot oldDelegate) =>
      histories != oldDelegate.histories ||
      range != oldDelegate.range ||
      volume != oldDelegate.volume ||
      cursor != oldDelegate.cursor;
}
