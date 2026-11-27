# Сборка `muscriptor_worker.exe`

Скрипт `MuScriptor.lua` не содержит модели: распознавание выполняет отдельный
worker на базе [DamRsn/muscriptor.cpp](https://github.com/DamRsn/muscriptor.cpp).
В setup-архив уже входит собранный worker; этот документ — для тех, кто хочет
пересобрать его самому (например, с Vulkan под свою GPU).

## Требования

- Windows x64, Visual Studio 2022 Build Tools с C++23 (`std::expected`).
- CMake ≥ 3.24, Ninja, Git.
- Для Vulkan: Vulkan SDK (заголовки, loader, `glslc`).
- Интернет при первой конфигурации: upstream CMake скачивает ggml через
  `FetchContent` (пин `b01bbb837ebb3a211e133566324fa7631ee723de` в upstream).

## Пин upstream

Релизы собираются против конкретного коммита:

```text
8589219cc3b584bce970f95aec2ec4a04e53b280
```

Клонируйте его в `cpp-research/muscriptor.cpp` (папка в `.gitignore`):

```powershell
git clone https://github.com/DamRsn/muscriptor.cpp cpp-research/muscriptor.cpp
git -C cpp-research/muscriptor.cpp checkout 8589219cc3b584bce970f95aec2ec4a04e53b280
```

Либо передайте путь через `-DMUSCRIPTOR_SOURCE_DIR=<путь>`.

## CPU-сборка

Из «x64 Native Tools Command Prompt for VS 2022»:

```powershell
cmake -S worker -B build -G Ninja -DCMAKE_BUILD_TYPE=Release `
  -DMUSCRIPTOR_VULKAN=OFF -DMUSCRIPTOR_NATIVE=OFF -DMUSCRIPTOR_CPU_VARIANTS=ON
cmake --build build --parallel
```

`-DMUSCRIPTOR_NATIVE=OFF` и `-DMUSCRIPTOR_CPU_VARIANTS=ON` дают бинарник,
который не падает на чужих CPU без AVX2: ggml выбирает вариант на старте.

Результат: `build\muscriptor_worker.exe`.

## CPU + Vulkan

```powershell
$env:VULKAN_SDK = 'C:\VulkanSDK\1.3.x.x'
cmake -S worker -B build-vulkan -G Ninja -DCMAKE_BUILD_TYPE=Release `
  -DMUSCRIPTOR_VULKAN=ON -DMUSCRIPTOR_NATIVE=OFF -DMUSCRIPTOR_CPU_VARIANTS=ON
cmake --build build-vulkan --parallel
```

Проверка:

```powershell
.\build-vulkan\muscriptor_worker.exe --list-devices
```

Вывод — TSV: индекс, backend (`Vulkan`/`CPU`), имя, integrated, VRAM.
Скрипт читает именно этот список; GPU без рабочего Vulkan-бэкенда в нём не
появится.

## Проверка вручную

Нужен WAV: RIFF, mono, 16000 Гц, IEEE float32. Можно подготовить ffmpeg:

```powershell
ffmpeg -i input.mp3 -ac 1 -ar 16000 -c:a pcm_f32le input.wav
.\build\muscriptor_worker.exe --audio input.wav `
  --model muscriptor-small-f16.gguf --job-dir job-test `
  --device auto --threads 4
```

После завершения в `job-test` появятся `notes.tsv`, `progress.tsv`,
`state.tsv`. Модель (`*.gguf` формата v1) скачивается из окна «Настройки»
MuScriptor или с `DamRsn/muscriptor-gguf`.

## GitHub Actions

`.github/workflows/release.yml` собирает worker на `windows-latest` при пуше
тега `v*`:

1. клонирует upstream на пин;
2. конфигурирует CMake (Vulkan, если в образе есть Vulkan SDK; иначе CPU);
3. собирает `muscriptor_worker.exe`;
4. запускает `tools/make-release.ps1`;
5. прикладывает `MuScriptor-<версия>-setup.zip` и `SHA256SUMS.txt` к релизу.

Локально тот же ZIP собирается командой:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-release.ps1 `
  -WorkerExe .\build\muscriptor_worker.exe
```

## Ограничения

- Worker не является real-time компонентом и держит аудио, ноты и веса в
  памяти.
- `--device` — индекс процесса, а не глобальный; одинаковые имена GPU требуют
  `vulkan:N`.
- Пауза/продолжение реализованы в worker (`pause.flag`, `state.tsv`), но в
  текущем GUI MuScriptor кнопок паузы нет: используется только отмена.
- Формат входа строгий: PCM16, stereo, 44.1/48 кГц и не-float WAV отклоняются.
  Именно поэтому скрипт всегда конвертирует через ffmpeg.
