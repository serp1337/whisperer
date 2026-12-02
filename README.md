# Whisperer

Диктовка в любое приложение на macOS: зажали правый ⌘ — говорите — отпустили,
текст появляется там, где стоит курсор. Распознаёт OpenAI Whisper.

Аналог Spokenly / Superwhisper, живёт в строке меню, ~1000 строк Swift без единой
сторонней зависимости. Нужен свой ключ OpenAI — он хранится в связке ключей и в
репозитории его, разумеется, нет.

## Прежде чем ставить

Приложению нужен **Мониторинг ввода**, то есть технически оно видит каждое нажатие
клавиши, включая пароли. Это неизбежно для глобальной горячей клавиши, но означает,
что запускать такое из непроверенного источника не стоит — ни это, ни любое другое.

Поэтому оно распространяется исходниками, а не собранным бинарником: сборка занимает
один прогон скрипта. Логика клавиш находится в
[RightCommandMonitor.swift](Sources/Whisperer/Hotkey/RightCommandMonitor.swift),
а системный обработчик и его поток — в
[KeyboardEventTap.swift](Sources/Whisperer/Hotkey/KeyboardEventTap.swift).
Прочитайте их перед тем, как выдавать доступ. Разбор того, что и куда уходит, —
в [SECURITY.md](SECURITY.md).

Коротко: наружу идёт только аудио в OpenAI, больше никаких сетевых обращений в
приложении нет.

## Как работает жест

| Действие | Что происходит |
|---|---|
| Зажать правый ⌘ и говорить | Запись идёт, пока клавиша зажата. Отпустили — распознавание и вставка |
| Короткое нажатие правого ⌘ | Режим «без рук»: микрофон остаётся включён, следующее нажатие завершает |
| Escape во время «без рук» | Отмена, ничего не отправляется |
| Правый ⌘ + клавиша | Обычный шорткат — запись отменяется; исключение для Space описано ниже |
| Space во время удержания правого ⌘ | При включённой защите и после порога удержания игнорируется, запись продолжается |

Опция **«Защищать запись от случайного Space»** находится в настройках → «Поведение».
По умолчанию выключена, переключается без перезапуска; смена режима обработчика
ждёт отпускания правого ⌘ и перехваченного Space. Защита действует только при
успешно начатой записи с удержанием правого ⌘ дольше заданного порога (по умолчанию
0,35 с). Быстрый правый ⌘ + Space, левый ⌘ + Space и сочетания с дополнительными
модификаторами остаются обычными шорткатами. В режиме «без рук» защита не действует.

Левый ⌘ не трогается вообще: приложение различает клавиши по device-dependent
битам в `CGEventFlags`, а не по общему флагу `.maskCommand`.

## Space-protection validation

Hold duration uses keyboard event timestamps, so delayed event delivery does not
turn a quick shortcut into a held gesture.
The tap runs on a dedicated keyboard thread and is passive while protection is
off. Mode changes wait for the current Command/Space gesture to finish. Re-arming
a disabled tap preserves captured Space repeats; a fresh press recovers from a
missed Space release.

Start with `Sources/Whisperer/Hotkey/RightCommandMonitor.swift` and
`Sources/Whisperer/Hotkey/KeyboardEventTap.swift` for the implementation, and
`Tests/WhispererTests/RightCommandMonitorTests.swift` for regression cases.
Run `./test.sh`: the 30 tests cover synthetic event handling, preferences, mode
transitions, interruption recovery, and a real worker run loop while the main
thread waits. They do not install a system event tap, record audio, or call the
transcription API. Physical Spotlight behavior and permission recovery still
require manual validation.

1. Build with `./build.sh`, quit the running Whisperer from its menu, then launch
   `build/app.noindex/Whisperer.app`. Opening another copy while one is running only shows the
   existing copy's settings.
2. Enable **«Защищать запись от случайного Space»** under **«Поведение»**. Hold
   right ⌘ beyond the configured threshold, dictate, press Space, and release ⌘.
   Spotlight must stay closed and the entire take must be transcribed normally.
3. Check quick right ⌘ + Space immediately after launch, and left ⌘ + Space, still
   open Spotlight; right ⌘ + C
   and combinations with extra modifiers must retain their normal behavior.
4. Hold Space during a protected take, release ⌘ before Space, then release Space.
   There must be no Spotlight activation or stray repeated spaces; typing Space
   afterward must work normally.
5. Turn protection off and confirm the original right ⌘ + Space behavior returns.
   Turn it on again and relaunch to confirm the setting persists.

