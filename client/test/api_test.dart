import 'dart:convert';

import 'package:albion_market_assistant/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('plain HTTP is limited to exact loopback hosts', () {
    for (final endpoint in [
      'http://localhost:8766',
      'http://127.0.0.1:8766',
      'http://[::1]:8766',
      'https://market.example',
    ]) {
      final api = MarketApi(parseEndpoint(endpoint));
      api.close();
    }
    for (final endpoint in [
      'http://market.example',
      'http://192.168.0.12:8766',
      'http://localhost.example',
      'http://127.0.0.2:8766',
      'http://127.1:8766',
    ]) {
      expect(() => parseEndpoint(endpoint), throwsFormatException);
      expect(() => MarketApi(Uri.parse(endpoint), token: 'private'),
          throwsFormatException);
    }
  });

  test('a redirect cannot forward an authenticated mutation', () async {
    var requests = 0;
    final api = MarketApi(
      parseEndpoint('https://market.example'),
      token: 'private',
      client: MockClient((request) async {
        requests++;
        expect(request.followRedirects, isFalse);
        expect(request.url.scheme, 'https');
        return http.Response('', 307,
            headers: {'Location': 'http://market.example/v1/portfolio'});
      }),
    );
    addTearDown(api.close);
    await expectLater(
        api.post('portfolio', {'unit_cost': 3000}),
        throwsA(isA<ApiException>()
            .having((error) => error.status, 'status', 307)));
    expect(requests, 1);
  });

  test(
    'catalog keeps API base path and encodes Russian search and zero filters',
    () async {
      final api = MarketApi(
        parseEndpoint('https://market.example/asia/v1/'),
        token: 'test',
        client: MockClient((request) async {
          expect(request.url.path, '/asia/v1/catalog');
          expect(request.url.queryParameters, {
            'q': 'ткань',
            'enchantment': '0',
            'limit': '12',
          });
          expect(request.headers['authorization'], 'Bearer test');
          return jsonResponse({
            'total': 1,
            'categories': ['materials'],
            'items': [
              {
                'item': 'T4_CLOTH',
                'name_ru': 'Ткань',
                'tier': 4,
                'enchantment': 0,
                'category': 'materials',
                'craftable': true,
              },
            ],
          });
        }),
      );
      addTearDown(api.close);

      final response = await api.catalog({
        'q': 'ткань',
        'enchantment': 0,
        'limit': 12,
        'quality': null,
      });
      expect(response.items.single.name, 'Ткань');
      expect(response.items.single.craftable, isTrue);
      expect(response.categories, ['materials']);
    },
  );

  test(
      'history preserves missing prices, sorts timestamps, and reports stale quotes',
      () async {
    final api = MarketApi(
      parseEndpoint('http://127.0.0.1:8766'),
      client: MockClient((request) async {
        expect(request.url.path, '/v1/market');
        expect(request.url.queryParameters['city'], 'Black Market');
        expect(request.url.queryParameters['quality'], '4');
        expect(request.url.queryParameters['from'], '2026-11-01T00:00:00.000Z');
        return jsonResponse({
          'quotes': [
            {
              'side': 'buy',
              'price': 550,
              'observed_at': '2025-07-07T05:00:00Z',
            },
          ],
          'history': [
            {
              'observed_at': '2026-11-03T00:00:00Z',
              'avg_price': 500,
              'volume': 4,
            },
            {
              'observed_at': '2026-11-02T00:00:00Z',
              'avg_price': null,
              'volume': 0,
            },
          ],
        });
      }),
    );
    addTearDown(api.close);

    final response = await api.market(
      'T4_BAG',
      'Black Market',
      4,
      DateTime.utc(2026, 11),
      DateTime.utc(2026, 11, 4),
    );
    expect(response.quotes.single.stale, isTrue);
    expect(response.history.first.price, isNull);
    expect(response.history.first.volume, 0);
    expect(response.history.last.price, 500);
  });

  test(
    'portfolio request sends mutation ID and surfaces authentication errors',
    () async {
      final api = MarketApi(
        parseEndpoint('http://127.0.0.1:8766'),
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/portfolio/close');
          expect(jsonDecode(request.body), {
            'id': 3,
            'request_id': 'retry',
            'quantity': 2,
          });
          return jsonResponse({
            'error': {'code': 'unauthorized'},
          }, status: 401);
        }),
      );
      addTearDown(api.close);

      await expectLater(
        api.post('portfolio/close', {
          'id': 3,
          'request_id': 'retry',
          'quantity': 2,
        }),
        throwsA(
          isA<ApiException>().having((error) => error.status, 'status', 401),
        ),
      );
    },
  );
}

http.Response jsonResponse(Json data, {int status = 200}) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), status);
