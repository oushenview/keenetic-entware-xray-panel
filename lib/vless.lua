-- vless.lua — разбор ссылок vless://uuid@host:port?query#remark.
--
-- Возвращает нормализованную таблицу или nil и понятное сообщение
-- об ошибке на языке панели. Поддерживаются:
--   security: reality (sni, fp, pbk, sid, spx, pqv), tls (sni, fp, alpn,
--             pcs, vcn), none;
--   type: tcp/raw (по умолчанию), ws, grpc, xhttp/splithttp, httpupgrade.
-- Параметр allowInsecure удалён из Xray (26.x отвергает конфиг с ним),
-- поэтому он не переносится — вместо этого выдаётся предупреждение.

local json = require("json")
local redact = require("redact")
local L = require("i18n").L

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
  if type(link) ~= "string" then return err(L("Ссылка не передана", "No link was given")) end
  link = trim(link)
  if link == "" then return err(L("Вставьте ссылку вида vless://…", "Paste a link like vless://…")) end
  if #link > 16384 then return err(L("Ссылка слишком длинная", "The link is too long")) end
  if link:find("[%c]") then
    return err(L("В тексте есть переносы строк или управляющие символы — вставьте ровно одну ссылку", "The text contains line breaks or control characters: paste exactly one link"))
  end

  local scheme, rest = link:match("^(%a[%w+.%-]*)://(.*)$")
  if not scheme then return err(L("Это не похоже на ссылку: ожидается формат vless://uuid@сервер:порт?…", "This does not look like a link: the expected format is vless://uuid@server:port?…")) end
  scheme = scheme:lower()
  if scheme ~= "vless" then
    return err((L("Поддерживаются только ссылки vless://, а вставлена ссылка %s://", "Only vless:// links are supported, but a %s:// link was pasted")):format(scheme))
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
  if not at then return err(L("В ссылке нет идентификатора пользователя (UUID перед «@»)", "The link has no user ID (the UUID before “@”)")) end
  local uuid = pct_decode(rest:sub(1, at - 1))
  local hostport = rest:sub(at + 1)

  if uuid == "" then return err(L("В ссылке пустой UUID пользователя", "The user UUID in the link is empty")) end
  if not is_uuid(uuid) then
    -- Xray принимает и произвольную строку до 30 байт (преобразует в UUIDv5).
    if #uuid > 30 or not uuid:match("^[%w%-_.~]+$") then
      return err(L("Некорректный UUID пользователя в ссылке", "Invalid user UUID in the link"))
    end
    warn(L("UUID в нестандартном формате — Xray преобразует его в UUID автоматически", "The UUID has a non-standard format: Xray will convert it to a UUID automatically"))
  end
  if is_uuid(uuid) then uuid = uuid:lower() end

  local host, port
  if hostport:sub(1, 1) == "[" then
    host, port = hostport:match("^%[([^%]]+)%]:(%d+)$")
    if not host then
      if hostport:match("^%[[^%]]+%]$") then return err(L("В ссылке не указан порт сервера", "The link has no server port")) end
      return err(L("Некорректный IPv6-адрес сервера", "Invalid server IPv6 address"))
    end
    if not valid_ipv6(host) then return err(L("Некорректный IPv6-адрес сервера", "Invalid server IPv6 address")) end
  else
    host, port = hostport:match("^([^:]+):(%d+)$")
    if not host then
      if hostport == "" then return err(L("В ссылке не указан адрес сервера", "The link has no server address")) end
      if hostport:match("^[^:]+$") then return err(L("В ссылке не указан порт сервера", "The link has no server port")) end
      return err(L("Некорректный адрес или порт сервера", "Invalid server address or port"))
    end
    host = pct_decode(host)
    if not (valid_ipv4(host) or valid_hostname(host)) then
      return err(L("Некорректный адрес сервера: «%s»", "Invalid server address: “%s”"):format(host))
    end
  end
  port = tonumber(port)
  if not port or port < 1 or port > 65535 or math.type(port) ~= "integer" then
    return err(L("Порт сервера должен быть числом от 1 до 65535", "The server port must be a number from 1 to 65535"))
  end

  local p = {}
  for pair in query:gmatch("[^&]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")
    k = pct_decode(k)
    v = pct_decode(v)
    if not valid_utf8(k) or not valid_utf8(v) then
      return err(L("Параметр ссылки содержит некорректную кодировку UTF-8", "A link parameter has invalid UTF-8 encoding"))
    end
    p[k] = v
  end

  -- Транспорт
  local net_in = (p.type and p.type ~= "") and p.type:lower() or "tcp"
  local network = NETWORKS[net_in]
  if not network then
    local name = UNSUPPORTED_NETWORKS[net_in]
    if name then return err((L("Транспорт %s (type=%s) не поддерживается панелью", "Transport %s (type=%s) is not supported by the panel")):format(name, net_in)) end
    return err((L("Неизвестный транспорт type=%s", "Unknown transport type=%s")):format(net_in))
  end
  if network == "tcp" and p.headerType and p.headerType ~= "" and p.headerType:lower() ~= "none" then
    return err(L("Маскировка заголовков (headerType=", "Header obfuscation (headerType=") .. p.headerType .. L(") не поддерживается панелью", ") is not supported by the panel"))
  end

  -- Безопасность
  local security = (p.security and p.security ~= "") and p.security:lower() or "none"
  if security ~= "none" and security ~= "tls" and security ~= "reality" then
    if security == "xtls" then return err(L("security=xtls удалён из Xray — нужна ссылка с reality или tls", "security=xtls has been removed from Xray: a link with reality or tls is required")) end
    return err((L("Неизвестный режим безопасности security=%s", "Unknown security mode security=%s")):format(security))
  end

  local encryption = p.encryption
  if encryption == nil or encryption == "" then encryption = "none" end
  if #encryption > 4096 or encryption:find("[%s%c]") then
    return err(L("Некорректный параметр encryption", "Invalid encryption parameter"))
  end

  local flow = p.flow or ""
  if flow == "xtls-rprx-vision-udp443" then
    flow = M.VISION
    warn(L("flow xtls-rprx-vision-udp443 больше не поддерживается Xray — использован xtls-rprx-vision", "flow xtls-rprx-vision-udp443 is no longer supported by Xray: xtls-rprx-vision is used instead"))
  end
  if flow ~= "" and flow ~= M.VISION then
    return err((L("Неподдерживаемый flow=%s (допустим только xtls-rprx-vision)", "Unsupported flow=%s (only xtls-rprx-vision is allowed)")):format(flow))
  end
  if flow ~= "" and (network ~= "tcp" or security == "none") then
    return err(L("flow=xtls-rprx-vision работает только с type=tcp и security=reality или tls", "flow=xtls-rprx-vision works only with type=tcp and security=reality or tls"))
  end

  local fp = p.fp
  if fp ~= nil and fp ~= "" then
    fp = fp:lower()
    if not FINGERPRINTS[fp] then return err((L("Неизвестный fingerprint fp=%s", "Unknown fingerprint fp=%s")):format(p.fp)) end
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
    if sni == "" then return err(L("Для REALITY в ссылке обязателен параметр sni (имя сайта-маскировки)", "REALITY links require the sni parameter (the camouflage site name)")) end
    if not valid_hostname(sni) then return err(L("Некорректный sni: «%s»", "Invalid sni: “%s”"):format(sni)) end
    local pbk = p.pbk or p.publicKey or ""
    if pbk == "" then return err(L("Для REALITY в ссылке обязателен публичный ключ pbk", "REALITY links require the public key pbk")) end
    pbk = pbk:gsub("=+$", "") -- Xray читает ключ как base64url без '='
    if not pbk:match("^[%w_%-]+$") or #pbk ~= 43 then
      return err(L("Некорректный публичный ключ REALITY (pbk)", "Invalid REALITY public key (pbk)"))
    end
    local sid = p.sid or ""
    if not sid:match("^%x*$") or #sid > 16 then
      return err(L("shortId (sid) должен состоять из 0–16 шестнадцатеричных символов", "shortId (sid) must be 0–16 hexadecimal characters"))
    end
    if #sid % 2 == 1 then return err(L("shortId (sid) должен содержать чётное число символов", "shortId (sid) must have an even number of characters")) end
    local spx = p.spx
    if spx == nil or spx == "" then spx = "/" end
    local pqv = p.pqv
    if pqv ~= nil and pqv ~= "" then
      pqv = pqv:gsub("=+$", "")
      if not pqv:match("^[%w_%-]+$") or #pqv ~= M.PQV_LEN then
        return err(L("Некорректный параметр pqv: нужен ключ ML-DSA-65 (1952 байта в base64url)", "Invalid pqv parameter: an ML-DSA-65 key is required (1952 bytes in base64url)"))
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
    if sni and not valid_hostname(sni) then return err(L("Некорректный sni: «%s»", "Invalid sni: “%s”"):format(sni)) end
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
      warn(L("Параметр allowInsecure удалён из Xray и не будет применён. Если сервер использует ", "The allowInsecure parameter has been removed from Xray and will not be applied. If the server uses ")
        .. L("самоподписанный сертификат, попросите у владельца сервера параметр pcs (отпечаток сертификата)", "a self-signed certificate, ask the server owner for the pcs parameter (certificate fingerprint)"))
    end
    local pcs = p.pcs
    if pcs == "" then pcs = nil end
    if pcs and not pcs:match("^[%x:,%s]+$") then return err(L("Некорректный параметр pcs (отпечаток сертификата)", "Invalid pcs parameter (certificate fingerprint)")) end
    local vcn = p.vcn
    if vcn == "" then vcn = nil end
    if vcn and not valid_hostname(vcn) then return err(L("Некорректный параметр vcn", "Invalid vcn parameter")) end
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
    if not valid_hostname(h) then return nil, L("Некорректный параметр host: «%s»", "Invalid host parameter: “%s”"):format(h) end
    return h
  end

  if network == "ws" or network == "httpupgrade" or network == "xhttp" then
    local h, herr = host_param()
    if herr then return err(herr) end
    local settings = { path = path_param(), host = h }
    if network == "xhttp" then
      local mode = p.mode
      if mode == nil or mode == "" then mode = "auto" end
      if not XHTTP_MODES[mode] then return err((L("Неизвестный режим xhttp mode=%s", "Unknown xhttp mode=%s")):format(mode)) end
      settings.mode = mode
      if p.extra and p.extra ~= "" then
        local extra, jerr = json.decode(p.extra)
        if not extra or not json.is_object(extra) then
          return err(L("Параметр extra должен быть JSON-объектом", "The extra parameter must be a JSON object") .. (jerr and (": " .. jerr) or ""))
        end
        settings.extra = extra
      end
    end
    result[network] = settings
  elseif network == "grpc" then
    local service = p.serviceName or ""
    if service:find("[%s%c]") then return err(L("Некорректный serviceName для gRPC", "Invalid gRPC serviceName")) end
    result.grpc = {
      serviceName = service,
      multiMode = (p.mode == "multi"),
      authority = (p.authority ~= nil and p.authority ~= "") and p.authority or nil,
    }
  end

  if security == "none" then
    if encryption == "none" and not M.is_private_address(result.address) then
      return err(L("Ссылка без шифрования (security=none) к серверу в интернете: Xray запрещает ", "Unencrypted link (security=none) to a server on the internet: Xray forbids ")
        .. L("такие подключения. Нужна ссылка с security=reality или security=tls.", "such connections. A link with security=reality or security=tls is required."))
    end
    warn(L("Ссылка без шифрования (security=none): трафик до сервера не защищён TLS/REALITY", "Unencrypted link (security=none): traffic to the server is not protected by TLS/REALITY"))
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
