<p align="center">
  <img src="logo_muscriptor_final.png" width="460" alt="MuScriptor">
</p>

<h1 align="center">MuScriptor для REAPER</h1>

<p align="center">
  Распознавание аудио в MIDI моделью MuScriptor прямо из REAPER:
  отдельная дорожка на каждый инструмент, C++ worker, Vulkan или CPU.
</p>

---

**MuScriptor** — это ReaScript с окном на ReaImGui и отдельным worker-процессом
на базе [DamRsn/muscriptor.cpp](https://github.com/DamRsn/muscriptor.cpp).
Вы выделяете аудио-айтем, выбираете инструменты (или оставляете
автоопределение) — скрипт конвертирует аудио, запускает модель и импортирует
результат новыми дорожками под исходной. Исходное аудио не изменяется.

Проект разработан и проверен на Windows 11, REAPER 7.x и AMD RX 6700 XT
(Vulkan); CPU-режим работает без GPU.

## Возможности

- **Одна дорожка на инструмент** — имена, порядок по первому вступлению,
  барабаны последними, program change в каждом MIDI. Один Ctrl+Z отменяет
  весь импорт.
- **35 групп инструментов** — клавишные, ударные, гитары и бас, струнные,
  медные, саксофоны, деревянные, синтезатор, вокал. Сворачиваемые категории,
  регулируемая высота списка, пустой выбор = авто.
- **C++ worker + ggml** — модели GGUF v1: Small (≈200 МБ), Medium (≈590 МБ),
  Large (≈2.55 ГБ). Загрузка из окна «Настройки» с докачкой.
- **Vulkan или CPU** — авто-выбор, явный CPU или конкретная GPU из списка
  worker.
- **Соло-анализ** — Basic Pitch задаёт velocity, Transkun V2 переносит
  velocity, педаль CC64/CC67 и микротайминг клавишных; для ударных velocity
  можно взять из динамики аудио.
- **Аккуратный импорт** — позиция и длина как у выделения, бас на октаву выше
  (отключается), преролл и фильтр тишины.
- **Оформление** — светлая/тёмная тема и цвет кнопок; кнопка «Копировать» в
  окне лога.
- **Установщик с бэкапом** — проверка SHA-256, резервная копия заменяемых
  файлов, модели и настройки переживают обновление.

## Требования

| Компонент | Обязательно | Примечание |
| --- | --- | --- |
| Windows 10/11 x64 | да | worker — Windows-бинарник |
| REAPER 7.x | да | x64 |
| [ReaImGui](https://github.com/cfillion/reaimgui) | да | ставится через ReaPack |
| `ffmpeg.exe` в PATH | да | `winget install Gyan.FFmpeg` |
| `uv` | нет | для Basic Pitch / Transkun V2 |
| Vulkan-драйвер | нет | для GPU-режима; нужна сборка worker с Vulkan |

Модели и окружения анализаторов занимают место рядом со скриптом: от ~200 МБ
(Small) до ~3.5 ГБ (Large + анализаторы).

## Установка

MuScriptor ставится двумя способами; результат одинаковый.

### ReaPack (рекомендуется)

Скрипт и worker распространяются как ReaPack-репозиторий:

1. **Extensions → ReaPack → Import repositories…**
2. Вставьте
   `https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml`.
3. **Browse packages** → **MuScriptor** → **Install**.
4. В Actions появится `Script: MuScriptor/Transcription/MuScriptor.lua`.

ReaPack скачает worker (~57 МБ) и будет обновлять пакет. Модели и окружения
анализаторов ставятся из окна «Настройки» в папку
`Scripts\MuScriptor\Transcription` — рядом со скриптом.

### Setup-архив (офлайн)

1. Скачайте `MuScriptor-<версия>-setup.zip` со страницы
   [Releases](https://github.com/JacobShigaru/MuScriptor-REAPER/releases/latest).
2. Распакуйте в любую папку и запустите **`Install-MuScriptor.cmd`**.
3. В REAPER: **Actions → Show action list → New action → Load ReaScript…** и
   выберите `MuScriptor.lua`.
4. Откройте **Настройки** и скачайте модель (Small достаточно для CPU).

Подробно: [docs/INSTALL_RU.md](docs/INSTALL_RU.md) и
[docs/REAPACK.md](docs/REAPACK.md). Онлайн-установка без скачивания архива:
`Install-MuScriptor-Online.cmd`.

## Первый запуск

1. Выделите дорожку с аудио-айтемом (или фрагмент через time selection).
2. Выберите модель и устройство в главном окне.
3. Выберите инструменты или оставьте пусто.
4. Нажмите **Транскрибировать** и дождитесь импорта.

Результат — новые дорожки под исходной. Если что-то не так, откройте «Лог» и
скопируйте его кнопкой «Копировать».

## Как это работает

```text
REAPER (MuScriptor.lua, ReaImGui)
        │  выделение, настройки
        ▼
ffmpeg → input.wav (mono 16 kHz float32)
        │
        ▼
muscriptor_worker.exe  ──►  notes.tsv, progress.tsv, state.tsv
        │  ggml + GGUF v1 (Vulkan/CPU)
        ▼
Lua: группировка по инструментам → tracks/NN-*.mid → новые дорожки REAPER
```

Скрипт не содержит модели и не делает инференс в потоке REAPER: worker
работает отдельным процессом, а GUI опрашивает `progress.tsv`. Модели, worker
и Python-окружения анализаторов лежат рядом со скриптом; задачи — в
`REAPER/MuScriptorJobs`.

## Структура репозитория

```text
MuScriptor.lua              главный ReaScript
muscriptor_bp.py            Basic Pitch → TSV (velocity)
muscriptor_transkun.py      Transkun V2 → TSV (velocity/педаль/тайминг)
logo_muscriptor_final.png   логотип окна
index.xml                   ReaPack-репозиторий (генерируется при публикации)
installer/                  install.ps1, uninstall.ps1, common.ps1
Install-MuScriptor.cmd      установка в один клик
worker/                     исходники muscriptor_worker (CMake+C++23)
tools/                      make-release.ps1, make-reapack.ps1, check.ps1, publish.ps1
docs/                       установка, ReaPack, руководство, сборка, диагностика
.github/workflows/          CI и release
```

## Сборка worker

Worker не входит в git (≈57 МБ) — он собирается из `worker/` против
зафиксированного коммита upstream и попадает в setup-архив. Инструкции:
[docs/BUILD_WORKER.md](docs/BUILD_WORKER.md).

```powershell
git clone https://github.com/DamRsn/muscriptor.cpp cpp-research/muscriptor.cpp
git -C cpp-research/muscriptor.cpp checkout 8589219cc3b584bce970f95aec2ec4a04e53b280
cmake -S worker -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DMUSCRIPTOR_VULKAN=OFF
cmake --build build --parallel
```

## Документация

- [Установка](docs/INSTALL_RU.md)
- [ReaPack-репозиторий](docs/REAPACK.md)
- [Руководство пользователя](docs/USER_GUIDE_RU.md)
- [Сборка worker](docs/BUILD_WORKER.md)
- [Диагностика](docs/TROUBLESHOOTING.md)
- [Публикация релиза](docs/PUBLISHING.md)

## Лицензия и благодарности

Код MuScriptor (Lua, установщик, обвязка worker) распространяется по лицензии
**MIT** — см. [LICENSE](LICENSE). Модели и upstream-библиотеки имеют своих
авторов и свои лицензии, см. [NOTICE](NOTICE).

- [DamRsn/muscriptor.cpp](https://github.com/DamRsn/muscriptor.cpp) и
  `DamRsn/muscriptor-gguf` — модель и C++ API, MIT © Damien Ronssin.
- [ggml](https://github.com/ggml-org/ggml) — тензорная библиотека, MIT.
- [ReaImGui](https://github.com/cfillion/reaimgui) — GUI для REAPER,
  LGPL-3.0, не входит в поставку.
- Basic Pitch и Transkun V2 устанавливаются по желанию пользователя из PyPI и
  сохраняют свои лицензии.

---

## English quick start

MuScriptor is a REAPER ReaScript that transcribes audio to MIDI with the
MuScriptor model and creates one track per detected instrument. Windows x64,
REAPER 7, ReaImGui and ffmpeg are required.

Install through ReaPack: **Extensions → ReaPack → Import repositories…** and add
`https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml`, then
install the **MuScriptor** package. Alternatively download the setup ZIP from
[Releases](https://github.com/JacobShigaru/MuScriptor-REAPER/releases/latest)
and run `Install-MuScriptor.cmd`. Load `MuScriptor.lua` through the Actions
window, download a model in Settings, select an audio item and press Transcribe.
Optional Basic Pitch/Transkun refinement needs `uv`. Built with
[muscriptor.cpp](https://github.com/DamRsn/muscriptor.cpp) and ggml.
