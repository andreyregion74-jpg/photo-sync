# Photo Sync: приёмник на ПК — план реализации

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Программа для Windows (один .exe в трее), которая сопрягается с телефоном по QR-коду и принимает от него фото и видео по HTTPS в локальной сети, раскладывая их по годам без дублей.

**Architecture:** Go-программа с HTTPS-сервером на всех интерфейсах (API для телефона) и HTTP-страницей только на 127.0.0.1 (показ QR). Состояние в `%APPDATA%\PhotoSync`: конфиг, сертификат, список телефонов, индекс принятых файлов. Загрузка файла: создать загрузку → докачать кусками → сервер проверяет SHA-256 и кладёт файл в `<папка>\ГГГГ\`.

**Tech Stack:** Go 1.24+, стандартная библиотека (`net/http`, `crypto/tls`, `crypto/x509`), `github.com/skip2/go-qrcode`, `github.com/grandcat/zeroconf`, `fyne.io/systray`, `golang.org/x/sys/windows/registry`, диалог выбора папки (библиотека на выбор исполнителя, без cgo). Перед использованием каждой библиотеки сверить её текущий API.

**Spec:** `C:\Claude\photo-sync\docs\superpowers\specs\2026-12-05-photo-sync-design.md`

**Последующие планы (не в этом документе):** 2 — приложение Flutter для Android по протоколу из Task 7; 3 — iOS-сборка в облаке и особенности iOS.

## Global Constraints

- Сборка без cgo: `CGO_ENABLED=0`, результат — один `photosync.exe`, без установки рантаймов.
- Приёмник только добавляет файлы. Никогда не удаляет и не перезаписывает существующие файлы в папке фото.
- Раскладка: `<папка>\ГГГГ\<имя файла>`. Подпапок по месяцам нет.
- Дубль = файл с тем же SHA-256, что уже есть в индексе. Дубль не сохраняется.
- Занятое имя с другим содержимым: суффикс ` (1)`, ` (2)`… перед расширением: `IMG_0001 (1).jpg`.
- Любой запрос API, кроме `POST /v1/pair`, без верного токена → 401 и никаких записей на диск.
- Порт API по умолчанию: `47833`. Страница QR: `http://127.0.0.1:47834/`.
- Код сопряжения одноразовый, живёт 10 минут.
- Данные программы: `%APPDATA%\PhotoSync\` (`config.json`, `cert.pem`, `key.pem`, `phones.json`, `index.jsonl`).
- Временные файлы загрузок: `<папка>\.photosync-tmp\<id>.part`; в `<папка>\ГГГГ\` попадает только полностью принятый и проверенный файл.
- Тексты интерфейса на русском.

## Review Focus

1. Имя файла от телефона с `..\`, `/`, `:`, `CON`, кириллицей, пустое → файл всё равно ложится внутрь `<папка>\ГГГГ\`, с безопасным именем; кириллица сохраняется. (Task 5)
2. Обрыв связи посреди видео → повторный `POST /v1/uploads` с тем же SHA-256 возвращает тот же id и текущий offset, докачка продолжается; недокачанный файл не виден в папке. (Task 6)
3. Присланное содержимое не совпало с заявленным SHA-256 → файл не сохраняется, загрузка сбрасывается на offset 0, ответ 422. (Task 6)
4. Папка фото недоступна (внешний диск отключён) → API отвечает 503, ничего не падает, после возвращения диска приём продолжается без перезапуска. (Task 7)
5. Телефон без токена, с чужим токеном или с просроченным/использованным кодом сопряжения → 401, на диске ничего не меняется. (Task 3, Task 7)

---

### Task 1: Проект, инструменты и конфиг

**Files:**
- Create: `receiver/go.mod`, `receiver/internal/config/config.go`
- Test: `receiver/internal/config/config_test.go`

**Interfaces:**
- Produces:
  - `type Config struct { PhotoDir string; Port int; PairPort int; PCName string }`
  - `func Default() Config` — `Port: 47833`, `PairPort: 47834`, `PCName: os.Hostname()`
  - `func Load(dir string) (Config, error)` — нет файла → `Default()`, без ошибки
  - `func Save(dir string, c Config) error` — пишет `dir\config.json` атомарно (временный файл + rename)
  - `func AppDir() (string, error)` — `%APPDATA%\PhotoSync`, создаёт при отсутствии

- [ ] **Step 1: Установить Go и подготовить репозиторий**

Run: `winget install --id GoLang.Go --exact --silent` (в новом окне PowerShell проверить `go version` → `go1.24` или новее); в `C:\Claude\photo-sync`: `git init`; в `receiver`: `go mod init photosync`.

- [ ] **Step 2: Написать падающий тест**

```go
func TestLoadMissingReturnsDefault(t *testing.T) {
    c, err := Load(t.TempDir())
    if err != nil || c.Port != 47833 || c.PairPort != 47834 || c.PhotoDir != "" { t.Fatalf("%+v %v", c, err) }
}
func TestSaveLoadRoundTrip(t *testing.T) {
    d := t.TempDir()
    in := Config{PhotoDir: `D:\Фото с телефона`, Port: 50000, PairPort: 50001, PCName: "PC"}
    if err := Save(d, in); err != nil { t.Fatal(err) }
    out, _ := Load(d)
    if out != in { t.Fatalf("%+v", out) }
}
```

- [ ] **Step 3: Запустить — ожидается FAIL** (`go test ./internal/config/` → undefined: Load)
- [ ] **Step 4: Реализовать `config.go` по интерфейсу выше**
- [ ] **Step 5: Запустить — PASS**
- [ ] **Step 6: Commit** — `git add receiver; git commit -m "feat(receiver): config"`

---

### Task 2: Сертификат и отпечаток

**Files:**
- Create: `receiver/internal/certs/certs.go`
- Test: `receiver/internal/certs/certs_test.go`

**Interfaces:**
- Produces:
  - `func Ensure(dir string) (tls.Certificate, string, error)` — при отсутствии `cert.pem`/`key.pem` создаёт самоподписанный ECDSA P-256 сертификат на 20 лет, CN = `PhotoSync`; возвращает сертификат и отпечаток.
  - `func Fingerprint(der []byte) string` — SHA-256 от DER, 64 символа hex в нижнем регистре.

- [ ] **Step 1: Тест**

```go
func TestEnsureIsStable(t *testing.T) {
    d := t.TempDir()
    _, fp1, err := Ensure(d); if err != nil { t.Fatal(err) }
    _, fp2, _ := Ensure(d)
    if fp1 != fp2 || len(fp1) != 64 { t.Fatalf("%s %s", fp1, fp2) }
}
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS** (`go test ./internal/certs/`)
- [ ] **Step 5: Commit** — `feat(receiver): self-signed cert`

