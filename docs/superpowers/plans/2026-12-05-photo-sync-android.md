# Photo Sync: приложение для Android — план реализации

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Flutter-приложение, которое один раз сканирует QR с экрана ПК, а дальше само отправляет снимки и видео с камеры телефона на приёмник по домашней сети, без дублей и с докачкой.

**Architecture:** Логика (сопряжение, HTTPS с проверкой отпечатка, загрузка, синхронизация) — чистый Dart в `app/lib/src/`, проверяется тестами против настоящего приёмника (`receiver/cmd/testserver`). Платформенная часть (галерея, сканер QR, mDNS, фоновые задачи) — тонкие обёртки над плагинами. Код общий для будущей iOS-версии; платформенные отличия только в `gallery.dart` и фоновом запуске.

**Tech Stack:** Flutter (stable), Dart 3; плагины: `mobile_scanner` (QR), `photo_manager` (галерея), `bonsoir` (mDNS), `flutter_secure_storage` (ключ), `connectivity_plus` (Wi-Fi), `workmanager` (фон), `flutter_foreground_task` (служба на время большой отправки), `permission_handler` (батарея), `crypto` (SHA-256), `path_provider`. Перед использованием каждого плагина сверить его текущий API и минимальные версии Android.

**Spec:** `C:\Claude\photo-sync\docs\superpowers\specs\2026-12-05-photo-sync-design.md`
**Протокол:** `C:\Claude\photo-sync\docs\protocol.md` (плюс правила ниже, они дополняют его)

## Global Constraints

- Приложение только читает галерею: никаких удалений, правок, записи в медиатеку.
- Только снимки и видео камеры. Android: файлы из `DCIM/Camera/` (по `relativePath` ассета). Скриншоты, мессенджеры, загрузки — нет.
- Соединение только с ПК, у которого SHA-256 DER-сертификата равен `fp` из QR. Системные корневые сертификаты не используются вообще (`SecurityContext(withTrustedRoots: false)`), каждый сертификат проходит через проверку отпечатка.
- Отправка только по Wi-Fi (`connectivity_plus` = `wifi` или `ethernet`); мобильные данные не тратятся.
- Ключ файла: `"<имя>|<размер в байтах>|<дата съёмки, unix ms, 0 если нет>"`, ровно как в `docs/protocol.md`.
- Размер куска `PUT`: 4 МиБ.
- Тексты интерфейса на русском.
- Пакет: `dev.photosync.app`, имя приложения «Photo Sync». `minSdk` — минимальный из требуемых плагинами, не ниже 24.
- Дополнения к протоколу (внести в `docs/protocol.md` в Task 4): на `404 unknown_id` и `422` телефон снова делает `POST /v1/uploads`; на `401` — сопряжение потеряно, нужно сканировать QR заново; на `503` — прекратить попытку до следующего запуска.

## Review Focus

1. Телефон ушёл из Wi-Fi посреди видео → при следующем запуске отправка продолжается с offset, который вернул ПК, а не с нуля. (Task 5)
2. По сохранённому адресу отвечает другое устройство или ПК переустановлен (другой отпечаток) → соединение отклонено, файлы не уходят, статус «Компьютер не найден». (Task 4, Task 8)
3. На ПК нажали «Отключить телефоны» → 401 → приложение забывает сопряжение и показывает экран сканирования. (Task 6, Task 9)
4. Снимок удалён с телефона между составлением списка и отправкой → пропускается, остальные уходят. (Task 6)
5. Фоновая задача сработала, пока идёт ручная отправка → вторая синхронизация не запускается параллельно. (Task 9)

---

### Task 1: Инструменты и пустой проект

**Files:**
- Create: `app/` (через `flutter create`), `app/README.md`

- [ ] **Step 1: Установить Flutter**

Run: `git clone https://github.com/flutter/flutter.git -b stable C:\flutter`, добавить `C:\flutter\bin` в PATH пользователя; в новом окне `flutter --version`.
Expected: версия stable, Dart 3.x.

- [ ] **Step 2: Android cmdline-tools и лицензии**

