# Nova AI

Локальный ИИ-агент: iPhone → Nova AI Host (Windows) → OpenAI-compatible API Strata. Модель не копируется, сторонний платный LLM API не нужен.

**Версия 0.1.0 — рабочая основа Host/Agent и исходный код нативного iOS-клиента.** Не является подтверждённым production-релизом. Сборка iOS, реальная Strata, VPN, APNs и установщик должны пройти проверки на целевом оборудовании.

## Быстрый запуск Host (Windows x64)

Установите Python 3.12 x64 с python.org (с PATH). В PowerShell из корня проекта:
```powershell
python -m host.cli init --provider http://127.0.0.1:47831/v1
python -m host.cli probe
python -m host.gui
```

Ключ Strata при необходимости передайте процессу Host через переменную NOVA_STRATA_KEY; не записывайте его в репозиторий. Host использует отдельную SQLite БД в %LOCALAPPDATA%\NovaAI. GUI умеет запустить Host, добавить проект, создать приглашение, показать устройства. Альтернативно `scripts/install.ps1` устанавливает исходники и ярлык текущему пользователю. Не запускайте Host от администратора/SYSTEM.

### Подключение реальной Strata

Запустите Strata, включите OpenAI-compatible API на loopback, убедитесь, что `python -m host.cli probe` показывает реальные ID загруженной модели. Не меняйте защиту GUI Strata. Host вызывает только /v1/models и /v1/chat/completions. Нативные start/stop/switch не вызываются, пока нет поддерживаемого интерфейса вашей версии.

### Проект и разрешения

Добавляйте только конкретную рабочую папку, которую разрешаете читать и изменять:

```powershell
python -m host.cli project demo "D:\Projects\Demo" --mode confirm
```

Для сборки и тестов создайте локальный JSON-файл профилей с точными массивами argv. Первый элемент должен быть абсолютным путём к доверенному EXE. Пример (замените путь):
```json
{
  "test": ["C:/Python312/python.exe", "-m", "unittest", "discover", "-s", "tests"],
  "build": ["C:/Python312/python.exe", "-m", "compileall", "-q", "src"]
}
```
```powershell
python -m host.cli project demo "D:\Projects\Demo" --mode confirm --profiles profiles.json
```

Перезапустите Host после правок конфигурации. У агента нет произвольной shell-команды. Даже в автономном режиме тестовые/сборочные профили требуют отдельного подтверждения: они выполняют код проекта с правами Host. Для недоверенного кода используйте отдельную VM или низкопривилегированную учётную запись, не содержащую личных данных. Это не ОС-песочница.

Режимы: read_only, confirm, autonomous. Изменения защищены проверкой относительных путей, junction/symlink, hardlink, размера и типовых секретных файлов. Нельзя удалять файлы или публиковать Git-изменения инструментами.

## iPhone: защищённый доступ

Для HTTPS-сертификата с pinning установите опциональную зависимость:
```powershell
python -m pip install cryptography qrcode pillow
python scripts/create_tls.py 10.89.0.2 "$env:LOCALAPPDATA\NovaAI\tls"
python -m host.cli serve --bind 10.89.0.2 --cert "$env:LOCALAPPDATA\NovaAI\tls\host.pem" --key "$env:LOCALAPPDATA\NovaAI\tls\host.key"
```

Замените 10.89.0.2 фактическим LAN или WireGuard IP. В отдельном PowerShell:
```powershell
python -m host.cli invite --address https://10.89.0.2:47900 --cert "$env:LOCALAPPDATA\NovaAI\tls\host.pem" --qr "$env:TEMP\nova-pair.png"
```
Откройте локально QR и отсканируйте его в приложении. Можно также вставить напечатанный JSON. Приглашение действует пять минут. Для ручного адреса/ключа нужен сертификат, доверенный системой iOS. При pinning не принимайте QR от неизвестного источника; при ротации сертификата выполните новое сопряжение.

Не открывайте Strata или Host на публичном IP без дополнительной защиты. Для доступа за CGNAT используйте ваш VPS как WireGuard hub (см. relay/README.md).

## Сборка iOS

