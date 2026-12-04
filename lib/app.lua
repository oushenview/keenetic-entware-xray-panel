-- app.lua — маршрутизация и обработчики API панели.
--
-- Все ответы: {"ok": true, "data": …} или
--             {"ok": false, "error": {"code": …, "message": …, "details": […]}}.
-- GET — только чтение. POST — требуют X-Requested-With: xray-panel и
-- Content-Type: application/json (иначе 403), тело не больше 64 КБ.

local json = require("json")
local util = require("util")
local conf_mod = require("conf")
local http = require("http")
local vless = require("vless")
local builder = require("config_builder")
local sysinfo = require("sysinfo")
local xray = require("xray")
local ndm = require("ndm")
local jobs = require("jobs")
local redact = require("redact")
local report = require("report")
local sub = require("sub")

local M = {}

M.VERSION = "1.3.0"

local BUSY_MSG = "Сейчас выполняется другая операция. Дождитесь её завершения."

local ApiError = {}

local function fail(status, code, message, details)
  error(setmetatable({ status = status, code = code, message = message, details = details }, ApiError), 0)
end

local function err_payload(code, message, details)
  local e = { code = code, message = message }
  if details and #details > 0 then e.details = json.array(details) end
  return { ok = false, error = e }
end

local function socks_opts(c)
  return { socks_host = c.SOCKS_HOST, socks_port = c:num("SOCKS_PORT") }
end

local function read_current_config(c)
  local text = util.read_file(c.XRAY_CONFIG, 262144)
  if not text then return nil, nil, "Файл конфига не найден: " .. c.XRAY_CONFIG end
  local cfg, err = json.decode(text, { comments = true })
  if not cfg then return nil, text, "config.json не читается как JSON: " .. err end
  return cfg, text
end

local function panel_version(c)
  local v = util.read_file(c.SHARE_DIR .. "/VERSION", 64)
  v = v and util.trim(v) or ""
  return v ~= "" and v or M.VERSION
end

local function job_summary(st)
  if not st then return json.null end
  return {
    id = st.id, kind = st.kind, status = st.status, step = st.step,
    message = st.message, started = st.started, finished = st.finished,
  }
end

local function start_job(c, kind, candidate)
  local id, err = jobs.start(c, kind, candidate)
  if not id then
    if err == "busy" then fail(409, "busy", BUSY_MSG) end
    fail(500, "spawn", err or "Не удалось запустить задачу")
  end
  return 200, { job_id = id }
end

---------------------------------------------------------------------------
-- GET
---------------------------------------------------------------------------

--- Журнал Xray лежит в оперативной памяти. Больше лимита — обрезать сразу
--- (log-guard.sh --once, без пользовательских данных): так он не растёт и
--- при выключенном стороже (LOG_GUARD_INTERVAL=0), пока панель открыта.
local function trim_xray_log(c)
  local size = util.file_size(c.XRAY_LOG)
  if size and size > c:num("XRAY_LOG_MAX_KB") * 1024 then
    util.capture({ c.SH_BIN, c.SHARE_DIR .. "/bin/log-guard.sh", "--once" })
  end
end

--- Лимиты памяти Xray, которые панель пишет в новый S24xray и использует
--- при проверке конфига: из panel.conf или (auto) по объёму памяти роутера.
local function effective_limits(c, memory)
  local p = sysinfo.mem_profile(memory and memory.ram_total_kb)
  local auto = true
  local gm, gc = c.XRAY_GOMEMLIMIT, c.XRAY_GOGC
  if gm ~= nil and gm ~= "" and gm ~= "auto" then p.gomemlimit = gm; auto = false end
  if gc ~= nil and gc ~= "" and gc ~= "auto" then p.gogc = gc; auto = false end
  p.auto = auto
  return p
end

