import 'dart:convert';

import 'package:albion_market_assistant/api.dart';
import 'package:albion_market_assistant/catalog.dart';
import 'package:albion_market_assistant/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('category exclusion aligns with adjacent catalog controls',
      (tester) async {
    tester.view.physicalSize = const Size(520, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((_) async => response({
            'categories': ['artefacts'],
            'items': [],
            'total': 0,
          })),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(body: CatalogScreen(api: api)),
    ));
    await tester.pumpAndSettle();
    Rect dropdown(String label) => tester.getRect(find.descendant(
          of: find.widgetWithText(FieldLabel, label),
          matching: find.byType(InputDecorator),
        ));
    final button = find.widgetWithText(OutlinedButton, 'Скрыть категории');
    final category = dropdown('Категория');
    final enchantment = dropdown('Зачарование');
    final action = tester.getRect(button);
    expect(action.bottom, closeTo(enchantment.bottom, 0.01));
    expect(action.height, closeTo(enchantment.height, 0.01));
    expect(action.width, closeTo(enchantment.width, 0.01));
    expect(category.bottom, closeTo(enchantment.bottom, 0.01));
    expect(action.left - enchantment.right, closeTo(10, 0.01));
    tester.view.physicalSize = const Size(360, 844);
    await tester.pumpAndSettle();
    expect(tester.getRect(button).top,
        greaterThan(dropdown('Зачарование').bottom));
    expect(tester.getRect(button).right, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });

  testWidgets('item picker filters, clears and restores all three choices',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final queries = <Map<String, String>>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        queries.add(request.url.queryParameters);
        return response({'items': [], 'total': 0});
      }),
    );
    addTearDown(api.close);
    ItemPickerFilters latest = defaultItemPickerFilters;
    Future<void> open(String? saved) async {
      await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: Scaffold(
          body: ItemPicker(
            key: ValueKey(saved),
            api: api,
            craftableOnly: true,
            initialFilters: parseItemPickerFilters(saved),
            onFiltersChanged: (value) => latest = value,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> choose(String label, int value) async {
      final field =
          tester.widget<Select<int>>(find.widgetWithText(Select<int>, label));
      expect(field.options.values, contains('Все'));
      field.onChanged!(value);
      await tester.pumpAndSettle();
    }

    await open(null);
    expect(queries.last, containsPair('tier', '4'));
    expect(queries.last, containsPair('quality', '1'));
    expect(queries.last, containsPair('enchantment', '0'));
    expect(queries.last, containsPair('craftable', 'true'));
    await tester.enterText(find.byType(TextField), 'лук');
    await choose('Тир', 0);
    await choose('Качество', 0);
    await choose('Зачарование', -1);
    expect(queries.last, containsPair('q', 'лук'));
    expect(queries.last.keys,
        isNot(contains(anyOf('tier', 'quality', 'enchantment'))));
    await choose('Качество', 4);
    await choose('Зачарование', 2);
    await open('${latest.tier},${latest.quality},${latest.enchantment}');
    expect(queries.last.containsKey('tier'), isFalse);
    expect(queries.last, containsPair('quality', '4'));
    expect(queries.last, containsPair('enchantment', '2'));
    tester.view.physicalSize = const Size(900, 844);
    await tester.pumpAndSettle();
    final search = tester.getRect(find.byType(TextField));
    final tier = tester.getRect(find.descendant(
      of: find.widgetWithText(FieldLabel, 'Тир'),
      matching: find.byType(InputDecorator),
    ));
    expect(tier.left - search.right, closeTo(8, 0.01));
    expect(tier.bottom, closeTo(search.bottom, 0.01));
    expect(tier.height, closeTo(search.height, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('grouped catalog opens the filtered tier and quality',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const t4 = {'item': 'T4_BAG', 'name_ru': 'Сумка', 'tier': 4};
    const t5 = {'item': 'T5_BAG', 'name_ru': 'Сумка', 'tier': 5};
    final requests = <Map<String, String>>[];
    final opened = <String?>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        if (request.url.path == '/v1/catalog') {
          requests.add(query);
          return response({
            'total': 1,
            'items': [
              if (query['tier'] == '5')
                {
                  ...t5,
                  'variants': [t5]
                }
              else
                {
                  ...t4,
                  'variants': [t4, t5]
                },
            ],
          });
        }
        opened.add(query['item']);
        return response({
          'cities': [
            {
              'city': 'Bridgewatch',
              'qualities': [
                {'quality': 1},
                {'quality': 5},
              ],
            }
          ],
        });
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(body: CatalogScreen(api: api)),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'сумка');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(requests.last, containsPair('grouped', 'true'));
    expect(requests.last, containsPair('q', 'сумка'));
    expect(find.text('Сумка'), findsOneWidget);
    await tester.tap(find.text('Сумка'));
    await tester.pumpAndSettle();
    expect(opened.last, 'T4_BAG');
    expect(find.text('Обычное'), findsOneWidget);
    await tester.tap(find.text('T4.0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('T5.0').last);
    await tester.pumpAndSettle();
    expect(opened.last, 'T5_BAG');
    await tester.tap(find.widgetWithText(TextButton, 'Каталог'));
    await tester.pumpAndSettle();
    tester
        .widget<Select<int>>(find.widgetWithText(Select<int>, 'Тир'))
        .onChanged!(5);
    await tester.pumpAndSettle();
    tester
        .widget<Select<int>>(find.widgetWithText(Select<int>, 'Качество'))
        .onChanged!(5);
    await tester.pumpAndSettle();
    expect(requests.last, containsPair('tier', '5'));
    expect(requests.last, containsPair('quality', '5'));
    await tester.tap(find.text('Сумка'));
    await tester.pumpAndSettle();
    expect(opened.last, 'T5_BAG');
    expect(find.text('Шедевр'), findsOneWidget);
    expect(find.text('Обычное'), findsNothing);
  });

  testWidgets(
    'wide catalog compares all active cities with one period and lazy quotes',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final comparisons = <Uri>[];
      final quotes = <Uri>[];
      final api = MarketApi(
        parseEndpoint('http://127.0.0.1:8766'),
        client: MockClient((request) async {
          final uri = request.url;
          switch (uri.path) {
            case '/v1/catalog':
              return response({
                'total': 2,
                'categories': ['offhands', 'mountskin'],
                'items': [
                  {
                    'item': 'T4_OFF',
                    'name_ru': 'Щит',
                    'category': 'offhands',
                    'tier': 4,
                  },
                  {
                    'item': 'T4_HIDE',
                    'name_ru': 'Облик',
                    'category': 'mountskin',
                    'tier': 4,
                  },
                ],
              });
            case '/v1/market-comparison':
              comparisons.add(uri);
              final start = DateTime.parse(uri.queryParameters['from']!);
              Json point(int day, int price) => {
                    'observed_at':
                        start.add(Duration(days: day)).toIso8601String(),
                    'avg_price': price,
                    'volume': 10,
                  };
              return response({
                'cities': [
                  {
                    'city': 'Bridgewatch',
                    'qualities': [
                      {
                        'quality': 1,
                        'granularity_hours': 24,
                        'history': [
                          point(1, 100),
                          point(2, 110),
                          point(5, 130)
                        ],
                      },
                      {
                        'quality': 5,
                        'granularity_hours': 24,
                        'history': [point(1, 180)],
                      },
                    ],
                  },
                  {
                    'city': 'Martlock',
                    'qualities': [
                      {
                        'quality': 2,
                        'granularity_hours': 24,
                        'history': [point(1, 150)],
                      },
                    ],
                  },
                  {'city': 'Thetford', 'qualities': []},
                ],
              });
            case '/v1/market':
              quotes.add(uri);
              return response({
                'quotes': [
                  {'side': 'sell', 'price': 100, 'freshness': 'fresh'}
                ],
              });
          }
          throw StateError('Unexpected request ${request.url}');
        }),
      );
      addTearDown(api.close);

      await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: Scaffold(body: CatalogScreen(api: api)),
      ));
      await tester.pumpAndSettle();
      expect(find.text('T4 · Предметы для второй руки'), findsOneWidget);
      expect(find.text('T4 · Облики ездовых животных'), findsOneWidget);
      await tester.tap(find.text('Щит'));
      await tester.pumpAndSettle();

      expect(comparisons.single.queryParameters['item'], 'T4_OFF');
      expect(comparisons.single.queryParameters.containsKey('city'), isFalse);
      expect(
          comparisons.single.queryParameters.containsKey('quality'), isFalse);
      expect(quotes, isEmpty);
      expect(find.text('Средняя цена, серебро'), findsNWidgets(2));
      expect(find.text('Объём продаж, шт.'), findsNWidgets(2));
      expect(find.text('Нет данных о продажах за период'), findsOneWidget);
      expect(find.text('Шедевр'), findsOneWidget);

      final chart = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label ==
                'Средняя цена, серебро. Интервалов с данными: 3.',
      );
      final plot =
          find.descendant(of: chart, matching: find.byType(CustomPaint));
      expect(plot, paintsExactlyCountTimes(#drawLine, 5));
      final chartBounds = tester.getRect(chart);
      Offset at(double fraction) => Offset(
            chartBounds.left + 52 + (chartBounds.width - 63) * fraction,
            chartBounds.center.dy,
          );
      await tester.tapAt(at(1 / 7));
      await tester.pumpAndSettle();
      expect(find.text('Обычное · 100'), findsOneWidget);
      expect(find.text('Шедевр · 180'), findsOneWidget);
      await tester.tapAt(at(3.5 / 7));
      await tester.pumpAndSettle();
      expect(find.text('Обычное · 100'), findsNothing);
      expect(find.text('Шедевр · 180'), findsNothing);

      await tester.tap(find.text('Котировки').first);
      await tester.pumpAndSettle();
      final label = find.text('Качество для котировок');
      final field = find.descendant(
        of: find.widgetWithText(FieldLabel, 'Качество для котировок'),
        matching: find.byType(InputDecorator),
      );
      expect(tester.getTopLeft(field).dy - tester.getBottomLeft(label).dy, 6);
      expect(tester.widget<InputDecorator>(field).decoration.labelText, isNull);
      expect(quotes.single.queryParameters['city'], 'Bridgewatch');
      expect(quotes.single.queryParameters['from'],
          comparisons.single.queryParameters['from']);
      expect(quotes.single.queryParameters['to'],
          comparisons.single.queryParameters['to']);
      expect(find.text('Предложение продажи'), findsOneWidget);

      await tester.tap(find.text('Бриджуотч'));
      await tester.pumpAndSettle();
      expect(find.text('Средняя цена, серебро'), findsOneWidget);
      await tester.tap(find.text('1 месяц'));
      await tester.pumpAndSettle();
      expect(comparisons, hasLength(2));
      expect(find.text('Средняя цена, серебро'), findsOneWidget);
      final parameters = comparisons.last.queryParameters;
      expect(
        DateTime.parse(parameters['to']!)
            .difference(DateTime.parse(parameters['from']!)),
        const Duration(days: 30),
      );

      await tester.tap(find.text('Облик'));
      await tester.pumpAndSettle();
      expect(comparisons.last.queryParameters['item'], 'T4_HIDE');
      expect(comparisons.last.queryParameters['from'], parameters['from']);
      expect(comparisons.last.queryParameters['to'], parameters['to']);
      expect(find.text('Средняя цена, серебро'), findsNWidgets(2));
      expect(quotes, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
}

http.Response response(Json data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
