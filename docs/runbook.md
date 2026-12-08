# Запуск, сборка и перенос

Все команды приводятся для корня репозитория, если рядом не указано другое. Пути можно заменить абсолютными. Для Python требуется версия 3.12 или новее. Для клиента CI использует Flutter 3.50.2.

## Один сервер

1. Создайте отдельный каталог `../albion-runtime`. При новом развёртывании загрузите [items.json](https://raw.githubusercontent.com/ao-data/ao-bin-dumps/master/items.json) и [names.json](https://raw.githubusercontent.com/ao-data/ao-bin-dumps/master/formatted/items.json). При переносе возьмите каталог из проверенного снимка по инструкции ниже.
2. Запустите `python -X utf8 server/collector.py --runtime ../albion-runtime --limit-batches 5` для короткого прогона. Коллектор пишет `market.sqlite3` и добавляет результат в `metrics.jsonl`. Полный проход запускается без лимита. `--no-depth` пропускает запросы глубины, если требуется такой режим сбора.
3. Запускайте сборщик каждые 30 минут с аргументом `--frequent`. Каждый проход обновляет котировки и заявки по каталогу. Дневная история распределяется по 12 запускам. На Windows укажите в Планировщике полный путь к `python.exe`, аргументы `-X utf8 <путь к server/collector.py> --runtime <абсолютный путь> --frequent` и правило «Не запускать новый экземпляр». На Linux используйте системный таймер с абсолютными путями и одним экземпляром. Для разового полного сбора истории запустите сборщик без `--frequent` после остановки задачи. При HTTP 429 сборщик соблюдает паузу, указанную источником. В `metrics.jsonl` видны режим, длительность, количество запросов и прогресс истории.
4. Держите отдельно запущенным `python -X utf8 server/api.py --runtime ../albion-runtime`. Откройте [проверку API](http://127.0.0.1:8766/health). API читает рыночную БД и хранит личные позиции в `portfolio.sqlite3`.

Локальный API доступен через `127.0.0.1`. `--web-root` позволяет открыть Web с того же адреса. При прямом подключении из домашней сети задайте адрес IPv4 через `--host`, сертификат и ключ через `--cert` и `--key` и точный заголовок Host через `--allowed-host`, включая порт, если он есть в URL. При TLS на обратном прокси используйте `--trusted-proxy`, оставьте привязку к `127.0.0.1` и пропускайте через прокси заданный в `--allowed-host` заголовок. Если Web и API обслуживаются по разным адресам, укажите полный адрес Web через `--allowed-origin`.

Оба сетевых варианта требуют `ALBION_API_TOKEN` в среде процесса API. Используйте минимум 24 печатных ASCII-символа без пробелов. Клиент передаёт токен в `Authorization: Bearer`. Храните токен и ключи в конфигурации хоста. Адрес API, сертификат и доступность с устройств проверяются в соответствующей сети.

### Пользовательские службы Linux

Положите каталог `server` и восстановленный `runtime` в `~/.local/share/albion-market-assistant`, а файлы из `deploy/systemd` — в `~/.config/systemd/user`. Храните переменные `ALBION_API_TOKEN` и при необходимости `ALBION_ALERT_DELIVERY_TOKEN` в `~/.config/albion-market-assistant/api.env` с правами `0600`. API по умолчанию слушает loopback. Для внешнего доступа настройте HTTPS-прокси и примените параметры `--trusted-proxy` и `--allowed-host` через переопределение `ExecStart`.

Если владелец выбирает внешний HTTP, укажите `--allow-remote-http`, адрес интерфейса, порт и точные разрешённые заголовки Host. При размещении веб-сборки с приватными ассетами добавьте `--web-root web --private-web` и разверните `server/login.html` рядом с `api.py`. На странице входа используйте имя `albion` и токен владельца в качестве пароля. При включённой опции запоминания повторный вход нужен после 30 дней без посещений или работы в приложении. Токены, cookie и данные по HTTP не шифруются. Web использует свой HTTP-адрес автоматически. Для удалённого HTTP в нативной сборке потребуется `--dart-define=ALBION_ALLOW_REMOTE_HTTP=true` и разрешение конкретного адреса в сетевой конфигурации платформы.

Включите linger для пользователя, выполните `systemctl --user daemon-reload` и `systemctl --user enable --now albion-api.service`. Таймер `albion-collector.timer` включайте после остановки старого сборщика и финального переноса данных.

## Клиент

После `flutter pub get` из каталога `client` используйте команды ниже. Для другого адреса API передайте клиенту `--dart-define=ALBION_API_URL=https://<адрес>` или укажите его в интерфейсе при запуске.

| Цель | Команда и запуск |
| --- | --- |
| Web | `flutter build web --release --no-web-resources-cdn`. Из корня репозитория запустите API с `--web-root client/build/web`, затем откройте `http://127.0.0.1:8766/`. |
| Windows | `flutter build windows --release` на Windows с установленной средой Visual Studio C++ Desktop. Запускайте `albion_market_assistant.exe` из `build/windows/x64/runner/Release` вместе с файлами каталога. |
| Android | `flutter build apk --debug`, затем `adb install -r build/app/outputs/flutter-apk/app-debug.apk`. Для проверочного USB-подключения к локальному API выполните `adb reverse tcp:8766 tcp:8766`, затем используйте `http://127.0.0.1:8766` в приложении. |
| iOS Simulator | `flutter build ios --simulator --no-codesign` или `flutter run -d <симулятор>` на macOS с Xcode. Для физического iPhone настройте подпись в `ios/Runner.xcworkspace`, укажите адрес API, доступный с устройства, и запустите приложение через Xcode. |

Перед локальной сборкой можно подготовить оригинальные PNG. Идентификатор предмета становится именем файла. Готовые PNG находятся в `client/assets/albion` и попадают в пакеты всех платформ, включая Web. При отсутствии файла клиент показывает встроенный значок категории. Сборки CI используют встроенные значки. [Документация Render Service](https://forum.albiononline.com/index.php/Thread/131017-Update-on-API-New-Endpoints/)

```sh
python -X utf8 scripts/prepare_icons.py --item T4_BAG --item T4_MAIN_SWORD
python -X utf8 scripts/prepare_icons.py --runtime ../albion-runtime --limit 100
python -X utf8 scripts/prepare_icons.py --runtime ../albion-runtime --source ../original-item-icons
```

При загрузке из сети `--limit` ограничивает число новых запросов за запуск, а уже подготовленные изображения пропускаются. Опция `--source` берёт PNG с именами `<item-id>.png` из указанного каталога. Игровые изображения используются в частных сборках и исключены из Git.

## Резервное копирование и смена хоста

```sh
python -X utf8 scripts/runtime.py backup ../albion-runtime ../albion-backup
python -X utf8 scripts/runtime.py verify ../albion-backup
python -X utf8 scripts/runtime.py restore ../albion-backup ../albion-restored
```

1. Создайте снимок. `backup` читает обе SQLite базы средствами SQLite, включая уже подтверждённые записи из WAL. Файлы игры и журнал метрик копируются отдельно, если доступны. Сверьте в выводе число строк, курсор, последние даты наблюдения и получения. Для планового переключения сначала остановите расписание на старом хосте, дождитесь окончания сборщика и остановите старый API, затем создайте итоговый снимок.
2. Перенесите весь каталог снимка на новый хост и выполните `verify`. Снимок содержит персональные позиции. Переносите и храните его как приватные данные. Конфигурацию запуска, TLS и токены переносите отдельно через настройки хоста.
3. Выполните `restore` в новый каталог. Инструмент сверяет хеши и таблицы перед публикацией результата. Целевые каталоги снимка и восстановления должны быть новыми.
4. Запустите API на новом каталоге, сверьте `/health`, `/v1/status`, каталог, рыночную историю и портфель. После проверки настройте один сборщик с новым путём. Права владельца, расписание и адрес клиента меняются средствами соответствующей системы.

## Проверка изменений

- Python из корня репозитория `python -X utf8 -m unittest discover -s server -v` и `python -X utf8 -m unittest discover -s scripts -v`.
- Flutter из `client` — `flutter analyze` и `flutter test`.
- [GitHub Actions](../.github/workflows/build.yml) настроен на проверки Python и Flutter и сборки Web, Windows, Android APK и iOS Simulator. Установка на физические устройства и проверка связи с домашним сервером выполняются на устройствах владельца.
