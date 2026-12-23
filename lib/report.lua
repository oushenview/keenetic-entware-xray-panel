-- report.lua — текстовый отчёт для диагностики (кнопка «Отчёт для диагностики»).
--
-- Отчёт пересылают в чаты поддержки, поэтому в нём нет секретов: UUID,
-- ключей REALITY, shortId, паролей и ссылок vless:// (весь текст в конце
-- проходит через redact.text), а адреса серверов (и всех серверов подписки),
-- SNI и сайт подписки замаскированы (redact.mask_host). Только чтение: отчёт
-- ничего не меняет на роутере.

local util = require("util")
local redact = require("redact")
local ndm = require("ndm")
local xray = require("xray")
local jobs = require("jobs")
local sub = require("sub")
local back = require("back")
local sysinfo = require("sysinfo")
local update = require("update")
local ready = require("ready")
local L = require("i18n").L

local M = {}

local function mb(kb)
  if not kb then return "?" end
  return (L("%d МБ", "%d MB")):format(math.floor(kb / 1024 + 0.5))
end

local function duration(sec)
  sec = tonumber(sec)
  if not sec then return "?" end
  local d, h, m = sec // 86400, (sec % 86400) // 3600, (sec % 3600) // 60
  if d > 0 then return (L("%d д %d ч", "%d d %d h")):format(d, h) end
  if h > 0 then return (L("%d ч %d мин", "%d h %d min")):format(h, m) end
  return (L("%d мин", "%d min")):format(m)
end

local function yesno(v) return v and L("да", "yes") or L("нет", "no") end

local function when(t)
  t = tonumber(t)
  if not t or t <= 0 then return "—" end
  return os.date("%Y-%m-%d %H:%M", t)
end

--- Архитектура Entware из opkg.conf (src/gz entware …/mipselsf-k3.4).
local function entware_arch(conf)
  local opt = (conf.OPKG_STATUS or ""):match("^(.*)/lib/opkg/status$")
  local text = opt and util.read_file(opt .. "/etc/opkg.conf", 8192)
  return text and text:match("src/gz%s+%S+%s+%S-/([%w%-_.]+)/?%s") or nil
end

local function wd_states()
  return {
    ok = L("Xray работает", "Xray is running"),
    busy = L("идёт операция панели", "a panel operation is in progress"),
    idle = L("нечего сторожить (нет ядра или конфига)", "nothing to watch (no core or config)"),
    stopped = L("Xray остановлен командой stop", "Xray was stopped with the stop command"),
    suspect = L("Xray не отвечает — проверю ещё раз", "Xray is not responding, will check again"),
    gave_up = L("перестал перезапускать (слишком часто падает)", "stopped restarting (crashes too often)"),
    restarted = L("только что перезапустил Xray", "has just restarted Xray"),
    blocked = L("перезапуск ждёт окончания другой операции", "the restart is waiting for another operation to finish"),
  }
end

--- Версии curl и libcurl. При загрузке роутера KeeneticOS запускает сервисы
--- с LD_BIND_NOW=1, и curl новее своей libcurl у них не запускается — поэтому
--- проверка именно с этой переменной.
local function curl_text(conf)
  if not util.exists(conf.CURL_BIN) then return L("не установлен", "not installed") end
  local out, ok, code = util.capture({ conf.CURL_BIN, "--version" })
  if not ok then return util.curl_error(code, conf.CURL_BIN) end
  local text = (out:match("^curl (%S+)") or "?") .. ", libcurl " .. (out:match("libcurl/(%S+)") or "?")
  local _, strict = util.capture({ "env", "LD_BIND_NOW=1", conf.CURL_BIN, "--version" })
  if not strict then
    text = text .. L(" — библиотека не подходит к curl, обновите её: opkg update && opkg upgrade libcurl", ": the library does not match curl, upgrade it: opkg update && opkg upgrade libcurl")
  end
  return text
end

