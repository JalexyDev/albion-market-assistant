import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

Json object(Object? value) => value is Map<String, dynamic> ? value : {};
List<Json> objects(Object? value) =>
    value is List ? value.whereType<Json>().toList() : [];
String string(Object? value, [String fallback = '']) =>
    value is String ? value : fallback;
num? number(Object? value) => value is num ? value : null;
DateTime? stamp(Object? value) => DateTime.tryParse(string(value));

String defaultEndpoint() {
  const configured = String.fromEnvironment('ALBION_API_URL');
  if (configured.isNotEmpty) return configured;
  if (kIsWeb && const {'http', 'https'}.contains(Uri.base.scheme)) {
    return Uri.base.origin;
  }
  return 'http://127.0.0.1:8766';
}

Uri parseEndpoint(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null) {
    throw const FormatException('Укажите корректный адрес API.');
  }
  return _validateEndpoint(uri);
}

Uri _validateEndpoint(Uri uri) {
  if (!const {'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.hasFragment ||
      uri.hasQuery ||
      uri.userInfo.isNotEmpty) {
    throw const FormatException(
      'Укажите адрес HTTP или HTTPS без логина и параметров.',
    );
  }
  if (uri.scheme == 'http' &&
      !const {'localhost', '127.0.0.1', '::1'}.contains(uri.host) &&
      !(kIsWeb && uri.origin == Uri.base.origin) &&
      !const bool.fromEnvironment('ALBION_ALLOW_REMOTE_HTTP')) {
    throw const FormatException('Для удалённого сервера используйте HTTPS.');
  }
  return uri;
}

class ApiException implements Exception {
  const ApiException(this.message, {this.code, this.status});
  final String message;
  final String? code;
  final int? status;

  @override
  String toString() => message;
}

class MarketApi {
  MarketApi(Uri endpoint, {this.token = '', http.Client? client})
      : endpoint = _validateEndpoint(endpoint),
        _client = client ?? http.Client();

  final Uri endpoint;
  final String token;
  final http.Client _client;

  void close() => _client.close();

  Future<Json> get(String resource, [Map<String, Object?> query = const {}]) =>
      _send(resource, query: query);
  Future<Json> post(String resource, Json body) => _send(resource, body: body);

  Future<Json> _send(
    String resource, {
    Map<String, Object?> query = const {},
    Json? body,
  }) async {
    final path = endpoint.path.replaceFirst(RegExp(r'/+$'), '');
    final base = path.endsWith('/v1') ? path : '$path/v1';
    final parameters = {
      for (final entry in query.entries)
        if (entry.value != null && entry.value != '')
          entry.key: entry.value.toString(),
    };
    final uri = endpoint.replace(
      path: '$base/$resource',
      queryParameters: parameters.isEmpty ? null : parameters,
    );
    final request = http.Request(body == null ? 'GET' : 'POST', uri);
    request.followRedirects = false;
    request.headers.addAll({
      'Accept': 'application/json',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      if (body != null) 'Content-Type': 'application/json',
    });
    if (body != null) request.body = jsonEncode(body);
    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const ApiException('Сервер не ответил за 20 секунд.');
    } on http.ClientException {
      throw const ApiException(
        'Связь с сервером потеряна. Проверьте адрес в настройках.',
      );
    }
    final status = response.statusCode;
    if (status >= 300 && status < 400) {
      throw ApiException(
        'Сервер перенаправляет запрос. Укажите конечный адрес API в настройках.',
        status: status,
      );
    }
    Json payload;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      payload = object(decoded);
      if (decoded is! Json) throw const FormatException();
    } on FormatException {
      throw ApiException(
        'Сервер вернул неожиданный ответ. Код HTTP $status.',
        status: status,
      );
    }
    if (status < 200 || status >= 300) {
      final problem = object(payload['error']);
      throw ApiException(
        switch (status) {
          401 || 403 => 'Сервер отклонил доступ. Проверьте токен в настройках.',
          404 => 'На сервере не найдены запрошенные данные.',
          _ => string(
              problem['message'],
              'Не удалось выполнить запрос. Код HTTP $status.',
            ),
        },
        code: string(problem['code']),
        status: status,
      );
    }
    return payload;
  }

  Future<CatalogPage> catalog(Map<String, Object?> filters) async =>
      CatalogPage.fromJson(await get('catalog', filters));

  Future<MarketSeries> market(
    String id,
    String city,
    int quality,
    DateTime from,
    DateTime to,
  ) async =>
      MarketSeries.fromJson(
        await get('market', {
          'item': id,
          'city': city,
          'quality': quality,
          'from': from.toUtc().toIso8601String(),
          'to': to.toUtc().toIso8601String(),
        }),
      );
}

