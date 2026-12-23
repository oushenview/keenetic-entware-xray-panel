local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local C = require("clock")

require("i18n").set("ru")

T.test("заголовок Date", function()
  T.eq(C.parse_date("Thu, 01 Jan 1970 00:00:00 GMT"), 0)
  T.eq(C.parse_date("Wed, 23 Dec 2026 08:10:46 GMT"), 1798013446)
  T.eq(C.parse_date("Tue, 29 Feb 2028 23:59:59 GMT"), 1835481599)
  T.eq(C.parse_date("Wed, 01 Mar 2028 00:00:00 GMT"), 1835481600, "сразу после високосного дня")
  T.eq(C.parse_date("Sun, 31 Dec 2000 00:00:00 GMT"), 978220800)
  for _, s in ipairs({ "", "23 Dec 2026", "Wed, 23 Дек 2026 08:10:46 GMT", "Wed, 23 Dec 2026 25:10:46 GMT",
    "Wed, 00 Dec 2026 08:10:46 GMT", "Wed, 23 Dec 2026 08:10:46 MSK", "Wed, 23 Dec 2026 08:10:46 GMT; reboot" }) do
    T.eq(C.parse_date(s), nil, s)
  end
  T.eq(C.parse_date(nil), nil)
end)

T.test("несколько сайтов: один ошибившийся не мешает", function()
  T.eq(C.agree({}), nil)
  T.eq(C.agree({ 100 }), 100)
  T.eq(C.agree({ 5000, 1000000, 5001 }), 5001)
  T.eq(C.agree({ 5000, 3, 5001 }), 5000)
  T.eq(C.agree({ 1000000, 5000 }), 5000, "из двух — более раннее")
end)

-- Роутер без батарейки для часов: включился и думает, что сейчас clock секунд; настоящее время — real.
local function sim(net)
  local s = { asked = 0, sets = 0, checks = 0 }
  local w = { now = 0, time = net.clock, st = { done = 0, next_up = 0 }, events = {} }
  function w:synced() s.checks = s.checks + 1 return net.ntp(self.now) end
  function w:web_time()
    s.asked = s.asked + 1
    if not net.web(self.now) then return nil end
    return net.real + self.now + (net.wrong or 0)
  end
  function w:set(t)
    s.sets = s.sets + 1
    if net.denied then return false end
    self.time = t
    return true
  end
  function w:event(text) self.events[#self.events + 1] = text end
  function s.run(sec)
    for _ = 1, sec // 60 do
      w.now, w.time = w.now + 60, w.time + 60
      C.step(w)
    end
  end
  s.w = w
  function s.late() return net.real + w.now - w.time end
  return s
end
local DAY = 86400
local REAL = 1798000000
local function yes() return true end
local function no() return false end

T.test("сервер времени ответил сам — панель не вмешивается", function()
  local s = sim({ clock = REAL, real = REAL, ntp = yes, web = yes })
  s.run(DAY)
  T.eq({ s.asked, s.sets, #s.w.events, s.checks }, { 0, 0, 0, 1 }, "спросила роутер один раз")
end)

T.test("серверы времени молчат — время берётся с сайта, как только он ответит", function()
  local s = sim({ clock = REAL - 40 * DAY, real = REAL, ntp = no, web = function(t) return t >= 600 end })
  s.run(540)
  T.eq(s.sets, 0)
  s.run(120)
  T.eq({ s.sets, s.late() }, { 1, 0 })
  T.eq(s.w.events, { "часы роутера отставали на 40 дн: серверы времени не отвечают, время взято с сайта" })
  s.run(DAY)
  T.eq({ s.sets, #s.w.events }, { 1, 1 }, "часы верны — больше не трогать")
  T.ok(s.asked < 40, "и спрашивать раз в час")
end)

T.test("сервер времени ответил позже — проверки прекращаются", function()
  local s = sim({ clock = REAL - 3 * 3600, real = REAL, ntp = function(t) return t > 7200 end, web = yes })
  s.run(DAY)
  T.match(s.w.events[1], "на 3 ч:")
  T.eq({ s.sets, s.w.st.done }, { 1, 1 })
  T.ok(s.asked <= 3)
end)

T.test("назад часы не переводятся, малое расхождение не трогается", function()
  local s = sim({ clock = REAL + DAY, real = REAL, ntp = no, web = yes })
  s.run(DAY)
  T.eq({ s.sets, #s.w.events }, { 0, 0 }, "спешат")
  s = sim({ clock = REAL - 20, real = REAL, ntp = no, web = yes })
  s.run(DAY)
  T.eq(s.sets, 0, "отстают на 20 секунд")
end)

T.test("узнать о времени нельзя или ставить часы не разрешено", function()
  local s = sim({ clock = REAL - DAY, real = REAL, ntp = function() return nil end, web = yes })
  s.run(DAY)
  T.eq({ s.sets, s.asked }, { 0, 0 }, "KeeneticOS не сказала, сверено ли время, — не вмешиваться")
  s = sim({ clock = REAL - DAY, real = REAL, ntp = no, web = yes, denied = true })
  s.run(DAY)
  T.ok(s.sets <= 25, "не чаще раза в час")
  T.eq(#s.w.events, 0)
end)

T.done()
