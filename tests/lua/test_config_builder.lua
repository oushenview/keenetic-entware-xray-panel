local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local vless = require("vless")
local b = require("config_builder")

local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"
local LINK = "vless://" .. UUID .. "@example.com:443?type=tcp&security=reality&sni=www.example.org"
  .. "&fp=chrome&pbk=" .. PBK .. "&sid=6ba8&flow=xtls-rprx-vision"

local function build(fm, link)
  local l = assert(vless.parse(link or LINK))
  local f = assert(b.normalize_finalmask(fm))
  -- круговой проход через JSON, как в настоящем применении
  return assert(json.decode(assert(json.encode(b.build(l, f)))))
end

local function errors_of(cfg)
  local e, w = b.validate(cfg)
  return e, w
end

local function has_error(cfg, pat)
  local e = errors_of(cfg)
  T.any_match(e, pat, "ожидалась ошибка")
end

T.test("собранный конфиг проходит все инварианты", function()
  local cfg = build({ enabled = true })
  local e, w = errors_of(cfg)
  T.eq(e, {})
  T.eq(w, {})
  T.eq(cfg.log.access, "none")
  T.eq(cfg.log.loglevel, "warning")
  local ib = cfg.inbounds[1]
  T.eq(ib.tag, "socks-in")
  T.eq(ib.listen, "127.0.0.1")
  T.eq(ib.port, 1080)
  T.eq(ib.protocol, "socks")
  T.eq(ib.settings.udp, true)
  T.eq(cfg.outbounds[1].tag, "proxy")
  T.eq(cfg.outbounds[2].tag, "blocked")
  T.eq(cfg.outbounds[2].protocol, "blackhole")
  T.eq(cfg.routing.rules[1].outboundTag, "blocked")
  T.eq(cfg.routing.rules[1].ip, { "127.0.0.0/8", "169.254.0.0/16", "::1/128" })
end)

T.test("finalmask: tlshello, 10-20 по умолчанию", function()
  local cfg = build({ enabled = true })
  local frag = cfg.outbounds[1].streamSettings.finalmask.tcp[1]
  T.eq(frag.type, "fragment")
  T.eq(frag.settings.packets, "tlshello")
  T.eq(frag.settings.length, "10-20")
  T.eq(frag.settings.delay, nil)
end)

T.test("finalmask выключен — секции нет", function()
  local cfg = build({ enabled = false })
  T.eq(cfg.outbounds[1].streamSettings.finalmask, nil)
  T.eq(b.extract_finalmask(cfg).enabled, false)
end)

T.test("finalmask: свои значения и задержка", function()
  local cfg = build({ enabled = true, packets = "1-3", length = "5", delay = "10-20" })
  local st = cfg.outbounds[1].streamSettings.finalmask.tcp[1].settings
  T.eq(st.packets, "1-3")
  T.eq(st.length, "5")
  T.eq(st.delay, "10-20")
  T.eq(b.extract_finalmask(cfg), { enabled = true, packets = "1-3", length = "5", delay = "10-20" })
end)

T.test("normalize_finalmask отклоняет плохие значения", function()
  T.eq(b.normalize_finalmask({ enabled = true, packets = "abc" }), nil)
  T.eq(b.normalize_finalmask({ enabled = true, length = "0-5" }), nil, "минимум 1")
  T.eq(b.normalize_finalmask({ enabled = true, length = "20-10" }), nil, "обратный диапазон")
  T.eq(b.normalize_finalmask({ enabled = true, length = "99999" }), nil)
  T.eq(b.normalize_finalmask({ enabled = true, delay = "abc" }), nil)
  T.eq(b.normalize_finalmask("строка"), nil)
  T.eq(b.normalize_finalmask(nil), { enabled = false })
  T.eq(b.normalize_finalmask({ enabled = "true" }), { enabled = false }, "только булево true")
  T.eq(assert(b.normalize_finalmask({ enabled = true, packets = "TLSHello" })).packets, "tlshello")
end)

T.test("транспорты попадают в streamSettings", function()
  local ws = build({ enabled = false }, "vless://" .. UUID .. "@example.com:443?type=ws&security=tls&sni=a.example&path=%2Fws&host=a.example")
  local ss = ws.outbounds[1].streamSettings
  T.eq(ss.network, "ws")
  T.eq(ss.security, "tls")
  T.eq(ss.wsSettings.path, "/ws")
  T.eq(ss.wsSettings.host, "a.example")
  T.eq(ss.tlsSettings.serverName, "a.example")
  local g = build({ enabled = false }, "vless://" .. UUID .. "@example.com:443?type=grpc&security=tls&sni=a.example&serviceName=svc")
  T.eq(g.outbounds[1].streamSettings.grpcSettings.serviceName, "svc")
  local x = build({ enabled = false }, "vless://" .. UUID .. "@example.com:443?type=xhttp&security=reality&sni=a.example&pbk=" .. PBK .. "&mode=stream-one")
  T.eq(x.outbounds[1].streamSettings.xhttpSettings.mode, "stream-one")
  T.eq(x.outbounds[1].streamSettings.realitySettings.publicKey, PBK)
end)

T.test("validate: журнал", function()
  local cfg = build({ enabled = false })
  cfg.log.access = "/opt/var/log/access.log"
  has_error(cfg, "log.access")
  cfg = build({ enabled = false })
  cfg.log.loglevel = "debug"
  has_error(cfg, "loglevel")
  cfg = build({ enabled = false })
  cfg.log.error = "/opt/var/log/xray.log"
  has_error(cfg, "log.error")
  cfg = build({ enabled = false })
  cfg.log.error = "/tmp/opt-xray.log"
  T.eq(errors_of(cfg), {})
  cfg = build({ enabled = false })
  cfg.log = nil
  has_error(cfg, '"log"')
end)

