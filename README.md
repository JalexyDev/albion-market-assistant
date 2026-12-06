# Albion Market Assistant

Домашний помощник для торговли и крафта на Albion Asia. Сервер собирает рынок независимо от клиентских устройств. Интерфейс запланирован для iOS, Android, Windows и Web.

- [`server/collector.py`](server/collector.py) собирает цены, дневную историю и бонусы в SQLite и пишет замеры каждого цикла.
- [`client/`](client/) содержит стартовую заготовку общего клиента Flutter.
- [План реализации](docs/implementation-plan.md) описывает этапы, зависимости и приёмку.
- [Замеры Windows-сборщика](docs/windows-benchmark.md) показывают отдельно импорт каталога и последующие обращения к рынку.

## Запуск сборщика

Требуется Python 3.12 или новее. Положите [игровые рецепты](https://raw.githubusercontent.com/ao-data/ao-bin-dumps/master/items.json) и [локализованные названия](https://raw.githubusercontent.com/ao-data/ao-bin-dumps/master/formatted/items.json) в отдельный каталог `runtime` под именами `items.json` и `names.json`.

```sh
python -X utf8 server/collector.py --runtime runtime
```

По завершении в каталоге появятся `market.sqlite3` и `metrics.jsonl`. Для короткого замера добавьте `--limit-batches 5`. На Windows запускайте ту же команду из Планировщика заданий каждые шесть часов, на другом хосте из штатного планировщика. Задайте один экземпляр сборщика. Архив и рабочие файлы БД держите вне дерева исходников.

Рыночный источник — [Albion Online Data Project](https://east.albion-online-data.com/api-docs). Проект сообщества, не связанный с Sandbox Interactive. Лицензия MIT распространяется на код проекта. Изображения игры подготавливаются отдельно для локальных сборок.
