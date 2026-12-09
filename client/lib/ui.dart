import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'api.dart';
import 'endpoint_store.dart' as store;

import 'market_theme.dart';

export 'market_theme.dart';

class MarketSwitch extends StatelessWidget {
  const MarketSwitch({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          excludeFromSemantics: true,
          onTap: () => onChanged(!value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Switch(value: value, onChanged: onChanged),
                const SizedBox(width: 6),
                Flexible(child: Text(label)),
              ],
            ),
          ),
        ),
      );
}

const cities = {
  'Bridgewatch': 'Бриджуотч',
  'Fort Sterling': 'Форт-Стерлинг',
  'Lymhurst': 'Лимхёрст',
  'Martlock': 'Мартлок',
  'Thetford': 'Тетфорд',
  'Caerleon': 'Карлеон',
  'Brecilien': 'Бресилиен',
  'Black Market': 'Чёрный рынок',
};
const qualities = {
  1: 'Обычное',
  2: 'Хорошее',
  3: 'Выдающееся',
  4: 'Отличное',
  5: 'Шедевр',
};
const sellModes = {'list': 'Выставить продажу', 'instant': 'Продать мгновенно'};
const buyModes = {'instant': 'Купить мгновенно', 'order': 'Выставить покупку'};

String cityName(Object? city) => cities[city] ?? string(city, '—');
String qualityName(Object? quality) => qualities[quality] ?? '—';
String amount(Object? value) =>
    value is num ? NumberFormat('#,##0.##', 'ru').format(value) : '—';
String compactAmount(num value) =>
    NumberFormat.compact(locale: 'ru').format(value);
String percent(Object? value) => value is num ? '${amount(value)}%' : '—';
String dateText(DateTime? value, {bool time = false}) => value == null
    ? '—'
    : DateFormat(time ? 'dd.MM.y HH:mm' : 'dd.MM.y').format(value.toLocal());
String dateValue(Object? value, {bool time = false}) =>
    dateText(stamp(value), time: time);
num? parseAmount(String value) =>
    num.tryParse(value.replaceAll(RegExp(r'\s'), '').replaceAll(',', '.'));
String requestId() {
  final random = Random.secure();
  return List.generate(
    18,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class PageBody extends StatelessWidget {
  const PageBody({
    super.key,
    required this.title,
    required this.children,
    this.action,
  });
  final String title;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 23, 20, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1240),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    Text(
                      title,
                      style:
                          Theme.of(context).textTheme.headlineMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: ink,
                                letterSpacing: -.35,
                              ),
                    ),
                    if (action != null) action!,
                  ],
                ),
                const SizedBox(height: 11),
                const Divider(height: 1, color: warmBorder),
                const SizedBox(height: 14),
                for (final child in children)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 16), child: child),
              ],
            ),
          ),
        ),
      );
}

class Surface extends StatelessWidget {
  const Surface({
    super.key,
    required this.child,
    this.title,
    this.padding = 16,
  });
  final String? title;
  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) => Material(
        color: paperLight,
        clipBehavior: Clip.antiAlias,
        shape: panelShape,
        child: Padding(
          padding: EdgeInsets.all(padding),
          child: title == null
              ? child
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title!,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: accentInk, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    const Divider(height: 1),
                    const SizedBox(height: 10),
                    child,
                  ],
                ),
        ),
      );
}

class Fields extends StatelessWidget {
  const Fields({
    super.key,
    required this.children,
    this.minimum = 145,
    this.crossAxisAlignment = WrapCrossAlignment.center,
  });
  final List<Widget> children;
  final double minimum;
  final WrapCrossAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final columns = min(
            children.length,
            max(1, ((constraints.maxWidth + 10) / (minimum + 10)).floor()),
          );
          final width = (constraints.maxWidth - (columns - 1) * 10) / columns;
          return Wrap(
            spacing: 10,
            runSpacing: 12,
            crossAxisAlignment: crossAxisAlignment,
            children: [
              for (final child in children)
                SizedBox(width: width, child: child),
            ],
          );
        },
      );
}