T.test("validate: вход socks-in", function()
  local cfg = build({ enabled = false })
  cfg.inbounds[1].port = 1081
  has_error(cfg, "1080")
  cfg = build({ enabled = false })
  cfg.inbounds[1].settings.udp = false
  has_error(cfg, "udp")
  cfg = build({ enabled = false })
  cfg.inbounds[1].listen = "0.0.0.0"
  has_error(cfg, "127.0.0.1")
  cfg = build({ enabled = false })
  cfg.inbounds[1].tag = "in"
  has_error(cfg, "socks%-in")
  cfg = build({ enabled = false })
  cfg.inbounds[#cfg.inbounds + 1] = json.obj("tag", "http-in", "listen", "0.0.0.0", "port", 8080, "protocol", "http")
  local e, w = errors_of(cfg)
  T.eq(e, {})
  T.any_match(w, "http%-in")
end)

T.test("validate: blocked и первое правило", function()
  local cfg = build({ enabled = false })
  table.remove(cfg.outbounds, 2)
  has_error(cfg, "blocked")
  cfg = build({ enabled = false })
  cfg.outbounds[1], cfg.outbounds[2] = cfg.outbounds[2], cfg.outbounds[1]
  has_error(cfg, "blocked")
  cfg = build({ enabled = false })
  table.remove(cfg.routing.rules[1].ip, 2)
  has_error(cfg, "169%.254")
  cfg = build({ enabled = false })
  cfg.routing.rules[1].domain = json.arr("example.com")
  has_error(cfg, "domain")
  cfg = build({ enabled = false })
  table.insert(cfg.routing.rules, 1, json.obj("type", "field", "network", "tcp,udp", "outboundTag", "proxy"))
  has_error(cfg, "routing")
end)

T.test("validate: geoip/geosite/ext запрещены везде", function()
  for _, v in ipairs({ "geoip:ru", "geosite:category-ads", "ext:custom.dat:tag" }) do
    local cfg = build({ enabled = false })
    cfg.routing.rules[#cfg.routing.rules + 1] = json.obj("type", "field", "domain", json.arr(v), "outboundTag", "proxy")
    has_error(cfg, "geo")
  end
end)

T.test("validate: некорректный finalmask", function()
  local cfg = build({ enabled = true })
  cfg.outbounds[1].streamSettings.finalmask.tcp[1].settings.length = "0"
  has_error(cfg, "length")
  cfg = build({ enabled = true })
  cfg.outbounds[1].streamSettings.finalmask.tcp[1].settings.length = nil
  has_error(cfg, "length")
  cfg = build({ enabled = true })
  cfg.outbounds[1].streamSettings.finalmask.tcp[1].settings.packets = "x-y"
  has_error(cfg, "packets")
end)

T.test("validate: не объект", function()
  local e = b.validate(json.array())
  T.ok(#e > 0)
  e = b.validate("строка")
  T.ok(#e > 0)
end)

T.test("summary без секретов", function()
  local s = b.summary(build({ enabled = true }))
  T.eq(s.address, "example.com")
  T.eq(s.port, 443)
  T.eq(s.uuid_masked, "1111…5555")
  T.eq(s.security, "reality")
  T.eq(s.sni, "www.example.org")
  T.eq(s.finalmask.enabled, true)
  local text = json.encode(s)
  T.nomatch(text, UUID, "в сводке полный UUID")
  T.nomatch(text, PBK, "в сводке ключ")
end)

T.test("custom_parts и finalmask_defaults", function()
  local cfg = build({ enabled = true, packets = "1-2", length = "30-40" })
  T.eq(b.custom_parts(cfg), {})
  local fm = b.finalmask_defaults(cfg)
  T.eq(fm.packets, "1-2")
  T.eq(fm.length, "30-40")
  cfg.outbounds[#cfg.outbounds + 1] = json.obj("tag", "direct", "protocol", "freedom")
  cfg.dns = json.obj("servers", json.arr("1.1.1.1"))
  local parts = b.custom_parts(cfg)
  T.any_match(parts, "dns")
  T.any_match(parts, "outbounds")
  T.eq(b.finalmask_defaults(nil), { enabled = true, packets = "tlshello", length = "10-20" })
end)

T.test("custom_parts: выход с сервером под любым тегом — не дополнительный", function()
  -- Конфиг с роутера: один сервер с тегом "nl-vless" и "blocked".
  local cfg = build({ enabled = true })
  cfg.outbounds[1].tag = "nl-vless"
  T.eq(b.custom_parts(cfg), {}, "ложное предупреждение о дополнительных выходах")
  -- Второй сервер — действительно дополнительный выход.
  cfg.outbounds[#cfg.outbounds + 1] = json.obj("tag", "de-vless", "protocol", "vless")
  T.any_match(b.custom_parts(cfg), "outbounds")
end)

T.test("find_proxy_outbound без тега proxy", function()
  local cfg = build({ enabled = false })
  cfg.outbounds[1].tag = "my-server"
  table.insert(cfg.outbounds, 1, json.obj("tag", "direct", "protocol", "freedom"))
  local ob = b.find_proxy_outbound(cfg)
  T.eq(ob.tag, "my-server")
end)

T.test("parse_range", function()
  T.eq(b.parse_range("10-20", 1, 100), "10-20")
  T.eq(b.parse_range(5, 1, 100), "5")
  T.eq(b.parse_range(" 7 ", 1, 100), "7")
  T.eq(b.parse_range("0", 1, 100), nil)
  T.eq(b.parse_range("1-200", 1, 100), nil)
  T.eq(b.parse_range(1.5, 1, 100), nil)
end)

T.done()
