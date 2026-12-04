-- config_builder.lua — сборка config.json Xray по эталонному шаблону и
-- проверка обязательных инвариантов проекта (см. CLAUDE.md, раздел 3.4).

local json = require("json")
local redact = require("redact")

local M = {}

M.BLOCKED_CIDRS = { "127.0.0.0/8", "169.254.0.0/16", "::1/128" }
M.DEFAULT_FINALMASK = { packets = "tlshello", length = "10-20" }

local NON_PROXY_PROTOCOLS = { blackhole = true, freedom = true, dns = true, loopback = true }
local TEMPLATE_KEYS = { log = true, inbounds = true, outbounds = true, routing = true }

local function str(v)
  local t = type(v)
  if t == "string" then return v end
  if t == "number" then return tostring(math.tointeger(v) or v) end
  return nil
end

--- Проверить число или диапазон "a-b". Возвращает нормализованную строку.
local function parse_range(v, min_from, max_to)
  if v == nil or v == json.null then return nil end
  if math.type(v) == "integer" then v = tostring(v) end
  if type(v) ~= "string" then return nil end
  v = v:gsub("%s+", "")
  local a, b = v:match("^(%d+)%-(%d+)$")
  if not a then
    a = v:match("^(%d+)$")
    b = a
  end
  if not a then return nil end
  a, b = tonumber(a), tonumber(b)
  if a < min_from or b < a or b > max_to then return nil end
  return v
end
M.parse_range = parse_range

--- Проверить настройки фрагментации из запроса UI.
--- fm = { enabled = bool, packets = str, length = str, delay = str|nil }.
function M.normalize_finalmask(fm)
  if fm == nil or fm == json.null then return { enabled = false } end
  if type(fm) ~= "table" then return nil, "Настройки фрагментации переданы в неверном формате" end
  if fm.enabled ~= true then return { enabled = false } end

  local packets = fm.packets
  if packets == nil or packets == "" or packets == json.null then packets = M.DEFAULT_FINALMASK.packets end
  if math.type(packets) == "integer" then packets = tostring(packets) end
  if type(packets) ~= "string" then return nil, "Поле «packets»: укажите tlshello или диапазон, например 1-3" end
  packets = packets:gsub("%s+", "")
  if packets:lower() == "tlshello" then
    packets = "tlshello"
  elseif not parse_range(packets, 1, 65535) then
    return nil, "Поле «packets»: укажите tlshello или диапазон номеров пакетов, например 1-3"
  end

  local length = fm.length
  if length == nil or length == "" or length == json.null then length = M.DEFAULT_FINALMASK.length end
  local len_ok = parse_range(length, 1, 16384)
  if not len_ok then
    return nil, "Поле «length»: размер фрагмента в байтах — число или диапазон, например 10-20 (минимум 1)"
  end

  local delay = fm.delay
  if delay == "" or delay == json.null then delay = nil end
  if delay ~= nil then
    local d = parse_range(delay, 0, 10000)
    if not d then
      return nil, "Поле «delay»: задержка в миллисекундах — число или диапазон, например 10-20"
    end
    delay = d
  end
  return { enabled = true, packets = packets, length = len_ok, delay = delay }
end

local function stream_settings(link, fm)
  local stream = json.obj("network", link.network, "security", link.security)
  if link.security == "reality" then
    local r = link.reality
    json.set(stream, "realitySettings", json.obj(
      "serverName", r.serverName,
      "fingerprint", r.fingerprint,
      "publicKey", r.publicKey,
      "shortId", r.shortId,
      "spiderX", r.spiderX,
      "mldsa65Verify", r.mldsa65Verify))
  elseif link.security == "tls" then
    local t = link.tls
    json.set(stream, "tlsSettings", json.obj(
      "serverName", t.serverName,
      "fingerprint", t.fingerprint,
      "alpn", t.alpn,
      "pinnedPeerCertSha256", t.pinnedPeerCertSha256,
      "verifyPeerCertByName", t.verifyPeerCertByName))
  end

  if link.network == "ws" then
    json.set(stream, "wsSettings", json.obj("path", link.ws.path, "host", link.ws.host))
  elseif link.network == "httpupgrade" then
    json.set(stream, "httpupgradeSettings", json.obj("path", link.httpupgrade.path, "host", link.httpupgrade.host))
  elseif link.network == "xhttp" then
    local x = link.xhttp
    json.set(stream, "xhttpSettings", json.obj("path", x.path, "host", x.host, "mode", x.mode, "extra", x.extra))
  elseif link.network == "grpc" then
    local g = link.grpc
    json.set(stream, "grpcSettings", json.obj(
      "serviceName", g.serviceName,
      "multiMode", g.multiMode or nil,
      "authority", g.authority))
  end

  if fm and fm.enabled then
    json.set(stream, "finalmask", json.obj("tcp", json.arr(json.obj(
      "type", "fragment",
      "settings", json.obj("packets", fm.packets, "length", fm.length, "delay", fm.delay)))))
  end
  return stream