--- Собрать отчёт. st — данные /status (app.lua), conf — настройки панели.
function M.build(conf, st, now)
  now = now or os.time()
  local out = {}
  local function put(s) out[#out + 1] = s or "" end
  local function section(t) put(); put("== " .. t) end

  put((L("Отчёт keenetic-entware-xray-panel %s — %s", "keenetic-entware-xray-panel report %s, %s")):format(st.panel and st.panel.version or "?",
    os.date("%Y-%m-%d %H:%M", now)))
  put(L("Секреты (UUID, ключи, shortId, пароли, ссылки) скрыты, адрес сервера замаскирован.", "Secrets (UUIDs, keys, shortId, passwords, links) are hidden, the server address is masked."))

  section(L("Роутер", "Router"))
  local v = ndm.version(conf)
  if v then
    put((L("Модель: %s, KeeneticOS %s", "Model: %s, KeeneticOS %s")):format(v.model or v.device or "?", v.title or v.release or "?"))
  end
  local machine = util.trim(util.capture({ "uname", "-m" }))
  local kernel = util.trim(util.read_file(conf.PROC_DIR .. "/sys/kernel/osrelease", 128) or "")
  put((L("Процессор: %s, ядро Linux %s, Entware: %s", "CPU: %s, Linux kernel %s, Entware: %s")):format(machine ~= "" and machine or "?",
    kernel ~= "" and kernel or "?", entware_arch(conf) or "?"))
  put(L("Работает без перезагрузки: ", "Up without a reboot: ") .. duration(sysinfo.uptime_seconds(conf.PROC_DIR)))
  local sg = st.storage
  if type(sg) == "table" then
    put((L("Накопитель с Entware: %s, %s, ошибок файловой системы: %s", "Entware drive: %s, %s, file system errors: %s")):format(sg.fs or "?",
      sg.readonly and L("только чтение", "read-only") or L("чтение и запись", "read-write"), tostring(sg.errors or "?")))
  end
  put("curl: " .. curl_text(conf))
  local m = st.memory
  if type(m) == "table" and m.ram_total_kb then
    put((L("Память: всего %s, доступно %s; подкачка: занято %s из %s", "Memory: total %s, available %s; swap: %s used of %s")):format(mb(m.ram_total_kb),
      mb(m.ram_available_kb), mb(m.swap_used_kb), mb(m.swap_total_kb)))
  end
  local p = st.mem_profile
  if type(p) == "table" then
    put((L("Лимиты для Xray (класс %d МБ%s): GOMEMLIMIT=%s, GOGC=%s", "Xray limits (class %d MB%s): GOMEMLIMIT=%s, GOGC=%s")):format(p.class or 0,
      p.auto and "" or L(", из panel.conf", ", from panel.conf"), tostring(p.gomemlimit), tostring(p.gogc)))
  end

  section(L("Обновления", "Updates"))
  local u = update.summary(conf, st.panel and st.panel.version, "ru")
  local c = u.panel.check
  put((L("Прежняя версия панели: %s; проверка новых: %s", "Previous panel version: %s; last check for new ones: %s")):format(
    u.panel.previous or L("нет", "none"),
    type(c) ~= "table" and L("не было", "none") or when(c.time) .. ", "
      .. (c.error or c.available or (c.none and L("выпусков нет", "no releases") or L("новых нет", "nothing new")))))
  put(L("Пакеты панели: ", "Panel packages: ") .. table.concat(update.package_versions(util.read_file(conf.OPKG_STATUS)), ", "))

  section("Xray")
  local x = st.xray or {}
  put((L("Ядро: %s%s", "Core: %s%s")):format(x.version or (x.binary_exists and L("версия не определена", "version unknown") or L("не установлено", "not installed")),
    (x.version and not x.finalmask_supported) and L(" (без finalmask)", " (no finalmask)") or ""))
  if x.running then
    put((L("Работает: да, PID %s, %s, память %s (пик %s)", "Running: yes, PID %s, %s, memory %s (peak %s)")):format(tostring(x.pid), duration(x.uptime_sec),
      mb(x.rss_kb), mb(x.hwm_kb)))
  else
    put(L("Работает: нет", "Running: no"))
  end
  put(L("SOCKS-порт слушается: ", "SOCKS port listening: ") .. yesno(x.listen_tcp))
  local lim = x.init_limits
  if type(lim) == "table" then
    put((L("Скрипт запуска %s: есть, создан панелью: %s, GOMEMLIMIT=%s, GOGC=%s", "Startup script %s: present, created by the panel: %s, GOMEMLIMIT=%s, GOGC=%s")):format(conf.XRAY_INIT,
      yesno(lim.by_panel), lim.gomemlimit or L("не задан", "not set"), lim.gogc or L("не задан", "not set")))
  else
    put((L("Скрипт запуска %s: нет", "Startup script %s: missing")):format(conf.XRAY_INIT))
  end
  put(L("Пакет xray-core: ", "xray-core package: ") .. (xray.opkg_version(conf, "xray-core") or L("не установлен", "not installed")))
  local b = st.backups or {}
  put((L("Резервные копии: конфиг — %s, ядро — %s", "Backups: config %s, core %s")):format(
    (b.config and b.config.exists) and when(b.config.mtime) or L("нет", "none"),
    (b.core and b.core.exists) and when(b.core.mtime) or L("нет", "none")))
  local w = st.watchdog
  if type(w) == "table" then
    if not w.enabled then
      put(L("Сторож: выключен", "Watchdog: off"))
    else
      put((L("Сторож: %s; перезапусков за час: %d; последний: %s%s", "Watchdog: %s; restarts in the last hour: %d; last: %s%s")):format(
        w.stale and L("не отвечает", "not responding") or (wd_states()[w.state] or L("нет данных", "no data")), w.restarts_hour or 0,
        when(w.last_restart), w.pidfile == false and L("; скрипт запуска не пишет PID-файл", "; the startup script does not write a PID file") or ""))
    end
  end

  section(L("Сервер (из config.json)", "Server (from config.json)"))
  local s = st.server
  if type(s) == "table" then
    local fm = s.finalmask or {}
    put((L("Адрес: %s:%s", "Address: %s:%s")):format(redact.mask_host(s.address), tostring(s.port or "?")))
    put((L("Протокол: %s / %s / %s, flow: %s", "Protocol: %s / %s / %s, flow: %s")):format(s.protocol or "?", s.network or "?", s.security or "?",
      (s.flow and s.flow ~= "") and s.flow or "—"))
    put((L("SNI: %s, отпечаток: %s", "SNI: %s, fingerprint: %s")):format(redact.mask_host(s.sni), (s.fingerprint ~= "" and s.fingerprint) or "—"))
    put((L("Фрагментация: %s", "Fragmentation: %s")):format(fm.enabled and ((fm.packets or "?") .. ", " .. (fm.length or "?")
      .. (fm.delay and (L(", задержка ", ", delay ") .. fm.delay) or "")) or L("выключена", "off")))
  else
    put(st.config_error or L("Конфига нет", "No config"))
  end

  section(L("Подписка и список серверов", "Subscription and server list"))
  local ss = sub.summary(conf, (sub.current_config(conf)), now)
  if ss.configured then
    put((L("Подписка обновлена: %s%s, автообновление: %s", "The subscription was updated: %s%s, auto-update: %s")):format(
      when(ss.updated), ss.via == "tunnel" and L(" (через туннель)", " (through the tunnel)") or (ss.via == "direct" and L(" (напрямую)", " (directly)") or ""),
      yesno(ss.prefs.auto_update)))
    if ss.last_error then put((L("Последняя попытка обновления (%s): %s", "Last update attempt (%s): %s")):format(when(ss.last_try), ss.last_error)) end
    if ss.skipped then put(L("Пропущено при разборе: ", "Skipped while parsing: ") .. ss.skipped) end
    for _, a in ipairs(ss.alerts) do put("- " .. a.text) end
  else
    put(L("Подписка не подключена", "No subscription is connected"))
  end
  if ss.error then put("- " .. ss.error) end
  if #ss.servers > 0 then
    local n = { all = 0, own = 0, star = 0, excluded = 0 }
    for _, s in ipairs(ss.servers) do
      if not s.heading then
        n.all = n.all + 1
        for _, k in ipairs({ "own", "star", "excluded" }) do if s[k] then n[k] = n[k] + 1 end end
      end
    end
    put((L("Серверов: %d (своих: %d, избранных: %d, без автовыбора: %d), текущий в списке: %s", "Servers: %d (own: %d, favorites: %d, not auto-selected: %d), the current one is in the list: %s")):format(
      n.all, n.own, n.star, n.excluded, yesno(ss.active ~= nil)))
    local fo = ss.failover
    if not fo.enabled then
      put(L("Автопереключение: выключено в panel.conf (FAILOVER_INTERVAL=0)", "Failover: off in panel.conf (FAILOVER_INTERVAL=0)"))
    elseif not fo.ready then
      put(L("Автопереключение не действует: ", "Failover is not active: ") .. tostring(fo.reason))
    else
      put((L("Автопереключение: %s%s; неудачных поисков подряд: %d; последний поиск: %s", "Failover: %s%s; failed searches in a row: %d; last search: %s")):format(
        fo.state or L("нет данных", "no data"), ss.prefs.only_star and L(" (только избранные)", " (favorites only)") or "",
        fo.searches, when(fo.last_search)))
    end
    local cfg = sub.current_config(conf)
    local m = back.view(conf, (sub.load_list(conf)), cfg and sub.config_fingerprint(cfg))
    if m then
      put((L("Туннель на запасном сервере, выбранный перестал отвечать: %s; сейчас отвечает: %s; есть в списке: %s; возвращаться: %s", "The tunnel is on a spare server, the selected one stopped responding: %s; responds now: %s; is in the list: %s; switch back: %s")):format(
        when(m.since), m.alive == nil and "?" or yesno(m.alive), yesno(m.key ~= nil),
        yesno(ss.prefs.auto_switch and ss.prefs.auto_return and not m.excluded)))
    end
  end

  section("Proxy0")
  local px = st.proxy or {}
  if not px.available then
    put(px.error or L("нет данных", "no data"))
  elseif not px.found then
    put(px.error or L("интерфейс не найден", "interface not found"))
  else
    put((L("%s: %s, link %s, connected %s, адрес %s", "%s: %s, link %s, connected %s, address %s")):format(px.name or "?", px.state or "?",
      px.link or "?", px.connected or "?", px.address or "?"))
  end

  section(L("Связь самого роутера: облако KeenDNS и DNS", "The router's own connections: the KeenDNS cloud and DNS"))
  local ul = st.uplink or {}
  local function path(v, since) return v == "vpn" and L("через VPN с ", "through the VPN since ") .. when(since) or L("напрямую", "directly") end
  local function seen(v) if v == nil then return "?" end return yesno(v) end
  if ul.state ~= "ok" then
    put(({ off = L("Проверка выключена", "Checks are off"), na = L("KeeneticOS не ответила на запрос панели", "KeeneticOS did not answer the panel's request") })[ul.state]
      or L("Ещё не проверялась", "Not checked yet"))
  else
    if ul.access == "cloud" then
      put((L("Удалённый доступ: через облако, %s; роутер виден снаружи: %s (проверено %s)", "Remote access: through the cloud, %s; the router is visible from outside: %s (checked %s)")):format(
        path(ul.cloud, ul.cloud_since), seen(ul.outside), when(ul.checked)))
    else
      put(ul.access == "direct" and L("Удалённый доступ: прямой, без облака", "Remote access: direct, without the cloud") or L("Удалённый доступ: у роутера нет имени KeenDNS", "Remote access: the router has no KeenDNS name"))
    end
    put((L("DNS роутера: %s, отвечает: %s%s", "Router DNS: %s, responds: %s%s")):format(path(ul.dns, ul.dns_since), seen(ul.dns_ok),
      ul.dns_note and " (" .. ul.dns_note .. ")" or ""))
    if ul.pinned then put(L("Адреса VPN-серверов — запомненные, записаны в /etc/hosts", "VPN server addresses are the remembered ones, written to /etc/hosts")) end
  end

  section(L("Работа без присмотра", "Unattended operation"))
  local rd = ready.check(conf)
  for _, i in ipairs(rd.items) do
    if i.level ~= "ok" then put((i.level == "bad" and L("- исправить: ", "- to fix: ") or L("- замечание: ", "- note: ")) .. i.text) end
  end
  put((L("В порядке: %d из %d", "Fine: %d of %d")):format(rd.ok, #rd.items))

  section(L("Предупреждения панели", "Panel warnings"))
  if st.warnings and #st.warnings > 0 then
    for _, msg in ipairs(st.warnings) do put("- " .. msg) end
  else
    put(L("нет", "none"))
  end
  if st.config_error then put("- " .. st.config_error) end

  section(L("Последняя операция", "Last operation"))
  local job = jobs.read(conf, true, 40)
  if job then
    put((L("%s: %s — %s (начата %s)", "%s: %s, %s (started %s)")):format(job.kind or "?", job.status or "?", job.message or "",
      when(job.started)))
    for _, l in ipairs(job.log or {}) do put("  " .. l) end
  else
    put(L("не было", "none"))
  end

  section(L("Журнал сторожа (последние 15 событий)", "Watchdog log (last 15 events)"))
  local wl = util.tail_lines(conf.RUN_DIR .. "/xray-panel-watchdog.log", 15, 16384)
  if wl and #wl > 0 then for _, l in ipairs(wl) do put("  " .. l) end else put(L("пусто", "empty")) end

  section(L("Журнал Xray (последние 60 строк)", "Xray log (last 60 lines)"))
  local xl = xray.log_tail(conf, 60)
  if #xl > 0 then for _, l in ipairs(xl) do put("  " .. l) end else put(L("пусто", "empty")) end

  section(L("Ошибки веб-сервера панели (последние 20 строк)", "Panel web server errors (last 20 lines)"))
  local hl = util.tail_lines(conf.RUN_DIR .. "/xray-panel-httpd.log", 20, 16384)
  if hl and #hl > 0 then for _, l in ipairs(hl) do put("  " .. l) end else put(L("пусто", "empty")) end

  local text = table.concat(out, "\n") .. "\n"
  -- Адреса серверов и SNI могли попасть в журналы — замаскировать и там.
  local hosts = sub.all_hosts(conf)
  if type(s) == "table" then
    hosts[#hosts + 1] = s.address
    hosts[#hosts + 1] = s.sni
  end
  hosts[#hosts + 1] = ul.name
  -- Сначала длинные: адрес может быть частью другого (vpn.example.com и example.com).
  table.sort(hosts, function(a, b) return #tostring(a) > #tostring(b) end)
  for _, host in ipairs(hosts) do
    if type(host) == "string" and #host >= 4 then
      text = text:gsub(host:gsub("%p", "%%%0"), (redact.mask_host(host):gsub("%%", "%%%%")))
    end
  end
  return redact.text(text)
end

return M
