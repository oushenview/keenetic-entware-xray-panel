-- uplink.lua — собственная связь роутера через VPN: облако KeenDNS (удалённый доступ) и DNS.
--
-- За модемом и у провайдеров без белого адреса роутер виден издалека (SSTP, веб-интерфейс, эта
-- панель) только через облако KeenDNS (у Netcraze — CrazeDNS): роутер сам держит с ним связь.
-- Свои соединения он открывает напрямую, мимо Proxy0. Поэтому там, где облако или DNS-серверы
-- напрямую не отвечают, роутер пропадает из виду, хотя VPN работает. Этот модуль замечает такое,
-- направляет связь с облаком и запросы к DNS-серверам через Proxy0, а когда прямой путь снова
-- открыт — возвращает всё как было.
--
-- Как направляет: одно правило и своя таблица маршрутов, в ней — только нужные адреса:
--     ip rule add iif lo lookup 880 prio 88
--     ip route add АДРЕС/32 dev t2s0 table 880
-- Правило действует только на соединения самого роутера (iif lo). Настройки KeeneticOS не
-- меняются, после перезагрузки следов не остаётся, а если Proxy0 выключат, его маршруты исчезнут
-- сами. Обычных маршрутов к этим адресам мало: программы KeeneticOS привязывают соединения к
-- адресу WAN, а для него у системы своё правило с более высоким приоритетом, чем у общей таблицы
-- (найдено на роутере: после двух минут обрыва связь с облаком через них не вернулась).
--
-- Адреса роутер называет сам (M.facts_of): реле облака, адреса регистрации, проверки интернета и
-- выпуска сертификата, DNS-серверы. Списка доменов здесь нет: у Keenetic и Netcraze они разные и
-- могут смениться. Всё, что удалось узнать, пока связь была, хранится в uplink.known: когда
-- прямого пути нет, узнать адреса может быть не у кого. Адреса VPN-серверов сюда не попадают
-- никогда — иначе Xray соединялся бы с сервером через самого себя.
--
-- VPN-серверы часто заданы именем, и без DNS до них не достать: не работают ни туннель, ни поиск
-- другого сервера, ни DNS через VPN. Поэтому адреса серверов из списка панель узнаёт, пока DNS
-- отвечает (uplink.hosts), а когда он пропал — записывает в /etc/hosts (он в оперативной памяти;
-- Xray и curl смотрят туда раньше, чем спросить DNS). DNS снова отвечает напрямую — строки
-- убираются, чтобы не пользоваться устаревшими адресами.
--
-- DNS может и отвечать, но не на всё: в некоторых сетях он узнаёт только разрешённые имена, а имя
-- облака или VPN-сервера могут и запретить. Поэтому панель следит не только за тем, ответил ли
-- он, но и за тем, узнаёт ли эти имена (server_lost, unknown_names).
--
-- Как проверяет. Виден ли роутер снаружи — запросом к его имени KeenDNS через туннель, то есть
-- из интернета: отвечает либо сам роутер, либо облако («Not Reachable»). Это раз в полчаса и
-- сразу, если связь с облаком пропала по сведениям KeeneticOS (они бесплатны, но запаздывают на
-- пару минут). Открыт ли прямой путь, пока связь идёт через VPN, — запросами к реле с привязкой
-- к WAN: правило на них не действует, поэтому рабочей связи они не мешают.
--
-- Решения принимает M.step — без обращений к системе: всё, что нужно узнать или сделать, он
-- просит у «мира» (M.world — настоящий, в тестах — поддельный). Запускает его сторож
-- (bin/log-guard.sh) раз в UPLINK_INTERVAL секунд. Промежутки времени — по работе роутера, а не
-- по часам: после отключения питания часы отстают.

local json = require("json")
local util = require("util")
local ndm = require("ndm")
local xray = require("xray")
local sysinfo = require("sysinfo")
local L = require("i18n").L

local M = {}

-- Те же числа — в xp_uplink_drop (bin/common.sh). BusyBox ip знает таблицы только до 1023, у
-- самой KeeneticOS они начинаются с 16384.
M.TABLE = "880"
M.PRIO = "88"

-- Сколько секунд между проверками снаружи, пока всё хорошо, и до следующей попытки, пока нет.
M.CHECK_EVERY = 1800
M.SOON = 20
-- Неудачных проверок подряд до переключения на VPN: если реле напрямую не отвечают и если
-- отвечают (тогда, скорее всего, роутер вот-вот вернётся в облако сам).
M.FAILS = 3
M.FAILS_OPEN = 6
-- Столько неудач через VPN — он не помог; пауза до следующей попытки, если прямой путь открыт.
M.FAILS_VPN = 6
M.VPN_PAUSE = 600
-- После стольких неудач подряд проверять реже — раз в RARE секунд.
M.FAILS_MANY = 20
M.RARE = 300
-- Пока связь идёт через VPN: как часто пробовать прямой путь, сколько он должен быть открыт до
-- возврата, сколько ждать роутер в облаке после него и паузы после неудачного возврата.
M.PROBE_EVERY = 600
M.STABLE = 3600
M.VERIFY = 90
M.TRY_FIRST = 3600
M.TRY_MAX = 86400
-- DNS: свой запрос, если счётчики ответов не растут; неудач подряд до переключения; пауза, если
-- не помог и VPN.
M.DNS_EVERY = 120
M.DNS_FAILS = 2
M.DNS_RETRY = 1800
-- Узнаёт ли DNS имена VPN-серверов, а пока роутер не виден снаружи — и имена облака.
M.NAMES_EVERY = 300
-- Известные адреса: как часто узнавать заново, сколько дней помнить, через сколько дней обновлять
-- отметку в файле (флешку без нужды не трогать) и сколько их хранить.
M.LEARN_EVERY = 21600
M.KEEP_DAYS = 60
M.REFRESH_DAYS = 15
M.MAX_KNOWN = 96
-- Имена VPN-серверов: сколько имён и адресов у каждого помнить. Узнавать имена не дольше стольких
-- секунд за круг — остальные на следующем.
M.MAX_NAMES = 150
M.MAX_IPS = 3
M.LEARN_BUDGET = 15
-- Снаружи не видно столько секунд — предупреждение на вкладке «Статус».
M.WARN_AFTER = 900
-- Соединение через облако старше — кто-то подключён: связь ему не рвать.
M.SESSION = 60

-- Состояния агента облака, когда связь есть.
local AGENT_GOOD = { ACTIVE = true, ROUTINE = true }
-- Порты, по которым узнаются соединения роутера с облаком: сигнальные, агент, реле.
local CLOUD_PORTS = {
  ["5683"] = true, ["5684"] = true, ["5685"] = true, ["4044"] = true, ["9"] = true,
  ["8081"] = true, ["8090"] = true,
}
-- Имена, которых нет в сведениях KeeneticOS (они внутри агента облака).
local AGENT_HOSTS = { "master.keenetic.cloud", "master.netcraze.cloud" }
-- Зоны, в которых есть любое имя: случайного имени нет в кэше, и ответить может только сервер.
local DNS_ZONES = { "ya.ru", "blogspot.com" }

---------------------------------------------------------------------------
-- Разбор: сведения KeeneticOS, адреса, ответы команд (без обращений к системе)
---------------------------------------------------------------------------

local function obj(v) return json.is_object(v) and v or {} end
local function str(v) return type(v) == "string" and v ~= "" and v or nil end
-- Список KeeneticOS отдаёт массивом, но единственный элемент может прийти и просто объектом.
local function list(v)
  if json.is_object(v) then return { v } end
  return type(v) == "table" and v or {}
end