end

--- Собрать полный конфиг Xray из разобранной ссылки (lib/vless.lua).
--- opts: { socks_host = "127.0.0.1", socks_port = 1080 }.
function M.build(link, fm, opts)
  opts = opts or {}
  local socks_host = opts.socks_host or "127.0.0.1"
  local socks_port = math.tointeger(tonumber(opts.socks_port)) or 1080

  local user = json.obj(
    "id", link.uuid,
    "encryption", link.encryption or "none",
    "flow", (link.flow ~= nil and link.flow ~= "") and link.flow or nil)

  local blocked_ips = json.array()
  for i, cidr in ipairs(M.BLOCKED_CIDRS) do blocked_ips[i] = cidr end

  return json.obj(
    "log", json.obj("access", "none", "loglevel", "warning"),
    "inbounds", json.arr(json.obj(
      "tag", "socks-in",
      "listen", socks_host,
      "port", socks_port,
      "protocol", "socks",
      "settings", json.obj("auth", "noauth", "udp", true, "ip", socks_host))),
    "outbounds", json.arr(
      json.obj(
        "tag", "proxy",
        "protocol", "vless",
        "settings", json.obj("vnext", json.arr(json.obj(
          "address", link.address,
          "port", link.port,
          "users", json.arr(user)))),
        "streamSettings", stream_settings(link, fm)),
      json.obj("tag", "blocked", "protocol", "blackhole")),
    "routing", json.obj(
      "domainStrategy", "AsIs",
      "rules", json.arr(json.obj(
        "type", "field",
        "ip", blocked_ips,
        "outboundTag", "blocked"))))
end

---------------------------------------------------------------------------
-- Поиск и сводка
---------------------------------------------------------------------------

--- Найти выход с сервером: тег "proxy" или первый не служебный выход.
function M.find_proxy_outbound(cfg)
  if not json.is_object(cfg) or not json.is_array(cfg.outbounds) then return nil end
  for _, ob in ipairs(cfg.outbounds) do
    if json.is_object(ob) and ob.tag == "proxy" then return ob end
  end
  for _, ob in ipairs(cfg.outbounds) do
    if json.is_object(ob) and type(ob.protocol) == "string" and not NON_PROXY_PROTOCOLS[ob.protocol] then
      return ob
    end
  end
  return nil
end

--- Текущие параметры фрагментации у выхода с сервером.
function M.extract_finalmask(cfg)
  local ob = M.find_proxy_outbound(cfg)
  local ss = ob and ob.streamSettings
  local fm = json.is_object(ss) and ss.finalmask or nil
  if json.is_object(fm) and json.is_array(fm.tcp) then
    for _, m in ipairs(fm.tcp) do
      if json.is_object(m) and m.type == "fragment" and json.is_object(m.settings) then
        local st = m.settings
        return {
          enabled = true,
          packets = str(st.packets) or "",
          length = str(st.length),
          delay = str(st.delay),
        }
      end
    end
  end
  return { enabled = false }
end