Run: в Android Studio → SDK Manager → SDK Tools → «Android SDK Command-line Tools (latest)»; либо скачать cmdline-tools с developer.android.com и распаковать в `%LOCALAPPDATA%\Android\Sdk\cmdline-tools\latest`. Затем `flutter doctor --android-licenses` (принятие лицензий Android SDK — спросить пользователя перед подтверждением) и `flutter doctor`.
Expected: разделы Flutter и Android toolchain без ошибок (Java берётся из Android Studio, отдельный JDK не нужен).

- [ ] **Step 3: Создать проект**

Run: в `C:\Claude\photo-sync`: `flutter create --org dev.photosync --project-name photo_sync --platforms android,ios app`; `cd app; flutter test`.
Expected: тест-шаблон проходит. Шаблонный `widget_test.dart` удалить.

- [ ] **Step 4: Commit** — `chore(app): flutter project skeleton`

---

### Task 2: Тестовый сервер на основе приёмника

**Files:**
- Create: `receiver/cmd/testserver/main.go`

**Interfaces:**
- Produces: процесс `go run ./cmd/testserver` (в `receiver/`), который создаёт временные папки, сертификат, хранилище сопряжения и индекс, запускает `api.Handler` по HTTPS на `127.0.0.1:<свободный порт>` и `pairpage.Handler` на `127.0.0.1:<свободный порт>`, и печатает в stdout одну строку JSON: `{"api_port":N,"pair_port":M,"fp":"…","dir":"<папка фото>"}`. Завершается при закрытии stdin.

- [ ] **Step 1: Реализовать** (переиспользует пакеты приёмника, без трея и без mDNS)
- [ ] **Step 2: Проверка**

Run: `go run ./cmd/testserver`, во втором окне `curl.exe -s http://127.0.0.1:<pair_port>/payload.json`.
Expected: JSON с кодом; закрытие первого окна завершает процесс.

- [ ] **Step 3: Commit** — `test(receiver): testserver for phone app contract tests`

---

### Task 3: Данные QR и хранение сопряжения

**Files:**
- Create: `app/lib/src/pairing.dart`
- Test: `app/test/pairing_test.dart`

**Interfaces:**
- Produces:
  - `class QrPayload { final String pc; final List<String> addrs; final int port; final String fp; final String code; static QrPayload parse(String raw); }` — бросает `FormatException`, если не JSON, `v != 1`, нет полей, `addrs` пуст, `port` вне 1..65535, `fp` не 64 hex
  - `class Pairing { final String pc; final String fp; final List<String> addrs; final int port; final String token; Map<String,dynamic> toJson(); factory Pairing.fromJson(Map<String,dynamic>); Pairing withAddrs(List<String>); }`
  - `abstract class PairingStore { Future<Pairing?> load(); Future<void> save(Pairing p); Future<void> clear(); }`, `class SecurePairingStore implements PairingStore` (`flutter_secure_storage`), `class MemoryPairingStore implements PairingStore` (для тестов)

- [ ] **Step 1: Тесты**

```dart
test('parses receiver payload', ...)        // строка из pairpage → pc, addrs, port 47833, fp, code
test('rejects bad payloads', ...)          // 'hello', {"v":2,...}, fp короче 64, port 0, a: [] → FormatException
test('pairing json round trip', ...)       // Pairing.fromJson(p.toJson()) == поля совпадают
```

- [ ] **Step 2: FAIL** (`flutter test test/pairing_test.dart`) **→ Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(app): QR payload and pairing store`

---

### Task 4: HTTPS-клиент с проверкой отпечатка

**Files:**
- Create: `app/lib/src/api.dart`, `app/test/support/testserver.dart`
- Modify: `docs/protocol.md` (дополнения из Global Constraints)
- Test: `app/test/api_test.dart`

**Interfaces:**
- Consumes: `QrPayload`, `Pairing` (Task 3); тестовый сервер (Task 2)
- Produces:
  - `class ApiClient { ApiClient(String host, int port, String fp, {String? token, Duration timeout = const Duration(seconds: 10)}); Future<String> pair(String code, String phoneName); Future<String> info(); Future<List<String>> check(List<String> keys); Future<BeginResult> begin(UploadMeta m); Future<PutResult> put(String id, int offset, Stream<List<int>> body, int length); void close(); }` — `pair` возвращает токен и запоминает его в клиенте
  - `class UploadMeta { String key, name, sha256; int size, taken; }`, `class BeginResult { bool exists; String? id; int offset; }`, `class PutResult { bool done; int offset; String? path; bool duplicate; }`
  - Исключения: `UnauthorizedException` (401), `PcUnavailableException` (503), `OffsetConflict(int offset)` (409), `UnknownUploadException` (404), `ContentRejectedException` (422), `ApiException(int status, String body)`; ошибки сети и неверный отпечаток — `ConnectionFailed`
  - `test/support/testserver.dart`: `Future<TestServer> startTestServer()` — запускает `C:\Program Files\Go\bin\go.exe run ./cmd/testserver` в `../receiver`, читает первую строку; `TestServer { int apiPort; String fp; String dir; Future<String> newCode(); Future<void> stop(); }` (`newCode` берёт `http://127.0.0.1:<pair_port>/payload.json`)