--- Адрес IPv4 в интернете (не внутренний, не служебный)?
function M.public_ipv4(ip)
  local a, b, c, d = tostring(ip):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if a > 255 or b > 255 or c > 255 or d > 255 then return false end
  if a == 0 or a == 10 or a == 127 or a >= 224 then return false end
  if a == 100 and b >= 64 and b <= 127 then return false end
  if a == 169 and b == 254 then return false end
  if a == 172 and b >= 16 and b <= 31 then return false end
  if a == 192 and (b == 168 or (b == 0 and (c == 0 or c == 2))) then return false end
  if a == 198 and (b == 18 or b == 19 or (b == 51 and c == 100)) then return false end
  if a == 203 and b == 0 and c == 113 then return false end
  return true
end

local function is_ipv4(s)
  return type(s) == "string" and s:match("^%d+%.%d+%.%d+%.%d+$") ~= nil
end

local function is_host(s)
  return type(s) == "string" and #s <= 253 and s:match("^[%w][%w%-%.]*%.%a[%w%-]*$") ~= nil
end

--- Сколько настоящих ответов получил DNS-прокси роутера: сумма столбца A.Rcvd. Отказы и
--- «такого имени нет» он считает отдельно (NX.Rcvd), туда же попадают ошибки связи.
function M.dns_answers(stat)
  local n
  for line in (stat or ""):gmatch("[^\n]+") do
    local a = line:match("^%s*%S+%s+%d+%s+%d+%s+(%d+)%s+%d+%s")
    if a then n = (n or 0) + tonumber(a) end
  end
  return n
end

