-- servers.lua — сервер в списке панели: отпечаток, страна, заголовки разделов — и свои
-- серверы пользователя.
--
-- Сервер в списке — таблица { key, name, link, address, port, network, security, sni,
-- flow, fp }. Список складывается из двух частей (sub.load_list): свои серверы и
-- серверы подписки.
--
-- Свои серверы пользователь добавляет ссылками vless://. Обновление подписки их не
-- трогает, а в автопереключении они участвуют наравне с её серверами. Файл —
-- servers.json рядом с файлом подписки (права 600: в ссылках — ключи доступа), пишет
-- его только CGI.

local json = require("json")
local util = require("util")
local vless = require("vless")
local builder = require("config_builder")
local L = require("i18n").L

local M = {}

M.MAX_OWN = 50

---------------------------------------------------------------------------
-- Отпечаток
---------------------------------------------------------------------------

--- FNV-1a, 32 бита: короткий устойчивый ключ (8 шестнадцатеричных цифр).
function M.fnv(s)
  local h = 2166136261
  for i = 1, #s do
    h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff
  end
  return ("%08x"):format(h)
end

--- Отпечаток сервера: по нему панель узнаёт текущий сервер в списке.
local function fingerprint(address, port, id, network, security, sni, path)
  return M.fnv(table.concat({
    tostring(address or ""):lower(), tostring(port or ""), tostring(id or ""),
    network or "tcp", security or "none", tostring(sni or ""):lower(), tostring(path or ""),
  }, "|"))
end

local function link_sni(l)
  return (l.reality and l.reality.serverName) or (l.tls and l.tls.serverName) or ""
end

function M.link_fingerprint(l)
  local path = ""
  if l.network == "grpc" then
    path = l.grpc and l.grpc.serviceName or ""
  elseif type(l[l.network]) == "table" then
    path = l[l.network].path or ""
  end
  return fingerprint(l.address, l.port, l.uuid, l.network, l.security, link_sni(l), path)
end

local NETWORK_ALIASES = { raw = "tcp", splithttp = "xhttp", websocket = "ws" }

--- Отпечаток сервера из config.json (nil — не VLESS или не разобрать).
function M.config_fingerprint(cfg)
  local ob = builder.find_proxy_outbound(cfg)
  if not ob or ob.protocol ~= "vless" or not json.is_object(ob.settings) then return nil end
  local st = ob.settings
  local srv = st
  if json.is_array(st.vnext) and json.is_object(st.vnext[1]) then srv = st.vnext[1] end
  local user = srv
  if json.is_array(srv.users) and json.is_object(srv.users[1]) then user = srv.users[1] end
  if type(srv.address) ~= "string" or type(user.id) ~= "string" then return nil end
  local ss = json.is_object(ob.streamSettings) and ob.streamSettings or {}
  local network = type(ss.network) == "string" and ss.network:lower() or "tcp"
  network = NETWORK_ALIASES[network] or network
  local security = type(ss.security) == "string" and ss.security or "none"
  local sec = json.is_object(ss.realitySettings) and ss.realitySettings
    or (json.is_object(ss.tlsSettings) and ss.tlsSettings) or {}
  local path
  if network == "grpc" then
    path = json.is_object(ss.grpcSettings) and ss.grpcSettings.serviceName
  else
    local t = ss[network .. "Settings"]
    path = json.is_object(t) and t.path
  end
  local port = math.tointeger(tonumber(srv.port)) or srv.port
  return fingerprint(srv.address, port, user.id, network, security,
    type(sec.serverName) == "string" and sec.serverName or "", type(path) == "string" and path or "")
end

--- Запись списка из разобранной ссылки (lib/vless.lua).
function M.entry(l, link, key, name)
  return {
    key = key, name = name, link = link,
    address = l.address, port = l.port, network = l.network, security = l.security,
    sni = link_sni(l), flow = l.flow or "",
    fp = M.link_fingerprint(l),
  }
end

--- Ключ сервера: у серверов подписки — хэш названия (одинаковые названия — с
--- номером), у своих — «own-» и отпечаток.
function M.valid_key(k)
  return type(k) == "string"
    and (k:match("^%x%x%x%x%x%x%x%x$") or k:match("^%x%x%x%x%x%x%x%x%-%d%d?%d?$")
      or k:match("^own%-%x%x%x%x%x%x%x%x$")) ~= nil
end

function M.is_own(key)
  return type(key) == "string" and key:sub(1, 4) == "own-"
end

---------------------------------------------------------------------------
-- Название: страна и заголовки разделов
---------------------------------------------------------------------------

--- Страна по флагу в названии: «🇩🇪 Германия» — «DE»; флага нет — nil.
--- Флаг — две буквы кода страны (U+1F1E6…U+1F1FF).
function M.country(name)
  local a, b = tostring(name or ""):match("\240\159\135([\166-\191])\240\159\135([\166-\191])")
  if not a then return nil end
  return string.char(a:byte() - 101, b:byte() - 101)
end

-- Стрелки вниз: ⬇ ↓ ▼ 👇.
local ARROWS = { "\u{2B07}", "\u{2193}", "\u{25BC}", "\u{1F447}" }