- [ ] **Step 1: Тесты (против testserver)**

```dart
test('pair then info', ...)                 // pair(newCode) → токен непустой; info() == pc
test('wrong fingerprint is refused', ...)   // ApiClient(..., fp: '0'*64).info() → ConnectionFailed, на сервере ничего не изменилось
test('no token → Unauthorized', ...)        // check([...]) без токена → UnauthorizedException
test('used code → Unauthorized', ...)       // второй pair тем же кодом → UnauthorizedException
test('check returns missing', ...)          // check(['a|1|0']) == ['a|1|0']
```

- [ ] **Step 2: FAIL → Step 3: реализовать** (`HttpClient(context: SecurityContext(withTrustedRoots: false))..badCertificateCallback = (cert, host, port) => sha256(cert.der) == fp`) **→ Step 4: PASS**
- [ ] **Step 5: дописать дополнения в `docs/protocol.md`**
- [ ] **Step 6: Commit** — `feat(app): pinned HTTPS API client`

---

### Task 5: Отправка одного файла с докачкой

**Files:**
- Create: `app/lib/src/media.dart`, `app/lib/src/uploader.dart`
- Test: `app/test/uploader_test.dart`

**Interfaces:**
- Consumes: `ApiClient` и исключения (Task 4)
- Produces:
  - `class MediaItem { MediaItem({required this.id, required this.name, required this.size, this.taken, required this.openRead}); final String id; final String name; final int size; final DateTime? taken; final Stream<List<int>> Function(int start, int end) openRead; String get key; }` — `key` по формату из Global Constraints
  - `Future<String> sha256Of(MediaItem item)` — потоковое чтение, hex в нижнем регистре
  - `enum UploadOutcome { stored, duplicate, alreadyOnPc }`
  - `class Uploader { Uploader(ApiClient api, {int chunkSize = 4 << 20}); Future<UploadOutcome> upload(MediaItem item, String sha256); }` — `begin`; `exists` → `alreadyOnPc`; куски с текущего offset; `OffsetConflict` → продолжить с его offset; `UnknownUploadException`/`ContentRejectedException` → начать заново с `begin`, не больше 2 раз, потом пробросить; остальные исключения пробрасываются

- [ ] **Step 1: Тесты (против testserver)**

```dart
test('uploads in chunks into year folder', ...) // chunkSize 1000, файл 2500 байт, taken 2021-05-05 → stored; в dir\2021\ файл с тем же содержимым
test('second upload is alreadyOnPc', ...)
test('resumes after interrupted stream', ...)    // openRead первого раза бросает после 1500 байт → upload кидает; новый Uploader → stored, сервер получил всё один раз (размер файла верный)
test('key format', ...)                          // MediaItem(id: '1', name: 'IMG_1.jpg', size: 10, taken: DateTime.fromMillisecondsSinceEpoch(5), openRead: ...).key == 'IMG_1.jpg|10|5'; taken null → 'IMG_1.jpg|10|0'
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(app): resumable single-file upload`

---

### Task 6: Синхронизация списка файлов

**Files:**
- Create: `app/lib/src/sent_store.dart`, `app/lib/src/sync_engine.dart`
- Test: `app/test/sync_engine_test.dart`

