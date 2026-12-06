# Клиент

Заготовка общего кода для iOS, Android, Windows и Web. Платформенные оболочки, адаптивные экраны, подключение к API и проверка сборок входят в [план](../docs/implementation-plan.md). Исходный код приложения в `lib/`.

Для локальной генерации платформенных оболочек из каталога `client`:

```sh
flutter create --project-name albion_market_assistant --platforms=android,ios,windows,web .
flutter pub get
```