--- Похоже ли название на заголовок раздела: «⬇️ Остальные ⬇️», «⚠️ Если другие не
--- работают ⚠️» — без флага, со стрелкой вниз или в обрамлении одинаковых значков.
local function looks_like_heading(name)
  if M.country(name) then return false end
  for _, a in ipairs(ARROWS) do
    if name:find(a, 1, true) then return true end
  end
  local s = util.trim((name:gsub("\u{FE0F}", "")))
  local first = s:match("^[\194-\244][\128-\191]*")
  -- Буквы (кириллица и другие) — до U+2000, значки — после.
  if not first or utf8.codepoint(first) < 0x2000 then return false end
  return #s > 2 * #first and s:sub(-#first) == first
end

--- Доступ к серверу — «uuid@адрес:порт» из ссылки. У одного и того же доступа в
--- подписке бывают разные SNI, поэтому отпечатки у таких записей разные.
local function access(s)
  return tostring(s.link):match("^%a+://([^/?#]+)") or s.fp
end

--- Отметить у серверов страну (cc) и заголовки разделов (heading). Заголовок
--- провайдер вставляет в список как ещё одну ссылку на сервер, который в списке уже
--- есть; если сервера под другим названием нет, это всё-таки сервер.
function M.mark(servers)
  local real, like = {}, {}
  for i, s in ipairs(servers) do
    s.cc = M.country(s.name)
    like[i] = looks_like_heading(s.name)
    if not like[i] then real[access(s)] = true end
  end
  for i, s in ipairs(servers) do
    s.heading = (like[i] and real[access(s)]) or nil
  end
  return servers
end

---------------------------------------------------------------------------
-- Свои серверы
---------------------------------------------------------------------------

function M.own_path(conf)
  return util.dirname(conf.SUB_FILE) .. "/servers.json"
end

function M.own_exists(conf)
  return util.exists(M.own_path(conf))
end

--- Свои серверы (пустой список, если их нет). Файл повреждён — пустой список и
--- сообщение.
function M.own_load(conf)
  local text = util.read_file(M.own_path(conf), 1048576)
  if not text then return json.array() end
  local d = json.decode(text)
  if not json.is_object(d) or not json.is_array(d.servers) then
    return json.array(), L("Файл со своими серверами повреждён — добавьте их заново", "The file with your own servers is damaged: add them again")
  end
  local out = json.array()
  for _, s in ipairs(d.servers) do
    if json.is_object(s) and M.is_own(s.key) and type(s.link) == "string" and type(s.name) == "string"
      and type(s.fp) == "string" and type(s.address) == "string" then
      out[#out + 1] = s
    end
  end
  return out
end

local function own_save(conf, servers)
  local path = M.own_path(conf)
  if #servers == 0 then
    os.remove(path)
    return true
  end
  local text, err = json.encode(json.obj("version", 1, "servers", servers), { indent = " " })
  if not text then return nil, err end
  return util.write_file_atomic(path, text .. "\n", true)
end

--- Добавить серверы из текста: по одной ссылке vless:// в строке. clean(текст) —
--- очистка названий (sub.clean_text). Возвращает { added = {названия}, known = число
--- уже добавленных, invalid = {ошибки} } или nil и сообщение.
function M.own_add(conf, text, clean)
  if type(text) ~= "string" or util.trim(text) == "" then
    return nil, L("Вставьте одну или несколько ссылок vless://…", "Paste one or more vless://… links")
  end
  local list = M.own_load(conf)
  local have = {}
  for _, s in ipairs(list) do have[s.key] = true end
  local res = { added = json.array(), known = 0, invalid = json.array() }
  local n = 0
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    line = util.trim(line)
    if line ~= "" then
      n = n + 1
      local l, err = vless.parse(line)
      if not l then
        if #res.invalid < 5 then
          res.invalid[#res.invalid + 1] = (L("строка %d: %s", "line %d: %s")):format(n, tostring(err))
        end
      else
        local key = "own-" .. M.link_fingerprint(l)
        if have[key] then
          res.known = res.known + 1
        elseif #list >= M.MAX_OWN then
          return nil, (L("Своих серверов может быть не больше %d", "There can be at most %d servers of your own")):format(M.MAX_OWN)
        else
          have[key] = true
          local name = clean(l.remark, 80) or l.address
          list[#list + 1] = M.entry(l, line, key, name)
          res.added[#res.added + 1] = name
        end
      end
    end
  end
  if #res.added > 0 then
    local ok, err = own_save(conf, list)
    if not ok then return nil, L("Не удалось сохранить серверы: ", "Could not save the servers: ") .. tostring(err) end
  end
  return res
end

--- Удалить свой сервер. Возвращает его название или nil.
function M.own_remove(conf, key)
  local list = M.own_load(conf)
  for i, s in ipairs(list) do
    if s.key == key then
      table.remove(list, i)
      local ok, err = own_save(conf, list)
      if not ok then return nil, err end
      return s.name
    end
  end
  return nil
end

return M