**Interfaces:**
- Consumes: `ApiClient` (Task 4), `MediaItem`, `Uploader`, `sha256Of` (Task 5)
- Produces:
  - `class SentStore { static Future<SentStore> open(File f); bool contains(String key); Future<void> add(String key); Future<void> clear(); int get count; }` — по ключу в строке, дописывание в конец
  - `enum SyncStatus { done, stopped, pcUnavailable, unpaired }`
  - `class SyncProgress { final int total, sent, skipped; final String? current; }`
  - `class SyncReport { final SyncStatus status; final int sent, alreadyOnPc, failed; }`
  - `class SyncEngine { SyncEngine(ApiClient api, Uploader up, SentStore sent); Future<SyncReport> run(List<MediaItem> items, {void Function(SyncProgress)? onProgress, bool Function()? shouldStop}); }` — пропускает ключи из `SentStore`; `check` пачками по 1000; не-`missing` сразу в `SentStore`; для `missing`: `sha256Of` → `upload` → в `SentStore`; `FileSystemException` при чтении (файл удалён) → `failed++`, дальше; `UnauthorizedException` → `unpaired`; `PcUnavailableException` → `pcUnavailable`; `ConnectionFailed` → `stopped`; `shouldStop()` проверяется между файлами

- [ ] **Step 1: Тесты (testserver + MediaItem в памяти)**

```dart
test('sends only missing and remembers them', ...) // 3 файла → sent 3; второй run → 0 запросов check/upload (SentStore)
test('lost local store does not duplicate', ...)   // новый пустой SentStore → run → alreadyOnPc 3, в dir по-прежнему 3 файла
test('check is batched by 1000', ...)              // 2500 ключей, фейковый ApiClient → 3 вызова check
test('deleted file is skipped', ...)               // openRead бросает FileSystemException для 2-го → failed 1, sent 2
test('revoked token → unpaired', ...)              // фейк check бросает UnauthorizedException → status unpaired
test('pc folder gone → pcUnavailable', ...)        // фейк бросает PcUnavailableException
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(app): sync engine`

---

### Task 7: Галерея: только камера

**Files:**
- Create: `app/lib/src/gallery.dart`
- Modify: `app/android/app/src/main/AndroidManifest.xml` (разрешения `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_EXTERNAL_STORAGE` с `maxSdkVersion="32"`)
- Test: `app/test/gallery_test.dart`

**Interfaces:**
- Consumes: `MediaItem` (Task 5)
- Produces:
  - `bool isCameraPath(String? relativePath)` — `true` для `DCIM/Camera/` (без учёта регистра и завершающего `/`), `false` для `DCIM/Screenshots/`, `Pictures/Telegram/`, `Download/`, `null`
  - `Future<bool> requestGalleryAccess()`; `Future<List<MediaItem>> cameraItems()` — фото и видео через `photo_manager`, фильтр `isCameraPath`, `name` = `title`, `size` = длина оригинального файла, `taken` = `createDateTime`, `openRead` читает оригинальный файл

- [ ] **Step 1: Тест `isCameraPath`** (таблица путей выше) **→ FAIL → реализовать → PASS**
- [ ] **Step 2: `cameraItems()`** — проверяется на телефоне в Task 10
- [ ] **Step 3: Commit** — `feat(app): camera-only gallery source`

---

### Task 8: Поиск ПК в сети

**Files:**
- Create: `app/lib/src/discovery.dart`
- Test: `app/test/discovery_test.dart`

**Interfaces:**
- Consumes: `Pairing`, `PairingStore` (Task 3), `ApiClient` (Task 4)
- Produces:
  - `abstract class MdnsBrowser { Stream<MdnsService> browse(String type, Duration timeout); }`, `class MdnsService { String name; List<String> addrs; int port; Map<String,String> txt; }`, `class BonsoirBrowser implements MdnsBrowser`
  - `Future<ApiClient?> connect(Pairing p, PairingStore store, MdnsBrowser browser)` — сначала сохранённые адреса по порядку (`info()` с таймаутом 3 с), иначе mDNS `_photosync._tcp` 5 с, только сервисы с `txt['fp'] == p.fp.substring(0,16)`; удачный новый адрес ставится первым и сохраняется; `null` — не найден. Неверный отпечаток по адресу = не найден.

- [ ] **Step 1: Тесты (testserver + фейковый браузер)**

```dart
test('uses stored address first', ...)        // addrs ['127.0.0.1'] → клиент; браузер не вызывался
test('falls back to mDNS and saves addr', ...) // addrs ['10.255.255.1'], браузер отдаёт 127.0.0.1 с верным fp → клиент; в store addrs[0] == '127.0.0.1'
test('ignores service with other fp', ...)     // браузер отдаёт сервис с чужим fp → null
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(app): find PC by stored address or mDNS`

