# Публикация на GitHub

Репозиторий уже подготовлен: исходники, установщик, CI и release-workflow.
Осталось создать пустой репозиторий на GitHub и запушить.

Адрес по умолчанию: `https://github.com/JacobShigaru/MuScriptor-REAPER`.
Если нужен другой аккаунт/имя — замените `JacobShigaru/MuScriptor-REAPER` в
`README.md`, `docs/INSTALL_RU.md`, `installer/install-online.ps1`,
`tools/publish.ps1` и в бейджах, если они есть.

## 1. Создайте пустой репозиторий

На GitHub: **New repository** → имя `MuScriptor-REAPER` → **Public** → без
README, .gitignore и license (они уже есть).

Или через `gh`:

```powershell
gh repo create JacobShigaru/MuScriptor-REAPER --public --source . --remote origin
```

## 2. Настройте git и сделайте первый коммит

```powershell
git config --global user.name  "Ваше Имя"
git config --global user.email "you@example.com"

cd MuScriptor-REAPER
git add .
git commit -m "MuScriptor 1.0.0"
git tag -a v1.0.0 -m "MuScriptor 1.0.0"
git push -u origin main --tags
```

Если индекс ещё не сгенерирован, выполните `tools\make-reapack.ps1` перед
`git add` — иначе ReaPack-ссылка останется пустой.

Папка уже инициализирована (`git init -b main`) и remote `origin` уже
настроен на `JacobShigaru/MuScriptor-REAPER`. Если вы скопировали папку без
`.git`, выполните `git init -b main` и `git remote add origin ...` один раз.

То же самое делает `tools\publish.ps1` (без `-Push` — только локально):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\publish.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tools\publish.ps1 -Push
```

Перед коммитом `publish.ps1` перегенерирует `index.xml`
(`tools\make-reapack.ps1`) для ReaPack и включит его в тот же коммит.

## 3. Что публикует тег

Пуш тега `v*` запускает `.github/workflows/release.yml`:

1. Клонирует upstream `muscriptor.cpp` на пин
   `8589219cc3b584bce970f95aec2ec4a04e53b280`.
2. Ставит Vulkan SDK (best-effort, `choco install vulkan-sdk`) и собирает
   `muscriptor_worker.exe`: `clang-cl` с вариантами CPU, при неудаче — MSVC без
   вариантов, в крайнем случае — CPU-only без Vulkan.
3. Собирает setup-архив `tools\make-release.ps1`.
4. Проверяет ReaPack-пакет `tools\test-reapack.ps1` (URL, версия, layout, хеш
   worker).
5. Создаёт GitHub Release и прикладывает:
   - `MuScriptor-<версия>-setup.zip`
   - `muscriptor_worker.exe` (ассет для ReaPack-пакета, ~57 МБ)
   - `SHA256SUMS.txt`

Проверьте вкладку **Actions**, что сборка зелёная. Если Vulkan SDK поставить не
удалось, workflow соберёт CPU-only worker — это нормально, GPU-пользователи
могут собрать сами (`docs/BUILD_WORKER.md`).

После релиза URL
`https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml`
должен открываться и ссылаться на `v<версия>`. Именно его пользователи
добавляют в **ReaPack → Import repositories**; подробности —
[docs/REAPACK.md](REAPACK.md).

## 4. Локальный релиз без GitHub Actions

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-release.ps1 `
  -WorkerExe .\build\muscriptor_worker.exe
```

Появится `dist\MuScriptor-<версия>-setup.zip`, `dist\muscriptor_worker.exe`
и `dist\SHA256SUMS.txt`. Загрузите все три файла вручную в
**Releases → Draft a new release**, тег `v1.0.0`. Имя ассета worker должно быть
ровно `muscriptor_worker.exe` — на него ссылается `index.xml`.

## 5. Настройки репозитория

- **Description**: `MuScriptor audio-to-MIDI transcriber for REAPER: one track per instrument, optional Basic Pitch/Transkun refinement.`
- **Topics**: `reaper`, `reapack`, `reascript`, `midi`, `audio-to-midi`, `music-transcription`, `muscriptor`, `vulkan`, `ggml`.
- **Releases**: включите `Automatically delete old workflow runs` по желанию.
- **Pages**: не нужны.
- **Discussions/Issues**: включите Issues; шаблон issue не обязателен.

## 6. Подпись и SmartScreen

`Install-MuScriptor.cmd` — обычный командный файл, а `muscriptor_worker.exe`
не подписан. Если планируется массовая раздача, имеет смысл:

- подписать `muscriptor_worker.exe` код-сертификатом (EV/OV) и
  `Install-MuScriptor.cmd` не требуется;
- либо собирать установщик в Inno Setup/NSIS и подписывать его.

Сейчас репозиторий сознательно использует прозрачный ZIP + PowerShell: его
легко проверить, и он не требует установки сторонних утилит.

## 7. Обновление версии

1. Измените `VERSION` (`1.0.1`).
2. Добавьте запись в `CHANGELOG.md`.
3. Запустите `tools\publish.ps1 -Push`: он перегенерирует `index.xml`,
   закоммитит изменения, поставит тег `v1.0.1` и запушит.
4. Workflow соберёт ZIP, ассет `muscriptor_worker.exe` и обновит релиз.

Пользователи ReaPack получат обновление через **Synchronize packages**;
пользователи setup-архива скачивают новый ZIP — модели и настройки
сохраняются в обоих случаях.

Не публикуйте тег без `index.xml`: ReaPack-ссылка ведёт на `main`, поэтому
индекс должен попасть в коммит раньше тега (это и делает `publish.ps1`).

## 8. Попасть в список reapack.com

Официальный список сторонних репозиториев: <https://reapack.com/repos>.

Чтобы добавить MuScriptor, отправьте pull request в
<https://github.com/cfillion/reapack.com> — файл `config/repos.yml`: укажите
название, ссылку на GitHub и URL индекса
`https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml`.
Перед этим убедитесь, что релиз опубликован и индекс открывается.