--- Значения тумблера «Фрагментация TLS» по умолчанию: из активного
--- конфига, иначе tlshello / 10-20. Тумблер включён по умолчанию.
function M.finalmask_defaults(cfg)
  local cur = cfg and M.extract_finalmask(cfg) or { enabled = false }
  if cur.enabled then
    return {
      enabled = true,
      packets = (cur.packets ~= nil and cur.packets ~= "") and cur.packets or M.DEFAULT_FINALMASK.packets,
      length = cur.length or M.DEFAULT_FINALMASK.length,
      delay = cur.delay,
    }
  end
  return { enabled = true, packets = M.DEFAULT_FINALMASK.packets, length = M.DEFAULT_FINALMASK.length }
end

local function normalize_network(n)
  n = str(n) or "tcp"
  n = n:lower()
  if n == "raw" then return "tcp" end
  if n == "splithttp" then return "xhttp" end
  if n == "websocket" then return "ws" end
  return n
end

--- Краткая сводка о сервере для главной страницы (без секретов).
function M.summary(cfg)
  local ob = M.find_proxy_outbound(cfg)
  if not ob then return nil end
  local s = { protocol = str(ob.protocol) or "?", tag = str(ob.tag) }
  local st = ob.settings
  if json.is_object(st) then
    local server = st
    if json.is_array(st.vnext) and json.is_object(st.vnext[1]) then
      server = st.vnext[1]
    elseif json.is_array(st.servers) and json.is_object(st.servers[1]) then
      server = st.servers[1]
    end
    s.address = str(server.address)
    s.port = math.tointeger(tonumber(server.port))
    local user = server
    if json.is_array(server.users) and json.is_object(server.users[1]) then user = server.users[1] end
    local id = str(user.id) or str(user.password)
    s.uuid_masked = id and redact.mask_id(id) or ""
    s.flow = str(user.flow) or ""
  end
  local ss = ob.streamSettings
  if json.is_object(ss) then
    s.network = normalize_network(ss.network)
    s.security = str(ss.security) or "none"
    local sec = ss.realitySettings
    if not json.is_object(sec) then sec = ss.tlsSettings end
    if json.is_object(sec) then
      s.sni = str(sec.serverName) or ""
      s.fingerprint = str(sec.fingerprint) or ""
    end
  else
    s.network = "tcp"
    s.security = "none"
  end
  s.finalmask = M.extract_finalmask(cfg)
  return s
end

