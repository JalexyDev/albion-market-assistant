"""Create, verify, and restore portable Albion runtime snapshots."""

import argparse
from contextlib import closing, contextmanager
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import tempfile


DATABASE = 'market.sqlite3'
PORTFOLIO = 'portfolio.sqlite3'
MANIFEST = 'snapshot.json'
SUPPORT_FILES = ('items.json', 'names.json', 'metrics.jsonl')
OPTIONAL_FILES = (PORTFOLIO, *SUPPORT_FILES)


def read_only(path, *, immutable=False):
    options = '?mode=ro&immutable=1' if immutable else '?mode=ro'
    return sqlite3.connect(f'{path.resolve().as_uri()}{options}', uri=True, timeout=30)


def database_summary(path, *, market):
    with closing(read_only(path, immutable=True)) as db:
        integrity = db.execute('PRAGMA quick_check').fetchall()
        if integrity != [('ok',)]:
            raise ValueError(f'SQLite quick_check failed: {integrity}')
        tables = db.execute(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT GLOB 'sqlite_*' ORDER BY name"
        )
        counts = {}
        for (name,) in tables:
            identifier = '"' + name.replace('"', '""') + '"'
            counts[name] = db.execute(f'SELECT count(*) FROM {identifier}').fetchone()[0]
        if not market:
            return {'rows': counts}
        if not {'catalog', 'collector_state'}.issubset(counts):
            raise ValueError('Database lacks the Albion market schema')
        collector_state = dict(db.execute('SELECT key, value FROM collector_state'))
        latest = {}
        for name in ('quotes', 'history'):
            if name in counts:
                observed, received = db.execute(f'SELECT max(observed), max(received) FROM {name}').fetchone()
                latest[name] = {'observed': observed, 'received': received}
        return {'rows': counts, 'collector_state': collector_state, 'latest': latest}


def checksum(path):
    with path.open('rb') as file:
        return hashlib.file_digest(file, 'sha256').hexdigest()


def copy_database(source, target):
    with closing(read_only(source)) as live, closing(sqlite3.connect(target)) as copy:
        live.backup(copy, pages=128)
        if copy.execute('PRAGMA journal_mode=DELETE').fetchone() != ('delete',):
            raise ValueError(f'Could not create a standalone copy of {source.name}')


def summaries(directory, names):
    return {name: database_summary(directory / name, market=name == DATABASE)
            for name in (DATABASE, PORTFOLIO) if name in names}


@contextmanager
def new_directory(destination):
    destination = destination.resolve()
    if destination.exists():
        raise FileExistsError(f'Destination already exists: {destination}')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.albion-snapshot-', dir=destination.parent) as temporary:
        prepared = Path(temporary) / 'prepared'
        prepared.mkdir()
        yield prepared
        if destination.exists():
            raise FileExistsError(f'Destination already exists: {destination}')
        prepared.rename(destination)


def verify(source):
    manifest = json.loads((source / MANIFEST).read_text(encoding='utf-8'))
    files = manifest['files']
    if manifest['version'] != 1 or DATABASE not in files or set(files) - {DATABASE, *OPTIONAL_FILES}:
        raise ValueError('Unsupported snapshot manifest')
    for name, expected in files.items():
        if checksum(source / name) != expected:
            raise ValueError(f'Snapshot checksum mismatch: {name}')
    if summaries(source, files) != manifest['databases']:
        raise ValueError('Snapshot database summary differs from manifest')
    return manifest


def backup(runtime, destination):
    if destination.resolve().is_relative_to(runtime.resolve()):
        raise ValueError('Snapshot destination must be outside the source runtime')
    with new_directory(destination) as prepared:
        copy_database(runtime / DATABASE, prepared / DATABASE)
        names = [DATABASE]
        if (runtime / PORTFOLIO).is_file():
            copy_database(runtime / PORTFOLIO, prepared / PORTFOLIO)
            names.append(PORTFOLIO)
        for name in SUPPORT_FILES:
            path = runtime / name
            if path.is_file():
                shutil.copyfile(path, prepared / name)
                names.append(name)
        manifest = {
            'version': 1,
            'files': {name: checksum(prepared / name) for name in names},
            'databases': summaries(prepared, names),
        }
        (prepared / MANIFEST).write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    return manifest


def restore(snapshot, destination):
    with new_directory(destination) as prepared:
        shutil.copyfile(snapshot / MANIFEST, prepared / MANIFEST)
        manifest = json.loads((prepared / MANIFEST).read_text(encoding='utf-8'))
        # Copy only recognized payload names. Check the copied bytes before publishing the directory.
        for name in (DATABASE, *OPTIONAL_FILES):
            if name in manifest['files']:
                shutil.copyfile(snapshot / name, prepared / name)
        verify(prepared)
        (prepared / MANIFEST).unlink()
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    for command, argument in (('backup', 'runtime'), ('restore', 'snapshot'), ('verify', 'snapshot')):
        subparser = commands.add_parser(command)
        subparser.add_argument(argument, type=Path)
        if command != 'verify':
            subparser.add_argument('destination', type=Path, help='new directory for the result')
    args = parser.parse_args()
    try:
        if args.command == 'backup':
            manifest = backup(args.runtime, args.destination)
        elif args.command == 'restore':
            manifest = restore(args.snapshot, args.destination)
        else:
            manifest = verify(args.snapshot)
    except (OSError, sqlite3.Error, ValueError, TypeError, KeyError) as error:
        parser.exit(1, f'{error}\n')
    print(json.dumps(manifest['databases'], indent=2))


if __name__ == '__main__':
    main()
