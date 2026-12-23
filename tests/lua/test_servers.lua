local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local conf_mod = require("conf")
local sub = require("sub")
local servers = require("servers")

local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

local function link(host, name)
  return ("vless://%s@%s:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=%s&sid=6ba8"
    .. "&flow=xtls-rprx-vision#%s"):format(UUID, host, PBK, name)
end

local function mkconf()
  local d = T.tmpdir()
  local c = conf_mod.load(d .. "/nope.conf")
  c.SUB_FILE = d .. "/subscription.json"
  c.RUN_DIR = d
  return c, d
end

T.test("страна — по флагу в названии", function()
  T.eq(servers.country("🇩🇪 Германия"), "DE")
  T.eq(servers.country("LTE Авто - 🇷🇺 Россия"), "RU")
  T.eq(servers.country("🇺🇸🇬🇧"), "US", "первый из двух")
  T.eq(servers.country("Germany"), nil)
  T.eq(servers.country("⚡ Быстрый"), nil)
  T.eq(servers.country(""), nil)
  T.eq(servers.country(nil), nil)
end)

T.test("заголовки разделов: только повторы настоящих серверов", function()
  local function mark(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = { name = v[1], fp = v[2] } end
    servers.mark(out)
    local h = {}
    for i, s in ipairs(out) do h[i] = s.heading == true end
    return h
  end
  T.eq(mark({ { "⬇️ LTE ⬇️", "a" }, { "🇩🇪 Германия", "a" }, { "Финляндия", "b" }, { "⚠️ Если не работает ⚠️", "b" } }),
    { true, false, false, true })
  T.eq(mark({ { "⬇️ Сервер", "x" }, { "Другой", "a" } }), { false, false }, "такого сервера больше нет — это сервер")
  T.eq(mark({ { "🇳🇱 Амстердам ⬇", "a" }, { "Ещё раз", "a" } }), { false, false }, "с флагом — это сервер")
  T.eq(mark({ { "ЯЯ", "a" }, { "Анна", "a" }, { "A-A", "a" }, { "⚡", "a" }, { "Ещё", "a" } }),
    { false, false, false, false, false }, "буквы и одинокий значок — не обрамление")
  T.eq(mark({ { "👇 Для дома", "a" }, { "Дом", "a" } }), { true, false })
  T.eq(mark({ { "\255\254", "a" }, { "Дом", "a" } }), { false, false }, "название не в UTF-8 не мешает")
  -- Так у настоящего провайдера: тот же доступ, но с другим SNI — отпечатки разные.
  local list = {}
  for i, v in ipairs({ { "⬇️ Быстрые ⬇️", "a.example", "one" }, { "🇩🇪 Германия", "a.example", "two" },
    { "⬇️ Одинокий ⬇️", "b.example", "one" } }) do
    list[i] = { name = v[1], fp = tostring(i), link = ("vless://%s@%s:443?type=tcp&sni=%s#x"):format(UUID, v[2], v[3]) }
  end
  servers.mark(list)
  T.eq(list[1].heading, true)
  T.eq(list[2].heading, nil)
  T.eq(list[3].heading, nil, "другого сервера с этим адресом нет")
end)

T.test("ключи серверов", function()
  T.ok(servers.valid_key("0a0b0c0d"))
  T.ok(servers.valid_key("0a0b0c0d-12"))
  T.ok(servers.valid_key("own-0a0b0c0d"))
  for _, k in ipairs({ "own-", "own-xyz", "own-0a0b0c0d-2", "0a0b0c0d-1234", "../0a0b0c0d", "0a0b0c0d\n", "" }) do
    T.no(servers.valid_key(k), "должен быть отклонён: " .. k)
  end
  T.no(servers.valid_key(nil))
  T.ok(servers.is_own("own-0a0b0c0d"))
  T.no(servers.is_own("0a0b0c0d"))
  T.no(servers.is_own(nil))
end)

T.test("свои серверы: добавить, повторы, ошибки, удалить", function()
  local c, dir = mkconf()
  local file = dir .. "/servers.json"
  T.no(servers.own_exists(c))
  T.eq(#servers.own_load(c), 0)
  local none, err = servers.own_add(c, "  \n ", sub.clean_text)
  T.eq(none, nil)
  T.match(err, "Вставьте")

  local r = assert(servers.own_add(c, link("a.example.com", "Home%20A") .. "\r\n\n" .. link("b.example.com", "") .. "\n"
    .. link("a.example.com", "Other%20name") .. "\ntrojan://x@y:1\nпросто текст", sub.clean_text))
  T.eq(r.added, { "Home A", "b.example.com" }, "без названия — адрес")
  T.eq(r.known, 1, "тот же сервер под другим названием")
  T.eq(#r.invalid, 2)
  T.match(r.invalid[1], "^строка 4: ")
  T.match(r.invalid[2], "^строка 5: ")
  T.ok(servers.own_exists(c))

  local list = servers.own_load(c)
  T.eq(#list, 2)
  T.match(list[1].key, "^own%-%x%x%x%x%x%x%x%x$")
  T.eq(list[1].key, "own-" .. list[1].fp)
  T.eq(list[1].link, link("a.example.com", "Home%20A"), "ссылка хранится как есть")
  T.eq(#servers.own_add(c, link("a.example.com", "x"), sub.clean_text).added, 0)

  T.eq(servers.own_remove(c, "own-00000000"), nil)
  T.eq(servers.own_remove(c, list[1].key), "Home A")
  T.eq(#servers.own_load(c), 1)
  T.eq(servers.own_remove(c, list[2].key), "b.example.com")
  T.no(servers.own_exists(c), "последний удалён — файла нет")
  T.eq(T.read(file), nil)
end)

T.test("свои серверы: лимит и повреждённый файл", function()
  local c, dir = mkconf()
  local lines = {}
  for i = 1, servers.MAX_OWN + 1 do lines[i] = link("s" .. i .. ".example.com", "S" .. i) end
  local none, err = servers.own_add(c, table.concat(lines, "\n"), sub.clean_text)
  T.eq(none, nil)
  T.match(err, "не больше 50")
  T.no(servers.own_exists(c), "не поместились — не добавлен ни один")

  T.write(dir .. "/servers.json", "{broken")
  local list, lerr = servers.own_load(c)
  T.eq(#list, 0)
  T.match(lerr, "повреждён")
  local d, derr = sub.load_list(c)
  T.eq(d, nil)
  T.match(derr, "повреждён", "причина доходит до интерфейса")
  -- Запись без ссылки или с чужим ключом пропускается.
  T.write(dir .. "/servers.json", json.encode(json.obj("servers", json.arr(
    json.obj("key", "own-0a0b0c0d", "name", "x"), json.obj("key", "0a0b0c0d", "name", "x", "link", "l", "fp", "f", "address", "a"),
    json.obj("key", "own-0a0b0c0e", "name", "ok", "link", "l", "fp", "f", "address", "a")))))
  list = servers.own_load(c)
  T.eq(#list, 1)
  T.eq(list[1].name, "ok")
end)

T.done()