class FieldLabel extends StatelessWidget {
  const FieldLabel(this.label, {super.key, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child:
                  Text(label, style: Theme.of(context).textTheme.labelMedium),
            ),
            child,
          ],
        ),
      );
}

class Select<T> extends StatelessWidget {
  const Select({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) => FieldLabel(
        label,
        child: InputDecorator(
          decoration: InputDecoration(
            enabled: onChanged != null,
            isDense: true,
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              elevation: 3,
              value: options.containsKey(value) ? value : null,
              isExpanded: true,
              isDense: true,
              items: options.entries
                  .map(
                    (option) => DropdownMenuItem(
                      value: option.key,
                      child:
                          Text(option.value, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(),
              onChanged: onChanged == null
                  ? null
                  : (value) {
                      if (value != null) onChanged!(value);
                    },
            ),
          ),
        ),
      );
}

class NumField extends StatelessWidget {
  const NumField({
    super.key,
    required this.label,
    required this.controller,
    this.decimal = false,
    this.onChanged,
  });
  final String label;
  final TextEditingController controller;
  final bool decimal;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => FieldLabel(
        label,
        child: TextField(
          controller: controller,
          onChanged: onChanged,
          keyboardType: TextInputType.numberWithOptions(decimal: decimal),
        ),
      );
}

class Empty extends StatelessWidget {
  const Empty(
    this.message, {
    super.key,
    this.icon = Icons.info_outline,
    this.retry,
  });
  final String message;
  final IconData icon;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                size: 27),
            const SizedBox(height: 7),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            if (retry != null)
              TextButton.icon(
                onPressed: retry,
                icon: const Icon(Icons.refresh),
                label: const Text('Повторить'),
              ),
          ],
        ),
      );
}

class Load<T> extends StatelessWidget {
  const Load({
    super.key,
    required this.future,
    required this.builder,
    required this.retry,
  });
  final Future<T> future;
  final Widget Function(T) builder;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            final error = snapshot.error;
            return Empty(
              error is ApiException
                  ? error.message
                  : 'Не удалось загрузить данные.',
              icon: Icons.cloud_off_outlined,
              retry: retry,
            );
          }
          return builder(snapshot.requireData);
        },
      );
}

class Metric extends StatelessWidget {
  const Metric(this.label, this.value, {super.key, this.tone = accentInk});
  final String label;
  final String value;
  final Color tone;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: muted, fontSize: 12)),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              color: tone,
              fontWeight: FontWeight.w600,
              fontSize: 17,
            ),
          ),
        ],
      );
}

class MovementValue extends StatelessWidget {
  const MovementValue(this.value, {super.key, this.label});
  final num? value;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final change = value;
    final color = movementColor(change);
    final formatted = percent(change?.abs());
    final (icon, description) = switch (change) {
      null => (null, 'Нет данных об изменении цены'),
      > 0 => (Icons.arrow_upward, 'Рост цены на $formatted'),
      < 0 => (Icons.arrow_downward, 'Падение цены на $formatted'),
      _ => (null, 'Цена не изменилась'),
    };
    final result = Semantics(
      label: description,
      excludeSemantics: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: label == null ? 16 : 18, color: color),
          const SizedBox(width: 3),
        ],
        Text(formatted,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: label == null ? null : 17,
            )),
      ]),
    );
    final title = label;
    return title == null
        ? result
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(color: muted, fontSize: 12)),
              const SizedBox(height: 3),
              result,
            ],
          );
  }
}

Color movementColor(num? value) => switch (value) {
      null => muted,
      > 0 => positiveInk,
      < 0 => negativeInk,
      _ => muted,
    };

class ItemIcon extends StatelessWidget {
  const ItemIcon(this.item, {super.key, this.size = 44});
  final MarketItem item;
  final double size;

  static final bundledIcons = AssetManifest.loadFromAssetBundle(rootBundle)
      .then((manifest) => manifest.listAssets().toSet());

