local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local vless = require("vless")
local b = require("config_builder")
local conf_mod = require("conf")
local sub = require("sub")

local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

local function link(host, port, name, extra)
  return ("vless://%s@%s:%d?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=%s&sid=6ba8"
    .. "&flow=xtls-rprx-vision%s#%s"):format(UUID, host, port, PBK, extra or "", name)
end

local L1 = link("nl.example.com", 443, "%F0%9F%87%B3%F0%9F%87%B1%20Netherlands")
local L2 = link("de.example.com", 443, "Germany")
local L3 = link("fi.example.com", 8443, "Finland")
local WS = ("vless://%s@ws.example.com:443?type=ws&security=tls&sni=ws.example.com&path=%%2Fray&host=ws.example.com#WS"):format(UUID)
local GRPC = ("vless://%s@g.example.com:443?type=grpc&security=tls&sni=g.example.com&serviceName=svc#gRPC"):format(UUID)
local XHTTP = ("vless://%s@x.example.com:443?type=xhttp&security=tls&sni=x.example.com&path=%%2Fxh&mode=auto#XHTTP"):format(UUID)

local function b64(s)
  local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  return ((s:gsub(".", function(x)
    local r, byte = "", x:byte()
    for i = 8, 1, -1 do r = r .. (byte % 2 ^ i - byte % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end
    local c = 0
    for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return chars:sub(c + 1, c + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end

local function mkconf()
  local d = T.tmpdir()
  local c = conf_mod.load(d .. "/nope.conf")
  c.SUB_FILE = d .. "/subscription.json"
  c.RUN_DIR = d
  c.PROC_DIR = d .. "/proc"
  return c, d
end

local function cfg_for(l, fm)
  local parsed = assert(vless.parse(l))
  local f = assert(b.normalize_finalmask(fm or { enabled = true }))
  return assert(json.decode(assert(json.encode(b.build(parsed, f)))))
end

local function sample(c)
  local parsed = assert(sub.parse_body(table.concat({ L1, L2, L3 }, "\n")))
  local servers = json.array()
  for i, s in ipairs(parsed.servers) do servers[i] = s end
  local d = json.obj("version", 1, "url", "https://sub.example.net/abc", "updated", 1000,
    "interval_hours", 12, "servers", servers)
  assert(sub.save(c, d))
  return assert(sub.load(c))
end

T.test("FNV-1a и base64", function()
  T.eq(sub.fnv(""), "811c9dc5")
  T.eq(sub.fnv("a"), "e40c292c")
  T.eq(sub.b64decode("aGVsbG8gd29ybGQ="), "hello world")
  T.eq(sub.b64decode("aGVsbG8gd29ybGQ"), "hello world", "без '='")
  T.eq(sub.b64decode("aGVs\nbG8g\r\nd29y bGQ="), "hello world", "с переносами строк")
  T.eq(sub.b64decode("-_8"), "\251\255", "base64url")
  T.eq(sub.b64decode("+/8="), "\251\255")
  T.eq(sub.b64decode(b64("Привет, подписка")), "Привет, подписка")
  T.eq(sub.b64decode("не base64"), nil)
  T.eq(sub.b64decode("a"), nil, "длина 1 по модулю 4")
  T.eq(sub.b64decode(""), nil)
end)

T.test("адрес подписки: только https и безопасные символы", function()
  T.eq(sub.validate_url("  https://sub.example.net/api/sub/AbC123_-x  "), "https://sub.example.net/api/sub/AbC123_-x")
  T.eq(sub.validate_url("https://sub.example.net:8443/s?token=1&f=b64"), "https://sub.example.net:8443/s?token=1&f=b64")
  T.eq(sub.validate_url("https://[2001:db8::1]/s"), "https://[2001:db8::1]/s")
  local function bad(u, pat)
    local v, err = sub.validate_url(u)
    T.eq(v, nil, "должна быть отклонена: " .. tostring(u))
    if pat then T.match(err, pat) end
  end
  bad(nil, "Вставьте")
  bad("", "Вставьте")
  bad("http://sub.example.net/x", "https://")
  bad("ftp://sub.example.net/x", "https://")
  bad("vless://" .. UUID .. "@a.example.com:443", "один сервер")
  bad("https://sub.example.net/a b", "пробелы")
  bad('https://sub.example.net/a"b', "кавычки")
  bad("https://sub.example.net/a\\b")
  bad("https://sub.example.net/a\nb")
  bad("https://sub.example.net/путь", "русские")
  bad("https://user:pass@sub.example.net/x", "логином")
  bad("https:///x", "адреса сайта")
  bad("https://sub.example.net:80a/x", "Некорректный")
  bad("https://" .. string.rep("a", 2050), "длинная")
end)

T.test("curl читает адрес из файла настроек", function()
  T.eq(sub.curl_config("https://sub.example.net/x?a=1", "xray-panel"),
    'url = "https://sub.example.net/x?a=1"\nuser-agent = "xray-panel"\n')
  T.eq(sub.user_agent({ SUB_USER_AGENT = 'Happ/1.0 "x"\\\n' }), "Happ/1.0 x")
  T.eq(sub.user_agent({ SUB_USER_AGENT = "" }), "xray-panel")
  T.eq(sub.url_host("https://sub.example.net:8443/token"), "sub.example.net")
end)

T.test("заголовки: берётся последний ответ после перенаправлений", function()
  local h = sub.parse_headers("HTTP/1.1 302 Found\r\nLocation: https://b.example/\r\nProfile-Title: old\r\n\r\n"
    .. "HTTP/2 200\r\nprofile-title: base64:" .. b64("Мой VPN") .. "\r\nProfile-Update-Interval: 6\r\n"
    .. "subscription-userinfo: upload=100; download=2048; total=10737418240; expire=1767225600\r\n\r\n")
  T.eq(h["profile-title"], "base64:" .. b64("Мой VPN"))
  T.eq(h.location, nil, "заголовки первого ответа не смешиваются")
  local m = sub.parse_meta(h)
  T.eq(m.title, "Мой VPN")
  T.eq(m.interval_hours, 6)
  T.eq(m.userinfo, { upload = 100, download = 2048, total = 10737418240, expire = 1767225600 })
end)

T.test("сведения о подписке: границы и мусор", function()
  local m = sub.parse_meta({})
  T.eq(m.interval_hours, 12, "по умолчанию 12 часов")
  T.eq(m.title, nil)
  T.eq(m.userinfo, nil)
  T.eq(sub.parse_meta({ ["profile-update-interval"] = "0" }).interval_hours, 1)
  T.eq(sub.parse_meta({ ["profile-update-interval"] = "1000" }).interval_hours, 168)
  T.eq(sub.parse_meta({ ["profile-update-interval"] = "abc" }).interval_hours, 12)
  T.eq(sub.parse_meta({ ["support-url"] = "https://t.me/support_bot" }).support_url, "https://t.me/support_bot")
  T.eq(sub.parse_meta({ ["support-url"] = "javascript:alert(1)" }).support_url, nil, "только https")
  T.eq(sub.parse_meta({ ["support-url"] = "https://a.example/\"><b>" }).support_url, nil)
  T.eq(sub.parse_meta({ announce = "base64:" .. b64("Строка 1\r\nСтрока 2\0") }).announce, "Строка 1\nСтрока 2")
  T.eq(sub.parse_meta({ ["profile-title"] = "a\1b" }).title, "a b", "управляющие символы")
  T.eq(sub.parse_meta({ ["profile-title"] = "\255\254" }).title, nil, "не UTF-8")
  local long = sub.parse_meta({ ["profile-title"] = string.rep("я", 100) }).title
  T.eq(utf8.len(long), 81, "обрезано до 80 символов и многоточия")
  T.eq(sub.parse_meta({ ["subscription-userinfo"] = "upload=1.5e3; total=0" }).userinfo,
    { upload = 1500, download = 0, total = 0, expire = 0 })
end)

T.test("тело: base64-список, протоколы, заглушки и ошибки", function()
  local placeholder = "vless://" .. UUID .. "@0.0.0.0:1?encryption=none&type=tcp#"
    .. "%D0%9F%D0%BE%D0%B4%D0%BF%D0%B8%D1%81%D0%BA%D0%B0%20%D0%B8%D1%81%D1%82%D0%B5%D0%BA%D0%BB%D0%B0"
  local body = b64(table.concat({
    L1, "trojan://secret@t.example.com:443#Trojan", L2, placeholder,
    "vless://" .. UUID .. "@bad.example.com:443?type=kcp#Broken", "", "ss://abc#SS", L3,
  }, "\r\n"))
  local r = assert(sub.parse_body(body))
  T.eq(#r.servers, 3)
  T.eq(r.servers[1].name, "🇳🇱 Netherlands")
  T.eq(r.servers[1].address, "nl.example.com")
  T.eq(r.servers[3].port, 8443)
  T.eq(r.servers[2].flow, "xtls-rprx-vision")
  T.eq(r.servers[1].security, "reality")
  T.eq(r.servers[1].sni, "www.example.org")
  T.eq(r.servers[1].link, L1, "ссылка хранится как есть")
  T.eq(r.unsupported, { trojan = 1, ss = 1 })
  T.eq(r.info, { "Подписка истекла" }, "заглушка — сообщение, а не сервер")
  T.eq(#r.invalid, 1)
  T.eq(r.invalid[1].name, "Broken")
  T.match(r.invalid[1].error, "kcp")
  T.match(sub.skipped_text(r), "не поддерживаются панелью: ss — 1, trojan — 1")
  T.match(sub.skipped_text(r), "с ошибками: 1 %(«Broken»")
end)

T.test("тело: обычный текст, BOM, одинаковые и пустые названия", function()
  local r = assert(sub.parse_body("\239\187\191" .. table.concat({
    link("a.example.com", 443, "Same"), link("b.example.com", 443, "Same"), link("c.example.com", 443, ""),
  }, "\n") .. "\n"))
  T.eq(#r.servers, 3)
  T.eq(r.servers[1].key, sub.fnv("Same"))
  T.eq(r.servers[2].key, sub.fnv("Same") .. "-2", "повтор названия — свой ключ")
  T.eq(r.servers[3].name, "Сервер 3")
  T.ok(sub.valid_key(r.servers[2].key))
  T.no(sub.valid_key("../../etc"))
  T.no(sub.valid_key("abc"))
end)

T.test("тело: веб-страница, JSON, Clash и мусор — понятные ошибки", function()
  local function bad(body, pat)
    local r, err = sub.parse_body(body)
    T.eq(r, nil)
    T.match(err, pat)
  end
  bad("", "пустой")
  bad("<!DOCTYPE html><html><a href='https://x'>", "веб%-страницу")
  bad('{"outbounds": []}', "JSON")
  bad("[{}]", "JSON")
  bad("port: 7890\nproxies:\n  - name: a", "Clash")
  bad("просто текст", "не похож")
  bad(b64("hello"), "не похож")
end)

T.test("отпечаток: ссылка и собранный из неё конфиг совпадают", function()
  for _, l in ipairs({ L1, WS, GRPC, XHTTP }) do
    local parsed = assert(vless.parse(l))
    T.eq(sub.config_fingerprint(cfg_for(l)), sub.link_fingerprint(parsed), "отпечаток " .. parsed.network)
    T.eq(sub.config_fingerprint(cfg_for(l, { enabled = false })), sub.link_fingerprint(parsed),
      "фрагментация не влияет на отпечаток")
  end
  T.no(sub.config_fingerprint(cfg_for(L1)) == sub.config_fingerprint(cfg_for(L2)), "разные серверы")
  -- raw = tcp; прежняя, вложенная запись сервера (settings.vnext) узнаётся тоже.
  local cfg = cfg_for(L1)
  local ob = cfg.outbounds[1]
  ob.streamSettings.network = "raw"
  local st = ob.settings
  ob.settings = json.decode(json.encode(json.obj("vnext", json.arr(json.obj("address", st.address, "port", st.port,
    "users", json.arr(json.obj("id", st.id, "encryption", "none")))))))
  T.eq(sub.config_fingerprint(cfg), sub.link_fingerprint(assert(vless.parse(L1))))
  T.eq(sub.config_fingerprint({ outbounds = { { protocol = "freedom" } } }), nil)
  T.eq(sub.config_fingerprint(nil), nil)
end)

T.test("хранение: подписка, выбор пользователя, состояние", function()
  local c, dir = mkconf()
  T.no(sub.exists(c))
  local d = sample(c)
  T.ok(sub.exists(c))
  T.eq(#d.servers, 3)
  T.eq(sub.find(d, d.servers[2].key).name, "Germany")
  T.eq(sub.find(d, "00000000"), nil)
  T.write(c.SUB_FILE, "{broken")
  local none, err = sub.load(c)
  T.eq(none, nil)
  T.match(err, "повреждён")

  local p = sub.load_prefs(c)
  T.eq(p, { auto_update = true, auto_switch = true, auto_return = true, only_star = false, star = {}, exclude = {} },
    "по умолчанию всё включено, отметок нет")
  p = { auto_update = false, auto_switch = true, auto_return = false, only_star = true, star = { ["own-0a0b0c0d"] = true, ["0a0b0c0e"] = true },
    exclude = { ["0a0b0c0d"] = true } }
  assert(sub.save_prefs(c, p))
  local text = T.read(dir .. "/subscription.prefs")
  T.match(text, "\nauto_update=0\n")
  T.match(text, "\nonly_star=1\n")
  T.match(text, "\nstar=0a0b0c0e own%-0a0b0c0d\n")
  T.match(text, "\nexclude=0a0b0c0d\n")
  T.eq(sub.load_prefs(c), p)
  -- Файл версии 1.5: без избранного.
  T.write(dir .. "/subscription.prefs", "auto_switch=0\nexclude=../x 1a2b3c4d-2 zz\n")
  T.eq(sub.load_prefs(c), { auto_update = true, auto_switch = false, auto_return = true, only_star = false, star = {},
    exclude = { ["1a2b3c4d-2"] = true } })

  assert(sub.write_state(c, { next_update = 5000, error = "строка\nвторая", via = "direct" }))
  T.eq(sub.read_state(c), { next_update = 5000, error = "строка вторая", via = "direct" })
  assert(sub.save_active(c, "0a0b0c0d", "deadbeef", "Имя\tс\nпереносом"))
  T.eq(sub.load_active(c), { key = "0a0b0c0d", fp = "deadbeef", name = "Имя с переносом" })
end)

T.test("срок обновления восстанавливается из файла подписки", function()
  local c = mkconf()
  local d = sample(c)
  d.userinfo = { upload = 10, download = 20, total = 100, expire = 9999 }
  local st = sub.write_sched(c, d)
  T.eq(st.next_update, 1000 + 12 * 3600)
  T.eq(sub.read_state(c), { next_update = 1000 + 12 * 3600, last_ok = 1000, interval = 12, servers = 3, expire = 9999,
    total = 100, used = 30 })
end)

T.test("предупреждения о сроке и трафике", function()
  local now = 1000000
  T.eq(#sub.alerts(nil, now), 0)
  T.eq(#sub.alerts({ upload = 0, download = 0, total = 0, expire = 0 }, now), 0, "без ограничений")
  T.match(sub.alerts({ expire = now - 1 }, now)[1].text, "закончился")
  T.eq(sub.alerts({ expire = now - 1 }, now)[1].level, "bad")
  T.match(sub.alerts({ expire = now + 86400 + 5 }, now)[1].text, "через 2 дня")
  T.match(sub.alerts({ expire = now + 3600 }, now)[1].text, "через 1 день")
  T.eq(#sub.alerts({ expire = now + 10 * 86400 }, now), 0)
  T.match(sub.alerts({ upload = 50, download = 45, total = 100 }, now)[1].text, "95%%")
  T.match(sub.alerts({ used = 100, total = 100 }, now)[1].text, "закончился")
  T.eq(#sub.alerts({ upload = 10, download = 10, total = 100 }, now), 0)
end)

T.test("конфиг сервера: фрагментация по транспорту, параметры из текущего", function()
  local c = mkconf()
  local d = sample(c)
  local on = cfg_for(L1, { enabled = true, packets = "1-3", length = "5-9", delay = "2" })
  local text, fp = sub.build_config(c, d.servers[2], on)
  local cfg = assert(json.decode(text))
  T.eq(fp, sub.config_fingerprint(cfg))
  T.eq(b.extract_finalmask(cfg), { enabled = true, packets = "1-3", length = "5-9", delay = "2" })
  T.eq(#b.validate(cfg), 0, "инварианты соблюдены")
  T.eq(#b.custom_parts(cfg), 0, "конфиг по шаблону — без «ручных настроек»")
  local off = cfg_for(L1, { enabled = false })
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, d.servers[2], off)))).packets, "tlshello",
    "выключенная у текущего сервера не переходит на другой: TCP — рекомендуемая")
  local fresh = json.decode((sub.build_config(c, d.servers[2], nil)))
  T.eq(b.extract_finalmask(fresh).packets, "tlshello", "без конфига — рекомендуемая")
  local xh = assert(sub.parse_body(XHTTP)).servers[1]
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, xh, on)))).enabled, false,
    "XHTTP — по умолчанию без фрагментации")
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, xh, on, true)))).packets, "1-3",
    "XHTTP — включить можно явно")
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, d.servers[2], on, false)))).enabled, false,
    "выбор пользователя: выключить")
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, d.servers[2], on, true)))).packets, "1-3",
    "включить — с параметрами текущего конфига")
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, d.servers[2], off, true)))).packets, "tlshello",
    "включить, когда в текущем её нет, — рекомендуемая")
  T.eq(b.extract_finalmask(json.decode((sub.build_config(c, d.servers[2], nil, false)))).enabled, false)
  local _, err = sub.build_config(c, { link = "vless://broken" }, nil)
  T.ok(err)
