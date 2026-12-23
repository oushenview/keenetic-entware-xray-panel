-- xray.lua — состояние Xray: процесс, версия ядра (с кэшем), журнал,
-- особенности скрипта запуска S24xray.

local json = require("json")
local util = require("util")
local sysinfo = require("sysinfo")
local redact = require("redact")

local M = {}

-- Фрагментация TCP в finalmask появилась в Xray v26.3.27.
M.FINALMASK_FRAGMENT_MIN = "26.3.27"
-- Адрес сервера прямо в "settings" выхода (без vnext) — с v25.9.11.
M.FLAT_OUTBOUND_MIN = "25.9.11"

--- "Xray 26.10.29 (Xray, Penetrates Everything.) ..." -> "26.10.29".
function M.parse_version(out)
  if type(out) ~= "string" then return nil end
  return out:match("Xray%s+v?(%d+%.%d+%.%d+)")
end

--- Сравнить версии вида 26.10.29 (суффикс пакета -1 игнорируется).
function M.compare_versions(a, b)
  local function parts(v)
    local t = {}
    v = tostring(v or ""):gsub("%-%d+$", "")
    for n in v:gmatch("%d+") do t[#t + 1] = tonumber(n) end
    return t
  end
  local pa, pb = parts(a), parts(b)
  for i = 1, math.max(#pa, #pb) do
    local x, y = pa[i] or 0, pb[i] or 0
    if x ~= y then return x < y and -1 or 1 end
  end
  return 0
end

function M.supports_finalmask(version)
  return version ~= nil and M.compare_versions(version, M.FINALMASK_FRAGMENT_MIN) >= 0
end

--- Ядро ещё не понимает плоскую запись сервера (config_builder.build). Версия
--- неизвестна — считаем ядро новым: версии после 26.11.9 понимают только её.
function M.needs_nested(version)
  return version ~= nil and M.compare_versions(version, M.FLAT_OUTBOUND_MIN) < 0
end

local function cache_path(conf)
  return conf.RUN_DIR .. "/xray-panel-version.cache"
end

--- Версия бинарника Xray. Запуск 34-МБ Go-бинарника на MIPS дорогой,
--- поэтому результат кэшируется в /tmp по ключу «путь|размер|mtime».
--- Неудача помнится не дольше 10 минут: могло просто не хватить памяти.
--- Во время работы задачи (обновление ядра) бинарник не запускается.
function M.binary_version(conf, path, busy)
  if not util.exists(path) then return nil end
  local cache = util.read_file(cache_path(conf)) or ""
  local prefix = path .. "|"
  if busy then
    for line in cache:gmatch("[^\n]+") do
      local k, v = line:match("^(.-)\t(.*)$")
      if k and k:sub(1, #prefix) == prefix then return v ~= "" and v or nil end
    end
    return nil
  end
  local key = prefix .. tostring(util.file_size(path) or 0) .. "|" .. tostring(util.mtime(path) or 0)
  local failed = ("%s|failed%d"):format(key, (sysinfo.uptime_seconds(conf.PROC_DIR) or 0) // 600)
  for line in cache:gmatch("[^\n]+") do
    local k, v = line:match("^(.-)\t(.*)$")
    if k == key and v ~= "" then return v end
    if k == failed then return nil end
  end
  local out = util.capture({ path, "version" }, { stderr = true })
  local ver = M.parse_version(out)
  local keep = {}
  for line in cache:gmatch("[^\n]+") do
    local k = line:match("^(.-)\t")
    if k and k:sub(1, #prefix) ~= prefix and #keep < 4 then keep[#keep + 1] = line end
  end
  keep[#keep + 1] = (ver and key or failed) .. "\t" .. (ver or "")
  util.write_file_atomic(cache_path(conf), table.concat(keep, "\n") .. "\n")
  return ver
end

--- Состояние процесса Xray.
function M.status(conf)
  local proc = conf.PROC_DIR
  local pid = sysinfo.find_xray_pid(proc, conf.XRAY_PIDFILE)
  local st = { running = pid ~= nil, pid = pid,
    listen_tcp = sysinfo.listening(proc, conf.SOCKS_HOST, conf.SOCKS_PORT) }
  if pid then
    local ps = sysinfo.parse_status(util.read_file(proc .. "/" .. pid .. "/status"))
    st.rss_kb = ps.vmrss_kb
    st.hwm_kb = ps.vmhwm_kb
    st.uptime_sec = sysinfo.process_uptime(proc, pid)
  end
  return st
end

local ESC = string.char(27)

--- Последние n строк журнала Xray без ANSI-цветов и секретов.
function M.log_tail(conf, n)
  local lines, size = util.tail_lines(conf.XRAY_LOG, n, 131072)
  if not lines then return {}, 0, false end
  for i, l in ipairs(lines) do
    lines[i] = redact.text((l:gsub(ESC .. "%[[%d;]*m", "")))
  end
  return lines, size, true
end

-- Пометка в S24xray, созданном панелью из etc/S24xray.in: такой скрипт
-- uninstall.sh --all удаляет, а чужой — нет.
M.INIT_MARKER = "Создан панелью keenetic-entware-xray-panel" -- i18n-ok: не переводить (по ней узнаётся S24xray панели)

--- Значение переменной из скрипта запуска: GOMEMLIMIT="24MiB" -> "24MiB".
--- Только безопасные символы — значение показывается в интерфейсе.
local function init_value(text, name)
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    if not line:match("^%s*#") then
      local v = line:match("%f[%w_]" .. name .. "=[\"']?([%w%.]+)")
      if v then return v end
    end
  end
  return nil
end

--- Особенности скрипта запуска: режим (-confdir / -c) и лимиты памяти.
function M.init_info(conf)
  local text = util.read_file(conf.XRAY_INIT, 65536)
  if not text then return { exists = false } end
  local mode = "unknown"
  if text:find("-confdir", 1, true) then
    mode = "confdir"
  elseif text:find("%-config[%s=]") or text:find("%-c%s") then
    mode = "config"
  end
  return {
    exists = true,
    mode = mode,
    gomemlimit = text:find("GOMEMLIMIT", 1, true) ~= nil,
    gogc = text:find("GOGC", 1, true) ~= nil,
    gomemlimit_value = init_value(text, "GOMEMLIMIT"),
    gogc_value = init_value(text, "GOGC"),
    by_panel = text:find(M.INIT_MARKER, 1, true) ~= nil,
    -- rc.func запускает сервис, только если здесь yes.
    enabled = (init_value(text, "ENABLED") or "yes") == "yes",
    -- Без PID-файла сторож не отличит падение Xray от остановки командой stop.
    pidfile = (conf.XRAY_PIDFILE ~= nil and text:find(conf.XRAY_PIDFILE, 1, true) ~= nil)
      or text:find("PIDFILE", 1, true) ~= nil,
  }
end

local WD_STATES = {
  ok = true, busy = true, idle = true, stopped = true, suspect = true, gave_up = true, restarted = true,
  blocked = true,
}

-- Причины перезапуска: процесс завершился, не слушал порт, не запустился при
-- включении роутера.
local WD_REASONS = { dead = true, port = true, boot = true }

--- Состояние сторожа Xray (bin/log-guard.sh) из /tmp/xray-panel-watchdog.state.
function M.watchdog_status(conf, now)
  now = now or os.time()
  local interval = math.tointeger(tonumber(conf.WATCHDOG_INTERVAL)) or 60
  if interval < 0 then interval = 0 end
  if interval > 0 and interval < 10 then interval = 10 end
  local res = { enabled = interval > 0, interval = interval }
  if not res.enabled then return res end
  local text = util.read_file(conf.RUN_DIR .. "/xray-panel-watchdog.state", 4096) or ""
  local st = {}
  for k, v in text:gmatch("([%w_]+)=([^\n]*)") do st[k] = v end
  res.state = WD_STATES[st.state] and st.state or nil
  res.checked = math.tointeger(tonumber(st.checked))
  local last = math.tointeger(tonumber(st.last_restart))
  res.last_restart = (last and last > 0) and last or nil
  res.last_reason = WD_REASONS[st.last_reason] and st.last_reason or nil
  local n = 0
  for t in (st.restarts or ""):gmatch("%d+") do
    if now - tonumber(t) < 3600 then n = n + 1 end
  end
  res.restarts_hour = n
  res.gave_up = st.gave_up == "1"
  -- Не отмечался дольше трёх интервалов — фоновый процесс не работает.
  res.stale = res.checked == nil or now - res.checked > interval * 3 + 30
  local lines = util.tail_lines(conf.RUN_DIR .. "/xray-panel-watchdog.log", 5, 8192)
  res.events = redact.lines(lines or {})
  return res
end

--- Последние n событий журнала сторожа, в которых есть хоть одна из меток.
function M.guard_events(conf, marks, n)
  local events = json.array()
  for _, l in ipairs(util.tail_lines(conf.RUN_DIR .. "/xray-panel-watchdog.log", 200, 16384) or {}) do
    for _, mark in ipairs(marks) do
      if l:find(mark, 1, true) then
        events[#events + 1] = l
        break
      end
    end
  end
  while #events > n do table.remove(events, 1) end
  return events
end

--- Что за последние сутки возвращено из резервной копии: { config, core, panel,
--- packages } (true или nil) либо nil. config и core возвращает сторож, если Xray не
--- запускался (job.sh watchdog), panel и packages — S85xray-panel, если обновление
--- прервалось. Время — по работе роутера: после отключения питания часы отстают.
function M.recent_repair(conf)
  local text = util.read_file(conf.RUN_DIR .. "/xray-panel-repair.state", 256)
  if not text then return nil end
  local at = tonumber(text:match("uptime=(%d+)"))
  local up = sysinfo.uptime_seconds(conf.PROC_DIR)
  if not at or not up or up - at >= 86400 then return nil end
  local what = {}
  for word in (text:match("what=([%l ]*)") or ""):gmatch("%l+") do what[word] = true end
  return what
end

--- Посторонние *.json рядом с config.json: при запуске с -confdir Xray
--- склеивает их все, и проверка одного config.json не равна реальному запуску.
function M.confdir_extras(conf)
  local dir = util.dirname(conf.XRAY_CONFIG)
  local own = util.basename(conf.XRAY_CONFIG)
  local out = {}
  for _, name in ipairs(util.list_dir(dir)) do
    if name ~= own and name:match("%.json$") then out[#out + 1] = name end
  end
  return out
end

--- Версия пакета из базы opkg (без запуска opkg).
function M.opkg_version(conf, pkg)
  local text = util.read_file(conf.OPKG_STATUS)
  if not text then return nil end
  local current
  for line in (text .. "\n"):gmatch("(.-)\n") do
    if line == "" then
      current = nil
    elseif line:sub(1, 9) == "Package: " then
      current = line:sub(10)
    elseif current == pkg and line:sub(1, 9) == "Version: " then
      return line:sub(10)
    end
  end
  return nil
end

return M
