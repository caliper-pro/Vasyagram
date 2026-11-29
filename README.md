# Niggagram

Неофициальный клиент Telegram для iOS на базе [Swiftgram](https://github.com/Swiftgram/Telegram-iOS), с собственным оформлением, настройками приватности и плагинами для iOS.

[Исходники актуальной версии](https://github.com/gandon-pro/Niggagram/tree/update-swiftgram-1321-extera) · [Сборки](https://github.com/gandon-pro/Niggagram/actions/workflows/build-mod.yml) · [Сообщить об ошибке](https://github.com/gandon-pro/Niggagram/issues)

## Возможности мода

- **Режим призрака:** отдельные переключатели онлайна, набора текста, записи, прочтений и других индикаторов активности.
- **Архив удалённых сообщений:** локальное хранение полученных сообщений, постраничный просмотр и настройка лимита, включая безлимитный режим.
- **Оформление:** собственное название и иконки, пресеты, компактные чаты, подписи вкладок, секунды во времени сообщений, управление элементами интерфейса.
- **Медиа:** эффекты голоса и переключатель 60 FPS для кружков. Реальная частота зависит от устройства и выбранного режима камеры.
- **Раздел «extera: оформление, функции и плагины»:** настройки чатов, профилей, медиа, меню сообщений и историй; экспорт и импорт этих настроек.
- **Плагины iOS:** импорт и экспорт JSON-манифестов, правила обработки исходящего обычного текста и JavaScript-инструменты с ручным запуском. Есть встроенные примеры: очистка ссылок, нормализация текста, смена регистра и счётчик слов.

Импортированные и обновлённые плагины по умолчанию выключены. Автоматические правила применяются только к неформатированному тексту без медиа в облачных чатах. JavaScript-инструмент получает переданный пользователем текст; сетевые API отключены, выполнение ограничено по времени.

Android-плагины exteraGram (`.py`, `.plugin`, `.elyx`, JNI/Xposed) напрямую не совместимы с iOS. Это отдельный iOS SDK, а не перенос всего Android-клиента. Статус отдельных возможностей записан в [инвентаризации переноса](https://github.com/gandon-pro/Niggagram/blob/update-swiftgram-1321-extera/mod-tools/extera-feature-inventory.json).

## Где актуальные исходники

Ветка с обновлением до **Swiftgram 13.2.1** и адаптацией возможностей exteraGram — **`update-swiftgram-1321-extera`**. Ветка `master` содержит прежнюю базу; README описывает актуальную рабочую ветку.

```bash
git clone --branch update-swiftgram-1321-extera --recursive https://github.com/gandon-pro/Niggagram.git
cd Niggagram
```

База обновления: `b460f1d8948e725331b34981cc2a563aeeae97fd`. Версии инструментов закреплены в [versions.json](https://github.com/gandon-pro/Niggagram/blob/update-swiftgram-1321-extera/versions.json):

| Компонент | Версия |
| --- | --- |
| Swiftgram | 13.2.1 |
| macOS | 27 |
| Xcode | 27.1 |
| Bazel | 9.2.0 |

## Сборка IPA через GitHub Actions

1. Получите собственные `api_id` и `api_hash` на [my.telegram.org](https://my.telegram.org/apps).
2. В настройках своего форка добавьте repository secrets `TELEGRAM_API_ID` и `TELEGRAM_API_HASH`.
3. Откройте **Actions → Build Niggagram → Run workflow**.
4. Выберите ветку **`update-swiftgram-1321-extera`** и режим **`ipa`**.
5. После успешного завершения скачайте артефакт **`Niggagram-IPA-<номер>`**. Внутри — **`Niggagram-resign-required.ipa`** и сведения о сборке.

CI использует ARM64-раннер `xcode-27`. IPA собирается без подписи и встроенных provisioning-профилей и требует **переподписи для вашего устройства перед установкой**, включая расширения. Название приложения — **Niggagram**, bundle ID — `ph.nigga.graph`.

Bazel восстанавливает совместимый кэш и сохраняет результаты попыток компиляции. Повторные тесты плагинов и симулятора убраны из режима `ipa`; исходники тестов сохранены для ручного запуска. Режим `check` проверяет только синтаксис Swift и не создаёт IPA. Обновление исходников само по себе не запускает эти workflow.

## Локальная сборка на Mac

Установите закреплённые версии macOS и Xcode. Создайте конфигурацию из `build-system/template_minimal_development_configuration.json`, указав собственные `bundle_id`, `team_id`, `api_id` и `api_hash`. Конфигурацию с ключами не публикуйте.

Подготовка проекта с управляемой Xcode подписью:

```bash
bash mod-tools/prepare-macos.sh /absolute/path/to/configuration.json
```

Сборка с собственными действующими сертификатами и provisioning-профилями:

```bash
python3 build-system/Make/Make.py --cacheDir="$HOME/telegram-bazel-cache" build \
  --configurationPath=/absolute/path/to/configuration.json \
  --codesigningInformationPath=/absolute/path/to/codesigning \
  --buildNumber=100001 --configuration=release_arm64
```

Общая инструкция исходного проекта сохранена в [README.upstream.md](README.upstream.md). На Windows можно редактировать исходники и запускать GitHub Actions; локальная компиляция IPA требует macOS и Xcode.

## Проверки и ограничения

Проверки плагинов в iOS Simulator и проверки эмодзи прошли в CI. Это не подтверждает полную сборку приложения или работу всех функций на iPhone. Успешность конкретной сборки и наличие IPA смотрите в её запуске Actions.

Для ручного запуска проверок на Mac:

```bash
python3 mod-tools/check-swift.py
bash mod-tools/test-portable-plugins.sh
bash mod-tools/test-emoji-rain-ui.sh
```

Режим призрака не скрывает активность других сессий и не отменяет отправленные запросы. Архив сохраняет только данные, полученные этим клиентом; недоступные медиа и не полученные сообщения восстановить нельзя. Секретные и исчезающие сообщения исключены. Фоновое обновление зависит от ограничений iOS. Push-уведомления требуют соответствующих прав подписи и поддержки APNs; переподпись сама по себе их не гарантирует.

## Основа и авторство

- [Telegram for iOS](https://github.com/TelegramMessenger/Telegram-iOS) — исходный клиент и протокол.
- [Swiftgram](https://github.com/Swiftgram/Telegram-iOS) — основа форка и нативные возможности iOS.
- [exteraGram](https://github.com/exteraSquad/exteraGram) — идеи оформления и функций, адаптированные для iOS.

Niggagram — отдельная модификация, не официальное приложение Telegram, Swiftgram или exteraGram. При распространении сохраняйте авторские уведомления и соблюдайте лицензии исходного кода и зависимостей.

