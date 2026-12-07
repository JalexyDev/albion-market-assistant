"""Local HTTP API for the Albion Asia market assistant."""
import argparse
from base64 import b64encode
from contextlib import closing
from dataclasses import dataclass
from datetime import UTC, datetime
from hmac import compare_digest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import logging
import mimetypes
import os
from pathlib import Path
import shutil
import sqlite3
import ssl
from threading import Event, Thread
from urllib.parse import parse_qs, unquote, urlsplit

if __package__:
    from .crafting import bonuses, craft, craft_rankings
    from .forecast import forecast
    from .market import ApiError, Market, market_connection
    from .portfolio import Portfolio
    from .price_alerts import PriceAlerts
else:
    from crafting import bonuses, craft, craft_rankings
    from forecast import forecast
    from market import ApiError, Market, market_connection
    from portfolio import Portfolio
    from price_alerts import PriceAlerts

LOGGER = logging.getLogger(__name__)
MAX_BODY = 128 * 1024
ALERT_DELIVERY_ROUTES = {
    ('GET', '/v1/price-alerts/pending'),
    ('POST', '/v1/price-alerts/delivered'),
}


@dataclass(frozen=True)
class Config:
    runtime: Path
    hosts: frozenset
    origins: frozenset = frozenset()
    scheme: str = 'http'
    token: str | None = None
    web_root: Path | None = None
    alert_delivery_token: str | None = None
    private_web: bool = False


def date_now():
    return datetime.now(UTC)


class Application:
    def __init__(self, config, clock=date_now):
        self.config = config
        self.clock = clock
        self.market_path = config.runtime / 'market.sqlite3'
        if not self.market_path.is_file():
            raise ValueError('market.sqlite3 was not found in the runtime directory')
        self.portfolio = Portfolio(config.runtime / 'portfolio.sqlite3')
        self.price_alerts = PriceAlerts(self.portfolio)
        self.get_routes = {
            '/v1/status': lambda market, query: market.status(query),
            '/v1/catalog': lambda market, query: market.catalog(query),
            '/v1/market': lambda market, query: market.market(query),
            '/v1/market-comparison': lambda market, query: market.market_comparison(query),
            '/v1/rankings': lambda market, query: market.rankings(query),
            '/v1/opportunities': lambda market, query: market.opportunities(query),
            '/v1/forecast': forecast,
            '/v1/bonuses': lambda market, _: bonuses(market),
            '/v1/craft-rankings': craft_rankings,
            '/v1/portfolio': self.portfolio.list,
            '/v1/price-watches': self.price_alerts.list,
            '/v1/price-watches/detail': self.price_alerts.detail,
            '/v1/price-alerts': self.price_alerts.notifications,
            '/v1/price-alerts/pending': self.price_alerts.pending,
        }
        self.post_routes = {
            '/v1/trade': lambda market, data: market.trade(data),
            '/v1/craft': craft,
            '/v1/portfolio': lambda market, data: self.portfolio.mutate('open', market, data),
            '/v1/portfolio/close': lambda market, data: self.portfolio.mutate('close', market, data),
            '/v1/price-watches': self.price_alerts.save,
            '/v1/price-watches/remove': self.price_alerts.remove,
            '/v1/price-alerts/delivered': self.price_alerts.delivered,
        }

    def monitor_prices(self, stop):
        while not stop.is_set():
            try:
                with closing(market_connection(self.market_path)) as db:
                    self.price_alerts.evaluate(Market(db, self.clock()))
            except (sqlite3.Error, ValueError, KeyError):
                LOGGER.exception('Price watch evaluation failed')
            stop.wait(300)

    def dispatch(self, method, path, data):
        routes = self.get_routes if method == 'GET' else self.post_routes
        handler = routes.get(path)
        if handler is None:
            if path in self.get_routes or path in self.post_routes:
                raise ApiError('Method not supported by this endpoint', 'method_not_allowed', 405)
            raise ApiError('Route not found', 'not_found', 404)
        with closing(market_connection(self.market_path)) as db:
            return handler(Market(db, self.clock()), data)


