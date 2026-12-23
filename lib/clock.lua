-- clock.lua — часы роутера после отключения питания.
--
-- Батарейки для часов у роутера нет: после включения он не знает даты, пока не ответит сервер
-- времени (NTP). Бывает, что они не отвечают вовсе — например, оператор пропускает не всё. Тогда
-- любой сертификат кажется недействительным: не обновляется подписка, не соединяются
-- VPN-серверы с обычным TLS, а некоторые серверы REALITY не пускают тех, у кого часы неверны. Но
-- время сообщает в ответе (заголовок Date) почти любой сайт — напрямую или через VPN.
--
-- Правила: только если сама KeeneticOS говорит, что время не сверено; только вперёд — отставшие
-- часы бывают после каждого отключения питания, а спешащие значат, что ошибся сайт; настройки
-- KeeneticOS не меняются, и когда сервер времени ответит, она поправит часы сама.
--
-- Решает M.step — без обращений к системе («мир» — M.world, в тестах поддельный). Запускает его
-- bin/uplink.lua вместе с проверкой связи роутера, раз в UPLINK_INTERVAL секунд.

local util = require("util")
local ndm = require("ndm")
local sysinfo = require("sysinfo")
local L = require("i18n").L

local M = {}

-- Сколько секунд после включения ждать, что роутер узнает время сам.
M.WAIT = 120
-- Отставание, которое не страшно (секунд): поправлять незачем.
M.SLACK = 30
-- Время не сверено, но часы верны (их поправили мы или пользователь): когда проверить снова.
M.AGAIN = 3600
-- По http, а не https: при неверных часах сертификат сайта не пройдёт проверку.
M.DIRECT_URLS = { "http://vk.com/", "http://dzen.ru/", "http://mail.ru/" }
M.VPN_URLS = { "http://www.gstatic.com/generate_204", "http://cp.cloudflare.com/" }

local MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }

--- «Wed, 23 Dec 2026 08:10:46 GMT» → секунды с 1970 года; nil — это не время.
function M.parse_date(s)
  local d, mon, y, h, mi, sec = tostring(s):match("^%a%a%a, (%d%d) (%a%a%a) (%d%d%d%d) (%d%d):(%d%d):(%d%d) GMT$")
  local m = mon and MONTHS[mon]
  if not m then return nil end
  d, y, h, mi, sec = tonumber(d), tonumber(y), tonumber(h), tonumber(mi), tonumber(sec)
  if d < 1 or d > 31 or h > 23 or mi > 59 or sec > 60 then return nil end
  -- Дней с 1970 года: счёт лет — с марта, чтобы високосный день был последним.
  local yy = m <= 2 and y - 1 or y
  local era = yy // 400
  local yoe = yy - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  local days = era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
  return days * 86400 + h * 3600 + mi * 60 + sec
end

--- Время по ответам нескольких сайтов: среднее по порядку, чтобы один ошибившийся не помешал;
--- из двух — более раннее: часы переводятся только вперёд.
function M.agree(dates)
  table.sort(dates)
  return dates[(#dates + 1) // 2]
end

local function span(sec)
  if sec < 7200 then return L("%d мин", "%d min"):format(math.max(1, (sec + 30) // 60)) end
  if sec < 172800 then return L("%d ч", "%d h"):format((sec + 1800) // 3600) end
  return L("%d дн", "%d days"):format((sec + 43200) // 86400)
end

--- Один круг. w: now — секунд с включения роутера, time — часы, st — { done, next_up },
--- synced() — сверено ли время (nil — не узнать), web_time() — время сайтов или nil,
--- set(t) — поставить часы, event(текст).
function M.step(w)
  local st = w.st
  if st.done == 1 or w.now < M.WAIT or w.now < st.next_up then return end
  local synced = w:synced()
  if synced then
    st.done = 1
    return
  end
  if synced == nil then
    st.next_up = w.now + M.AGAIN
    return
  end
  local t = w:web_time()
  if not t then return end -- никто не ответил: спросить на следующем круге
  local late = t - w.time
  if late > M.SLACK then
    if not w:set(t) then
      st.next_up = w.now + M.AGAIN
      return
    end
    w:event((L("часы роутера отставали на %s: серверы времени не отвечают, время взято с сайта",
      "router clock: it was %s behind; the time servers do not respond, so the time was taken from a website")):format(span(late)))
  end
  st.next_up = w.now + M.AGAIN
end

---------------------------------------------------------------------------
-- Настоящий мир
---------------------------------------------------------------------------

local W = {}
W.__index = W

function W:synced()
  local r = ndm.show(self.conf, { "ntp status" })
  local s = r and r["ntp status"]
  s = type(s) == "table" and (type(s.status) == "table" and s.status or s) or {}
  if s.synchronized == "yes" then return true end
  if s.synchronized == "no" then return false end
  return nil
end

local function ask(conf, urls, ...)
  local args = { conf.CURL_BIN, "-s", "-m", "8", "-Z", "-w", "%header{date}\\n", ... }
  for _, url in ipairs(urls) do
    args[#args + 1] = "-o"
    args[#args + 1] = "/dev/null"
    args[#args + 1] = url
  end
  local dates = {}
  for line in (util.capture(args)):gmatch("[^\r\n]+") do dates[#dates + 1] = M.parse_date(line) end
  return M.agree(dates)
end

function W:web_time()
  local c = self.conf
  return ask(c, M.DIRECT_URLS, "--noproxy", "*") or ask(c, M.VPN_URLS, "--socks5-hostname", c.SOCKS_HOST .. ":" .. c.SOCKS_PORT)
end

function W:set(t)
  return (util.run({ self.conf.DATE_BIN, "-s", "@" .. t }))
end

function W:event(text)
  self.events[#self.events + 1] = text
end

--- Один круг для сторожа: события для его журнала. Время сверено — больше ничего не делает до
--- перезагрузки (состояние — в оперативной памяти).
function M.tick(conf)
  local path = conf.RUN_DIR .. "/xray-panel-clock.state"
  local text = util.read_file(path, 256) or ""
  local function num(k) return math.tointeger(tonumber(text:match(k .. "=(%d+)"))) or 0 end
  local w = setmetatable({
    conf = conf,
    now = math.floor(sysinfo.uptime_seconds(conf.PROC_DIR) or 0),
    time = os.time(),
    st = { done = num("done"), next_up = num("next_up") },
    events = {},
  }, W)
  M.step(w)
  local new = ("done=%d\nnext_up=%d\n"):format(w.st.done, w.st.next_up)
  if new ~= text then util.write_file_atomic(path, new) end
  return w.events
end

return M
