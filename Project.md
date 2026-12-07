# Albion Market Assistant

The application supports a single owner trading and crafting on Albion Asia. A Python collector maintains a shared market database, the HTTP server exposes that data and stores personal positions, and Flutter uses the same API on Android, iOS, Windows and Web. Market data comes from the community Albion Online Data Project and is bounded by its coverage and timestamps. The application produces estimates and leaves order execution to the owner.

## Ownership and lifecycle

| Owner | Responsibility |
| --- | --- |
| `server/collector.py` | Import game catalog manifests, ingest Asia market batches and bonus data, retain UTC observations, checkpoint collection and append cycle metrics. Run one collector every 30 minutes in frequent mode. |
| `server/storage.py` | Define additive market storage, canonical item IDs and variant metadata shared across the collector and API. |
| `server/api.py`, `server/portfolio.py` | Serve `/v1` and the optional Web build. Read market SQLite and own idempotent writes to the portfolio database. |
| `server/price_alerts.py` | Own personal watch rules, market signal evaluation and the notification queue in the portfolio database. |
| `server/market.py`, `server/crafting.py`, `server/forecast.py` | Own market queries, depth and fee calculations, crafting estimates, and forecasting. |
| `client/lib/` | Configure the API address, render user-facing views and send the same request shapes on each Flutter target. Private settings live on the device. |
| `client/lib/market_theme.dart` | Define the shared app palette and component themes for page surfaces, navigation, controls, dates and dialogs. |
| `scripts/` | Prepare local icon assets and create or restore verified snapshots independent of the server process. |

## Runtime contracts

- Run with Python 3.12 or newer and the standard library. Use `--runtime` to point both Python processes to one external data directory. The collector owns `market.sqlite3` in WAL mode. The API opens the market database read-only and owns `portfolio.sqlite3`. The external runtime also holds `items.json`, `names.json` and `metrics.jsonl`.
- Use the item ID, city, quality and order side as market keys. Each record separates observation and reception times. Preserve missing observations. Historical retention is three calendar months, with the latest older quote per key retained for reference. Measurements and client freshness indicators should derive from the returned source dates.
- In frequent mode, each run scans current quotes and order books across the catalog and fetches a rotating portion of daily aggregates, covering the daily history catalog in 12 successful runs. Six-hour history advances on its own bounded cursor. The collector records the upstream reset after HTTP 429 and defers further requests until that time, even across runs. A one-day view prefers six-hour points where available and uses one aggregation scale per series. Scheduling falls back to numbered quantities when there is insufficient intraday coverage. Forecast validation separates target incidence from signals produced before their outcomes.
- Market ranking update counts use distinct source quote timestamps within the requested market, item, quality and period. They are independent of historical sale buckets and ignore repeated downloads of an unchanged quote snapshot. Movement ranks use sales-volume-weighted median prices in supported opening and closing windows. A direction that depends on a single extreme interval is left unset. First-to-last price movement and raw sale points remain available for inspection. Ranking entries include the same craftability flag as the catalog.
- The market comparison endpoint groups price and volume history by city and item quality for one date range. Opening a ranking result preserves the selected city, quality and date range while keeping the comparison of all observed qualities and cities. An empty series means no sales observations are available.
- Route opportunities accept a requested quantity, Premium status and ROI target. The route list and trade calculator use the same immediate execution and fee calculation across the available levels on both sides. Fees apply once to the corresponding totals for the calculated quantity. The response distinguishes requested quantity, calculated quantity, simultaneous order book capacity and estimated daily listing size. A quote without order book depth supports an indicative calculation for one unit. The client passes these settings when opening the calculator.
- Use `127.0.0.1:8766` for local access. `/health` is a simple liveness probe. `/v1/status`, the market read endpoints and the portfolio share the API configuration and auth rules. The Flutter build accepts `ALBION_API_URL` as a Dart define. Web uses its serving origin when the define is absent.
- The portfolio read endpoint resolves stored item IDs against the market catalog and includes the Russian item name when available. The client uses separate holdings and sales history views. It records purchases with a cost preview and requires an explicit sold quantity for each sale. Partial sales leave the unsold quantity in holdings. The recommendation calculator receives the suggested batch or the current holding if there is no suggested batch. Position IDs and transaction records remain owned by the portfolio database.
- The private price-watch API stores one rule per item, sell city and quality. The server evaluates immediately on save and every five minutes while running, using the regular collector's data. The average executable buy-order price for the entire configured quantity must reach the configured percentage above the sales-volume-weighted median of the seven preceding complete UTC days. At least three days with sales and buy orders observed within two days are required. The default threshold is 30%. Crossing state persists across restarts and missing data. Signals include estimated instant-sale proceeds after tax, and history expires after three months. A notification consumer reads `GET /v1/price-alerts/pending` and acknowledges published IDs via `POST /v1/price-alerts/delivered`. Older observations remain in the app history until retention expires. The consumer and rules belong to the private deployment.
- Catalog browsing prioritizes localized entries. Searching by a technical item ID still reaches entries without a translation. Recipe options describe distinct ingredient sets and output quantities and preserve their underlying recipe index.
- API clients send `Authorization: Bearer <token>` when the owner configures `ALBION_API_TOKEN`. A distinct `ALBION_ALERT_DELIVERY_TOKEN` can authorize only `GET /v1/price-alerts/pending` and `POST /v1/price-alerts/delivered`. Use TLS and an authorized network arrangement for any nonloopback access. Restrict allowed hosts/origins to the deployment values, or serve Web from the API origin.
- Item icons resolve from the bundled asset manifest. They use the exact item PNG, then the base item PNG for an unbundled enchantment, then a category icon. Craft rankings and recipe options show ingredient icons next to their quantities. Game artwork stays in private builds. The Flutter SDK version and revision used by CI are pinned in the workflow.
- Runtime snapshots capture each SQLite database through the backup API, then record SHA-256 digests, row counts, collector checkpoint and latest market timestamps. Stop the old writers for the final migration cutover to freeze both databases at the same operational boundary.

## Source map and verification

| Work | Source and verification |
| --- | --- |
| Ingestion, retention or catalog | [Collector](server/collector.py), [storage](server/storage.py), [Windows measurements](docs/windows-benchmark.md) |
| API, access or portfolio | [HTTP entry point](server/api.py), [portfolio](server/portfolio.py), then Python tests from `server/` |
| Market and calculations | [Queries and trades](server/market.py), [crafting](server/crafting.py), [forecasting](server/forecast.py) |
| Flutter behavior | [Application entry point](client/lib/main.dart), [API client](client/lib/api.dart), then `flutter analyze` and `flutter test` from `client/` |
| Runtime transfer and local assets | [Operations runbook](docs/runbook.md), [snapshot tool](scripts/runtime.py), [icon preparation](scripts/prepare_icons.py), `python -X utf8 -m unittest discover -s scripts -v` |
| Platform checks | [CI workflow](.github/workflows/build.yml), [operations runbook](docs/runbook.md) |
| Scope, acceptance goals and open questions | [Implementation plan](docs/implementation-plan.md) |