--- Что из текущего конфига будет потеряно при пересборке по шаблону.
function M.custom_parts(cfg)
  local out = {}
  if not json.is_object(cfg) then return out end
  local extra = {}
  for _, k in ipairs(json.keys(cfg)) do
    if not TEMPLATE_KEYS[k] then extra[#extra + 1] = k end
  end
  if #extra > 0 then out[#out + 1] = "секции: " .. table.concat(extra, ", ") end
  if json.is_array(cfg.inbounds) and #cfg.inbounds > 1 then out[#out + 1] = "дополнительные входы (inbounds)" end
  if json.is_array(cfg.outbounds) then
    -- Выход с сервером может называться как угодно («nl-vless», «out»…):
    -- его заменит выход из ссылки, поэтому «дополнительным» он не считается.
    local main = M.find_proxy_outbound(cfg)
    local n = 0
    for _, ob in ipairs(cfg.outbounds) do
      if json.is_object(ob) and ob ~= main and ob.tag ~= "blocked" then n = n + 1 end
    end
    if n > 0 then out[#out + 1] = "дополнительные выходы (outbounds)" end
  end
  local routing = cfg.routing
  if json.is_object(routing) and json.is_array(routing.rules) and #routing.rules > 1 then
    out[#out + 1] = "дополнительные правила маршрутизации"
  end
  return out
end

---------------------------------------------------------------------------
-- Проверка инвариантов
---------------------------------------------------------------------------

local function is_loopback(listen)
  if type(listen) ~= "string" then return false end
  if listen:match("^127%.") or listen == "::1" or listen == "localhost" then return true end
  if listen:sub(1, 1) == "/" or listen:sub(1, 1) == "@" then return true end -- unix socket
  return false
end

local RULE_KEYS = { type = true, ip = true, outboundTag = true, ruleTag = true }

local function check_block_rule(r)
  local need = '"routing.rules" должно начинаться с правила '
    .. '{"type": "field", "ip": ["127.0.0.0/8", "169.254.0.0/16", "::1/128"], "outboundTag": "blocked"}'
  if not json.is_object(r) then return need end
  if r.outboundTag ~= "blocked" then return need .. ' — сейчас первое правило ведёт не в "blocked"' end
  if r.type ~= nil and r.type ~= "field" then return need end
  for k in pairs(r) do
    if not RULE_KEYS[k] then
      return need .. (' — в первом правиле лишнее условие "%s", из-за него блокировка будет неполной'):format(k)
    end
  end
  if not json.is_array(r.ip) then return need end
  local have = {}
  for _, v in ipairs(r.ip) do
    if type(v) == "string" then have[v] = true end
  end
  for _, cidr in ipairs(M.BLOCKED_CIDRS) do
    if not have[cidr] then return need .. (" — не хватает %s"):format(cidr) end
  end
  return nil
end

local function check_finalmask(fm)
  if not json.is_object(fm) then return '"finalmask" должен быть объектом' end
  local tcp = fm.tcp
  if tcp == nil then return nil end
  if not json.is_array(tcp) then return '"finalmask.tcp" должен быть массивом' end
  for _, m in ipairs(tcp) do
    if json.is_object(m) and m.type == "fragment" then
      local st = m.settings
      if not json.is_object(st) then return 'finalmask: у фрагментации нет "settings"' end
      local p = st.packets
      if p ~= nil then
        if math.type(p) == "integer" then p = tostring(p) end
        if type(p) ~= "string" or (p:lower() ~= "tlshello" and p ~= "" and not parse_range(p, 1, 65535)) then
          return 'finalmask: некорректное значение "packets" (нужно tlshello или диапазон вида 1-3)'
        end
      end
      if not (json.is_array(st.lengths) and #st.lengths > 0) then
        if st.length == nil then return 'finalmask: у фрагментации не задан "length" — Xray не запустится' end
        if not parse_range(st.length, 1, 16384) then
          return 'finalmask: "length" должен быть числом или диапазоном вида 10-20, минимум 1'
        end
      end
      if st.delay ~= nil and not json.is_array(st.delays) and not parse_range(st.delay, 0, 10000) then
        return 'finalmask: некорректное значение "delay" (миллисекунды, например 10-20)'
      end
    end
  end
  return nil
end

local function walk_strings(v, fn, depth)
  depth = depth or 0
  if depth > 64 then return end
  if type(v) == "string" then
    fn(v)
  elseif type(v) == "table" and v ~= json.null then
    for _, x in pairs(v) do walk_strings(x, fn, depth + 1) end
  end
end

--- Проверить конфиг. Возвращает списки ошибок (блокируют применение)
--- и предупреждений. opts: { socks_host, socks_port }.
function M.validate(cfg, opts)
  opts = opts or {}
  local socks_host = opts.socks_host or "127.0.0.1"
  local socks_port = tonumber(opts.socks_port) or 1080
  local endpoint = socks_host .. ":" .. tostring(math.tointeger(socks_port) or socks_port)
  local errors, warnings = {}, {}
  local function E(m) errors[#errors + 1] = m end
  local function W(m) warnings[#warnings + 1] = m end

  if not json.is_object(cfg) then
    E("Конфиг должен быть JSON-объектом { … }")
    return errors, warnings
  end

  -- log
  local log = cfg.log
  if not json.is_object(log) then
    E('Нет секции "log". Нужно "log": {"access": "none", "loglevel": "warning"} — иначе журнал заполнит память роутера')
  else
    if log.access ~= "none" then
      E('"log.access" должен быть "none": журнал доступа быстро заполнит память роутера')
    end
    local lvl = log.loglevel
    if lvl ~= nil and lvl ~= "warning" and lvl ~= "error" and lvl ~= "none" then
      E(('"log.loglevel" должен быть "warning" или "error" (сейчас "%s")'):format(tostring(lvl)))
    end
    if lvl == "none" then W("Журнал ошибок Xray отключён (loglevel none) — диагностировать сбои будет сложнее") end
    local errlog = log.error
    if type(errlog) == "string" and errlog ~= "" and errlog ~= "none"
      and not errlog:match("^/tmp/") and not errlog:match("^/var/") then
      E('"log.error" должен писать в /tmp (оперативная память), а не на флешку: ' .. errlog)
    end
  end

  -- inbounds
  local socks
  if not json.is_array(cfg.inbounds) then
    E('Нет списка "inbounds" — нужен вход "socks-in" на ' .. endpoint)
  else
    for _, ib in ipairs(cfg.inbounds) do
      if json.is_object(ib) then
        if ib.tag == "socks-in" and not socks then
          socks = ib
        elseif not is_loopback(ib.listen) then
          W(('Вход «%s» слушает не только localhost (listen: %s) — он будет доступен устройствам в сети')
            :format(str(ib.tag) or "без тега", str(ib.listen) or "все адреса"))
        end
      end
    end
    if not socks then
      E('Нет входа с тегом "socks-in" (socks на ' .. endpoint .. ') — через него работает Proxy0')
    else
      if socks.protocol ~= "socks" then E('Вход "socks-in" должен иметь "protocol": "socks"') end
      if socks.listen ~= socks_host then
        E(('Вход "socks-in" должен слушать "%s" (сейчас: %s)'):format(socks_host, str(socks.listen) or "не задано"))
      end
      if tonumber(socks.port) ~= socks_port then
        E(('Вход "socks-in" должен быть на порту %s (сейчас: %s)'):format(tostring(math.tointeger(socks_port) or socks_port), str(socks.port) or "не задан"))
      end
      local st = socks.settings
      if not json.is_object(st) or st.udp ~= true then
        E('У входа "socks-in" должно быть "settings": {"udp": true} — иначе UDP через Proxy0 не заработает')
      end
    end
  end

  -- outbounds
  if not json.is_array(cfg.outbounds) or #cfg.outbounds == 0 then
    E('Нет списка "outbounds"')
  else
    local has_blocked = false
    for _, ob in ipairs(cfg.outbounds) do
      if json.is_object(ob) and ob.tag == "blocked" then
        if ob.protocol == "blackhole" then
          has_blocked = true
        else
          E('Выход "blocked" должен иметь "protocol": "blackhole"')
        end
      end
    end
    if not has_blocked then
      E('Нет выхода "blocked" ("protocol": "blackhole") — он нужен для блокировки локальных адресов')
    end
    local first = cfg.outbounds[1]
    if json.is_object(first) then
      if first.protocol == "blackhole" or first.tag == "blocked" then
        E('Первым в "outbounds" должен стоять сервер, а не "blocked": в первый выход уходит весь трафик без правил')
      elseif first.protocol == "freedom" then
        W('Первый выход — "freedom": трафик без правил пойдёт напрямую, мимо сервера')
      end
    end
  end

  -- routing
  local routing = cfg.routing
  local rules = json.is_object(routing) and routing.rules or nil
  if not json.is_array(rules) or #rules == 0 then
    E('Нет правил "routing.rules": первым должно быть правило блокировки 127.0.0.0/8, 169.254.0.0/16, ::1/128 → "blocked"')
  else
    local problem = check_block_rule(rules[1])
    if problem then E(problem) end
  end

  -- geoip / geosite
  local found, seen = {}, {}
  walk_strings(cfg, function(s)
    if (s:match("^geoip:") or s:match("^geosite:") or s:match("^ext:")) and not seen[s] then
      seen[s] = true
      found[#found + 1] = s
    end
  end)
  if #found > 0 then
    table.sort(found)
    local shown = {}
    for i = 1, math.min(3, #found) do shown[i] = found[i] end
    E(("Найдены правила geoip:/geosite: (%s%s) — базы geoip/geosite занимают десятки мегабайт, и роутеру со 128–256 МБ не хватает памяти. "
      .. "Используйте явные IP-адреса и домены."):format(table.concat(shown, ", "), #found > 3 and ", …" or ""))
  end

  -- finalmask
  local ob = M.find_proxy_outbound(cfg)
  if ob and json.is_object(ob.streamSettings) and ob.streamSettings.finalmask ~= nil then
    local ferr = check_finalmask(ob.streamSettings.finalmask)
    if ferr then E(ferr) end
  end

  if not ob then W("Не найден выход с сервером (proxy) — туннель не будет работать") end

  return errors, warnings
end

return M
