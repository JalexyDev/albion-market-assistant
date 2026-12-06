from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest

from runtime import DATABASE, PORTFOLIO, backup, restore, verify


class RuntimeSnapshotTest(unittest.TestCase):
    def test_portable_snapshot_contains_live_wal_data(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / 'runtime with spaces'
            source.mkdir()
            with closing(sqlite3.connect(source / DATABASE)) as market:
                market.executescript('''
                    PRAGMA journal_mode=WAL;
                    PRAGMA wal_autocheckpoint=0;
                    CREATE TABLE catalog (item TEXT PRIMARY KEY);
                    CREATE TABLE collector_state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    INSERT INTO catalog VALUES ('T4_BAG');
                    INSERT INTO collector_state VALUES ('cursor', '42');
                ''')
                self.assertTrue((source / f'{DATABASE}-wal').is_file())
                with closing(sqlite3.connect(source / PORTFOLIO)) as user:
                    user.executescript('''
                        PRAGMA journal_mode=WAL;
                        CREATE TABLE positions (id INTEGER PRIMARY KEY);
                        INSERT INTO positions VALUES (1);
                    ''')
                    (source / 'names.json').write_text('[]', encoding='utf-8')
                    manifest = backup(source, root / 'snapshot')

            self.assertEqual(manifest, verify(root / 'snapshot'))
            self.assertEqual(manifest['databases'][DATABASE]['collector_state'], {'cursor': '42'})
            self.assertEqual(manifest['databases'][PORTFOLIO]['rows'], {'positions': 1})
            self.assertFalse((root / 'snapshot' / f'{DATABASE}-wal').exists())
            self.assertEqual(manifest, restore(root / 'snapshot', root / 'restored'))
            with closing(sqlite3.connect(root / 'restored' / DATABASE)) as restored:
                self.assertEqual(restored.execute('SELECT item FROM catalog').fetchall(), [('T4_BAG',)])
            self.assertEqual((root / 'restored' / 'names.json').read_text(encoding='utf-8'), '[]')

            with self.assertRaises(FileExistsError):
                restore(root / 'snapshot', root / 'restored')
            (root / 'snapshot' / 'names.json').write_text('null', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'checksum mismatch'):
                restore(root / 'snapshot', root / 'corrupt')
            self.assertFalse((root / 'corrupt').exists())
