import 'dart:convert';

import 'package:albion_market_assistant/api.dart';
import 'package:albion_market_assistant/catalog.dart';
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
        'horizons': [
          {
            'days': 7,
            'predicted_price': 3400,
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
              'signal_count': 2,
              'target_hits': 1,
              'mae': {'last': 25, 'weekly': 30, 'ema': 20},
            }
          ],
        },
        'suggested_schedule': {
          'basis': 'equal_split_heuristic',
          'slots': [
            {'start_hour_utc': 6, 'end_hour_utc': 12, 'quantity': 3}
          ],
        },
      }))),
    ));
    expect(find.textContaining('непроверенный ориентир'), findsOneWidget);
    expect(
        find.textContaining('ориентир по суточному обороту'), findsOneWidget);
    await tester.tap(find.text('Проверка на исторических данных'));
    await tester.pumpAndSettle();
    expect(
        find.textContaining(
            'Последняя цена 25 · сезонность 30 · сглаживание 20'),
        findsOneWidget);
    final schedule = find.text('График выставления');
    await tester.ensureVisible(schedule);
    await tester.tap(schedule);
    await tester.pumpAndSettle();
    expect(find.text('06:00–12:00 UTC'), findsOneWidget);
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
      'market direction arrows follow period movement, independently of deviation',
      (tester) async {
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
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
                  ]
                },
        );
      }),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: marketTheme(),
        home: Scaffold(
          body: RankingsScreen(
              api: api, onItem: (_) {}, onTrade: (item, buy, sell, quality) {}),
        )));
    await tester.pumpAndSettle();
    expect(find.text('↑ 15%'), findsOneWidget);
    expect(find.text('↓ 10%'), findsOneWidget);
    expect(find.text('Доски'), findsNothing);
    final checkbox = find.text('Показывать устаревшие');
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(find.text('Доски'), findsOneWidget);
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
        expect(request.url.queryParameters['item'], 'T4_BAG');
        expect(request.url.queryParameters['city'], 'Bridgewatch');
        return response({
          'history': [
            {
              'observed_at': DateTime.now()
                  .toUtc()
                  .subtract(const Duration(days: 1))
                  .toIso8601String(),
              'avg_price': 3400,
              'volume': 12,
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
