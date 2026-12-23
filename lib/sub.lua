-- sub.lua — подписка провайдера VPN: разбор, хранение и выбор сервера.
--
-- Подписка — адрес https://…, по которому провайдер отдаёт список серверов
-- (ссылки vless://, обычно одним блоком base64) и сведения о подписке
-- в заголовках ответа: название, как часто обновлять, трафик и срок действия.
--
-- Файлы (каталог — тот же, что у SUB_FILE; права 600):
--   subscription.json   — адрес подписки, серверы и сведения провайдера. Пишут
--                         только задачи sub-set, sub-update и failover (bin/job.sh
--                         под блокировкой, через bin/sub.lua).
--   servers.json        — свои серверы пользователя (lib/servers.lua).
--   subscription.prefs  — выбор пользователя, строки key=value (их читает и
--                         log-guard.sh): auto_update, auto_switch, auto_return,
--                         only_star, star (избранное), exclude. Пишет CGI, а при обновлении
--                         подписки — задача: переносит отметки серверов, которые
--                         провайдер переименовал.
--   subscription.active — какой сервер подписки панель применила последним:
--                         ключ, отпечаток конфига, название.
--   subscription.main   — сервер, который выбрал пользователь, — только пока вместо
--                         него работает запасной (см. M.note_switch и lib/back.lua).
-- В оперативной памяти (RUN_DIR):
--   xray-panel-sub.state      — когда обновлять, итог последней попытки, трафик.
--   xray-panel-failover.state — автопереключение (пишет log-guard.sh).
--
-- Адрес подписки — секрет (в нём токен доступа): его нет ни в ответах API,
-- ни в журналах, ни в командной строке — curl читает его из файла (-K).

local json = require("json")
local util = require("util")
local vless = require("vless")
local builder = require("config_builder")
local servers = require("servers")
local fetch = require("fetch")
local sysinfo = require("sysinfo")
local xray = require("xray")
local L = require("i18n").L

local M = {}

-- Большие подписки бывают на сотни серверов; роутер с 128 МБ разбирает их за секунды.
M.MAX_SERVERS = 1000
M.MAX_BODY = 1048576
M.DEFAULT_INTERVAL_HOURS = 12
-- После неудачного обновления — повтор через 15 минут, а не каждую минуту.
M.RETRY_SECONDS = 900
-- Обновление опаздывает на столько и всё это время не удаётся — предупредить.
M.STALE_SECONDS = 86400
M.FAILOVER_MIN_INTERVAL = 30
-- Так начинаются события автопереключения в журнале сторожа (на обоих языках).
M.EVENT_MARKS = { "автопереключение:", "failover:" } -- i18n-ok: метки обоих языков

function M.paths(conf)
  local dir = util.dirname(conf.SUB_FILE)
  return {
    file = conf.SUB_FILE,
    prefs = dir .. "/subscription.prefs",
    active = dir .. "/subscription.active",
    main = dir .. "/subscription.main",
    state = conf.RUN_DIR .. "/xray-panel-sub.state",
    failover = conf.RUN_DIR .. "/xray-panel-failover.state",
    guard_log = conf.RUN_DIR .. "/xray-panel-watchdog.log",
  }
end

--- Временные файлы задачи (id формирует сервер: только [a-z0-9-]).
function M.temp_paths(conf, id)
  local base = conf.RUN_DIR .. "/xray-panel-sub-"
  return { curl = base .. "curl." .. id, headers = base .. "headers." .. id, body = base .. "body." .. id }
end

function M.exists(conf)
  return util.exists(conf.SUB_FILE)
end

--- Текущий config.json Xray (разобранный) или nil.
function M.read_config(path)
  local text = util.read_file(path, 262144)
  return text and json.decode(text, { comments = true }) or nil
end

function M.current_config(conf)
  return M.read_config(conf.XRAY_CONFIG)
end

---------------------------------------------------------------------------
-- Мелочи
---------------------------------------------------------------------------

M.fnv = servers.fnv
M.link_fingerprint = servers.link_fingerprint
M.config_fingerprint = servers.config_fingerprint
M.valid_key = servers.valid_key

local B64 = {}
do
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, 64 do B64[alphabet:byte(i)] = i - 1 end
  B64[("-"):byte()] = 62 -- base64url
  B64[("_"):byte()] = 63
end

--- Декодировать base64 (обычный и base64url, с '=' и без, с переносами строк).
function M.b64decode(s)
  if type(s) ~= "string" then return nil end
  s = s:gsub("%s+", ""):gsub("=+$", "")
  if s == "" or s:find("[^%w%+/%-_]") or #s % 4 == 1 then return nil end
  local out, n = {}, 0
  for i = 1, #s, 4 do
    local a, b, c, d = s:byte(i, i + 3)
    a, b = B64[a], B64[b]
    c = c and B64[c]
    d = d and B64[d]
    local v = (a << 18) | (b << 12) | ((c or 0) << 6) | (d or 0)
    n = n + 1
    if d then
      out[n] = string.char((v >> 16) & 255, (v >> 8) & 255, v & 255)
    elseif c then
      out[n] = string.char((v >> 16) & 255, (v >> 8) & 255)
    else
      out[n] = string.char((v >> 16) & 255)
    end
  end
  return table.concat(out)
end

local function pct_decode(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

--- Текст от провайдера: «base64:…» раскодировать, управляющие символы убрать,
--- длину ограничить. Некорректный UTF-8 — nil.
function M.clean_text(s, max, multiline)
  if type(s) ~= "string" then return nil end
  if s:sub(1, 7):lower() == "base64:" then s = M.b64decode(s:sub(8)) or "" end
  if not utf8.len(s) then return nil end
  if multiline then
    s = s:gsub("\r\n?", "\n"):gsub("[%z\1-\9\11-\31\127]", "")
  else
    s = s:gsub("[%z\1-\31\127]", " ")
  end
  s = util.trim(s)
  if s == "" then return nil end
  if utf8.len(s) > max then s = s:sub(1, utf8.offset(s, max + 1) - 1) .. "…" end
  return s
end

local function days_text(n)
  if L("ru", "en") == "en" then return n .. (n == 1 and " day" or " days") end
  local m10, m100 = n % 10, n % 100
  if m10 == 1 and m100 ~= 11 then return n .. " день" end -- i18n-ok: русские формы (английские — выше)
  if m10 >= 2 and m10 <= 4 and (m100 < 12 or m100 > 14) then return n .. " дня" end -- i18n-ok
  return n .. " дней" -- i18n-ok
end

local function int(v)
  local n = tonumber(v)
  if not n then return nil end
  return math.tointeger(math.floor(n))
end

---------------------------------------------------------------------------
-- Адрес подписки
---------------------------------------------------------------------------

--- Проверить адрес подписки. Возвращает адрес или nil, сообщение.
--- Допустимы только https:// и символы URL без кавычек, обратной косой
--- черты и пробелов — поэтому адрес можно записать в файл настроек curl.
function M.validate_url(s)
  if type(s) ~= "string" or util.trim(s) == "" then return nil, L("Вставьте ссылку на подписку", "Paste the subscription link") end
  s = util.trim(s)
  if #s > 2048 then return nil, L("Ссылка слишком длинная", "The link is too long") end
  local scheme = s:match("^(%a[%w+.%-]*)://")
  scheme = scheme and scheme:lower()
  if scheme == "vless" or scheme == "vmess" or scheme == "trojan" or scheme == "ss" then
    return nil, L("Это ссылка на один сервер, а не на подписку. Её можно применить на вкладке «Конфиг».", "This is a link to a single server, not a subscription. You can apply it on the “Config” tab.")
  end
  if scheme == "http" then
    return nil, L("Нужна ссылка https:// — по http токен подписки передавался бы в открытом виде", "An https:// link is required: over http the subscription token would be sent in the clear")
  end
  if scheme ~= "https" then return nil, L("Ссылка на подписку должна начинаться с https://", "The subscription link must start with https://") end
  if s:find("[^%w%-%._~:/%?#%[%]@!%$&'%(%)%*%+,;=%%]") then
    return nil, L("В ссылке есть пробелы, кавычки или русские буквы — скопируйте её целиком ещё раз", "The link contains spaces, quotes or non-Latin letters: copy the whole link again")
  end
  local authority = s:match("^https://([^/%?#]*)")
  if not authority or authority == "" then return nil, L("В ссылке нет адреса сайта", "The link has no site address") end
  if authority:find("@", 1, true) then return nil, L("Ссылки с логином и паролем не поддерживаются", "Links with a login and password are not supported") end
  local host = authority:match("^%[[%x:]+%]") or authority:match("^([%w%-%.]+)")
  if not host or (#host < #authority and not authority:sub(#host + 1):match("^:%d+$")) then
    return nil, L("Некорректный адрес сайта в ссылке", "Invalid site address in the link")
  end
  return s
end

--- Имя сайта подписки — для показа (без пути и токена).
function M.url_host(url)
  return type(url) == "string" and url:match("^https://([^/%?#:]+)") or nil
end

function M.user_agent(conf)
  local ua = tostring(conf.SUB_USER_AGENT or ""):gsub("[%c\"\\]", "")
  ua = util.trim(ua)
  if ua == "" then ua = "xray-panel" end
  return ua:sub(1, 200)
end

--- Файл настроек curl (-K): адрес не попадает в командную строку и `ps`.
--- Значения уже проверены: без кавычек, обратной косой черты и переносов.
function M.curl_config(url, ua)
  return ('url = "%s"\nuser-agent = "%s"\n'):format(url, ua)
end

---------------------------------------------------------------------------
-- Ответ провайдера
---------------------------------------------------------------------------

--- Заголовки последнего ответа (после перенаправлений): имя -> значение.
function M.parse_headers(text)
  local last
  for line in ((text or "") .. "\n"):gmatch("(.-)\r?\n") do
    if line:match("^HTTP/") then
      last = {}
    elseif last then
      local k, v = line:match("^([%w%-_]+)%s*:%s*(.-)%s*$")
      if k then last[k:lower()] = v end
    end
  end
  return last or {}
end

--- Сведения о подписке из заголовков. profile-web-page-url не берётся:
--- в нём тот же токен, что в адресе подписки.
function M.parse_meta(h)
  local meta = {}
  meta.title = M.clean_text(h["profile-title"], 80)
  local iv = int(h["profile-update-interval"]) or M.DEFAULT_INTERVAL_HOURS
  if iv < 1 then iv = 1 elseif iv > 168 then iv = 168 end
  meta.interval_hours = iv
  local ui = h["subscription-userinfo"]
  if ui then
    local t = {}
    for k, v in ui:gmatch("(%a+)%s*=%s*([%d%.eE+]+)") do t[k:lower()] = int(v) end
    if next(t) then
      meta.userinfo = {
        upload = t.upload or 0, download = t.download or 0,
        total = t.total or 0, expire = t.expire or 0,
      }
    end
  end
  local su = h["support-url"]
  if su and #su <= 300 and su:match("^https://[^%s\"'<>\\]+$") then meta.support_url = su end
  meta.announce = M.clean_text(h["announce"], 500, true)
  return meta
end

local PLACEHOLDER_HOSTS = { ["0.0.0.0"] = true, ["::"] = true, ["::1"] = true, localhost = true }

--- «Сервер-заглушка»: так провайдеры показывают сообщения в списке серверов
--- («Подписка истекла», «Трафик закончился»).
local function is_placeholder(host)
  return type(host) == "string" and (PLACEHOLDER_HOSTS[host:lower()] or host:match("^127%.") ~= nil)
end

local function rough_host(link)
  return link:match("@%[([%x:]+)%]") or link:match("@([^:/%?#]+)")
end

local function rough_remark(link)
  local r = link:match("#(.*)$")
  return r and pct_decode(r) or nil
end

--- Разобрать тело ответа: список ссылок обычным текстом или в base64. Возвращает
--- { servers, info, unsupported, invalid, extra = сколько серверов не поместилось }
--- или nil, сообщение.
function M.parse_body(body)
  if type(body) ~= "string" then return nil, L("Провайдер вернул пустой ответ", "The provider returned an empty response") end
  if body:sub(1, 3) == "\239\187\191" then body = body:sub(4) end
  local text = util.trim(body)
  if text == "" then return nil, L("Провайдер вернул пустой ответ", "The provider returned an empty response") end
  local c = text:sub(1, 1)
  if c == "<" then
    return nil, L("Провайдер вернул веб-страницу, а не список серверов. Проверьте ссылку; если она верная, ", "The provider returned a web page, not a server list. Check the link; if it is correct, ")
      .. L("провайдер, возможно, не отдаёт подписку неизвестным программам — задайте SUB_USER_AGENT в panel.conf", "the provider may refuse to serve the subscription to unknown apps: set SUB_USER_AGENT in panel.conf")
  end
  if c == "{" or c == "[" then
    return nil, L("Провайдер вернул конфиг в формате JSON, а панель понимает список ссылок vless://. ", "The provider returned a JSON config, but the panel understands a list of vless:// links. ")
      .. L("Попробуйте задать SUB_USER_AGENT в panel.conf (например, v2rayN)", "Try setting SUB_USER_AGENT in panel.conf (for example, v2rayN)")
  end
  if text:find("^proxies:") or text:find("\nproxies:") then
    return nil, L("Провайдер вернул подписку в формате Clash, а панель понимает список ссылок vless://. ", "The provider returned a Clash subscription, but the panel understands a list of vless:// links. ")
      .. L("Попробуйте задать SUB_USER_AGENT в panel.conf (например, v2rayN)", "Try setting SUB_USER_AGENT in panel.conf (for example, v2rayN)")
  end
  if not text:find("://", 1, true) then
    local dec = M.b64decode(text)
    if not dec or not dec:find("://", 1, true) then
      return nil, L("Ответ не похож на подписку: ожидается список ссылок vless:// (обычно в base64)", "The response does not look like a subscription: a list of vless:// links is expected (usually base64)")
    end
    text = dec
  end

  local res = { servers = {}, info = {}, unsupported = {}, invalid = {}, extra = 0 }
  local seen = {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    line = util.trim(line)
    local scheme = line:match("^(%a[%w+.%-]*)://")
    if scheme then
      scheme = scheme:lower()
      if scheme ~= "vless" then
        res.unsupported[scheme] = (res.unsupported[scheme] or 0) + 1
      else
        local l, err = vless.parse(line)
        if is_placeholder(l and l.address or rough_host(line)) then
          local msg = M.clean_text((l and l.remark) or rough_remark(line), 120)
          if msg then res.info[#res.info + 1] = msg end
        elseif not l then
          if #res.invalid < 10 then
            res.invalid[#res.invalid + 1] = { name = M.clean_text(rough_remark(line), 80) or "", error = err }
          end
        elseif #res.servers >= M.MAX_SERVERS then
          res.extra = res.extra + 1
        else
          local name = M.clean_text(l.remark, 80) or (L("Сервер ", "Server ") .. (#res.servers + 1))
          local base = M.fnv(name)
          seen[base] = (seen[base] or 0) + 1
          local key = seen[base] > 1 and (base .. "-" .. seen[base]) or base
          res.servers[#res.servers + 1] = servers.entry(l, line, key, name)
        end
      end
    end
  end
  return res
end

--- Что пропущено при разборе — одной строкой (для журнала и интерфейса).
function M.skipped_text(d)
  local parts = {}
  local names = {}
  for scheme, n in pairs(d.unsupported or {}) do names[#names + 1] = ("%s — %d"):format(scheme, n) end
  table.sort(names)
  if #names > 0 then parts[#parts + 1] = L("не поддерживаются панелью: ", "not supported by the panel: ") .. table.concat(names, ", ") end
  local inv = d.invalid or {}
  if #inv > 0 then
    local first = inv[1]
    parts[#parts + 1] = (L("с ошибками: %d (%s%s)", "with errors: %d (%s%s)")):format(#inv,
      first.name ~= "" and L("«%s»: ", "“%s”: "):format(first.name) or "", tostring(first.error))
  end
  local extra = int(d.extra) or 0
  if extra > 0 then
    parts[#parts + 1] = (L("не поместились в список (больше %d): %d", "did not fit into the list (more than %d): %d")):format(M.MAX_SERVERS, extra)
  end
  return table.concat(parts, "; ")
end

---------------------------------------------------------------------------
-- Хранение
---------------------------------------------------------------------------

function M.load(conf)
  local text = util.read_file(conf.SUB_FILE, 4 * M.MAX_BODY)
  if not text then return nil end
  local d = json.decode(text)
  if not json.is_object(d) or type(d.url) ~= "string" then
    return nil, L("Файл подписки повреждён — подключите подписку заново", "The subscription file is damaged: connect the subscription again")
  end
  if not json.is_array(d.servers) then d.servers = json.array() end
  return d
end

function M.save(conf, d)
  local text, err = json.encode(d, { indent = " " })
  if not text then return nil, err end
  return util.write_file_atomic(conf.SUB_FILE, text .. "\n")
end

function M.find(d, key)
  for i, s in ipairs(d and d.servers or {}) do
    if s.key == key then return s, i end
  end
  return nil
end

--- Все серверы, из которых можно выбирать: свои, затем серверы подписки. Возвращает
--- { servers, sub = подписка или nil } или nil и причину, если нет ни тех, ни других.
function M.load_list(conf)
  local d, derr = M.load(conf)
  local own, oerr = servers.own_load(conf)
  if not d and #own == 0 then return nil, derr or oerr end
  local all = own
  for _, s in ipairs(d and d.servers or {}) do all[#all + 1] = s end
  return { servers = servers.mark(all), sub = d, error = derr or oerr }
end

local function read_kv(path, max)
  local t = {}
  for k, v in (util.read_file(path, max or 16384) or ""):gmatch("([%w_]+)=([^\n]*)") do t[k] = v end
  return t
end

local function key_set(text)
  local set = {}
  for key in (text or ""):gmatch("%S+") do
    if M.valid_key(key) then set[key] = true end
  end
  return set
end

local function key_list(set)
  local out = {}
  for k in pairs(set or {}) do out[#out + 1] = k end
  table.sort(out)
  return table.concat(out, " ")
end

--- Выбор пользователя. По умолчанию обновление и автопереключение включены.
--- star — избранные серверы, exclude — без «автовыбора» (множества ключей);
--- only_star — автопереключение выбирает только из избранных; auto_return — с запасного
--- сервера возвращаться на выбранный, когда он снова заработает (lib/back.lua).
function M.load_prefs(conf)
  local t = read_kv(M.paths(conf).prefs, 65536)
  return {
    auto_update = t.auto_update ~= "0", auto_switch = t.auto_switch ~= "0",
    auto_return = t.auto_return ~= "0", only_star = t.only_star == "1", star = key_set(t.star), exclude = key_set(t.exclude),
  }
end

function M.save_prefs(conf, p)
  return util.write_file_atomic(M.paths(conf).prefs,
    ("# Настройки подписки (пишет панель)\nauto_update=%d\nauto_switch=%d\nauto_return=%d\nonly_star=%d\nstar=%s\nexclude=%s\n"):format( -- i18n-ok: служебный файл
      p.auto_update and 1 or 0, p.auto_switch and 1 or 0, p.auto_return and 1 or 0, p.only_star and 1 or 0,
      key_list(p.star), key_list(p.exclude)), true)
end

--- Перенести отметки пользователя на обновлённый список: провайдер переименовал
--- сервер — ключ (хэш названия) другой, а отпечаток прежний. old, new — списки до и
--- после обновления. Возвращает true, если отметки изменились.
function M.remap_prefs(p, old, new)
  local by_key, by_fp, have = {}, {}, {}
  for _, s in ipairs(old) do by_key[s.key] = s.fp end
  for _, s in ipairs(new) do
    have[s.key] = true
    by_fp[s.fp] = by_fp[s.fp] or s.key
  end
  local changed = false
  for _, set in ipairs({ p.star, p.exclude }) do
    local moved = {}
    for key in pairs(set) do
      local fp = not have[key] and by_key[key]
      if fp and by_fp[fp] then moved[key] = by_fp[fp] end
    end
    for from, to in pairs(moved) do
      set[from] = nil
      set[to] = true
      changed = true
    end
  end
  return changed
end

function M.load_active(conf)
  local r = read_kv(M.paths(conf).active, 4096)
  if not (M.valid_key(r.key) and r.fp and r.fp:match("^%x+$")) then return nil end
  return r
end

function M.save_active(conf, key, fp, name)
  return util.write_file_atomic(M.paths(conf).active,
    ("key=%s\nfp=%s\nname=%s\n"):format(key, fp, (tostring(name or ""):gsub("%c", " "))))
end

--- Сервер, который выбрал пользователь, — пока вместо него работает запасной, найденный
--- автопереключением: { key, fp, name, since, mask — какой была фрагментация }. Записи
--- нет — туннель и так на выбранном.
function M.load_main(conf)
  local r = read_kv(M.paths(conf).main, 4096)
  if not (M.valid_key(r.key) and r.fp and r.fp:match("^%x+$")) then return nil end
  local mask
  if r.fragment == "off" then
    mask = { enabled = false }
  else
    local packets, length, delay = (r.fragment or ""):match("^(%S+) (%S+) (%S+)$")
    if packets then
      mask = builder.normalize_finalmask({ enabled = true, packets = packets,
        length = length ~= "-" and length or nil, delay = delay ~= "-" and delay or nil })
    end
  end
  return { key = r.key, fp = r.fp, name = r.name or "", since = int(r.since) or 0, mask = mask }
end

--- Забыть его: пользователь выбрал сервер сам или туннель вернулся.
function M.clear_main(conf)
  os.remove(M.paths(conf).main)
end

--- Он же в списке d (результат load_list): по ключу, а если провайдер переименовал
--- сервер — по отпечатку. Возвращает сервер (nil — в списке его нет) и саму запись.
function M.main_server(conf, d)
  local r = M.load_main(conf)
  if not r then return nil end
  local s = M.find(d, r.key)
  if s and not s.heading then return s, r end
  for _, x in ipairs(d and d.servers or {}) do
    if x.fp == r.fp and not x.heading then return x, r end
  end
  return nil, r
end

--- Автопереключение перешло на сервер s, до него был конфиг prev (nil — не менялся).
--- Уходим с выбранного — записать, на какой вернуться; пришли на него — забыть. Вызывать
--- до save_active: название прежнего сервера — там. Возвращает true, если туннель
--- вернулся на выбранный сервер.
function M.note_switch(conf, d, s, prev, now)
  local main, r = M.main_server(conf, d)
  if r then
    if s.key ~= r.key and s.fp ~= (main or r).fp then return false end
    M.clear_main(conf)
    return true
  end
  local prev_fp = prev and M.config_fingerprint(prev)
  if not prev_fp or prev_fp == s.fp then return false end
  local a = M.load_active(conf)
  if not a or a.fp ~= prev_fp then
    local _, _, p = M.active_key(conf, d, prev_fp)
    a = p
  end
  if a then
    local m = builder.extract_finalmask(prev)
    util.write_file_atomic(M.paths(conf).main, ("key=%s\nfp=%s\nname=%s\nsince=%d\nfragment=%s\n"):format(
      a.key, prev_fp, (tostring(a.name or ""):gsub("%c", " ")), now or os.time(),
      m.enabled and ("%s %s %s"):format(m.packets, m.length or "-", m.delay or "-") or "off"))
  end
  return false
end

local STATE_KEYS = { "next_update", "last_try", "last_ok", "interval", "via", "error", "servers", "expire", "total", "used" }

function M.read_state(conf)
  local t = read_kv(M.paths(conf).state, 8192)
  local st = {}
  for _, k in ipairs(STATE_KEYS) do
    local v = t[k]
    if v ~= nil and v ~= "" then
      if k == "via" or k == "error" then st[k] = v else st[k] = int(v) end
    end
  end
  return st
end

function M.write_state(conf, st)
  local out = {}
  for _, k in ipairs(STATE_KEYS) do
    local v = st[k]
    if v ~= nil then out[#out + 1] = k .. "=" .. tostring(v):gsub("[\r\n]", " ") end
  end
  return util.write_file_atomic(M.paths(conf).state, table.concat(out, "\n") .. "\n")
end

local function used_bytes(ui)
  return (tonumber(ui.upload) or 0) + (tonumber(ui.download) or 0)
end

--- Сведения для состояния в /tmp из файла подписки (после перезагрузки
--- роутера состояния нет — его восстанавливает log-guard.sh через `sub.lua sched`).
function M.state_from(d, st)
  st = st or {}
  st.interval = int(d.interval_hours) or M.DEFAULT_INTERVAL_HOURS
  st.next_update = (int(d.updated) or 0) + st.interval * 3600
  st.last_ok = int(d.updated)
  st.via = d.via
  st.servers = #d.servers
  local ui = d.userinfo
  if json.is_object(ui) then
    st.expire = int(ui.expire) or 0
    st.total = int(ui.total) or 0
    st.used = math.tointeger(used_bytes(ui)) or 0
  end
  return st
end

function M.write_sched(conf, d)
  local st = M.state_from(d, M.read_state(conf))
  M.write_state(conf, st)
  return st
end

---------------------------------------------------------------------------
-- Загрузка (bin/sub.lua update — внутри задач sub-set и sub-update)
---------------------------------------------------------------------------

local function http_error(status)
  return ({
    [401] = L("провайдер требует вход (неверная ссылка?)", "the provider requires a login (wrong link?)"),
    [403] = L("провайдер не отдаёт подписку (403): ссылка неверна или подписка заблокирована", "the provider refuses to serve the subscription (403): the link is wrong or the subscription is blocked"),
    [404] = L("подписка не найдена (404): проверьте ссылку — возможно, её сменили в личном кабинете", "subscription not found (404): check the link, it may have been changed in your account"),
    [410] = L("подписка удалена у провайдера (410)", "the provider deleted the subscription (410)"),
    [429] = L("провайдер просит обращаться реже (429) — повторите позже", "the provider asks for fewer requests (429): try again later"),
  })[status]
end

local function download(conf, url, id, say, direct)
  local tp = M.temp_paths(conf, id)
  local ok, err = util.write_file_atomic(tp.curl, M.curl_config(url, M.user_agent(conf)))
  if not ok then return nil, L("не удалось записать временный файл: ", "could not write a temporary file: ") .. tostring(err) end
  local via, why = fetch.get(conf, {
    source = { "-K", tp.curl }, path = tp.body, headers = tp.headers, max = M.MAX_BODY, say = say, direct = direct,
    http_error = function(status)
      return http_error(status) or (L("сайт подписки ответил кодом %d", "the subscription site answered with code %d")):format(status)
    end,
  })
  local headers = util.read_file(tp.headers, 65536) or ""
  local body = util.read_file(tp.body, M.MAX_BODY + 1) or ""
  os.remove(tp.curl)
  os.remove(tp.headers)
  os.remove(tp.body)
  if not via then return nil, why end
  return body, headers, via
end

--- Обновить подписку. mode: "stored" — по сохранённому адресу, "staged" —
--- по новому адресу из файла задачи (xray-panel-candidate.<id>.json).
--- direct = true — не через туннель (автопереключение: туннель не работает).
--- Возвращает успех, итоговое сообщение и строки для журнала задачи.
function M.update(conf, id, mode, now, direct)
  now = now or os.time()
  local log = {}
  local function say(s) log[#log + 1] = s end
  local old = M.load(conf)
  local url, uerr, replaced
  if mode == "staged" then
    local path = conf.RUN_DIR .. "/xray-panel-candidate." .. id .. ".json"
    local v = json.decode(util.read_file(path, 8192) or "")
    os.remove(path)
    url, uerr = M.validate_url(json.is_object(v) and v.url or nil)
    if not url then return false, uerr, log end
    -- Другая подписка: старые данные не смешивать.
    if old and old.url ~= url then old, replaced = nil, true end
  else
    if not old then return false, L("Подписка не настроена", "The subscription is not set up"), log end
    url = old.url
  end

  local function failed(msg)
    if mode == "stored" or old then
      local st = M.read_state(conf)
      if old then st = M.state_from(old, st) end
      st.next_update = now + M.RETRY_SECONDS
      st.last_try = now
      st.error = msg
      M.write_state(conf, st)
    end
    return false, msg, log
  end

  say((L("Сайт подписки: %s", "Subscription site: %s")):format(M.url_host(url) or "?"))
  local body, headers, via = download(conf, url, id, say, direct)
  if not body then return failed(L("Не удалось скачать подписку: ", "Could not download the subscription: ") .. headers) end
  say((L("Скачано %s, %d байт", "Downloaded %s, %d bytes")):format(fetch.via_text(via), #body))

  local meta = M.parse_meta(M.parse_headers(headers))
  local parsed, perr = M.parse_body(body)
  if not parsed then return failed(perr) end
  local skipped = M.skipped_text(parsed)
  if skipped ~= "" then say(L("Пропущено: ", "Skipped: ") .. skipped) end
  for _, msg in ipairs(parsed.info) do say(L("Сообщение провайдера: ", "Message from the provider: ") .. msg) end
  if #parsed.servers == 0 then
    local why = L("В подписке нет серверов, которые поддерживает панель (нужны ссылки vless://)", "The subscription has no servers the panel supports (vless:// links are required)")
    if #parsed.info > 0 then why = why .. L(". Сообщение провайдера: ", ". Message from the provider: ") .. parsed.info[1] end
    if old then why = why .. L(". Прежний список серверов сохранён", ". The previous server list is kept") end
    return failed(why)
  end

  local list = json.array()
  for i, s in ipairs(parsed.servers) do list[i] = s end
  local d = json.obj(
    "version", 1,
    "url", url,
    "title", meta.title,
    "interval_hours", meta.interval_hours,
    "userinfo", meta.userinfo,
    "support_url", meta.support_url,
    "announce", meta.announce,
    "info", json.array(parsed.info),
    "unsupported", json.object(parsed.unsupported),
    "invalid", json.array(parsed.invalid),
    "extra", parsed.extra > 0 and parsed.extra or nil,
    "updated", now,
    "via", via,
    "servers", list)
  local ok, err = M.save(conf, d)
  if not ok then return failed(L("Не удалось сохранить подписку: ", "Could not save the subscription: ") .. tostring(err)) end
  if old then
    local prefs = M.load_prefs(conf)
    if M.remap_prefs(prefs, old.servers, list) then M.save_prefs(conf, prefs) end
  end
  -- Сервера из прежней подписки в новой нет: возвращаться некуда.
  local main = replaced and M.load_main(conf)
  if main and not servers.is_own(main.key) then M.clear_main(conf) end
  local st = M.state_from(d, {})
  st.last_try = now
  M.write_state(conf, st)
  M.remember_active(conf, (M.load_list(conf)))
  local summary = (L("Подписка%s обновлена: серверов — %d", "Subscription%s updated, servers: %d")):format(
    meta.title and L(" «%s»", " “%s”"):format(meta.title) or "", #list)
  if skipped ~= "" then summary = summary .. L(" (пропущено: ", " (skipped: ") .. skipped .. ")" end
  return true, summary .. ".", log
end

---------------------------------------------------------------------------
-- Выбор сервера
---------------------------------------------------------------------------

--- Ключ текущего сервера в списке. Один и тот же сервер бывает в подписке под
--- несколькими названиями: из них — то, которое выбрали (запись о последнем
--- применении), иначе первое. Второе значение true — в списке настройки этого сервера
--- уже другие. Третье — сам сервер (если настройки те же).
function M.active_key(conf, d, cur_fp)
  if not cur_fp or not d then return nil end
  local r = M.load_active(conf)
  if r and r.fp ~= cur_fp then r = nil end
  local first
  for _, s in ipairs(d.servers) do
    if s.fp == cur_fp then
      if r and s.key == r.key then return s.key, false, s end
      if not first or (first.heading and not s.heading) then first = s end
    end
  end
  if first then return first.key, false, first end
  if r then return r.key, true end
  return nil
end

--- Запомнить, какой сервер списка сейчас в конфиге (если он там есть):
--- вкладка «Статус» читает только этот маленький файл. Файл на флешке —
--- пишется, только когда запись изменилась.
function M.remember_active(conf, d)
  local cfg = M.current_config(conf)
  local fp = cfg and M.config_fingerprint(cfg)
  local _, _, s = M.active_key(conf, d, fp)
  if not s then return end
  local r = M.load_active(conf)
  if not (r and r.key == s.key and r.fp == fp and r.name == s.name) then
    M.save_active(conf, s.key, fp, s.name)
  end
end

--- Фрагментация для сервера подписки. fragment — выбор пользователя
--- (true/false); без выбора — по транспорту сервера: для XHTTP выключена (ему
--- она иногда мешает), для остальных включена. Так же и при автопереключении:
--- выбор, сделанный для одного сервера, не переходит на другие. Параметры
--- (packets, length, delay) — из текущего конфига, если в нём она есть, иначе
--- рекомендуемые. own — какой она была у этого сервера раньше (load_main): на выбранный
--- сервер туннель возвращается с прежними настройками.
function M.finalmask_for(cfg, fragment, network, own)
  if fragment == nil then
    if own then fragment = own.enabled else fragment = network ~= "xhttp" end
  end
  if not fragment then return { enabled = false } end
  if own and own.enabled then return own end
  return builder.normalize_finalmask(builder.finalmask_defaults(cfg))
    or builder.normalize_finalmask(builder.finalmask_defaults(nil))
end

--- Конфиг Xray для сервера подписки. Возвращает текст и отпечаток или nil, ошибка.
--- fragment — см. finalmask_for.
function M.build_config(conf, server, cfg, fragment)
  local l, err = vless.parse(server.link)
  if not l then return nil, err end
  -- Версия ядра — только из кэша: здесь идёт задача, ядро запускать нельзя.
  local opts = { socks_host = conf.SOCKS_HOST, socks_port = conf:num("SOCKS_PORT"),
    nested = xray.needs_nested(xray.binary_version(conf, conf.XRAY_BIN, true)) }
  local main = M.load_main(conf)
  local own = main and (main.key == server.key or main.fp == server.fp) and main.mask or nil
  local new = builder.build(l, M.finalmask_for(cfg, fragment, l.network, own), opts)
  local errs = builder.validate(new, opts)
  if #errs > 0 then return nil, errs[1] end
  local text = json.encode(new, { indent = "  " })
  if not text then return nil, L("не удалось собрать конфиг", "could not build the config") end
  return text .. "\n", M.link_fingerprint(l)
end

--- Серверы, между которыми выбирает автопереключение (порядок — lib/scout.lua), или nil
--- и причина, почему оно не действует. d — результат load_list. Возвращает
--- { servers = {…}, current = текущий сервер (его запись в списке) }: без заголовков
--- разделов, без повторов одного сервера и без тех, у кого снят «автовыбор» (а с
--- only_star — только избранные). Текущий сервер в списке есть всегда: у него проверяется
--- другая фрагментация. Если он запасной (spare), в списке есть и main — тот, который
--- выбрал пользователь (nil — провайдер его убрал или у него снят «автовыбор»).
function M.failover_pool(conf, d, cfg, prefs)
  if not d then return nil, L("в списке нет серверов", "there are no servers in the list") end
  prefs = prefs or M.load_prefs(conf)
  if not cfg then return nil, L("нет рабочего конфига Xray", "there is no working Xray config") end
  if #builder.custom_parts(cfg) > 0 then
    return nil, L("в текущем конфиге есть ручные настройки — автопереключение его не трогает", "the current config has manual settings, so failover does not touch it")
  end
  local cur_fp = M.config_fingerprint(cfg)
  local active, stale, current = M.active_key(conf, d, cur_fp)
  if not active then return nil, L("текущего сервера нет в списке", "the current server is not in the list") end
  -- Провайдер сменил настройки текущего сервера: новая версия — под тем же ключом.
  if stale then current = M.find(d, active) end
  local pool, seen = {}, {}
  local others = 0
  if current then
    pool[1] = current
    seen[current.fp] = true
    if stale then others = 1 end
  end
  local main, spare = M.main_server(conf, d)
  if main and seen[main.fp] then main, spare = nil, nil end
  -- Снят «автовыбор» — сама панель на него не вернётся.
  if main and prefs.exclude[main.key] then main = nil end
  if main then
    pool[#pool + 1] = main
    seen[main.fp] = true
    others = others + 1
  end
  for _, s in ipairs(d.servers) do
    if not seen[s.fp] and not s.heading and not prefs.exclude[s.key] and (prefs.star[s.key] or not prefs.only_star) then
      seen[s.fp] = true
      pool[#pool + 1] = s
      others = others + 1
    end
  end
  if others == 0 then
    if prefs.only_star then
      return nil, L("переключаться не на что: в избранном нет других серверов", "nothing to switch to: there are no other servers in favorites")
    end
    return nil, L("переключаться не на что: других серверов для автовыбора нет", "nothing to switch to: there are no other servers for auto-selection")
  end
  return { servers = pool, current = current, cur_fp = cur_fp, main = main, spare = spare ~= nil,
    main_mask = main and spare.mask or nil }
end

---------------------------------------------------------------------------
-- Состояние для интерфейса
---------------------------------------------------------------------------

--- Предупреждения о сроке и трафике подписки.
function M.alerts(ui, now)
  local out = json.array()
  if not json.is_object(ui) then return out end
  local exp = tonumber(ui.expire) or 0
  if exp > 0 then
    local left = exp - now
    if left <= 0 then
      out[#out + 1] = { level = "bad", text = L("Срок действия подписки закончился — продлите её у провайдера.", "The subscription has expired: renew it with the provider.") }
    elseif left <= 3 * 86400 then
      out[#out + 1] = { level = "warn", text = (L("Подписка закончится через %s — продлите её у провайдера.", "The subscription expires in %s: renew it with the provider.")):format(
        days_text(math.ceil(left / 86400))) }
    end
  end
  local total = tonumber(ui.total) or 0
  if total > 0 then
    local used = tonumber(ui.used) or used_bytes(ui)
    if used >= total then
      out[#out + 1] = { level = "bad", text = L("Трафик по подписке закончился.", "The subscription traffic is used up.") }
    elseif used / total >= 0.9 then
      out[#out + 1] = { level = "warn", text = (L("Израсходовано %d%% трафика по подписке.", "%d%% of the subscription traffic is used.")):format(
        math.floor(used * 100 / total)) }
    end
  end
  return out
end

local FO_STATES = {
  ok = true, suspect = true, offline = true, switching = true, waiting = true,
  busy = true, off = true, idle = true, na = true, nocurl = true,
}

function M.failover_interval(conf)
  local n = math.tointeger(tonumber(conf.FAILOVER_INTERVAL)) or 120
  if n <= 0 then return 0 end
  if n < M.FAILOVER_MIN_INTERVAL then return M.FAILOVER_MIN_INTERVAL end
  return n
end

--- Состояние автопереключения (пишет log-guard.sh) и его последние события. searches —
--- сколько поисков подряд не вернули туннель, next_in — через сколько секунд следующий.
function M.failover_status(conf)
  local interval = M.failover_interval(conf)
  local res = { enabled = interval > 0, interval = interval }
  local t = read_kv(M.paths(conf).failover, 4096)
  res.state = FO_STATES[t.state] and t.state or nil
  res.checked = int(t.checked)
  local last = int(t.last_search)
  res.last_search = (last and last > 0) and last or nil
  res.searches = int(t.searches) or 0
  if res.state == "waiting" then
    local up = sysinfo.uptime_seconds(conf.PROC_DIR)
    local next_up = int(t.next_up)
    if up and next_up then res.next_in = math.max(0, next_up - math.floor(up)) end
  end
  res.events = xray.guard_events(conf, M.EVENT_MARKS, 5)
  return res
end

--- Для ответов API: выбор пользователя без списков ключей.
function M.prefs_view(p)
  return { auto_update = p.auto_update, auto_switch = p.auto_switch, auto_return = p.auto_return, only_star = p.only_star }
end

--- Подписка в ответе GET /sub: сведения провайдера, срок и трафик.
local function summary_sub(conf, d, prefs, res, now)
  res.configured = true
  res.url_host = M.url_host(d.url)
  res.title = d.title
  res.updated = d.updated
  res.via = d.via
  res.interval_hours = d.interval_hours
  local st = M.read_state(conf)
  if not st.next_update then st = M.write_sched(conf, d) end
  if prefs.auto_update then res.next_update = st.next_update end
  if st.error and (st.last_try or 0) >= (int(d.updated) or 0) then
    res.last_error = st.error
    res.last_try = st.last_try
  end
  res.userinfo = d.userinfo
  res.alerts = M.alerts(d.userinfo, now)
  res.support_url = d.support_url
  res.announce = d.announce
  res.info = json.array(d.info or {})
  local skipped = M.skipped_text(d)
  res.skipped = skipped ~= "" and skipped or nil
end

--- Ответ GET /sub. cfg — разобранный config.json (или nil). configured — подключена ли
--- подписка; серверы (servers) бывают и без неё — свои. Ссылок в ответе нет.
function M.summary(conf, cfg, now)
  now = now or os.time()
  local prefs = M.load_prefs(conf)
  local res = {
    configured = false,
    prefs = M.prefs_view(prefs),
    failover = M.failover_status(conf),
    servers = json.array(),
  }
  local d, derr = M.load_list(conf)
  if not d then
    res.error = derr
    return res
  end
  res.error = d.error
  if d.sub then summary_sub(conf, d.sub, prefs, res, now) end

  local cur_fp = cfg and M.config_fingerprint(cfg)
  local active, stale = M.active_key(conf, d, cur_fp)
  res.active = active
  res.active_stale = stale == true
  -- Конфига ещё нет (новый роутер): сервер не «чужой», а просто не выбран.
  res.no_config = not cfg or nil
  res.custom_parts = json.array(cfg and builder.custom_parts(cfg) or {})
  for i, s in ipairs(d.servers) do
    if s.heading then
      res.servers[i] = { heading = true, name = s.name }
    else
      res.servers[i] = {
        key = s.key, name = s.name, address = s.address, port = s.port,
        network = s.network, security = s.security, sni = s.sni,
        flow = (s.flow ~= nil and s.flow ~= "") and s.flow or nil,
        cc = s.cc,
        own = servers.is_own(s.key) or nil,
        star = prefs.star[s.key] or nil,
        excluded = prefs.exclude[s.key] == true,
        active = not stale and s.key == active,
      }
    end
  end
  -- searchable — искать рабочий сервер можно (и вручную), ready — ищет и сам сторож.
  local pool, why = M.failover_pool(conf, d, cfg, prefs)
  res.failover.searchable = pool ~= nil
  if pool and not prefs.auto_switch then
    pool, why = nil, L("автопереключение выключено", "failover is turned off")
  end
  res.failover.ready = pool ~= nil
  res.failover.reason = why
  return res
end

--- Подписка не обновляется больше суток после срока: предупреждение или nil.
--- st — состояние из /tmp (read_state), в файле подписки ошибок нет.
function M.stale_warning(st, now)
  if not st.error or not st.last_ok or st.last_ok <= 0 then return nil end
  if now - st.last_ok - (st.interval or M.DEFAULT_INTERVAL_HOURS) * 3600 < M.STALE_SECONDS then return nil end
  return (L("Подписка не обновляется уже %s, список серверов мог устареть. Последняя ошибка: %s.", "The subscription has not been updated for %s, the server list may be out of date. Last error: %s.")):format(
    days_text((now - st.last_ok) // 86400), st.error)
end

--- Для вкладки «Статус» — только маленькие файлы: название текущего сервера
--- из списка и предупреждения о сроке, трафике, обновлении и автопереключении.
function M.status_info(conf, cfg, now)
  if not M.exists(conf) and not servers.own_exists(conf) then return nil end
  now = now or os.time()
  local info = { warnings = {} }
  local st = M.read_state(conf)
  for _, a in ipairs(M.alerts({ expire = st.expire, total = st.total, used = st.used }, now)) do
    info.warnings[#info.warnings + 1] = a.text
  end
  local r = M.load_active(conf)
  if r and cfg and M.config_fingerprint(cfg) == r.fp and r.name ~= "" then
    info.server_name = r.name
    -- Это запасной сервер — показать и выбранный.
    local main = M.load_main(conf)
    if main and main.fp ~= r.fp then info.main_name = main.name end
  end
  local prefs = M.load_prefs(conf)
  local late = prefs.auto_update and M.stale_warning(st, now)
  if late then info.warnings[#info.warnings + 1] = late end
  local fo = M.failover_status(conf)
  if fo.enabled and fo.state == "nocurl" and prefs.auto_switch then
    info.warnings[#info.warnings + 1] = L("Автопереключение не работает: ", "Failover is not working: ")
      .. util.curl_error(127, conf.CURL_BIN) .. "."
  end
  if fo.enabled and fo.state == "waiting" and prefs.auto_switch then
    info.warnings[#info.warnings + 1] = L("Через текущий сервер сайты не открываются, а другой рабочий сервер пока не нашёлся. ", "Sites do not open through the current server, and no other working server has been found yet. ")
      .. (L("Панель поищет снова примерно через %d мин. ", "The panel will search again in about %d min. ")):format(math.max(1, ((fo.next_in or 0) + 30) // 60))
      .. L("Подробности — на вкладке «Серверы».", "Details are on the “Servers” tab.")
  end
  return info
end

--- Адреса всех серверов списка и сайта подписки — их маскирует отчёт.
function M.all_hosts(conf)
  local d = M.load_list(conf)
  if not d then return {} end
  local hosts = { d.sub and M.url_host(d.sub.url) or nil }
  for _, s in ipairs(d.servers) do
    hosts[#hosts + 1] = s.address
    if s.sni ~= "" then hosts[#hosts + 1] = s.sni end
  end
  return hosts
end

return M
