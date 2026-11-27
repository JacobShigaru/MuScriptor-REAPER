-- MuScriptor: C++ worker based REAPER transcription GUI.
-- UI updates each defer cycle; the currently selected track/item is resolved at
-- click time, so changing selection never requires restarting this script.

local source = debug.getinfo(1, 'S').source:match('@(.*)$')
local script_path = source or (reaper.GetResourcePath() .. '/Scripts/MuScriptor.lua')
local script_dir = script_path:match('^(.*)[/\\][^/\\]+$') or script_path
local sep = package.config:sub(1, 1)
local function join(a, b)
    local last = a:sub(-1)
    if last == '/' or last == '\\' then return a .. b end
    return a .. sep .. b
end
local function q(s)
    s = tostring(s or '')
    if sep == '\\' then return '"' .. s:gsub('"', '""') .. '"' end
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

local log_file_path = join(script_dir, 'MuScriptor.log')
local log_lines, MAX_LOG_LINES = {}, 2000
local function log(message, level)
    level = level or 'info'
    local line = string.format('[%s][%s] %s', os.date('%H:%M:%S'), level:upper(), tostring(message))
    log_lines[#log_lines + 1] = { text = line, level = level }
    if #log_lines > MAX_LOG_LINES then table.remove(log_lines, 1) end
    local f = io.open(log_file_path, 'a'); if f then f:write(line, '\n'); f:close() end
end

if not reaper.ImGui_CreateContext then
    reaper.ShowMessageBox('Не найден ReaImGui. Установите его через ReaPack.', 'MuScriptor', 0)
    return
end

local function exists(path)
    local f = io.open(path, 'rb'); if f then f:close(); return true end
    return false
end
local function command_exists(command)
    local path = os.getenv('PATH') or ''
    local delimiter = sep == '\\' and ';' or ':'
    for dir in path:gmatch('[^' .. delimiter .. ']+') do
        local extensions = sep == '\\' and { '', '.exe' } or { '' }
        for _, ext in ipairs(extensions) do
            if exists(dir .. sep .. command .. ext) then return true end
        end
    end
    return false
end
local has_ffmpeg = command_exists('ffmpeg')
local has_curl = command_exists('curl')

local function list_audio_items(track)
    local items = {}
    if not track then return items end
    for i = 0, reaper.CountTrackMediaItems(track) - 1 do
        local item = reaper.GetTrackMediaItem(track, i)
        local take = item and reaper.GetActiveTake(item)
        local src = take and reaper.GetMediaItemTake_Source(take)
        if src then
            local typ = reaper.GetMediaSourceType(src)
            if typ == 'WAVE' or typ == 'MP3' or typ == 'FLAC' or typ == 'OGG' then
                local path = reaper.GetMediaSourceFileName(src, '')
                if path and path ~= '' then items[#items + 1] = {
                    item = item, path = path,
                    pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION'),
                    len = reaper.GetMediaItemInfo_Value(item, 'D_LENGTH'),
                } end
            end
        end
    end
    return items
end

local function copy_binary(src, dst)
    local fi = io.open(src, 'rb'); if not fi then return false, 'не открыть исходное аудио' end
    local fo = io.open(dst, 'wb'); if not fo then fi:close(); return false, 'не создать временный файл' end
    while true do local part = fi:read(65536); if not part then break end; fo:write(part) end
    fi:close(); fo:close(); return true
end

-- The C++ worker requires mono 16 kHz IEEE float WAV. ffmpeg performs this
-- deterministic conversion through the native ffmpeg utility.
local function prepare_wav(source_path, wav_path, offset, duration, playrate)
    if not has_ffmpeg then return false, 'ffmpeg не найден (нужен для подготовки 16 kHz float WAV)' end
    local tempdir = reaper.GetResourcePath() .. '/Temp'
    reaper.RecursiveCreateDirectory(tempdir, 0)
    local ext = source_path:match('%.([%w]+)$') or 'tmp'
    local copy = tempdir .. '/muscriptor_source.' .. ext
    local ok, err = copy_binary(source_path, copy); if not ok then return false, err end
    local args = { 'ffmpeg -y -loglevel error -ss ', string.format('%.6f', offset), ' -i ', q(copy) }
    if duration and duration > 0 then args[#args + 1] = ' -t ' .. string.format('%.6f', duration) end
    args[#args + 1] = ' -af ' .. q(string.format('aresample=16000,atempo=%s', tostring(playrate or 1)))
    args[#args + 1] = ' -ac 1 -c:a pcm_f32le -f wav ' .. q(wav_path) .. ' 2>&1'
    local h = io.popen(table.concat(args)); local output = h and h:read('*a') or ''
    local success = false
    if h then local a, b, c = h:close(); success = a == true or c == 0 end
    os.remove(copy)
    if output ~= '' then for line in output:gmatch('[^\r\n]+') do log('[ffmpeg] ' .. line) end end
    if not success or not exists(wav_path) then return false, 'ffmpeg не смог подготовить WAV' end
    return true
end

local function read_notes_tsv(path)
    local f = io.open(path, 'r'); if not f then return nil, 'нет notes.tsv' end
    local notes = {}
    f:read('*l')
    for line in f:lines() do
        local s, e, pitch, program, drum = line:match('^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)')
        s, e, pitch, program = tonumber(s), tonumber(e), tonumber(pitch), tonumber(program)
        if s and e and pitch and program and e > s then
            notes[#notes + 1] = { start = s, finish = e, pitch = pitch, program = program, drum = drum == '1' }
        end
    end
    f:close(); return notes
end

-- ---------------------------------------------------------------------------
-- Инструменты и MIDI
--
-- notes.tsv хранит для каждой ноты программу GM и признак барабанов, поэтому
-- партии разных инструментов можно разложить по дорожкам, не меняя C++ worker.
-- Таблица представительных программ снята с instrument_groups.inc (GENERATED
-- FILE, группа -> единственная программа, которую модель для неё выдаёт).
-- ---------------------------------------------------------------------------
local group_programs = {
    0, 2, 8, 16, 24, 26, 29, 32, 33, 40, 41, 42, 43, 46, 47, 48, 50, 52, 55, 56,
    57, 58, 60, 61, 64, 66, 67, 68, 69, 70, 71, 72, 80, 88, 100, 101,
    96, 97, 98, 99, 102, 103, 104, 105, 106, 107, 108, 109,
    110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 120, 121,
    122, 123, 124, 125, 126, 127,
}
-- Имена есть только у групп из msl::instrumentName() (NAMED_GROUPS), у
-- остальных инструмент подписывается номером программы. Идентификаторы каталога
-- выделения местами не совпадают с именами msl, поэтому подписи заданы здесь.
local group_names = {
    [0] = 'acoustic_piano', [1] = 'electric_piano', [2] = 'chromatic_percussion', [3] = 'organ',
    [4] = 'acoustic_guitar', [5] = 'clean_electric_guitar', [6] = 'distorted_electric_guitar',
    [7] = 'acoustic_bass', [8] = 'electric_bass', [9] = 'violin', [10] = 'viola', [11] = 'cello',
    [12] = 'contrabass', [13] = 'orchestral_harp', [14] = 'timpani', [15] = 'string_ensemble',
    [16] = 'synth_strings', [17] = 'voice', [18] = 'orchestra_hit', [19] = 'trumpet',
    [20] = 'trombone', [21] = 'tuba', [22] = 'french_horn', [23] = 'brass_section',
    [24] = 'soprano_and_alto_sax', [25] = 'tenor_sax', [26] = 'baritone_sax', [27] = 'oboe',
    [28] = 'english_horn', [29] = 'bassoon', [30] = 'clarinet', [31] = 'flutes',
    [32] = 'synth_lead', [33] = 'synth_pad', [36] = 'drums',
}
local group_labels = {
    acoustic_piano = 'Акустическое фортепиано', electric_piano = 'Электропиано',
    chromatic_percussion = 'Хроматические перкуссии', organ = 'Орган',
    acoustic_guitar = 'Акустическая гитара', clean_electric_guitar = 'Электрогитара (чистый звук)',
    distorted_electric_guitar = 'Электрогитара (перегруз)', acoustic_bass = 'Акустический бас',
    electric_bass = 'Электробас', violin = 'Скрипка', viola = 'Альт', cello = 'Виолончель',
    contrabass = 'Контрабас', orchestral_harp = 'Арфа', timpani = 'Литавры',
    string_ensemble = 'Струнный ансамбль', synth_strings = 'Синтетические струнные',
    voice = 'Вокал', orchestra_hit = 'Оркестровый акцент', trumpet = 'Труба',
    trombone = 'Тромбон', tuba = 'Туба', french_horn = 'Валторна',
    brass_section = 'Медный ансамбль', soprano_and_alto_sax = 'Сопрано/альт-саксофон',
    tenor_sax = 'Тенор-саксофон', baritone_sax = 'Баритон-саксофон', oboe = 'Гобой',
    english_horn = 'Английский рожок', bassoon = 'Фагот', clarinet = 'Кларнет',
    flutes = 'Флейты', synth_lead = 'Синтезатор: лид', synth_pad = 'Синтезатор: пэд',
    drums = 'Ударные',
}
local program_instrument = {}   -- программа GM -> имя инструмента msl
for group_id, name in pairs(group_names) do
    -- У группы барабанов «представительная» программа 96 — артефакт генератора
    -- таблицы (порядок обхода Python-множества), а не мелодическая программа.
    -- Барабаны приходят отдельным флагом is_drum, поэтому 96 не должен получать
    -- подпись «Ударные»: иначе обычная нота с программой 96 (FX 8) станет барабанами.
    if name ~= 'drums' then
        local program = group_programs[group_id + 1]
        if program then program_instrument[program] = name end
    end
end

-- Раскладывает ноты по инструментам. Порядок дорожек предсказуемый: мелодические
-- по первому вступлению, барабаны в конце.
local function group_notes_by_instrument(notes)
    local groups, order = {}, {}
    for _, note in ipairs(notes) do
        local key = note.drum and 'drums' or ('program_' .. tostring(note.program))
        local group = groups[key]
        if not group then
            group = {
                key = key, program = note.drum and 128 or note.program, drum = note.drum,
                name = note.drum and 'drums' or program_instrument[note.program],
                notes = {}, first = note.start,
            }
            groups[key] = group; order[#order + 1] = group
        end
        group.notes[#group.notes + 1] = note
        if note.start < group.first then group.first = note.start end
    end
    table.sort(order, function(a, b)
        if a.drum ~= b.drum then return not a.drum end
        if a.first ~= b.first then return a.first < b.first end
        return a.program < b.program
    end)
    for _, group in ipairs(order) do
        group.label = (group.name and group_labels[group.name]) or ('Программа ' .. tostring(group.program))
    end
    return order
end

local function midi_varint(n)
    local t = { n % 128 }; n = math.floor(n / 128)
    while n > 0 do table.insert(t, 1, 128 + n % 128); n = math.floor(n / 128) end
    local out = {}; for i, v in ipairs(t) do out[i] = string.char(v) end; return table.concat(out)
end

-- Каналы MIDI: барабаны строго на 10-м (индекс 9), мелодические — по порядку,
-- чтобы две партии на одном канале не «перебивали» друг друга в чужой DAW.
local melodic_channels = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15 }

-- Таблица настроек объявлена ниже (ей нужны script_dir и пути), а MIDI пишется
-- раньше: объявляем заранее, иначе обращение к async здесь ушло бы в глобальную
-- переменную и флаг бас-октавы всегда читался бы как nil.
local async

-- Бас модель часто выдаёт на октаву ниже, чем партия должна звучать, поэтому
-- акустический и электробас поднимаем на 12 полутонов при записи MIDI. Флаг
-- живёт в настройках и включён по умолчанию; барабаны и прочие партии не трогаем.
local bass_octave_instruments = { acoustic_bass = true, electric_bass = true }
local function group_octave_shift(group)
    if not async or async.bass_octave == false then return 0 end
    if group.drum or not group.name then return 0 end
    return bass_octave_instruments[group.name] and 12 or 0
end

-- Тело одного MTrk: имя трека, program change и ноты на своём канале.
local function midi_track_chunk(group, bpm, channel)
    local ppq, events = 480, {}
    local shift = group_octave_shift(group)
    if group.label and group.label ~= '' then
        events[#events + 1] = { tick = 0, rank = 0, bytes = '\255\3' .. midi_varint(#group.label) .. group.label }
    end
    if not group.drum and group.program and group.program >= 0 and group.program < 128 then
        events[#events + 1] = { tick = 0, rank = 1, bytes = string.char(0xC0 + channel, group.program) }
    end
    for _, n in ipairs(group.notes) do
        local a = math.max(0, math.floor(n.start * bpm / 60 * ppq + 0.5))
        local b = math.max(a + 1, math.floor(n.finish * bpm / 60 * ppq + 0.5))
        local pitch = math.max(0, math.min(127, math.floor(n.pitch) + shift))
        -- Velocity приходит из Basic Pitch/Transkun или из динамики аудио;
        -- без анализа остаётся прежняя 90.
        local velocity = math.max(1, math.min(127, math.floor(tonumber(n.velocity) or 90)))
        -- Note-off раньше note-on на том же тике, иначе повторная нота гаснет.
        events[#events + 1] = { tick = a, rank = 3, bytes = string.char(0x90 + channel, pitch, velocity) }
        events[#events + 1] = { tick = b, rank = 2, bytes = string.char(0x80 + channel, pitch, 0) }
    end
    -- Педаль из Transkun (CC64/CC67). На тике ноты CC идёт раньше note-off и
    -- note-on: нажатие педали должно предшествовать атаке.
    if not group.drum then
        for _, pedal in ipairs(group.pedals or {}) do
            local tick = math.max(0, math.floor((pedal.time or 0) * bpm / 60 * ppq + 0.5))
            events[#events + 1] = { tick = tick, rank = 1, bytes = string.char(0xB0 + channel,
                math.max(0, math.min(127, math.floor(pedal.cc or 64))),
                math.max(0, math.min(127, math.floor(pedal.value or 0)))) }
        end
    end
    table.sort(events, function(x, y)
        if x.tick ~= y.tick then return x.tick < y.tick end
        if x.rank ~= y.rank then return x.rank < y.rank end
        return x.bytes < y.bytes
    end)
    local body, last = {}, 0
    for _, ev in ipairs(events) do body[#body + 1] = midi_varint(ev.tick - last) .. ev.bytes; last = ev.tick end
    body[#body + 1] = '\0\255\47\0'
    return table.concat(body)
end

-- Пишет файл из готовых треков: одна MTrk на инструмент => SMF format 1,
-- одиночный трек остаётся привычным format 0.
local function write_midi_file(path, chunks)
    if #chunks == 0 then return false end
    local f = io.open(path, 'wb'); if not f then return false end
    local ppq = 480
    f:write('MThd', string.char(0, 0, 0, 6, 0, #chunks > 1 and 1 or 0,
        math.floor(#chunks / 256) % 256, #chunks % 256, math.floor(ppq / 256) % 256, ppq % 256))
    for _, chunk in ipairs(chunks) do
        local n = #chunk
        f:write('MTrk', string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
            math.floor(n / 256) % 256, n % 256), chunk)
    end
    f:close()
    return true
end

local function midi_chunks(groups, bpm)
    local chunks, melodic = {}, 0
    for _, group in ipairs(groups) do
        local channel = 9
        if not group.drum then
            melodic = melodic + 1
            channel = melodic_channels[((melodic - 1) % #melodic_channels) + 1]
        end
        chunks[#chunks + 1] = midi_track_chunk(group, bpm, channel)
    end
    return chunks
end

-- Отдельный файл на инструмент. Через API REAPER открывает MIDI как один айтем,
-- поэтому общий файл снова схлопнул бы все партии на одну дорожку.
local function write_instrument_files(dir, groups, bpm)
    reaper.RecursiveCreateDirectory(dir, 0)
    local files, melodic = {}, 0
    for i, group in ipairs(groups) do
        local channel = 9
        if not group.drum then
            melodic = melodic + 1
            channel = melodic_channels[((melodic - 1) % #melodic_channels) + 1]
        end
        local base = group.name or ('program_' .. tostring(group.program))
        local path = string.format('%s/%02d-%s.mid', dir, i, base)
        if not write_midi_file(path, { midi_track_chunk(group, bpm, channel) }) then return nil, path end
        files[i] = { path = path, label = group.label, program = group.program, drum = group.drum }
    end
    return files
end

local function json_quote(s)
    return '"' .. tostring(s):gsub('[%z\1-\31\\"]', function(c)
        local map = { ['"']='\\"', ['\\']='\\\\', ['\n']='\\n', ['\r']='\\r', ['\t']='\\t' }
        return map[c] or string.format('\\u%04x', c:byte())
    end) .. '"'
end
local function json_array(values)
    local r = {}; for _, v in ipairs(values) do r[#r + 1] = json_quote(v) end
    return '[' .. table.concat(r, ',') .. ']'
end

-- Каталог выбора. Это ровно 35 групп модели (NAMED_GROUPS в instrument_groups.inc):
-- worker принимает только эти имена и падает с "Unknown instrument: <id>" на любом
-- другом, поэтому список не должен содержать ничего лишнего. Идентификаторы —
-- из msl::instrumentName(), переводить их нельзя; подписи берём из group_labels,
-- чтобы список и подписи дорожек не разъезжались. Порядок в категориях — от
-- низких голосов к высоким.
local instrument_catalog = {
    { title = 'Клавишные', items = { 'acoustic_piano', 'electric_piano', 'organ' } },
    { title = 'Ударные и перкуссии', items = { 'chromatic_percussion', 'timpani', 'drums' } },
    { title = 'Гитары и бас', items = {
        'acoustic_guitar', 'clean_electric_guitar', 'distorted_electric_guitar',
        'acoustic_bass', 'electric_bass',
    } },
    { title = 'Струнные', items = {
        'violin', 'viola', 'cello', 'contrabass', 'orchestral_harp', 'string_ensemble', 'synth_strings',
    } },
    { title = 'Медные духовые', items = {
        'trumpet', 'trombone', 'tuba', 'french_horn', 'brass_section',
    } },
    { title = 'Саксофоны', items = { 'soprano_and_alto_sax', 'tenor_sax', 'baritone_sax' } },
    { title = 'Деревянные духовые', items = { 'oboe', 'english_horn', 'bassoon', 'clarinet', 'flutes' } },
    { title = 'Синтезатор', items = { 'synth_lead', 'synth_pad' } },
    { title = 'Вокал и оркестровые акценты', items = { 'voice', 'orchestra_hit' } },
}
local instruments, instrument_labels = {}, {}
for _, category in ipairs(instrument_catalog) do
    for _, id in ipairs(category.items) do
        instruments[#instruments + 1] = id
        instrument_labels[id] = group_labels[id] or id
    end
end
local selected_instruments = {}
local batch_sizes, batch_index = { 1, 2, 4, 8 }, 1
async = {
    running = false, show_settings = false, focus_settings = false, show_log_window = false,
    worker_path = join(script_dir, 'muscriptor_worker.exe'),
    gguf_path = join(script_dir, 'muscriptor-small-f16.gguf'),
    device = 'auto', gate = true, gate_db = -60, lead_in = true, bass_octave = true,
    solo = true, bp_velocity = true, tk_keyboard = true, drum_velocity = 'audio',
    refs = nil, refs_skipped = nil, tool_install = nil,
    max_note_ms = 0, midi_shift_ms = 0, auto_shift = true,
    job_dir = nil, process_log = nil, started = 0, progress = nil, stage = '',
    download = nil,
    selected_track_guid = nil, selected_item_pos = 0, selected_item_len = 0,
    selected_track_name = '',
    output_midi = nil,
    log_copied_frames = nil, log_failed_frames = nil,
}

-- Оформление: тема и цвет кнопок хранятся рядом со скриптом, иначе выбранный
-- вид сбрасывался бы при каждом запуске. Формат простой: theme=<light|dark>,
-- accent=0xRRGGBBAA (0 — стандартные серые кнопки ImGui).
local ui_config_path = join(script_dir, 'MuScriptor.ui.ini')
local ui_config = { theme = 'dark', accent = 0 }
local function parse_ui_color(text)
    text = tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', '')
    if text:sub(1, 1) == '#' then text = text:sub(2) end
    if text:sub(1, 2):lower() == '0x' then text = text:sub(3) end
    if not text:match('^[0-9A-Fa-f]+$') then return nil end
    local value = tonumber(text, 16)
    if not value then return nil end
    if #text <= 6 then value = value * 256 + 0xFF end
    return math.floor(value)
end
local function load_ui_config()
    local f = io.open(ui_config_path, 'r')
    if not f then return end
    local ok, data = pcall(f.read, f, '*a')
    f:close()
    if not ok or type(data) ~= 'string' then return end
    local theme = data:match('theme%s*=%s*([%w]+)')
    if theme == 'light' or theme == 'dark' then ui_config.theme = theme end
    local accent = data:match('accent%s*=%s*([#%w]+)')
    if accent then
        if accent:lower() == 'default' then ui_config.accent = 0
        else ui_config.accent = parse_ui_color(accent) or ui_config.accent end
    end
end
-- Пипетка «Свой цвет» шлёт изменение на каждый кадр перетаскивания; файл
-- пишем, когда цвет не менялся 10 кадров подряд (~0.3 с при 30 fps), иначе
-- за одну протяжку получаются сотни записей.
local ui_save_countdown = nil
local function save_ui_config()
    ui_save_countdown = nil
    local f = io.open(ui_config_path, 'w')
    if not f then return end
    f:write('theme=' .. ui_config.theme .. '\n')
    f:write(string.format('accent=0x%08X\n', ui_config.accent or 0))
    f:close()
end
local function mark_ui_config_changed()
    ui_save_countdown = 10
end
local function tick_ui_config()
    if not ui_save_countdown then return end
    ui_save_countdown = ui_save_countdown - 1
    if ui_save_countdown <= 0 then save_ui_config() end
end
load_ui_config()

local function file_size(path)
    local f = io.open(path, 'rb'); if not f then return 0 end
    local size = f:seek('end') or 0; f:close(); return size
end
local function first_existing(paths)
    for _, path in ipairs(paths) do if exists(path) then return path end end
    return paths[1]
end
local function run_capture(command)
    local pipe = io.popen(command); if not pipe then return '' end
    local out = pipe:read('*a') or ''; pipe:close(); return out
end
local function list_files(dir, mask)
    local command
    if sep == '\\' then command = 'dir /b /a-d ' .. q(dir .. '\\' .. mask) .. ' 2>nul'
    else command = 'ls -1 ' .. q(dir .. '/' .. mask) .. ' 2>/dev/null' end
    local names = {}
    for line in run_capture(command):gmatch('[^\r\n]+') do
        line = line:gsub('^%s+', ''):gsub('%s+$', '')
        if line ~= '' then names[#names + 1] = line end
    end
    return names
end

local function human_size(bytes)
    bytes = tonumber(bytes) or 0
    if bytes >= 1073741824 then return string.format('%.2f ГБ', bytes / 1073741824) end
    if bytes >= 1048576 then return string.format('%.0f МБ', bytes / 1048576) end
    if bytes >= 1024 then return string.format('%.0f КБ', bytes / 1024) end
    return string.format('%d Б', bytes)
end

-- Официальный каталог моделей: huggingface.co/DamRsn/muscriptor-gguf (формат v1).
-- Отсутствующие файлы докачиваются из окна настроек.
local model_catalog = {
    { file = 'muscriptor-small-f16.gguf', title = 'Small', params = '~103M', bytes = 209425152, hint = 'быстрая, годится для CPU' },
    { file = 'muscriptor-medium-f16.gguf', title = 'Medium', params = '~307M', bytes = 618442496, hint = 'баланс качества и скорости' },
    { file = 'muscriptor-large-f16.gguf', title = 'Large', params = '~1.4B', bytes = 2739142176, hint = 'максимум качества, нужен GPU' },
}
local model_hub = 'https://huggingface.co/DamRsn/muscriptor-gguf/resolve/main/v1/'

-- Модели — реально существующие GGUF-файлы рядом со скриптом.
local models, model_index = {}, 1
local function scan_models()
    local seen, found = {}, {}
    for _, name in ipairs(list_files(script_dir, '*.gguf')) do
        local path = join(script_dir, name)
        if not seen[path:lower()] and exists(path) then
            seen[path:lower()] = true
            local label = name:gsub('%.gguf$', ''):gsub('^muscriptor[-_]', ''):gsub('[-_]', ' ')
            local bytes = file_size(path)
            found[#found + 1] = { path = path, name = name, bytes = bytes, label = string.format('%s · %s', label, human_size(bytes)) }
        end
    end
    table.sort(found, function(a, b) return a.path:lower() < b.path:lower() end)
    models = found
    model_index = 1
    for i, model in ipairs(models) do if model.path == async.gguf_path then model_index = i; break end end
end
local function model_name()
    local base = async.gguf_path:match('([^/\\]+)$') or 'model'
    return (base:gsub('%.gguf$', ''))
end

-- Устройства берутся у самого worker (--list-devices): GPU появляется в списке
-- только если собранный Vulkan-бэкенд действительно её видит и умеет на ней считать.
local devices, device_entries, device_index = {}, {}, 1
local function scan_devices()
    devices = {}
    for line in run_capture(q(async.worker_path) .. ' --list-devices 2>&1'):gmatch('[^\r\n]+') do
        local index, backend, name, integrated, memory = line:match('^(%d+)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(%d+)')
        if index then
            devices[#devices + 1] = {
                index = tonumber(index), backend = backend, name = name,
                integrated = integrated == '1', memory = tonumber(memory),
            }
        end
    end
    device_entries = {
        { label = 'Авто (GPU, если доступен)', value = 'auto' },
        { label = 'CPU (только процессор)', value = 'cpu' },
    }
    for _, device in ipairs(devices) do
        if device.backend == 'Vulkan' then
            local memory = device.memory and device.memory > 0 and string.format('%.1f ГБ', device.memory / 1073741824) or 'объём неизвестен'
            device_entries[#device_entries + 1] = {
                label = string.format('GPU: %s · %s VRAM · %s — совместима', device.name, memory, device.integrated and 'встроенная' or 'дискретная'),
                value = 'vulkan:' .. tostring(device.index),
            }
        end
    end
    local known = false
    for i, entry in ipairs(device_entries) do
        if entry.value == async.device then device_index = i; known = true; break end
    end
    if not known then device_index, async.device = 1, 'auto' end
end
local function gpu_device()
    for _, device in ipairs(devices) do if device.backend == 'Vulkan' then return device end end
    return nil
end

-- Докачка моделей: отдельный процесс (curl.exe), чтобы окно не зависело от сети.
-- Файл пишется как <модель>.gguf.part и переименовывается только после того, как
-- загрузчик сообщил об успехе и размер совпал с каталогом.
local function read_tail(path, limit)
    local f = io.open(path, 'r'); if not f then return '' end
    local text = f:read('*a') or ''; f:close()
    local lines = {}
    for line in text:gmatch('[^\r\n]+') do
        line = line:gsub('^%s+', ''):gsub('%s+$', ''):gsub('^[%w_%-%.]+%.exe : ', '')
        if line ~= '' and not line:match('^At ') and not line:match('^%+')
            and not line:match('^CategoryInfo') and not line:match('^FullyQualifiedErrorId') then
            lines[#lines + 1] = line
        end
    end
    local joined = table.concat(lines, ' ')
    limit = limit or 300
    if #joined > limit then joined = '…' .. joined:sub(-limit) end
    return joined
end

local function start_download(entry)
    if async.download then log('Загрузка уже идёт: ' .. async.download.file, 'warn'); return end
    local target = join(script_dir, entry.file)
    if exists(target) then log('Модель уже на диске: ' .. entry.file, 'info'); scan_models(); return end
    local part = target .. '.part'
    local state = {
        file = entry.file, title = entry.title or entry.file, target = target,
        part = part, expected = entry.bytes, have = file_size(part),
        done_marker = target .. '.done', error_marker = target .. '.error',
        log_path = target .. '.download.log', started = reaper.time_precise(), rate = nil,
    }
    os.remove(state.done_marker); os.remove(state.error_marker)
    local resume = state.have > 0 and has_curl
    local cmd
    if sep == '\\' then
        local argv = { "'-L'", "'--fail'", "'--retry'", "'3'", "'--retry-delay'", "'2'",
            "'--connect-timeout'", "'30'", "'--no-progress-meter'" }
        if resume then argv[#argv + 1] = "'-C'"; argv[#argv + 1] = "'-'" end
        argv[#argv + 1] = "'-o'"; argv[#argv + 1] = q(part)
        argv[#argv + 1] = q(model_hub .. entry.file)
        local lines = {
            '$ErrorActionPreference = "Continue"',
            '$ProgressPreference = "SilentlyContinue"',
            '$url = ' .. q(model_hub .. entry.file),
            '$part = ' .. q(part),
            '$log = ' .. q(state.log_path),
            '$done = ' .. q(state.done_marker),
            '$fail = ' .. q(state.error_marker),
            '$argv = @(' .. table.concat(argv, ',') .. ')',
            '$curl = Get-Command curl.exe -ErrorAction SilentlyContinue',
            'if ($curl) {',
            '  $output = & $curl.Source @argv 2>&1 | ForEach-Object { $_.ToString() }',
            '  $code = $LASTEXITCODE',
            '  if ($output) { Set-Content -LiteralPath $log -Value $output } }',
            'else { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue',
            '  try { Invoke-WebRequest -Uri $url -OutFile $part -UseBasicParsing; $code = 0 }',
            '  catch { Set-Content -LiteralPath $log -Value $_.Exception.Message; $code = 1 } }',
            'if ($code -eq 0 -and (Test-Path -LiteralPath $part)) {',
            '  Set-Content -LiteralPath $done -Value "done" -NoNewline }',
            'else { Set-Content -LiteralPath $fail -Value ([string]$code) -NoNewline }',
            'exit $code',
        }
        local ps = part .. '.ps1'
        local f = io.open(ps, 'wb'); if not f then log('Не удалось создать скрипт загрузки.', 'error'); return end
        f:write('\239\187\191', table.concat(lines, '\r\n')); f:close()
        cmd = 'start "" /B powershell.exe -NoProfile -ExecutionPolicy Bypass -File ' .. q(ps)
    else
        local sh = part .. '.sh'
        local f = io.open(sh, 'w'); if not f then log('Не удалось создать скрипт загрузки.', 'error'); return end
        f:write('#!/bin/sh\ncurl -L --fail --retry 3 ' .. (resume and '-C - ' or '')
            .. '-o ' .. q(part) .. ' ' .. q(model_hub .. entry.file) .. ' > ' .. q(state.log_path) .. ' 2>&1\n'
            .. 'rc=$?\nif [ $rc -eq 0 ]; then printf done > ' .. q(state.done_marker)
            .. '; else printf %s $rc > ' .. q(state.error_marker) .. '; fi\nexit $rc\n')
        f:close()
        cmd = 'sh ' .. q(sh) .. ' &'
    end
    local result = os.execute(cmd)
    if result ~= true and result ~= 0 then log('Не удалось запустить загрузчик: ' .. tostring(result), 'error'); return end
    async.download = state
    log(string.format('Загрузка %s (%s)%s.', state.title, human_size(state.expected), resume and ', продолжение с ' .. human_size(state.have) or ''), 'info')
end

local function poll_download()
    local d = async.download
    if not d then return end
    local now = reaper.time_precise()
    d.have = file_size(d.part)
    if now - (d.sample_time or now) >= 1 then
        local dt = now - (d.sample_time or now)
        if d.sample_bytes and d.have > d.sample_bytes then
            local instant = (d.have - d.sample_bytes) / dt
            d.rate = d.rate and (d.rate * 0.6 + instant * 0.4) or instant
            d.last_change = now
        end
        d.sample_bytes, d.sample_time = d.have, now
    end
    if d.last_change == nil then d.last_change = now end
    if exists(d.done_marker) then
        os.remove(d.done_marker); os.remove(d.error_marker)
        if d.have == d.expected then
            local renamed = os.rename(d.part, d.target)
            scan_models()
            if renamed then
                log(string.format('Модель загружена: %s (%s).', d.file, human_size(d.have)), 'ok')
                if not exists(async.gguf_path) then async.gguf_path = d.target; scan_models() end
            else
                log('Загрузка завершена, но файл не переименован: ' .. d.part, 'error')
            end
        else
            log(string.format('Загрузка %s: размер не совпал (%s из %s), файл оставлен для докачки.',
                d.file, human_size(d.have), human_size(d.expected)), 'error')
        end
        async.download = nil
        return
    end
    if exists(d.error_marker) then
        local f = io.open(d.error_marker, 'r'); local code = f and f:read('*a') or ''; if f then f:close() end
        os.remove(d.error_marker)
        local detail = read_tail(d.log_path)
        log(string.format('Не удалось скачать %s (код %s): %s', d.file, tostring(code),
            detail ~= '' and detail or 'см. ' .. d.log_path), 'error')
        async.download = nil
        return
    end
    if d.have < d.expected and now - d.last_change > 300 then
        log(string.format('Загрузка %s не отвечает 5 минут — остановлена; файл оставлен для докачки.', d.file), 'warn')
        async.download = nil
    end
end

-- ---------------------------------------------------------------------------
-- Соло-анализ: Basic Pitch (velocity) и Transkun V2 (клавишные)
--
-- Оба анализатора только уточняют уже найденные MuScriptor ноты: Basic Pitch
-- сопоставляет их по высоте и времени (ближайшая свободная нота) и задаёт
-- velocity, Transkun V2 — velocity, педаль CC64/CC67 и микротайминг (не больше
-- 80 мс). Новых нот не добавляется. Всё это работает только для соло-партии:
-- при нескольких распознанных инструментах (микс) шаг пропускается.
-- ---------------------------------------------------------------------------

-- Transkun V2 обучен на фортепианной музыке, поэтому к нему относятся только
-- фортепианные группы. Орган/синтезатор остаются с Basic Pitch.
local keyboard_names = { acoustic_piano = true, electric_piano = true }
local function is_keyboard(name)
    return name ~= nil and keyboard_names[name] == true
end

local tools_dir = join(script_dir, 'MuScriptorTools')
local tool_catalog = {
    { id = 'basic_pitch', title = 'Basic Pitch', python = '3.10', model_bytes = 230444,
      hint = 'velocity по спектрограмме (ONNX-модель)' },
    { id = 'transkun', title = 'Transkun V2', python = '3.12', model_bytes = 56408978,
      hint = 'педаль, динамика и микротайминг клавишных' },
}
local tool_by_id = {}
for _, entry in ipairs(tool_catalog) do tool_by_id[entry.id] = entry end
local function tool_venv(id) return join(tools_dir, id == 'basic_pitch' and 'bpenv' or 'tkenv') end
local function tool_python(id)
    if sep == '\\' then return join(tool_venv(id), 'Scripts/python.exe') end
    return join(tool_venv(id), 'bin/python')
end
local function tool_ready_path(id) return join(tools_dir, id .. '.ready') end
local function tool_ready(id) return exists(tool_python(id)) and exists(tool_ready_path(id)) end
local function tool_installed_bytes(id)
    local f = io.open(tool_ready_path(id), 'r')
    if not f then return nil end
    local text = f:read('*a') or ''; f:close()
    return tonumber(text:match('%d+'))
end

-- Установка ровно та же, что у моделей MuScriptor: фоновый PowerShell, файл
-- готовности и лог. uv уже скачивает модель внутри пакета, поэтому отдельного
-- «скачивания весов» не требуется; размер модели в каталоге указан явно.
local function start_tool_install(id)
    local entry = tool_by_id[id]
    if not entry then return end
    if async.tool_install then log('Установка уже идёт: ' .. async.tool_install.id, 'warn'); return end
    if tool_ready(id) then log(entry.title .. ' уже установлен.', 'info'); return end
    if sep ~= '\\' then log('Автоматическая установка анализаторов реализована для Windows.', 'warn'); return end
    if not command_exists('uv') then
        log('Для установки ' .. entry.title .. ' нужен uv (https://docs.astral.sh/uv/): он ставит Python и пакеты.', 'error')
        return
    end
    reaper.RecursiveCreateDirectory(tools_dir, 0)
    local venv, py = tool_venv(id), tool_python(id)
    local ready, failed = tool_ready_path(id), join(tools_dir, id .. '.error')
    local install_log = join(tools_dir, id .. '.install.log')
    local ps = join(tools_dir, id .. '.install.ps1')
    os.remove(ready); os.remove(failed); os.remove(install_log)
    local lines = {
        -- Continue, а не Stop: uv и basic-pitch пишут прогресс/предупреждения в
        -- stderr, и PowerShell с Stop принимает их за ошибку, обрывая установку.
        -- Реальные сбои ловим по коду возврата и через throw/trap.
        '$ErrorActionPreference = "Continue"',
        '$ProgressPreference = "SilentlyContinue"',
        'trap { Set-Content -LiteralPath ' .. q(failed) .. ' -Value ($_ | Out-String); exit 1 }',
        '$uv = (Get-Command uv.exe -ErrorAction SilentlyContinue).Source',
        'if (-not $uv) { throw "uv не найден: установите https://docs.astral.sh/uv/" }',
        '& $uv venv ' .. q(venv) .. ' --python ' .. entry.python .. ' *>> ' .. q(install_log),
        'if ($LASTEXITCODE -ne 0) { throw ("uv venv: код " + $LASTEXITCODE + " (см. install.log)") }',
    }
    if id == 'basic_pitch' then
        lines[#lines + 1] = '& $uv pip install --python ' .. q(py) .. ' "basic-pitch[onnx]" "setuptools<80" *>> ' .. q(install_log)
    else
        -- soundfile нужен помощнику muscriptor_transkun.py, но не входит в
        -- зависимости transkun, поэтому ставим его явно.
        lines[#lines + 1] = '& $uv pip install --python ' .. q(py) .. ' transkun==2.0.1 soundfile *>> ' .. q(install_log)
    end
    lines[#lines + 1] = 'if ($LASTEXITCODE -ne 0) { throw ("uv pip install: код " + $LASTEXITCODE + " (см. install.log)") }'
    lines[#lines + 1] = '$total = (Get-ChildItem -LiteralPath ' .. q(venv)
        .. ' -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum'
    lines[#lines + 1] = 'if (-not $total) { $total = 0 }'
    lines[#lines + 1] = 'Set-Content -LiteralPath ' .. q(ready) .. ' -Value ([string][int64]$total) -NoNewline'
    local f = io.open(ps, 'wb'); if not f then log('Не удалось создать скрипт установки анализатора.', 'error'); return end
    f:write('\239\187\191', table.concat(lines, '\r\n')); f:close()
    local cmd = 'start "" /B powershell.exe -NoProfile -ExecutionPolicy Bypass -File ' .. q(ps)
    local result = os.execute(cmd)
    if result ~= true and result ~= 0 then log('Не удалось запустить установку: ' .. tostring(result), 'error'); return end
    async.tool_install = { id = id, title = entry.title, started = reaper.time_precise(), log_path = install_log }
    log(string.format('Установка %s начата (модель %s, окружение скачается рядом со скриптом).',
        entry.title, human_size(entry.model_bytes)), 'info')
end

local function poll_tool_install()
    local state = async.tool_install
    if not state then return end
    local now = reaper.time_precise()
    if exists(tool_ready_path(state.id)) then
        local bytes = tool_installed_bytes(state.id)
        log(string.format('%s установлен (%s вместе с окружением).', state.title,
            bytes and human_size(bytes) or 'размер неизвестен'), 'ok')
        async.tool_install = nil
        return
    end
    if exists(join(tools_dir, state.id .. '.error')) then
        local detail = read_tail(state.log_path, 400)
        os.remove(join(tools_dir, state.id .. '.error'))
        log('Не удалось установить ' .. state.title .. ': ' .. (detail ~= '' and detail or 'см. ' .. state.log_path), 'error')
        async.tool_install = nil
        return
    end
    if now - state.started > 3600 then
        log('Установка ' .. state.title .. ' идёт дольше часа — вероятно, нет сети. См. ' .. state.log_path, 'warn')
        async.tool_install = nil
    end
end

-- bp.tsv: start end pitch velocity, по строке на ноту Basic Pitch.
local function read_bp_tsv(path)
    local f = io.open(path, 'r'); if not f then return nil end
    local events = {}
    for line in f:lines() do
        if line:sub(1, 1) ~= '#' then
            local start, finish, pitch, velocity = line:match('^([%d%.]+)\t([%d%.]+)\t(%d+)\t(%d+)')
            start, finish, pitch, velocity = tonumber(start), tonumber(finish), tonumber(pitch), tonumber(velocity)
            if start and finish and pitch and velocity and finish > start
                and velocity >= 1 and velocity <= 127 then
                events[#events + 1] = { start = start, finish = finish, pitch = pitch, velocity = velocity }
            end
        end
    end
    f:close()
    return events
end

-- transkun.tsv: N start end pitch velocity и P time cc value (педаль).
local function read_transkun_tsv(path)
    local f = io.open(path, 'r'); if not f then return nil end
    local ref = { notes = {}, pedals = {} }
    for line in f:lines() do
        local start, finish, pitch, velocity = line:match('^N\t([%d%.]+)\t([%d%.]+)\t(%d+)\t(%d+)$')
        if start then
            start, finish, pitch, velocity = tonumber(start), tonumber(finish), tonumber(pitch), tonumber(velocity)
            if start and finish and pitch and velocity and finish > start
                and velocity >= 1 and velocity <= 127 then
                ref.notes[#ref.notes + 1] = { start = start, finish = finish, pitch = pitch, velocity = velocity }
            end
        else
            local time, cc, value = line:match('^P\t([%d%.]+)\t(%d+)\t(%d+)$')
            time, cc, value = tonumber(time), tonumber(cc), tonumber(value)
            if time and (cc == 64 or cc == 67) and value and value >= 0 and value <= 127 then
                ref.pedals[#ref.pedals + 1] = { time = time, cc = cc, value = value }
            end
        end
    end
    f:close()
    return ref
end

local function index_by_pitch(events)
    local map = {}
    for _, event in ipairs(events) do
        local list = map[event.pitch]
        if not list then list = {}; map[event.pitch] = list end
        list[#list + 1] = event
    end
    for _, list in pairs(map) do
        table.sort(list, function(a, b) return a.start < b.start end)
    end
    return map
end

-- Ближайшее свободное событие в окне ±tol. Бинарный поиск по началу: иначе
-- сопоставление тысяч нот становится квадратичным.
local function nearest_event(list, time, tol, used)
    if not list or #list == 0 then return nil end
    local lo, hi = 1, #list + 1
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if list[mid].start < time - tol then lo = mid + 1 else hi = mid end
    end
    local best, best_distance
    for i = lo, #list do
        local event = list[i]
        if event.start > time + tol then break end
        if not used[event] then
            local distance = math.abs(event.start - time)
            if not best_distance or distance < best_distance then best, best_distance = event, distance end
        end
    end
    if best then used[best] = true end
    return best
end

-- Velocity только для существующих нот; лишние события Basic Pitch игнорируются.
local function apply_basic_pitch(group, events, match_pitch)
    local total = #group.notes
    if not events or #events == 0 then return 0, total end
    local used = {}
    local matched = 0
    if match_pitch then
        local by_pitch = index_by_pitch(events)
        for _, note in ipairs(group.notes) do
            local event = nearest_event(by_pitch[note.pitch], note.start, 0.14, used)
            if event then note.velocity = event.velocity; matched = matched + 1 end
        end
    else
        -- Для ударных высота не важна: сопоставляем по времени атаки.
        local sorted = {}
        for i, event in ipairs(events) do sorted[i] = event end
        table.sort(sorted, function(a, b) return a.start < b.start end)
        for _, note in ipairs(group.notes) do
            local event = nearest_event(sorted, note.start, 0.14, used)
            if event then note.velocity = event.velocity; matched = matched + 1 end
        end
    end
    return matched, total
end

local function clamp(value, low, high)
    if value < low then return low end
    if value > high then return high end
    return value
end

-- Transkun V2: velocity, микротайминг (не больше 80 мс) и педаль. Ноты, для
-- которых совпадений нет, остаются как были.
local function apply_transkun(group, ref)
    local total = #group.notes
    if not ref or #ref.notes == 0 then return 0, total, 0 end
    local max_shift = 0.08
    local by_pitch = index_by_pitch(ref.notes)
    local used, matched = {}, 0
    for _, note in ipairs(group.notes) do
        local event = nearest_event(by_pitch[note.pitch], note.start, 0.15, used)
        if event then
            local start_shift = clamp(event.start - note.start, -max_shift, max_shift)
            local end_shift = clamp(event.finish - note.finish, -max_shift, max_shift)
            local start = math.max(0, note.start + start_shift)
            local finish = math.max(start + 0.02, note.finish + end_shift)
            note.start, note.finish = start, finish
            note.velocity = event.velocity
            matched = matched + 1
        end
    end
    -- Педаль переносим только внутрь айтема и закрываем в конце: иначе
    -- инструмент остаётся на педали после результата.
    group.pedals = {}
    local last_end = 0
    for _, note in ipairs(group.notes) do if note.finish > last_end then last_end = note.finish end end
    for _, pedal in ipairs(ref.pedals) do
        if pedal.time >= 0 and pedal.time <= last_end + 0.001 then
            group.pedals[#group.pedals + 1] = { time = pedal.time, cc = pedal.cc, value = pedal.value }
        end
    end
    local pedal_count = #group.pedals
    if pedal_count > 0 then
        for _, cc in ipairs({ 64, 67 }) do
            group.pedals[#group.pedals + 1] = { time = last_end, cc = cc, value = 0 }
        end
    end
    return matched, total, pedal_count
end

-- ---------------------------------------------------------------------------
-- Ударные: velocity из динамики самого аудио (RMS в окне 30 мс от атаки).
-- WAV готовит ffmpeg: mono 16 kHz IEEE float, поэтому разбор простой.
-- ---------------------------------------------------------------------------
local function open_float_wav(path)
    local f = io.open(path, 'rb'); if not f then return nil end
    local head = f:read(12)
    if not head or head:sub(1, 4) ~= 'RIFF' or head:sub(9, 12) ~= 'WAVE' then f:close(); return nil end
    local rate, channels, bits, format, data_pos, data_size
    while true do
        local id = f:read(4)
        if not id or #id < 4 then break end
        local raw_size = f:read(4)
        if not raw_size or #raw_size < 4 then break end
        local size = string.unpack('<I4', raw_size)
        if id == 'fmt ' then
            local data = f:read(size) or ''
            format, channels, rate = string.unpack('<I2I2I4', data)
            bits = string.unpack('<I2', data, 15)
        elseif id == 'data' then
            data_pos, data_size = f:seek(), size
            break
        else
            f:seek('cur', size + (size % 2))
        end
    end
    if not data_pos or format ~= 3 or bits ~= 32 then f:close(); return nil end
    return { f = f, rate = rate or 16000, channels = channels or 1, data_pos = data_pos, data_size = data_size }
end

local function drum_velocity_from_audio(path, notes)
    local wav = open_float_wav(path)
    if not wav then return 0, #notes, 'не прочитать WAV' end
    local frame_bytes = 4 * wav.channels
    local window = math.max(32, math.floor(wav.rate * 0.03))
    local matched = 0
    for _, note in ipairs(notes) do
        local frame = math.floor((note.start or 0) * wav.rate)
        local offset = wav.data_pos + frame * frame_bytes
        local available = wav.data_pos + wav.data_size - offset
        if offset >= wav.data_pos and available >= window * frame_bytes then
            wav.f:seek('set', offset)
            local raw = wav.f:read(window * frame_bytes) or ''
            local sum, count = 0, 0
            for i = 1, #raw - 3, 4 do
                local sample = string.unpack('<f', raw, i)
                sum = sum + sample * sample
                count = count + 1
            end
            if count > 0 then
                local rms = math.sqrt(sum / count)
                local db = 20 * math.log(rms + 1e-9) / math.log(10)
                local norm = clamp((db + 60) / 60, 0, 1)
                note.velocity = math.max(1, math.min(127, math.floor(20 + norm * 107 + 0.5)))
                matched = matched + 1
            end
        end
    end
    wav.f:close()
    return matched, #notes
end

-- План анализа: что запускать для этой задачи. nil + причина = шаг не нужен.
local function plan_references(groups)
    if not async.solo then return nil, 'соло-анализ выключен в настройках' end
    if #groups ~= 1 then
        return nil, string.format('распознано инструментов: %d — это микс, анализаторы применяются только к соло-партии', #groups)
    end
    local group = groups[1]
    local plan = { group = group, bp = false, tk = false, drum_audio = false }
    if group.drum then
        -- Ударным Basic Pitch по высоте не подходит: по умолчанию velocity
        -- берётся из динамики аудио, Basic Pitch — только по времени атаки,
        -- «не менять» оставляет velocity по умолчанию.
        if async.drum_velocity == 'audio' then
            plan.drum_audio = true
        elseif async.drum_velocity == 'bp' then
            if tool_ready('basic_pitch') then
                plan.bp = true
            else
                log('Basic Pitch не установлен — velocity ударных не уточняется. Скачайте его в «Настройках».', 'warn')
            end
        end
        if not plan.drum_audio and not plan.bp then
            return nil, 'velocity ударных не меняется (настройка «не менять»)'
        end
        return plan
    end
    if is_keyboard(group.name) and async.tk_keyboard then
        if tool_ready('transkun') then
            plan.tk = true
        else
            log('Transkun V2 не установлен — клавишные без педали и микротайминга. Скачайте его в «Настройках».', 'warn')
        end
    end
    if not plan.tk then
        if async.bp_velocity then
            if tool_ready('basic_pitch') then
                plan.bp = true
            else
                log('Basic Pitch не установлен — velocity не уточняется. Скачайте его в «Настройках».', 'warn')
            end
        end
    end
    if not plan.bp and not plan.tk and not plan.drum_audio then
        return nil, 'анализаторы недоступны (установите Basic Pitch/Transkun в «Настройках»)'
    end
    return plan
end

-- Фоновый анализ: PowerShell запускает Python-помощники и пишет refs.done.
-- Так окно REAPER не замирает на минуты инференса.
local function start_solo_reference(job_dir, wav, plan)
    local done, failed = join(job_dir, 'refs.done'), join(job_dir, 'refs.error')
    local logpath = join(job_dir, 'refs.log')
    os.remove(done); os.remove(failed)
    local ps = join(job_dir, 'refs.ps1')
    local lines = {
        -- Предупреждения Python идут в stderr; при Stop PowerShell счёл бы их
        -- ошибкой и оборвал анализ. Код возврата проверяем явно.
        '$ErrorActionPreference = "Continue"',
        '$ProgressPreference = "SilentlyContinue"',
        'trap { Set-Content -LiteralPath ' .. q(failed) .. ' -Value ($_ | Out-String); exit 1 }',
        '$env:PYTHONIOENCODING = "utf-8"',
    }
    if plan.bp then
        lines[#lines + 1] = 'if (-not (Test-Path -LiteralPath ' .. q(tool_python('basic_pitch')) .. ')) { throw "Basic Pitch не установлен" }'
        lines[#lines + 1] = '& ' .. q(tool_python('basic_pitch')) .. ' ' .. q(join(script_dir, 'muscriptor_bp.py'))
            .. ' --audio ' .. q(wav) .. ' --out ' .. q(join(job_dir, 'bp.tsv')) .. ' *>> ' .. q(logpath)
        lines[#lines + 1] = 'if ($LASTEXITCODE -ne 0) { throw "Basic Pitch: код $LASTEXITCODE (см. refs.log)" }'
    end
    if plan.tk then
        lines[#lines + 1] = 'if (-not (Test-Path -LiteralPath ' .. q(tool_python('transkun')) .. ')) { throw "Transkun V2 не установлен" }'
        lines[#lines + 1] = '& ' .. q(tool_python('transkun')) .. ' ' .. q(join(script_dir, 'muscriptor_transkun.py'))
            .. ' ' .. q(wav) .. ' ' .. q(join(job_dir, 'tk.mid')) .. ' ' .. q(join(job_dir, 'transkun.tsv'))
            .. ' --device cpu *>> ' .. q(logpath)
        lines[#lines + 1] = 'if ($LASTEXITCODE -ne 0) { throw "Transkun: код $LASTEXITCODE (см. refs.log)" }'
    end
    lines[#lines + 1] = 'Set-Content -LiteralPath ' .. q(done) .. ' -Value done -NoNewline'
    local f = io.open(ps, 'wb'); if not f then log('Не удалось создать скрипт соло-анализа.', 'error'); return false end
    f:write('\239\187\191', table.concat(lines, '\r\n')); f:close()
    local cmd = 'start "" /B powershell.exe -NoProfile -ExecutionPolicy Bypass -File ' .. q(ps)
    local result = os.execute(cmd)
    if result ~= true and result ~= 0 then log('Не удалось запустить соло-анализ: ' .. tostring(result), 'error'); return false end
    return true
end

async.worker_path = first_existing({
    join(script_dir, 'muscriptor_worker.exe'),
    join(script_dir, 'bn/muscriptor_worker.exe'),
    join(script_dir, 'bn/Release/muscriptor_worker.exe'),
})
scan_models()
if #models > 0 and not exists(async.gguf_path) then
    model_index = 1
    async.gguf_path = models[1].path
end
scan_devices()
local ctx = reaper.ImGui_CreateContext('MuScriptor Transcriber')

-- ---------------------------------------------------------------------------
-- Оформление
--
-- ReaImGui принимает цвета упакованными как 0xRRGGBBAA. Базовые роли берём из
-- палитры темы, акцент (если выбран) накладываем на кнопки, заголовки,
-- чекмарки и ползунки. Стиль живёт на стеке Push/PopStyleColor: push — в
-- начале кадра, pop — после отрисовки всех окон.
local ui_themes = {
    dark = {
        Text = 0xE7E7EEFF, TextDisabled = 0x8C8C99FF,
        WindowBg = 0x1E1E24FF, ChildBg = 0x18181DFF, PopupBg = 0x25252DFF,
        Border = 0x3B3B46FF,
        FrameBg = 0x2C2C35FF, FrameBgHovered = 0x393944FF, FrameBgActive = 0x45454FFF,
        TitleBg = 0x1E1E24FF, TitleBgActive = 0x2B2B34FF, TitleBgCollapsed = 0x1A1A1FFF,
        MenuBarBg = 0x1E1E24FF,
        ScrollbarBg = 0x1A1A20FF,
        ScrollbarGrab = 0x4B4B58FF, ScrollbarGrabHovered = 0x5C5C6BFF, ScrollbarGrabActive = 0x6C6C7DFF,
        Separator = 0x3B3B46FF,
        TableHeaderBg = 0x2B2B34FF, TableBorderStrong = 0x46464FFF, TableBorderLight = 0x33333CFF,
        TableRowBg = 0x00000000, TableRowBgAlt = 0xFFFFFF08,
    },
    light = {
        Text = 0x24242BFF, TextDisabled = 0x8B8B99FF,
        WindowBg = 0xF6F6F9FF, ChildBg = 0xFFFFFFFF, PopupBg = 0xFFFFFFFF,
        Border = 0xD5D5DFFF,
        FrameBg = 0xECECF2FF, FrameBgHovered = 0xE1E1EAFF, FrameBgActive = 0xD5D5E0FF,
        TitleBg = 0xEFEFF4FF, TitleBgActive = 0xFFFFFFFF, TitleBgCollapsed = 0xEBEBF0FF,
        MenuBarBg = 0xF6F6F9FF,
        ScrollbarBg = 0xEFEFF4FF,
        ScrollbarGrab = 0xC6C6D2FF, ScrollbarGrabHovered = 0xB4B4C4FF, ScrollbarGrabActive = 0xA2A2B6FF,
        Separator = 0xDCDCE5FF,
        TableHeaderBg = 0xEFEFF4FF, TableBorderStrong = 0xC9C9D6FF, TableBorderLight = 0xE3E3EAFF,
        TableRowBg = 0x00000000, TableRowBgAlt = 0x00000005,
    },
}

-- Готовые цвета кнопок: подписи проверены на контраст в обеих темах.
local accent_palette = {
    { name = 'Синий', color = 0x3B82F6FF },
    { name = 'Голубой', color = 0x0EA5E9FF },
    { name = 'Бирюзовый', color = 0x14B8A6FF },
    { name = 'Зелёный', color = 0x22C55EFF },
    { name = 'Оранжевый', color = 0xF97316FF },
    { name = 'Красный', color = 0xEF4444FF },
    { name = 'Фиолетовый', color = 0x8B5CF6FF },
    { name = 'Розовый', color = 0xEC4899FF },
    { name = 'Серый', color = 0x6B7280FF },
}

-- Цвета разбираем арифметикой, а не битовыми операциями: старший байт
-- (альфа = 0xFF) выводит значение за 2^31, а Lua-реализации с 32-битными
-- битовыми операциями (например, fengari в тестах) на таком ломаются.
local function color_parts(color)
    color = math.floor(color)
    return math.floor(color / 0x1000000) % 0x100,
        math.floor(color / 0x10000) % 0x100,
        math.floor(color / 0x100) % 0x100,
        color % 0x100
end

local function pack_color(r, g, b, a)
    return math.floor(r) * 0x1000000 + math.floor(g) * 0x10000
        + math.floor(b) * 0x100 + math.floor(a)
end

local function shade_ui_color(color, amount)
    local r, g, b, a = color_parts(color)
    local target = amount >= 0 and 255 or 0
    local t = math.abs(amount)
    r = math.floor(r + (target - r) * t + 0.5)
    g = math.floor(g + (target - g) * t + 0.5)
    b = math.floor(b + (target - b) * t + 0.5)
    return pack_color(r, g, b, a)
end

local function with_alpha(color, alpha)
    local r, g, b = color_parts(color)
    return pack_color(r, g, b, alpha)
end

-- Текст поверх цветного чипа: выбираем из белого и почти чёрного тот, у
-- которого выше контраст (WCAG). Так подписи читаются на любом цвете палитры.
local function text_color_for(color)
    local r, g, b = color_parts(color)
    local function channel(value)
        value = value / 255
        if value <= 0.03928 then return value / 12.92 end
        return ((value + 0.055) / 1.055) ^ 2.4
    end
    local luminance = 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    local light_contrast = 1.05 / (luminance + 0.05)
    local dark_contrast = (luminance + 0.05) / 0.05
    return light_contrast >= dark_contrast and 0xFFFFFFFF or 0x15151AFF
end

local function ui_col_index(name)
    local constant = reaper['ImGui_Col_' .. name]
    if type(constant) == 'number' then return constant end
    if type(constant) == 'function' then
        local ok, index = pcall(constant)
        if ok and type(index) == 'number' then return index end
    end
    return nil
end

local function push_ui_color(name, color)
    local index = ui_col_index(name)
    if not index or not reaper.ImGui_PushStyleColor then return 0 end
    if not pcall(reaper.ImGui_PushStyleColor, ctx, index, color) then return 0 end
    return 1
end

-- Цвет кнопки: в тёмной теме акцент приглушён (светлый текст на нём читается
-- лучше), в светлой — высветлен, чтобы под тёмным текстом был запас контраста.
local function accent_button_color(accent)
    if ui_config.theme == 'light' then return shade_ui_color(accent, 0.32) end
    return shade_ui_color(accent, -0.22)
end

local function accent_hover_color(accent)
    if ui_config.theme == 'light' then return shade_ui_color(accent, 0.22) end
    return shade_ui_color(accent, -0.08)
end

local function accent_active_color(accent)
    if ui_config.theme == 'light' then return shade_ui_color(accent, 0.1) end
    return shade_ui_color(accent, -0.36)
end

local function push_ui_style()
    local theme = ui_themes[ui_config.theme] or ui_themes.dark
    local pushed = 0
    for role, color in pairs(theme) do pushed = pushed + push_ui_color(role, color) end
    local accent = ui_config.accent or 0
    if accent ~= 0 then
        local base = accent_button_color(accent)
        pushed = pushed + push_ui_color('Button', base)
        pushed = pushed + push_ui_color('ButtonHovered', accent_hover_color(accent))
        pushed = pushed + push_ui_color('ButtonActive', accent_active_color(accent))
        pushed = pushed + push_ui_color('CheckMark', accent)
        pushed = pushed + push_ui_color('SliderGrab', accent)
        pushed = pushed + push_ui_color('SliderGrabActive', shade_ui_color(accent, 0.2))
        pushed = pushed + push_ui_color('Header', with_alpha(accent, 0x55))
        pushed = pushed + push_ui_color('HeaderHovered', with_alpha(accent, 0x77))
        pushed = pushed + push_ui_color('HeaderActive', with_alpha(accent, 0x99))
        pushed = pushed + push_ui_color('NavCursor', with_alpha(accent, 0xAA))
    end
    return pushed
end

local function pop_ui_style(pushed)
    if pushed and pushed > 0 and reaper.ImGui_PopStyleColor then
        pcall(reaper.ImGui_PopStyleColor, ctx, pushed)
    end
end

local function text_width(text)
    if reaper.ImGui_CalcTextSize then
        local ok, width = pcall(reaper.ImGui_CalcTextSize, ctx, text)
        if ok and type(width) == 'number' then return width end
    end
    return #text * 7
end

-- Логотип в шапке окна: картинка лежит рядом со скриптом и масштабируется под окно.
local logo_path = join(script_dir, 'logo_muscriptor_final.png')
local logo_image, logo_w, logo_h = nil, 2058, 500
local logo_ready = false

local function load_logo()
    if logo_ready then return end
    logo_ready = true
    if not exists(logo_path) then
        log('Логотип не найден рядом со скриптом: ' .. logo_path, 'warn')
        return
    end
    if not (reaper.ImGui_CreateImage and reaper.ImGui_Image) then return end
    local args = { logo_path }
    -- В ReaImGui флаги объявлены как константы-числа; поддерживаем и старый вариант с функцией.
    local no_errors = reaper.ImGui_ImageFlags_NoErrors
    if type(no_errors) == 'number' then args[2] = no_errors
    elseif type(no_errors) == 'function' then args[2] = no_errors() end
    local ok, img = pcall(reaper.ImGui_CreateImage, table.unpack(args))
    if not ok or not img then
        log('Не удалось загрузить логотип: ' .. tostring(img), 'warn')
        return
    end
    if reaper.ImGui_Attach then pcall(reaper.ImGui_Attach, ctx, img) end
    if reaper.ImGui_Image_GetSize then
        local ok_size, w, h = pcall(reaper.ImGui_Image_GetSize, img)
        if ok_size and type(w) == 'number' and type(h) == 'number' and w > 0 and h > 0 then
            logo_w, logo_h = w, h
        end
    end
    logo_image = img
    log(string.format('Логотип загружен: %dx%d.', logo_w, logo_h), 'info')
end

-- Ширина = ширина окна, высота сохраняет пропорции, но не больше 16% высоты окна.
local function draw_logo()
    load_logo()
    if not logo_image then return end
    local avail = 640
    local ok_avail, avail_w = pcall(reaper.ImGui_GetContentRegionAvail, ctx)
    if ok_avail and type(avail_w) == 'number' and avail_w > 16 then avail = avail_w end
    local win_h = 0
    if reaper.ImGui_GetWindowSize then
        local ok_win, _, h = pcall(reaper.ImGui_GetWindowSize, ctx)
        if ok_win and type(h) == 'number' and h > 0 then win_h = h end
    end
    local max_h = 160
    if win_h > 0 then max_h = math.min(max_h, math.max(40, math.floor(win_h * 0.16))) end
    local height = math.floor(avail * logo_h / logo_w)
    if height > max_h then height = max_h end
    if height < 24 then height = 24 end
    local width = math.floor(height * logo_w / logo_h)
    if width > avail then
        width = math.floor(avail)
        height = math.max(24, math.floor(width * logo_h / logo_w))
    end
    if width < 60 then return end
    local offset = math.floor((avail - width) / 2)
    if offset > 0 and reaper.ImGui_SetCursorPosX and reaper.ImGui_GetCursorPosX then
        pcall(reaper.ImGui_SetCursorPosX, ctx, reaper.ImGui_GetCursorPosX(ctx) + offset)
    end
    local ok_draw = pcall(reaper.ImGui_Image, ctx, logo_image, width, height)
    if not ok_draw then
        logo_image = nil
        log('Логотип: не удалось отрисовать изображение.', 'warn')
        return
    end
    reaper.ImGui_Spacing(ctx)
end

-- ---------------------------------------------------------------------------
-- Выбор инструментов
--
-- Категория сворачивается только кликом по своему заголовку. ImGui_CollapsingHeader
-- для этого не годится: его состояние живёт в хранилище окна и зависит от флагов
-- (DefaultOpen при «в группе что-то выбрано»), из-за чего список схлопывался ровно
-- в момент выбора инструмента. Своё состояние в Lua предсказуемо: клик по чекбоксу
-- на раскрытие категории не влияет.
-- ---------------------------------------------------------------------------
local category_open = {}
local instrument_list_height = 240     -- тянется мышью за нижний край списка
local INSTRUMENT_LIST_HEIGHT_MIN, INSTRUMENT_LIST_HEIGHT_MAX = 120, 600
local list_drag_base, list_drag_start_y, list_drag_active = nil, nil, false

local function draw_category_header(key, title, picked, total)
    if category_open[key] == nil then category_open[key] = true end
    local open = category_open[key]
    local avail = reaper.ImGui_GetContentRegionAvail(ctx)
    if type(avail) ~= 'number' or avail < 120 then avail = 500 end
    local label = string.format('%s %s · %d/%d##category_%s', open and '▼' or '▶', title, picked, total, key)
    if reaper.ImGui_Button(ctx, label, avail, 22) then
        category_open[key] = not open
        return not open
    end
    return open
end

-- Нижний край списка: потянуть мышью по высоте, двойной клик — исходная высота.
-- Смещение считается от позиции мыши в момент захвата, а не через
-- ImGui_GetMouseDragDelta: в ReaImGui 0.10 у него изменился порядок аргументов,
-- а GetMousePos стабилен во всех версиях. Если чего-то из API нет, список просто
-- остаётся заданной высоты.
local function draw_instrument_list_resizer()
    if not (reaper.ImGui_InvisibleButton and reaper.ImGui_IsItemActive and reaper.ImGui_GetMousePos) then
        return
    end
    -- Ширина нужна явная: у InvisibleButton нулевая ширина означает нулевую
    -- площадь, и за край нельзя было бы взяться мышью.
    local avail = reaper.ImGui_GetContentRegionAvail(ctx)
    if type(avail) ~= 'number' or avail < 120 then avail = 500 end
    reaper.ImGui_InvisibleButton(ctx, '##instruments_height', avail, 10)
    local hovered = false
    if reaper.ImGui_IsItemHovered then
        local ok, value = pcall(reaper.ImGui_IsItemHovered, ctx)
        hovered = ok and value == true
    end
    if hovered then
        if reaper.ImGui_MouseCursor_ResizeNS and reaper.ImGui_SetMouseCursor then
            pcall(reaper.ImGui_SetMouseCursor, ctx, reaper.ImGui_MouseCursor_ResizeNS)
        end
        if reaper.ImGui_SetTooltip then
            pcall(reaper.ImGui_SetTooltip, ctx, 'Потяните край — высота списка; двойной клик — исходная')
        end
    end
    local ok_active, active = pcall(reaper.ImGui_IsItemActive, ctx)
    active = ok_active and active == true
    local ok_pos, _, mouse_y = pcall(reaper.ImGui_GetMousePos, ctx)
    if not (ok_pos and type(mouse_y) == 'number') then mouse_y = nil end
    if active and not list_drag_active then
        list_drag_base, list_drag_start_y = instrument_list_height, mouse_y
    end
    list_drag_active = active
    if active and list_drag_base and list_drag_start_y and mouse_y then
        local height = math.floor(list_drag_base + (mouse_y - list_drag_start_y))
        if height < INSTRUMENT_LIST_HEIGHT_MIN then height = INSTRUMENT_LIST_HEIGHT_MIN end
        if height > INSTRUMENT_LIST_HEIGHT_MAX then height = INSTRUMENT_LIST_HEIGHT_MAX end
        instrument_list_height = height
    end
    if hovered and reaper.ImGui_IsMouseDoubleClicked then
        local ok_double, double = pcall(reaper.ImGui_IsMouseDoubleClicked, ctx, 0)
        if ok_double and double == true then instrument_list_height = 240 end
    end
end

local function draw_instrument_picker()
    if reaper.ImGui_Button(ctx, 'Все', 60, 22) then
        for _, id in ipairs(instruments) do selected_instruments[id] = true end
    end
    reaper.ImGui_SameLine(ctx)
    if reaper.ImGui_Button(ctx, 'Снять все', 100, 22) then selected_instruments = {} end
    reaper.ImGui_SameLine(ctx)
    local chosen = 0
    for _, id in ipairs(instruments) do if selected_instruments[id] then chosen = chosen + 1 end end
    reaper.ImGui_Text(ctx, string.format('выбрано %d из %d', chosen, #instruments))
    if reaper.ImGui_TextDisabled then
        reaper.ImGui_SameLine(ctx)
        pcall(reaper.ImGui_TextDisabled, ctx, '· край списка тянется мышью')
    end

    local child = reaper.ImGui_BeginChild(ctx, '##instruments', 0, instrument_list_height, 1)
    if child then
        local avail = reaper.ImGui_GetContentRegionAvail(ctx)
        if type(avail) ~= 'number' or avail < 100 then avail = 460 end
        local widest = 0
        for _, id in ipairs(instruments) do
            local width = text_width(instrument_labels[id])
            if width > widest then widest = width end
        end
        local column_width = math.min(avail, math.max(140, widest + 40))
        local columns = math.max(1, math.floor(avail / column_width))
        for _, category in ipairs(instrument_catalog) do
            local picked = 0
            for _, id in ipairs(category.items) do if selected_instruments[id] then picked = picked + 1 end end
            if draw_category_header(category.title, category.title, picked, #category.items) then
                for i, id in ipairs(category.items) do
                    if (i - 1) % columns > 0 then reaper.ImGui_SameLine(ctx) end
                    local flipped, state = reaper.ImGui_Checkbox(ctx, instrument_labels[id] .. '##' .. id,
                        selected_instruments[id] or false)
                    if flipped then selected_instruments[id] = state end
                end
            end
        end
        reaper.ImGui_EndChild(ctx)
    end
    draw_instrument_list_resizer()
end


local function selected_source()
    local tr = reaper.GetSelectedTrack(0, 0)
    if not tr then return nil, nil, {}, 'Трек не выбран' end
    local items = list_audio_items(tr)
    if #items == 0 then return tr, nil, items, 'На выбранном треке нет аудио-айтемов' end
    local selected = reaper.GetSelectedMediaItem(0, 0)
    local chosen = 1
    if selected and reaper.GetMediaItem_Track(selected) == tr then
        for i, entry in ipairs(items) do if entry.item == selected then chosen = i; break end end
    end
    return tr, items[chosen], items, nil
end

local function start_transcription()
    if async.running then return end
    local track, selected, _, err = selected_source()
    if err then log(err, 'error'); return end
    if not exists(async.worker_path) then log('Не найден C++ worker: ' .. async.worker_path, 'error'); return end
    if not exists(async.gguf_path) then log('Не найдена GGUF-модель: ' .. async.gguf_path, 'error'); return end
    if not has_ffmpeg then log('Не найден ffmpeg: необходим перевод аудио в float32/16 kHz.', 'error'); return end
    local sel_start, sel_end = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
    local target, duration = selected.pos, selected.len
    if sel_end and sel_start and sel_end > sel_start then
        local first, last = math.max(sel_start, selected.pos), math.min(sel_end, selected.pos + selected.len)
        if last > first then target, duration = first, last - first end
    end
    local source_offset = reaper.GetMediaItemInfo_Value(selected.item, 'D_STARTOFFS')
    local playrate = reaper.GetMediaItemInfo_Value(selected.item, 'D_PLAYRATE')
    playrate = playrate and playrate > 0 and playrate or 1
    local offset = (source_offset or 0) + (target - selected.pos) * playrate
    local actual_duration = duration * playrate
    local temp_root = reaper.GetResourcePath() .. '/MuScriptorJobs'
    reaper.RecursiveCreateDirectory(temp_root, 0)
    async.job_dir = temp_root .. '/' .. os.date('%Y%m%d-%H%M%S') .. '-' .. tostring(math.floor(reaper.time_precise() * 1000) % 100000)
    reaper.RecursiveCreateDirectory(async.job_dir, 0)
    local wav = async.job_dir .. '/input.wav'
    local ok, why = prepare_wav(selected.path, wav, offset, actual_duration, playrate)
    if not ok then log(why, 'error'); return end
    local chosen = {}; for _, id in ipairs(instruments) do if selected_instruments[id] then chosen[#chosen + 1] = id end end
    local bpm = reaper.TimeMap2_GetDividedBpmAtTime and reaper.TimeMap2_GetDividedBpmAtTime(0, target) or reaper.Master_GetTempo()
    if not bpm or bpm < 20 or bpm > 400 then bpm = 120 end
    local config = '{' .. table.concat({
        '"source_audio":' .. json_quote(selected.path), '"selection_offset":' .. tostring(offset),
        '"selection_duration":' .. tostring(actual_duration), '"playrate":1', '"bpm":' .. tostring(bpm),
        '"model":' .. json_quote(model_name()), '"backend":"cpp"', '"worker_path":' .. json_quote(async.worker_path),
        '"gguf_path":' .. json_quote(async.gguf_path), '"device":' .. json_quote(async.device),
        '"instruments":' .. json_array(chosen), '"batch_size":' .. tostring(batch_sizes[batch_index]),
        '"lead_in":' .. tostring(async.lead_in and 0.2 or 0), '"silence_gate":' .. tostring(async.gate),
        '"silence_db":' .. tostring(async.gate_db), '"silence_min":0.3', '"silence_release":0.1', '"threads":4'
    }, ',') .. '}'
    local f = io.open(async.job_dir .. '/config.json', 'wb'); if not f then log('Не удалось записать конфигурацию C++ задачи.', 'error'); return end
    f:write(config); f:close()
    async.output_midi = async.job_dir .. '/result.mid'
    async.process_log = async.job_dir .. '/launcher.log'
    local progress_file = io.open(async.process_log, 'w'); if progress_file then progress_file:close() end
    async.selected_track_guid = reaper.GetTrackGUID(track)
    -- Имя и позицию запоминаем здесь: к моменту финиша дорожку могли переименовать
    -- или удалить, а имя исходника нужно для строки отчёта.
    async.selected_track_name = select(2, reaper.GetTrackName(track)) or ''
    async.selected_item_pos, async.selected_item_len = target, duration
    reaper.SetProjExtState(0, 'MuScriptor', 'last_job', async.job_dir)
    local quoted_job = q(async.job_dir)
    local cmd
    if sep == '\\' then
        os.remove(async.job_dir .. '/done.marker')
        os.remove(async.job_dir .. '/launcher.started')
        local ps = async.job_dir .. '/launch.ps1'
        local worker = q(async.worker_path)
        local launched = q(async.job_dir .. '/launcher.started')
        local launcher_log = q(async.job_dir .. '/launcher.log')
        local lines = {
            '$ErrorActionPreference = "Stop"',
            '$ProgressPreference = "SilentlyContinue"',
            -- Отметка о старте: по ней скрипт видит, что лаунчер действительно ожил.
            'Set-Content -LiteralPath ' .. launched .. ' -Value ([string]$PID) -NoNewline',
            -- Ошибку лаунчера показываем в логе задачи, иначе она уходит в пустоту.
            'trap { Add-Content -LiteralPath ' .. launcher_log .. ' -Value ("ERROR: " + ($_ | Out-String).Trim()); exit 1 }',
            '$a = ' .. q(wav), '$m = ' .. q(async.gguf_path), '$j = ' .. quoted_job,
            '$d = ' .. q(async.device), '$i = ' .. q(table.concat(chosen, ',')),
            '$argv = @("--audio",$a,"--model",$m,"--job-dir",$j,"--device",$d,"--threads","4","--lead-in",' .. q(tostring(async.lead_in and 0.2 or 0)),
            '"--silence-db",' .. q(tostring(async.gate_db)), '"--silence-min","0.3","--silence-release","0.1")',
        }
        -- В PowerShell логические литералы только с $ ($true/$false), а запись
        -- «if (-not true)» — синтаксическая ошибка: файл целиком не разбирался,
        -- лаунчер молча умирал, и окно сутками показывало «идёт обработка».
        -- Поэтому добавляемый аргумент решаем здесь, в Lua, обычным if.
        if not async.gate then lines[#lines + 1] = '$argv += @("--no-silence-gate")' end
        lines[#lines + 1] = 'if ($i -ne "") { $argv += @("--instruments",$i) }'
        lines[#lines + 1] = '$p = Start-Process -FilePath ' .. worker .. ' -ArgumentList $argv -PassThru -Wait -NoNewWindow -RedirectStandardOutput ' .. q(async.job_dir .. '/stdout.log') .. ' -RedirectStandardError ' .. q(async.job_dir .. '/stderr.log')
        lines[#lines + 1] = 'if ($p.ExitCode -eq 0) { Set-Content -LiteralPath ' .. q(async.job_dir .. '/done.marker') .. ' -Value done -NoNewline }'
        lines[#lines + 1] = 'exit $p.ExitCode'
        f = io.open(ps, 'wb'); if not f then log('Не удалось создать launcher PowerShell.', 'error'); return end
        f:write('\239\187\191', table.concat(lines, '\r\n')); f:close()
        cmd = 'start "" /B powershell.exe -NoProfile -ExecutionPolicy Bypass -File ' .. q(ps)
    else
        local args = q(wav) .. ' --model ' .. q(async.gguf_path) .. ' --job-dir ' .. quoted_job .. ' --device ' .. q(async.device) .. ' --threads 4'
        if #chosen > 0 then args = args .. ' --instruments ' .. q(table.concat(chosen, ',')) end
        local run_script = async.job_dir .. '/launch.sh'
        local sf = io.open(run_script, 'w')
        if not sf then log('Не удалось создать shell launcher.', 'error'); return end
        sf:write('#!/bin/sh\n' .. q(async.worker_path) .. ' --audio ' .. args .. ' >' .. q(async.job_dir .. '/stdout.log') .. ' 2>' .. q(async.job_dir .. '/stderr.log') .. '\nrc=$?\nif [ "$rc" -eq 0 ]; then printf done >' .. q(async.job_dir .. '/done.marker') .. '; fi\nexit "$rc"\n')
        sf:close()
        cmd = 'sh ' .. q(run_script) .. ' &'
    end
    local result = os.execute(cmd)
    if result ~= true and result ~= 0 then log('Не удалось запустить C++ worker: ' .. tostring(result), 'error'); return end
    async.running, async.started, async.stage = true, reaper.time_precise(), 'starting'
    -- Сбрасываем состояние предыдущей задачи: иначе в окне висел старый текст ошибки.
    async.worker_message, async.progress, async.next_poll = '', 0, nil
    async.refs, async.refs_skipped = nil, nil
    -- Ждём подтверждения от лаунчера: без отметки окно снова «висело» бы молча.
    async.launch_deadline = sep == '\\' and (reaper.time_precise() + 8) or nil
    log('C++ транскрипция запущена для выделенного трека: ' .. (select(2, reaper.GetTrackName(track)) or ''), 'ok')
end

local function poll_job()
    if not async.running or not async.job_dir then return end
    local now = reaper.time_precise()
    -- Опрос 30+ раз в секунду ничего не даёт, но опасен: каждый io.open держит
    -- progress.tsv без FILE_SHARE_DELETE, а worker подменяет файл атомарно.
    if async.next_poll and now < async.next_poll then return end
    async.next_poll = now + 0.2
    -- Подтверждение старта: PowerShell-лаунчер пишет launcher.started сразу.
    if async.launch_deadline then
        if exists(async.job_dir .. '/launcher.started') then
            async.launch_deadline = nil
        elseif now > async.launch_deadline then
            async.launch_deadline = nil
            async.running = false
            local detail = read_tail(async.job_dir .. '/launcher.log')
            log('C++ worker не стартовал: PowerShell-лаунчер завершился сразу'
                .. (detail ~= '' and (': ' .. detail) or (' (см. ' .. async.job_dir .. '/launcher.log)'))
                .. '. Задача остановлена.', 'error')
            return
        else
            return
        end
    end
    -- Страховка от «вечного starting»: worker обязан создать progress.tsv на старте.
    if not exists(async.job_dir .. '/progress.tsv') and now - (async.started or now) > 180 then
        async.running = false
        local detail = read_tail(async.job_dir .. '/stderr.log')
        log('C++ worker не пишет прогресс 3 минуты — задача остановлена'
            .. (detail ~= '' and (': ' .. detail) or ('. Логи: ' .. async.job_dir)) .. '.', 'error')
        return
    end
    local status_path = async.job_dir .. '/progress.tsv'
    local f = io.open(status_path, 'r')
    local raw_status = ''
    if f then
        f:read('*l') -- TSV header: phase/progress/finalized_through/notes/message
        raw_status = f:read('*l') or ''
        f:close()
        local columns = {}
        for value in (raw_status .. '\t'):gmatch('([^\t]*)\t') do columns[#columns + 1] = value end
        async.stage = columns[1] ~= '' and columns[1] or async.stage
        local progress = tonumber(columns[2])
        if progress then
            if progress > 1.5 then progress = progress / 100 end -- на случай процентов вместо долей
            async.progress = math.max(0, math.min(1, progress))
        end
        async.worker_message = columns[5]
    end
    local done = exists(async.job_dir .. '/done.marker')
    if done or async.stage == 'done' then
        local notes, err = read_notes_tsv(async.job_dir .. '/notes.tsv')
        if not notes then async.running = false; log('Распознавание завершено, но результат не прочитан: ' .. tostring(err), 'error'); return end
        local midi_bpm = reaper.TimeMap2_GetDividedBpmAtTime and reaper.TimeMap2_GetDividedBpmAtTime(0, async.selected_item_pos) or reaper.Master_GetTempo()
        if not midi_bpm or midi_bpm < 20 or midi_bpm > 400 then midi_bpm = 120 end
        local midi = async.job_dir .. '/result.mid'
        -- Каждый инструмент — своя дорожка. Раньше все ноты писались в один
        -- result.mid и импортировались одним айтемом: партии гитары, баса и
        -- барабанов оказывались на одной дорожке и звучали одним инструментом.
        local groups = group_notes_by_instrument(notes)
        if #groups == 0 then
            async.running = false
            log('Модель не вернула нот — импортировать нечего. Лог задачи: ' .. async.job_dir, 'warn')
            return
        end
        -- Соло-анализ: Basic Pitch/Transkun только уточняют ноты MuScriptor.
        -- Пока фоновый анализатор работает, окно остаётся отзывчивым.
        if async.refs then
            local state = async.refs
            local refs_log = join(state.job_dir, 'refs.log')
            if exists(join(state.job_dir, 'refs.done')) then
                -- готово: ниже применяем bp.tsv/transkun.tsv
            elseif exists(join(state.job_dir, 'refs.error')) then
                local detail = read_tail(refs_log, 400)
                log('Соло-анализ завершился ошибкой: ' .. (detail ~= '' and detail or 'см. ' .. refs_log)
                    .. '. Импорт без уточнений.', 'warn')
                async.refs = nil
            elseif reaper.time_precise() > state.deadline then
                log('Соло-анализ не ответил за 45 минут — импорт без уточнений. См. ' .. refs_log, 'warn')
                async.refs = nil
            else
                return
            end
        elseif not async.refs_skipped then
            local plan, reason = plan_references(groups)
            async.refs_skipped = true
            if plan and (plan.bp or plan.tk) then
                if start_solo_reference(async.job_dir, async.job_dir .. '/input.wav', plan) then
                    local kinds = {}
                    if plan.bp then kinds[#kinds + 1] = 'Basic Pitch' end
                    if plan.tk then kinds[#kinds + 1] = 'Transkun V2' end
                    async.refs = { job_dir = async.job_dir, plan = plan,
                        deadline = reaper.time_precise() + 2700 }
                    log('Соло-анализ запущен: ' .. table.concat(kinds, ' + ')
                        .. '. Ноты MuScriptor уточняются, новых не добавляется.', 'info')
                    return
                end
            elseif plan and plan.drum_audio then
                local matched, total = drum_velocity_from_audio(async.job_dir .. '/input.wav', groups[1].notes)
                log(string.format('Ударные: velocity из динамики аудио для %d из %d нот.', matched, total), 'info')
            elseif reason then
                log('Соло-анализ пропущен: ' .. reason .. '.', 'info')
            end
        end
        -- Применяем референсы к уже найденным нотам (если анализатор успел).
        if groups[1] then
            local refs = async.refs
            local plan = refs and refs.plan
            if plan and plan.bp then
                local path = join(refs.job_dir, 'bp.tsv')
                local events = exists(path) and read_bp_tsv(path) or nil
                if events then
                    local matched, total = apply_basic_pitch(groups[1], events, not groups[1].drum)
                    log(string.format('Basic Pitch: velocity уточнена для %d из %d нот.', matched, total), 'info')
                end
            end
            if plan and plan.tk then
                local path = join(refs.job_dir, 'transkun.tsv')
                local ref = exists(path) and read_transkun_tsv(path) or nil
                if ref then
                    local matched, total, pedal = apply_transkun(groups[1], ref)
                    log(string.format('Transkun V2: %d из %d нот, педаль %d CC64/67.', matched, total, pedal), 'info')
                end
            end
        end
        async.refs = nil
        async.refs_skipped = nil
        async.running = false
        -- Сообщаем о сдвиге баса заранее: иначе «внезапно высокий» бас выглядит
        -- как ошибка импорта. Строка не печатается, если сдвиг выключен.
        do
            local shifted = {}
            for _, group in ipairs(groups) do
                if group_octave_shift(group) > 0 then shifted[#shifted + 1] = group.label end
            end
            if #shifted > 0 then
                log('Бас поднят на октаву (+12): ' .. table.concat(shifted, ', ')
                    .. '. Отключается галочкой «Поднимать бас на октаву» в «Настройках».', 'info')
            end
        end
        -- Архивный result.mid — SMF format 1, одна MTrk на инструмент: открытый
        -- в другой DAW, он даёт готовый набор дорожек.
        if not write_midi_file(midi, midi_chunks(groups, midi_bpm)) then
            log('Не удалось создать MIDI-файл.', 'error'); return
        end
        local files, failed = write_instrument_files(async.job_dir .. '/tracks', groups, midi_bpm)
        if not files then log('Не удалось записать MIDI инструмента: ' .. tostring(failed), 'error'); return end
        -- Источники готовим до правки проекта: если файл не открылся, в проекте
        -- не остаётся полупустых дорожек.
        local sources = {}
        for i, file in ipairs(files) do
            local src = reaper.PCM_Source_CreateFromFile(file.path)
            if not src then log('Не удалось открыть созданный MIDI: ' .. file.path, 'error'); return end
            sources[i] = src
        end
        -- Ищем исходную дорожку, чтобы вставить результат сразу под ней; если её
        -- успели удалить, дорожки уходят в конец проекта — результат не теряется.
        local source_index
        for i = 0, reaper.CountTracks(0) - 1 do
            if reaper.GetTrackGUID(reaper.GetTrack(0, i)) == async.selected_track_guid then source_index = i; break end
        end
        reaper.Undo_BeginBlock()
        local insert_at = source_index and (source_index + 1) or reaper.CountTracks(0)
        local tracks_before = reaper.CountTracks(0)
        local created = {}
        for i, file in ipairs(files) do
            reaper.InsertTrackAtIndex(insert_at + i - 1, true)
            if reaper.CountTracks(0) ~= tracks_before + i then break end
            local track = reaper.GetTrack(0, insert_at + i - 1)
            reaper.GetSetMediaTrackInfo_String(track, 'P_NAME', file.label, true)
            local item = reaper.AddMediaItemToTrack(track)
            local take = reaper.AddTakeToMediaItem(item)
            reaper.SetMediaItemTake_Source(take, sources[i])
            reaper.GetSetMediaItemTakeInfo_String(take, 'P_NAME', file.label, true)
            reaper.SetMediaItemInfo_Value(item, 'D_POSITION', async.selected_item_pos)
            reaper.SetMediaItemInfo_Value(item, 'D_LENGTH', async.selected_item_len)
            reaper.UpdateItemInProject(item)
            created[#created + 1] = { track = track, item = item }
        end
        if #created < #files then
            -- Полупустой набор дорожек хуже честного отказа: убираем частично созданное.
            for i = #created, 1, -1 do reaper.DeleteTrack(created[i].track) end
            reaper.Undo_EndBlock('MuScriptor: импорт C++ MIDI', -1)
            log('Не удалось создать дорожки для результата. MIDI сохранён: ' .. midi, 'warn')
            return
        end
        reaper.UpdateArrange()
        -- Показываем, куда именно приехал результат: выделяем новые дорожки и их айтемы.
        reaper.SelectAllMediaItems(0, false)
        for i, entry in ipairs(created) do
            reaper.SetMediaItemSelected(entry.item, true)
            if i == 1 then reaper.SetOnlyTrackSelected(entry.track) else reaper.SetTrackSelected(entry.track, true) end
        end
        reaper.Undo_EndBlock('MuScriptor: импорт C++ MIDI на новые дорожки', -1)
        local names = {}
        for i, file in ipairs(files) do names[i] = '«' .. file.label .. '»' end
        local shown = table.concat(names, ', ', 1, math.min(#names, 6))
        if #names > 6 then shown = shown .. ' и ещё ' .. tostring(#names - 6) end
        local base_name = async.selected_track_name or ''
        log(string.format('Готово: %d нот, инструментов %d — %d новых дорожек %s%s: %s.', #notes, #files, #files,
            source_index and 'под дорожкой' or 'в конце проекта',
            (source_index and base_name ~= '') and (' «' .. base_name .. '»') or '', shown), 'ok')
    elseif async.stage == 'cancelled' then
        -- worker честно завершается по cancel.flag с кодом 21 и фазой cancelled:
        -- без этой ветки окно продолжало бы «идёт обработка» после нажатия «Стоп».
        async.running = false
        log('Задача отменена: worker остановился по флагу cancel.flag.', 'warn')
    elseif async.stage == 'error' or exists(async.job_dir .. '/error.marker') then
        async.running = false
        -- worker пишет в progress.tsv короткий код («internal error»), а подробности —
        -- в stderr. Без склейки лог показывал бесполезную строку.
        local msg = async.worker_message or ''
        local detail = read_tail(async.job_dir .. '/stderr.log', 400)
        -- Склеиваем, если stderr не является уже частью текста: короткий код
        -- («internal error») и подробности лежат в разных местах.
        if detail ~= '' and not msg:find(detail, 1, true) then
            msg = (msg ~= '' and (msg .. ' — ' .. detail)) or detail
        end
        if msg == '' then msg = read_tail(async.job_dir .. '/launcher.log', 400) end
        if msg == '' then msg = 'см. логи задачи: ' .. async.job_dir end
        log('Ошибка C++ worker: ' .. msg, 'error')
    end
end

-- В буфер обмена кладём файл целиком: в нём есть шапка сессии и все строки,
-- в том числе успевшие уехать из окна после 2000-й. Если файл недоступен,
-- собираем текст из того, что сейчас в окне.
local function log_content()
    local f = io.open(log_file_path, 'r')
    if f then
        local ok, data = pcall(f.read, f, '*a')
        f:close()
        if ok and type(data) == 'string' and data ~= '' then return data end
    end
    local parts = {}
    for i, line in ipairs(log_lines) do parts[i] = line.text end
    return table.concat(parts, '\n')
end

local function copy_log_to_clipboard()
    if not reaper.ImGui_SetClipboardText then return false end
    local ok = pcall(reaper.ImGui_SetClipboardText, ctx, log_content())
    if ok then
        -- Подтверждение держится 60 кадров (~2 с при 30 fps): кадры считаем,
        -- а не os.clock, потому что os.clock в REAPER — это время процесса.
        async.log_copied_frames, async.log_failed_frames = 60, nil
    end
    return ok
end

local function draw_log()
    if not async.show_log_window then return false end
    reaper.ImGui_SetNextWindowSize(ctx, 700, 520, reaper.ImGui_Cond_FirstUseEver())
    local visible, open = reaper.ImGui_Begin(ctx, 'MuScriptor — Лог', true)
    if visible then
        reaper.ImGui_TextWrapped(ctx, log_file_path)
        reaper.ImGui_Separator(ctx)
        if reaper.ImGui_Button(ctx, 'Копировать', 150, 28) then
            if not copy_log_to_clipboard() then async.log_failed_frames = 60 end
        end
        reaper.ImGui_SameLine(ctx)
        local status
        if async.log_copied_frames then
            status = 'скопировано в буфер обмена'
        elseif async.log_failed_frames then
            status = 'не удалось скопировать'
        else
            status = string.format('строк: %d', #log_lines)
        end
        reaper.ImGui_TextDisabled(ctx, status)
        reaper.ImGui_Separator(ctx)
        local child = reaper.ImGui_BeginChild(ctx, '##log', 0, 0, 1)
        if child then for _, line in ipairs(log_lines) do reaper.ImGui_Text(ctx, line.text) end; reaper.ImGui_EndChild(ctx) end
        -- Индикатор держится 60 кадров; считаем кадры, пока окно открыто.
        if async.log_copied_frames then
            async.log_copied_frames = async.log_copied_frames - 1
            if async.log_copied_frames <= 0 then async.log_copied_frames = nil end
        end
        if async.log_failed_frames then
            async.log_failed_frames = async.log_failed_frames - 1
            if async.log_failed_frames <= 0 then async.log_failed_frames = nil end
        end
        reaper.ImGui_End(ctx)
    end
    async.show_log_window = open
    return open
end

-- Флаги ReaImGui бывают и константами, и функциями — берём то, что доступно.
local function iflag(name)
    local value = reaper['ImGui_' .. name]
    if type(value) == 'function' then
        local ok, result = pcall(value)
        if ok and type(result) == 'number' then return result end
        return 0
    end
    if type(value) == 'number' then return value end
    return 0
end

-- Строки таблицы: каталог (с пометкой загрузки) плюс свои GGUF со стороны.
local function model_rows()
    local rows = {}
    for _, entry in ipairs(model_catalog) do
        local path = join(script_dir, entry.file)
        rows[#rows + 1] = {
            key = entry.file, title = entry.title, meta = entry.params,
            bytes = entry.bytes, downloaded = exists(path), path = path, entry = entry,
        }
    end
    for _, model in ipairs(models) do
        local known = false
        for _, entry in ipairs(model_catalog) do
            if entry.file:lower() == tostring(model.name):lower() then known = true; break end
        end
        if not known then
            rows[#rows + 1] = { key = model.name, title = model.name, meta = 'свой файл',
                bytes = model.bytes, downloaded = true, path = model.path, entry = nil }
        end
    end
    return rows
end

local function draw_model_action(row, active, downloading)
    if active then
        reaper.ImGui_Text(ctx, '…')
        return
    end
    if downloading then reaper.ImGui_BeginDisabled(ctx) end
    if row.downloaded then
        if async.gguf_path == row.path then
            reaper.ImGui_Text(ctx, 'используется')
        elseif reaper.ImGui_Button(ctx, 'Выбрать##pick_' .. row.key, 110, 22) then
            async.gguf_path = row.path
            scan_models()
            log('Модель: ' .. row.title, 'info')
        end
    elseif row.entry then
        if reaper.ImGui_Button(ctx, 'Скачать##dl_' .. row.key, 110, 22) then start_download(row.entry) end
    end
    if downloading then reaper.ImGui_EndDisabled(ctx) end
end

local function draw_models_section()
    local rows, downloading = model_rows(), async.download
    reaper.ImGui_Text(ctx, 'Модели (каталог DamRsn/muscriptor-gguf)')
    local flags = iflag('TableFlags_RowBg') + iflag('TableFlags_BordersOuter')
        + iflag('TableFlags_BordersInnerV') + iflag('TableFlags_NoSavedSettings')
    local drawn = false
    if reaper.ImGui_BeginTable and reaper.ImGui_EndTable then
        local ok, opened = pcall(reaper.ImGui_BeginTable, ctx, '##models_table', 4, flags)
        if ok and opened == true then
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Модель', iflag('TableColumnFlags_WidthStretch'), 2.4)
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Размер', iflag('TableColumnFlags_WidthFixed'), 80)
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Статус', iflag('TableColumnFlags_WidthFixed'), 140)
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Действие', iflag('TableColumnFlags_WidthFixed'), 124)
            if reaper.ImGui_TableHeadersRow then pcall(reaper.ImGui_TableHeadersRow, ctx) end
            local function cell(index)
                if reaper.ImGui_TableSetColumnIndex then
                    pcall(reaper.ImGui_TableSetColumnIndex, ctx, index)
                elseif reaper.ImGui_TableNextColumn then
                    pcall(reaper.ImGui_TableNextColumn, ctx)
                end
            end
            for _, row in ipairs(rows) do
                local active = downloading ~= nil and downloading.file == row.key
                pcall(reaper.ImGui_TableNextRow, ctx)
                cell(0)
                reaper.ImGui_Text(ctx, row.title .. '  ' .. row.meta)
                cell(1)
                reaper.ImGui_Text(ctx, human_size(row.bytes))
                cell(2)
                if active then
                    local pct = downloading.expected > 0 and math.floor(math.min(1, downloading.have / downloading.expected) * 100) or 0
                    reaper.ImGui_Text(ctx, string.format('качается, %d%%', pct))
                elseif row.downloaded then
                    reaper.ImGui_Text(ctx, async.gguf_path == row.path and 'на диске, выбрана' or 'на диске')
                else
                    reaper.ImGui_Text(ctx, 'нет файла')
                end
                cell(3)
                draw_model_action(row, active, downloading ~= nil)
            end
            reaper.ImGui_EndTable(ctx)
            drawn = true
        elseif ok and opened then
            reaper.ImGui_EndTable(ctx)
            drawn = true
        end
    end
    if not drawn then
        for _, row in ipairs(rows) do
            local active = downloading ~= nil and downloading.file == row.key
            local status
            if active then
                local pct = downloading.expected > 0 and math.floor(math.min(1, downloading.have / downloading.expected) * 100) or 0
                status = string.format('качается, %d%%', pct)
            elseif row.downloaded then
                status = async.gguf_path == row.path and 'на диске, выбрана' or 'на диске'
            else
                status = 'нет файла'
            end
            reaper.ImGui_Text(ctx, string.format('%s · %s · %s', row.title, human_size(row.bytes), status))
            reaper.ImGui_SameLine(ctx)
            draw_model_action(row, active, downloading ~= nil)
        end
    end
    local hints = {}
    for _, entry in ipairs(model_catalog) do hints[#hints + 1] = entry.title .. ' — ' .. entry.hint end
    reaper.ImGui_TextWrapped(ctx, table.concat(hints, ' · '))
    if downloading then
        local fraction = downloading.expected > 0 and math.min(1, downloading.have / downloading.expected) or 0
        local text = string.format('%s: %s из %s%s', downloading.title, human_size(downloading.have),
            human_size(downloading.expected), downloading.rate and string.format(' · %s/с', human_size(downloading.rate)) or '')
        local bar_drawn = false
        if reaper.ImGui_ProgressBar then
            local ok_bar, result = pcall(reaper.ImGui_ProgressBar, ctx, fraction, -1, 20, text)
            if ok_bar and result ~= nil then bar_drawn = true end
        end
        if not bar_drawn then reaper.ImGui_Text(ctx, text) end
        reaper.ImGui_Text(ctx, 'Файл кладётся рядом со скриптом; прерванная загрузка продолжится с того же места.')
    end
end

-- Анализаторы (Basic Pitch/Transkun) живут в отдельных venv рядом со скриптом,
-- поэтому их «скачивание» — установка окружения; размер модели показываем из
-- каталога, а фактический размер на диске — после установки.
local function draw_tools_section()
    reaper.ImGui_Text(ctx, 'Анализаторы (скачиваются отдельно, как модели)')
    local flags = iflag('TableFlags_RowBg') + iflag('TableFlags_BordersOuter')
        + iflag('TableFlags_BordersInnerV') + iflag('TableFlags_NoSavedSettings')
    local drawn = false
    if reaper.ImGui_BeginTable and reaper.ImGui_EndTable then
        local ok, opened = pcall(reaper.ImGui_BeginTable, ctx, '##tools_table', 4, flags)
        if ok and opened == true then
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Анализатор', iflag('TableColumnFlags_WidthStretch'), 2.6)
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Модель', iflag('TableColumnFlags_WidthFixed'), 80)
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Статус', iflag('TableColumnFlags_WidthFixed'), 140)
            pcall(reaper.ImGui_TableSetupColumn, ctx, 'Действие', iflag('TableColumnFlags_WidthFixed'), 120)
            if reaper.ImGui_TableHeadersRow then pcall(reaper.ImGui_TableHeadersRow, ctx) end
            local function cell(index)
                if reaper.ImGui_TableSetColumnIndex then
                    pcall(reaper.ImGui_TableSetColumnIndex, ctx, index)
                elseif reaper.ImGui_TableNextColumn then
                    pcall(reaper.ImGui_TableNextColumn, ctx)
                end
            end
            for _, entry in ipairs(tool_catalog) do
                local installing = async.tool_install and async.tool_install.id == entry.id
                local ready = tool_ready(entry.id)
                local bytes = tool_installed_bytes(entry.id)
                pcall(reaper.ImGui_TableNextRow, ctx)
                cell(0)
                reaper.ImGui_Text(ctx, entry.title .. ' — ' .. entry.hint)
                cell(1)
                reaper.ImGui_Text(ctx, human_size(entry.model_bytes))
                cell(2)
                if installing then
                    reaper.ImGui_Text(ctx, 'устанавливается…')
                elseif ready then
                    reaper.ImGui_Text(ctx, bytes and ('готово, ' .. human_size(bytes)) or 'готово')
                else
                    reaper.ImGui_Text(ctx, 'не установлен')
                end
                cell(3)
                if installing then
                    reaper.ImGui_Text(ctx, '…')
                elseif not ready then
                    if reaper.ImGui_Button(ctx, 'Скачать##tool_' .. entry.id, 106, 22) then
                        start_tool_install(entry.id)
                    end
                else
                    reaper.ImGui_Text(ctx, 'на диске')
                end
            end
            reaper.ImGui_EndTable(ctx)
            drawn = true
        end
    end
    if not drawn then
        for _, entry in ipairs(tool_catalog) do
            local ready = tool_ready(entry.id)
            reaper.ImGui_Text(ctx, string.format('%s · модель %s · %s', entry.title,
                human_size(entry.model_bytes), ready and 'готово' or 'не установлен'))
            if not ready and not async.tool_install then
                reaper.ImGui_SameLine(ctx)
                if reaper.ImGui_Button(ctx, 'Скачать##tool_' .. entry.id, 106, 22) then
                    start_tool_install(entry.id)
                end
            end
        end
    end
    reaper.ImGui_TextWrapped(ctx, 'Basic Pitch задаёт velocity только для нот MuScriptor, новых не добавляет. Transkun V2 дополнительно переносит педаль, динамику и микротайминг клавишных. Связка работает только для соло-инструмента, не для микса.')
end

-- Оформление: тема и цвет кнопок. Изменение применяется со следующего кадра
-- (стиль накладывается в начале кадра) и сразу пишется в MuScriptor.ui.ini.
local function accent_label(color)
    for _, entry in ipairs(accent_palette) do
        if entry.color == color then return entry.name end
    end
    return 'свой цвет'
end

local function draw_accent_swatch(entry)
    local selected = ui_config.accent == entry.color
    -- Чип показывает сам цвет палитры, а не тему: так выбор остаётся честным.
    local pushed = push_ui_color('Button', entry.color)
    pushed = pushed + push_ui_color('ButtonHovered', shade_ui_color(entry.color, 0.1))
    pushed = pushed + push_ui_color('ButtonActive', shade_ui_color(entry.color, -0.12))
    pushed = pushed + push_ui_color('Text', text_color_for(entry.color))
    if reaper.ImGui_Button(ctx, (selected and '● ' or '') .. entry.name .. '##accent_' .. entry.name, 120, 26) then
        ui_config.accent = entry.color
        save_ui_config()
        log('Цвет кнопок: ' .. entry.name .. '.', 'info')
    end
    pop_ui_style(pushed)
end

local function draw_appearance_section()
    reaper.ImGui_Text(ctx, 'Оформление (применяется сразу и сохраняется)')
    local theme_values, theme_labels = { 'light', 'dark' }, 'Светлое\0Тёмное\0'
    local theme_index = ui_config.theme == 'light' and 0 or 1
    local changed, value = reaper.ImGui_Combo(ctx, 'Тема', theme_index, theme_labels)
    if changed then
        ui_config.theme = theme_values[value + 1] or 'dark'
        save_ui_config()
        log('Тема: ' .. (ui_config.theme == 'light' and 'Светлое' or 'Тёмное') .. '.', 'info')
    end
    reaper.ImGui_TextDisabled(ctx, 'Светлое — светлый фон и тёмный текст. Тёмное — тёмный фон и светлый текст.')

    for index, entry in ipairs(accent_palette) do
        if (index - 1) % 3 ~= 0 then reaper.ImGui_SameLine(ctx) end
        draw_accent_swatch(entry)
    end

    if reaper.ImGui_ColorEdit3 then
        local start = ui_config.accent ~= 0 and ui_config.accent or 0x3B82F6FF
        local r, g, b = color_parts(start)
        local rgb = math.floor(r) * 0x10000 + math.floor(g) * 0x100 + math.floor(b)
        local ok, edited, picked = pcall(reaper.ImGui_ColorEdit3, ctx, 'Свой цвет##accent_custom', rgb)
        if ok and edited and type(picked) == 'number' then
            local pr = math.floor(picked / 0x10000) % 0x100
            local pg = math.floor(picked / 0x100) % 0x100
            local pb = math.floor(picked) % 0x100
            local color = pack_color(pr, pg, pb, 0xFF)
            if color ~= ui_config.accent then
                ui_config.accent = color
                mark_ui_config_changed()
            end
        end
    end

    if reaper.ImGui_Button(ctx, 'Стандартные кнопки##accent_default', 190, 26) then
        if ui_config.accent ~= 0 then
            ui_config.accent = 0
            save_ui_config()
            log('Цвет кнопок: стандартные.', 'info')
        end
    end
    reaper.ImGui_SameLine(ctx)
    reaper.ImGui_TextDisabled(ctx, 'Сейчас: ' .. (ui_config.accent == 0 and 'стандартный' or
        string.format('%s (0x%08X)', accent_label(ui_config.accent), ui_config.accent)))
    reaper.ImGui_Separator(ctx)
end

-- Настройки живут в отдельном окне, чтобы не сжимать главное окно.
local function draw_settings()
    if not async.show_settings then return false end
    if async.focus_settings then
        async.focus_settings = false
        if reaper.ImGui_SetNextWindowFocus then pcall(reaper.ImGui_SetNextWindowFocus, ctx) end
    end
    reaper.ImGui_SetNextWindowSize(ctx, 660, 720, reaper.ImGui_Cond_FirstUseEver())
    local visible, open = reaper.ImGui_Begin(ctx, 'MuScriptor — Настройки', true)
    if visible then
        draw_appearance_section()
        reaper.ImGui_Text(ctx, 'Пути (заполняются автоматически при запуске)')
        reaper.ImGui_SetNextItemWidth(ctx, -1)
        local c, v = reaper.ImGui_InputText(ctx, 'Worker', async.worker_path); if c then async.worker_path = v end
        reaper.ImGui_SetNextItemWidth(ctx, -1)
        c, v = reaper.ImGui_InputText(ctx, 'Модель (вручную)', async.gguf_path); if c then async.gguf_path = v end
        reaper.ImGui_Separator(ctx)
        draw_models_section()
        reaper.ImGui_Separator(ctx)
        c, v = reaper.ImGui_Checkbox(ctx, 'Защита начала (200 мс)', async.lead_in); if c then async.lead_in = v end
        c, v = reaper.ImGui_Checkbox(ctx, 'Фильтр тишины', async.gate); if c then async.gate = v end
        if async.gate then
            c, v = reaper.ImGui_DragInt(ctx, 'Порог тишины, dBFS', async.gate_db, 1, -100, -20); if c then async.gate_db = v end
        end
        c, v = reaper.ImGui_Checkbox(ctx, 'Поднимать бас на октаву', async.bass_octave); if c then async.bass_octave = v end
        reaper.ImGui_TextWrapped(ctx, 'Акустический бас и электробас записываются на октаву выше: модель обычно занижает бас на 12 полутонов. Снимите галочку, чтобы оставить высоту как есть.')
        reaper.ImGui_Separator(ctx)
        reaper.ImGui_Text(ctx, 'Соло-анализ (только один инструмент, не микс)')
        c, v = reaper.ImGui_Checkbox(ctx, 'Включить соло-анализ', async.solo); if c then async.solo = v end
        c, v = reaper.ImGui_Checkbox(ctx, 'Velocity из Basic Pitch', async.bp_velocity); if c then async.bp_velocity = v end
        c, v = reaper.ImGui_Checkbox(ctx, 'Клавишные: педаль и микротайминг из Transkun V2', async.tk_keyboard); if c then async.tk_keyboard = v end
        local drum_values, drum_labels = { 'audio', 'bp', 'off' }, 'динамика аудио\0Basic Pitch\0не менять\0'
        local drum_index = 1
        for i, value in ipairs(drum_values) do if async.drum_velocity == value then drum_index = i end end
        c, v = reaper.ImGui_Combo(ctx, 'Velocity ударных', drum_index - 1, drum_labels)
        if c then async.drum_velocity = drum_values[v + 1] or 'audio' end
        reaper.ImGui_Separator(ctx)
        draw_tools_section()
        reaper.ImGui_Separator(ctx)
        c, v = reaper.ImGui_Combo(ctx, 'Чанков за проход', batch_index - 1, '1\0002\0004\0008\0'); if c then batch_index = v + 1 end
        reaper.ImGui_Separator(ctx)
        if reaper.ImGui_Button(ctx, 'Обновить списки моделей и устройств', 320, 26) then
            scan_models(); scan_devices(); log('Списки моделей и устройств обновлены.', 'info')
        end
        reaper.ImGui_TextWrapped(ctx, 'Модель и устройство выбираются в главном окне; здесь — пути, модели, фильтры и размер чанка.')
        reaper.ImGui_End(ctx)
    end
    async.show_settings = open
    return open
end

-- Этапы worker'а (колонка phase в progress.tsv) по-русски.
local stage_labels = {
    starting = 'запуск', loading = 'загрузка модели', transcribing = 'распознавание',
    done = 'готово', error = 'ошибка', cancelled = 'отменено',
}

local function draw_main()
    reaper.ImGui_SetNextWindowSize(ctx, 780, 880, reaper.ImGui_Cond_FirstUseEver())
    local visible, open = reaper.ImGui_Begin(ctx, 'MuScriptor Transcriber', true)
    if visible then
        draw_logo()
        local track, item, items, error_text = selected_source()
        reaper.ImGui_Text(ctx, 'Выделенный трек: ' .. (track and (select(2, reaper.GetTrackName(track)) or '<без имени>') or 'не выбран'))
        reaper.ImGui_Text(ctx, 'Результат: по дорожке на каждый инструмент под исходной; аудио не изменяется.')
        if item then
            reaper.ImGui_TextWrapped(ctx, 'Аудио: ' .. (item.path:match('([^/\\]+)$') or item.path))
            if #items > 1 then
                local names = {}; for i, it in ipairs(items) do names[i] = string.format('%d: %s', i, it.path:match('([^/\\]+)$') or it.path) end
                reaper.ImGui_TextWrapped(ctx, table.concat(names, '   ·   '))
            end
        else reaper.ImGui_Text(ctx, error_text or 'Выберите аудиотрек') end
        reaper.ImGui_Separator(ctx)

        reaper.ImGui_Text(ctx, 'Модель:')
        reaper.ImGui_SameLine(ctx)
        if #models == 0 then
            reaper.ImGui_Text(ctx, 'GGUF-файл не найден — откройте «Настройки» и скачайте модель')
        else
            local model_labels = {}
            for i, model in ipairs(models) do model_labels[i] = model.label end
            reaper.ImGui_SetNextItemWidth(ctx, -1)
            local model_changed, model_value = reaper.ImGui_Combo(ctx, '##model', model_index - 1, table.concat(model_labels, '\0') .. '\0')
            if model_changed and models[model_value + 1] then
                model_index = model_value + 1
                async.gguf_path = models[model_index].path
                log('Модель: ' .. models[model_index].label, 'info')
            end
        end

        reaper.ImGui_Text(ctx, 'Устройство:')
        reaper.ImGui_SameLine(ctx)
        local device_labels = {}
        for i, entry in ipairs(device_entries) do device_labels[i] = entry.label end
        reaper.ImGui_SetNextItemWidth(ctx, -1)
        local device_changed, device_value = reaper.ImGui_Combo(ctx, '##device', device_index - 1, table.concat(device_labels, '\0') .. '\0')
        if device_changed and device_entries[device_value + 1] then
            device_index = device_value + 1
            async.device = device_entries[device_index].value
            log('Устройство: ' .. device_entries[device_index].label, 'info')
        end
        local gpu = gpu_device()
        local selected_device = device_entries[device_index] and device_entries[device_index].value or 'auto'
        if selected_device == 'cpu' then
            reaper.ImGui_Text(ctx, 'Выбран CPU: расчёт пойдёт на процессоре' .. (gpu and (', видеокарта ' .. gpu.name .. ' не используется.') or '.'))
        elseif gpu then
            reaper.ImGui_Text(ctx, string.format('Видеокарта %s найдена — скрипт будет считать на GPU (Vulkan).', gpu.name))
        else
            reaper.ImGui_Text(ctx, 'Видеокарта не найдена — расчёт пойдёт на CPU.')
        end

        reaper.ImGui_Separator(ctx)
        reaper.ImGui_Text(ctx, 'Инструменты (пусто = автоопределение):')
        draw_instrument_picker()

        reaper.ImGui_Separator(ctx)
        if async.running then
            local stage_text = stage_labels[async.stage] or tostring(async.stage)
            if async.refs then
                stage_text = 'анализ соло (Basic Pitch/Transkun) — ноты MuScriptor уточняются'
            elseif async.worker_message and async.worker_message ~= '' then
                stage_text = stage_text .. ' · ' .. async.worker_message
            end
            if async.progress and not async.refs then stage_text = stage_text .. string.format(' — %d%%', math.floor(async.progress * 100)) end
            reaper.ImGui_Text(ctx, 'Идёт обработка: ' .. stage_text)
            if async.progress and not async.refs then pcall(reaper.ImGui_ProgressBar, ctx, async.progress, -1, 6, '') end
        end
        local width = reaper.ImGui_GetContentRegionAvail(ctx)
        -- Снимок занятости до отрисовки: start_transcription() выставляет
        -- async.running прямо внутри кадра, поэтому после нажатия флаг уже другой.
        -- Перечитывать его у EndDisabled нельзя — BeginDisabled/EndDisabled
        -- разъедутся и ReaImGui упадёт на «EndDisabled() too many times».
        local busy = async.running and true or false
        if busy then reaper.ImGui_BeginDisabled(ctx) end
        local start_clicked = reaper.ImGui_Button(ctx, 'Транскрибировать', width, 36)
        if busy then reaper.ImGui_EndDisabled(ctx) end
        if start_clicked and not busy then
            -- Задачу запускаем уже вне disabled-скоупа; ошибку в лог, а не наверх,
            -- чтобы сбой на старте не убивал окно вместе с уже запущенным worker.
            local ok_start, start_err = pcall(start_transcription)
            if not ok_start then log('Ошибка запуска задачи: ' .. tostring(start_err), 'error') end
        end
        if reaper.ImGui_Button(ctx, 'Лог', 100, 28) then async.show_log_window = true end
        reaper.ImGui_SameLine(ctx)
        if reaper.ImGui_Button(ctx, 'Настройки', 140, 28) then
            async.show_settings = true
            async.focus_settings = true
        end
        if async.running then
            if reaper.ImGui_Button(ctx, 'Стоп', 90, 28) then
                if async.refs then
                    -- worker уже завершён, отменять нужно только фоновый анализ.
                    async.refs = nil
                    async.refs_skipped = true
                    log('Соло-анализ отменён, результат импортируется без уточнений.', 'warn')
                else
                    local flag = io.open(async.job_dir .. '/cancel.flag', 'w'); if flag then flag:write('cancel'); flag:close() end
                    log('Запрошена отмена задачи.', 'warn')
                end
            end
        end
        reaper.ImGui_End(ctx)
    end
    return open
end

local function main()
    poll_job()
    poll_download()
    poll_tool_install()
    -- Стиль накладывается на весь кадр: все окна рисуются за один defer,
    -- поэтому push идёт до первого Begin, а pop — после последнего End.
    local pushed_colors = push_ui_style()
    local open = draw_main()
    local log_open = draw_log()
    local settings_open = draw_settings()
    pop_ui_style(pushed_colors)
    local alive = open or log_open or settings_open or async.running
    if alive then
        -- Пипетка цвета копит изменения: пишем файл после паузы, а при
        -- закрытии последнего окна — сразу, чтобы выбор не потерялся.
        tick_ui_config()
        reaper.defer(main)
    else
        if ui_save_countdown then save_ui_config() end
        log('Окна закрыты; скрипт завершён.', 'info')
    end
end

local lf = io.open(log_file_path, 'w'); if lf then lf:write('=== MuScriptor C++ log ' .. os.date('%Y-%m-%d %H:%M:%S') .. ' ===\n'); lf:close() end
log('Запущено. Выберите трек в REAPER; при старте будет использовано актуальное выделение.', 'ok')
log('Worker: ' .. async.worker_path, 'info')
if #models > 0 then
    log(string.format('Модель: %s (файлов найдено: %d)', models[model_index].label or model_name(), #models), 'info')
else
    log('GGUF-модель рядом со скриптом не найдена: укажите путь в настройках.', 'warn')
end
do
    local gpu = gpu_device()
    if gpu then log(string.format('Видеокарта: %s, %.1f ГБ VRAM — Vulkan доступен.', gpu.name, (gpu.memory or 0) / 1073741824), 'ok')
    else log('Видеокарта не обнаружена: доступен только CPU.', 'warn') end
end
do
    local missing = {}
    for _, entry in ipairs(model_catalog) do if not exists(join(script_dir, entry.file)) then missing[#missing + 1] = entry.title end end
    if #missing > 0 then
        log('Нет моделей каталога: ' .. table.concat(missing, ', ') .. ' — их можно скачать в «Настройках».', 'info')
    end
end
reaper.defer(main)