local function h_status(ctx)
  local c = ctx.conf
  trim_xray_log(c)
  local busy = jobs.busy(c)
  local xs = xray.status(c)
  xs.binary_exists = util.exists(c.XRAY_BIN)
  xs.version = xray.binary_version(c, c.XRAY_BIN, busy)
  xs.finalmask_supported = xray.supports_finalmask(xs.version)

  local cfg, _, cfg_err = read_current_config(c)
  local server = cfg and builder.summary(cfg) or nil
  local subinfo = sub.status_info(c, cfg)
  if server and subinfo and subinfo.server_name then server.sub_name = subinfo.server_name end

  local bak = c.XRAY_CONFIG .. ".bak"
  local cfg_backup = { exists = util.exists(bak) }
  if cfg_backup.exists then
    cfg_backup.mtime = util.mtime(bak)
    local bcfg = json.decode(util.read_file(bak, 262144) or "", { comments = true })
    local bs = bcfg and builder.summary(bcfg)
    if bs then
      cfg_backup.address = bs.address
      cfg_backup.port = bs.port
    end
  end
  local core_bak = c.XRAY_BIN .. ".bak"
  local core_backup = { exists = util.exists(core_bak) }
  if core_backup.exists then core_backup.mtime = util.mtime(core_bak) end

  local warnings = json.array()
  local function W(m) warnings[#warnings + 1] = m end
  local memory = sysinfo.memory(c.PROC_DIR)
  local profile = effective_limits(c, memory)
  local init = xray.init_info(c)
  xs.init_limits = init.exists and {
    gomemlimit = init.gomemlimit_value, gogc = init.gogc_value, by_panel = init.by_panel,
  } or json.null
  local watchdog = xray.watchdog_status(c)
  watchdog.pidfile = init.exists and init.pidfile or false
  if watchdog.enabled and watchdog.gave_up then
    W("Xray падает снова и снова: сторож за последний час уже перезапускал его и больше не "
      .. "перезапускает. Причину ищите в журнале Xray ниже; когда исправите — нажмите "
      .. "«Перезапустить Xray», и сторож снова начнёт следить.")
  end
  if not xs.binary_exists then
    W("Ядро Xray не установлено (нет " .. c.XRAY_BIN .. "). Установите его на вкладке «Ядро» "
      .. "кнопкой «Установить ядро».")
  end
  if not init.exists then
    W("Нет скрипта автозапуска Xray " .. c.XRAY_INIT .. ": без него Xray не запустится после "
      .. "перезагрузки роутера. Панель создаст его на вкладке «Ядро».")
  elseif not init.gomemlimit then
    W(("В скрипте запуска %s не задан GOMEMLIMIT: без лимита Xray со временем может занять "
      .. "слишком много памяти. Для этого роутера (%d МБ) подойдут GOMEMLIMIT=\"%s\" и GOGC=\"%s\". "
      .. "Не запускайте «opkg upgrade» для всех пакетов — он заменяет этот скрипт стандартным.")
      :format(c.XRAY_INIT, profile.class, profile.gomemlimit, profile.gogc))
  end
  if init.mode ~= "config" then
    local extras = xray.confdir_extras(c)
    if #extras > 0 then
      W(("Рядом с config.json лежат другие файлы *.json (%s). Xray, запущенный с -confdir, "
        .. "склеит их все, а панель управляет только config.json."):format(table.concat(extras, ", ")))
    end
  end
  if server and server.finalmask.enabled and xs.version and not xs.finalmask_supported then
    W(("Ядро Xray %s не поддерживает фрагментацию finalmask (нужна версия %s или новее) — "
      .. "сейчас она не работает."):format(xs.version, xray.FINALMASK_FRAGMENT_MIN))
  end
  for _, msg in ipairs(subinfo and subinfo.warnings or {}) do W(msg) end

  return 200, {
    panel = { version = panel_version(c) },
    time = os.time(),
    busy = busy,
    xray = xs,
    proxy = ndm.proxy_status(c),
    server = server or json.null,
    config_error = cfg_err,
    memory = memory or json.null,
    mem_profile = profile,
    backups = { config = cfg_backup, core = core_backup },
    log = { size = util.file_size(c.XRAY_LOG) or 0, max_kb = c:num("XRAY_LOG_MAX_KB") },
    watchdog = watchdog,
    job = job_summary(jobs.read(c, false)),
    warnings = warnings,
  }
end

--- Отчёт для диагностики: текст без секретов (lib/report.lua).
local function h_report(ctx)
  local _, st = h_status(ctx)
  return 200, {
    text = report.build(ctx.conf, st),
    filename = os.date("xray-panel-report-%Y%m%d-%H%M.txt"),
  }
end

local function h_logs(ctx)
  local n = math.tointeger(tonumber(ctx.req.query.lines) or 50) or 50
  if n < 1 then n = 1 end
  if n > 500 then n = 500 end
  trim_xray_log(ctx.conf)
  local lines, size, exists = xray.log_tail(ctx.conf, n)
  return 200, { lines = json.array(lines), size = size or 0, exists = exists, path = ctx.conf.XRAY_LOG }
end

local function h_config_get(ctx)
  local c = ctx.conf
  local text = util.read_file(c.XRAY_CONFIG, 262144)
  if not text then fail(404, "no_config", "Файл конфига не найден: " .. c.XRAY_CONFIG) end
  return 200, { text = text, size = #text, mtime = util.mtime(c.XRAY_CONFIG), path = c.XRAY_CONFIG }
end

local function h_core(ctx)
  local c = ctx.conf
  local busy = jobs.busy(c)
  local version = xray.binary_version(c, c.XRAY_BIN, busy)
  local bak = c.XRAY_BIN .. ".bak"
  local backup = { exists = util.exists(bak) }
  if backup.exists then
    backup.mtime = util.mtime(bak)
    backup.version = xray.binary_version(c, bak, busy)
  end
  local opkg_ver = xray.opkg_version(c, "xray-core")
  return 200, {
    version = version,
    binary = c.XRAY_BIN,
    binary_exists = util.exists(c.XRAY_BIN),
    init = c.XRAY_INIT,
    init_exists = xray.init_info(c).exists,
    opkg_version = opkg_ver,
    mismatch = (version ~= nil and opkg_ver ~= nil and xray.compare_versions(version, opkg_ver) ~= 0),
    backup = backup,
    last_check = jobs.core_check(c) or json.null,
    finalmask_min = xray.FINALMASK_FRAGMENT_MIN,
    finalmask_supported = xray.supports_finalmask(version),
    busy = busy,
  }
end

local function h_job(ctx)
  return 200, { job = jobs.read(ctx.conf, true, 300) or json.null }
end

---------------------------------------------------------------------------
-- POST: проверка туннеля
---------------------------------------------------------------------------

local curl_error = util.curl_error

local function probe_result(kv, prefix)
  local ip_rc = tonumber(kv[prefix .. "_ip_rc"])
  local url_rc = tonumber(kv[prefix .. "_url_rc"])
  local code = tonumber(kv[prefix .. "_http_code"]) or 0
  local t = tonumber(kv[prefix .. "_time"])
  local ip = kv[prefix .. "_ip"]
  if ip and not ip:match("^[%x%.:]+$") then ip = nil end
  local r = {
    ip = ip,
    ip_ok = (ip_rc == 0 and ip ~= nil),
    url_ok = (url_rc == 0 and code > 0),
    http_code = code,
    time_ms = t and math.floor(t * 1000 + 0.5) or nil,
  }
  r.ok = r.ip_ok or r.url_ok
  if not r.ip_ok then r.ip_error = (ip_rc == 0) and "сервис вернул не IP-адрес" or curl_error(ip_rc) end
  if not r.url_ok then r.url_error = curl_error(url_rc) end
  return r
end

local function h_tunnel_check(ctx)
  local c = ctx.conf
  if not util.exists(c.CURL_BIN) then
    fail(503, "no_curl", "Для проверки нужен curl: установите его командой opkg install curl")
  end
  local out = util.capture({ c.SH_BIN, c.SHARE_DIR .. "/bin/tunnel-check.sh" })
  local kv = {}
  for line in out:gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k then kv[k] = v end
  end
  local iface = probe_result(kv, "iface")
  local socks = probe_result(kv, "socks")
  local xs = xray.status(c)
  local verdict, message
  if iface.ok and socks.ok then
    verdict = "ok"
    message = "Туннель работает" .. (iface.ip and (": внешний IP " .. iface.ip) or "")
  elseif not xs.running then
    verdict = "xray_down"
    message = "Xray не запущен — перезапустите его или проверьте журнал."
  elseif socks.ok and not iface.ok then
    verdict = "proxy0"
    message = "Xray и сервер работают, но трафик через Proxy0 не проходит. "
      .. "Проверьте, что подключение Proxy0 включено в веб-интерфейсе Keenetic."
  elseif iface.ok and not socks.ok then
    verdict = "partial"
    message = "Через Proxy0 трафик идёт, но прямая проверка через SOCKS не прошла — загляните в журнал Xray."
  else
    verdict = "server"
    message = "Xray не может достучаться до сервера. Проверьте ссылку или сервер, загляните в журнал Xray."
  end
  return 200, {
    verdict = verdict,
    message = message,
    iface = iface,
    socks = socks,
    device = c.PROXY_TUN_DEV,
    check_url = c.CHECK_URL,
  }
end

---------------------------------------------------------------------------
-- POST: конфиг
---------------------------------------------------------------------------

local function h_link_parse(ctx)
  local link, err = vless.parse(ctx.body.link)
  if not link then fail(400, "bad_link", err) end
  local cfg = read_current_config(ctx.conf)
  return 200, {
    server = vless.display(link),
    warnings = json.array(link.warnings),
    finalmask = builder.finalmask_defaults(cfg),
    replaces_custom = json.array(cfg and builder.custom_parts(cfg) or {}),
  }
end

--- Собрать кандидата из ссылки или JSON и проверить инварианты.
local function build_candidate(ctx)
  local c, body = ctx.conf, ctx.body
  local text, cfg
  local warnings = {}
  if body.mode == "link" then
    local link, err = vless.parse(body.link)
    if not link then fail(400, "bad_link", err) end
    local fm, ferr = builder.normalize_finalmask(body.finalmask)
    if not fm then fail(400, "bad_finalmask", ferr) end
    cfg = builder.build(link, fm, socks_opts(c))
    local enc = json.encode(cfg, { indent = "  " })
    if not enc then fail(500, "encode", "Не удалось собрать конфиг") end
    text = enc .. "\n"
    for _, w in ipairs(link.warnings) do warnings[#warnings + 1] = w end
  elseif body.mode == "json" then
    text = body.text
    if type(text) ~= "string" or util.trim(text) == "" then fail(400, "bad_json", "Конфиг пустой") end
    if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
    local derr
    cfg, derr = json.decode(text, { comments = true })
    if not cfg then fail(400, "bad_json", "Ошибка в JSON: " .. derr) end
  else
    fail(400, "bad_mode", "Не указан режим: ссылка или JSON")
  end

  local errs, warns = builder.validate(cfg, socks_opts(c))
  for _, w in ipairs(warns) do warnings[#warnings + 1] = w end
  if #errs > 0 then fail(422, "invariants", "Конфиг нарушает обязательные правила панели", errs) end

  local version = xray.binary_version(c, c.XRAY_BIN, jobs.busy(c))
  local fm = builder.extract_finalmask(cfg)
  if fm.enabled and version and not xray.supports_finalmask(version) then
    warnings[#warnings + 1] = ("Ядро Xray %s не поддерживает фрагментацию finalmask (нужна %s или новее): "
      .. "конфиг запустится, но без фрагментации."):format(version, xray.FINALMASK_FRAGMENT_MIN)
  end
  return text, warnings
end

local function h_config_test(ctx)
  local c = ctx.conf
  local text, warnings = build_candidate(ctx)
  if jobs.busy(c) then fail(409, "busy", BUSY_MSG) end
  local result, out = jobs.test_sync(c, text)
  if result == "busy" then fail(409, "busy", BUSY_MSG) end
  if result == "error" then fail(500, "test_error", "Не удалось выполнить проверку", { out }) end
  return 200, { passed = (result == "ok"), output = out, warnings = json.array(warnings) }
end

local function h_config_apply(ctx)
  local c = ctx.conf
  local text, warnings = build_candidate(ctx)
  local _, data = start_job(c, "apply", text)
  data.warnings = json.array(warnings)
  return 200, data
end

local function h_config_rollback(ctx)
  local c = ctx.conf
  if not util.exists(c.XRAY_CONFIG .. ".bak") then
    fail(409, "no_backup", "Резервной копии конфига (config.json.bak) нет")
  end
  return start_job(c, "rollback-config")
end

local function h_restart(ctx)
  return start_job(ctx.conf, "restart")
end

local function h_logs_clear(ctx)
  local c = ctx.conf
  if util.exists(c.XRAY_LOG) then
    local f = io.open(c.XRAY_LOG, "wb")
    if not f then fail(500, "log_clear", "Не удалось очистить журнал") end
    f:close()
  end
  return 200, { cleared = true }
end

---------------------------------------------------------------------------
-- POST: ядро
---------------------------------------------------------------------------

local function h_core_check(ctx)
  return start_job(ctx.conf, "core-check")
end

local function h_core_upgrade(ctx)
  return start_job(ctx.conf, "core-upgrade")
end

--- Установить пакет xray-core и/или скрипт автозапуска — только то, чего нет.
local function h_core_install(ctx)
  return start_job(ctx.conf, "core-install")
end

local function h_core_rollback(ctx)
  local c = ctx.conf
  if not util.exists(c.XRAY_BIN .. ".bak") then
    fail(409, "no_backup", "Резервной копии ядра (xray.bak) нет")
  end
  return start_job(c, "core-rollback")
end

local function h_core_backup_delete(ctx)
  local c = ctx.conf
  if not util.exists(c.XRAY_BIN .. ".bak") then
    fail(409, "no_backup", "Резервной копии ядра (xray.bak) нет")
  end
  return start_job(c, "core-delete-backup")
end

---------------------------------------------------------------------------
-- Подписка (lib/sub.lua)
---------------------------------------------------------------------------

local function h_sub(ctx)
  local data = sub.summary(ctx.conf, (read_current_config(ctx.conf)))
  data.busy = jobs.busy(ctx.conf)
  return 200, data
end

--- Подключить подписку или сменить её адрес. Адрес передаётся задаче через
--- файл (xray-panel-candidate.<id>.json, 600) — не через аргументы.
local function h_sub_set(ctx)
  local url, err = sub.validate_url(ctx.body.url)
  if not url then fail(400, "bad_url", err) end
  return start_job(ctx.conf, "sub-set", json.encode(json.obj("url", url)))
end

local function need_sub(c)
  local d, err = sub.load(c)
  if not d then fail(409, "no_sub", err or "Подписка не подключена") end
  return d
end

local function h_sub_update(ctx)
  need_sub(ctx.conf)
  return start_job(ctx.conf, "sub-update")
end

local function h_sub_delete(ctx)
  if not sub.exists(ctx.conf) then fail(409, "no_sub", "Подписка не подключена") end
  return start_job(ctx.conf, "sub-delete")
end

--- Переключиться на сервер подписки: тот же путь, что применение по ссылке
--- (задача apply с проверкой и автооткатом). Фрагментация — как сейчас.
local function h_sub_apply(ctx)
  local c = ctx.conf
  local d = need_sub(c)
  local key = ctx.body.key
  if not sub.valid_key(key) then fail(400, "bad_key", "Не выбран сервер") end
  local server = sub.find(d, key)
  if not server then fail(404, "no_server", "Этого сервера в подписке уже нет — обновите страницу") end
  local fragment = ctx.body.fragment
  if fragment ~= nil and type(fragment) ~= "boolean" then
    fail(400, "bad_fragment", "Поле fragment должно быть true или false")
  end
  local cfg = read_current_config(c)
  local text, fp = sub.build_config(c, server, cfg, fragment)
  if not text then fail(422, "bad_server", "Не удалось собрать конфиг для сервера «" .. server.name .. "»", { fp }) end
  local _, data = start_job(c, "apply", text)
  sub.save_active(c, server.key, fp, server.name)
  data.name = server.name
  return 200, data
end

local function h_sub_prefs(ctx)
  local c, b = ctx.conf, ctx.body
  local p = sub.load_prefs(c)
  for _, k in ipairs({ "auto_update", "auto_switch" }) do
    if b[k] ~= nil then
      if type(b[k]) ~= "boolean" then fail(400, "bad_prefs", "Поле " .. k .. " должно быть true или false") end
      p[k] = b[k]
    end
  end
  if b.exclude ~= nil then
    if not json.is_array(b.exclude) and not (json.is_object(b.exclude) and next(b.exclude) == nil) then
      fail(400, "bad_prefs", "Список исключённых серверов передан в неверном формате")
    end
    local ex = {}
    for _, k in ipairs(b.exclude) do
      if not sub.valid_key(k) then fail(400, "bad_prefs", "Неверный ключ сервера в списке исключённых") end
      ex[k] = true
    end
    p.exclude = ex
  end
  local ok, err = sub.save_prefs(c, p)
  if not ok then fail(500, "prefs", "Не удалось сохранить настройки подписки: " .. tostring(err)) end
  return 200, { prefs = { auto_update = p.auto_update, auto_switch = p.auto_switch } }
end

---------------------------------------------------------------------------
-- Маршруты
---------------------------------------------------------------------------

M.routes = {
  GET = {
    ["/status"] = h_status,
    ["/logs"] = h_logs,
    ["/config"] = h_config_get,
    ["/core"] = h_core,
    ["/job"] = h_job,
    ["/report"] = h_report,
    ["/sub"] = h_sub,
  },
  POST = {
    ["/tunnel-check"] = h_tunnel_check,
    ["/link/parse"] = h_link_parse,
    ["/config/test"] = h_config_test,
    ["/config/apply"] = h_config_apply,
    ["/config/rollback"] = h_config_rollback,
    ["/xray/restart"] = h_restart,
    ["/logs/clear"] = h_logs_clear,
    ["/core/check"] = h_core_check,
    ["/core/upgrade"] = h_core_upgrade,
    ["/core/install"] = h_core_install,
    ["/core/rollback"] = h_core_rollback,
    ["/core/backup/delete"] = h_core_backup_delete,
    ["/sub/set"] = h_sub_set,
    ["/sub/update"] = h_sub_update,
    ["/sub/delete"] = h_sub_delete,
    ["/sub/apply"] = h_sub_apply,
    ["/sub/prefs"] = h_sub_prefs,
  },
}

--- Обработать запрос. Возвращает http-статус и таблицу ответа.
function M.handle(req, conf, stdin)
  local allowed = http.allowed_hosts(conf)
  if not http.check_host(req, allowed) then
    return 403, err_payload("bad_host", "Откройте панель по её адресу: http://" .. allowed[1] .. "/")
  end

  local exists = false
  for _, tbl in pairs(M.routes) do
    if tbl[req.path] then exists = true end
  end
  if not exists then return 404, err_payload("not_found", "Неизвестный адрес API: " .. req.path) end
  local handler = M.routes[req.method] and M.routes[req.method][req.path]
  if not handler then return 405, err_payload("method", "Метод " .. req.method .. " здесь не разрешён") end

  local body = {}
  if req.method == "POST" then
    local ok, why = http.check_csrf(req, allowed)
    if not ok then
      return 403, err_payload("csrf", "Запрос отклонён защитой от подделки запросов: " .. why)
    end
    local raw, st, msg = http.read_body(req, stdin)
    if not raw then return st, err_payload("body", msg) end
    if raw ~= "" then
      local v, jerr = json.decode(raw)
      if not json.is_object(v) then
        return 400, err_payload("bad_request", "Тело запроса должно быть JSON-объектом" .. (jerr and (": " .. jerr) or ""))
      end
      body = v
    end
  end

  local ctx = { req = req, conf = conf, body = body }
  local ok, status, payload = pcall(handler, ctx)
  if ok then return status, { ok = true, data = payload } end
  local e = status
  if getmetatable(e) == ApiError then return e.status, err_payload(e.code, e.message, e.details) end
  io.stderr:write("xray-panel: internal error in " .. req.path .. ": " .. redact.text(tostring(e)) .. "\n")
  return 500, err_payload("internal", "Внутренняя ошибка панели. Подробности — в журнале /tmp/xray-panel-httpd.log")
end

--- Точка входа CGI.
function M.main()
  local ok, status, payload = pcall(function()
    local conf = conf_mod.load()
    local req = http.request()
    return M.handle(req, conf, io.stdin)
  end)
  if not ok then
    io.stderr:write("xray-panel: fatal: " .. redact.text(tostring(status)) .. "\n")
    status, payload = 500, err_payload("internal", "Внутренняя ошибка панели")
  end
  io.write(http.response(status, payload))
  io.flush()
end

return M