class Handler(BaseHTTPRequestHandler):
    server_version = 'AlbionMarketAssistant/1'

    @property
    def app(self):
        return self.server.app

    def setup(self):
        self.request.settimeout(20)
        super().setup()

    def do_GET(self):
        self.handle_http('GET')

    def do_HEAD(self):
        self.handle_http('HEAD')

    def do_POST(self):
        self.handle_http('POST')

    def do_OPTIONS(self):
        self.handle_http('OPTIONS')

    def log_request(self, code='-', size='-'):
        # Avoid recording query strings, player positions and tokens.
        LOGGER.info('%s %s %s', self.client_address[0], self.command, code)

    def request_origin(self):
        origin_headers = self.headers.get_all('Origin', [])
        if len(origin_headers) > 1:
            raise ApiError('Duplicate Origin', 'forbidden_origin', 403)
        return origin_headers[0] if origin_headers else None

    def web_authorized(self):
        headers = self.headers.get_all('Authorization', [])
        token = self.app.config.token
        return bool(token and len(headers) == 1 and compare_digest(
            headers[0].encode(), b'Basic ' + b64encode(f'albion:{token}'.encode())))

    def check_access(self, method, path):
        config = self.app.config
        hosts = self.headers.get_all('Host', [])
        if len(hosts) != 1 or hosts[0].lower() not in config.hosts:
            raise ApiError('Host is outside the configured allowlist', 'forbidden_host', 403)
        origin = self.request_origin()
        allowed_origins = config.origins | {f'{config.scheme}://{hosts[0].lower()}'}
        if origin is not None and origin not in allowed_origins:
            raise ApiError('Origin is outside the configured allowlist', 'forbidden_origin', 403)
        if method != 'OPTIONS' and path.startswith('/v1/') and config.token:
            headers = self.headers.get_all('Authorization', [])
            if len(headers) == 1:
                header = headers[0].encode()
                if compare_digest(header, ('Bearer ' + config.token).encode()):
                    return
                if ((method, path) in ALERT_DELIVERY_ROUTES and config.alert_delivery_token
                        and compare_digest(header, ('Bearer ' + config.alert_delivery_token).encode())):
                    return
                if (config.private_web and self.web_authorized() and
                        (method in ('GET', 'HEAD') or origin == f'{config.scheme}://{hosts[0].lower()}')):
                    return
            raise ApiError('Bearer token required', 'unauthorized', 401)

    def handle_http(self, method):
        self.body_read = False
        try:
            if len(self.path) > 4096:
                raise ApiError('Request URL too long', 'uri_too_long', 414)
            parsed = urlsplit(self.path)
            if parsed.scheme or parsed.netloc or parsed.fragment or not parsed.path.startswith('/'):
                raise ApiError('Use an origin-form request URL')
            path = parsed.path
            self.check_access(method, path)
            if method == 'OPTIONS' and path.startswith('/v1/'):
                self.send_response(204)
                self.common_headers()
                self.send_header('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
                self.send_header('Access-Control-Allow-Headers', 'Authorization, Content-Type')
                self.send_header('Content-Length', '0')
                self.end_headers()
                return
            if method in ('GET', 'HEAD') and path == '/health':
                self.respond(200, {'ok': True})
                return
            if method in ('GET', 'HEAD') and not path.startswith('/v1/'):
                served = self.static(path, method)
                if served:
                    return
            if method == 'POST':
                data = self.read_json()
            else:
                try:
                    query = parse_qs(parsed.query, keep_blank_values=True, max_num_fields=30)
                except ValueError:
                    raise ApiError('Too many query parameters') from None
                if any(len(values) != 1 for values in query.values()):
                    raise ApiError('Duplicate query parameter')
                data = {key: values[0] for key, values in query.items()}
            if method not in ('GET', 'HEAD', 'POST'):
                raise ApiError('Unknown route', 'not_found', 404)
            self.respond(200, self.app.dispatch('GET' if method == 'HEAD' else method, path, data))
        except ApiError as error:
            if method == 'POST' and not self.body_read:
                self.discard_rejected_body()
            self.respond(error.status, {'error': {'code': error.code, 'message': str(error)}})
        except (UnicodeError, json.JSONDecodeError, RecursionError):
            self.respond(400, {'error': {'code': 'invalid_json', 'message': 'Expected a UTF-8 JSON object'}})
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            self.close_connection = True
        except (ValueError, sqlite3.Error, OSError) as error:
            LOGGER.exception('Request failed [%s]', type(error).__name__)
            self.respond(500, {'error': {'code': 'server_error', 'message': 'Request could not be completed'}})

    def read_json(self):
        if self.headers.get_content_type() != 'application/json':
            raise ApiError('Content-Type must be application/json', 'unsupported_media_type', 415)
        lengths = self.headers.get_all('Content-Length', [])
        if (self.headers.get('Transfer-Encoding') or len(lengths) != 1 or
            not lengths[0].isascii() or not lengths[0].isdecimal() or len(lengths[0]) > 9):
            raise ApiError('A single Content-Length is required')
        length = int(lengths[0])
        if not 0 < length <= MAX_BODY:
            raise ApiError('Invalid JSON body size', 'body_too_large', 413)

        def reject_constant(value):
            raise ApiError(f'Invalid JSON number: {value}')

        def unique_fields(pairs):
            data = dict(pairs)
            if len(data) != len(pairs):
                raise ApiError('Duplicate JSON property')
            return data

        raw = self.rfile.read(length)
        self.body_read = True
        data = json.loads(raw.decode('utf-8'), parse_constant=reject_constant,
                          object_pairs_hook=unique_fields)
        if not isinstance(data, dict):
            raise ApiError('JSON body must be an object')
        return data

    def discard_rejected_body(self):
        # Unread POST data can reset the connection on Windows before the rejection reaches the client.
        lengths = self.headers.get_all('Content-Length', [])
        if (self.headers.get('Transfer-Encoding') or len(lengths) != 1 or
            not lengths[0].isascii() or not lengths[0].isdecimal() or len(lengths[0]) > 9):
            return
        length = int(lengths[0])
        if 0 < length <= MAX_BODY:
            timeout = self.connection.gettimeout()
            try:
                self.connection.settimeout(0.15)
                self.rfile.read(length)
            except (OSError, TimeoutError):
                pass
            finally:
                self.connection.settimeout(timeout)

    def common_headers(self):
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('X-Frame-Options', 'DENY')
        self.send_header('Vary', 'Origin')
        origin = self.headers.get('Origin')
        if origin in self.app.config.origins:
            self.send_header('Access-Control-Allow-Origin', origin)

    def respond(self, status, data, challenge='Bearer'):
        encoded = json.dumps(data, ensure_ascii=False, allow_nan=False).encode()
        self.send_response(status)
        self.common_headers()
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(encoded)))
        if status == 401:
            self.send_header('WWW-Authenticate', challenge)
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(encoded)

    def static(self, target, method):
        root = self.app.config.web_root
        if not root:
            return False
        slug = unquote(target).lstrip('/')
        if any(part.startswith('.') for part in slug.replace('\\', '/').split('/') if part) or ':' in slug or '\0' in slug:
            return False
        path = (root / (slug or 'index.html')).resolve()
        if not path.is_relative_to(root) or not path.is_file():
            return False
        if self.app.config.private_web and not self.web_authorized():
            self.respond(401, {'error': {'code': 'unauthorized', 'message': 'Web sign-in required'}},
                         challenge='Basic realm="Albion Market Assistant"')
            return True
        with path.open('rb') as source:
            self.send_response(200)
            self.common_headers()
            self.send_header('Content-Type', mimetypes.guess_type(path)[0] or 'application/octet-stream')
            self.send_header('Content-Length', str(os.fstat(source.fileno()).st_size))
            self.send_header('Cache-Control', 'private, no-cache' if self.app.config.private_web else 'no-cache')
            self.end_headers()
            if method == 'GET':
                shutil.copyfileobj(source, self.wfile)
        return True


