import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'api.dart';
import 'catalog.dart';
import 'craft.dart';
import 'endpoint_store.dart' as store;
import 'portfolio.dart';
import 'price_alerts.dart';
import 'rankings.dart';
import 'trades.dart';
import 'ui.dart';

void main() => runApp(const AlbionMarketAssistant());

class AlbionMarketAssistant extends StatelessWidget {
  const AlbionMarketAssistant({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Albion Market Assistant',
        debugShowCheckedModeBanner: false,
        theme: marketTheme(),
        locale: const Locale('ru'),
        supportedLocales: const [Locale('ru')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const MarketShell(),
      );
}

const navigation = [
  (Icons.leaderboard_outlined, Icons.leaderboard, 'Рынок'),
  (Icons.grid_view_outlined, Icons.grid_view_rounded, 'Каталог'),
  (Icons.swap_horiz_outlined, Icons.swap_horiz, 'Сделки'),
  (
    Icons.account_balance_wallet_outlined,
    Icons.account_balance_wallet,
    'Портфель',
  ),
  (Icons.handyman_outlined, Icons.handyman, 'Крафт'),
  (Icons.bookmarks_outlined, Icons.bookmarks, 'Мои товары'),
];
const digits = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
];

class MarketShell extends StatefulWidget {
  const MarketShell({super.key, this.initialApi});
  final MarketApi? initialApi;

  @override
  State<MarketShell> createState() => _MarketShellState();
}

class _MarketShellState extends State<MarketShell> {
  MarketApi? api;
  int destination = 0;
  final visited = {0};
  var catalogKey = GlobalKey<CatalogScreenState>();
  CatalogSelection? catalogSelection;
  TradeSelection? tradeSelection;
  MarketItem? craftItem;

  @override
  void initState() {
    super.initState();
    api = widget.initialApi;
    if (api == null) open();
  }

  Future<void> open() async {
    final stored = await store.readEndpoint();
    if (!mounted) return;
    Uri endpoint;
    try {
      endpoint = parseEndpoint(stored ?? defaultEndpoint());
    } on FormatException {
      endpoint = parseEndpoint('http://127.0.0.1:8766');
    }
    setState(() => api = MarketApi(endpoint));
  }

  void navigate(int index) => setState(() {
        destination = index;
        visited.add(index);
      });

  void openCatalog(CatalogSelection selection) => setState(() {
        catalogSelection = selection;
        destination = 1;
        visited.add(1);
      });

  void openTrade(TradeSelection value) => setState(() {
        tradeSelection = value;
        destination = 2;
        visited.add(2);
      });

  void openCraft(MarketItem item) => setState(() {
        craftItem = item;
        destination = 4;
        visited.add(4);
      });

