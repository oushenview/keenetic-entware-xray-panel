-- Возврат с запасного сервера на выбранный: когда пора (lib/back.lua), запись о выбранном
-- сервере (lib/sub.lua) и на какие серверы переходить (lib/scout.lua).
local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local vless = require("vless")
local b = require("config_builder")
local conf_mod = require("conf")
local servers = require("servers")
local sub = require("sub")
local scout = require("scout")
local back = require("back")

local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

local function link(host, name, net)
  return ("vless://%s@%s:443?type=%s&security=reality&sni=www.example.org&fp=chrome&pbk=%s&sid=6ba8%s#%s"):format(
    UUID, host, net or "tcp", PBK, net == "xhttp" and "&path=%2Fx" or "&flow=xtls-rprx-vision", name)
end

local dir = T.tmpdir()
local conf = conf_mod.load("/nonexistent")
for k, v in pairs({ SUB_FILE = dir .. "/subscription.json", RUN_DIR = dir, XRAY_CONFIG = dir .. "/config.json",
  PROC_DIR = dir, CURL_BIN = dir .. "/curl", XRAY_BIN = dir .. "/xray" }) do conf[k] = v end
local MAIN = dir .. "/subscription.main"

local function clean()
  for _, f in ipairs({ "subscription.main", "subscription.active", "subscription.prefs", "xray-panel-return.state", "config.json" }) do
    os.remove(dir .. "/" .. f)
  end
end

local function uptime(sec) T.write(dir .. "/uptime", ("%d.50 100.00\n"):format(sec)) end

-- Подписка из списка { адрес, название, транспорт }; возвращает серверы.
local function save(list)
  local arr = json.array()
  for i, x in ipairs(list) do
    local l = link(x[1], x[2], x[3])
    arr[i] = servers.entry(assert(vless.parse(l)), l, servers.fnv(x[2]), x[2])
  end
  assert(sub.save(conf, json.obj("version", 1, "url", "https://sub.example.org/x", "updated", 1, "servers", arr)))
  return sub.load_list(conf).servers
end

--- Рабочий конфиг — сервер s; fragment и cfg — как у sub.build_config.
local function use(s, fragment, cfg)
  local text, fp = assert(sub.build_config(conf, s, cfg, fragment))
  T.write(conf.XRAY_CONFIG, text)
  assert(sub.save_active(conf, s.key, fp, s.name))
  return json.decode(text)
end

local function state(t)
  local st = back.load({ RUN_DIR = "/nonexistent" })
  for k, v in pairs(t or {}) do st[k] = v end
  return st
end

--- Прогнать проверки раз в 5 минут с from до to; up(t) — отвечает ли выбранный сервер.
--- Возвращает время, когда пора возвращаться, или nil.
local function run(st, since, from, to, up, others)
  for t = from, to, back.EVERY do
    if back.step(st, t, since, function() return up(t) end, others) then return t end
  end
  return nil
end

T.test("пора ли: сервер отвечает 10 минут подряд", function()
  local st = state()
  T.eq(run(st, 1, 1000, 4000, function() return false end), nil, "не отвечает")
  T.eq(st.tries, 0)
  T.eq(run(st, 1, 4300, 9000, function() return true end), 4900, "отвечает с 4300 — пора в 4900")
  T.eq(st.tries, 1)
  st = state()
  -- Каждая третья проверка неудачная: 10 минут подряд не набирается.
  T.eq(run(st, 1, 300, 30000, function(t) return t % 900 ~= 0 end), nil, "то появляется, то пропадает")
end)

T.test("пора ли: после неудачных попыток — всё реже, но не реже раза в 6 часов", function()
  local st, t, pauses = state(), 300, {}
  for i = 1, 9 do
    local at = assert(run(st, 1, t, t + 200000, function() return true end))
    pauses[i] = at - t
    t = at + 300
  end
  T.eq(pauses, { 600, 1200, 2400, 4800, 9600, 19200, 21600, 21600, 21600 })
  T.eq(st.tries, 9)
end)

