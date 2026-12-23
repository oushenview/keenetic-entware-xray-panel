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
local servers = require("servers")
local sub = require("sub")
local back = require("back")
local update = require("update")
local uplink = require("uplink")
local i18n = require("i18n")
local L = i18n.L

local M = {}

M.VERSION = "1.7.0"

local function busy_msg()
  return L("Сейчас выполняется другая операция. Дождитесь её завершения.", "Another operation is in progress. Wait for it to finish.")
end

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
  if not text then return nil, nil, L("Файл конфига не найден: ", "Config file not found: ") .. c.XRAY_CONFIG end
  local cfg, err = json.decode(text, { comments = true })
  if not cfg then return nil, text, L("config.json не читается как JSON: ", "config.json is not valid JSON: ") .. err end
  return cfg, text
end

local function panel_version(c)
  return update.installed(c) or M.VERSION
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
    if err == "busy" then fail(409, "busy", busy_msg()) end
    fail(500, "spawn", err or L("Не удалось запустить задачу", "Could not start the task"))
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

  local version = panel_version(c)
  local cfg, _, cfg_err = read_current_config(c)
  local server = cfg and builder.summary(cfg) or nil
  local subinfo = sub.status_info(c, cfg)
  if server and subinfo and subinfo.server_name then
    server.sub_name, server.main_name = subinfo.server_name, subinfo.main_name
  end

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
    W(L("Xray падает снова и снова: сторож за последний час уже перезапускал его и больше не ", "Xray keeps crashing: the watchdog has already restarted it within the last hour and will not ")
      .. L("перезапускает. Причину ищите в журнале Xray ниже; когда исправите — нажмите ", "restart it again. Look for the cause in the Xray log below; once it is fixed, press ")
      .. L("«Перезапустить Xray», и сторож снова начнёт следить.", "“Restart Xray” and the watchdog will resume."))
  end
  local repair = xray.recent_repair(c)
  if repair and repair.config then
    W(L("Xray не запускался: файл config.json был испорчен — так бывает, когда пропадает питание. Сторож вернул ", "Xray did not start: config.json was damaged, as happens when the power goes out. The watchdog restored ")
      .. L("предыдущий конфиг: проверьте, тот ли сервер сейчас работает. Испорченный файл сохранён как config.json.failed.", "the previous config: check that this is the server you want. The damaged file is kept as config.json.failed."))
  end
  if repair and repair.core then
    W(L("Ядро Xray не запускалось — возможно, его обновление прервалось. Сторож вернул предыдущую версию. ", "The Xray core did not start; its upgrade may have been interrupted. The watchdog restored the previous version. ")
      .. L("opkg может показывать новую версию как установленную, хотя работает прежняя.", "opkg may show the new version as installed, although the previous one is running."))
  end
  if repair and repair.panel then
    W((L("Обновление панели прервалось — скорее всего, пропало питание. Возвращена прежняя версия (%s): ", "The panel update was interrupted; the power probably went out. The previous version (%s) is restored: ")
      .. L("всё работает как раньше, обновление можно повторить.", "everything works as before, and you can run the update again.")):format(version))
  end
  if repair and repair.packages then
    W(L("Обновление пакетов прервалось — скорее всего, пропало питание. Возвращены прежние пакеты: ", "The package upgrade was interrupted; the power probably went out. The previous packages are restored: ")
      .. L("всё работает как раньше, обновление можно повторить.", "everything works as before, and you can run the upgrade again."))
  end
  local opt = (c.OPKG_STATUS or ""):match("^(.*)/lib/opkg/status$")
  local storage = opt and sysinfo.storage(c.PROC_DIR, opt)
  if storage and storage.readonly then
    W((L("Накопитель с Entware (%s) доступен только для чтения: панель не сможет сохранить конфиг и настройки. ", "The Entware drive (%s) is read-only: the panel cannot save the config and settings. ")
      .. L("Перезагрузите роутер; если не поможет — проверьте накопитель на компьютере.", "Reboot the router; if that does not help, check the drive on a computer.")):format(opt))
  elseif storage and (storage.errors or 0) > 0 then
    W((L("На накопителе с Entware (%s) есть ошибки файловой системы (%d) — так бывает после отключений питания. ", "The Entware drive (%s) has file system errors (%d), as happens after power outages. ")
      .. L("Панель пока работает, но сохраните копию config.json и проверьте накопитель на компьютере.", "The panel still works, but save a copy of config.json and check the drive on a computer.")):format(opt, storage.errors))
  end
  if not xs.binary_exists then
    W(L("Ядро Xray не установлено (нет ", "The Xray core is not installed (") .. c.XRAY_BIN .. L("). Установите его на вкладке «Обновления» ", " is missing). Install it on the “Updates” tab ")
      .. L("кнопкой «Установить ядро».", "with the “Install the core” button."))
  elseif not xs.running and not xs.version and not busy then
    W((L("Ядро Xray не запускается: файл %s испорчен или не подходит этому роутеру. ", "The Xray core does not start: the file %s is damaged or does not suit this router. ")
      .. L("Переустановите его по SSH: opkg update && opkg install --force-reinstall xray-core", "Reinstall it over SSH: opkg update && opkg install --force-reinstall xray-core")):format(c.XRAY_BIN))
  end
  if not init.exists then
    W(L("Нет скрипта автозапуска Xray ", "The Xray startup script ") .. c.XRAY_INIT .. L(": без него Xray не запустится после ", " is missing: without it Xray will not start after ")
      .. L("перезагрузки роутера. Панель создаст его на вкладке «Обновления».", "a router reboot. The panel will create it on the “Updates” tab."))
  elseif not init.gomemlimit then
    W((L("В скрипте запуска %s не задан GOMEMLIMIT: без лимита Xray со временем может занять ", "GOMEMLIMIT is not set in the startup script %s: without a limit Xray may eventually use ")
      .. L("слишком много памяти. Для этого роутера (%d МБ) подойдут GOMEMLIMIT=\"%s\" и GOGC=\"%s\". ", "too much memory. For this router (%d MB), GOMEMLIMIT=\"%s\" and GOGC=\"%s\" are suitable. ")
      .. L("Не запускайте «opkg upgrade» для всех пакетов — он заменяет этот скрипт стандартным.", "Do not run “opkg upgrade” for all packages: it replaces this script with the stock one."))
      :format(c.XRAY_INIT, profile.class, profile.gomemlimit, profile.gogc))
  end
  if init.mode ~= "config" then
    local extras = xray.confdir_extras(c)
    if #extras > 0 then
      W((L("Рядом с config.json лежат другие файлы *.json (%s). Xray, запущенный с -confdir, ", "There are other *.json files next to config.json (%s). Xray started with -confdir ")
        .. L("склеит их все, а панель управляет только config.json.", "merges them all, while the panel manages only config.json.")):format(table.concat(extras, ", ")))
    end
  end
  if server and server.finalmask.enabled and xs.version and not xs.finalmask_supported then
    W((L("Ядро Xray %s не поддерживает фрагментацию finalmask (нужна версия %s или новее) — ", "Xray core %s does not support finalmask fragmentation (version %s or newer is required), ")
      .. L("сейчас она не работает.", "so fragmentation is not working now.")):format(xs.version, xray.FINALMASK_FRAGMENT_MIN))
  end
  for _, msg in ipairs(subinfo and subinfo.warnings or {}) do W(msg) end
  local link = uplink.status(c)
  for _, msg in ipairs(uplink.warnings(link)) do W(msg) end

  return 200, {
    panel = { version = version, update = update.available(c, version) },
    lang = i18n.get(),
    time = os.time(),
    busy = busy,
    xray = xs,
    proxy = ndm.proxy_status(c),
    server = server or json.null,
    config_error = cfg_err,
    memory = memory or json.null,
    mem_profile = profile,
    storage = storage or json.null,
    backups = { config = cfg_backup, core = core_backup },
    log = { size = util.file_size(c.XRAY_LOG) or 0, max_kb = c:num("XRAY_LOG_MAX_KB") },
    watchdog = watchdog,
    uplink = link,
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

--- Готов ли роутер работать без присмотра (lib/ready.lua). Занимает несколько секунд.
local function h_ready(ctx)
  return 200, require("ready").check(ctx.conf)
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
  if not text then fail(404, "no_config", L("Файл конфига не найден: ", "Config file not found: ") .. c.XRAY_CONFIG) end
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

local function probe_result(kv, prefix, bin)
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
  -- 60 — сайт ответил, но его сертификат не прошёл проверку: так бывает, когда после
  -- отключения питания роутер ещё не сверил дату. Сам туннель при этом работает.
  r.cert = ip_rc == 60 or url_rc == 60
  r.ok = r.ip_ok or r.url_ok or r.cert
  if not r.ip_ok then r.ip_error = (ip_rc == 0) and L("сервис вернул не IP-адрес", "the service did not return an IP address") or curl_error(ip_rc, bin) end
  if not r.url_ok then r.url_error = curl_error(url_rc, bin) end
  return r
end

local function h_tunnel_check(ctx)
  local c = ctx.conf
  if not util.exists(c.CURL_BIN) then
    fail(503, "no_curl", L("Для проверки нужен curl: установите его командой opkg install curl", "The check needs curl: install it with opkg install curl"))
  end
  local out = util.capture({ c.SH_BIN, c.SHARE_DIR .. "/bin/tunnel-check.sh" })
  local kv = {}
  for line in out:gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k then kv[k] = v end
  end
  local rc = tonumber(kv.socks_url_rc)
  if util.curl_broken(rc) then
    fail(503, "no_curl", L("Проверить туннель не получилось: ", "Could not check the tunnel: ") .. curl_error(rc, c.CURL_BIN))
  end
  local iface = probe_result(kv, "iface", c.CURL_BIN)
  local socks = probe_result(kv, "socks", c.CURL_BIN)
  local xs = xray.status(c)
  local verdict, message
  if iface.ok and socks.ok and kv.data_rc == "1" then
    verdict = "stall"
    message = L("Туннель отвечает, но данные через сервер не проходят: соединение замирает после первых килобайт. ", "The tunnel responds, but data does not get through the server: the connection stalls after the first kilobytes. ")
      .. L("Выберите другой сервер.", "Choose another server.")
  elseif iface.ok and socks.ok then
    verdict = "ok"
    message = L("Туннель работает", "The tunnel works") .. (iface.ip and (L(": внешний IP ", ": external IP ") .. iface.ip) or "")
    if iface.cert or socks.cert then
      message = message .. L(". Но сертификаты сайтов не проходят проверку — посмотрите, верны ли на роутере дата и время.", ". But site certificates fail verification: check that the date and time on the router are correct.")
    end
  elseif not xs.running then
    verdict = "xray_down"
    message = L("Xray не запущен — перезапустите его или проверьте журнал.", "Xray is not running: restart it or check the log.")
  elseif socks.ok and not iface.ok then
    verdict = "proxy0"
    message = L("Xray и сервер работают, но трафик через Proxy0 не проходит. ", "Xray and the server are working, but traffic does not pass through Proxy0. ")
      .. L("Проверьте, что подключение Proxy0 включено в веб-интерфейсе Keenetic.", "Check that the Proxy0 connection is enabled in the Keenetic web interface.")
  elseif iface.ok and not socks.ok then
    verdict = "partial"
    message = L("Через Proxy0 трафик идёт, но прямая проверка через SOCKS не прошла — загляните в журнал Xray.", "Traffic goes through Proxy0, but the direct SOCKS check failed: look at the Xray log.")
  else
    verdict = "server"
    message = L("Xray не может достучаться до сервера. Проверьте ссылку или сервер, загляните в журнал Xray.", "Xray cannot reach the server. Check the link or the server and look at the Xray log.")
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
    local opts = socks_opts(c)
    opts.nested = xray.needs_nested(xray.binary_version(c, c.XRAY_BIN, jobs.busy(c)))
    cfg = builder.build(link, fm, opts)
    local enc = json.encode(cfg, { indent = "  " })
    if not enc then fail(500, "encode", L("Не удалось собрать конфиг", "Could not build the config")) end
    text = enc .. "\n"
    for _, w in ipairs(link.warnings) do warnings[#warnings + 1] = w end
  elseif body.mode == "json" then
    text = body.text
    if type(text) ~= "string" or util.trim(text) == "" then fail(400, "bad_json", L("Конфиг пустой", "The config is empty")) end
    if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
    local derr
    cfg, derr = json.decode(text, { comments = true })
    if not cfg then fail(400, "bad_json", L("Ошибка в JSON: ", "JSON error: ") .. derr) end
  else
    fail(400, "bad_mode", L("Не указан режим: ссылка или JSON", "Mode not specified: link or JSON"))
  end

  local errs, warns = builder.validate(cfg, socks_opts(c))
  for _, w in ipairs(warns) do warnings[#warnings + 1] = w end
  if #errs > 0 then fail(422, "invariants", L("Конфиг нарушает обязательные правила панели", "The config breaks the panel's mandatory rules"), errs) end

  local version = xray.binary_version(c, c.XRAY_BIN, jobs.busy(c))
  local fm = builder.extract_finalmask(cfg)
  if fm.enabled and version and not xray.supports_finalmask(version) then
    warnings[#warnings + 1] = (L("Ядро Xray %s не поддерживает фрагментацию finalmask (нужна %s или новее): ", "Xray core %s does not support finalmask fragmentation (%s or newer is required): ")
      .. L("конфиг запустится, но без фрагментации.", "the config will start, but without fragmentation.")):format(version, xray.FINALMASK_FRAGMENT_MIN)
  end
  return text, warnings
end

local function h_config_test(ctx)
  local c = ctx.conf
  local text, warnings = build_candidate(ctx)
  if jobs.busy(c) then fail(409, "busy", busy_msg()) end
  local result, out = jobs.test_sync(c, text)
  if result == "busy" then fail(409, "busy", busy_msg()) end
  if result == "error" then fail(500, "test_error", L("Не удалось выполнить проверку", "Could not run the check"), { out }) end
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
    fail(409, "no_backup", L("Резервной копии конфига (config.json.bak) нет", "There is no config backup (config.json.bak)"))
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
    if not f then fail(500, "log_clear", L("Не удалось очистить журнал", "Could not clear the log")) end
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
    fail(409, "no_backup", L("Резервной копии ядра (xray.bak) нет", "There is no core backup (xray.bak)"))
  end
  return start_job(c, "core-rollback")
end

local function h_core_backup_delete(ctx)
  local c = ctx.conf
  if not util.exists(c.XRAY_BIN .. ".bak") then
    fail(409, "no_backup", L("Резервной копии ядра (xray.bak) нет", "There is no core backup (xray.bak)"))
  end
  return start_job(c, "core-delete-backup")
end

---------------------------------------------------------------------------
-- Обновления: панель и её пакеты (lib/update.lua, bin/job-update.sh)
---------------------------------------------------------------------------

local function h_updates(ctx)
  local c = ctx.conf
  local data = update.summary(c, panel_version(c), i18n.get())
  data.busy = jobs.busy(c)
  return 200, data
end

--- Проверить всё сразу: панель, ядро и пакеты.
local function h_updates_check(ctx)
  return start_job(ctx.conf, "updates-check")
end

local function h_panel_upgrade(ctx)
  return start_job(ctx.conf, "panel-upgrade")
end

local function h_panel_rollback(ctx)
  if not update.previous(ctx.conf) then
    fail(409, "no_backup", L("Прежней версии панели на роутере нет", "There is no previous panel version on the router"))
  end
  return start_job(ctx.conf, "panel-rollback")
end

local function h_packages_upgrade(ctx)
  return start_job(ctx.conf, "pkgs-upgrade")
end

---------------------------------------------------------------------------
-- Подписка и список серверов (lib/sub.lua, lib/servers.lua)
---------------------------------------------------------------------------

local function h_sub(ctx)
  local cfg = read_current_config(ctx.conf)
  local data = sub.summary(ctx.conf, cfg)
  data.main = back.view(ctx.conf, (sub.load_list(ctx.conf)), cfg and sub.config_fingerprint(cfg))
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
  if not d then fail(409, "no_sub", err or L("Подписка не подключена", "No subscription is connected")) end
  return d
end

local function h_sub_update(ctx)
  need_sub(ctx.conf)
  return start_job(ctx.conf, "sub-update")
end

local function h_sub_delete(ctx)
  if not sub.exists(ctx.conf) then fail(409, "no_sub", L("Подписка не подключена", "No subscription is connected")) end
  return start_job(ctx.conf, "sub-delete")
end

--- Сервер списка (своего или из подписки) по ключу из запроса.
local function need_server(ctx)
  local d, err = sub.load_list(ctx.conf)
  if not d then fail(409, "no_servers", err or L("В списке нет серверов", "There are no servers in the list")) end
  local key = ctx.body.key
  if not sub.valid_key(key) then fail(400, "bad_key", L("Не выбран сервер", "No server selected")) end
  local server = sub.find(d, key)
  if not server then fail(404, "no_server", L("Этого сервера в списке уже нет — обновите страницу", "This server is no longer in the list: reload the page")) end
  return server
end

--- Переключиться на сервер из списка: тот же путь, что применение по ссылке
--- (задача apply с проверкой и автооткатом). Фрагментация — см. sub.finalmask_for.
local function h_sub_apply(ctx)
  local c = ctx.conf
  local server = need_server(ctx)
  local fragment = ctx.body.fragment
  if fragment ~= nil and type(fragment) ~= "boolean" then
    fail(400, "bad_fragment", L("Поле fragment должно быть true или false", "The fragment field must be true or false"))
  end
  local cfg = read_current_config(c)
  local text, fp = sub.build_config(c, server, cfg, fragment)
  if not text then fail(422, "bad_server", L("Не удалось собрать конфиг для сервера «%s»", "Could not build the config for server “%s”"):format(server.name), { fp }) end
  local _, data = start_job(c, "apply", text)
  sub.save_active(c, server.key, fp, server.name)
  data.name = server.name
  return 200, data
end

--- Поля запроса, которые могут быть только true или false (или их нет).
local function take_flags(b, names)
  local t = {}
  for _, k in ipairs(names) do
    if b[k] ~= nil then
      if type(b[k]) ~= "boolean" then fail(400, "bad_prefs", L("Поле ", "Field ") .. k .. L(" должно быть true или false", " must be true or false")) end
      t[k] = b[k]
    end
  end
  return t
end

local function save_prefs(c, p)
  local ok, err = sub.save_prefs(c, p)
  if not ok then fail(500, "prefs", L("Не удалось сохранить настройки списка серверов: ", "Could not save the server list settings: ") .. tostring(err)) end
end

local function h_sub_prefs(ctx)
  local flags = take_flags(ctx.body, { "auto_update", "auto_switch", "auto_return", "only_star" })
  local p = sub.load_prefs(ctx.conf)
  for k, v in pairs(flags) do p[k] = v end
  save_prefs(ctx.conf, p)
  return 200, { prefs = sub.prefs_view(p) }
end

--- Отметки одного сервера: star — в избранном, auto — участвует в автопереключении.
local function h_sub_server(ctx)
  local flags = take_flags(ctx.body, { "star", "auto" })
  local key = need_server(ctx).key
  local p = sub.load_prefs(ctx.conf)
  if flags.star ~= nil then p.star[key] = flags.star or nil end
  if flags.auto ~= nil then p.exclude[key] = (not flags.auto) or nil end
  save_prefs(ctx.conf, p)
  return 200, { key = key, star = p.star[key] == true, excluded = p.exclude[key] == true }
end

--- Добавить свои серверы: links — ссылки vless://, по одной в строке.
local function h_servers_add(ctx)
  local c = ctx.conf
  local r, err = servers.own_add(c, ctx.body.links, sub.clean_text)
  if not r then fail(400, "bad_links", err) end
  if #r.added == 0 and r.known == 0 then
    fail(400, "bad_links", L("Не удалось разобрать ни одной ссылки", "None of the links could be parsed"), r.invalid)
  end
  -- Сервер, который уже работает, теперь есть в списке — «Статус» покажет его название.
  sub.remember_active(c, (sub.load_list(c)))
  return 200, r
end

local function h_servers_delete(ctx)
  local c, key = ctx.conf, ctx.body.key
  if not servers.is_own(key) or not sub.valid_key(key) then fail(400, "bad_key", L("Не выбран сервер", "No server selected")) end
  local name, err = servers.own_remove(c, key)
  if not name then
    if err then fail(500, "servers", L("Не удалось сохранить серверы: ", "Could not save the servers: ") .. tostring(err)) end
    fail(404, "no_server", L("Этого сервера в списке уже нет — обновите страницу", "This server is no longer in the list: reload the page"))
  end
  local main = sub.load_main(c)
  if main and main.key == key then back.forget(c) end
  local p = sub.load_prefs(c)
  if p.star[key] or p.exclude[key] then
    p.star[key], p.exclude[key] = nil, nil
    save_prefs(c, p)
  end
  return 200, { name = name }
end

--- Остаться на запасном сервере: теперь выбранный — он, возвращаться не нужно.
local function h_sub_keep(ctx)
  back.forget(ctx.conf)
  return 200, {}
end

--- Найти рабочий сервер сейчас, не дожидаясь сторожа (то же, что автопереключение).
local function h_sub_search(ctx)
  local c = ctx.conf
  local pool, why = sub.failover_pool(c, (sub.load_list(c)), (read_current_config(c)))
  if not pool then fail(409, "no_failover", L("Искать нельзя: ", "Cannot search: ") .. why) end
  return start_job(c, "failover")
end

---------------------------------------------------------------------------
-- Связь самого роутера: облако KeenDNS (удалённый доступ) и DNS (lib/uplink.lua)
---------------------------------------------------------------------------

--- Вести ли её через VPN, когда напрямую не получается. Выключили — вернуть прямой путь сразу.
local function h_uplink_prefs(ctx)
  local on = take_flags(ctx.body, { "enabled" }).enabled
  if on == nil then fail(400, "bad_prefs", L("Поле enabled должно быть true или false", "The enabled field must be true or false")) end
  local ok, err = uplink.save_prefs(ctx.conf, { enabled = on })
  if not ok then fail(500, "prefs", L("Не удалось сохранить настройку: ", "Could not save the setting: ") .. tostring(err)) end
  if not on then uplink.off(ctx.conf) end
  return 200, { enabled = on }
end

--- Виден ли роутер снаружи прямо сейчас. outside нет в ответе — проверить не удалось (reason).
local function h_uplink_check(ctx)
  local seen, why = uplink.check(ctx.conf)
  local data = { reason = why }
  if seen then data.outside = seen == "yes" end
  return 200, data
end

---------------------------------------------------------------------------
-- Язык панели (lib/i18n.lua): интерфейс, сообщения API и журналы задач
---------------------------------------------------------------------------

local function h_lang(ctx)
  local lang = ctx.body.lang
  if not i18n.valid(lang) then fail(400, "bad_lang", L("Поле lang должно быть ru или en", "The lang field must be ru or en")) end
  local ok, err = i18n.save(ctx.conf, lang)
  if not ok then fail(500, "lang", L("Не удалось сохранить язык: ", "Could not save the language: ") .. tostring(err)) end
  return 200, { lang = lang }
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
    ["/ready"] = h_ready,
    ["/sub"] = h_sub,
    ["/updates"] = h_updates,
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
    ["/updates/check"] = h_updates_check,
    ["/panel/upgrade"] = h_panel_upgrade,
    ["/panel/rollback"] = h_panel_rollback,
    ["/packages/upgrade"] = h_packages_upgrade,
    ["/sub/set"] = h_sub_set,
    ["/sub/update"] = h_sub_update,
    ["/sub/delete"] = h_sub_delete,
    ["/sub/apply"] = h_sub_apply,
    ["/sub/prefs"] = h_sub_prefs,
    ["/sub/server"] = h_sub_server,
    ["/sub/search"] = h_sub_search,
    ["/sub/keep"] = h_sub_keep,
    ["/servers/add"] = h_servers_add,
    ["/servers/delete"] = h_servers_delete,
    ["/uplink/prefs"] = h_uplink_prefs,
    ["/uplink/check"] = h_uplink_check,
    ["/lang"] = h_lang,
  },
}

--- Обработать запрос. Возвращает http-статус и таблицу ответа.
function M.handle(req, conf, stdin)
  i18n.init(conf)
  local allowed = http.allowed_hosts(conf)
  if not http.check_host(req, allowed) then
    return 403, err_payload("bad_host", L("Откройте панель по её адресу: http://", "Open the panel at its address: http://") .. allowed[1] .. "/")
  end

  local exists = false
  for _, tbl in pairs(M.routes) do
    if tbl[req.path] then exists = true end
  end
  if not exists then return 404, err_payload("not_found", L("Неизвестный адрес API: ", "Unknown API path: ") .. req.path) end
  local handler = M.routes[req.method] and M.routes[req.method][req.path]
  if not handler then return 405, err_payload("method", L("Метод ", "Method ") .. req.method .. L(" здесь не разрешён", " is not allowed here")) end

  local body = {}
  if req.method == "POST" then
    local ok, why = http.check_csrf(req, allowed)
    if not ok then
      return 403, err_payload("csrf", L("Запрос отклонён защитой от подделки запросов: ", "Request rejected by the cross-site request forgery protection: ") .. why)
    end
    local raw, st, msg = http.read_body(req, stdin)
    if not raw then return st, err_payload("body", msg) end
    if raw ~= "" then
      local v, jerr = json.decode(raw)
      if not json.is_object(v) then
        return 400, err_payload("bad_request", L("Тело запроса должно быть JSON-объектом", "The request body must be a JSON object") .. (jerr and (": " .. jerr) or ""))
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
  return 500, err_payload("internal", L("Внутренняя ошибка панели. Подробности — в журнале /tmp/xray-panel-httpd.log", "Internal panel error. Details are in the log /tmp/xray-panel-httpd.log"))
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
    status, payload = 500, err_payload("internal", L("Внутренняя ошибка панели", "Internal panel error"))
  end
  io.write(http.response(status, payload))
  io.flush()
end

return M
