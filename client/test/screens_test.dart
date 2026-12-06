import 'dart:convert';

import 'package:albion_market_assistant/api.dart';
import 'package:albion_market_assistant/catalog.dart';
import 'package:albion_market_assistant/craft.dart';
import 'package:albion_market_assistant/portfolio.dart';
import 'package:albion_market_assistant/rankings.dart';
import 'package:albion_market_assistant/trades.dart';
import 'package:albion_market_assistant/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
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
    expect(find.text('До цели по ROI пока не хватает'), findsOneWidget);
    await tester.tap(find.text('Premium'));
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
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        if (!request.url.path.endsWith('/opportunities')) return response({});
        return response({
          'items': [
            {
              'item': 'T4_BAG',
              'name_ru': 'Сумка',
              'buy_city': 'Bridgewatch',
              'sell_city': 'Martlock',
              'buy_unit': 110,
              'sell_unit': 220,
              'roi_pct': 85,
              'confirmed_quantity': 9,
              'estimated_daily_listing_limit': 25,
              'typical_daily_volume': 250,
              'recent_volume_days': 5,
              'recent_volume_window_days': 14,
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
    expect(find.textContaining('Мгновенно по стакану 9 шт.'), findsOneWidget);
    expect(
        find.textContaining('Оценка выставления 25 шт./день'), findsOneWidget);
    expect(find.textContaining('Оборот 250 шт./день · данные за 5 из 14 дн.'),
        findsOneWidget);
    final route = find.text('Сумка');
    await tester.ensureVisible(route);
    await tester.tap(route);
    expect(selection?.quantity, 9);
    expect(selection?.sellMode, 'instant');
    expect(selection?.sellCity, 'Martlock');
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
    expect(find.text('Мгновенно по стакану, шт.'), findsNothing);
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
    expect(find.text('Ткань × 4'), findsOneWidget);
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

  testWidgets('purchase dialog lays out on a narrow phone', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((_) async => response({'items': [], 'total': 0})),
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
    expect(find.text('Количество'), findsOneWidget);
    expect(find.text('Закупка за шт.'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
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
    await tester.tap(find.text('Каталог'));
    await tester.pumpAndSettle();
    expect(find.text('Сумка'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

http.Response response(Json data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
