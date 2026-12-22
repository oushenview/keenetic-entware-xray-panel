-- update.lua — обновления панели и её пакетов: что вышло, что скачать, что обновлять.
--
-- Панель. Выпуск — два файла по адресу UPDATE_URL (по умолчанию — последний выпуск
-- на GitHub): update.txt с описанием и архив. Описание — строки ключ=значение:
--   version=1.6.0            file=xray-panel-1.6.0.tar.gz
--   date=2027-01-20          size=250123             sha256=<64 знака>
--   ru=Что нового (по строке на пункт)              en=What is new
-- Их собирает tools/release.sh. Архив проверяется по размеру и sha256 из описания, а
-- описание скачивается только по https. Ставит новую версию её же install.sh
-- (bin/job.sh panel-upgrade) — с проверкой и возвратом прежней.
--
-- Пакеты. Панели нужны lighttpd с модулями, lua5.4, flock, curl и их библиотеки. opkg
-- обновляет пакеты по одному и версии не сверяет: curl новее своей libcurl или lighttpd
-- новее своих модулей не запускаются. Поэтому они обновляются только вместе.
--
-- Состояние — в оперативной памяти (RUN_DIR): xray-panel-update.json (последняя проверка
-- панели) и xray-panel-packages.json (последняя проверка пакетов).

local json = require("json")
local util = require("util")
local fetch = require("fetch")
local xray = require("xray")
local L = require("i18n").L

local M = {}

M.MANIFEST = "update.txt"
M.MAX_MANIFEST = 16384
M.MAX_ARCHIVE = 5242880
M.MAX_NOTES = 12
-- Пакеты, которые нужны самой панели (модули lighttpd — все установленные).
M.PANEL_PACKAGES = { "lighttpd", "lua5.4", "flock", "curl" }
-- Основа Entware: от этих библиотек зависят все программы сразу. Их обновляют только
-- вместе со всей системой. Ядро Xray обновляется своей кнопкой.
M.BASE_PACKAGES = {
  libc = true, libgcc = true, libssp = true, librt = true, libpthread = true, libatomic = true,
  libstdcpp = true, busybox = true, opkg = true, ["entware-release"] = true, ["entware-upgrade"] = true,
  ["xray-core"] = true, xray = true,
}

function M.paths(conf)
  return {
    state = conf.RUN_DIR .. "/xray-panel-update.json",
    packages = conf.RUN_DIR .. "/xray-panel-packages.json",
  }
end

--- Скачанный архив панели для задачи (id — только [a-z0-9-], его формирует сервер).
function M.archive_path(conf, id)
  return conf.RUN_DIR .. "/xray-panel-archive." .. id
end

function M.valid_version(v)
  return type(v) == "string" and #v <= 20 and v:match("^%d+%.%d+%.%d+$") ~= nil
end

--- Установленная версия (файл VERSION рядом с lib/).
function M.installed(conf)
  local v = (util.read_file(conf.SHARE_DIR .. "/VERSION", 64) or ""):match("^([^\r\n]*)")
  return M.valid_version(v) and v or nil
end

--- Версия, к которой можно вернуться кнопкой: каталог xray-panel.old с её файлами
--- веб-сервера и автозапуска (.saved) оставляет install.sh. Если в той версии кнопок
--- обновления ещё нет (до 1.5.0), второе значение — команда для возврата по SSH.
function M.previous(conf)
  local old = conf.SHARE_DIR .. ".old"
  if not util.exists(old .. "/.saved/S85xray-panel") then return nil end
  local v = (util.read_file(old .. "/VERSION", 64) or ""):match("^([^\r\n]*)")
  if not M.valid_version(v) then return nil end
  if util.exists(old .. "/bin/job-update.sh") then return v end
  return v, "sh " .. old .. "/.saved/S85xray-panel swap"
end

---------------------------------------------------------------------------
-- Описание выпуска
---------------------------------------------------------------------------

