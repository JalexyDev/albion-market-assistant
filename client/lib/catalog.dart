import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import 'api.dart';
import 'ui.dart';

const categoryNames = {
  'weapon': 'Оружие',
  'weapons': 'Оружие',
  'armor': 'Доспехи',
  'armors': 'Доспехи',
  'accessories': 'Аксессуары',
  'material': 'Материалы',
  'materials': 'Материалы',
  'resources': 'Ресурсы',
  'resource': 'Ресурсы',
  'consumables': 'Расходники',
  'consumable': 'Расходники',
  'mount': 'Маунты',
  'mounts': 'Маунты',
  'tool': 'Инструменты',
  'tools': 'Инструменты',
  'other': 'Другое',
};

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({
    super.key,
    required this.api,
    this.initialItem,
    this.onTrade,
    this.onCraft,
  });
  final MarketApi api;
  final MarketItem? initialItem;
  final ValueChanged<MarketItem>? onTrade;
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
  String query = '';
  int tier = 0;
  int enchantment = -1;
  int quality = 0;
  int offset = 0;
  late Future<CatalogPage> results = fetch();
  late MarketItem? selection = widget.initialItem;
  List<String> categories = [];

  Future<CatalogPage> fetch() => widget.api.catalog({
        'q': query,
        'category': category,
        'tier': tier == 0 ? null : tier,
        'enchantment': enchantment == -1 ? null : enchantment,
        'quality': quality == 0 ? null : quality,
        'limit': pageSize,
        'offset': offset,
      }).then((page) {
        if (page.categories.isNotEmpty && mounted) {
          setState(() => categories = page.categories);
        }
        return page;
      });

  void filter(VoidCallback mutation) => setState(() {
        mutation();
        offset = 0;
        results = fetch();
      });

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
  void didUpdateWidget(CatalogScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialItem != oldWidget.initialItem &&
        widget.initialItem != null) {
      selection = widget.initialItem;
    }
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
                TextField(
                  controller: search,
                  focusNode: searchFocus,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    labelText: 'Название или ID',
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
                const SizedBox(height: 14),
                Fields(
                  minimum: 130,
                  children: [
                    Select(
                      label: 'Категория',
                      value: category,
                      options: {
                        '': 'Все',
                        for (final value in categories)
                          value: categoryNames[value] ?? value,
                      },
                      onChanged: (value) => filter(() => category = value),
                    ),
                    Select(
                      label: 'Тир',
                      value: tier,
                      options: {
                        0: 'Все',
                        for (var n = 1; n <= 8; n++) n: 'T$n'
                      },
                      onChanged: (value) => filter(() => tier = value),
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
                    Select(
                      label: 'Качество',
                      value: quality,
                      options: {0: 'Все', ...qualities},
                      onChanged: (value) => filter(() => quality = value),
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
              retry: () => setState(() => results = fetch()),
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
                            if (item.tier != null)
                              'T${item.tier}${item.enchantment == null || item.enchantment == 0 ? '' : '.${item.enchantment}'}',
                            if (item.category.isNotEmpty)
                              categoryNames[item.category] ?? item.category,
                          ].join(' · '),
                        ),
                        selected: selection?.id == item.id,
                        selectedTileColor: const Color(0xff26393c),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 18),
                        onTap: () => setState(() => selection = item),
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

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
              searchFocus.requestFocus(),
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
              searchFocus.requestFocus(),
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
        key: ValueKey((item.id, quality)),
        api: widget.api,
        item: item,
        quality: quality == 0 ? 1 : quality,
        heading: heading,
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
    required this.heading,
    this.onTrade,
    this.onCraft,
  });
  final MarketApi api;
  final MarketItem item;
  final int quality;
  final bool heading;
  final ValueChanged<MarketItem>? onTrade;
  final ValueChanged<MarketItem>? onCraft;

  @override
  State<ItemMarket> createState() => _ItemMarketState();
}

class _ItemMarketState extends State<ItemMarket> {
  String city = 'Bridgewatch';
  late int quality = widget.quality;
  int period = 1;
  DateTimeRange? custom;
  late Future<MarketSeries> series = fetch();

  Future<MarketSeries> fetch() {
    final range = periodRange(period, custom);
    return widget.api.market(
      widget.item.id,
      city,
      quality,
      range.start,
      range.end,
    );
  }