class MarketItem {
  MarketItem.fromJson(Json row)
      : id = string(row['item']),
        name = string(row['name_ru']),
        tier = number(row['tier'])?.toInt(),
        enchantment = number(row['enchantment'])?.toInt(),
        variants = objects(row['variants']).map(MarketItem.fromJson).toList(),
        category = string(row['category']),
        craftable = row['craftable'] == true || row['craftable'] == 1;

  const MarketItem.id(this.id)
      : name = '',
        tier = null,
        enchantment = null,
        variants = const [],
        category = '',
        craftable = false;

  final String id;
  final String name;
  final int? tier;
  final int? enchantment;
  final List<MarketItem> variants;
  final String category;
  final bool craftable;

  String get title => name.trim().isEmpty ? id : name;
  String get variantTitle =>
      tier == null ? title : '$title · $tier.${enchantment ?? 0}';
}

class CatalogPage {
  CatalogPage.fromJson(Json json)
      : items = objects(json['items']).map(MarketItem.fromJson).toList(),
        total = number(json['total'])?.toInt() ?? 0,
        categories = json['categories'] is List
            ? (json['categories'] as List).whereType<String>().toList()
            : const [];
  final List<MarketItem> items;
  final int total;
  final List<String> categories;
}

class MarketQuote {
  MarketQuote.fromJson(Json row)
      : side = string(row['side']),
        price = number(row['price']),
        observedAt = stamp(row['observed_at']),
        receivedAt = stamp(row['received_at']),
        freshness = string(row['freshness']);

  final String side;
  final num? price;
  final DateTime? observedAt;
  final DateTime? receivedAt;
  final String freshness;

  bool get stale =>
      freshness == 'stale' ||
      (observedAt != null &&
          DateTime.now().toUtc().difference(observedAt!) >
              const Duration(days: 21));
}

class SalePoint {
  SalePoint(this.time, this.price, this.volume);

  final DateTime time;
  final num? price;
  final num? volume;

  static SalePoint? fromJson(Json row) {
    final time = stamp(row['observed_at']);
    return time == null
        ? null
        : SalePoint(time, number(row['avg_price']), number(row['volume']));
  }
}

class MarketSeries {
  MarketSeries.fromJson(Json json)
      : name = string(json['name_ru']),
        quotes = objects(json['quotes']).map(MarketQuote.fromJson).toList(),
        history = (objects(json['history'])
            .map(SalePoint.fromJson)
            .whereType<SalePoint>()
            .toList()
          ..sort((a, b) => a.time.compareTo(b.time))),
        change = marketChange(json),
        rawChange = number(json['raw_change_pct']),
        deviation = number(json['deviation_pct']),
        average = number(json['weighted_avg']),
        volume = number(json['volume']),
        depth = object(json['depth']),
        anchor = json['anchor'];

  final String name;
  final List<MarketQuote> quotes;
  final List<SalePoint> history;
  final num? change;
  final num? rawChange;
  final num? deviation;
  final num? average;
  final num? volume;
  final Json depth;
  final Object? anchor;
}

num? marketChange(Json row) => row['change_status'] == 'insufficient_history'
    ? null
    : number(row['change_pct']);