end)

-- Названия серверов, из которых выбирает автопереключение, или причина отказа.
local function pool_names(c, cfg, prefs)
  local p = { star = {}, exclude = {} }
  for k, v in pairs(prefs or {}) do p[k] = v end
  local pool, why = sub.failover_pool(c, (sub.load_list(c)), cfg, p)
  if not pool then return why end
  local names = {}
  for i, s in ipairs(pool.servers) do names[i] = s.name end
  return names, pool
end

T.test("автопереключение: из кого выбирать и причины отказа", function()
  local c = mkconf()
  local d = sample(c)
  local cur = cfg_for(L2)
  local names, pool = pool_names(c, cur)
  T.eq(names, { "Germany", "🇳🇱 Netherlands", "Finland" }, "текущий — первым, остальные по порядку")
  T.eq(pool.current.name, "Germany")
  T.eq(pool.cur_fp, d.servers[2].fp)
  local k1, k2, k3 = d.servers[1].key, d.servers[2].key, d.servers[3].key
  T.eq(pool_names(c, cur, { exclude = { [k1] = true } }), { "Germany", "Finland" }, "исключённый не выбирается")
  T.eq(pool_names(c, cur, { exclude = { [k2] = true } }), { "Germany", "🇳🇱 Netherlands", "Finland" },
    "текущий есть всегда: ему может помочь другая фрагментация")
  T.match(pool_names(c, cur, { exclude = { [k1] = true, [k3] = true } }), "не на что")
  T.eq(pool_names(c, cur, { only_star = true, star = { [k3] = true } }), { "Germany", "Finland" }, "только избранные")
  T.match(pool_names(c, cur, { only_star = true, star = { [k2] = true } }), "в избранном нет других")
  T.match(pool_names(c, cfg_for(link("other.example.com", 443, "X"))), "нет в списке")
  local custom = cfg_for(L2)
  custom.outbounds[#custom.outbounds + 1] = { tag = "direct", protocol = "freedom" }
  T.match(pool_names(c, custom), "ручные настройки")
  T.match(pool_names(c, nil), "нет рабочего конфига")
  T.match(pool_names(mkconf(), cur), "нет серверов")
end)

T.test("автопереключение: повторы одного сервера и заголовки не нужны", function()
  local c = mkconf()
  local same = link("de.example.com", 443, "Germany%20again")
  local head = link("nl.example.com", 443, "%E2%AC%87%EF%B8%8F%20Others%20%E2%AC%87%EF%B8%8F")
  local parsed = assert(sub.parse_body(table.concat({ L1, L2, same, head, L3 }, "\n")))
  local servers = json.array()
  for i, s in ipairs(parsed.servers) do servers[i] = s end
  assert(sub.save(c, json.obj("url", "https://sub.example.net/abc", "updated", 1000, "servers", servers)))
  T.eq(pool_names(c, cfg_for(L1)), { "🇳🇱 Netherlands", "Germany", "Finland" })
  local s = sub.summary(c, cfg_for(L1), 2000)
  T.eq(s.servers[4], { heading = true, name = "⬇️ Others ⬇️" }, "заголовок — без ключа и адреса")
  T.eq(s.servers[1].cc, "NL")
  T.eq(s.servers[2].cc, nil, "без флага страна неизвестна")
end)

T.test("провайдер сменил настройки текущего сервера: узнаётся по записи", function()
  local c = mkconf()
  local d = sample(c)
  -- Текущий конфиг — Germany со старым портом; в подписке у Germany уже другой.
  local old = cfg_for(link("de.example.com", 2053, "Germany"))
  T.eq(sub.active_key(c, d, sub.config_fingerprint(old)), nil, "без записи — не узнать")
  assert(sub.save_active(c, d.servers[2].key, sub.config_fingerprint(old), "Germany"))
  local key, stale = sub.active_key(c, d, sub.config_fingerprint(old))
  T.eq(key, d.servers[2].key)
  T.eq(stale, true)
  local names, pool = pool_names(c, old)
  T.eq(names, { "Germany", "🇳🇱 Netherlands", "Finland" }, "обновлённая версия текущего сервера — первой")
  T.eq(pool.current.port, 443, "с новым портом")
  T.eq(pool_names(c, old, { exclude = { [d.servers[1].key] = true, [d.servers[3].key] = true } }), { "Germany" },
    "переключиться есть на что: на неё же")
  key, stale = sub.active_key(c, d, sub.config_fingerprint(cfg_for(L3)))
  T.eq(key, d.servers[3].key)
  T.eq(stale, false)
end)

T.test("сводка для интерфейса — без адреса подписки и ссылок", function()
  local c = mkconf()
  local d = sample(c)
  d.userinfo = { upload = 1, download = 2, total = 0, expire = 0 }
  d.title = "VPN"
  assert(sub.save(c, d))
  local s = sub.summary(c, cfg_for(L3), 2000)
  T.eq(s.configured, true)
  T.eq(s.url_host, "sub.example.net")
  T.eq(s.active, d.servers[3].key)
  T.eq(s.servers[3].active, true)
  T.eq(s.servers[1].active, false)
  T.eq(s.failover.ready, true)
  T.eq(s.next_update, 1000 + 12 * 3600, "срок обновления восстановлен")
  local text = assert(json.encode(s))
  T.nomatch(text, "abc", "нет токена из адреса подписки")
  T.nomatch(text, UUID, "нет UUID")
  T.nomatch(text, PBK, "нет ключа REALITY")
  T.nomatch(text, "vless://", "нет ссылок")
  T.eq(s.no_config, nil)
  s = sub.summary(c, nil, 2000)
  T.eq(s.no_config, true, "сервер ещё не выбран")
  T.eq(s.active, nil)
  T.eq(s.failover.searchable, false)
  local empty = sub.summary(mkconf(), nil, 2000)
  T.eq(empty.configured, false)
  T.eq(#empty.servers, 0)
  T.eq(empty.prefs, { auto_update = true, auto_switch = true, auto_return = true, only_star = false })
end)

T.test("сводка: свои серверы, отметки и состояние поиска", function()
  local c, dir = mkconf()
  T.eq(sub.status_info(c, nil), nil, "нет ни подписки, ни своих — вкладке «Статус» нечего показать")
  local own = require("servers")
  assert(own.own_add(c, L3, sub.clean_text))
  local key = own.own_load(c)[1].key
  local s = sub.summary(c, cfg_for(L3), 2000)
  T.eq(s.configured, false, "подписки нет")
  T.eq(s.servers[1].own, true)
  T.eq(s.servers[1].active, true)
  T.eq(s.failover.searchable, false)
  T.match(s.failover.reason, "не на что")
  sample(c)
  assert(sub.save_prefs(c, { auto_update = true, auto_switch = false, star = { [key] = true }, exclude = {} }))
  s = sub.summary(c, cfg_for(L2), 2000)
  T.eq(#s.servers, 4, "свой и три из подписки")
  T.eq(s.servers[1].star, true)
  T.eq(s.servers[2].star, nil)
  T.eq(s.failover.searchable, true, "искать кнопкой можно")
  T.eq(s.failover.ready, false)
  T.match(s.failover.reason, "выключено")
  T.write(dir .. "/proc/uptime", "1000.50 900.00\n")
  T.write(sub.paths(c).failover, "state=waiting\nchecked=5\nsearches=3\nnext_up=1300\nlast_search=1700000000\n")
  local fo = sub.failover_status(c)
  T.eq(fo.state, "waiting")
  T.eq(fo.searches, 3)
  T.eq(fo.next_in, 300)
  T.eq(fo.last_search, 1700000000)
  T.eq(#sub.status_info(c, cfg_for(L2), 2000).warnings, 0, "автопереключение выключено — не предупреждать")
  assert(sub.save_prefs(c, { auto_update = true, auto_switch = true, star = {}, exclude = {} }))
  T.match(sub.status_info(c, cfg_for(L2), 2000).warnings[1], "примерно через 5 мин")
end)

T.test("провайдер переименовал серверы: отметки переходят на новые названия", function()
  local function s(key, fp) return { key = key, fp = fp } end
  local old = { s("aaaaaaaa", "f1"), s("bbbbbbbb", "f2"), s("cccccccc", "f3") }
  local p = { star = { aaaaaaaa = true, cccccccc = true }, exclude = { bbbbbbbb = true, ["own-0a0b0c0d"] = true } }
  T.no(sub.remap_prefs(p, old, old), "ничего не изменилось")
  T.ok(sub.remap_prefs(p, old, { s("dddddddd", "f1"), s("bbbbbbbb", "f9"), s("eeeeeeee", "f8") }))
  T.eq(p.star, { dddddddd = true, cccccccc = true }, "переименован; пропавший сервер может вернуться")
  T.eq(p.exclude, { bbbbbbbb = true, ["own-0a0b0c0d"] = true }, "то же название — отметка на месте")
end)

T.test("большая подписка: лимит серверов", function()
  local lines = {}
  for i = 1, sub.MAX_SERVERS + 5 do lines[i] = link("s" .. i .. ".example.com", 443, "S" .. i) end
  local r = assert(sub.parse_body(table.concat(lines, "\n")))
  T.eq(#r.servers, sub.MAX_SERVERS)
  T.eq(r.extra, 5)
  T.match(sub.skipped_text(r), "не поместились в список %(больше 1000%): 5")
end)

T.test("адреса для маскировки в отчёте", function()
  local c = mkconf()
  sample(c)
  local hosts = sub.all_hosts(c)
  T.contains(hosts, "sub.example.net")
  T.contains(hosts, "fi.example.com")
  T.contains(hosts, "www.example.org")
end)

T.test("подписка давно не обновляется: предупреждение", function()
  local now = 100 * 86400
  local day = 86400
  T.eq(sub.stale_warning({ last_ok = now - 5 * day, interval = 12 }, now), nil, "ошибок нет")
  T.eq(sub.stale_warning({ error = "DNS", interval = 12 }, now), nil, "когда обновлялась — неизвестно")
  T.eq(sub.stale_warning({ error = "DNS", last_ok = now - 13 * 3600, interval = 12 }, now), nil, "опоздание меньше суток")
  T.match(sub.stale_warning({ error = "DNS", last_ok = now - 5 * day, interval = 12 }, now), "уже 5 дней")
  T.match(sub.stale_warning({ error = "DNS", last_ok = now - 5 * day }, now), "Последняя ошибка: DNS")
  T.eq(sub.stale_warning({ error = "DNS", last_ok = now - 5 * day, interval = 168 }, now), nil,
    "раз в неделю — срок ещё не подошёл")
end)

T.test("состояние автопереключения: не запускается curl", function()
  local c = mkconf()
  T.write(sub.paths(c).failover, "state=nocurl\nchecked=1000\nfails=0\nproblem=nocurl\nproblem_up=5\n")
  T.eq(sub.failover_status(c, 1010).state, "nocurl")
end)

T.done()
