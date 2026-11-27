# Установка MuScriptor

## Что нужно

- Windows 10/11 x64 и REAPER 7.x.
- [ReaImGui](https://github.com/cfillion/reaimgui) — ставится через ReaPack:
  **Extensions → ReaPack → Browse packages**, найдите `ReaImGui` и установите.
  Без него MuScriptor покажет сообщение и не откроет окно.
- `ffmpeg.exe` в `PATH` — нужен для подготовки моно 16 кГц float WAV.
  Удобно: `winget install Gyan.FFmpeg`, затем перезапустить REAPER.
- Для соло-анализа (Basic Pitch / Transkun V2) — `uv`:
  `winget install astral-sh.uv` (или <https://docs.astral.sh/uv/>). Без `uv`
  сами анализаторы не установятся, но обычная транскрипция работает.
- Свободное место: модель Small ≈ 200 МБ, Medium ≈ 590 МБ, Large ≈ 2.55 ГБ;
  анализаторы вместе с окружением — сотни мегабайт. Модели и окружения лежат
  рядом со скриптом.

## Вариант 1. ReaPack (рекомендуется)

1. Установите ReaPack, если его ещё нет: <https://reapack.com>.
2. В REAPER: **Extensions → ReaPack → Import repositories…**
3. Вставьте URL репозитория:

   ```text
   https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml
   ```

4. **Extensions → ReaPack → Browse packages**, найдите **MuScriptor**
   (категория Transcription) и нажмите **Install**.
5. В Action List появится
   `Script: MuScriptor/Transcription/MuScriptor.lua`.

ReaPack копирует в `Scripts\MuScriptor\Transcription` файлы `MuScriptor.lua`,
`muscriptor_worker.exe` (~57 МБ), `muscriptor_bp.py`, `muscriptor_transkun.py`
и логотип. Модели и окружения анализаторов скачиваются из окна «Настройки» в
ту же папку.

Обновление: **ReaPack → Synchronize packages**. ReaPack заменяет только файлы
пакета, поэтому `*.gguf`, `MuScriptorTools`, `MuScriptor.ui.ini` и логи
остаются на месте.

Если MuScriptor уже стоял из setup-архива, сначала удалите старую копию
(`Uninstall-MuScriptor.cmd`), иначе в Actions будет два скрипта.

Подробности, обновление и диагностика: [REAPACK.md](REAPACK.md).

## Вариант 2. Setup-архив (офлайн)

1. Скачайте `MuScriptor-<версия>-setup.zip` со страницы **Releases**.
2. Распакуйте в любую папку (не в `Program Files`).
3. Запустите **`Install-MuScriptor.cmd`**.

Установщик:

- находит ресурсную папку REAPER (`%APPDATA%\REAPER` или портативную рядом с
  `reaper.exe`, либо `-ReaperPath`);
- проверяет SHA-256 всех файлов по `payload/manifest.json`;
- делает резервную копию заменяемых файлов в
  `Scripts\_MuScriptor-backup-ГГГГММДД-ЧЧММСС`;
- копирует скрипт, worker, Python-помощники, логотип и руководство;
- проверяет ReaImGui, ffmpeg и uv и подсказывает, чего не хватает;
- пишет `Scripts\MuScriptor.install.json` (версия и список файлов).

Модели, `MuScriptorTools`, логи и `MuScriptor.ui.ini` установщик **не
трогает** — они переживают обновление.

## Вариант 3. Онлайн-установка

Запустите **`Install-MuScriptor-Online.cmd`** (лежит в репозитории, не в
setup-архиве). Скрипт возьмёт последний релиз с GitHub, проверит
`SHA256SUMS.txt`, распакует во временную папку и запустит обычный установщик.

## Вариант 4. Вручную

Скопируйте в `%APPDATA%\REAPER\Scripts` (или в свою папку скриптов):

```text
MuScriptor.lua
muscriptor_worker.exe
muscriptor_bp.py
muscriptor_transkun.py
logo_muscriptor_final.png
MUSCRIPTOR_JOBS_RU.md        (руководство, необязательно)
```

`muscriptor_worker.exe` обязателен: без него скрипт не запустит
распознавание. Все файлы должны лежать в **одной** папке — скрипт ищет
worker, модели, логотип и `MuScriptorTools` рядом с собой.

## Портативный REAPER

Если REAPER портативный, укажите его папку явно:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\installer\install.ps1 `
  -Payload .\payload -ReaperPath "D:\REAPER-portable"
```

Установщик создаст `D:\REAPER-portable\Scripts`, если её ещё нет.

## Добавить скрипт в Actions

При установке через ReaPack действие создаётся автоматически, и этот раздел
нужен только для setup-архива и ручной установки.

1. В REAPER: **Actions → Show action list**.
2. **New action → Load ReaScript…**.
3. Выберите `MuScriptor.lua` в папке, куда установлены файлы
   (обычно `%APPDATA%\REAPER\Scripts\MuScriptor.lua`).
4. Назначьте горячую клавишу по желанию.

После первого запуска действие остаётся в списке Actions. При обновлении файла
перезапускать REAPER не обязательно — достаточно снова вызвать действие;
если окно было открыто, закройте его и запустите заново.

## Первый запуск

1. Выделите дорожку с аудио-айтемом (или фрагмент через time selection).
2. В главном окне откройте **Настройки**.
3. В таблице моделей нажмите **Скачать** у **Small** (для CPU) или **Medium**.
   Дождитесь окончания; статус сменится на «на диске».
4. Вернитесь в главное окно, выберите модель и устройство (обычно **Авто**).
5. Оставьте список инструментов пустым или выберите нужные группы.
6. Нажмите **Транскрибировать**.

Результат появится новыми дорожками под исходной. Если что-то пошло не так,
откройте **«Лог»** и скопируйте его кнопкой **«Копировать»**.

## Тихая установка

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\installer\install.ps1 `
  -Payload .\payload -ReaperPath "$env:APPDATA\REAPER" -NoBackup -Force -Quiet
```

Параметры:

| Параметр | Значение |
| --- | --- |
| `-ReaperPath` | Ресурсная папка REAPER. |
| `-InstallDir` | Куда копировать внутри `Scripts` (по умолчанию сама `Scripts`). |
| `-Payload` | Папка с файлами и `manifest.json`. |
| `-NoBackup` | Не делать резервную копию заменяемых файлов. |
| `-Force` | Продолжить при несовпадении хешей. |
| `-Quiet` | Меньше вывода. |

Код возврата: `0` — успех, `1` — ошибка.

## Обновление

- **ReaPack**: **Extensions → ReaPack → Synchronize packages**.
- **Setup-архив**: запустите новый setup-архив тем же способом. Установщик
  сравнит хеши, заменит только изменившиеся файлы и сохранит резервную копию.
  Модели, `MuScriptorTools` и настройки остаются на месте.

## Удаление

- **ReaPack**: **Extensions → ReaPack → Browse packages** → **MuScriptor** →
  **Uninstall**. ReaPack удаляет только файлы пакета; модели и
  `MuScriptorTools` могут остаться в папке — удалите её вручную, если они
  больше не нужны.
- **Setup-архив**: запустите **`Uninstall-MuScriptor.cmd`** или:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\installer\uninstall.ps1
```

По умолчанию установленные файлы **перемещаются** в
`Scripts\_MuScriptor-removed-ГГГГММДД-ЧЧММСС`, а модели, окружения анализаторов,
задачи, логи и `MuScriptor.ui.ini` остаются. Полная очистка:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\installer\uninstall.ps1 -PurgeData -Yes
```

`-PurgeData` удаляет `muscriptor-*.gguf`, `MuScriptorTools`, `MuScriptorJobs`,
логи и ini. Резервные копии `_MuScriptor-backup-*` не удаляются — их можно
удалить вручную.

## Антивирус и SmartScreen

Установщик — это `.cmd` + PowerShell, а не подписанный `.exe`, поэтому
SmartScreen обычно молчит. Сам `muscriptor_worker.exe` не подписан: если
антивирус его блокирует, добавьте папку скриптов в исключения или соберите
worker из исходников (см. `BUILD_WORKER.md`).

## Что установщик не делает

- Не устанавливает ReaImGui, ffmpeg и uv — только проверяет и подсказывает.
- Не добавляет скрипт в Actions за вас: это делается один раз вручную.
- Не скачивает модели и анализаторы: они ставятся из окна «Настройки».
- Не меняет настройки REAPER, `reaper-kb.ini` и другие скрипты.
