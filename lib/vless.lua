-- vless.lua — разбор ссылок vless://uuid@host:port?query#remark.
--
-- Возвращает нормализованную таблицу или nil и понятное сообщение
-- об ошибке на русском языке. Поддерживаются:
--   security: reality (sni, fp, pbk, sid, spx, pqv), tls (sni, fp, alpn,
--             pcs, vcn), none;
--   type: tcp/raw (по умолчанию), ws, grpc, xhttp/splithttp, httpupgrade.
-- Параметр allowInsecure удалён из Xray (26.x отвергает конфиг с ним),
-- поэтому он не переносится — вместо этого выдаётся предупреждение.

local json = require("json")
local redact = require("redact")

local M = {}

M.DEFAULT_FINGERPRINT = "chrome"
M.VISION = "xtls-rprx-vision"
-- Длина ключа ML-DSA-65 (pqv) в base64url без '=': 1952 байта.
M.PQV_LEN = 2603

-- Домены, которые Xray считает локальными (common/geodata/consts.go,
-- privateDomainMatcher): сам домен и все его поддомены.
local PRIVATE_DOMAIN_SUFFIXES = {
  "lan", "localdomain", "example", "invalid", "localhost", "test", "local",
  "home.arpa", "internal",
}

--- Адрес локальной сети? Повторяет правило Xray (infra/conf,
--- requiresTransportSecurity): без TLS/REALITY и без VLESS-шифрования
--- Xray разрешает подключение только к таким адресам.
function M.is_private_address(addr)
  if type(addr) ~= "string" or addr == "" then return false end
  local a, b = addr:match("^(%d+)%.(%d+)%.%d+%.%d+$")
  if a then
    a, b = tonumber(a), tonumber(b)
    return a == 10 or a == 127 or (a == 172 and b >= 16 and b <= 31)
      or (a == 192 and b == 168) or (a == 169 and b == 254)
  end
  local l = addr:lower()
  if l:find(":", 1, true) then
    if l == "::1" then return true end
    local first = l:match("^(%x%x?%x?%x?):")
    local v = first and tonumber(first, 16)
    if not v then return false end
    return (v >= 0xfc00 and v <= 0xfdff) -- fc00::/7 (уникальные локальные)
      or (v >= 0xfe80 and v <= 0xfebf)   -- fe80::/10 (link-local)
  end
  l = l:gsub("%.$", "")
  if #l <= 63 and l:match("^%l[%l%d%-]*$") and not l:match("%-$") then
    return true -- имя без точки
  end
  for _, s in ipairs(PRIVATE_DOMAIN_SUFFIXES) do
    if l == s or l:sub(-(#s + 1)) == "." .. s then return true end
  end
  return false
end

local FINGERPRINTS = {
  chrome = true, firefox = true, safari = true, ios = true, android = true,
  edge = true, ["360"] = true, qq = true, random = true, randomized = true,
  randomizednoalpn = true, unsafe = true,
}

local NETWORKS = {
  tcp = "tcp", raw = "tcp",
  ws = "ws", websocket = "ws",
  grpc = "grpc", gun = "grpc",
  xhttp = "xhttp", splithttp = "xhttp",
  httpupgrade = "httpupgrade",
}

local UNSUPPORTED_NETWORKS = {
  kcp = "mKCP", mkcp = "mKCP", quic = "QUIC", h2 = "HTTP/2", http = "HTTP/2",
  hysteria = "Hysteria", hysteria2 = "Hysteria",
}

local XHTTP_MODES = { auto = true, ["packet-up"] = true, ["stream-up"] = true, ["stream-one"] = true }

--- Мягкое percent-декодирование: %XX раскодируется, одиночный % остаётся.
local function pct_decode(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function valid_utf8(s)
  return utf8.len(s) ~= nil
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function is_uuid(s)
  return s:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

local function valid_ipv4(s)
  local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  for _, x in ipairs({ a, b, c, d }) do
    if #x > 3 or tonumber(x) > 255 then return false end
  end
  return true
end

local function valid_hostname(s)
  if #s < 1 or #s > 253 then return false end
  if not s:match("^[%w%.%-_]+$") then return false end
  if s:sub(1, 1) == "." or s:sub(1, 1) == "-" or s:find("..", 1, true) then return false end
  return true
end

local function valid_ipv6(s)
  if #s < 2 or #s > 45 then return false end
  if not s:match("^[%x:%.]+$") then return false end
  if not s:find(":", 1, true) then return false end
  return true
end

local function err(msg) return nil, msg end

--- Разобрать ссылку. Возвращает таблицу или nil, сообщение.
function M.parse(link)
  if type(link) ~= "string" then return err("Ссылка не передана") end
  link = trim(link)
  if link == "" then return err("Вставьте ссылку вида vless://…") end
  if #link > 16384 then return err("Ссылка слишком длинная") end
  if link:find("[%c]") then
    return err("В тексте есть переносы строк или управляющие символы — вставьте ровно одну ссылку")
  end

  local scheme, rest = link:match("^(%a[%w+.%-]*)://(.*)$")
  if not scheme then return err("Это не похоже на ссылку: ожидается формат vless://uuid@сервер:порт?…") end
  scheme = scheme:lower()
  if scheme ~= "vless" then
    return err(("Поддерживаются только ссылки vless://, а вставлена ссылка %s://"):format(scheme))
  end

  local warnings = {}
  local function warn(msg) warnings[#warnings + 1] = msg end

  local remark = ""
  local hashpos = rest:find("#", 1, true)
  if hashpos then
    remark = pct_decode(rest:sub(hashpos + 1))
    if not valid_utf8(remark) then remark = "" end
    rest = rest:sub(1, hashpos - 1)
  end

  local query = ""
  local qpos = rest:find("?", 1, true)
  if qpos then
    query = rest:sub(qpos + 1)
    rest = rest:sub(1, qpos - 1)
  end
  -- vless://uuid@host:port/?type=… — «/» перед query допустим.
  local slash = rest:find("/", 1, true)
  if slash then rest = rest:sub(1, slash - 1) end

  local at = rest:match("^.*()@")
  if not at then return err("В ссылке нет идентификатора пользователя (UUID перед «@»)") end
  local uuid = pct_decode(rest:sub(1, at - 1))
  local hostport = rest:sub(at + 1)

  if uuid == "" then return err("В ссылке пустой UUID пользователя") end
  if not is_uuid(uuid) then
    -- Xray принимает и произвольную строку до 30 байт (преобразует в UUIDv5).
    if #uuid > 30 or not uuid:match("^[%w%-_.~]+$") then
      return err("Некорректный UUID пользователя в ссылке")
    end
    warn("UUID в нестандартном формате — Xray преобразует его в UUID автоматически")
  end
  if is_uuid(uuid) then uuid = uuid:lower() end

  local host, port
  if hostport:sub(1, 1) == "[" then
    host, port = hostport:match("^%[([^%]]+)%]:(%d+)$")
    if not host then
      if hostport:match("^%[[^%]]+%]$") then return err("В ссылке не указан порт сервера") end
      return err("Некорректный IPv6-адрес сервера")
    end
    if not valid_ipv6(host) then return err("Некорректный IPv6-адрес сервера") end
  else
    host, port = hostport:match("^([^:]+):(%d+)$")
    if not host then
      if hostport == "" then return err("В ссылке не указан адрес сервера") end
      if hostport:match("^[^:]+$") then return err("В ссылке не указан порт сервера") end
      return err("Некорректный адрес или порт сервера")
    end
    host = pct_decode(host)
    if not (valid_ipv4(host) or valid_hostname(host)) then
      return err("Некорректный адрес сервера: «" .. host .. "»")
    end
  end
  port = tonumber(port)
  if not port or port < 1 or port > 65535 or math.type(port) ~= "integer" then
    return err("Порт сервера должен быть числом от 1 до 65535")
  end

  local p = {}
  for pair in query:gmatch("[^&]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")
    k = pct_decode(k)
    v = pct_decode(v)
    if not valid_utf8(k) or not valid_utf8(v) then
      return err("Параметр ссылки содержит некорректную кодировку UTF-8")
    end
    p[k] = v
  end

  -- Транспорт
  local net_in = (p.type and p.type ~= "") and p.type:lower() or "tcp"
  local network = NETWORKS[net_in]
  if not network then
    local name = UNSUPPORTED_NETWORKS[net_in]
    if name then return err(("Транспорт %s (type=%s) не поддерживается панелью"):format(name, net_in)) end
    return err(("Неизвестный транспорт type=%s"):format(net_in))
  end
  if network == "tcp" and p.headerType and p.headerType ~= "" and p.headerType:lower() ~= "none" then
    return err("Маскировка заголовков (headerType=" .. p.headerType .. ") не поддерживается панелью")
  end

  -- Безопасность
  local security = (p.security and p.security ~= "") and p.security:lower() or "none"
  if security ~= "none" and security ~= "tls" and security ~= "reality" then
    if security == "xtls" then return err("security=xtls удалён из Xray — нужна ссылка с reality или tls") end
    return err(("Неизвестный режим безопасности security=%s"):format(security))
  end

  local encryption = p.encryption
  if encryption == nil or encryption == "" then encryption = "none" end
  if #encryption > 4096 or encryption:find("[%s%c]") then
    return err("Некорректный параметр encryption")
  end

  local flow = p.flow or ""
  if flow == "xtls-rprx-vision-udp443" then
    flow = M.VISION
    warn("flow xtls-rprx-vision-udp443 больше не поддерживается Xray — использован xtls-rprx-vision")
  end
  if flow ~= "" and flow ~= M.VISION then
    return err(("Неподдерживаемый flow=%s (допустим только xtls-rprx-vision)"):format(flow))
  end
  if flow ~= "" and (network ~= "tcp" or security == "none") then
    return err("flow=xtls-rprx-vision работает только с type=tcp и security=reality или tls")
  end

  local fp = p.fp
  if fp ~= nil and fp ~= "" then
    fp = fp:lower()
    if not FINGERPRINTS[fp] then return err(("Неизвестный fingerprint fp=%s"):format(p.fp)) end
  else
    fp = nil
  end

  local result = {
    remark = remark,
    uuid = uuid,
    address = host,
    port = port,
    encryption = encryption,
    flow = flow,
    network = network,
    security = security,
    warnings = warnings,
  }

  if security == "reality" then
    local sni = p.sni or p.serverName or ""
    if sni == "" then return err("Для REALITY в ссылке обязателен параметр sni (имя сайта-маскировки)") end
    if not valid_hostname(sni) then return err("Некорректный sni: «" .. sni .. "»") end
    local pbk = p.pbk or p.publicKey or ""
    if pbk == "" then return err("Для REALITY в ссылке обязателен публичный ключ pbk") end
    pbk = pbk:gsub("=+$", "") -- Xray читает ключ как base64url без '='
    if not pbk:match("^[%w_%-]+$") or #pbk ~= 43 then
      return err("Некорректный публичный ключ REALITY (pbk)")
    end
    local sid = p.sid or ""
    if not sid:match("^%x*$") or #sid > 16 then
      return err("shortId (sid) должен состоять из 0–16 шестнадцатеричных символов")
    end
    if #sid % 2 == 1 then return err("shortId (sid) должен содержать чётное число символов") end
    local spx = p.spx
    if spx == nil or spx == "" then spx = "/" end
    local pqv = p.pqv
    if pqv ~= nil and pqv ~= "" then
      pqv = pqv:gsub("=+$", "")
      if not pqv:match("^[%w_%-]+$") or #pqv ~= M.PQV_LEN then
        return err("Некорректный параметр pqv: нужен ключ ML-DSA-65 (1952 байта в base64url)")
      end
    else
      pqv = nil
    end
    result.reality = {
      serverName = sni,
      fingerprint = fp or M.DEFAULT_FINGERPRINT,
      publicKey = pbk,
      shortId = sid,
      spiderX = spx,
      mldsa65Verify = pqv,
    }
  elseif security == "tls" then
    local sni = p.sni or p.serverName
    if sni == "" then sni = nil end
    if sni and not valid_hostname(sni) then return err("Некорректный sni: «" .. sni .. "»") end
    local alpn
    if p.alpn and p.alpn ~= "" then
      alpn = json.array()
      for a in p.alpn:gmatch("[^,]+") do
        a = trim(a)
        if a ~= "" then alpn[#alpn + 1] = a end
      end
      if #alpn == 0 then alpn = nil end
    end
    local ai = p.allowInsecure or p.insecure
    if ai == "1" or (ai and ai:lower() == "true") then
      warn("Параметр allowInsecure удалён из Xray и не будет применён. Если сервер использует "
        .. "самоподписанный сертификат, попросите у владельца сервера параметр pcs (отпечаток сертификата)")
    end
    local pcs = p.pcs
    if pcs == "" then pcs = nil end
    if pcs and not pcs:match("^[%x:,%s]+$") then return err("Некорректный параметр pcs (отпечаток сертификата)") end
    local vcn = p.vcn
    if vcn == "" then vcn = nil end
    if vcn and not valid_hostname(vcn) then return err("Некорректный параметр vcn") end
    result.tls = {
      serverName = sni,
      fingerprint = fp,
      alpn = alpn,
      pinnedPeerCertSha256 = pcs,
      verifyPeerCertByName = vcn,
    }
  end

  local function path_param()
    local path = p.path
    if path == nil or path == "" then return "/" end
    if path:sub(1, 1) ~= "/" then path = "/" .. path end
    return path
  end

  local function host_param()
    local h = p.host
    if h == nil or h == "" then return nil end
    if not valid_hostname(h) then return nil, "Некорректный параметр host: «" .. h .. "»" end
    return h
  end

  if network == "ws" or network == "httpupgrade" or network == "xhttp" then
    local h, herr = host_param()
    if herr then return err(herr) end
    local settings = { path = path_param(), host = h }
    if network == "xhttp" then
      local mode = p.mode
      if mode == nil or mode == "" then mode = "auto" end
      if not XHTTP_MODES[mode] then return err(("Неизвестный режим xhttp mode=%s"):format(mode)) end
      settings.mode = mode
      if p.extra and p.extra ~= "" then
        local extra, jerr = json.decode(p.extra)
        if not extra or not json.is_object(extra) then
          return err("Параметр extra должен быть JSON-объектом" .. (jerr and (": " .. jerr) or ""))
        end
        settings.extra = extra
      end
    end
    result[network] = settings
  elseif network == "grpc" then
    local service = p.serviceName or ""
    if service:find("[%s%c]") then return err("Некорректный serviceName для gRPC") end
    result.grpc = {
      serviceName = service,
      multiMode = (p.mode == "multi"),
      authority = (p.authority ~= nil and p.authority ~= "") and p.authority or nil,
    }
  end

  if security == "none" then
    if encryption == "none" and not M.is_private_address(result.address) then
      return err("Ссылка без шифрования (security=none) к серверу в интернете: Xray запрещает "
        .. "такие подключения. Нужна ссылка с security=reality или security=tls.")
    end
    warn("Ссылка без шифрования (security=none): трафик до сервера не защищён TLS/REALITY")
  end

  return result
end

--- Данные для карточки предпросмотра (без секретов).
function M.display(l)
  local sni
  if l.reality then sni = l.reality.serverName elseif l.tls then sni = l.tls.serverName end
  local fp
  if l.reality then fp = l.reality.fingerprint elseif l.tls then fp = l.tls.fingerprint end
  return {
    remark = l.remark,
    address = l.address,
    port = l.port,
    network = l.network,
    security = l.security,
    sni = sni or "",
    fingerprint = fp or "",
    flow = l.flow,
    uuid_masked = redact.mask_id(l.uuid),
  }
end

return M
