"""Prepare original Albion item icons for a private Flutter build."""

import argparse
from contextlib import closing
from pathlib import Path
import re
import sqlite3
import tempfile
import time
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import Request, urlopen

from runtime import DATABASE, read_only


CLIENT_ASSETS = Path(__file__).resolve().parents[1] / 'client' / 'assets' / 'albion'
RENDER_SERVICE = 'https://render.albiononline.com/v1/item'
VALID_ID = re.compile(r'[A-Za-z0-9_-]{1,120}(?:@[0-4])?')
PNG_SIGNATURE = bytes.fromhex('89504e470d0a1a0a')
PNG_END = bytes.fromhex('0000000049454e44ae426082')
MAX_ICON_BYTES = 256 * 1024


def is_png(icon):
    return icon.startswith(PNG_SIGNATURE) and icon.endswith(PNG_END)


def fetch_icon(item):
    url = f'{RENDER_SERVICE}/{quote(item, safe="")}.png?size=64&quality=1'
    request = Request(url, headers={'User-Agent': 'AlbionMarketAssistant/0.1 (local asset preparation)'})
    with urlopen(request, timeout=30) as response:
        return response.read(MAX_ICON_BYTES + 1)


def install_icon(path, icon):
    if len(icon) > MAX_ICON_BYTES or not is_png(icon):
        raise ValueError('expected a PNG of at most 256 KiB')
    with tempfile.TemporaryDirectory(dir=path.parent) as temporary:
        incoming = Path(temporary) / path.name
        incoming.write_bytes(icon)
        incoming.replace(path)


def prepare(items, source, limit):
    CLIENT_ASSETS.mkdir(parents=True, exist_ok=True)
    installed = cached = unavailable = attempted = 0
    for item in items:
        target = CLIENT_ASSETS / f'{item}.png'
        if target.is_file() and target.stat().st_size <= MAX_ICON_BYTES and is_png(target.read_bytes()):
            cached += 1
            continue
        if limit and attempted >= limit:
            break
        if source is None and attempted:
            time.sleep(1.0)
        attempted += 1
        try:
            if source is None:
                icon = fetch_icon(item)
            else:
                with (source / target.name).open('rb') as file:
                    icon = file.read(MAX_ICON_BYTES + 1)
            install_icon(target, icon)
            installed += 1
        except HTTPError as error:
            print(f'{item}: HTTP {error.code}')
            unavailable += 1
            if error.code != 404:
                break
        except (OSError, ValueError) as error:
            print(f'{item}: {error}')
            unavailable += 1
            if source is None and isinstance(error, OSError):
                break
    print(f'Prepared {installed}, already cached {cached}, unavailable {unavailable}.')
    return min(unavailable, 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument('--runtime', type=Path, help='load item IDs from the runtime catalog')
    selection.add_argument('--item', action='append', help='game item ID, repeat to include more')
    parser.add_argument('--source', type=Path, help='read <item>.png from a local directory')
    parser.add_argument('--limit', type=int, default=0, help='maximum uncached icons to attempt, 0 means all')
    args = parser.parse_args()
    if args.limit < 0:
        parser.error('--limit must be non-negative')
    if args.source and not args.source.is_dir():
        parser.error('--source must be a directory')
    try:
        if args.runtime:
            with closing(read_only(args.runtime / DATABASE)) as db:
                items = [item for (item,) in db.execute('SELECT item FROM catalog ORDER BY item')]
        else:
            items = list(dict.fromkeys(args.item))
        invalid = next((item for item in items if not VALID_ID.fullmatch(item)), None)
        if invalid is not None:
            raise ValueError(f'Unsupported item ID: {invalid}')
        return prepare(items, args.source, args.limit)
    except (OSError, sqlite3.Error, ValueError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    raise SystemExit(main())