---

### Task 9: Экраны, запуск синхронизации, фон

**Files:**
- Create: `app/lib/main.dart`, `app/lib/src/sync_runner.dart`, `app/lib/ui/scan_screen.dart`, `app/lib/ui/status_screen.dart`
- Modify: `AndroidManifest.xml` (камера, Wi-Fi state, foreground service, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, multicast)
- Test: `app/test/sync_runner_test.dart`

**Interfaces:**
- Consumes: всё из Task 3–8
- Produces:
  - `class SyncRunner { SyncRunner({required PairingStore store, required Future<bool> Function() onWifi, required Future<ApiClient?> Function(Pairing) connect, required Future<List<MediaItem>> Function() items, required Future<SentStore> Function() sent}); Future<SyncReport?> runOnce({void Function(SyncProgress)? onProgress}); }` — `null`, если синхронизация уже идёт (защита от двух запусков в одном процессе плюс файл-замок `sync.lock` в каталоге приложения для фонового процесса, старше 30 мин — считается брошенным); без Wi-Fi → `stopped`; не найден ПК → `pcUnavailable`; `unpaired` → `store.clear()` и `SentStore.clear()`
  - Экран сканирования: «Наведите камеру на QR-код на экране компьютера» → `QrPayload.parse` → `pair` по адресам из QR по порядку (имя телефона: `Platform.localHostname`, пустое → «Телефон») → сохранить `Pairing` → экран статуса. Ошибки: «Это не код Photo Sync», «Код устарел — обновите страницу на компьютере», «Компьютер не отвечает — проверьте, что телефон в той же Wi-Fi сети».
  - Экран статуса: имя ПК; «Отправлено N из M»; «Последняя отправка: <время>»; кнопка «Отправить сейчас» (запускает в `flutter_foreground_task` с уведомлением «Photo Sync: отправка фото»); при первом входе — запрос доступа к фото и предложение отключить оптимизацию батареи; меню «Отключить от компьютера».
  - Фон: `workmanager` периодическая задача 15 мин с ограничением `NetworkType.unmetered`, вызывает `SyncRunner.runOnce`.

- [ ] **Step 1: Тесты `SyncRunner` (фейки)**

```dart
test('second concurrent run returns null', ...) // первый runOnce висит на items(); второй сразу null
test('no wifi → stopped, no connect', ...)
test('unpaired clears pairing and sent store', ...)
test('stale lock older than 30 min is taken over', ...)
```

- [ ] **Step 2: FAIL → Step 3: реализовать `SyncRunner` → Step 4: PASS**
- [ ] **Step 5: Экраны и фон** — проверяются на телефоне в Task 10; `flutter analyze` без ошибок
- [ ] **Step 6: Commit** — `feat(app): screens, sync runner, background`

---

### Task 10: Сборка APK и проверка на телефоне

**Files:**
- Create: `app/build_apk.ps1`
- Modify: `app/README.md`

- [ ] **Step 1: `build_apk.ps1`** — `flutter build apk --release` (подпись отладочным ключом допустима для своего телефона), копия в `app\dist\photo-sync.apk`
- [ ] **Step 2: Все тесты** — `flutter test` → PASS; `flutter analyze` → без ошибок
- [ ] **Step 3: Проверка с пользователем** (телефон и ПК в одной Wi-Fi сети, на ПК запущен `photosync.exe`)

1. Установить APK (USB-отладка + `adb install`, или скопировать файл на телефон).
2. «Подключить телефон» на ПК → сканировать QR → экран статуса с именем ПК.
3. Разрешить доступ к фото → «Отправить сейчас» → файлы появляются в `<папка>\<год>\`, только из камеры.
4. Сделать новый снимок → «Отправить сейчас» → пришёл только он.
5. Выключить Wi-Fi посреди отправки видео, включить → отправка продолжилась, на ПК один файл.
6. Подождать фоновую задачу (до 15–20 мин) с закрытым приложением → новый снимок пришёл сам.
7. «Отключить телефоны» на ПК → в приложении экран сканирования.

Expected: всё выполняется; на ПК нет дублей и скриншотов.

- [ ] **Step 4: Commit** — `build(app): release APK script and readme`
