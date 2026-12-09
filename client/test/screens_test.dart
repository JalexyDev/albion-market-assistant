import 'dart:convert';

import 'package:albion_market_assistant/api.dart';
import 'package:albion_market_assistant/catalog.dart';
import 'package:albion_market_assistant/craft.dart';
import 'package:albion_market_assistant/main.dart';
import 'package:albion_market_assistant/portfolio.dart';
import 'package:albion_market_assistant/price_alerts.dart';
import 'package:albion_market_assistant/rankings.dart';
import 'package:albion_market_assistant/trades.dart';
import 'package:albion_market_assistant/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('market palette shares readable colors across pages and overlays', () {
    final theme = marketTheme();
    expect(theme.scaffoldBackgroundColor, background);
    expect(theme.dialogTheme.backgroundColor, panel);
    expect(theme.datePickerTheme.rangePickerBackgroundColor, paperLight);
    expect(theme.appBarTheme.backgroundColor, leather);
    expect(theme.navigationBarTheme.indicatorColor, burgundy);
    expect(theme.navigationRailTheme.indicatorColor, burgundy);

    void checkContrast(Color lighter, Color darker) {
      expect(
        (lighter.computeLuminance() + .05) / (darker.computeLuminance() + .05),
        greaterThanOrEqualTo(4.5),
      );
    }

    for (final surface in [
      background,
      panel,
      paperLight,
      paperInset,
      paperEdge
    ]) {
      for (final foreground in [
        ink,
        muted,
        accentInk,
        positiveInk,
        negativeInk
      ]) {
        checkContrast(surface, foreground);
      }
    }
    checkContrast(cream, leather);
    checkContrast(cream, burgundy);
  });

  testWidgets(
      'forecast presents validation per horizon and labels the heuristic schedule',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: const Scaffold(
          body: SingleChildScrollView(
              child: ForecastView({
        'target_price': 3500,
        'horizons': [
          {
            'days': 7,
            'predicted_price': 3400,
            'target_incidence_rate': 0.75,
            'target_hit_rate': 0.5,
            'samples': 2,
            'status': 'insufficient_evidence'
          }
        ],
        'backtest': {
          'status': 'insufficient_evidence',
          'horizons': [
            {
              'days': 7,
              'coverage': 0.5,
              'samples': 3,
              'eligible_origins': 6,
              'target_observed_windows': 4,
              'target_observed_hits': 3,
              'signal_count': 3,
              'signal_samples': 2,
              'target_hits': 1,
              'mae': {'last': 25, 'weekly': 30, 'ema': 20},
            }
          ],
        },
        'suggested_schedule': {
          'basis': 'equal_split_heuristic',
          'slots': [
            {'order': 1, 'quantity': 3}
          ],
        },
      }))),
    ));
    expect(find.textContaining('непроверенный ориентир'), findsOneWidget);
    expect(find.textContaining('Достижение рыночной цели 75%'), findsOneWidget);
    expect(find.textContaining('После сигнала последней цены 50%'),
        findsOneWidget);
    await tester.tap(find.text('Проверка на исторических данных'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Достижения цели 3 из 4 окон с данными'),
        findsOneWidget);
    expect(
        find.textContaining(
            'Сигналов последней цены 3 · с исходом 2 · достигли цели 1'),
        findsOneWidget);
    expect(
        find.textContaining(
            'Последняя цена 25 · сезонность 30 · сглаживание 20'),
        findsOneWidget);
    final schedule = find.text('Партии по суточному обороту');
    await tester.ensureVisible(schedule);
    await tester.tap(schedule);
    await tester.pumpAndSettle();
    expect(find.textContaining('UTC'), findsNothing);
    expect(find.text('Партия 1'), findsOneWidget);
    expect(find.text('3 шт.'), findsOneWidget);
  });

  testWidgets(
      'portfolio transfers a recommended batch, target and premium settings to the calculator',
      (tester) async {
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        expect(request.url.queryParameters['state'], 'open');
        return response({
          'total': 1,
          'items': [
            {
              'id': 'position-1',
              'item': 'T4_BAG',
              'name_ru': 'Сумка',
              'city': 'Bridgewatch',
              'quality': 3,
              'quantity': 100,
              'unit_cost': 3400,
              'recommendation': {
                'sell_city': 'Martlock',
                'sell_mode': 'list',
                'suggested_batch': 3,
                'decision': 'below_target',
                'status': 'indicative'
              },
            }
          ]
        });
      }),
    );
    addTearDown(api.close);
    TradeSelection? selected;
    await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: Scaffold(
          body: PortfolioScreen(api: api, onTrade: (value) => selected = value),
        )));
    await tester.pumpAndSettle();
    expect(find.text('Прибыль ниже вашей цели'), findsOneWidget);
    await tester.tap(find.text('Настройки рекомендаций'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Премиум'));
    await tester.pumpAndSettle();
    final button = find.text('Рассчитать продажу');
    await tester.ensureVisible(button);
    await tester.tap(button);
    expect(selected?.quantity, 3);
    expect(selected?.sellMode, 'list');
    expect(selected?.roiTarget, 30);
    expect(selected?.premium, isFalse);
  });

  testWidgets(
      'gainers and losers request separate rankings and filter by period direction',
      (tester) async {
    final orders = <String?>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/rankings')) {
          expect(request.url.queryParameters['sort'], 'change_pct');
          orders.add(request.url.queryParameters['order']);
        }
        return response(
          request.url.path.endsWith('/status')
              ? {'catalog_count': 2, 'quote_count': 45}
              : {
                  'items': [
                    {
                      'item': 'T4_BAG',
                      'name_ru': 'Сумка',
                      'change_pct': 15,
                      'deviation_pct': -2
                    },
                    {
                      'item': 'T4_CLOTH',
                      'name_ru': 'Ткань',
                      'change_pct': -10,
                      'deviation_pct': 3
                    },
                    {
                      'item': 'T4_WOOD',
                      'name_ru': 'Доски',
                      'change_pct': 30,
                      'freshness': 'stale'
                    },
                    {'item': 'T4_STONE', 'name_ru': 'Камень', 'change_pct': 0},
                  ]
                },
        );
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: Scaffold(
          body: RankingsScreen(api: api, onItem: (_) {}, onTrade: (_) {}),
        )));
    await tester.pumpAndSettle();
    expect(orders, ['desc']);
    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);
    expect(find.text('15%'), findsOneWidget);
    expect(find.text('Ткань'), findsNothing);
    expect(find.text('Камень'), findsNothing);
    expect(find.text('Доски'), findsNothing);
    final checkbox = find.text('Показывать устаревшие');
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(find.text('Доски'), findsOneWidget);
    final losers = find.text('Топ падения');
    await tester.ensureVisible(losers);
    await tester.tap(losers);
    await tester.pumpAndSettle();
    expect(orders, ['desc', 'desc', 'asc']);
    expect(find.byIcon(Icons.arrow_upward), findsNothing);
    expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    expect(find.text('10%'), findsOneWidget);
    expect(find.text('Сумка'), findsNothing);
    expect(find.text('Доски'), findsNothing);
    expect(find.text('Камень'), findsNothing);
  });

  testWidgets('ranking sorts quote updates and retries without masking zero',
      (tester) async {
    final sortedRequests = <String?>[];
    const many = {
      'item': 'T4_BAG',
      'name_ru': 'Сумка',
      'price_observation_count': 12,
      'history_point_count': 0,
      'volume': 0,
      'change_status': 'insufficient_history',
      'change_pct': 99,
    };
    const noUpdates = {
      'item': 'T4_STONE',
      'name_ru': 'Камень',
      'price_observation_count': 0,
      'history_point_count': 1,
      'change_status': 'insufficient_history',
      'volume': 12,
    };
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/status')) return response({});
        final params = request.url.queryParameters;
        if (params['sort'] != 'price_observation_count') {
          return response({
            'items': [many]
          });
        }
        sortedRequests.add(params['order']);
        if (sortedRequests.length == 1) return http.Response('{}', 503);
        return response({
          'items':
              params['order'] == 'asc' ? [noUpdates, many] : [many, noUpdates],
        });
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(
        body: RankingsScreen(api: api, onItem: (_) {}, onTrade: (_) {}),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Сумка'), findsNothing);
    await tester.tap(find.text('Изменение цены'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Обновления котировок').last);
    await tester.pumpAndSettle();
    final retry = find.text('Повторить');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.textContaining('Обновлений котировок 12'), findsOneWidget);
    expect(find.textContaining('Обновлений котировок 0'), findsOneWidget);
    expect(find.textContaining('продано 12 шт.'), findsOneWidget);
    expect(find.textContaining('продано 0 шт.'), findsNothing);
    expect(
        find.textContaining('Нет данных о продажах за период'), findsOneWidget);
    expect(find.text('99%'), findsNothing);
    final fewFirst = find.text('Сначала меньше обновлений');
    await tester.ensureVisible(fewFirst);
    await tester.tap(fewFirst);
    await tester.pumpAndSettle();
    expect(sortedRequests, ['desc', 'desc', 'asc']);
    expect(tester.getTopLeft(find.text('Камень')).dy,
        lessThan(tester.getTopLeft(find.text('Сумка')).dy));
  });

  testWidgets('route separates listing capacity from immediate depth',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final routeRequests = <Map<String, String>>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (!request.url.path.endsWith('/opportunities')) return response({});
        final query = request.url.queryParameters;
        routeRequests.add(query);
        final requested = int.parse(query['quantity']!);
        final calculated = requested > 9 ? 9 : requested;
        final cost = calculated * 110;
        final grossSale = calculated * 220;
        final taxRate = query['premium'] == 'true' ? 4 : 8;
        final tax = (grossSale * taxRate + 99) ~/ 100;
        final proceeds = grossSale - tax;
        return response({
          'items': [
            {
              'item': 'T4_BAG',
              'name_ru': 'Сумка',
              'buy_city': 'Bridgewatch',
              'sell_city': 'Martlock',
              'buy_unit': 110,
              'sell_unit': 220,
              'roi_pct': (proceeds - cost) / cost * 100,
              'cost': cost,
              'fees': {'sale_tax': tax},
              'proceeds': proceeds,
              'profit': proceeds - cost,
              'quantity': requested,
              'calculated_quantity': calculated,
              'confirmed_quantity': 9,
              'estimated_daily_listing_limit': 25,
              'typical_daily_volume': 250,
              'recent_volume_days': 5,
              'recent_volume_window_days': 14,
            },
            {
              'item': 'T4_CAPE',
              'name_ru': 'Плащ',
              'buy_city': 'Bridgewatch',
              'sell_city': 'Black Market',
              'buy_unit': 110,
              'sell_unit': 220,
              'roi_pct': 85,
              'profit': 85,
              'quantity': requested,
              'calculated_quantity': 1,
              'confirmed_quantity': null,
              'depth_status': 'indicative',
            },
          ],
        });
      }),
    );
    addTearDown(api.close);
    TradeSelection? selection;
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(
        body: RankingsScreen(
          api: api,
          onItem: (_) {},
          onTrade: (value) => selection = value,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Маршруты закупки'));
    await tester.pumpAndSettle();
    expect(routeRequests.single['quantity'], '1');
    expect(routeRequests.single['premium'], 'false');
    expect(find.textContaining('Общая глубина двух стаканов 9 шт.'),
        findsOneWidget);
    expect(find.textContaining('Прибыль 92 · 1 шт.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '12');
    await tester.pumpAndSettle();
    expect(routeRequests.last['quantity'], '12');
    final premium = find.text('Premium');
    await tester.ensureVisible(premium);
    await tester.tap(premium);
    await tester.pumpAndSettle();
    expect(routeRequests.last['premium'], 'true');
    expect(routeRequests.last['roi_target_pct'], '30');
    expect(
        find.textContaining(
            'Затраты на закупку 990 · налог с продажи 80 · чистая выручка ${amount(1900)}'),
        findsOneWidget);
    expect(
        find.textContaining(
            'Затраты на закупку — · налог с продажи — · чистая выручка —'),
        findsOneWidget);
    expect(find.textContaining('Прибыль 910 · расчёт на 9 из 12 шт.'),
        findsOneWidget);
    expect(find.text(percent(910 / 990 * 100)), findsOneWidget);
    expect(find.textContaining('Общая глубина двух стаканов 9 шт.'),
        findsOneWidget);
    expect(
        find.textContaining('Оценка выставления 25 шт./день'), findsOneWidget);
    expect(find.textContaining('Оборот 250 шт./день · данные за 5 из 14 дн.'),
        findsOneWidget);
    expect(find.textContaining('Прибыль 85 · расчёт на 1 из 12 шт.'),
        findsOneWidget);
    expect(find.textContaining('Ориентир по котировке'), findsOneWidget);
    expect(
        find.textContaining('Объём по стакану не подтверждён'), findsOneWidget);
    final route = find.text('Сумка');
    await tester.ensureVisible(route);
    await tester.tap(route);
    expect(selection?.quantity, 12);
    expect(selection?.buyMode, 'instant');
    expect(selection?.sellMode, 'instant');
    expect(selection?.sellCity, 'Martlock');
    expect(selection?.premium, isTrue);
    final indicative = find.text('Плащ');
    await tester.ensureVisible(indicative);
    await tester.tap(indicative);
    expect(selection?.sellCity, 'Black Market');
    expect(selection?.quantity, 12);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new route replaces manual trade terms and keeps route economics',
      (tester) async {
    final bodies = <Json>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        final body = object(jsonDecode(request.body));
        bodies.add(body);
        return response({
          'quantity': body['quantity'],
          'calculated_quantity': 3,
          'confirmed_quantity': 3,
          'depth_status': 'partial',
          'profit': 440,
          'roi_pct': 44,
        });
      }),
    );
    addTearDown(api.close);
    Widget screen(TradeSelection selection) => MaterialApp(
          theme: marketTheme(),
          home: Scaffold(body: TradesScreen(api: api, selection: selection)),
        );
    await tester.pumpWidget(screen(const TradeSelection(
      item: MarketItem.id('T4_BAG'),
      sellMode: 'list',
      buyMode: 'order',
      premium: true,
      maxAge: 21,
    )));
    Future<void> enter(String label, String value) async {
      final input = labeledTextField(label);
      await tester.ensureVisible(input);
      await tester.enterText(input, value);
      await tester.pumpAndSettle();
    }

    await enter('Цена для ордера или прогноза', '888');
    await enter('Цена ордера на покупку', '444');
    await enter('Известная цена закупки', '222');
    await enter('Стоимость перевозки партии', '22');
    await tester.pumpWidget(screen(const TradeSelection(
      item: MarketItem.id('T5_BAG@2'),
      buyCity: 'Lymhurst',
      buyMode: 'instant',
      sellCity: 'Black Market',
      sellMode: 'instant',
      quantity: 8,
      quality: 4,
      premium: false,
      roiTarget: 37,
      maxAge: 2,
    )));
    await tester.pumpAndSettle();
    for (final label in [
      'Цена для ордера или прогноза',
      'Известная цена закупки',
      'Стоимость перевозки партии',
    ]) {
      final input = tester.widget<TextField>(labeledTextField(label));
      expect(input.controller!.text, isEmpty);
    }

    final calculate = find.text('Рассчитать сделку');
    await tester.ensureVisible(calculate);
    await tester.tap(calculate);
    await tester.pumpAndSettle();
    expect(bodies.single, {
      'item': 'T5_BAG@2',
      'buy_city': 'Lymhurst',
      'buy_mode': 'instant',
      'sell_city': 'Black Market',
      'sell_mode': 'instant',
      'quality': 4,
      'quantity': 8,
      'premium': false,
      'roi_target_pct': 37,
      'max_price_age_days': 2,
    });
    expect(find.text('Запрошено, шт.'), findsOneWidget);
    expect(find.text('Учтено в расчёте, шт.'), findsOneWidget);
    final confirmed = tester.widget<Metric>(find.ancestor(
      of: find.text('Подтверждено для расчёта, шт.'),
      matching: find.byType(Metric),
    ));
    expect(confirmed.value, '3');
    expect(find.text('440'), findsOneWidget);
    expect(find.text('44%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('listing calculator flags a lot above the daily estimate',
      (tester) async {
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        final body = object(jsonDecode(request.body));
        expect(body['sell_mode'], 'list');
        expect(body['quantity'], 100000);
        return response({
          'depth_status': 'indicative',
          'buy_source': 'orderbook',
          'sell_source': 'planned',
          'quantity': 100000,
          'confirmed_quantity': null,
          'estimated_daily_listing_limit': 60,
          'typical_daily_volume': 600,
          'recent_volume_days': 10,
          'recent_volume_window_days': 14,
        });
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(
        body: TradesScreen(
          api: api,
          selection: const TradeSelection(
            item: MarketItem.id('T4_BAG'),
            sellMode: 'list',
            quantity: 100000,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final calculate = find.text('Рассчитать сделку');
    await tester.ensureVisible(calculate);
    await tester.tap(calculate);
    await tester.pumpAndSettle();
    expect(find.text('Оценка выставления, шт./день'), findsOneWidget);
    expect(find.text('10 из 14'), findsOneWidget);
    expect(find.textContaining('превышает суточный ориентир 60 шт.'),
        findsOneWidget);
    expect(find.textContaining('Сбор за выставление берётся за весь ордер'),
        findsOneWidget);
    expect(find.text('Подтверждено для расчёта, шт.'), findsNothing);
    expect(find.text('Ориентир по плановой цене · объём не подтверждён'),
        findsOneWidget);
  });

  testWidgets('indicative calculation label reflects the execution sources',
      (tester) async {
    final cases = [
      ('quote', 'orderbook', 'Ориентир по котировке'),
      ('quote', 'planned', 'Ориентировочный расчёт'),
      ('quote', null, 'Ориентировочный расчёт'),
    ];
    var requestIndex = 0;
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        final (buy, sell, _) = cases[requestIndex++];
        return response({
          'depth_status': 'indicative',
          'buy_source': buy,
          if (sell != null) 'sell_source': sell,
          'confirmed_quantity': null,
        });
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(
        body: TradesScreen(
          api: api,
          selection: const TradeSelection(item: MarketItem.id('T4_BAG')),
        ),
      ),
    ));
    final calculate = find.text('Рассчитать сделку');
    await tester.ensureVisible(calculate);
    for (final (_, _, expected) in cases) {
      await tester.tap(calculate);
      await tester.pumpAndSettle();
      expect(find.text('$expected · объём не подтверждён'), findsOneWidget);
    }
  });

  testWidgets('craft recommendation keeps its recipe and names alternatives',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const recipes = [
      {
        'index': 0,
        'output_quantity': 1,
        'materials': [
          {'item': 'T4_LEATHER', 'name_ru': 'Кожа', 'quantity': 8},
        ],
      },
      {
        'index': 1,
        'output_quantity': 2,
        'materials': [
          {'item': 'T4_CLOTH', 'name_ru': 'Ткань', 'quantity': 4},
        ],
      },
    ];
    final requestedRecipes = <Object?>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/craft-rankings')) {
          return response({
            'items': [
              {
                'item': 'T4_BAG',
                'name_ru': 'Сумка',
                'recipe_index': 1,
                'recipe_options': recipes,
              },
            ],
          });
        }
        if (request.url.path.endsWith('/craft')) {
          final body = object(jsonDecode(request.body));
          requestedRecipes.add(body['recipe_index']);
          return response({'recipe_count': 2, 'recipe_options': recipes});
        }
        return response({});
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(body: CraftScreen(api: api)),
    ));
    await tester.pumpAndSettle();
    final opportunity = find.text('Сумка');
    await tester.ensureVisible(opportunity);
    await tester.tap(opportunity);
    await tester.pumpAndSettle();
    final calculate = find.text('Рассчитать крафт');
    await tester.ensureVisible(calculate);
    await tester.tap(calculate);
    await tester.pumpAndSettle();
    final recipeOptions = find.byType(RadioListTile<int>);
    expect(
      find.descendant(of: recipeOptions, matching: find.text('Ткань × 4')),
      findsOneWidget,
    );
    final ingredientIcons = tester.widgetList<ItemIcon>(
      find.descendant(of: recipeOptions, matching: find.byType(ItemIcon)),
    );
    expect(ingredientIcons.map((icon) => icon.item.id),
        ['T4_LEATHER', 'T4_CLOTH']);
    expect(find.text('Выход 2 шт.'), findsOneWidget);
    final otherRecipe = find.text('Кожа × 8');
    await tester.ensureVisible(otherRecipe);
    await tester.tap(otherRecipe);
    await tester.pumpAndSettle();
    await tester.ensureVisible(calculate);
    await tester.tap(calculate);
    await tester.pumpAndSettle();
    expect(requestedRecipes, [1, 0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recording a purchase and partial sale fits a narrow phone',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const item = {'item': 'T4_BAG', 'name_ru': 'Сумка (знаток)'};
    final open = <Json>[];
    final sales = <Json>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/catalog')) {
          return response({
            'items': [item]
          });
        }
        if (request.method == 'POST') {
          final body = object(jsonDecode(request.body));
          expect(body['request_id'], isNotEmpty);
          if (request.url.path.endsWith('/close')) {
            expect(body['quantity'], 2);
            expect(body['exit_unit_price'], 5200);
            final row = open.single;
            sales.add({
              ...row,
              'quantity': 2,
              'exit_unit_price': 5200,
              'closed_at': '2026-12-07T00:00:00Z',
            });
            row['quantity'] = 1;
          } else {
            expect(body['item'], 'T4_BAG');
            expect(body['quantity'], 3);
            expect(body['unit_cost'], 4000);
            open.add({...item, ...body, 'id': 'bag'});
          }
          return response({});
        }
        final rows =
            request.url.queryParameters['state'] == 'closed' ? sales : open;
        return response({'items': rows, 'total': rows.length});
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(body: PortfolioScreen(api: api, onTrade: (_) {})),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить покупку'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Выбрать предмет'), findsOneWidget);
    expect(Theme.of(tester.element(find.byType(AlertDialog))).brightness,
        Brightness.light);
    await tester.tap(find.text('Выбрать предмет'));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.byType(ItemPicker))).brightness,
        Brightness.light);
    await tester.enterText(labeledTextField('Название или ID'), 'сумка');
    await tester.pumpAndSettle(const Duration(milliseconds: 300));
    await tester.tap(find.text('Сумка (знаток)'));
    await tester.pumpAndSettle();
    Future<void> fill(String label, String value) async {
      final field = labeledTextField(label);
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
    }

    await fill('Куплено, шт.', '3');
    await fill('Цена покупки за шт.', '4000');
    expect(find.text('Всего потрачено · ${amount(12000)} серебра'),
        findsOneWidget);
    await tester.tap(find.text('Сохранить покупку'));
    await tester.pumpAndSettle();
    expect(find.text('Сумка (знаток)'), findsOneWidget);
    expect(find.text('Покупка добавлена'), findsOneWidget);

    final sell = find.text('Записать продажу');
    await tester.ensureVisible(sell);
    await tester.tap(sell);
    await tester.pumpAndSettle();
    expect(find.text('В наличии 3 шт.'), findsOneWidget);
    expect(
        tester
            .widget<TextField>(labeledTextField('Продано, шт.'))
            .controller!
            .text,
        isEmpty);
    await fill('Продано, шт.', '2');
    await fill('Цена продажи за шт.', '5200');
    await tester.tap(find.text('Сохранить продажу'));
    await tester.pumpAndSettle();
    expect(open.single['quantity'], 1);
    expect(find.text('Записать продажу'), findsOneWidget);
    final history = find.text('История продаж');
    await tester.ensureVisible(history);
    await tester.tap(history);
    await tester.pumpAndSettle();
    expect(find.text('Доходность до комиссий'), findsOneWidget);
    expect(find.text('30%'), findsOneWidget);
  });

  testWidgets(
      'craft switches stay next to their labels and toggle independently',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((_) async => response({})),
    );
    addTearDown(api.close);
    for (final width in [360.0, 1440.0]) {
      tester.view.physicalSize = Size(width, 950);
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(width),
        theme: marketTheme(),
        home: Scaffold(body: CraftScreen(api: api)),
      ));
      await tester.pumpAndSettle();
      final focus = find.text('Фокус');
      final premium = find.text('Премиум');
      final toggles = find.byType(Switch);
      for (final (label, index) in [(focus, 0), (premium, 1)]) {
        await tester.ensureVisible(label);
        expect(
          tester.getTopLeft(label).dx -
              tester.getTopRight(toggles.at(index)).dx,
          inInclusiveRange(0, 12),
        );
      }
      await tester.tap(focus);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggles.at(0)).value, isTrue);
      expect(tester.widget<Switch>(toggles.at(1)).value, isTrue);
      await tester.tap(premium);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggles.at(0)).value, isTrue);
      expect(tester.widget<Switch>(toggles.at(1)).value, isFalse);
      expect(tester.takeException(), isNull);
    }
  });

  for (final width in [360.0, 390.0, 1280.0]) {
    testWidgets('navigation and ranking controls fit at ${width.toInt()} px',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = MarketApi(
        parseEndpoint('http://127.0.0.1:8766'),
        client: MockClient((request) async => response({
              if (request.url.path.endsWith('/rankings'))
                'items': [
                  {'item': 'T4_BAG', 'name_ru': 'Сумка', 'change_pct': 512}
                ],
            })),
      );
      await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: MarketShell(initialApi: api),
      ));
      await tester.pumpAndSettle();

      final title = tester.getTopLeft(find.text('Рынок Albion Asia'));
      expect(title.dy, lessThan(110));
      final controls = [
        find.byTooltip('Настройки сервера'),
        find.text('Обновить'),
        find.byType(DropdownButton<String>).last,
        find.text('3 месяца'),
        find.text('Даты'),
        find.text('512%'),
        for (final (index, entry) in navigation.indexed)
          find.text(index == 5 && width < 840 ? 'Товары' : entry.$3).first,
      ];
      for (final control in controls) {
        final rect = tester.getRect(control);
        expect(rect.width, greaterThan(0));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
      }
      await tester.tap(find.byTooltip('Настройки сервера'));
      await tester.pumpAndSettle();
      expect(find.text('Адрес API'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Крафт').first);
      await tester.pumpAndSettle();
      expect(find.byType(CraftScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('watch management and notifications have separate entry points',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const watch = {
      'id': 1,
      'item': 'T4_BAG',
      'name_ru': 'Сумка знатока',
      'city': 'Caerleon',
      'quality': 1,
      'quantity': 50,
      'threshold_pct': 30,
      'status': 'below',
    };
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async => response(switch (request.url.path) {
            '/v1/price-watches' => {
                'watches': [watch]
              },
            '/v1/price-alerts' => {'alerts': []},
            '/v1/price-watches/detail' => {
                'watch': watch,
                'market': {
                  'unit_price': 550,
                  'avg_price': 500,
                  'avg_change_pct': 10
                },
                'production': {
                  'status': 'ok',
                  'city': 'Caerleon',
                  'buy_city': 'best',
                  'batches': 50,
                  'instant': {'profit': 1000},
                  'order': {'profit': 1800},
                },
              },
            _ => {},
          })),
    );
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: MarketShell(initialApi: api),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Уведомления'));
    await tester.pumpAndSettle();
    expect(find.text('Сигналов пока нет.'), findsOneWidget);
    expect(find.text('Добавить товар'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Товары'));
    await tester.pumpAndSettle();
    expect(find.text('Добавить товар'), findsOneWidget);
    expect(find.text('Сумка знатока'), findsOneWidget);
    await tester.tap(find.text('Открыть товар'));
    await tester.pumpAndSettle();
    expect(find.text('Отличие от средней'), findsOneWidget);
    expect(find.text('↑ +10%'), findsOneWidget);
    await tester.ensureVisible(find.text('Купить материалы по ордерам'));
    expect(find.text('Купить материалы сразу'), findsOneWidget);
    expect(find.text('Купить материалы по ордерам'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new watch covers all markets and groups prices by quality',
      (tester) async {
    Json? saved;
    const item = {
      'item': 'T4_BAG',
      'name_ru': 'Сумка',
      'tier': 4,
      'enchantment': 0,
    };
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (request.method == 'POST') {
          saved = jsonDecode(request.body) as Json;
          return response({'id': 1, 'count': 40});
        }
        if (request.url.path == '/v1/catalog') {
          return response({
            'items': [item],
            'total': 1,
          });
        }
        return response({
          'watches': [
            if (saved != null)
              for (final (i, market) in ['Caerleon', 'Black Market'].indexed)
                for (final quality in [1, 5])
                  {
                    ...item,
                    'id': i * 5 + quality,
                    'city': market,
                    'quality': quality,
                    'quantity': 1,
                    'proceeds': 100 + 50 * i,
                  },
          ],
        });
      }),
    );
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: Scaffold(
        body: PriceWatchesScreen(api: api, active: true, onChart: (_) {}),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить товар'));
    await tester.pumpAndSettle();
    expect(find.text('Все рынки'), findsOneWidget);
    expect(find.text('Все качества'), findsOneWidget);
    await tester.tap(find.text('Выбрать предмет'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сумка · 4.0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved, containsPair('city', '*'));
    expect(saved, containsPair('quality', 0));
    await tester.tap(find.text('Сумка · 4.0'));
    await tester.pumpAndSettle();
    expect(find.text('Шедевр'), findsOneWidget);
    expect(
        find.text('Чёрный рынок · 150 за шт. после налога'), findsNWidgets(2));
    await tester.tap(find.text('Обычное'));
    await tester.pumpAndSettle();
    expect(find.text('Карлеон'), findsOneWidget);
    expect(find.text('Чёрный рынок'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ranking opens the exact variant, dates and market in catalogue',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final compared = <Map<String, String>>[];
    final quotes = <Map<String, String>>[];
    final ranked = <Map<String, String>>[];
    final trades = <Json>[];
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        switch (request.url.path) {
          case '/v1/status':
            return response({
              'categories': ['artefacts', 'stone'],
            });
          case '/v1/rankings':
            ranked.add(query);
            final entry = {
              'item': 'T4_BAG@2',
              'name_ru': 'Сумка',
              'craftable': true,
              'change_pct': 16,
              'raw_change_pct': 80,
              'volume': 12,
            };
            return response({
              'items': [
                {
                  ...entry,
                  if (query['quality'] == '0') ...{
                    'quality': 4,
                    'tier': 4,
                    'enchantment': 2,
                    'variants': [
                      {...entry, 'quality': 4},
                      {...entry, 'quality': 5, 'change_pct': 6},
                    ],
                  }
                }
              ]
            });
          case '/v1/market-comparison':
            compared.add(query);
            final point = {
              'observed_at': DateTime.parse(query['from']!)
                  .add(const Duration(days: 2))
                  .toIso8601String(),
              'avg_price': 100,
              'volume': 0,
            };
            return response({
              'cities': [
                {'city': 'Bridgewatch', 'qualities': []},
                {
                  'city': 'Black Market',
                  'qualities': [
                    {
                      'quality': 1,
                      'history': [point]
                    },
                    {
                      'quality': 4,
                      'history': [point]
                    },
                  ],
                },
              ],
            });
          case '/v1/market':
            quotes.add(query);
            return response({
              'change_pct': 16,
              'raw_change_pct': 80,
              'volume': 0,
              'history': [
                {
                  'observed_at': query['from'],
                  'avg_price': 100,
                  'volume': 0,
                }
              ],
            });
          case '/v1/trade':
            trades.add(object(jsonDecode(request.body)));
        }
        return response({});
      }),
    );
    await tester.pumpWidget(MaterialApp(
      theme: marketTheme(),
      home: MarketShell(initialApi: api),
    ));
    await tester.pumpAndSettle();

    Future<void> tap(String label) async {
      final button = find.text(label).last;
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tap('Бриджуотч');
    await tap('Чёрный рынок');
    await tap('Скрыть категории');
    await tap('Артефакты');
    await tap('Применить');
    expect(ranked.last['exclude_categories'], 'artefacts');
    await tap('Сумка · 4.2');
    expect(find.text('Шедевр'), findsOneWidget);
    await tap('Все качества');
    await tap('Отличное');
    await tap('1 месяц');
    await tap('Сумка');
    expect(compared.single, {
      'item': 'T4_BAG@2',
      'from': ranked.last['from'],
      'to': ranked.last['to'],
    });
    expect(quotes.single['city'], 'Black Market');
    expect(quotes.single['quality'], '4');
    expect(quotes.single['from'], ranked.last['from']);
    expect(quotes.single['to'], ranked.last['to']);
    final month =
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '1 месяц'));
    expect(month.selected, isTrue);
    expect(find.text('Рассчитать крафт'), findsOneWidget);
    expect(find.text('Средняя цена, серебро'), findsOneWidget);
    expect(find.text('Объём продаж, шт.'), findsOneWidget);
    expect(find.text('Обычное'), findsOneWidget);
    expect(find.text('Бриджуотч'), findsOneWidget);
    expect(find.text('Нет данных о продажах за период'), findsOneWidget);
    expect(find.text('Устойчивое изменение цены'), findsOneWidget);
    expect(find.text('По первой и последней цене'), findsOneWidget);
    expect(find.text('16%'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);

    await tap('Рынок');
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day - 10);
    final to = from.add(const Duration(days: 5));
    tester.widget<PeriodControl>(find.byType(PeriodControl)).onChanged(
          -1,
          DateTimeRange(start: from, end: to),
        );
    await tester.pumpAndSettle();
    await tap('Сумка');
    expect(compared.last['from'], from.toUtc().toIso8601String());
    expect(compared.last['from'], ranked.last['from']);
    expect(compared.last['to'], ranked.last['to']);
    expect(quotes.last['city'], 'Black Market');
    expect(quotes.last['quality'], '4');
    final dates = tester.widget<FilterChip>(
      find.widgetWithText(FilterChip, '${dateText(from)} – ${dateText(to)}'),
    );
    expect(dates.selected, isTrue);

    await tap('Рассчитать сделку');
    await tap('Рассчитать сделку');
    expect(trades.single['item'], 'T4_BAG@2');
    expect(trades.single['quality'], 4);
    expect(trades.single['sell_city'], 'Black Market');
    expect(trades.single['sell_mode'], 'instant');
    expect(trades.single['buy_city'], isNot('Black Market'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow catalog opens chart screen and returns to results',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/catalog')) {
          return response({
            'total': 1,
            'items': [
              {'item': 'T4_BAG', 'name_ru': 'Сумка'}
            ]
          });
        }
        if (request.url.path == '/v1/market') {
          return response({'quotes': []});
        }
        expect(request.url.path, '/v1/market-comparison');
        expect(request.url.queryParameters['item'], 'T4_BAG');
        return response({
          'cities': [
            {
              'city': 'Bridgewatch',
              'qualities': [
                {
                  'quality': 1,
                  'granularity_hours': 24,
                  'history': [
                    {
                      'observed_at':
                          DateTime.parse(request.url.queryParameters['from']!)
                              .add(const Duration(hours: 12))
                              .toIso8601String(),
                      'avg_price': 3400,
                      'volume': 12,
                    },
                  ],
                },
              ],
            }
          ]
        });
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: Scaffold(
          body: CatalogScreen(api: api),
        )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сумка'));
    await tester.pumpAndSettle();
    expect(find.text('Средняя цена, серебро'), findsOneWidget);
    expect(find.text('Объём продаж, шт.'), findsOneWidget);
    final quotes = find.text('Котировки');
    await tester.ensureVisible(quotes);
    await tester.tap(quotes);
    await tester.pumpAndSettle();
    final quality = find.text('Качество для котировок');
    await tester.ensureVisible(quality);
    final field = find.descendant(
      of: find.widgetWithText(FieldLabel, 'Качество для котировок'),
      matching: find.byType(InputDecorator),
    );
    expect(tester.getTopLeft(field).dy - tester.getBottomLeft(quality).dy, 6);
    await tester.ensureVisible(find.text('Каталог'));
    await tester.tap(find.text('Каталог'));
    await tester.pumpAndSettle();
    expect(find.text('Сумка'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

http.Response response(Json data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

Finder labeledTextField(String label) => find.descendant(
      of: find.widgetWithText(FieldLabel, label),
      matching: find.byType(TextField),
    );