--- Разобрать update.txt. Незнакомые ключи пропускаются: их могут добавить будущие
--- версии. Возвращает таблицу или nil, причину.
function M.parse_manifest(text)
  local m = { ru = json.array(), en = json.array() }
  for line in (tostring(text or "") .. "\n"):gmatch("(.-)\r?\n") do
    local k, v = line:match("^(%l[%w_]*)=(.*)$")
    if k == "ru" or k == "en" then
      v = util.trim((v:gsub("%c", " ")))
      if v ~= "" and #v <= 600 and #m[k] < M.MAX_NOTES then m[k][#m[k] + 1] = v end
    elseif k then
      m[k] = util.trim(v)
    end
  end
  local size = math.tointeger(tonumber(m.size))
  if not M.valid_version(m.version) or not (m.file or ""):match("^[%w._-]+%.tar%.gz$")
    or not size or size < 1 or size > M.MAX_ARCHIVE
    or not (m.sha256 or ""):match("^%x+$") or #m.sha256 ~= 64 then
    return nil, L("описание выпуска не удалось разобрать", "could not parse the release description")
  end
  return {
    version = m.version, file = m.file, size = size, sha256 = m.sha256:lower(),
    date = (m.date or ""):match("^%d%d%d%d%-%d%d%-%d%d$"),
    notes = { ru = m.ru, en = m.en },
  }
end

--- Адрес файла выпуска или nil, причина. UPDATE_URL задаёт только администратор в
--- panel.conf; http:// допустим лишь потому, что он написал его сам (своя копия выпуска).
function M.file_url(conf, name)
  local base = (conf.UPDATE_URL or ""):gsub("/+$", "")
  if not base:match("^https?://[%w._~:/?#@!$&()*+,;=%%-]+$") then
    return nil, L("в panel.conf неверный адрес UPDATE_URL", "UPDATE_URL in panel.conf is not a valid address")
  end
  return base .. "/" .. name, base:match("^http://") and "=http,https" or "=https"
end

local function http_error(code)
  if code == 404 then return L("такого файла нет (404)", "there is no such file (404)") end
  return (L("сайт ответил кодом %d", "the site answered with code %d")):format(code)
end

local function download(conf, name, path, max, time, say)
  local url, proto = M.file_url(conf, name)
  if not url then return nil, proto end
  -- GitHub дважды перенаправляет: к выпуску и к хранилищу файлов.
  return fetch.get(conf, {
    source = { url }, path = path, max = max, time = time, redirs = 5, proto = proto, say = say,
    http_error = http_error, final = function(code) return code == 404 end,
  })
end

--- Скачать описание последнего выпуска. Возвращает описание или nil, причина;
--- третье значение true — выпусков нет вообще (404).
local function latest(conf, id, say)
  local path = conf.RUN_DIR .. "/xray-panel-manifest." .. id
  local via, err, http = download(conf, M.MANIFEST, path, M.MAX_MANIFEST, 20, say)
  local text = util.read_file(path, M.MAX_MANIFEST)
  os.remove(path)
  if not via then return nil, err, http == 404 end
  local m, perr = M.parse_manifest(text)
  if not m then return nil, perr end
  return m
end

---------------------------------------------------------------------------
-- Проверка и скачивание
---------------------------------------------------------------------------

local function read_json(path)
  local v = json.decode(util.read_file(path, 65536) or "")
  return json.is_object(v) and v or nil
end