T.test("пора ли: сервер пропадает вскоре после возврата — ждать дольше, до суток", function()
  local st, t, waits = state(), 1000, {}
  for i = 1, 7 do
    local at = assert(run(st, i, t, t + 400000, function() return true end))
    waits[i] = at - t
    st.returned_up = at
    -- Проработал час и снова пропал: запись о выбранном сервере — новая.
    t = at + 3600
  end
  T.eq(waits, { 600, 2400, 9600, 38400, 76800, 86400, 86400 })
  -- Проработал больше суток — снова ждать 10 минут.
  T.eq(run(st, 100, st.returned_up + back.SETTLED + 300, st.returned_up + back.SETTLED + 90000, function() return true end),
    st.returned_up + back.SETTLED + 900)
end)

T.test("пора ли: выбранный молчит, но есть кто-то лучше запасного", function()
  local st, asked = state(), {}
  local at = run(st, 1, 300, 20000, function() return false end, function()
    asked[#asked + 1] = st.up
    return #asked >= 3
  end)
  T.eq(asked, { 300, 2100, 3900 }, "остальные проверяются раз в полчаса")
  T.eq(at, 4500, "отвечают 10 минут — пора")
  st = state()
  local n = 0
  run(st, 1, 300, 6000, function() return true end, function() n = n + 1 return true end)
  T.eq(n, 0, "выбранный отвечает — остальные не нужны")
end)

T.test("состояние: запись и чтение, мусор не мешает", function()
  clean()
  local st = state({ since = 1798000000, up = 5, hold = 600, good_n = 2 })
  assert(back.save(conf, st))
  T.eq(back.load(conf), st)
  T.write(dir .. "/xray-panel-return.state", "hold=abc\nzzz=5\nup=7\n")
  T.eq(back.load(conf), state({ up = 7 }))
end)

T.test("запись о выбранном сервере: уход на запасной, ещё один запасной, возврат", function()
  clean()
  uptime(5000)
  local s = save({ { "a.example", "🇫🇮 A" }, { "b.example", "🇩🇪 B" }, { "c.example", "🇷🇺 C" } })
  local cfg = use(s[1], true)
  local d = sub.load_list(conf)
  T.eq(sub.note_switch(conf, d, s[1], cfg, 100), false)
  T.eq(sub.load_main(conf), nil, "сервер тот же (сменилась только фрагментация)")
  T.eq(sub.note_switch(conf, d, s[2], nil, 100), false)
  T.eq(sub.load_main(conf), nil, "конфиг не менялся")

  back.note(conf, d, s[2], cfg)
  local r = assert(sub.load_main(conf))
  T.eq({ r.key, r.fp, r.name }, { s[1].key, s[1].fp, "🇫🇮 A" })
  T.eq(r.mask, { enabled = true, packets = "tlshello", length = "10-20" })
  local since = r.since
  local spare = use(s[2])
  back.note(conf, d, s[3], spare)
  T.eq(sub.load_main(conf).key, s[1].key, "запасной сменился — выбранный прежний")
  T.eq(sub.load_main(conf).since, since)
  T.eq(back.load(conf).returned_up, 0)

  local v = back.view(conf, d, s[2].fp)
  T.eq({ v.key, v.name, v.since, v.fragment, v.alive, v.wait }, { s[1].key, "🇫🇮 A", since, true, nil, nil })
  T.eq(back.view(conf, d, s[1].fp), nil, "туннель и так на нём")

  back.note(conf, d, s[1], spare)
  T.eq(sub.load_main(conf), nil, "вернулись — запись не нужна")
  T.eq(back.load(conf).returned_up, 5000, "время возврата запомнено")
  T.eq(back.view(conf, d, s[1].fp), nil)
end)

T.test("запись о выбранном сервере: название берётся то, под которым его выбрали", function()
  clean()
  -- Один сервер под двумя названиями и сервер, которого в списке нет.
  local s = save({ { "a.example", "Первый" }, { "a.example", "Второй" }, { "b.example", "B" } })
  local cfg = use(s[2])
  sub.note_switch(conf, sub.load_list(conf), s[3], cfg, 1)
  T.eq(sub.load_main(conf).name, "Второй")
  clean()
  T.write(dir .. "/subscription.active", "")
  sub.note_switch(conf, sub.load_list(conf), s[3], cfg, 1)
  T.eq(sub.load_main(conf).name, "Первый", "записи о применении нет — первый подходящий")
  clean()
  local alien = json.decode((sub.build_config(conf, { link = link("z.example", "Z") }, nil)))
  sub.note_switch(conf, sub.load_list(conf), s[3], alien, 1)
  T.eq(sub.load_main(conf), nil, "был сервер не из списка — возвращаться некуда")
  T.write(MAIN, "key=../x\nfp=zz\n")
  T.eq(sub.load_main(conf), nil, "испорченный файл")
end)

T.test("выбранный сервер в списке: переименован, исчез", function()
  clean()
  local s = save({ { "a.example", "A" }, { "b.example", "B" } })
  local cfg = use(s[1])
  sub.note_switch(conf, sub.load_list(conf), s[2], cfg, 7)
  use(s[2])
  s = save({ { "a.example", "A (новое имя)" }, { "b.example", "B" } })
  local d = sub.load_list(conf)
  T.eq(sub.main_server(conf, d).name, "A (новое имя)", "найден по отпечатку")
  T.eq(back.view(conf, d, s[2].fp).name, "A (новое имя)")
  s = save({ { "b.example", "B" }, { "c.example", "C" } })
  d = sub.load_list(conf)
  local v = back.view(conf, d, s[1].fp)
  T.eq({ v.key, v.name }, { nil, "A" }, "исчез — название из записи")
  local pool = assert(sub.failover_pool(conf, d, sub.current_config(conf)))
  T.eq({ pool.main, pool.spare }, { nil, true })
end)

T.test("на что перейти: выбранный, а с российского запасного — и другие", function()
  clean()
  local s = save({ { "ru.example", "🇷🇺 Запасной" }, { "ru2.example", "🇷🇺 Второй" }, { "de.example", "🇩🇪 D" },
    { "fi.example", "🇫🇮 F" }, { "a.example", "🇫🇮 A" }, { "nl.example", "🇳🇱 N" } })
  local by = {}
  for _, x in ipairs(s) do by[x.name:match("%S+$")] = x end
  local prefs = { star = { [by.N.key] = true }, exclude = {} }
  local function names(list)
    local out = {}
    for i, x in ipairs(list) do out[i] = x.name:match("%S+$") end
    return table.concat(out, " ")
  end
  local function better(from, to, p, others)
    clean()
    local d = sub.load_list(conf)
    if from then sub.note_switch(conf, d, by[to], use(by[from]), 1) end
    use(by[to])
    local pool = assert(sub.failover_pool(conf, d, sub.current_config(conf), p or prefs))
    return names((scout.better(pool, scout.rank(pool, { prefs = p or prefs }), others))),
      names(scout.rank(pool, { prefs = p or prefs }))
  end
  local list, order = better("A", "Запасной")
  T.eq(list, "A N F D", "выбранный, избранный, та же страна, остальные; российских нет")
  T.eq(order, "A Запасной N F D Второй", "порядок поиска: российские — последними")
  T.eq((better("A", "Запасной", nil, false)), "A", "только выбранный")
  T.eq((better("A", "D")), "A", "запасной не российский — только выбранный")
  T.eq((better("Второй", "Запасной")), "Второй", "российский выбрал сам пользователь")
  T.eq((better(nil, "Запасной")), "", "это не запасной — возвращаться некуда")
  local off = { star = {}, exclude = { [by.A.key] = true } }
  T.eq((better("A", "D", off)), "", "снят «автовыбор» — сама панель не возвращается")
  T.eq((better("A", "Запасной", off)), "D F N", "но с российского уходит на других")
  T.eq((better("A", "D", { star = {}, exclude = {}, only_star = true })), "A",
    "«только из избранных» — о запасных, возврату не мешает")
end)

T.test("возвращаются и настройки фрагментации", function()
  clean()
  local s = save({ { "a.example", "A" }, { "b.example", "B" }, { "x.example", "X", "xhttp" } })
  local own = json.decode((sub.build_config(conf, s[1], nil, true)))
  own.outbounds[1].streamSettings.finalmask.tcp[1].settings = json.obj("packets", "1-3", "length", "5-7", "delay", "10-20")
  T.write(conf.XRAY_CONFIG, json.encode(own))
  sub.note_switch(conf, sub.load_list(conf), s[3], own, 1)
  local mask = { enabled = true, packets = "1-3", length = "5-7", delay = "10-20" }
  T.eq(sub.load_main(conf).mask, mask)
  local spare = use(s[3])
  T.eq(b.extract_finalmask(spare).enabled, false, "у запасного (XHTTP) фрагментации нет")
  local function built(server, fragment)
    return b.extract_finalmask(json.decode((sub.build_config(conf, server, spare, fragment))))
  end
  T.eq(built(s[1], true), mask, "у выбранного — своя, а не рекомендуемая")
  T.eq(built(s[1]), mask)
  T.eq(built(s[1], false).enabled, false, "пользователь решил иначе")
  T.eq(built(s[2], true).packets, "tlshello", "на другие серверы она не переходит")

  -- Для XHTTP пользователь включил фрагментацию сам: первым пробуется этот вариант.
  clean()
  local x = json.decode((sub.build_config(conf, s[3], own, true)))
  sub.note_switch(conf, sub.load_list(conf), s[2], x, 1)
  local cfg = use(s[2])
  T.write(dir .. "/net/tcp", "")
  local pool = assert(sub.failover_pool(conf, sub.load_list(conf), cfg))
  local text, group = scout.scout_config(conf, { pool.main }, pool, cfg)
  T.eq({ group[1].variants[1].on, group[1].variants[2].on }, { true, false })
  T.eq(b.extract_finalmask({ outbounds = { json.decode(text).outbounds[1] } }).packets, "1-3")

  -- У выбранного сервера фрагментация была выключена.
  clean()
  sub.note_switch(conf, sub.load_list(conf), s[2], json.decode((sub.build_config(conf, s[1], nil, false))), 1)
  T.eq(sub.load_main(conf).mask, { enabled = false })
  T.eq(b.extract_finalmask(json.decode((sub.build_config(conf, s[1], own)))).enabled, false)
end)

T.test("проверка сторожа: решение, файл состояния, устаревшая запись", function()
  clean()
  local s = save({ { "a.example", "A" }, { "b.example", "B" } })
  -- curl отвечает «соединение есть», если существует файл alive.
  T.write(dir .. "/curl", "#!/bin/sh\n[ -e " .. dir .. "/alive ] && t=0.02 || t=0.00\necho \"1 0.01 $t\"\n")
  os.execute("chmod 755 " .. dir .. "/curl && rm -f " .. dir .. "/alive")
  uptime(1000)
  T.eq(back.check(conf), false, "записи нет")
  sub.note_switch(conf, sub.load_list(conf), s[2], use(s[1]), 50)
  use(s[2])
  T.eq(back.check(conf), false)
  local d = sub.load_list(conf)
  T.eq(back.view(conf, d, s[2].fp).alive, false)
  T.write(dir .. "/alive", "")
  uptime(1300)
  T.eq(back.check(conf), false)
  local v = back.view(conf, d, s[2].fp)
  T.eq({ v.alive, v.wait }, { true, 600 })
  uptime(1600)
  T.eq(back.check(conf), false)
  T.eq(back.view(conf, d, s[2].fp).wait, 300)
  uptime(1900)
  T.eq(back.check(conf), true, "пора")
  T.eq(back.view(conf, d, s[2].fp).wait, nil, "идёт попытка")
  -- Туннель вернул кто-то другой (сторож — прежний конфиг): запись устарела.
  use(s[1])
  T.eq(back.check(conf), false)
  T.eq(sub.load_main(conf), nil)
  back.forget(conf)
  T.eq(back.load(conf), state())
end)

os.execute("rm -rf " .. dir)
T.done()