---

### Task 3: Сопряжение и токены

**Files:**
- Create: `receiver/internal/pairing/pairing.go`
- Test: `receiver/internal/pairing/pairing_test.go`

**Interfaces:**
- Produces:
  - `type Store struct` (потокобезопасный), `func Open(path string, now func() time.Time) (*Store, error)` — `path` = `phones.json`
  - `func (s *Store) NewCode() string` — 8 символов base32 без `=`, живёт 10 минут; новый код отменяет прежний неиспользованный
  - `func (s *Store) Redeem(code, phoneName string) (token string, err error)` — код одноразовый; токен 32 случайных байта в base64url; в файле хранится только SHA-256 токена; ошибки `ErrBadCode`, `ErrExpired`
  - `func (s *Store) Valid(token string) bool`
  - `func (s *Store) Phones() []string`, `func (s *Store) RemoveAll() error`

- [ ] **Step 1: Тесты**

```go
func TestRedeemOnce(t *testing.T)        // Redeem(code) → токен, Valid(токен)==true; второй Redeem(code) → ErrBadCode
func TestCodeExpires(t *testing.T)       // now сдвинут на 10m+1s → ErrExpired
func TestTokenSurvivesReopen(t *testing.T) // Open тем же path → Valid(токен)==true; в файле нет токена открытым текстом
func TestRemoveAll(t *testing.T)         // после RemoveAll → Valid(токен)==false, Phones() пуст
func TestGarbageTokenInvalid(t *testing.T) // Valid("") и Valid("abc") == false
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(receiver): pairing codes and tokens`

---

### Task 4: Индекс принятых файлов

**Files:**
- Create: `receiver/internal/index/index.go`
- Test: `receiver/internal/index/index_test.go`