## Recording HUD regression test

Run `./test-overlay.sh` from a logged-in macOS GUI session. It compiles the actual
`OverlayWindow.swift` with an offscreen panel and no recorder, event tap, or API
client. Six scenarios cover restarting before/during idle fades, an error fade,
normal hiding, and recovery when WindowServer pins the panel to an inactive Space.
Overlap cases wait for an observed in-flight fade and fail if they miss it, so no
manual attempt to reproduce the timing is needed. The Space scenario uses private
WindowServer calls and needs a second desktop Space; without one it is reported as
skipped, not passed.

To check that the test detects the original bug, pass an earlier source file as
its only argument: `./test-overlay.sh /path/to/old/OverlayWindow.swift`.
The race regression should fail on the old implementation. This harness is separate
from `./test.sh`; neither proves every full-screen, Spaces, or multi-display case.

## Установка

Нужны macOS 14+ и Command Line Tools (`xcode-select --install`). Xcode не нужен.

Один раз — сертификат для подписи, он локальный и в репозиторий не попадает:

```bash
./tools/make-signing-cert.sh
```

Затем сборка:

```bash
./build.sh && cp -R build/app.noindex/Whisperer.app /Applications/ && open /Applications/Whisperer.app
```

`build.sh` компилирует через SPM, собирает бандл вручную и подписывает. Без
сертификата тоже соберётся, но подпись будет ad-hoc — тогда выданные доступы будут
слетать после каждой пересборки (почему — ниже).

Ключ OpenAI вводится в самом приложении при первом запуске.

### Зачем отдельный сертификат

Без него подпись получается ad-hoc, и designated requirement выглядит так:

```
designated => cdhash H"5a8397eb…"
```

TCC пинит выданные доступы именно к этому хешу, а хеш меняется при **каждой**
пересборке. Симптом получается коварный: галочка в Системных настройках на месте,
приложение утверждает, что доступа нет, а горячая клавиша срабатывает только когда
приложение в фокусе — event tap без реального Input Monitoring видит лишь события,
адресованные ему самому.

С сертификатом requirement привязан к сертификату, а не к сборке:

```
designated => identifier "com.serp1337.whisperer" and certificate root = H"ca7b55fd…"
```

Gatekeeper такой сертификат не доверяет (`CSSMERR_TP_NOT_TRUSTED`) — и не нужно,
TCC проверяет только совпадение requirement.

При первом запуске нужно выдать **три** разрешения — их легко перепутать, потому
что два из них выглядят похоже:

| Разрешение | Зачем | Что будет без него |
|---|---|---|
| Микрофон | записывать голос | запись не стартует |
| **Мониторинг ввода** | замечать нажатие правого ⌘ | tap ставится, но события не приходят |
| **Универсальный доступ** | перехватывать Space и вставлять текст | защита Space недоступна; монитор возвращается к пассивному режиму, текст можно вставить из буфера |

Все три — в Системных настройках → Конфиденциальность и безопасность.
Приложение подхватывает их без перезапуска и показывает статус в «Настройках…».
После выдачи Мониторинга ввода macOS сама перезапускает приложение — это нормально.

Если приложение раньше собиралось ad-hoc, в TCC остались записи со старым
requirement — они не совпадут с новой подписью, и доступ будет отклоняться молча.
Вычистить один раз:

```bash
tccutil reset Accessibility com.serp1337.whisperer && tccutil reset ListenEvent com.serp1337.whisperer
```

Затем в «Настройках…» вставьте OpenAI API-ключ — он ляжет в Keychain, не в
`UserDefaults` и не в файл.

## Если что-то не так

Приложение живёт в строке меню и при обычном запуске не показывает окон — это не
признак того, что оно упало. Клик по нему в Finder открывает настройки, даже если
экземпляр уже запущен.

Что происходит на самом деле, видно в логах:

```bash
log show --predicate 'subsystem == "com.serp1337.whisperer"' --last 10m --info --style compact
```

Полный удачный цикл выглядит так:

```
event tap installed: true
launched from /Applications/Whisperer.app accessibility=true inputMonitoring=true apiKey=true
recording started
take finished: 1.57s
transcript delivered: 42 chars, pasted
```

`delivered … copiedOnly` вместо `pasted` означает, что не выдан универсальный
доступ: текст лежит в буфере, вставьте его вручную.

Смотреть в реальном времени — `log stream` вместо `log show`.

## История диктовок