  Widget fallback() {
    final icon = switch (item.category.toLowerCase()) {
      'weapon' || 'weapons' => Icons.gavel_outlined,
      'armor' || 'armors' => Icons.shield_outlined,
      'material' ||
      'materials' ||
      'resource' ||
      'resources' =>
        Icons.layers_outlined,
      _ => Icons.diamond_outlined,
    };
    return Icon(icon, color: accentInk, size: size * .48);
  }

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: panel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: warmBorder),
        ),
        child: FutureBuilder<Set<String>>(
          future: bundledIcons,
          builder: (context, snapshot) {
            final paths = snapshot.data;
            final exact = 'assets/albion/${item.id}.png';
            final base = 'assets/albion/${item.id.split('@').first}.png';
            final path = paths?.contains(exact) == true ? exact : base;
            if (paths?.contains(path) != true) return fallback();
            return Image.asset(
              path,
              fit: BoxFit.contain,
              excludeFromSemantics: true,
              errorBuilder: (context, error, stack) => fallback(),
            );
          },
        ),
      );
}

class MarketPeriod {
  const MarketPeriod(this.label, this.duration);
  final String label;
  final Duration duration;
}

const marketPeriods = [
  MarketPeriod('1 день', Duration(days: 1)),
  MarketPeriod('7 дней', Duration(days: 7)),
  MarketPeriod('1 месяц', Duration(days: 30)),
  MarketPeriod('3 месяца', Duration(days: 90)),
];

class PeriodControl extends StatelessWidget {
  const PeriodControl({
    super.key,
    required this.selected,
    required this.onChanged,
    this.custom,
  });
  final int selected;
  final DateTimeRange? custom;
  final void Function(int, DateTimeRange?) onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (index, period) in marketPeriods.indexed)
            ChoiceChip(
              label: Text(period.label),
              selected: selected == index,
              onSelected: (_) => onChanged(index, null),
            ),
          FilterChip(
            avatar: const Icon(Icons.calendar_month_outlined, size: 16),
            label: Text(
              custom == null
                  ? 'Даты'
                  : '${dateText(custom!.start)} – ${dateText(custom!.end)}',
            ),
            selected: custom != null,
            onSelected: (_) async {
              final now = DateTime.now();
              final range = await showDateRangePicker(
                context: context,
                firstDate: now.subtract(const Duration(days: 90)),
                lastDate: now,
                initialDateRange: custom,
              );
              if (range != null) onChanged(-1, range);
            },
          ),
        ],
      );
}

DateTimeRange periodRange(int selected, DateTimeRange? custom) {
  final now = DateTime.now();
  if (custom != null) {
    final end = custom.end.add(const Duration(days: 1));
    return DateTimeRange(
      start: custom.start,
      end: end.isAfter(now) ? now : end,
    );
  }
  return DateTimeRange(
    start: now.subtract(marketPeriods[selected].duration),
    end: now,
  );
}

Future<MarketItem?> pickItem(
  BuildContext context,
  MarketApi api, {
  bool craftableOnly = false,
}) async {
  final initial = _lastItemPickerFilters ??=
      parseItemPickerFilters(store.readItemPickerFilters());
  var latest = initial;
  final item = await showDialog<MarketItem>(
    context: context,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: SizedBox(
        width: 750,
        height: 570,
        child: ItemPicker(
          api: api,
          craftableOnly: craftableOnly,
          initialFilters: initial,
          onFiltersChanged: (value) => latest = value,
        ),
      ),
    ),
  );
  if (latest != initial) {
    _lastItemPickerFilters = latest;
    await store.writeItemPickerFilters(
        '${latest.tier},${latest.quality},${latest.enchantment}');
  }
  return item;
}

typedef ItemPickerFilters = ({int tier, int quality, int enchantment});
const defaultItemPickerFilters = (tier: 4, quality: 1, enchantment: 0);
ItemPickerFilters? _lastItemPickerFilters;

