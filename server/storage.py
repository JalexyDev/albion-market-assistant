"""Versioned extensions for the collector's public market database."""
import re

CATALOG_VERSION = '3'
SCHEMA = """
CREATE TABLE IF NOT EXISTS catalog_meta (
    item TEXT PRIMARY KEY, tier INTEGER, enchantment INTEGER NOT NULL, category TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS item_aliases (alias TEXT PRIMARY KEY, item TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS craft_categories (item TEXT PRIMARY KEY, category TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS depth_books (
    item TEXT, city TEXT, quality INTEGER, received TEXT NOT NULL, body TEXT NOT NULL,
    PRIMARY KEY (item, city, quality)
);
CREATE TABLE IF NOT EXISTS history_revisions (
    item TEXT, city TEXT, quality INTEGER, hours INTEGER, observed TEXT, price INTEGER,
    volume INTEGER, received TEXT,
    PRIMARY KEY (item, city, quality, hours, observed, received)
);
DROP TRIGGER IF EXISTS archive_history_revision;
CREATE TRIGGER IF NOT EXISTS record_history_revision BEFORE UPDATE ON history
BEGIN
    INSERT INTO history_revisions
    VALUES (OLD.item, OLD.city, OLD.quality, OLD.hours, OLD.observed,
            OLD.price, OLD.volume, OLD.received) ON CONFLICT DO NOTHING;
END;
"""


def item_parts(item):
    tier = re.match(r'^T([1-8])_', item)
    enchantment = re.search(r'(?:@|_LEVEL)([1-4])$', item)
    return (int(tier[1]) if tier else None, int(enchantment[1]) if enchantment else 0)


def canonical_id(item, names):
    if item in names:
        return item
    suffix = re.search(r'_LEVEL([1-4])$', item)
    if suffix and (candidate := f'{item}@{suffix[1]}') in names:
        return candidate
    return item
