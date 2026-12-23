local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local vless = require("vless")
local b = require("config_builder")
local conf_mod = require("conf")
local servers = require("servers")
local scout = require("scout")
local sub = require("sub")

local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

local function reality(host, name, sni, port)
  return ("vless://%s@%s:%d?type=tcp&security=reality&sni=%s&fp=chrome&pbk=%s&sid=6ba8&flow=xtls-rprx-vision#%s")
    :format(UUID, host, port or 443, sni or "www.example.org", PBK, name)
end

-- Список серверов из ссылок — как после load_list.
local function list_of(links)
  local out = {}
  for i, l in ipairs(links) do
    local p = assert(vless.parse(l))
    out[i] = servers.entry(p, l, servers.fnv(p.remark), p.remark)
  end
  return servers.mark(out)
end

local function names(list)
  local out = {}
  for i, s in ipairs(list) do out[i] = s.name end
  return out
end

T.test("быстрая проверка: по одному запросу на точку входа, сначала — все адреса", function()
  local list = list_of({
    reality("203.0.113.1", "a1", "one.example"), reality("203.0.113.1", "a2", "two.example"),
    reality("203.0.113.1", "a3", "one.example"), reality("203.0.113.2", "b1", "one.example"),
    reality("2001:db8::1", "v6", "six.example"):gsub("@2001:db8::1:", "@[2001:db8::1]:"),
    ("vless://%s@192.168.1.5:8080?type=tcp&security=none#lan"):format(UUID),
  })
  local text, ids = scout.quick_config(list, 6)
  T.eq(ids, { "203.0.113.1|443|one.example", "203.0.113.2|443|one.example", "2001:db8::1|443|six.example",
    "192.168.1.5|8080|-", "203.0.113.1|443|two.example" })
  T.match(text, 'url = "https://one%.example:443/"')
  T.match(text, 'connect%-to = "one%.example:443:203%.0%.113%.1:443"')
  T.match(text, 'connect%-to = "six%.example:443:%[2001:db8::1%]:443"')
  T.match(text, 'url = "http://192%.168%.1%.5:8080/"', "без TLS — просто соединение")
  T.match(text, 'write%-out = "5 %%{time_connect} %%{time_appconnect}\\n"')
  T.nomatch(text, UUID, "ключей в настройках curl нет")
  local _, few = scout.quick_config(list, 6, 3)
  T.eq(#few, 3, "лимит")

  -- Адрес или SNI с лишними символами в настройки curl не попадает.
  local bad = { address = 'a"b\nurl = "http://x', port = 443, security = "reality", sni = "s.example" }
  local _, none = scout.quick_config({ bad }, 6)
  T.eq(#none, 0)
  text = scout.quick_config({ { address = "a.example", port = 443, security = "tls", sni = 'x"\nproxy = "y' } }, 6)
  T.match(text, 'url = "https://a%.example:443/"', "вместо негодного SNI — адрес")
  T.nomatch(text, "proxy")
end)

T.test("быстрая проверка: разбор ответа curl", function()
  local ids = { "a|443|x", "a|443|y", "b|443|x", "c|80|-", "d|443|x" }
  local alive, n = scout.parse_quick("1 0.010000 0.000000\n2 0.010000 0.050000\n3 0,010000 0,040000\n4 0.010000 0.000000\nмусор\n9 1.0 1.0\n", ids)
  T.eq(n, 3)
  T.eq(alive["a|443|x"], false, "TCP есть, а TLS оборвался — не отвечает")
  T.eq(alive["a|443|y"], true)
  T.eq(alive["a|443"], true, "адрес отвечает хотя бы по одной точке")
  T.eq(alive["b|443|x"], true, "запятая вместо точки")
  T.eq(alive["c|80|-"], true, "без TLS хватает соединения")
  T.eq(alive["d|443|x"], nil, "ответа нет — не проверен")
end)

T.test("порядок: ответившие, избранные, та же страна, Россия — последней", function()
  local list = list_of({
    reality("ru.example", "🇷🇺 RU"), reality("nl1.example", "🇳🇱 NL1"), reality("de1.example", "🇩🇪 DE1"),
    reality("de2.example", "🇩🇪 DE2"), reality("fi.example", "🇫🇮 FI"), reality("se.example", "🇸🇪 SE"),
  })
  local pool = { servers = list, current = list[3], cur_fp = list[3].fp }
  local prefs = { star = { [list[6].key] = true } }
  T.eq(names(scout.rank(pool, { prefs = prefs })), { "🇩🇪 DE1", "🇸🇪 SE", "🇩🇪 DE2", "🇳🇱 NL1", "🇫🇮 FI", "🇷🇺 RU" })
  local alive = {}
  for _, s in ipairs(list) do alive[scout.endpoint(s)] = s.name ~= "🇩🇪 DE1" and s.name ~= "🇸🇪 SE" end
  alive[scout.endpoint(list[5])] = nil
  T.eq(names(scout.rank(pool, { prefs = prefs, alive = alive })),
    { "🇩🇪 DE2", "🇳🇱 NL1", "🇷🇺 RU", "🇫🇮 FI", "🇩🇪 DE1", "🇸🇪 SE" }, "ответившие, непроверенные, молчащие")
  T.eq(names(scout.rank(pool, { prefs = prefs, tried = { [list[3].fp] = 2, [list[6].fp] = 1 } })),
    { "🇩🇪 DE2", "🇳🇱 NL1", "🇫🇮 FI", "🇷🇺 RU", "🇸🇪 SE", "🇩🇪 DE1" }, "не заработавшие раньше — позже")
end)

T.test("порядок: сначала разные адреса, а не один и тот же подряд", function()
  local list = list_of({
    reality("one.example", "A1", "a"), reality("one.example", "A2", "b"), reality("one.example", "A3", "c"),
    reality("two.example", "B1", "a"), reality("three.example", "C1", "a"),
  })
  local pool = { servers = list }
  T.eq(names(scout.rank(pool, { prefs = { star = {} } })), { "A1", "B1", "C1", "A2", "A3" })
end)

T.test("свободные порты", function()
  local dir = T.tmpdir()
  local c = { PROC_DIR = dir }
  T.eq(scout.free_ports(c, 2), { 21700, 21701 }, "нет /proc/net/tcp — первые")
  T.write(dir .. "/net/tcp", "  sl  local_address rem_address   st\n   0: 0100007F:54C4 00000000:0000 0A 0\n")
  T.write(dir .. "/net/tcp6", "  sl  local_address\n   0: 00000000000000000000000001000000:54C6 0:0 0A\n")
  T.eq(scout.free_ports(c, 3), { 21701, 21703, 21704 })
end)

T.test("временный Xray: вход и выход на каждый вариант", function()
  local dir = T.tmpdir()
  local c = conf_mod.load(dir .. "/nope.conf")
  c.RUN_DIR, c.PROC_DIR = dir, dir
  local xh = ("vless://%s@x.example:443?type=xhttp&security=tls&sni=x.example&path=%%2Fp#XH"):format(UUID)
  local list = list_of({ reality("a.example", "A"), xh, reality("b.example", "B") })
  local cur = assert(json.decode(json.encode(b.build(assert(vless.parse(list[3].link)), { enabled = false }))))
  local pool = { servers = list, current = list[3], cur_fp = list[3].fp }
  local text, group = scout.scout_config(c, { list[3], list[1], list[2] }, pool, cur)
  local function v(on, port) return { on = on, port = port } end
  T.eq(group[1].variants, { v(false, 21700), v(true, 21701) }, "у текущего первым — то, что сейчас в конфиге")
  T.eq(group[2].variants, { v(true, 21702), v(false, 21703) })
  T.eq(group[3].variants, { v(false, 21704) }, "XHTTP — только без фрагментации")
  local cfg = assert(json.decode(text))
  T.eq(#cfg.inbounds, 5)
  T.eq(#cfg.outbounds, 5)
  for i, inb in ipairs(cfg.inbounds) do
    T.eq(inb.listen, "127.0.0.1", "снаружи не доступен")
    T.eq(cfg.routing.rules[i].inboundTag, { inb.tag })
    T.eq(cfg.routing.rules[i].outboundTag, cfg.outbounds[i].tag)
  end
  T.eq(cfg.outbounds[1].settings.address, "b.example")
  T.eq(cfg.log.access, "none")
  T.no(json.encode(cfg.outbounds[1]):find("fragment", 1, true))
  T.ok(json.encode(cfg.outbounds[2]):find("fragment", 1, true))
  T.eq(scout.scout_config(c, { { link = "vless://broken" } }, pool, cur), nil, "проверять нечего")
end)

T.test("проверка на объём: настройки и ответ curl", function()
  local text = scout.probe_config({ 21700, 21701 }, 'https://a.example/f"\n-x', 12, "0-65535")
  T.match(text, 'url = "https://a%.example/f%-x"\n', "кавычки и переводы строк убраны")
  T.match(text, 'proxy = "socks5h://127%.0%.0%.1:21701"')
  T.match(text, 'range = "0%-65535"')
  T.nomatch(scout.probe_config({ 21700 }, "https://a.example/", 12), "range")
  T.eq(scout.parse_probe("21700 206 65536 0\n21701 206 17000 28\n21702 000 0 97\n21703 206 50000 28\n21704 204 0 0\n21705 200 1000.0 \n"),
    { [21700] = "full", [21701] = "part", [21703] = "full", [21704] = "full", [21705] = "part" })
  T.eq(scout.parse_probe(nil), {})
end)

T.test("поиск: группы, частичные серверы и обновлённая подписка", function()
  local dir = T.tmpdir()
  local c = conf_mod.load(dir .. "/nope.conf")
  c.RUN_DIR, c.PROC_DIR, c.SUB_FILE, c.XRAY_CONFIG = dir, dir .. "/proc", dir .. "/subscription.json", dir .. "/config.json"
  c.CURL_BIN = dir .. "/curl"
  -- Вместо curl: быстрой проверке — все отвечают; на объём — ответ из файла answer.
  T.write(c.CURL_BIN, '#!/bin/sh\nfor a; do f=$a; done\nif grep -q "^head" "$f"; then\n'
    .. '    sed -n \'s/^write-out = "\\([0-9]*\\) .*/\\1 0.01 0.02/p\' "$f"\nelse\n'
    .. '    sed -n \'s/^write-out = "\\([0-9]*\\) .*/\\1/p\' "$f" | while read -r p; do\n'
    .. '        grep "^$p " "' .. dir .. '/answer"\n    done\nfi\n')
  os.execute("chmod 755 " .. c.CURL_BIN)
  local function save(links)
    local parsed = assert(sub.parse_body(table.concat(links, "\n")))
    local arr = json.array()
    for i, s in ipairs(parsed.servers) do arr[i] = s end
    assert(sub.save(c, json.obj("url", "https://sub.example.net/x", "updated", 1, "servers", arr)))
    return arr
  end
  local links = {}
  for i = 1, 10 do links[i] = reality("s" .. i .. ".example", "S" .. i) end
  local arr = save(links)
  T.write(c.XRAY_CONFIG, (assert(sub.build_config(c, arr[1], nil))))
  T.match(scout.start(c, "t1"), "Серверов для выбора: 10. Отвечают адреса: 10 из 10")
  T.write(dir .. "/answer", "")
  local port, line = scout.group(c, "t1")
  T.eq(port, 21700)
  T.match(line, "^«S1», «S2», .*«S8»$")
  local st = assert(json.decode(T.read(dir .. "/xray-panel-scout.t1.state")))
  T.eq(#st.group, scout.GROUP)
  -- Никто не ответил.
  local found, note = scout.probe(c, "t1")
  T.eq(#found, 0)
  T.match(note, "Ни один")
  -- Во второй группе один сервер замирает, у другого работает вариант без фрагментации.
  T.match(select(2, scout.group(c, "t1")), "^«S9», «S10»$")
  T.write(dir .. "/answer", "21700 206 15000 28\n")
  found, note = scout.probe(c, "t1")
  T.eq(#found, 0)
  T.match(note, "замирает.*«S9»")
  T.eq(scout.group(c, "t1"), nil, "серверы кончились")
  local part = scout.partial(c, "t1")
  T.eq(#part, 1)
  T.match(part[1], "^1\t%x+\ton\t%-\tpart\tS9$")
  T.eq(assert(json.decode(T.read(dir .. "/xray-panel-candidate.t1-1.json"))).outbounds[1].settings.address, "s9.example")

  -- Подписка обновилась посреди поиска: пробуются только новые серверы.
  T.eq(scout.start(c, "t1", "fresh"), nil, "новых нет")
  links[#links + 1] = reality("new.example", "New")
  save(links)
  T.match(scout.start(c, "t1", "fresh"), "Серверов для выбора: 1%.")
  T.eq(select(2, scout.group(c, "t1")), "«New»")
  T.write(dir .. "/answer", "21701 206 65536 0\n")
  found = scout.probe(c, "t1")
  T.eq(#found, 1)
  T.match(found[1], "^1\t%x+\toff\t%-\tfull\tNew$", "сработал вариант без фрагментации")
  T.eq(#scout.partial(c, "t1"), 1, "частичные из первой части поиска не забыты")

  -- Следующий поиск: первая группа — лучшие, дальше — те, что ещё не пробовались.
  T.ok(scout.start(c, "t2"))
  T.match(select(2, scout.group(c, "t2")), "^«S1»")
  T.match(select(2, scout.group(c, "t2")), "^«New»", "прочие уже не заработали")
  -- Временный Xray не запустился: кандидаты без проверки.
  local raw = scout.unchecked(c, "t2")
  T.eq(#raw, 3)
  T.match(raw[1], "^1\t%x+\ton\t%-\tnew\tNew$")
  T.ok(scout.any(c, "t3"), "серверы отвечают — интернет есть")
end)

T.done()
