-- scout.lua — поиск рабочего сервера для автопереключения.
--
-- В большой подписке сотни серверов, но адресов у них немного: перебирать серверы
-- подряд, перезапуская Xray на каждом, — долго и часто бесполезно. Поэтому поиск идёт в
-- два шага, а рабочий Xray переключается один раз — на уже проверенный сервер.
--
-- 1. Быстрая проверка (M.quick): один curl открывает TLS-соединения сразу со всеми
--    адресами, у каждого — с SNI его сервера. На роутере это секунды даже для
--    полусотни адресов. Ответивший адрес почти всегда рабочий, не ответивший — почти
--    всегда нет (сверено на роутере), но решает не она: она только задаёт порядок.
-- 2. Настоящая проверка: временный Xray рядом с рабочим (его запускает bin/job.sh), в
--    нём до M.GROUP серверов, у каждого свой вход SOCKS на 127.0.0.1 — с фрагментацией
--    ClientHello и без. curl скачивает через эти входы 64 КБ (DATA_CHECK_URL): у части
--    серверов короткие запросы проходят, а соединение замирает после первых 16–20 КБ, и
--    сайты через них не открываются. Такие серверы («частичные») берутся, только если
--    полностью рабочего нет, а нынешний туннель не отвечает совсем.
--
-- Состояние поиска — RUN_DIR/xray-panel-scout.<id>.state; какие серверы не заработали в
-- прошлых поисках — xray-panel-scout.tried (сторож удаляет его, когда туннель снова
-- работает). Временные файлы с ключами серверов — с правами 600, задача их удаляет.

local json = require("json")
local util = require("util")
local sub = require("sub")
local builder = require("config_builder")
local vless = require("vless")
local xray = require("xray")
local L = require("i18n").L

local M = {}

-- Серверов во временном Xray за раз (групп за один поиск — FO_GROUPS в job.sh).
M.GROUP = 8
-- Адресов в быстрой проверке и сколько соединений открывать одновременно: на слабом
-- процессоре слишком много соединений сразу дают ложное «не отвечает».
M.QUICK_MAX = 64
M.QUICK_PARALLEL = 12
M.PROBE_PARALLEL = 8
-- Скольких адресов хватит, чтобы понять, есть ли сеть (M.any).
M.ANY_MAX = 24
-- Проверка на объём: какой кусок файла скачать и сколько байт должно прийти (то же — в
-- xp_probe_data).
M.DATA_RANGE = "0-65535"
M.DATA_MIN = 40960
-- Порты временного Xray — первые свободные отсюда (ниже диапазона исходящих портов).
M.FIRST_PORT = 21700
-- Сколько найденных серверов пробовать на рабочем Xray.
M.WINNERS = 3
-- Серверы этой страны пробуются последними: через них открывается не всё, ради чего
-- нужен туннель.
M.LAST_COUNTRY = "RU"

function M.paths(conf, id)
  local base = conf.RUN_DIR .. "/xray-panel-scout."
  return {
    xray = base .. id .. ".json",
    state = base .. id .. ".state",
    curl = base .. id .. ".curl",
    tried = base .. "tried",
  }
end

---------------------------------------------------------------------------
-- curl: много запросов одним процессом
---------------------------------------------------------------------------

--- Запустить curl с файлом настроек (-K: ключей в нём нет, но адреса серверов в
--- командную строку не попадают). Возвращает вывод.
local function run_curl(conf, id, text, parallel)
  local path = M.paths(conf, id).curl
  if not util.write_file_atomic(path, text) then return "" end
  local out = util.capture({ conf.CURL_BIN, "--parallel", "--parallel-immediate",
    "--parallel-max", tostring(parallel), "-K", path })
  os.remove(path)
  return out
end

---------------------------------------------------------------------------
-- Быстрая проверка адресов
---------------------------------------------------------------------------

local function url_host(h)
  if h:match("^[%w%.%-_]+$") then return h end
  if h:match("^[%x:%.]+$") and h:find(":", 1, true) then return "[" .. h .. "]" end
  return nil
end

--- Адрес и порт сервера; точка входа — они же и SNI. У многих серверов подписки и то и
--- другое общее.
local function host_port(s)
  return s.address .. "|" .. tostring(s.port)