def create_server(app, host, port):
    server = ThreadingHTTPServer((host, port), Handler)
    server.app = app
    return server


def parse_origin(value):
    parts = urlsplit(value)
    if parts.scheme not in ('http', 'https') or not parts.hostname or parts.username or parts.password or parts.path or parts.query or parts.fragment:
        raise argparse.ArgumentTypeError('origin must be scheme://host[:port]')
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--host', default='127.0.0.1', help='IPv4 address to bind, defaults to loopback')
    parser.add_argument('--port', type=int, default=8766)
    parser.add_argument('--web-root', type=Path)
    parser.add_argument('--allowed-host', action='append', default=[], help='additional exact Host header, including port if needed')
    parser.add_argument('--allowed-origin', action='append', type=parse_origin, default=[])
    parser.add_argument('--cert', type=Path)
    parser.add_argument('--key', type=Path)
    parser.add_argument('--trusted-proxy', action='store_true', help='loopback HTTP backend for an HTTPS reverse proxy')
    parser.add_argument('--allow-remote-http', action='store_true', help='explicitly allow direct, unencrypted remote HTTP')
    parser.add_argument('--private-web', action='store_true', help='require web sign-in with user albion and the owner token')
    args = parser.parse_args()
    try:
        address = ipaddress.IPv4Address(args.host)
    except ipaddress.AddressValueError:
        parser.error('--host must be an IPv4 address')
    if not 1 <= args.port <= 65535:
        parser.error('--port must be between 1 and 65535')
    token = os.environ.get('ALBION_API_TOKEN') or None
    delivery_token = os.environ.get('ALBION_ALERT_DELIVERY_TOKEN') or None
    for name, value in (('ALBION_API_TOKEN', token), ('ALBION_ALERT_DELIVERY_TOKEN', delivery_token)):
        if value and (len(value) < 24 or any(not 33 <= ord(ch) <= 126 for ch in value)):
            parser.error(f'{name} must contain at least 24 printable ASCII characters without spaces')
    if delivery_token and (not token or delivery_token == token):
        parser.error('ALBION_ALERT_DELIVERY_TOKEN requires a distinct ALBION_API_TOKEN')
    tls = args.cert is not None and args.key is not None
    if bool(args.cert) != bool(args.key):
        parser.error('--cert and --key must be supplied together')
    if not address.is_loopback and (not (tls or args.allow_remote_http) or not token or not args.allowed_host):
        parser.error('Nonloopback binding requires TLS or --allow-remote-http, ALBION_API_TOKEN and --allowed-host')
    if args.private_web and (not args.web_root or not token):
        parser.error('--private-web requires --web-root and ALBION_API_TOKEN')
    if args.trusted_proxy and (not address.is_loopback or not token or not args.allowed_host or tls):
        parser.error('trusted proxy requires loopback HTTP, ALBION_API_TOKEN and --allowed-host')
    if args.web_root and not (args.web_root / 'index.html').is_file():
        parser.error('--web-root must contain index.html')
    if args.web_root and args.runtime.resolve().is_relative_to(args.web_root.resolve()):
        parser.error('web root must not contain the runtime directory')
    if args.web_root and args.web_root.resolve().is_relative_to(args.runtime.resolve()):
        parser.error('web root must be outside the runtime directory')
    scheme = 'https' if tls or args.trusted_proxy else 'http'
    hosts = {f'localhost:{args.port}', f'127.0.0.1:{args.port}', f'{address}:{args.port}'}
    if args.port == (443 if scheme == 'https' else 80):
        hosts.update(('localhost', '127.0.0.1', str(address)))
    hosts.update(host.lower() for host in args.allowed_host)
    config = Config(args.runtime, frozenset(hosts), frozenset(args.allowed_origin), scheme, token,
                    args.web_root.resolve() if args.web_root else None, delivery_token, args.private_web)
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(message)s')
    context = None
    if tls:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(args.cert, args.key)
    with create_server(Application(config), args.host, args.port) as server:
        if context:
            server.socket = context.wrap_socket(server.socket, server_side=True)
        LOGGER.info('Listening on %s:%s', args.host, args.port)
        stop = Event()
        monitor = Thread(target=server.app.monitor_prices, args=(stop,), name='price-watches', daemon=True)
        monitor.start()
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            stop.set()


if __name__ == '__main__':
    main()
