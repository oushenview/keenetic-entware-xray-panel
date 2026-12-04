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

local M = {}

local function mb(kb)
  if not kb then return "?" end
  return ("%d МБ"):format(math.floor(kb / 1024 + 0.5))
end

local function duration(sec)
  sec = tonumber(sec)
  if not sec then return "?" end
  local d, h, m = sec // 86400, (sec % 86400) // 3600, (sec % 3600) // 60
  if d > 0 then return ("%d д %d ч"):format(d, h) end
  if h > 0 then return ("%d ч %d мин"):format(h, m) end
  return ("%d мин"):format(m)
end

local function yesno(v) return v and "да" or "нет" end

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

local WD_STATES = {
  ok = "Xray работает", busy = "идёт операция панели", idle = "нечего сторожить (нет ядра или конфига)",
  stopped = "Xray остановлен командой stop", suspect = "Xray не отвечает — проверю ещё раз",
  gave_up = "перестал перезапускать (слишком часто падает)", restarted = "только что перезапустил Xray",
}

--- Собрать отчёт. st — данные /status (app.lua), conf — настройки панели.
function M.build(conf, st, now)
  now = now or os.time()
  local out = {}
  local function L(s) out[#out + 1] = s or "" end
  local function section(t) L(); L("== " .. t) end

  L(("Отчёт keenetic-entware-xray-panel %s — %s"):format(st.panel and st.panel.version or "?",
    os.date("%Y-%m-%d %H:%M", now)))
  L("Секреты (UUID, ключи, shortId, пароли, ссылки) скрыты, адрес сервера замаскирован.")

  section("Роутер")
  local v = ndm.version(conf)
  if v then
    L(("Модель: %s, KeeneticOS %s"):format(v.model or v.device or "?", v.title or v.release or "?"))
  end
  local machine = util.trim(util.capture({ "uname", "-m" }))
  local kernel = util.trim(util.read_file(conf.PROC_DIR .. "/sys/kernel/osrelease", 128) or "")
  L(("Процессор: %s, ядро Linux %s, Entware: %s"):format(machine ~= "" and machine or "?",
    kernel ~= "" and kernel or "?", entware_arch(conf) or "?"))
  local m = st.memory
  if type(m) == "table" and m.ram_total_kb then
    L(("Память: всего %s, доступно %s; подкачка: занято %s из %s"):format(mb(m.ram_total_kb),
      mb(m.ram_available_kb), mb(m.swap_used_kb), mb(m.swap_total_kb)))
  end
  local p = st.mem_profile
  if type(p) == "table" then
    L(("Лимиты для Xray (класс %d МБ%s): GOMEMLIMIT=%s, GOGC=%s"):format(p.class or 0,
      p.auto and "" or ", из panel.conf", tostring(p.gomemlimit), tostring(p.gogc)))
  end

  section("Xray")
  local x = st.xray or {}
  L(("Ядро: %s%s"):format(x.version or (x.binary_exists and "версия не определена" or "не установлено"),
    (x.version and not x.finalmask_supported) and " (без finalmask)" or ""))
  if x.running then
    L(("Работает: да, PID %s, %s, память %s (пик %s)"):format(tostring(x.pid), duration(x.uptime_sec),
      mb(x.rss_kb), mb(x.hwm_kb)))
  else
    L("Работает: нет")
  end
  L("SOCKS-порт слушается: " .. yesno(x.listen_tcp))
  local lim = x.init_limits
  if type(lim) == "table" then
    L(("Скрипт запуска %s: есть, создан панелью: %s, GOMEMLIMIT=%s, GOGC=%s"):format(conf.XRAY_INIT,
      yesno(lim.by_panel), lim.gomemlimit or "не задан", lim.gogc or "не задан"))
  else
    L(("Скрипт запуска %s: нет"):format(conf.XRAY_INIT))
  end
  L("Пакет xray-core: " .. (xray.opkg_version(conf, "xray-core") or "не установлен"))
  local b = st.backups or {}
  L(("Резервные копии: конфиг — %s, ядро — %s"):format(
    (b.config and b.config.exists) and when(b.config.mtime) or "нет",
    (b.core and b.core.exists) and when(b.core.mtime) or "нет"))
  local w = st.watchdog
  if type(w) == "table" then
    if not w.enabled then
      L("Сторож: выключен")
    else
      L(("Сторож: %s; перезапусков за час: %d; последний: %s%s"):format(
        w.stale and "не отвечает" or (WD_STATES[w.state] or "нет данных"), w.restarts_hour or 0,
        when(w.last_restart), w.pidfile == false and "; скрипт запуска не пишет PID-файл" or ""))
    end
  end

  section("Сервер (из config.json)")
  local s = st.server
  if type(s) == "table" then
    local fm = s.finalmask or {}
    L(("Адрес: %s:%s"):format(redact.mask_host(s.address), tostring(s.port or "?")))
    L(("Протокол: %s / %s / %s, flow: %s"):format(s.protocol or "?", s.network or "?", s.security or "?",
      (s.flow and s.flow ~= "") and s.flow or "—"))
    L(("SNI: %s, отпечаток: %s"):format(redact.mask_host(s.sni), (s.fingerprint ~= "" and s.fingerprint) or "—"))
    L(("Фрагментация: %s"):format(fm.enabled and ((fm.packets or "?") .. ", " .. (fm.length or "?")
      .. (fm.delay and (", задержка " .. fm.delay) or "")) or "выключена"))
  else
    L(st.config_error or "Конфига нет")
  end

  section("Подписка")
  local sd = sub.load(conf)
  if sd then
    local ss = sub.summary(conf, nil, now)
    L(("Серверов: %d, обновлена: %s%s, автообновление: %s, автопереключение: %s"):format(#sd.servers,
      when(ss.updated), ss.via == "tunnel" and " (через туннель)" or (ss.via == "direct" and " (напрямую)" or ""),
      yesno(ss.prefs.auto_update), yesno(ss.prefs.auto_switch)))
    if ss.last_error then L(("Последняя попытка обновления (%s): %s"):format(when(ss.last_try), ss.last_error)) end
    if ss.skipped then L("Пропущено при разборе: " .. ss.skipped) end
    local fo = ss.failover
    if fo.enabled then
      L(("Автопереключение: %s; переключений за час: %d; последнее: %s"):format(fo.state or "нет данных",
        fo.switches_hour or 0, when(fo.last_switch)))
    else
      L("Автопереключение: выключено в panel.conf (FAILOVER_INTERVAL=0)")
    end
    for _, a in ipairs(ss.alerts) do L("- " .. a.text) end
  else
    L("не подключена")
  end

  section("Proxy0")
  local px = st.proxy or {}
  if not px.available then
    L(px.error or "нет данных")
  elseif not px.found then
    L(px.error or "интерфейс не найден")
  else
    L(("%s: %s, link %s, connected %s, адрес %s"):format(px.name or "?", px.state or "?",
      px.link or "?", px.connected or "?", px.address or "?"))
  end

  section("Предупреждения панели")
  if st.warnings and #st.warnings > 0 then
    for _, msg in ipairs(st.warnings) do L("- " .. msg) end
  else
    L("нет")
  end
  if st.config_error then L("- " .. st.config_error) end

  section("Последняя операция")
  local job = jobs.read(conf, true, 40)
  if job then
    L(("%s: %s — %s (начата %s)"):format(job.kind or "?", job.status or "?", job.message or "",
      when(job.started)))
    for _, l in ipairs(job.log or {}) do L("  " .. l) end
  else
    L("не было")
  end

  section("Журнал сторожа (последние 15 событий)")
  local wl = util.tail_lines(conf.RUN_DIR .. "/xray-panel-watchdog.log", 15, 16384)
  if wl and #wl > 0 then for _, l in ipairs(wl) do L("  " .. l) end else L("пусто") end

  section("Журнал Xray (последние 60 строк)")
  local xl = xray.log_tail(conf, 60)
  if #xl > 0 then for _, l in ipairs(xl) do L("  " .. l) end else L("пусто") end

  section("Ошибки веб-сервера панели (последние 20 строк)")
  local hl = util.tail_lines(conf.RUN_DIR .. "/xray-panel-httpd.log", 20, 16384)
  if hl and #hl > 0 then for _, l in ipairs(hl) do L("  " .. l) end else L("пусто") end

  local text = table.concat(out, "\n") .. "\n"
  -- Адреса серверов и SNI могли попасть в журналы — замаскировать и там.
  local hosts = sub.all_hosts(conf)
  if type(s) == "table" then
    hosts[#hosts + 1] = s.address
    hosts[#hosts + 1] = s.sni
  end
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