end

function M.endpoint(s)
  return host_port(s) .. "|" .. (s.security ~= "none" and (s.sni or "") or "-")
end

--- Запрос быстрой проверки для сервера (номер — n) или nil, если адрес в настройки curl
--- записать нельзя.
local function quick_request(s, n, timeout)
  local tls = s.security ~= "none"
  local addr = url_host(s.address)
  if not addr then return nil end
  local host = tls and s.sni ~= nil and s.sni ~= "" and url_host(s.sni) or addr
  local o = {
    ('url = "%s://%s:%s/"'):format(tls and "https" or "http", host, s.port),
    "head", "insecure", "silent", 'output = "/dev/null"',
    ("connect-timeout = %d"):format(timeout), ("max-time = %d"):format(timeout + 2),
    ('write-out = "%d %%{time_connect} %%{time_appconnect}\\n"'):format(n),
  }
  if host ~= addr then
    o[#o + 1] = ('connect-to = "%s:%s:%s:%s"'):format(host, s.port, addr, s.port)
  end
  return table.concat(o, "\n")
end

--- Настройки curl для быстрой проверки: по запросу на точку входа, не больше max. Сначала
--- по одной точке на каждый адрес с портом, затем остальные. Возвращает текст и список
--- точек по номерам запросов.
function M.quick_config(servers, timeout, max)
  local parts, ids, seen = {}, {}, {}
  for _, key in ipairs({ host_port, M.endpoint }) do
    for _, s in ipairs(servers) do
      local id = M.endpoint(s)
      if #ids < (max or M.QUICK_MAX) and not seen[id] and not seen[key(s)] then
        local request = quick_request(s, #ids + 1, timeout)
        seen[id], seen[host_port(s)] = true, true
        if request then
          ids[#ids + 1] = id
          parts[#parts + 1] = request
        end
      end
    end
  end
  return table.concat(parts, "\nnext\n") .. "\n", ids
end

--- Ответ curl: { [точка входа] = true — ответила | false — нет }, и то же для адресов с
--- портом (true, если ответила хоть одна их точка), и сколько точек ответили. С TLS
--- одного TCP-соединения мало: фильтр часто пропускает его, а рукопожатие обрывает.
function M.parse_quick(out, ids)
  local alive, count = {}, 0
  for n, connect, tls in (out or ""):gmatch("(%d+) ([%d%.,]+) ([%d%.,]+)\n") do
    local id = ids[tonumber(n)]
    if id then
      local t = id:sub(-2) == "|-" and connect or tls
      local ok = tonumber((t:gsub(",", "."))) > 0
      local host = id:match("^(.*)|[^|]*$")
      alive[id] = ok
      alive[host] = alive[host] or ok
      if ok then count = count + 1 end
    end
  end
  return alive, count
end

--- Проверить адреса серверов (не больше max). Возвращает итог (см. parse_quick), сколько
--- точек ответили и сколько проверено.
function M.quick(conf, id, servers, max)
  local text, ids = M.quick_config(servers, math.max(3, conf:num("CHECK_TIMEOUT")), max)
  if #ids == 0 then return {}, 0, 0 end
  local alive, n = M.parse_quick(run_curl(conf, id, text, M.QUICK_PARALLEL), ids)
  return alive, n, #ids
end

---------------------------------------------------------------------------
-- Порядок
---------------------------------------------------------------------------

--- Кого пробовать раньше: 0 — выбранный пользователем, если сейчас работает запасной,
--- 1 — текущий сервер (может помочь другая фрагментация), 2 — избранные, 3 — та же
--- страна, что у выбранного, 4 — остальные, 5 — LAST_COUNTRY.
local function class(s, pool, prefs)
  local cur, main = pool.current, pool.main
  if main and s.fp == main.fp then return 0 end
  if cur and s.fp == cur.fp then return 1 end
  if prefs.star[s.key] then return 2 end
  if s.cc == M.LAST_COUNTRY then return 5 end
  local home = main or cur
  if home and home.cc and s.cc == home.cc then return 3 end
  return 4
end

--- Серверы, на которые стоит перейти с запасного (lib/back.lua): выбранный пользователем,
--- а если запасной — из LAST_COUNTRY, а выбранный был не оттуда, — и любой другой не
--- оттуда (others = false — только выбранный). order — результат M.rank.
function M.better(pool, order, others)
  local cur, main = pool.current, pool.main
  local wide = others ~= false and pool.spare and cur and cur.cc == M.LAST_COUNTRY
    and not (main and main.cc == M.LAST_COUNTRY)
  local out = {}
  for _, s in ipairs(order) do
    if (main and s.fp == main.fp) or (wide and s.fp ~= cur.fp and s.cc ~= M.LAST_COUNTRY) then out[#out + 1] = s end
  end
  return out, wide == true
end

--- Упорядочить серверы. o: alive — итог быстрой проверки, tried — { отпечаток = сколько
--- раз не заработал в прошлых поисках } (nil — не учитывать), prefs.
--- Сначала ответившие адреса, затем непроверенные, затем молчащие; внутри — по
--- class; серверы одного класса — так, чтобы сначала шли разные адреса, а затем — по
--- порядку списка.
function M.rank(pool, o)
  local list, alive = {}, o.alive or {}
  for i, s in ipairs(pool.servers) do
    -- Точка входа не проверялась — судить по другой точке того же адреса.
    local a = alive[M.endpoint(s)]
    if a == nil then a = alive[host_port(s)] end
    list[i] = {
      s = s, i = i, class = class(s, pool, o.prefs),
      alive = a == true and 0 or (a == nil and 1 or 2),
      tried = o.tried and o.tried[s.fp] or 0,
    }
  end
  local seen = {}
  for _, e in ipairs(list) do
    local k = ("%d/%d/%d/%s"):format(e.alive, e.tried, e.class, e.s.address)
    seen[k] = (seen[k] or 0) + 1
    e.turn = seen[k]
  end
  table.sort(list, function(x, y)
    for _, k in ipairs({ "alive", "tried", "class", "turn", "i" }) do
      if x[k] ~= y[k] then return x[k] < y[k] end
    end
    return false
  end)
  local out = {}
  for i, e in ipairs(list) do out[i] = e.s end
  return out
end

local function read_tried(conf)
  local t = {}
  for fp in (util.read_file(M.paths(conf, "").tried, 65536) or ""):gmatch("%x+") do t[fp] = (t[fp] or 0) + 1 end
  return t
end

local function add_tried(conf, group)
  local path = M.paths(conf, "").tried
  -- Файл в оперативной памяти: за недели без связи он не должен вырасти.
  local f = io.open(path, (util.file_size(path) or 0) > 32768 and "wb" or "ab")
  if not f then return end
  for _, g in ipairs(group) do f:write(g.fp, "\n") end
  f:close()
end

---------------------------------------------------------------------------
-- Временный Xray
---------------------------------------------------------------------------

--- Первые n свободных портов начиная с FIRST_PORT (по /proc/net/tcp и tcp6).
function M.free_ports(conf, n)
  local used = {}
  for _, name in ipairs({ "/net/tcp", "/net/tcp6" }) do
    for port in (util.read_file(conf.PROC_DIR .. name) or ""):gmatch("%d+: %x+:(%x%x%x%x) ") do
      used[tonumber(port, 16)] = true
    end
  end
  local ports, p = {}, M.FIRST_PORT
  while #ports < n do
    if not used[p] then ports[#ports + 1] = p end
    p = p + 1
  end
  return ports
end

--- Какой была фрагментация у выбранного пользователем сервера, если s — он и есть.
local function own_mask(s, pool)
  return pool.main and s.fp == pool.main.fp and pool.main_mask or nil
end

--- Варианты фрагментации сервера: сначала обычный для него (у текущего — как сейчас в
--- конфиге, у выбранного — как было), затем противоположный. Для XHTTP — только без
--- фрагментации: этому транспорту она мешает.
local function variants(s, pool, cfg)
  local first = s.network ~= "xhttp"
  local own = own_mask(s, pool)
  if own then first = own.enabled end
  if pool.current and s.fp == pool.cur_fp then first = builder.extract_finalmask(cfg).enabled end
  if s.network == "xhttp" and not first then return { false } end
  return { first, not first }
end

--- Собрать временный Xray для группы серверов. Возвращает текст конфига и список
--- { key, name, fp, variants = { { on = bool, port = порт } … } }; серверы, для которых
--- конфиг не собрался, пропускаются.
function M.scout_config(conf, group, pool, cfg)
  local inb, outb, rules, res = json.array(), json.array(), json.array(), {}
  local ports, n = M.free_ports(conf, 2 * #group), 0
  local opts = { nested = xray.needs_nested(xray.binary_version(conf, conf.XRAY_BIN, true)) }
  for _, s in ipairs(group) do
    local l = vless.parse(s.link)
    if l then
      local e = { key = s.key, name = s.name, fp = s.fp, variants = {} }
      for _, on in ipairs(variants(s, pool, cfg)) do
        n = n + 1
        local port = ports[n]
        local ob = builder.build(l, sub.finalmask_for(cfg, on, l.network, own_mask(s, pool)), opts).outbounds[1]
        json.set(ob, "tag", "out-" .. port)
        outb[#outb + 1] = ob
        inb[#inb + 1] = json.obj("tag", "in-" .. port, "listen", "127.0.0.1", "port", port,
          "protocol", "socks", "settings", json.obj("auth", "noauth", "udp", false))
        rules[#rules + 1] = json.obj("type", "field", "inboundTag", json.arr("in-" .. port), "outboundTag", "out-" .. port)
        e.variants[#e.variants + 1] = { on = on, port = port }
      end
      res[#res + 1] = e
    end
  end
  if #res == 0 then return nil end
  return json.encode(json.obj(
    "log", json.obj("access", "none", "loglevel", "warning"),
    "inbounds", inb, "outbounds", outb,
    "routing", json.obj("domainStrategy", "AsIs", "rules", rules))), res
end

--- Настройки curl: открыть url через каждый из портов; range — какой кусок скачать.
--- Сертификат не проверяется: содержимое не используется, а у роутера после отключения
--- питания часы отстают, и любой сертификат кажется ему ещё не действующим.
function M.probe_config(ports, url, timeout, range)
  local parts = {}
  for i, port in ipairs(ports) do
    parts[i] = table.concat({
      ('url = "%s"'):format((tostring(url):gsub('[%c"\\]', ""))),
      ('proxy = "socks5h://127.0.0.1:%d"'):format(port),
      "insecure", "silent", 'output = "/dev/null"', ("max-time = %d"):format(timeout),
      ('write-out = "%d %%{http_code} %%{size_download} %%{exitcode}\\n"'):format(port),
      range and ('range = "%s"'):format(range) or nil,
    }, "\n")
  end
  return table.concat(parts, "\nnext\n") .. "\n"
end

--- Как ответил сайт через каждый порт: { [порт] = "full" — данные проходят | "part" —
--- ответ есть, но соединение замерло }; нет в таблице — не ответил. Скачано не всё, но
--- достаточно (медленная сеть) — тоже "full".
function M.parse_probe(out)
  local res = {}
  for port, http, size, rc in (out or ""):gmatch("(%d+) (%d+) (%d+)[%d%.]* (%d*)\n") do
    if tonumber(http) > 0 then
      res[tonumber(port)] = (rc == "0" or tonumber(size) >= M.DATA_MIN) and "full" or "part"
    end
  end
  return res
end

---------------------------------------------------------------------------
-- Поиск по шагам (bin/scout.lua ↔ bin/job.sh)
---------------------------------------------------------------------------

local function load_pool(conf)
  local cfg, prefs = sub.current_config(conf), sub.load_prefs(conf)
  local pool, why = sub.failover_pool(conf, (sub.load_list(conf)), cfg, prefs)
  return pool, why, cfg, prefs
end

local function read_state(conf, id)
  local st = json.decode(util.read_file(M.paths(conf, id).state, 262144) or "")
  return json.is_object(st) and st or nil
end

local function write_state(conf, id, st)
  return util.write_file_atomic(M.paths(conf, id).state, json.encode(st))
end

local function quoted(names)
  local out = {}
  for i, n in ipairs(names) do out[i] = L("«%s»", "“%s”"):format(n) end
  return table.concat(out, ", ")
end

--- Отвечает ли хоть один сервер списка (сторож: проверочные сайты напрямую не
--- открываются, но это ещё не значит, что у роутера нет интернета).
function M.any(conf, id)
  local pool, _, _, prefs = load_pool(conf)
  if not pool then return false end
  local _, n = M.quick(conf, id, M.rank(pool, { prefs = prefs }), M.ANY_MAX)
  return n > 0
end

--- Начать поиск: быстрая проверка адресов. mode: "fresh" — подписка обновилась посреди
--- поиска, дальше пробовать только серверы, которых раньше в списке не было; "back" —
--- возврат с запасного сервера: пробовать только M.better.
--- Возвращает строку для журнала или nil и причину, почему переключать нельзя.
function M.start(conf, id, mode)
  local pool, why, _, prefs = load_pool(conf)
  if not pool then return nil, why end
  local order = M.rank(pool, { prefs = prefs })
  local prev = mode == "fresh" and read_state(conf, id) or nil
  local st = json.obj("alive", json.object({}), "done", json.object({}), "group", json.array())
  local known = json.object({})
  if mode == "back" then
    order = M.better(pool, order)
    if #order == 0 then return nil, L("выбранного сервера в списке нет", "the selected server is not in the list") end
    st.skip = json.object({})
    for _, s in ipairs(pool.servers) do st.skip[s.fp] = true end
    for _, s in ipairs(order) do st.skip[s.fp] = nil end
    json.set(st, "back", true)
  end
  for _, s in ipairs(pool.servers) do known[s.fp] = true end
  if prev then
    st.done, st.skip = prev.done, prev.known
    json.set(st, "part", prev.part)
    local new = {}
    for _, s in ipairs(order) do
      if not st.skip[s.fp] then new[#new + 1] = s end
    end
    if #new == 0 then return nil, L("новых серверов в подписке нет", "the subscription has no new servers") end
    order = new
  end
  json.set(st, "known", known)
  local alive, n, total = M.quick(conf, id, order)
  for k, v in pairs(alive) do st.alive[k] = v end
  if not write_state(conf, id, st) then
    return nil, L("не удалось записать временный файл", "could not write a temporary file")
  end
  return (L("Серверов для выбора: %d. Отвечают адреса: %d из %d", "Servers to choose from: %d. Addresses that respond: %d of %d")):format(
    #order, n, total)
end

--- Следующая группа серверов: записать конфиг временного Xray. Возвращает его первый
--- порт и строку для журнала; nil — серверы кончились.
function M.group(conf, id)
  local st = read_state(conf, id)
  local pool, _, cfg, prefs = load_pool(conf)
  if not st or not pool then return nil end
  local first = next(st.done) == nil
  -- Первая группа — всегда лучшие серверы; дальше — в первую очередь те, что ещё не
  -- пробовались в прошлых поисках: так за несколько поисков проверяется весь список.
  local order = M.rank(pool, { prefs = prefs, alive = st.alive, tried = not first and read_tried(conf) or nil })
  local pick = {}
  for _, s in ipairs(order) do
    if #pick < M.GROUP and not st.done[s.fp] and not (st.skip and st.skip[s.fp]) then pick[#pick + 1] = s end
  end
  local text, group = nil, nil
  if #pick > 0 then text, group = M.scout_config(conf, pick, pool, cfg) end
  if not text then return nil end
  for _, s in ipairs(pick) do st.done[s.fp] = true end
  st.group = group
  if not (util.write_file_atomic(M.paths(conf, id).xray, text) and write_state(conf, id, st)) then return nil end
  local names = {}
  for i, g in ipairs(group) do names[i] = g.name end
  return group[1].variants[1].port, quoted(names)
end

--- Кандидаты для рабочего Xray: конфиги xray-panel-candidate.<id>-<n>.json. found —
--- список { key = ключ, on = фрагментация }; grade — как они проверены: full, part или
--- new (не проверены). Возвращает строки
--- «n<TAB>ключ<TAB>on|off<TAB>cur|main|-<TAB>grade<TAB>название», cur — это текущий сервер,
--- main — выбранный пользователем (сейчас работает запасной).
local function candidates(conf, id, found, grade)
  local pool, _, cfg = load_pool(conf)
  local by_key, lines = {}, {}
  for _, s in ipairs(pool and pool.servers or {}) do by_key[s.key] = s end
  for _, f in ipairs(found) do
    local s = by_key[f.key]
    local text = s and sub.build_config(conf, s, cfg, f.on)
    local n = #lines + 1
    if text and util.write_file_atomic(("%s/xray-panel-candidate.%s-%d.json"):format(conf.RUN_DIR, id, n), text) then
      local which = s.fp == pool.cur_fp and "cur" or (pool.main and s.fp == pool.main.fp and "main") or "-"
      lines[n] = ("%d\t%s\t%s\t%s\t%s\t%s"):format(n, s.key, f.on and "on" or "off", which, grade,
        (s.name:gsub("%c", " ")))
    end
  end
  return lines
end

--- Проверить группу через временный Xray: сначала обычный вариант фрагментации, и
--- только если никто не заработал, — противоположный, а не ответил никто — запасной
--- проверочный адрес. Возвращает строки кандидатов (см. candidates) или пустой список и
--- строку для журнала; частичные серверы запоминаются для M.partial.
function M.probe(conf, id)
  local st = read_state(conf, id)
  if not st or not json.is_array(st.group) then return {}, "?" end
  local timeout = 2 * conf:num("CHECK_TIMEOUT")
  local data = tostring(conf.DATA_CHECK_URL):find("^https?://") ~= nil
  local grade = {}
  local function ask(url, which, range)
    local ports = {}
    for _, g in ipairs(st.group) do
      if g.variants[which] then ports[#ports + 1] = g.variants[which].port end
    end
    if #ports == 0 then return end
    local text = M.probe_config(ports, url, timeout, range)
    for port, v in pairs(M.parse_probe(run_curl(conf, id, text, M.PROBE_PARALLEL))) do grade[port] = v end
  end
  local function pick(want)
    local found = {}
    for _, g in ipairs(st.group) do
      for _, v in ipairs(g.variants) do
        if grade[v.port] == want then
          found[#found + 1] = { key = g.key, name = g.name, on = v.on }
          break
        end
      end
    end
    return found
  end
  for which = 1, 2 do
    if data then ask(conf.DATA_CHECK_URL, which, M.DATA_RANGE) else ask(conf.CHECK_URL, which) end
    local full = pick("full")
    if #full > 0 then
      return candidates(conf, id, table.move(full, 1, M.WINNERS, 1, {}), "full")
    end
  end
  if next(grade) == nil then
    ask(conf.CHECK_IP_URL, 1)
    -- Сам проверочный файл не открылся ни через кого — о данных это ничего не говорит.
    for port in pairs(grade) do grade[port] = "part" end
  end
  -- Возврат на выбранный сервер — не поиск: туннель при этом работает.
  if not st.back then add_tried(conf, st.group) end
  local part = pick("part")
  if #part == 0 then return {}, L("Ни один сервер группы не заработал", "No server of the group worked") end
  if not json.is_array(st.part) then json.set(st, "part", json.array()) end
  local names = {}
  for i, f in ipairs(part) do
    names[i] = f.name
    st.part[#st.part + 1] = json.obj("key", f.key, "on", f.on)
  end
  write_state(conf, id, st)
  return {}, L("Отвечают, но соединение замирает после первых килобайт: ", "Respond, but the connection stalls after the first kilobytes: ") .. quoted(names)
end

--- Полностью рабочего сервера не нашлось: кандидаты из частичных.
function M.partial(conf, id)
  local st = read_state(conf, id)
  local part = st and json.is_array(st.part) and st.part or {}
  return candidates(conf, id, table.move(part, 1, math.min(#part, M.WINNERS), 1, {}), "part")
end

--- Временный Xray не запустился: кандидаты из группы без проверки — их по очереди
--- попробует рабочий Xray.
function M.unchecked(conf, id)
  local st = read_state(conf, id)
  local found = {}
  for i, g in ipairs(st and st.group or {}) do found[i] = { key = g.key, on = g.variants[1].on } end
  if #found > 0 then add_tried(conf, st.group) end
  return candidates(conf, id, found, "new")
end

return M