  void update(VoidCallback change) => setState(() {
        change();
        series = fetch();
      });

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
                              widget.item.title,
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
                Fields(
                  children: [
                    Select(
                      label: 'Рынок',
                      value: city,
                      options: cities,
                      onChanged: (value) => update(() => city = value),
                    ),
                    Select(
                      label: 'Качество',
                      value: quality,
                      options: qualities,
                      onChanged: (value) => update(() => quality = value),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                PeriodControl(
                  selected: period,
                  custom: custom,
                  onChanged: (index, range) => update(() {
                    period = index;
                    custom = range;
                  }),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (widget.onTrade != null)
                      TextButton.icon(
                        onPressed: () => widget.onTrade!(widget.item),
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
            future: series,
            retry: () => update(() {}),
            builder: (data) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Surface(
                    title: 'Продажи за период',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Fields(
                          children: [
                            Metric('Средняя цена', amount(data.average)),
                            Metric(
                              'Изменение цены',
                              movement(data.change),
                              tone: movementColor(data.change),
                            ),
                            Metric(
                              'Отклонение от средней',
                              percent(data.deviation),
                            ),
                            Metric('Продано, шт.', amount(data.volume)),
                          ],
                        ),
                        const SizedBox(height: 14),
                        if (data.history.isEmpty)
                          const Empty(
                            'За выбранный период продаж не наблюдалось.',
                            icon: Icons.insights,
                          )
                        else ...[
                          SaleChart(
                            points: data.history,
                            range: periodRange(period, custom),
                            volume: false,
                          ),
                          const SizedBox(height: 18),
                          SaleChart(
                            points: data.history,
                            range: periodRange(period, custom),
                            volume: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Surface(title: 'Котировки', child: _Quotes(data)),
                ],
              );
            },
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
              color: quote.stale ? coral : muted,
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
              style: const TextStyle(color: gold, fontSize: 16),
            ),
          ),
        for (final anchor in anchors.where((value) => value.isNotEmpty))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.history, color: coral),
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

class SaleChart extends StatefulWidget {
  const SaleChart({
    super.key,
    required this.points,
    required this.range,
    required this.volume,
  });
  final List<SalePoint> points;
  final DateTimeRange range;
  final bool volume;

  @override
  State<SaleChart> createState() => _SaleChartState();
}

class _SaleChartState extends State<SaleChart> {
  SalePoint? cursor;

  @override
  void didUpdateWidget(SaleChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.points != widget.points) cursor = null;
  }

  @override
  Widget build(BuildContext context) {
    final points =
        widget.points.where((point) => valueOf(point) != null).toList();
    final label = widget.volume ? 'Объём продаж, шт.' : 'Средняя цена, серебро';
    if (points.isEmpty)
      return Text(
        '$label · нет наблюдений',
        style: const TextStyle(color: muted),
      );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 3),
        if (cursor case final point?)
          Text(
            '${dateText(point.time, time: true)} · ${amount(valueOf(point))}',
            style: const TextStyle(fontSize: 12, color: gold),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            void select(Offset position) {
              final proportion =
                  ((position.dx - 52) / math.max(1, constraints.maxWidth - 63))
                      .clamp(0, 1);
              final target = widget.range.start.millisecondsSinceEpoch +
                  proportion * widget.range.duration.inMilliseconds;
              final nearest = points.reduce(
                (a, b) => (a.time.millisecondsSinceEpoch - target).abs() <=
                        (b.time.millisecondsSinceEpoch - target).abs()
                    ? a
                    : b,
              );
              if (cursor != nearest) setState(() => cursor = nearest);
            }

            return Semantics(
              label:
                  '$label. Наблюдений: ${points.length}. Последнее значение: ${amount(valueOf(points.last))}.',
              child: MouseRegion(
                onHover: (event) => select(event.localPosition),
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
                        points,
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
      ],
    );
  }

  num? valueOf(SalePoint point) => widget.volume ? point.volume : point.price;
}

class _Plot extends CustomPainter {
  const _Plot(this.points, this.range, this.volume, this.cursor);
  final List<SalePoint> points;
  final DateTimeRange range;
  final bool volume;
  final SalePoint? cursor;

  @override
  void paint(Canvas canvas, Size size) {
    const left = 52.0;
    final right = size.width - 11;
    final floor = size.height - 20;
    if (right <= left) return;
    final values = points
        .map((point) => (volume ? point.volume : point.price)!.toDouble())
        .toList();
    final minimum = volume ? 0.0 : values.reduce(math.min);
    final maximum = values.reduce(math.max);
    final span = math.max(maximum - minimum, 1.0);
    final width = right - left;
    final duration = math.max(1, range.duration.inMilliseconds);
    final chartColor = volume ? mint : gold;
    final stroke = Paint()
      ..color = chartColor
      ..strokeWidth = 2;

    Offset locate(SalePoint point, double value) {
      final ratio = ((point.time.millisecondsSinceEpoch -
                  range.start.millisecondsSinceEpoch) /
              duration)
          .clamp(0, 1);
      return Offset(
        left + width * ratio,
        floor - (value - minimum) / span * (floor - 9),
      );
    }

    void label(String text, Offset offset) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: const TextStyle(fontSize: 10, color: muted),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 65);
      painter.paint(canvas, offset);
      painter.dispose();
    }

    for (var tick = 0; tick < 4; tick++) {
      final y = floor - (floor - 9) * tick / 3;
      canvas.drawLine(Offset(left, y), Offset(right, y), Paint()..color = line);
      label(compactAmount(minimum + span * tick / 3), Offset(0, y - 6));
    }
    label(
      DateFormat('dd.MM').format(range.start.toLocal()),
      Offset(left, floor + 4),
    );
    label(
      DateFormat('dd.MM').format(range.end.toLocal()),
      Offset(right - 29, floor + 4),
    );
    Offset? previous;
    for (final (index, point) in points.indexed) {
      final marker = locate(point, values[index]);
      if (volume) {
        canvas.drawLine(
          Offset(marker.dx, floor),
          marker,
          stroke..strokeWidth = 3,
        );
      } else {
        if (previous != null) canvas.drawLine(previous, marker, stroke);
        canvas.drawCircle(marker, 2.5, stroke);
      }
      if (cursor == point) {
        canvas.drawLine(
          Offset(marker.dx, 9),
          Offset(marker.dx, floor),
          Paint()..color = coral,
        );
        canvas.drawCircle(marker, 4, Paint()..color = coral);
      }
      previous = marker;
    }
  }

  @override
  bool shouldRepaint(covariant _Plot oldDelegate) =>
      points != oldDelegate.points ||
      range != oldDelegate.range ||
      volume != oldDelegate.volume ||
      cursor != oldDelegate.cursor;
}
