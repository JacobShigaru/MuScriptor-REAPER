# MuScriptor как ReaPack-репозиторий

Репозиторий MuScriptor можно подключить в [ReaPack](https://reapack.com) — так
скрипт, worker и Python-помощники устанавливаются и обновляются штатным
менеджером пакетов REAPER.

URL репозитория:

```text
https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml
```

Файл `index.xml` лежит в корне репозитория и указывает на неизменяемые файлы
тега `v<версия>`, поэтому опубликованная версия не ломается при новых коммитах.

## Установка

1. Установите ReaPack, если его ещё нет.
2. В REAPER: **Extensions → ReaPack → Import repositories…**
3. Вставьте URL выше и подтвердите.
4. **Extensions → ReaPack → Browse packages**.
5. Найдите **MuScriptor** (категория **Transcription**) и нажмите **Install**.

ReaPack скачает файлы пакета, включая `muscriptor_worker.exe` (~57 МБ), и
зарегистрирует действие `Script: MuScriptor/Transcription/MuScriptor.lua`.

## Куда ставятся файлы

ReaPack использует имя репозитория и категорию как папки:

```text
%APPDATA%\REAPER\Scripts\MuScriptor\Transcription\
    MuScriptor.lua
    muscriptor_worker.exe
    muscriptor_bp.py
    muscriptor_transkun.py
    logo_muscriptor_final.png
    MuScriptor.ui.ini              (появляется после первого запуска)
    MuScriptor.log                 (появляется после первого запуска)
    muscriptor-small-f16.gguf      (скачивается из «Настроек»)
    MuScriptorTools\               (окружения Basic Pitch / Transkun)
```

Скрипт ищет worker, логотип, модели и `MuScriptorTools` рядом с собой, поэтому
все файлы должны оставаться в одной папке. Не переименовывайте и не
перемещайте их по отдельности.

Имя репозитория по умолчанию — `MuScriptor` (оно задано в `index.xml`). Если
переименовать репозиторий при импорте, папка установки изменится, но скрипт
всё равно найдёт свои файлы рядом с собой.

## Первый запуск

1. Запустите действие `Script: MuScriptor/Transcription/MuScriptor.lua`.
2. Откройте **Настройки** и скачайте модель: **Small** достаточно для CPU,
   **Medium**/**Large** — точнее, но тяжелее.
3. Вернитесь в главное окно, выберите модель и устройство.
4. Выделите аудио-айтем и нажмите **Транскрибировать**.

Модели и анализаторы скачиваются в папку пакета, а не в отдельный кэш. ReaPack
удаляет только установленные им файлы, поэтому `*.gguf` и `MuScriptorTools`
могут остаться в папке — удалите её вручную, если они не нужны.

## Обновление

**Extensions → ReaPack → Synchronize packages** (или **Browse packages** →
**Update**).

ReaPack заменяет только файлы, которые сам установил. `*.gguf`,
`MuScriptorTools`, `MuScriptor.ui.ini`, логи и папка `MuScriptorJobs` в
ресурсной папке REAPER остаются на месте.

Если новая версия меняет worker, ReaPack скачает его заново (~57 МБ). Во время
обновления закройте окно MuScriptor и дождитесь окончания распознавания.

## Удаление

**Extensions → ReaPack → Browse packages** → **MuScriptor** → **Uninstall**.

Скачанные модели и окружения анализаторов могут остаться в
`Scripts\MuScriptor\Transcription`. Если MuScriptor больше не нужен, удалите эту
папку целиком.

## Если MuScriptor уже стоял из setup-архива

ReaPack ставит файлы в подпапку, а установщик — прямо в `Scripts`. Две копии
будут работать независимо и создадут два действия в Actions. Выберите один
способ:

- перед подключением ReaPack удалите старую копию через
  `Uninstall-MuScriptor.cmd` (модели и настройки сохранятся, но новой копии
  придётся скачать модель заново);
- либо оставьте установщик и не подключайте ReaPack.

## Если пакет не появляется

- ReaPack показывает пакет только на Windows x64: все файлы помечены
  `platform="win64"`. На macOS/Linux пакет не предназначен.
- Проверьте, что URL открывается в браузере и отдаёт XML, а не HTML.
- **Import repositories** можно повторить: ReaPack обновит индекс.
- Если скачивание worker обрывается, повторите **Synchronize packages**;
  ReaPack докачивает файлы.
- Для диагностики: **Extensions → ReaPack → Manage repositories** (список
  репозиториев), затем **Browse packages** → правый клик по MuScriptor →
  **Package history**.

## Для сопровождающего репозитория

`index.xml` генерируется скриптом `tools\make-reapack.ps1` из `VERSION`,
`CHANGELOG.md` и списка файлов:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-reapack.ps1
```

Правила:

- версия в `index.xml` = `VERSION`, тег = `v<версия>`;
- `MuScriptor.lua` и Python-помощники берутся с raw-URL тега;
- `muscriptor_worker.exe` берётся из release-ассета
  `releases/download/v<версия>/muscriptor_worker.exe`;
- Worker не хранится в git: release-workflow собирает его и прикладывает к
  релизу; `tools\make-release.ps1` кладёт копию в `dist\muscriptor_worker.exe`;
- `tools\check.ps1` проверяет индекс, а `tools\test-reapack.ps1` имитирует
  установку ReaPack во временный профиль REAPER.

Порядок публикации новой версии — в [PUBLISHING.md](PUBLISHING.md).