**Interfaces:**
- Produces:
  - `type Entry struct { Key string; SHA256 string; Path string }` — `Key` присылает телефон (`имя|размер|дата съёмки unix ms`), `Path` относительно папки фото
  - `func Open(path string) (*Index, error)` — читает `index.jsonl`, битую последнюю строку пропускает
  - `func (x *Index) HasKey(key string) bool`, `func (x *Index) HasHash(sha string) (Entry, bool)`
  - `func (x *Index) Add(e Entry) error` — дописывает строку в конец файла и fsync

- [ ] **Step 1: Тесты**

```go
func TestAddAndReopen(t *testing.T)      // Add → Open заново → HasKey и HasHash находят запись
func TestTruncatedLastLine(t *testing.T) // в конец файла дописан обрывок `{"Key":"x` → Open без ошибки, прежние записи на месте
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(receiver): received-files index`

---

### Task 5: Раскладка файла в папку

**Files:**
- Create: `receiver/internal/store/store.go`
- Test: `receiver/internal/store/store_test.go`

**Interfaces:**
- Produces:
  - `func SafeName(name string) string` — `filepath.Base` по `/` и `\`, убрать `<>:"|?*` и управляющие символы, обрезать точки/пробелы в конце, зарезервированные имена Windows (`CON`, `NUL`, `COM1`…) → префикс `_`, пустое → `file`; кириллицу не трогать
  - `func Place(photoDir, tmpPath, name string, taken time.Time) (rel string, err error)` — переносит в `photoDir\ГГГГ\SafeName(name)` (год по местному времени; `taken.IsZero()` → год текущей даты), при занятом имени добавляет ` (n)`; никогда не перезаписывает

- [ ] **Step 1: Тесты**

```go
func TestSafeName(t *testing.T) {
    cases := map[string]string{
        `..\..\Windows\evil.jpg`: "evil.jpg", "a/b/IMG_1.jpg": "IMG_1.jpg", "CON.jpg": "_CON.jpg",
        "Фото:1?.jpg": "Фото1.jpg", "": "file", "x.jpg. ": "x.jpg",
    }
    for in, want := range cases { if got := SafeName(in); got != want { t.Errorf("%q → %q, want %q", in, got, want) } }
}
func TestPlaceYearFolder(t *testing.T)  // taken 2023-07-01 → rel == `2023\IMG_1.jpg`, файл существует
func TestPlaceNameTaken(t *testing.T)   // второй файл с тем же именем → `2023\IMG_1 (1).jpg`, первый не изменён
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(receiver): safe placement by year`

---

### Task 6: Загрузки с докачкой

**Files:**
- Create: `receiver/internal/upload/upload.go`
- Test: `receiver/internal/upload/upload_test.go`

**Interfaces:**
- Consumes: `index.Index` (Task 4), `store.Place` (Task 5)
- Produces:
  - `type Meta struct { Key, Name, SHA256 string; Size int64; Taken int64 /* unix ms, 0 = нет */ }`
  - `type Manager struct`, `func New(photoDir string, idx *index.Index) *Manager`
  - `func (m *Manager) Begin(meta Meta) (id string, offset int64, exists bool, err error)` — `idx.HasHash` → `exists=true`; уже начатая загрузка с тем же SHA-256 → тот же id и размер `.part`; иначе новый id, offset 0. Состояние загрузки хранится рядом: `<id>.json` в `.photosync-tmp`, чтобы пережить перезапуск программы.
  - `func (m *Manager) Write(id string, offset int64, r io.Reader) (newOffset int64, done *Result, err error)` — `offset` должен совпасть с текущим размером, иначе `ErrOffset`; когда размер достиг `Size`: проверка SHA-256 → несовпадение: удалить `.part`, `ErrHashMismatch`; совпадение: если `HasHash` (успел прийти дубль) → `Result{Duplicate:true}`, иначе `store.Place` + `idx.Add`
  - `type Result struct { Path string; Duplicate bool }`
  - Ошибки: `ErrUnknownID`, `ErrOffset`, `ErrHashMismatch`, `ErrTooLarge` (данных больше, чем `Size`)

- [ ] **Step 1: Тесты**

```go
func TestFullUpload(t *testing.T)      // Begin → Write всё → Result.Path == `2024\a.jpg`, idx.HasHash == true
func TestResume(t *testing.T)          // Write половину; новый Manager на той же папке; Begin тем же meta → тот же id, offset == половина; дописать → успех
func TestHashMismatch(t *testing.T)    // содержимое не то → ErrHashMismatch, в `2024\` ничего нет, Begin снова даёт offset 0
func TestDuplicateByHash(t *testing.T) // второй Begin с тем же SHA-256, другим именем → exists == true
func TestWrongOffset(t *testing.T)     // Write с offset != текущему → ErrOffset
func TestTooMuchData(t *testing.T)     // данных больше Size → ErrTooLarge, файл не размещён
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(receiver): resumable uploads`

---

### Task 7: HTTP API и протокол

**Files:**
- Create: `receiver/internal/api/api.go`, `docs/protocol.md`
- Test: `receiver/internal/api/api_test.go`

**Interfaces:**
- Consumes: `pairing.Store` (Task 3), `index.Index` (Task 4), `upload.Manager` (Task 6)
- Produces: `func Handler(pc string, ps *pairing.Store, idx *index.Index, up *upload.Manager, photoDir func() string) http.Handler`

Протокол (JSON, авторизация `Authorization: Bearer <токен>` везде, кроме `/v1/pair`):

| Запрос | Тело | Ответ |
|---|---|---|
| `POST /v1/pair` | `{"code","phone"}` | 200 `{"token","pc"}`; 401 при плохом/просроченном коде |
| `GET /v1/info` | — | 200 `{"pc","version"}` |
| `POST /v1/check` | `{"keys":[...]}` (до 1000) | 200 `{"missing":[...]}` |
| `POST /v1/uploads` | `Meta` | 200 `{"id","offset"}` или `{"exists":true}` |
| `PUT /v1/uploads/{id}` | сырые байты, заголовок `Upload-Offset` | 200 `{"offset"}`; по завершении `{"done":true,"path","duplicate"}`; 409 `{"offset"}` при `ErrOffset`; 422 при `ErrHashMismatch`/`ErrTooLarge`; 404 при `ErrUnknownID` |

Общее: 401 без токена; 503 `{"error":"photo_dir_unavailable"}`, если `photoDir()` не существует (проверка на каждый запрос, чтобы отключённый диск вернулся без перезапуска). `docs/protocol.md` повторяет эту таблицу и формат QR (Task 8) — его читает план 2.

- [ ] **Step 1: Тесты через `httptest`**

```go
func TestNoTokenIs401(t *testing.T)       // /v1/info, /v1/check, /v1/uploads без токена и с чужим → 401, папка фото пуста
func TestPairThenInfo(t *testing.T)       // /v1/pair с кодом → токен → /v1/info 200
func TestCheckReturnsMissing(t *testing.T)// ключ из индекса не в missing, новый — в missing
func TestUploadFlow(t *testing.T)         // POST /v1/uploads → PUT двумя кусками → done:true, файл в `ГГГГ\`
func TestStaleOffsetIs409(t *testing.T)   // PUT с устаревшим Upload-Offset → 409 и актуальный offset
func TestPhotoDirGoneIs503(t *testing.T)  // photoDir() → несуществующий путь → 503; путь вернули → 200
```

- [ ] **Step 2: FAIL → Step 3: реализовать `api.go`, написать `docs/protocol.md` → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(receiver): HTTP API and protocol doc`

---

### Task 8: QR-код и страница сопряжения

**Files:**
- Create: `receiver/internal/pairpage/pairpage.go`
- Test: `receiver/internal/pairpage/pairpage_test.go`

**Interfaces:**
- Consumes: `pairing.Store.NewCode` (Task 3)
- Produces:
  - Структура содержимого QR, `V` = 1:
    ```go
    type Payload struct {
        V     int      `json:"v"`
        PC    string   `json:"pc"`
        Addrs []string `json:"a"`
        Port  int      `json:"p"`
        FP    string   `json:"fp"`
        Code  string   `json:"c"`
    }
    ```
  - `func LocalIPv4s() []string` — IPv4 активных интерфейсов, без loopback, link-local `169.254.*` и виртуальных адаптеров, у которых нет шлюза (если определить нельзя — оставить все частные адреса)
  - `func Handler(build func() Payload) http.Handler` — `GET /` HTML-страница по-русски: «Отсканируйте код в приложении Photo Sync на телефоне», QR (PNG из `go-qrcode`, содержимое — JSON `Payload`), подпись «Код действует 10 минут»; страница сама перезапрашивает новый код раз в 9 минут
  - `GET /payload.json` — тот же `Payload` в JSON (для проверочного скрипта Task 10)
  - Сервер этой страницы слушает только `127.0.0.1:PairPort`

- [ ] **Step 1: Тесты**

```go
func TestPayloadJSON(t *testing.T) // json.Marshal(Payload{...}) содержит ключи "v","pc","a","p","fp","c" и v == 1
func TestPageHasQR(t *testing.T)   // GET / → 200, text/html, содержит <img src="data:image/png;base64,
func TestPayloadRoute(t *testing.T) // GET /payload.json → 200, разбирается в Payload, Code не пустой
```

- [ ] **Step 2: FAIL → Step 3: реализовать → Step 4: PASS**
- [ ] **Step 5: Commit** — `feat(receiver): pairing QR page`

---

### Task 9: Объявление в сети (mDNS)

**Files:**
- Create: `receiver/internal/discovery/discovery.go`

**Interfaces:**
- Produces: `func Advertise(pc string, port int, fp string) (stop func(), err error)` — сервис `_photosync._tcp`, домен `local.`, имя экземпляра = `pc`, TXT `fp=<первые 16 символов отпечатка>`, `v=1`

- [ ] **Step 1: Реализовать `Advertise`**
- [ ] **Step 2: Проверка вручную**

Run: временный `main` вызывает `Advertise` и ждёт; на ПК: `dns-sd -B _photosync._tcp` (если есть Bonjour) или с Android-телефона в той же сети любое приложение-обозреватель mDNS.
Expected: виден сервис с именем ПК и TXT `fp=…`.

- [ ] **Step 3: Commit** — `feat(receiver): mDNS advertise`

---

### Task 10: Программа в трее, первый запуск, автозапуск, сборка

**Files:**
- Create: `receiver/cmd/photosync/main.go`, `receiver/internal/autostart/autostart.go`, `receiver/build.ps1`, `receiver/README.md`

**Interfaces:**
- Consumes: всё из Task 1–9
- Produces:
  - `func autostart.Enable(exePath string) error` / `func autostart.Disable() error` — значение `PhotoSync` в `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`
  - `photosync.exe` — без окна консоли (`-ldflags "-H windowsgui"`)

Поведение `main`:
1. Только один экземпляр (именованный mutex `Local\PhotoSync`); второй запуск открывает страницу QR и выходит.
2. `config.Load`; если `PhotoDir` пуст — диалог выбора папки («Выберите пустую папку для фото с телефона»); если папка не пуста — предупредить и попросить выбрать снова; `Save`; `autostart.Enable`.
3. `certs.Ensure` → HTTPS на `0.0.0.0:Port`; страница QR на `127.0.0.1:PairPort`; `discovery.Advertise`.
4. Трей: подсказка «Photo Sync — принято N файлов»; меню «Подключить телефон» (открыть `http://127.0.0.1:47834/` в браузере), «Открыть папку», «Отключить телефоны» (подтверждение → `RemoveAll`), «Выход».
5. Если порт занят — сообщение «Порт 47833 занят, Photo Sync уже запущен или порт занят другой программой» и выход.

- [ ] **Step 1: Реализовать `autostart` и `main`**
- [ ] **Step 2: `build.ps1`** — `$env:CGO_ENABLED=0; go build -ldflags "-H windowsgui -s -w" -o dist\photosync.exe .\cmd\photosync`
- [ ] **Step 3: Все тесты** — `go test ./...` → PASS; `go vet ./...` → без замечаний
- [ ] **Step 4: Проверка вручную на этом ПК**

1. Запустить `dist\photosync.exe` → выбрать пустую папку → иконка в трее, Windows спросила про брандмауэр.
2. «Подключить телефон» → в браузере QR.
3. Скрипт `receiver/scripts/smoke.ps1` (написать в этом шаге): берёт код со страницы через `GET http://127.0.0.1:47834/payload.json` (Task 8), делает `/v1/pair`, загружает тестовый JPEG двумя кусками, затем повторно тот же файл.
   Expected: файл в `<папка>\<год>\`, второй раз — `exists:true`; в папке один файл.
4. Перезагрузить ПК (или выйти и войти) → программа в трее сама.

- [ ] **Step 5: `README.md`** — как собрать, где данные, как сбросить сопряжение.
- [ ] **Step 6: Commit** — `feat(receiver): tray app, autostart, build`