--- Узнать, есть ли новая версия панели, и запомнить ответ. Возвращает успех, итоговое
--- сообщение и строки журнала.
function M.check(conf, id, now)
  now = now or os.time()
  local log = {}
  local cur = M.installed(conf) or "?"
  local m, err, none = latest(conf, id, function(s) log[#log + 1] = s end)
  local st = m or read_json(M.paths(conf).state) or {}
  st.time = now
  st.error = nil
  st.none = none or nil
  if none then st = { time = now, none = true } end
  if not m and not none then st.error = err end
  util.write_file_atomic(M.paths(conf).state, json.encode(st))
  if none then
    return true, (L("Панель: установлена версия %s, опубликованных выпусков пока нет.", "Panel: version %s is installed; there are no published releases yet.")):format(cur), log
  elseif not m then
    return false, L("Панель: проверить обновления не удалось — ", "Panel: could not check for updates: ") .. err .. ".", log
  elseif M.newer(m.version, cur) then
    return true, (L("Панель: вышла версия %s (установлена %s).", "Panel: version %s is available (%s is installed).")):format(m.version, cur), log
  end
  return true, (L("Панель: установлена последняя версия (%s).", "Panel: the latest version is installed (%s).")):format(cur), log
end

function M.newer(a, b)
  return M.valid_version(a) and (not M.valid_version(b) or xray.compare_versions(a, b) > 0)
end

--- Скачать архив последней версии в archive_path(id) и проверить его. Возвращает:
--- true — скачан, false — ошибка, nil — обновлять нечего; сообщение; строки журнала.
function M.fetch(conf, id)
  local log = {}
  local function say(s) log[#log + 1] = s end
  local cur = M.installed(conf) or "?"
  local m, err, none = latest(conf, id, say)
  if none then return nil, L("Опубликованных выпусков панели пока нет — обновлять нечего.", "There are no published panel releases yet; nothing to update."), log end
  if not m then return false, L("Не удалось узнать, какая версия последняя: ", "Could not find out the latest version: ") .. err .. ".", log end
  if not M.newer(m.version, cur) then
    return nil, (L("Установлена последняя версия панели (%s) — обновлять нечего.", "The latest panel version is installed (%s); there is nothing to update.")):format(cur), log
  end
  say((L("Последняя версия — %s, скачиваю %s (%d КБ)", "The latest version is %s, downloading %s (%d KB)")):format(m.version, m.file, m.size // 1024))
  local path = M.archive_path(conf, id)
  local via, derr = download(conf, m.file, path, M.MAX_ARCHIVE, 180, say)
  if not via then
    os.remove(path)
    return false, L("Не удалось скачать новую версию: ", "Could not download the new version: ") .. derr .. ".", log
  end
  local sum = util.capture({ "sha256sum", path }):match("^(%x+)")
  if util.file_size(path) ~= m.size or sum ~= m.sha256 then
    os.remove(path)
    return false, L("Скачанный архив повреждён (не совпала контрольная сумма) — повторите позже.", "The downloaded archive is damaged (checksum mismatch): try again later."), log
  end
  return true, (L("Скачано %s, контрольная сумма совпала", "Downloaded %s, the checksum matches")):format(fetch.via_text(via)), log
end

---------------------------------------------------------------------------
-- Пакеты
---------------------------------------------------------------------------

-- «libc, libcurl (>= 8.0) | libcurl4» -> { "libc", "libcurl", "libcurl4" }
local function names(v)
  local out = {}
  for part in v:gmatch("[^,|]+") do
    local n = part:match("^%s*([%w.+_-]+)")
    if n then out[#out + 1] = n end
  end
  return out
end

--- База opkg (файл status): имя -> { version, depends, provides } установленных пакетов.
function M.parse_status(text)
  local pkgs, cur = {}, nil
  for line in ((text or "") .. "\n"):gmatch("(.-)\r?\n") do
    local k, v = line:match("^(%u[%w-]*): *(.*)$")
    if k == "Package" then
      cur = { name = v, depends = {}, provides = {} }
    elseif not cur then
      cur = nil
    elseif k == "Version" then
      cur.version = v
    elseif k == "Depends" then
      cur.depends = names(v)
    elseif k == "Provides" then
      cur.provides = names(v)
    elseif k == "Status" and v:match("^%S+ %S+ installed$") then
      pkgs[cur.name] = cur
    end
  end
  return pkgs
end

--- Установленные пакеты, которые нужны панели, вместе с библиотеками (без основы
--- Entware): имя -> true.
local function needed(pkgs)
  local by_virtual = {}
  for name, p in pairs(pkgs) do
    for _, v in ipairs(p.provides) do by_virtual[v] = by_virtual[v] or name end
  end
  local queue, need = {}, {}
  local function want(name)
    if not pkgs[name] then name = by_virtual[name] end
    if name and not need[name] and not M.BASE_PACKAGES[name] then
      need[name] = true
      queue[#queue + 1] = name
    end
  end
  for _, name in ipairs(M.PANEL_PACKAGES) do want(name) end
  for name in pairs(pkgs) do
    if name:match("^lighttpd%-mod%-") then want(name) end
  end
  while #queue > 0 do
    for _, d in ipairs(pkgs[table.remove(queue)].depends) do want(d) end
  end
  return need
end

--- То же с версиями, по алфавиту: { "curl 8.23.0-1", … } — для отчёта.
function M.package_versions(status)
  local pkgs = M.parse_status(status)
  local out = {}
  for name in pairs(needed(pkgs)) do out[#out + 1] = name .. " " .. (pkgs[name].version or "?") end
  table.sort(out)
  return out
end

--- Что из нужного панели можно обновить: список { name, old, new }.
--- status — база opkg, upgradable — вывод «opkg list-upgradable».
function M.package_plan(status, upgradable)
  local need = needed(M.parse_status(status))
  local plan = {}
  for line in (upgradable or ""):gmatch("[^\r\n]+") do
    local name, old, new = line:match("^([%w.+_-]+) %- ([%w.~+:_-]+) %- ([%w.~+:_-]+)$")
    if name and need[name] then plan[#plan + 1] = { name = name, old = old, new = new } end
  end
  table.sort(plan, function(a, b) return a.name < b.name end)
  return plan
end

--- Запомнить план для интерфейса.
function M.save_packages(conf, plan, now)
  local list = json.array()
  for i, p in ipairs(plan) do list[i] = json.obj("name", p.name, "old", p.old, "new", p.new) end
  return util.write_file_atomic(M.paths(conf).packages, json.encode(json.obj("time", now or os.time(), "list", list)))
end

---------------------------------------------------------------------------
-- Для интерфейса
---------------------------------------------------------------------------

--- Новая версия панели, о которой уже известно (по последней проверке), или nil.
function M.available(conf, installed)
  local st = read_json(M.paths(conf).state)
  return st and M.newer(st.version, installed) and st.version or nil
end

--- Вкладка «Обновления»: панель и пакеты.
function M.summary(conf, installed, lang)
  local st = read_json(M.paths(conf).state)
  local check = json.null
  if st then
    local new = M.newer(st.version, installed)
    local notes = new and json.is_object(st.notes) and st.notes[lang] or nil
    check = {
      time = st.time, error = st.error, none = st.none == true,
      available = new and st.version or nil,
      date = new and st.date or nil,
      size = new and st.size or nil,
      notes = json.array(json.is_array(notes) and notes or {}),
    }
  end
  local pk = read_json(M.paths(conf).packages)
  local packages = json.null
  if pk and json.is_array(pk.list) then
    -- Пакеты могли обновить и по SSH: показать только то, что ещё не обновлено.
    local pkgs = M.parse_status(util.read_file(conf.OPKG_STATUS))
    local list = json.array()
    for _, p in ipairs(pk.list) do
      if pkgs[p.name] and pkgs[p.name].version == p.old then list[#list + 1] = p end
    end
    packages = { time = pk.time, list = list }
  end
  local previous, back_by_ssh = M.previous(conf)
  return {
    panel = { version = installed, previous = previous, back_by_ssh = back_by_ssh, check = check },
    packages = packages,
    auto_hours = conf:num("UPDATE_CHECK_HOURS"),
  }
end

return M
