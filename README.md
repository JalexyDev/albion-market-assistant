# Albion Market Assistant

Домашний помощник для торговли и крафта на Albion Asia. Python-сборщик сохраняет рынок в локальную SQLite. Flutter-клиент для iOS, Android, Windows и Web обращается к одному HTTP API.

- [`server/collector.py`](server/collector.py) собирает цены, книгу ордеров, историю за сутки и за шестичасовые периоды, бонусы и замеры каждого цикла в SQLite и журнал метрик.
- [`server/api.py`](server/api.py) обслуживает клиент и сохраняет личный портфель отдельно от рыночной базы.
- [`client/`](client/) содержит общий интерфейс Flutter.
- [Инструкция по запуску и переносу](docs/runbook.md) описывает подключение клиента, платформенные сборки и резервное копирование.
- [План реализации](docs/implementation-plan.md) фиксирует цели и критерии приёмки.
- [Замеры Windows-сборщика](docs/windows-benchmark.md) показывают отдельно импорт каталога и последующие обращения к рынку.

## Локальный запуск

Требуется Python 3.12 или новее. Для первого сбора положите [игровые рецепты](https://raw.githubusercontent.com/ao-data/ao-bin-dumps/master/items.json) и [локализованные названия](https://raw.githubusercontent.com/ao-data/ao-bin-dumps/master/formatted/items.json) в отдельный каталог `../albion-runtime` под именами `items.json` и `names.json`. Если рабочая база уже есть, укажите путь к её каталогу. Выполните команды из корня репозитория.

```sh
python -X utf8 server/collector.py --runtime ../albion-runtime --limit-batches 5
python -X utf8 server/api.py --runtime ../albion-runtime
```

API по умолчанию слушает `http://127.0.0.1:8766`. Для локального Web из корня `client/` выполните `flutter pub get` и `flutter build web --no-web-resources-cdn`, затем добавьте к запуску API из корня репозитория `--web-root client/build/web`. Откройте [локальное приложение](http://127.0.0.1:8766/).

Для регулярного сбора уберите `--limit-batches` и настройте один экземпляр задачи каждые шесть часов. Архивы и рабочие файлы держите вне дерева исходников.

Рыночный источник — [Albion Online Data Project](https://east.albion-online-data.com/api-docs). Проект сообщества, не связанный с Sandbox Interactive. Лицензия MIT распространяется на код проекта. Изображения игры подготавливаются отдельно для локальных сборок.