ItemPickerFilters parseItemPickerFilters(String? saved) {
  final values = saved?.split(',').map(int.tryParse).toList();
  if (values case [final int tier, final int quality, final int enchantment]
      when tier >= 0 &&
          tier <= 8 &&
          quality >= 0 &&
          quality <= 5 &&
          enchantment >= -1 &&
          enchantment <= 4) {
    return (tier: tier, quality: quality, enchantment: enchantment);
  }
  return defaultItemPickerFilters;
}

class ItemPicker extends StatefulWidget {
  const ItemPicker({
    super.key,
    required this.api,
    required this.craftableOnly,
    required this.initialFilters,
    required this.onFiltersChanged,
  });
  final MarketApi api;
  final bool craftableOnly;
  final ItemPickerFilters initialFilters;
  final ValueChanged<ItemPickerFilters> onFiltersChanged;

  @override
  State<ItemPicker> createState() => _ItemPickerState();
}

class _ItemPickerState extends State<ItemPicker> {
  final search = TextEditingController();
  late ItemPickerFilters filters = widget.initialFilters;
  Timer? debounce;
  late Future<CatalogPage> results = fetch();
  Future<CatalogPage> fetch() => widget.api.catalog({
        'q': search.text.trim(),
        if (filters.tier != 0) 'tier': filters.tier,
        if (filters.quality != 0) 'quality': filters.quality,
        if (filters.enchantment != -1) 'enchantment': filters.enchantment,
        if (widget.craftableOnly) 'craftable': true,
        'limit': 50,
      });

  void refresh([ItemPickerFilters? value]) {
    debounce?.cancel();
    setState(() {
      if (value != null) filters = value;
      results = fetch();
    });
    if (value != null) widget.onFiltersChanged(value);
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  Widget searchBar() {
    final field = FieldLabel(
      'Название или ID',
      child: TextField(
        controller: search,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(
          prefixIcon: Icon(Icons.search),
        ),
        onSubmitted: (_) => refresh(),
        onChanged: (_) {
          debounce?.cancel();
          debounce = Timer(const Duration(milliseconds: 250), refresh);
        },
      ),
    );
    final controls = [
      Select<int>(
        label: 'Тир',
        value: filters.tier,
        options: {0: 'Все', for (var n = 1; n <= 8; n++) n: 'T$n'},
        onChanged: (value) => refresh((
          tier: value,
          quality: filters.quality,
          enchantment: filters.enchantment,
        )),
      ),
      Select<int>(
        label: 'Качество',
        value: filters.quality,
        options: {0: 'Все', ...qualities},
        onChanged: (value) => refresh((
          tier: filters.tier,
          quality: value,
          enchantment: filters.enchantment,
        )),
      ),
      Select<int>(
        label: 'Зачарование',
        value: filters.enchantment,
        options: {-1: 'Все', for (var n = 0; n <= 4; n++) n: '$n'},
        onChanged: (value) => refresh((
          tier: filters.tier,
          quality: filters.quality,
          enchantment: value,
        )),
      ),
    ];
    return LayoutBuilder(builder: (_, constraints) {
      if (constraints.maxWidth >= 560) {
        return Row(
          spacing: 8,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: field),
            SizedBox(width: 76, child: controls[0]),
            SizedBox(width: 116, child: controls[1]),
            SizedBox(width: 122, child: controls[2]),
          ],
        );
      }
      return Column(
        spacing: 8,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field,
          Fields(
            minimum: 96,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: controls,
          ),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Выберите предмет',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'Закрыть',
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 8),
            searchBar(),
            const SizedBox(height: 6),
            Expanded(
              child: Load(
                future: results,
                retry: refresh,
                builder: (page) {
                  final items = widget.craftableOnly
                      ? page.items.where((item) => item.craftable).toList()
                      : page.items;
                  if (items.isEmpty)
                    return const Empty('Подходящие предметы не найдены.');
                  return ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      return ListTile(
                        leading: ItemIcon(item),
                        title: Text(item.variantTitle),
                        subtitle: Text(item.id),
                        onTap: () => Navigator.pop(context, item),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      );
}