Всё распознанное складывается в локальную историю — «История диктовок…» в меню
строки состояния или ⌘Y. Там поиск по тексту и по приложению, копирование, вставка
в активное окно, удаление отдельных записей и очистка целиком.

Хранится в `~/Library/Application Support/Whisperer/history.dat`, зашифровано
AES-GCM ключом из связки ключей — файл сам по себе бесполезен для другого процесса.
Наружу история не отправляется. Отключается в настройках, там же — сколько записей
держать (по умолчанию 500).

## Настройки

- **Модель** — `whisper-1` по умолчанию; `gpt-4o-mini-transcribe` заметно точнее
  на русском и стоит дешевле, `gpt-4o-transcribe` — максимум качества.
- **Язык** — автоопределение или явный код. Явный язык убирает случаи, когда
  Whisper внезапно решает, что вы говорите по-украински.
- **Подсказка модели** — имена, термины, принятое написание. Это тот же
  `prompt`, что и в API: сюда стоит вписать жаргон, который модель коверкает.
- **Результат** — вставлять в активное окно или только класть в буфер.
- **Возвращать прежний буфер** — вставка идёт через ⌘V, поэтому буфер на секунду
  занимается текстом; по умолчанию прежнее содержимое возвращается обратно.
- **Порог удержания** — граница между «зажал» и «тапнул», по умолчанию 0,35 с.
- **Защищать запись от случайного Space** — блокировать Spotlight и сохранять
  запись при случайном Space после порога удержания; по умолчанию выключено.

## Как устроено

```
Sources/Whisperer/
├── main.swift                      точка входа, NSApplication
├── AppDelegate.swift               сборка зависимостей, ожидание доступов
├── DictationController.swift       конечный автомат: idle → recording → transcribing
├── Hotkey/RightCommandMonitor      жест правого ⌘ и защита Space
├── Hotkey/KeyboardEventTap         CGEventTap и отдельный поток клавиатуры
├── Audio/AudioRecorder             AVAudioEngine → 16 кГц моно WAV
├── Transcription/WhisperClient     multipart-загрузка в /v1/audio/transcriptions
├── Output/TextInjector             буфер обмена + синтетический ⌘V
├── Settings/                       UserDefaults, Keychain, автозапуск
└── UI/                             строка меню, HUD с уровнем сигнала, окно настроек
```

Несколько решений, которые не очевидны из кода:

**Запись сразу в 16 кГц моно.** Whisper всё равно ресемплит вход в 16 кГц, так
что писать 48 кГц стерео означает гонять втрое больше байтов по сети. Минута
речи — около 2 МБ, лимит API в 25 МБ упирается примерно в 13 минут.

**Вставка, а не эмуляция набора.** Синтезировать сотни `keyDown` — медленно и
ломается на не-латинице и автодополнении. Вставка — одно событие. Синтетический
⌘V отправляется из `CGEventSource(stateID: .privateState)`, чтобы реально
зажатый модификатор не превратил его в ⌘⇧V.

**Режим event tap.** При выключенной защите используется пассивный `.listenOnly`,
при включённой — `.defaultTap`, который может подавлять Space. Обработчик работает
в отдельном потоке, не ожидающем главный поток и запуск микрофона. Вместе с
перехваченным нажатием подавляются повторы и отпускание, даже если ⌘ уже отпущен.
Смена режима ждёт завершения жеста. При отключении tap системой монитор
перевключает его, сохраняя состояние перехваченного Space. Новое нажатие без
признака повтора сбрасывает это состояние, если предыдущее отпускание было потеряно.
Если активный tap создать не удалось, остаётся пассивный монитор, а настройки
показывают сообщение о недоступной защите.

**Полинг доступа вместо перезапуска.** macOS выдаёт Accessibility без
перезапуска процесса, но `CGEvent.tapCreate` до этого возвращает `nil` — поэтому
`AppDelegate` раз в секунду пробует снова, пока не получится.

## Стоимость

`whisper-1` — $0.006 за минуту аудио. Час диктовки в день ≈ $11 в месяц.
`gpt-4o-mini-transcribe` примерно вдвое дешевле.

## Известные ограничения

- Приложение не нотаризовано, поэтому на чужой машине Gatekeeper потребует
  «Открыть всё равно» при первом запуске.
- Нет локального режима — всё уходит в OpenAI. Для офлайна сюда просится
  whisper.cpp, интерфейс `WhisperClient` для этого достаточно узкий.
- Автозапуск требует, чтобы приложение лежало в `/Applications`.