  void find() {
    navigate(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) catalogKey.currentState?.focusSearch();
    });
  }

  Future<void> settings() async {
    final current = api;
    if (current == null) return;
    final values = await showDialog<(Uri, String)>(
      context: context,
      builder: (_) =>
          ServerSettings(endpoint: current.endpoint, token: current.token),
    );
    if (values == null ||
        !mounted ||
        (values.$1 == current.endpoint && values.$2 == current.token)) return;
    final (endpoint, token) = values;
    setState(() {
      api = MarketApi(endpoint, token: token);
      catalogKey = GlobalKey<CatalogScreenState>();
      catalogSelection = null;
      tradeSelection = null;
      craftItem = null;
    });
    current.close();
    final saved = await store.writeEndpoint(endpoint.toString());
    if (!saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Адрес сохранён на время этой сессии.')),
      );
    }
  }

  @override
  void dispose() {
    api?.close();
    super.dispose();
  }

  Widget content(MarketApi api, int index) {
    if (!visited.contains(index)) return const SizedBox.shrink();
    return switch (index) {
      0 => RankingsScreen(
          api: api,
          onItem: openCatalog,
          onTrade: openTrade,
        ),
      1 => CatalogScreen(
          key: catalogKey,
          api: api,
          initialSelection: catalogSelection,
          onTrade: openTrade,
          onCraft: openCraft,
        ),
      2 => TradesScreen(api: api, selection: tradeSelection),
      3 => PortfolioScreen(api: api, onTrade: openTrade),
      4 => CraftScreen(api: api, selection: craftItem),
      _ => PriceWatchesScreen(
          api: api,
          active: destination == index,
          onChart: (watch) => openCatalog(CatalogSelection(
            item: MarketItem.fromJson(watch),
            city: string(watch['city']),
            quality: number(watch['quality'])?.toInt() ?? 1,
            period: 1,
            customPeriod: null,
            range: periodRange(1, null),
          )),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final current = api;
    if (current == null)
      return const Scaffold(body: Center(child: CircularProgressIndicator()));

    return CallbackShortcuts(
      bindings: {
        for (final (index, key) in digits.indexed) ...{
          SingleActivator(key, control: true): () => navigate(index),
          SingleActivator(key, meta: true): () => navigate(index),
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): find,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): find,
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 840;
            final contentStack = IndexedStack(
              key: ObjectKey(current),
              index: destination,
              children: [
                for (var index = 0; index < navigation.length; index++)
                  ExcludeFocus(
                    excluding: index != destination,
                    child: TickerMode(
                      enabled: index == destination,
                      child: content(current, index),
                    ),
                  ),
              ],
            );
            return Scaffold(
              appBar: AppBar(
                titleSpacing: 16,
                title: const Row(
                  children: [
                    _Mark(),
                    SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        'Albion Market Assistant',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    tooltip: 'Уведомления',
                    icon: const Icon(Icons.notifications_outlined),
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                          builder: (_) =>
                              PriceNotificationsScreen(api: current)),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Настройки сервера',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: settings,
                  ),
                  const SizedBox(width: 8),
                ],
              ),
              body: SafeArea(
                top: false,
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          NavigationRail(
                            selectedIndex: destination,
                            extended: constraints.maxWidth >= 1170,
                            labelType: constraints.maxWidth >= 1170
                                ? NavigationRailLabelType.none
                                : NavigationRailLabelType.all,
                            minExtendedWidth: 175,
                            onDestinationSelected: navigate,
                            destinations: [
                              for (final entry in navigation)
                                NavigationRailDestination(
                                  icon: Icon(entry.$1),
                                  selectedIcon: Icon(entry.$2),
                                  label: Text(entry.$3),
                                ),
                            ],
                          ),
                          const VerticalDivider(width: 1, color: warmBorder),
                          Expanded(child: contentStack),
                        ],
                      )
                    : contentStack,
              ),
              bottomNavigationBar: wide
                  ? null
                  : DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: const BoxDecoration(
                        border: Border(top: BorderSide(color: warmBorder)),
                      ),
                      child: NavigationBar(
                        selectedIndex: destination,
                        onDestinationSelected: navigate,
                        labelBehavior: constraints.maxWidth < 360
                            ? NavigationDestinationLabelBehavior
                                .onlyShowSelected
                            : NavigationDestinationLabelBehavior.alwaysShow,
                        destinations: [
                          for (final (index, entry) in navigation.indexed)
                            NavigationDestination(
                              icon: Icon(entry.$1),
                              selectedIcon: Icon(entry.$2),
                              label: index == 5 ? 'Товары' : entry.$3,
                            ),
                        ],
                      ),
                    ),
            );
          },
        ),
      ),
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark();

  @override
  Widget build(BuildContext context) => Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: accentInk,
          border: Border.all(color: brass),
          borderRadius: BorderRadius.circular(7),
        ),
        child: const Icon(Icons.assessment_outlined, color: brass, size: 20),
      );
}

class ServerSettings extends StatefulWidget {
  const ServerSettings({
    super.key,
    required this.endpoint,
    required this.token,
  });
  final Uri endpoint;
  final String token;

  @override
  State<ServerSettings> createState() => _ServerSettingsState();
}

class _ServerSettingsState extends State<ServerSettings> {
  late final endpoint = TextEditingController(text: widget.endpoint.toString());
  late final token = TextEditingController(text: widget.token);
  bool busy = false;
  bool successful = false;
  String? message;

  Uri? readEndpoint() {
    try {
      return parseEndpoint(endpoint.text);
    } on FormatException catch (error) {
      setState(() {
        message = error.message;
        successful = false;
      });
      return null;
    }
  }

  Future<void> testServer() async {
    final uri = readEndpoint();
    if (uri == null) return;
    final trial = MarketApi(uri, token: token.text.trim());
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await trial.get('status');
      if (mounted)
        setState(() {
          successful = true;
          message = 'Сервер отвечает.';
        });
    } on ApiException catch (error) {
      if (mounted)
        setState(() {
          successful = false;
          message = error.message;
        });
    } finally {
      trial.close();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    endpoint.dispose();
    token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Настройки сервера'),
        scrollable: true,
        content: SizedBox(
          width: 475,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              FieldLabel(
                'Адрес API',
                child: TextField(
                  controller: endpoint,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enabled: !busy,
                ),
              ),
              const SizedBox(height: 12),
              FieldLabel(
                'Токен',
                child: TextField(
                  controller: token,
                  obscureText: true,
                  autocorrect: false,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    helperText: 'Действует до закрытия приложения.',
                  ),
                ),
              ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    message!,
                    style: TextStyle(
                      color: successful
                          ? positiveInk
                          : Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          OutlinedButton(
            onPressed: busy ? null : testServer,
            child: Text(busy ? 'Проверка…' : 'Проверить'),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () {
                    final uri = readEndpoint();
                    if (uri != null)
                      Navigator.pop(context, (uri, token.text.trim()));
                  },
            child: const Text('Сохранить'),
          ),
        ],
      );
}