На macOS с Xcode и официальным iOS 27 SDK откройте ios/NovaAI.xcodeproj. Выберите команду Apple Developer, уникальный Bundle ID, iPhone или iOS 27 Simulator. Для APNs при подписанной сборке включите Push Notifications, укажите NovaAI/NovaAI.entitlements и APS_ENVIRONMENT. Выполните Build и Product → Test.

Минимальная версия 27.0 по ТЗ. Здесь Windows: Xcode/Swift SDK отсутствуют, исходники не компилировались и не устанавливались на реальный iPhone. GitHub Actions проверяет SDK, собирает и запускает тесты на macOS, а также собирает Inno Setup на Windows. Не считайте CI выполненным до зелёного результата.

### APNs (опционально)
```powershell
python -m pip install -r host/requirements-push.txt
$env:NOVA_APNS_TEAM = "TEAM_ID"
$env:NOVA_APNS_KEY_ID = "KEY_ID"
$env:NOVA_APNS_KEY_FILE = "C:\Private\AuthKey.p8"
$env:NOVA_APNS_TOPIC = "com.novaai.mobile"
$env:NOVA_APNS_SANDBOX = "1"
```
Перезапустите Host. Разрешите уведомления в настройках iOS. Push содержит только идентификатор задания и общую категорию события. Доставка не проверена без Apple Developer.

## Проверки

```powershell
python -m compileall -q host agent tests scripts
python -m unittest discover -s tests -v
```
Тестовый сервер имитирует протокол, но инструменты действительно работают на отдельной временной папке. Отдельно выполните реальные проверки Strata, GPU, iPhone и HTTPS в вашей сети.

См. docs/IMPLEMENTATION.md, protocol/README.md.

### Подписанная сборка CI
Ручной workflow ios-release.yml использует APPLE_TEAM_ID, IOS_BUNDLE_ID, IOS_P12_BASE64, IOS_P12_PASSWORD, IOS_PROFILE_BASE64; при отправке в TestFlight также ASC_KEY_BASE64, ASC_KEY_ID, ASC_ISSUER_ID. Укажите Bundle ID и provisioning profile с Push Notifications. Workflow не запускался; проверяйте наличие SDK 27 и корректность подписи.

## Nova Relay v2 · WSS 443

Новый режим удалённого доступа с шифрованием содержимого AES-GCM, автоматическим восстановлением WSS и одноразовыми ссылками: [настройка VPS, Windows и iPhone](relay/WSS.md). Старый LAN/SSH режим остаётся доступен.

## Веб-поиск: резервные источники

Host параллельно запрашивает DuckDuckGo и Bing, проверяет релевантность, разделяет сравнения моделей (например, GS4/GS8), исключает неподходящие результаты и проверяет покрытие каждого запроса. Для цен и новостей используются новостные индексы с датами; поисковые выдержки не считаются подтверждёнными текущими ценами. Если общего поиска недостаточно, Host пробует Tavily (официальный режим без ключа, ограниченный по частоте), а для справочных запросов — Google News и Wikipedia. Без ключа Tavily может вернуть HTTP 429; это не обходится, повторные попытки ограничиваются.

Дополнительные универсальные поисковые источники настраиваются переменными окружения Host:

- `NOVA_TAVILY_KEY` — ключ Tavily Search, необязательный; использование ключа подчиняется тарифу аккаунта.
- `NOVA_BRAVE_KEY` — Brave Search API.
- `NOVA_YANDEX_SEARCH_KEY` и `NOVA_YANDEX_FOLDER_ID` — Yandex Search API.
- `NOVA_SEARXNG_URL` — URL своего SearXNG с включённым JSON API, HTTPS либо HTTP на loopback. Не используйте неизвестные публичные экземпляры.

Перезапустите Host после изменения окружения. Ключи не вводятся в мобильное приложение и не публикуются в репозитории. Поисковым сервисам отправляются только проверенные короткие публичные запросы, не история чата или вложения. Настройка SearXNG и API-ключей не производится автоматически. Провайдеры имеют независимые лимиты и могут быть недоступны; при отсутствии подходящих данных Host сообщает об ограничении вместо выдуманного результата.