--- Сведения KeeneticOS (ndm.show) → то, что нужно здесь:
---   access — cloud (через облако) или direct (белый адрес), name — имя роутера в KeenDNS,
---   agent — состояние связи с облаком, relays — адреса реле, session — кто-то подключён,
---   hosts — имена, связь с которыми нужна роутеру; dns — адреса DNS-серверов (множество),
---   dns_hosts — серверы, заданные именем, dns_private — есть серверы с внутренним адресом,
---   answers — счётчик их ответов самому роутеру (nil — неизвестен).
function M.facts_of(r)
  r = r or {}
  local nd, agent = obj(r["ndns"]), obj(obj(obj(r["cloud"]).agent).service)
  local f = { access = str(nd.access), agent = str(agent.state), relays = {}, hosts = {}, dns = {}, dns_hosts = {} }
  local name, domain = str(nd.booked), str(nd.domain)
  local full = name and domain and (name .. "." .. domain):lower()
  if is_host(full) then f.name = full end

  local have = {}
  local function relay(v)
    for ip in (str(v) or ""):gmatch("%d+%.%d+%.%d+%.%d+") do
      if M.public_ipv4(ip) and not have[ip] then
        have[ip] = true
        f.relays[#f.relays + 1] = ip
      end
    end
  end
  relay(agent.target_host)
  relay(agent.target_list)
  for _, t in ipairs(list(obj(nd.ttp).tunnel)) do
    t = obj(t)
    relay(t["target-remote"])
    -- Закрытое соединение остаётся в списке ещё несколько минут — с полем linger.
    if not t.linger and (tonumber(t.uptime) or 0) >= M.SESSION then f.session = true end
  end

  local function host(v)
    v = str(v)
    if v and is_host(v) and not have[v:lower()] then
      have[v:lower()] = true
      f.hosts[#f.hosts + 1] = v:lower()
    end
  end
  host(obj(r["ndss"]).host)
  host(obj(obj(r["internet status"]).captive).host)
  host((str(obj(r["acme"])["directory-uri"]) or ""):match("^https?://([^/:]+)"))
  if #f.hosts > 0 then for _, h in ipairs(AGENT_HOSTS) do host(h) end end

  local function server(v)
    v = str(v)
    if not v then return end
    v = (v:match("^%a+://([^/]+)") or v):gsub(":%d+$", "")
    if is_ipv4(v) then
      if M.public_ipv4(v) then f.dns[v] = true elseif not v:match("^127%.") then f.dns_private = true end
    elseif is_host(v) then
      f.dns_hosts[v:lower()] = true
    end
  end
  for _, p in ipairs(list(obj(r["dns-proxy"])["proxy-status"])) do
    p = obj(p)
    for line in ("\n" .. (str(p["proxy-config"]) or "")):gmatch("\ndns_server%s*=%s*([^\n]+)") do
      server(line:match("^%S+"))
      server(line:match("#%s*([^%s@]+)")) -- DoH и DoT: в строке — внутренний адрес, настоящий — в примечании
    end
    for _, s in ipairs(list(obj(p["proxy-https"])["server-https"])) do server(obj(s).uri) end
    for _, s in ipairs(list(obj(p["proxy-tls"])["server-tls"])) do server(obj(s).address) end
    -- Счётчик — только общего прокси: через него узнаёт имена сам роутер. У каждой политики прокси
    -- свой, и устройствам в политике с Proxy0 ответы приходят через VPN.
    if p["proxy-name"] == "System" then f.answers = M.dns_answers(str(p["proxy-stat"])) end
  end
  for _, s in ipairs(list(obj(r["ip name-server"]).server)) do server(obj(s).address) end
  return f
end

--- Что ответили на запрос к имени роутера: yes — сам роутер, no — облако его не видит,
--- refused — облако отказало по другой причине (о связи с роутером это не говорит), nil —
--- никто не ответил. Строка на ответ: код, Server, X-Detail, Location (через табуляцию).
function M.verdict(text, name)
  local rank = { yes = 3, no = 2, refused = 1 }
  local best
  for code, server, detail, location in (text or ""):gmatch("(%d%d%d)\t([^\t\n]*)\t([^\t\n]*)\t([^\t\n]*)\n") do
    if code ~= "000" then
      local v = "refused"
      if detail ~= "" or server:lower():find("ndns", 1, true) then
        if detail:lower():find("not reachable", 1, true) or (detail == "" and (code == "503" or code == "404")) then v = "no" end
      elseif server:lower() == "web server" or location:lower():find("://" .. name, 1, true) then
        v = "yes"
      end
      if not best or rank[v] > rank[best] then best = v end
    end
  end
  return best
end

--- Ответ nslookup: адреса IPv4 и признак — true (сервер ответил, пусть и «такого имени нет») или
--- false. «Temporary failure» бывает и при исправном DNS, поэтому отказ — ещё не приговор.
function M.parse_nslookup(text)
  text = "\n" .. (text or "")
  local ips = {}
  local body = text:match("\nName:(.*)$")
  if body then
    for ip in body:gmatch("Address[^:\n]*:%s*(%d+%.%d+%.%d+%.%d+)") do ips[#ips + 1] = ip end
    return ips, true
  end
  for _, s in ipairs({ "Name or service not known", "NXDOMAIN", "does not resolve", "No address associated" }) do
    if text:find(s, 1, true) then return ips, true end
  end
  return ips, false
end

--- Адреса, с которыми по портам облака соединяется сам роутер (own — его адреса), из
--- /proc/net/nf_conntrack. Видны и попытки без ответа — так находятся адреса, которых
--- KeeneticOS не называет.
function M.own_flows(text, own)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local src, dst, port = line:match("src=([%d%.]+) dst=([%d%.]+) sport=%d+ dport=(%d+)")
    if port and CLOUD_PORTS[port] and own[src] and M.public_ipv4(dst) then out[dst] = true end
  end
  return out
end

--- Интерфейс прямого выхода в интернет: маршрут по умолчанию с наименьшей метрикой, не Proxy0.
function M.wan_device(routes, tun)
  local dev, best
  for line in (routes or ""):gmatch("[^\n]+") do
    if line:match("^default%s") then
      local d = line:match("%sdev%s+([%w%.%-_@]+)")
      local m = tonumber(line:match("%smetric%s+(%d+)")) or 0
      if d and d ~= tun and (not best or m < best) then dev, best = d, m end
    end
  end
  return dev
end

--- Таблица панели: адреса из `ip route show table …` и есть ли правило в `ip rule show`.
function M.parse_table(routes, rules)
  local ips = {}
  for line in (routes or ""):gmatch("[^\n]+") do
    local ip = line:match("^(%d+%.%d+%.%d+%.%d+)")
    if ip then ips[ip] = true end
  end
  local rule = false
  for line in (rules or ""):gmatch("[^\n]+") do
    if (line .. " "):find("%slookup%s+" .. M.TABLE .. "%s") then rule = true end
  end
  return ips, rule
end

---------------------------------------------------------------------------
-- Известные адреса: uplink.known
---------------------------------------------------------------------------

-- Строка файла: вид (relay — реле, cloud — остальное для облака, dns — DNS-сервер, заданный
-- именем), адрес, день, когда его видели, имя («-» — без имени).
function M.parse_known(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local kind, ip, day, host = line:match("^(%l+) (%d+%.%d+%.%d+%.%d+) (%d+) (%S+)$")
    if (kind == "relay" or kind == "cloud" or kind == "dns") and M.public_ipv4(ip) and #out < M.MAX_KNOWN then
      out[#out + 1] = { kind = kind, ip = ip, day = tonumber(day), host = host }
    end
  end
  return out
end

function M.format_known(known)
  local out = {}
  for i, e in ipairs(known) do out[i] = ("%s %s %d %s\n"):format(e.kind, e.ip, e.day, e.host or "-") end
  return table.concat(out)
end

--- Дополнить known тем, что видно сейчас (seen — список { kind, ip, host }; day — номер дня).
--- true — файл пора переписать: новый адрес, давно не обновлялась отметка или адрес устарел.
function M.merge_known(known, seen, day)
  local index, changed = {}, false
  for _, e in ipairs(known) do index[e.kind .. e.ip] = e end
  for _, s in ipairs(seen) do
    local e = index[s.kind .. s.ip]
    if not e then
      e = { kind = s.kind, ip = s.ip, day = day, host = s.host or "-" }
      known[#known + 1] = e
      index[s.kind .. s.ip] = e
      changed = true
    elseif day - e.day >= M.REFRESH_DAYS then
      e.day = day
      changed = true
    end
  end
  for i = #known, 1, -1 do
    if day - known[i].day > M.KEEP_DAYS then
      table.remove(known, i)
      changed = true
    end
  end
  while #known > M.MAX_KNOWN do
    local old = 1
    for i, e in ipairs(known) do if e.day < known[old].day then old = i end end
    table.remove(known, old)
    changed = true
  end
  return changed
end

---------------------------------------------------------------------------
-- Адреса VPN-серверов, заданных именем: uplink.hosts и строки в /etc/hosts
---------------------------------------------------------------------------

-- Метка наших строк в /etc/hosts; та же — в xp_hosts_drop (bin/common.sh) и S85xray-panel.
local HOSTS_MARK, HOSTS_MARKED = "# xray-panel", "# xray%-panel%s*$"

--- uplink.hosts: строки «АДРЕС имя» → { [имя] = { адреса } }.
function M.parse_hosts(text)
  local out, n = {}, 0
  for ip, name in (text or ""):gmatch("(%S+) ([^%s]+)\n") do
    if M.public_ipv4(ip) and is_host(name) then
      if not out[name] and n < M.MAX_NAMES then
        out[name] = {}
        n = n + 1
      end
      local ips = out[name]
      if ips and #ips < M.MAX_IPS then ips[#ips + 1] = ip end
    end
  end
  return out
end

local function host_lines(hosts, skip, tail)
  local names, out = {}, {}
  for name in pairs(hosts) do if not skip[name] then names[#names + 1] = name end end
  table.sort(names)
  for _, name in ipairs(names) do
    for _, ip in ipairs(hosts[name]) do out[#out + 1] = ip .. " " .. name .. tail .. "\n" end
  end
  return table.concat(out)
end

function M.format_hosts(hosts)
  return host_lines(hosts, {}, "")
end

--- Имена, у которых есть адрес в тексте /etc/hosts.
function M.hosts_names(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local names = line:gsub("#.*", ""):match("^%s*%S+%s+(.*)$")
    for name in (names or ""):gmatch("%S+") do out[name:lower()] = true end
  end
  return out
end

--- Текст /etc/hosts с нашими строками (hosts — nil: без них). Чужие строки остаются как есть, а
--- имена, которым адрес уже задал кто-то другой, не повторяются.
function M.merge_hosts(text, hosts)
  local keep = {}
  for line in (text or ""):gmatch("[^\n]*\n?") do
    if line ~= "" and not line:find(HOSTS_MARKED) then keep[#keep + 1] = line end
  end
  local own = table.concat(keep)
  if not hosts then return own end
  local lines = host_lines(hosts, M.hosts_names(own), " " .. HOSTS_MARK)
  if lines ~= "" and own ~= "" and own:sub(-1) ~= "\n" then own = own .. "\n" end
  return own .. lines
end

--- Запомнить адреса имени (ips — ответ DNS). true — они изменились.
function M.merge_host(hosts, name, ips)
  local fresh, has = {}, {}
  for _, ip in ipairs(ips) do
    if M.public_ipv4(ip) and not has[ip] then
      has[ip] = true
      fresh[#fresh + 1] = ip
    end
  end
  if #fresh == 0 then return false end
  -- Адреса те же, но в другом порядке (так отвечают серверы, у которых их много), — не менять.
  local old, same = hosts[name] or {}, 0
  for _, ip in ipairs(old) do if has[ip] then same = same + 1 end end
  if #old > 0 and same == #old and #old == math.min(#fresh, M.MAX_IPS) then return false end
  hosts[name] = table.move(fresh, 1, math.min(#fresh, M.MAX_IPS), 1, {})
  return true
end

---------------------------------------------------------------------------
-- Состояние (в оперативной памяти) и выбор пользователя
---------------------------------------------------------------------------

-- Имена на _up — время по работе роутера (0 — нет), на _at — по часам, для показа.
local NUMBERS = {
  "time", "checked_at", "agent_ok", "fails", "check_up", "down_up", "problem",
  "cloud_up", "cloud_at", "verify_up", "vpn_up", "probe_up", "open_up", "try_up", "try_pause",
  "dns_up", "dns_at", "dns_fails", "dns_check_up", "dns_try_up", "dns_pause", "dns_answers", "learn_up",
  "learn_pos", "learn_new", -- с какого имени продолжить: плановый круг и только новые серверы
  "pinned", "lost", "names_up", "ask_up", -- нужны ли адреса серверов в /etc/hosts; сколько раз
  -- подряд DNS не узнал их имён; когда спросить снова о них и об именах облака
}
local WORDS = {
  state = { ok = true, na = true, off = true },
  access = { cloud = true, direct = true, none = true },
  cloud = { direct = true, vpn = true },
  outside = { yes = true, no = true },
  dns = { direct = true, vpn = true },
  dns_ok = { yes = true, no = true },
  dns_note = { private = true, named = true, vpn = true, none = true },
}

function M.parse_state(text)
  local kv, st = {}, {}
  for k, v in (text or ""):gmatch("([%w_]+)=([^\n]*)") do kv[k] = v end
  for _, k in ipairs(NUMBERS) do st[k] = math.tointeger(tonumber(kv[k])) or 0 end
  for k, allowed in pairs(WORDS) do st[k] = allowed[kv[k]] and kv[k] or "" end
  if st.cloud == "" then st.cloud = "direct" end
  if st.dns == "" then st.dns = "direct" end
  st.name = is_host(kv.name) and kv.name or ""
  -- Имя облака, из-за которого запросы к DNS пошли через VPN, и отпечаток списка серверов.
  st.dns_name = is_host(kv.dns_name) and kv.dns_name or ""
  st.lists = (kv.lists or ""):match("^[%x%-]+$") or ""
  return st
end

function M.format_state(st)
  local out = {}
  for _, k in ipairs(NUMBERS) do out[#out + 1] = k .. "=" .. math.floor(st[k] or 0) end
  for k in pairs(WORDS) do out[#out + 1] = k .. "=" .. (st[k] or "") end
  for _, k in ipairs({ "name", "dns_name", "lists" }) do out[#out + 1] = k .. "=" .. (st[k] or "") end
  table.sort(out)
  return table.concat(out, "\n") .. "\n"
end

function M.paths(conf)
  local dir = util.dirname(conf.SUB_FILE)
  return {
    state = conf.RUN_DIR .. "/xray-panel-uplink.state",
    known = dir .. "/uplink.known",
    hosts = dir .. "/uplink.hosts",
    prefs = dir .. "/uplink.prefs",
  }
end

--- Выбор пользователя: { enabled } — вести связь через VPN, если напрямую не получается.
function M.load_prefs(conf)
  local text = util.read_file(M.paths(conf).prefs, 1024) or ""
  return { enabled = ("\n" .. text):match("\nenabled=(%d)") ~= "0" }
end

function M.save_prefs(conf, p)
  return util.write_file_atomic(M.paths(conf).prefs, "enabled=" .. (p.enabled and 1 or 0) .. "\n", true)
end

--- Раз в сколько секунд сторож проверяет связь (0 — выключено в panel.conf).
function M.interval(conf)
  local n = math.tointeger(tonumber(conf.UPLINK_INTERVAL)) or 60
  if n <= 0 then return 0 end
  return math.max(n, 30)
end

---------------------------------------------------------------------------
-- Решения. w — «мир»: now (секунды работы роутера), time (часы), enabled, st, known и методы:
--   facts()      — сведения KeeneticOS (M.facts_of) или nil
--   outside(f)   — виден ли роутер снаружи (M.verdict)
--   tunnel()     — работает ли VPN;  direct(адреса) — отвечают ли реле напрямую (nil — не узнать)
--   dns()        — отвечает ли DNS роутера (nil — проверить нечем)
--   resolve(имя), flows() — адреса;  excluded() — адреса VPN-серверов;  spent() — секунд с начала
--   server_names() — имена VPN-серверов, server_name() — имя текущего (nil — у него IP-адрес),
--   lists() — отпечаток списка серверов;  hosts, save_hosts() — их адреса;  pin(да/нет) — записать
--   их в /etc/hosts (true — файл изменён);  server_named() — без DNS до текущего сервера не достать
--   apply(адреса) — направить через VPN ровно эти адреса;  save_known();  event(текст)
---------------------------------------------------------------------------

local function span(sec)
  local m = math.max(1, (sec + 30) // 60)
  if m < 60 then return L("%d мин", "%d min"):format(m) end
  if m < 1440 then return L("%d ч %d мин", "%d h %d min"):format(m // 60, m % 60) end
  return L("%d д %d ч", "%d d %d h"):format(m // 1440, m % 1440 // 60)
end

-- Направить через VPN то, что сейчас должно идти через него.
local function sync(w, f)
  local st, want = w.st, {}
  if st.cloud == "vpn" then
    for _, e in ipairs(w.known) do if e.kind ~= "dns" then want[e.ip] = true end end
    for _, ip in ipairs(f.relays) do want[ip] = true end
  end
  if st.dns == "vpn" then
    for ip in pairs(f.dns) do want[ip] = true end
    for _, e in ipairs(w.known) do if e.kind == "dns" and f.dns_hosts[e.host] then want[e.ip] = true end end
  end
  return w:apply(want)
end

-- Запомнить увиденные адреса (кроме адресов VPN-серверов).
local function remember(w, seen)
  local fresh = {}
  local index = {}
  for _, e in ipairs(w.known) do index[e.kind .. e.ip] = true end
  local excluded
  for _, s in ipairs(seen) do
    if index[s.kind .. s.ip] then
      fresh[#fresh + 1] = s
    else
      excluded = excluded or w:excluded()
      if not excluded[s.ip] then fresh[#fresh + 1] = s end
    end
  end
  if M.merge_known(w.known, fresh, w.time // 86400) then w:save_known() end
end

local function remember_flows(w)
  local seen = {}
  for ip in pairs(w:flows()) do seen[#seen + 1] = { kind = "cloud", ip = ip } end
  remember(w, seen)
end

-- Адреса имён, которые нужны роутеру, и VPN-серверов: узнать, пока DNS отвечает.
local function learn(w, f)
  local st, seen, asked, got = w.st, {}, 0, 0
  local names, changed = {}, false
  if st.learn_pos == 0 then st.learn_new = 0 end
  for _, h in ipairs(w:server_names()) do names[#names + 1] = { kind = "server", host = h } end
  -- Туннель не работает — возможно, DNS уже отвечает неправду: прежние адреса серверов вернее.
  if #names > 0 then
    if w:tunnel() then
      local wanted = {}
      for _, n in ipairs(names) do wanted[n.host] = true end
      for h in pairs(w.hosts) do if not wanted[h] then w.hosts[h], changed = nil, true end end
    else
      names, st.learn_new = {}, 1
    end
  end
  for _, h in ipairs(f.hosts) do names[#names + 1] = { kind = "cloud", host = h } end
  local dns = {}
  for h in pairs(f.dns_hosts) do dns[#dns + 1] = h end
  table.sort(dns)
  for _, h in ipairs(dns) do names[#names + 1] = { kind = "dns", host = h } end

  local i = st.learn_pos < #names and st.learn_pos + 1 or 1
  st.learn_pos = 0
  while i <= #names do
    local n = names[i]
    asked = asked + 1
    local ips = w:resolve(n.host)
    if #ips > 0 then got = got + 1 end
    if n.kind == "server" then
      if M.merge_host(w.hosts, n.host, ips) then changed = true end
    else
      for _, ip in ipairs(ips) do
        if M.public_ipv4(ip) then seen[#seen + 1] = { kind = n.kind, ip = ip, host = n.host } end
      end
    end
    if i < #names and w:spent() >= M.LEARN_BUDGET then
      st.learn_pos = i
      w.soon = true
      break
    end
    i = i + 1
  end
  if changed then w:save_hosts() end
  for ip in pairs(w:flows()) do seen[#seen + 1] = { kind = "cloud", ip = ip } end
  remember(w, seen)
  if st.learn_pos == 0 then st.learn_up = w.now + ((got * 2 >= asked) and M.LEARN_EVERY or 900) end
end

-- Список серверов изменился (или на плановом круге не работал туннель): узнать адреса новых имён,
-- не дожидаясь следующего. Роутер могут увезти туда, где DNS не отвечает, сразу после настройки.
local function learn_new(w)
  local st, names, changed = w.st, w:server_names(), false
  local works
  for i = st.learn_new, #names do
    if not w.hosts[names[i]] then
      if works == nil then works = w:tunnel() end
      if not works then
        st.learn_new = i
        return
      end
      if M.merge_host(w.hosts, names[i], w:resolve(names[i])) then changed = true end
      if i < #names and w:spent() >= M.LEARN_BUDGET then
        if changed then w:save_hosts() end
        st.learn_new, w.soon = i + 1, true
        return
      end
    end
  end
  st.learn_new = 0
  if changed then w:save_hosts() end
end

local function resolves(w, host)
  for _, ip in ipairs(w:resolve(host)) do if M.public_ipv4(ip) then return true end end
  return false
end

-- DNS отвечает, но имён VPN-серверов не узнаёт: провайдер убрал имя или в этой сети открыты не
-- все. Судить по текущему серверу, а если у него IP-адрес — по двум запомненным: запасные
-- понадобятся поиску.
local function server_lost(w)
  local cur, names = w:server_name(), {}
  if not cur then
    for h in pairs(w.hosts) do names[#names + 1] = h end
    table.sort(names)
  elseif w.hosts[cur] then
    names[1] = cur
  end
  for i = 1, math.min(#names, 2) do if resolves(w, names[i]) then return false end end
  return #names > 0
end

-- Имена, которых DNS не узнаёт (хватит трёх), nil — узнаёт все.
local function unknown_names(w, hosts)
  local out = {}
  for _, h in ipairs(hosts) do
    if not resolves(w, h) then out[#out + 1] = h end
    if #out == 3 then break end
  end
  return out[1] and out or nil
end

-- Реле, к которым можно обратиться напрямую: названные сейчас, иначе — известные раньше.
local function relays(w, f)
  if #f.relays > 0 then return f.relays end
  local out = {}
  for _, e in ipairs(w.known) do if e.kind == "relay" then out[#out + 1] = e.ip end end
  return out
end

local function cloud_seen(w)
  local st = w.st
  st.outside, st.fails, st.down_up = "yes", 0, 0
  st.check_up = w.now + M.CHECK_EVERY
  if st.problem == 1 then
    st.problem = 0
    w:event(L("удалённый доступ: роутер снова виден снаружи", "remote access: the router is visible from outside again"))
  end
end

local function cloud_lost(w)
  local st = w.st
  st.outside = "no"
  st.fails = st.fails + 1
  st.check_up = w.now + (st.fails >= M.FAILS_MANY and M.RARE or 0)
  if st.down_up == 0 then st.down_up = w.now end
  w.soon = st.fails < 10
end

-- again — прямой путь не подтвердился: это продолжение прежнего переключения, без событий.
local function cloud_to_vpn(w, f, again)
  local st = w.st
  remember_flows(w)
  st.cloud = "vpn"
  if not sync(w, f) then
    st.cloud = "direct"
    st.vpn_up = w.now + 300
    return
  end
  if not again then st.cloud_up, st.cloud_at = 0, w.time end
  st.fails, st.check_up, st.open_up = 0, w.now, 0
  st.probe_up = w.now + M.PROBE_EVERY
  w.soon = true
end

local function cloud_to_direct(w, f)
  local st = w.st
  st.cloud, st.cloud_up, st.fails, st.open_up = "direct", 0, 0, 0
  st.check_up = w.now
  sync(w, f)
end

local function cloud_step(w, f)
  local st = w.st
  st.access = f.name and (f.access == "cloud" and "cloud" or "direct") or "none"
  if st.access ~= "cloud" then
    st.outside, st.fails, st.verify_up, st.down_up, st.problem, st.agent_ok = "", 0, 0, 0, 0, 0
    if st.cloud == "vpn" then cloud_to_direct(w, f) end
    return
  end

  local good = AGENT_GOOD[f.agent] == true
  local lost = st.agent_ok == 1 and f.agent ~= nil and not good
  st.agent_ok = good and 1 or 0
  local verifying = st.verify_up > 0
  if not (verifying or lost or w.now >= st.check_up) then return end

  local seen = w:outside(f)
  if seen == "refused" then
    -- Облако ответило, но не о том, на связи ли роутер: верить сведениям KeeneticOS. Сразу
    -- после возврата они ещё прежние — подождать.
    if verifying and w.now < st.verify_up then
      seen = "no"
    elseif good then
      seen = "yes"
    else
      seen = f.agent and "no" or nil
    end
  end
  st.checked_at = w.time

  if st.cloud == "direct" then
    if seen == "yes" then
      if st.cloud_up > 0 then
        w:event(L("удалённый доступ: облако KeenDNS снова отвечает напрямую — связь с ним идёт прямым путём (через VPN шла около %s)",
          "remote access: the KeenDNS cloud responds directly again, so the direct path is used (it went through the VPN for about %s)")
          :format(span(w.now - st.cloud_up)))
      end
      st.verify_up, st.try_pause, st.cloud_up, st.cloud_at = 0, 0, 0, 0
      cloud_seen(w)
    elseif seen == "no" and verifying then
      st.outside = "no"
      w.soon = true
      if w.now >= st.verify_up then
        st.verify_up = 0
        st.try_pause = math.min(math.max(st.try_pause * 2, M.TRY_FIRST), M.TRY_MAX)
        st.try_up = w.now + st.try_pause
        cloud_to_vpn(w, f, true)
      end
    elseif seen == "no" then
      cloud_lost(w)
      -- Реле напрямую не отвечают — ждать нечего. Отвечают — дать роутеру время вернуться самому
      -- (а если VPN недавно не помог — не пробовать его снова сразу).
      if st.fails >= M.FAILS and (w:direct(relays(w, f)) ~= true
        or (st.fails >= M.FAILS_OPEN and w.now >= st.vpn_up)) then
        cloud_to_vpn(w, f)
      end
    else
      -- VPN не отвечает: узнать, виден ли роутер, не у кого.
      st.outside = ""
      st.verify_up = 0
      st.check_up = w.now + ((good or not f.agent) and M.RARE or 0)
    end
    return
  end

  if seen == nil and w:tunnel() then seen = "no" end -- до облака не достать и через VPN
  if seen == "yes" then
    if st.cloud_up == 0 then
      st.cloud_up = w.now
      w:event(L("удалённый доступ: облако KeenDNS не отвечает напрямую — связь роутера с ним идёт через VPN",
        "remote access: the KeenDNS cloud does not respond directly, so the router reaches it through the VPN"))
    end
    cloud_seen(w)
  elseif seen == "no" then
    cloud_lost(w)
    -- Возможно, роутер пробует адрес, которого панель ещё не знает.
    remember_flows(w)
    sync(w, f)
    -- VPN не помогает — чаще узнавать, не открылся ли прямой путь (return_step).
    if st.fails >= M.FAILS_VPN then st.probe_up = w.now end
  else
    -- VPN не работает. Если облако доступно напрямую — вернуться к нему, иначе ждать VPN:
    -- маршруты не мешают, и связь восстановится вместе с ним.
    st.outside = ""
    st.check_up = w.now
    if w:direct(relays(w, f)) then
      if st.cloud_up > 0 then
        w:event(L("удалённый доступ: VPN не отвечает, а облако KeenDNS доступно напрямую — связь с ним идёт прямым путём",
          "remote access: the VPN does not respond, but the KeenDNS cloud is available directly, so the direct path is used"))
      end
      cloud_to_direct(w, f)
    end
  end
end

local function dns_to_direct(w, f)
  w.st.dns, w.st.dns_up, w.st.dns_at = "direct", 0, 0
  sync(w, f)
end

-- Отвечает ли DNS и узнаёт ли хоть одно из этих имён (nil — неважно какие): возвращает его или "".
-- Одного хватит: остальных может не быть нигде.
local function dns_works(w, names)
  if not (w:dns() or w:dns()) then return nil end
  if not names then return "" end
  for _, h in ipairs(names) do if resolves(w, h) then return h end end
  return nil
end

local function dns_step(w, f)
  local st = w.st
  -- Счётчик ответов вырос — DNS работает, спрашивать самим незачем.
  local ok
  if f.answers and st.dns_answers > 0 and f.answers > st.dns_answers then ok = true end
  st.dns_answers = f.answers or 0
  -- Пора решить, нужны ли запомненные адреса: DNS один раз не узнал имени сервера или только что
  -- снова стал отвечать напрямую.
  local decide = st.dns == "direct" and (st.lost == 1 or (st.pinned == 1 and st.lost == 0))
  if ok == nil then
    if st.dns_fails == 0 and not decide and w.now < st.dns_check_up then return end
    ok = w:dns()
  end
  st.dns_check_up = w.now + M.DNS_EVERY
  if ok == nil then
    st.dns_ok, st.dns_fails = "", 0
    return
  end
  st.dns_ok = ok and "yes" or "no"
  st.dns_fails = ok and 0 or st.dns_fails + 1
  if not ok and st.dns_fails < 5 then w.soon = true end

  if st.dns == "direct" then
    -- Роутер не виден снаружи: возможно, он не может узнать адрес облака.
    local unknown
    if ok and st.fails >= M.FAILS and w.now >= math.max(st.ask_up, st.dns_try_up) then
      st.ask_up = w.now + M.NAMES_EVERY
      unknown = unknown_names(w, f.hosts)
    end
    if ok and not unknown then
      st.dns_note = ""
      if decide or w.now >= st.names_up then
        st.names_up = w.now + M.NAMES_EVERY
        st.lost = server_lost(w) and math.min(st.lost + 1, M.DNS_FAILS) or 0
      end
      if st.lost == 1 then
        w.soon = true -- проверить ещё раз, а пока оставить как есть
      else
        st.pinned = st.lost > 0 and 1 or 0
        w:pin(st.pinned == 1)
      end
      return
    end
    if not ok and st.dns_fails < M.DNS_FAILS then return end
    -- Без DNS не найти и VPN-серверы, заданные именем: дать Xray адреса, которые запомнены.
    -- Он замечает их за несколько секунд, поэтому дальше — на следующем круге.
    st.pinned = 1
    if w:pin(true) then
      w.soon = true
      if unknown then st.ask_up = 0 end
      return
    end
    if w.now < st.dns_try_up then return end
    local any = next(f.dns) ~= nil
    for _, e in ipairs(w.known) do if e.kind == "dns" and f.dns_hosts[e.host] then any = true end end
    if not any then
      st.dns_note = "private"
    elseif w:server_named() then
      -- Адреса сервера панель не знает: чтобы соединиться с ним, Xray сам спросит DNS роутера —
      -- получился бы круг.
      st.dns_note = "named"
    elseif not w:tunnel() then
      st.dns_note = "vpn"
    else
      st.dns = "vpn"
      local name = sync(w, f) and dns_works(w, unknown)
      if name then
        st.dns_ok, st.dns_note, st.dns_fails, st.dns_name = "yes", "", 0, name
        st.dns_up, st.dns_at = w.now, w.time
        st.dns_pause = M.TRY_FIRST
        st.dns_try_up = w.now + st.dns_pause
        if st.cloud == "direct" then
          st.open_up = 0
          st.probe_up = w.now + M.PROBE_EVERY
        end
        w:event(unknown and L("DNS: серверы роутера напрямую узнают не все имена — запросы к ним идут через VPN",
          "DNS: the router's servers do not resolve all names directly, so requests to them go through the VPN")
          or L("DNS: серверы роутера не отвечают напрямую — запросы к ним идут через VPN",
            "DNS: the router's servers do not respond directly, so requests to them go through the VPN"))
      else
        dns_to_direct(w, f)
        st.dns_note = "none"
        st.dns_try_up = w.now + M.DNS_RETRY
      end
    end
    return
  end

  if not ok and st.dns_fails >= M.DNS_FAILS then
    -- Через VPN DNS больше не отвечает: хуже напрямую не будет.
    dns_to_direct(w, f)
    st.dns_try_up = w.now
    return
  end
  if not ok then return end
  -- Пора ли проверить прямой путь: когда он открыт достаточно долго, а если узнать это нельзя
  -- (реле неизвестны) — просто по времени. Проверка — сам возврат: занимает секунды.
  local open = st.open_up > 0 and w.now - st.open_up >= M.STABLE
  if w.now >= st.dns_try_up and (open or #relays(w, f) == 0) then
    local since, at = st.dns_up, st.dns_at
    dns_to_direct(w, f)
    if dns_works(w, st.dns_name ~= "" and { st.dns_name } or nil) then
      st.dns_pause = 0
      w:event(L("DNS: серверы роутера снова отвечают напрямую — запросы идут прямым путём",
        "DNS: the router's servers respond directly again, so requests take the direct path"))
    else
      st.dns, st.dns_up, st.dns_at = "vpn", since, at
      sync(w, f)
      st.dns_pause = math.min(math.max(st.dns_pause * 2, M.TRY_FIRST), M.TRY_MAX)
      st.dns_try_up = w.now + st.dns_pause
    end
  end
end

-- Пока что-то идёт через VPN — открыт ли прямой путь, и не пора ли вернуть на него облако.
local function return_step(w, f)
  local st = w.st
  if st.cloud ~= "vpn" and st.dns ~= "vpn" then return end
  if w.now >= st.probe_up then
    st.probe_up = w.now + M.PROBE_EVERY
    if w:direct(relays(w, f)) then
      if st.open_up == 0 then st.open_up = w.now end
    else
      st.open_up = 0
    end
  end
  if st.cloud ~= "vpn" then return end
  if st.fails >= M.FAILS_VPN then
    -- Через VPN до облака не достать: если напрямую можно, там и пробовать.
    if st.open_up > 0 then
      st.vpn_up = w.now + M.VPN_PAUSE
      cloud_to_direct(w, f)
    elseif st.problem == 0 then
      st.problem = 1
      w:event(L("удалённый доступ: роутер не виден снаружи ни напрямую, ни через VPN — продолжаю пробовать",
        "remote access: the router is not visible from outside either directly or through the VPN; will keep trying"))
    end
  elseif st.outside == "yes" and not f.session and w.now >= st.try_up
    and st.open_up > 0 and w.now - st.open_up >= M.STABLE then
    st.cloud = "direct"
    st.verify_up = w.now + M.VERIFY
    st.check_up = w.now
    sync(w, f)
    w.soon = true
  end
end

--- Один круг. После него w.soon = true — следующий нужен через M.SOON секунд.
function M.step(w)
  local st = w.st
  w.soon = false
  st.time = w.time
  if not w.enabled then
    for k in pairs(WORDS) do st[k] = "" end
    for _, k in ipairs(NUMBERS) do if k ~= "time" then st[k] = 0 end end
    st.state, st.cloud, st.dns, st.dns_name = "off", "direct", "direct", ""
    w:apply({})
    w:pin(false)
    return
  end
  local learning = w.now >= st.learn_up
  local f = w:facts()
  if not f then
    st.state = "na"
    return
  end
  st.state = "ok"
  st.name = f.name or ""
  local seen = {}
  for i, ip in ipairs(f.relays) do seen[i] = { kind = "relay", ip = ip } end
  remember(w, seen)
  -- Маршруты могли пропасть (Proxy0 перезапускали, их снял поиск рабочего сервера) или остаться
  -- лишними, если прошлую проверку прервали. То же — строки в /etc/hosts.
  sync(w, f)
  w:pin(st.pinned == 1)
  cloud_step(w, f)
  dns_step(w, f)
  return_step(w, f)
  local lists = w:lists()
  if lists ~= st.lists then st.lists, st.learn_new = lists, 1 end
  if st.dns_ok == "no" then return end
  if learning then learn(w, f) elseif st.learn_new > 0 then learn_new(w) end
end

---------------------------------------------------------------------------
-- Настоящий мир
---------------------------------------------------------------------------

local W = {}
W.__index = W

local FACTS = { "cloud", "ndns", "ndss", "acme", "internet status", "dns-proxy", "ip name-server" }

function W:facts()
  local r, failed = ndm.show(self.conf, FACTS)
  -- Без этих ответов решать нельзя: «нет имени» и «нет DNS-серверов» значило бы «снять маршруты».
  if not r or failed["ndns"] or failed["dns-proxy"] or failed["ip name-server"] then return nil end
  return M.facts_of(r)
end

function W:curl(...)
  local out, _, code = util.capture({ self.conf.CURL_BIN, "-s", ... })
  return out, code
end

function W:ip(...)
  return (util.capture({ self.conf.IP_BIN, ... }))
end

function W:socks()
  return self.conf.SOCKS_HOST .. ":" .. self.conf.SOCKS_PORT
end

local ANSWER = "%{http_code}\\t%header{server}\\t%header{x-detail}\\t%header{location}\\n"

function W:outside(f)
  local out = self:curl("-m", "10", "-o", "/dev/null", "-w", ANSWER, "--socks5-hostname", self:socks(), "http://" .. f.name .. "/")
  local v = M.verdict(out, f.name)
  if v == "yes" or v == "no" or #f.relays == 0 then return v end
  -- Реле, на которое указывает имя, не ответило или отказало (бывает, что оно не пускает адреса
  -- других стран) — спросить другие: о связи с роутером знают все.
  local args = { "-m", "8", "-Z", "--parallel-max", "4", "-w", ANSWER, "--socks5-hostname", self:socks(), "-H", "Host: " .. f.name }
  for i = 1, math.min(#f.relays, 4) do
    args[#args + 1] = "-o"
    args[#args + 1] = "/dev/null"
    args[#args + 1] = "http://" .. f.relays[i] .. "/"
  end
  return M.verdict((self:curl(table.unpack(args))), f.name) or v
end

function W:tunnel()
  local c = self.conf
  for _, url in ipairs({ c.CHECK_URL, c.CHECK_IP_URL }) do
    local _, code = self:curl("-m", c.CHECK_TIMEOUT, "-o", "/dev/null", "--socks5-hostname", self:socks(), url)
    if code == 0 or code == 60 then return true end
  end
  return false
end

function W:direct(ips)
  local dev = M.wan_device(self:ip("route", "show", "table", "main"), self.conf.PROXY_TUN_DEV)
  if not dev or #ips == 0 then return nil end
  local n = math.min(#ips, 8)
  local args = { "-4", "-m", "5", "-Z", "--parallel-max", "8", "--noproxy", "*", "--interface", dev, "-w", "%{http_code}\\n" }
  for i = 1, n do
    args[#args + 1] = "-o"
    args[#args + 1] = "/dev/null"
    args[#args + 1] = "http://" .. ips[i] .. "/"
  end
  local out, code = self:curl(table.unpack(args))
  if util.curl_broken(code) then return nil end
  local ok = 0
  for c in out:gmatch("%d%d%d") do if c ~= "000" then ok = ok + 1 end end
  return ok * 2 >= n
end

-- Точка в конце имени: без неё nslookup сначала заглянет в /etc/hosts, а там — строки панели.
local function nslookup(host, timeout)
  local out, _, code = util.capture({ "nslookup", host .. ".", "127.0.0.1" }, { stderr = true, timeout = timeout })
  if code == 126 or code == 127 then return {}, nil end
  return M.parse_nslookup(out)
end

function W:dns()
  local f = io.open("/dev/urandom", "rb")
  local b = f and f:read(4) or "xpxp"
  if f then f:close() end
  local label = "xp" .. ("%02x%02x%02x%02x"):format(b:byte(1, 4))
  for _, zone in ipairs(DNS_ZONES) do
    local _, ok = nslookup(label .. "." .. zone, 8)
    if ok or ok == nil then return ok end
  end
  return false
end

-- BusyBox узнаёт ещё и имя каждого адреса, поэтому отвечает по несколько секунд.
function W:resolve(host)
  return (nslookup(host, 20))
end

function W:flows()
  local own = {}
  for ip in self:ip("-4", "addr", "show"):gmatch("inet (%d+%.%d+%.%d+%.%d+)") do own[ip] = true end
  return M.own_flows(util.read_file(self.conf.PROC_DIR .. "/net/nf_conntrack", 1048576), own)
end

function W:excluded()
  local out = {}
  for _, h in ipairs(require("sub").all_hosts(self.conf)) do out[h] = true end
  local a = self:server_address()
  if a then out[a] = true end
  for _, ips in pairs(self.hosts) do for _, ip in ipairs(ips) do out[ip] = true end end
  return out
end

--- Имена, без адреса которых не обойтись: текущий VPN-сервер, остальные из списка и сайт подписки
--- (если не работает ни один сервер, поиск обновляет её напрямую).
function W:server_names()
  local sub = require("sub")
  local out, have = {}, {}
  local function add(h)
    h = (str(h) or ""):lower()
    if is_host(h) and not have[h] and #out < M.MAX_NAMES then
      have[h] = true
      out[#out + 1] = h
    end
  end
  add(self:server_address())
  local d = sub.load_list(self.conf)
  for _, s in ipairs(d and d.servers or {}) do add(s.address) end
  add(d and d.sub and sub.url_host(d.sub.url))
  return out
end

function W:server_address()
  local cfg = require("sub").current_config(self.conf)
  local s = cfg and require("config_builder").summary(cfg)
  return s and str(s.address)
end

function W:server_name()
  local a = self:server_address()
  return is_host(a) and a:lower() or nil
end

function W:server_named()
  local a = self:server_name()
  return a ~= nil and not M.hosts_names(util.read_file(self.conf.HOSTS_FILE, 262144))[a]
end

--- Отпечаток конфига Xray и списков серверов: разбирать сами списки каждую минуту дорого.
function W:lists()
  local c, sums = self.conf, {}
  local out = util.capture({ "md5sum", c.XRAY_CONFIG, c.SUB_FILE, require("servers").own_path(c) })
  for h in ("\n" .. out):gmatch("\n(%x+)") do sums[#sums + 1] = h:sub(1, 12) end
  return table.concat(sums, "-")
end

function W:pin(on)
  return M.pin(self.conf, on and self.hosts or nil)
end

function W:apply(want)
  local c = self.conf
  local have, rule = M.parse_table(self:ip("route", "show", "table", M.TABLE), self:ip("rule", "show"))
  if next(want) == nil then
    if rule then M.drop(c) end
    return true
  end
  for ip in pairs(have) do
    if not want[ip] then util.run({ c.IP_BIN, "route", "del", ip .. "/32", "table", M.TABLE }) end
  end
  local excluded
  for ip in pairs(want) do
    if not have[ip] then
      excluded = excluded or self:excluded()
      if not excluded[ip] and not util.run({ c.IP_BIN, "route", "add", ip .. "/32", "dev", c.PROXY_TUN_DEV, "table", M.TABLE }) then
        -- Нет интерфейса Proxy0 — направлять некуда.
        M.drop(c)
        return false
      end
    end
  end
  if rule then return true end
  return (util.run({ c.IP_BIN, "rule", "add", "iif", "lo", "lookup", M.TABLE, "prio", M.PRIO }))
end

function W:save_known()
  util.write_file_atomic(M.paths(self.conf).known, M.format_known(self.known), true)
end

function W:save_hosts()
  util.write_file_atomic(M.paths(self.conf).hosts, M.format_hosts(self.hosts), true)
end

function W:spent()
  return (sysinfo.uptime_seconds(self.conf.PROC_DIR) or 0) - self.started
end

function W:event(text)
  self.events[#self.events + 1] = text
end

--- Снять правило и маршруты (то же — xp_uplink_drop в common.sh). Маршруты без правила ничего
--- не меняют, поэтому сначала — правило.
function M.drop(conf)
  if util.run({ conf.IP_BIN, "rule", "del", "iif", "lo", "lookup", M.TABLE, "prio", M.PRIO }) then
    util.run({ conf.IP_BIN, "route", "flush", "table", M.TABLE })
  end
end

--- Записать адреса серверов (hosts — nil: убрать) в /etc/hosts. true — файл изменён, false — всё
--- уже так, nil — не получилось. Файл переписывается на месте: в KeeneticOS /etc/hosts — ссылка, а
--- каталог /etc — только для чтения.
function M.pin(conf, hosts)
  local path = conf.HOSTS_FILE
  local old = util.read_file(path, 262144)
  if not old or #old >= 262144 then return nil end
  local new = M.merge_hosts(old, hosts)
  if new == old then return false end
  -- Сначала — рядом: если в оперативной памяти нет места, файл не должен остаться пустым.
  local tmp = conf.RUN_DIR .. "/xray-panel-uplink.hosts"
  if not util.write_file_atomic(tmp, new) then return nil end
  os.remove(tmp)
  if util.write_file(path, new) then return true end
  util.write_file(path, old)
  return nil
end

--- Ничего не вести через VPN и ничего не помнить за DNS (то же — xp_uplink_off в common.sh).
function M.off(conf)
  M.drop(conf)
  M.pin(conf, nil)
end

function M.world(conf)
  local p = M.paths(conf)
  local up = sysinfo.uptime_seconds(conf.PROC_DIR) or 0
  return setmetatable({
    conf = conf,
    now = math.floor(up),
    started = up,
    time = os.time(),
    enabled = M.load_prefs(conf).enabled,
    st = M.parse_state(util.read_file(p.state, 8192)),
    known = M.parse_known(util.read_file(p.known, 16384)),
    hosts = M.parse_hosts(util.read_file(p.hosts, 65536)),
    events = {},
  }, W)
end

--- Один круг для сторожа. Возвращает события для его журнала и нужен ли следующий круг скоро.
function M.tick(conf)
  local w = M.world(conf)
  M.step(w)
  util.write_file_atomic(M.paths(conf).state, M.format_state(w.st))
  return w.events, w.soon
end

---------------------------------------------------------------------------
-- Для панели
---------------------------------------------------------------------------

--- Метки событий этого модуля в журнале сторожа.
M.EVENT_MARKS = { "удалённый доступ:", "remote access:", "DNS:" } -- i18n-ok: метки обоих языков

--- Состояние для вкладки «Статус» — из файла состояния, без запросов.
function M.status(conf, now)
  now = now or os.time()
  local interval = M.interval(conf)
  local res = { interval = interval, enabled = interval > 0 and M.load_prefs(conf).enabled }
  res.events = xray.guard_events(conf, M.EVENT_MARKS, 3)
  local text = util.read_file(M.paths(conf).state, 8192)
  if not res.enabled or not text then
    res.state = res.enabled and "wait" or "off"
    return res
  end
  local st = M.parse_state(text)
  local up = sysinfo.uptime_seconds(conf.PROC_DIR) or 0
  local function flag(v) if v == "" then return nil end return v == "yes" end
  local function at(v) return v > 0 and v or nil end
  res.state = st.state ~= "" and st.state or "wait"
  res.stale = now - st.time > interval * 3 + 300
  res.access = st.access ~= "" and st.access or nil
  res.name = st.name ~= "" and st.name or nil
  res.outside = flag(st.outside)
  res.checked = at(st.checked_at)
  res.down_for = st.down_up > 0 and math.max(0, math.floor(up - st.down_up)) or nil
  res.cloud = st.cloud
  res.cloud_since = st.cloud == "vpn" and at(st.cloud_at) or nil
  res.verifying = st.verify_up > 0
  res.dns = st.dns
  res.dns_ok = flag(st.dns_ok)
  res.dns_since = st.dns == "vpn" and at(st.dns_at) or nil
  res.dns_note = st.dns_note ~= "" and st.dns_note or nil
  res.pinned = st.pinned == 1 or nil
  return res
end

--- Предупреждения для вкладки «Статус».
function M.warnings(s)
  local out = {}
  if not s.enabled or s.state ~= "ok" or s.stale then return out end
  if s.outside == false and (s.down_for or 0) >= M.WARN_AFTER then
    out[#out + 1] = L("Роутер не виден снаружи уже около %s: облако KeenDNS не может с ним связаться ни напрямую, ни через VPN. ",
      "The router has not been visible from outside for about %s: the KeenDNS cloud cannot reach it either directly or through the VPN. "):format(span(s.down_for))
      .. L("Подключиться к нему издалека сейчас нельзя. Панель продолжает пробовать.", "You cannot connect to it remotely right now. The panel keeps trying.")
  end
  if s.dns_ok == false and s.dns_note and s.dns_note ~= "vpn" then
    local why = ({
      private = L("Провести запросы к ним через VPN нельзя: у них внутренние адреса. Добавьте в KeeneticOS DNS-сервер с обычным интернет-адресом — запросы к нему панель при необходимости проведёт через VPN.",
        "Requests to them cannot go through the VPN: their addresses are internal. Add a DNS server with a public address in KeeneticOS, and the panel will send requests to it through the VPN when needed."),
      named = L("Провести запросы к ним через VPN нельзя: VPN-сервер в конфиге задан именем, его адреса панель ещё не знает, и чтобы соединиться с ним, самому Xray нужен DNS. Выберите сервер, у которого вместо имени — IP-адрес.",
        "Requests to them cannot go through the VPN: the VPN server is set by name in the config, the panel does not know its address yet, and Xray itself needs DNS to connect to it. Choose a server that has an IP address instead of a name."),
      none = L("Через VPN они тоже не ответили. Добавьте в KeeneticOS другой DNS-сервер.", "They did not respond through the VPN either. Add another DNS server in KeeneticOS."),
    })[s.dns_note]
    out[#out + 1] = L("DNS-серверы роутера не отвечают — сайты могут не открываться. ", "The router's DNS servers do not respond, so sites may not open. ") .. why
  end
  return out
end

--- Адрес роутера на устройстве dev из вывода ip -4 addr show.
function M.device_address(text, dev)
  local cur
  for line in (text or ""):gmatch("[^\n]+") do
    cur = line:match("^%d+: ([^:@%s]+)") or cur
    local ip = line:match("^%s+inet (%d+%.%d+%.%d+%.%d+)")
    if ip and cur == dev then return ip end
  end
  return nil
end

--- Для проверки готовности (lib/ready.lua): name и access — как в M.facts_of, outside — виден ли
--- роутер снаружи по последней проверке (nil — неизвестно), dns — сколько DNS-серверов с обычным
--- адресом, private — прямой доступ, а адрес у роутера внутренний, names и remembered — сколько
--- VPN-серверов задано именами и у скольких запомнен адрес. nil — KeeneticOS не ответила.
function M.brief(conf)
  local w = M.world(conf)
  local f = w:facts()
  if not f then return nil end
  local res = { name = f.name, access = f.access, dns = 0 }
  for _ in pairs(f.dns) do res.dns = res.dns + 1 end
  for _ in pairs(f.dns_hosts) do res.dns = res.dns + 1 end
  if w.st.state == "ok" and w.st.outside ~= "" then res.outside = w.st.outside == "yes" end
  local names = w:server_names()
  res.names, res.remembered = #names, 0
  for _, h in ipairs(names) do if w.hosts[h] then res.remembered = res.remembered + 1 end end
  if f.access == "direct" then
    local dev = M.wan_device(w:ip("route", "show", "table", "main"), conf.PROXY_TUN_DEV)
    local ip = dev and M.device_address(w:ip("-4", "addr", "show"), dev)
    res.private = ip ~= nil and not M.public_ipv4(ip)
  end
  return res
end

--- Проверить сейчас (кнопка): виден ли роутер снаружи. yes, no или nil (VPN не отвечает) и
--- причина, если проверять нечего.
function M.check(conf)
  local w = M.world(conf)
  local f = w:facts()
  if not f then return nil, L("KeeneticOS не ответила на запрос панели", "KeeneticOS did not answer the panel's request") end
  if not f.name then return nil, L("у роутера нет имени KeenDNS", "the router has no KeenDNS name") end
  local v = w:outside(f)
  if v == "refused" then
    if not f.agent then return nil, L("облако KeenDNS не пускает к веб-интерфейсу роутера, и виден ли он — не понять", "the KeenDNS cloud does not let through to the router web interface, so it is not clear whether the router is visible") end
    v = AGENT_GOOD[f.agent] and "yes" or "no"
  end
  if v == nil then return nil, L("VPN не отвечает, а проверка идёт через него", "the VPN does not respond, and the check goes through it") end
  return v
end

return M
