-- fetch.lua — скачивание файлов через curl: подписка (lib/sub.lua) и обновления
-- панели (lib/update.lua).
--
-- Сначала — через туннель, если Xray слушает SOCKS-порт: сайт может быть закрыт для
-- прямых подключений. Не вышло — напрямую: туннель мог перестать работать.

local util = require("util")
local sysinfo = require("sysinfo")
local L = require("i18n").L

local M = {}

local function once(conf, o, via_socks)
  os.remove(o.path)
  if o.headers then os.remove(o.headers) end
  local argv = { conf.CURL_BIN }
  local function add(...)
    for _, a in ipairs({ ... }) do argv[#argv + 1] = a end
  end
  add(table.unpack(o.source))
  add("-s", "-L", "--max-redirs", tostring(o.redirs or 3))
  add("--proto", o.proto or "=https", "--proto-redir", o.proto or "=https")
  add("--connect-timeout", "10", "--max-time", tostring(o.time or 30), "--max-filesize", tostring(o.max))
  if o.headers then add("-D", o.headers) end
  add("-o", o.path, "-w", "%{http_code}")
  if via_socks then add("--socks5-hostname", conf.SOCKS_HOST .. ":" .. conf.SOCKS_PORT) end
  local out, _, code = util.capture(argv)
  if code ~= 0 then return nil, util.curl_error(code, conf.CURL_BIN) end
  return tonumber(util.trim(out)) or 0
end

--- Скачать в файл. Поля o:
---   source — откуда: { адрес } или { "-K", файл_настроек_curl } (для секретных адресов);
---   path, headers — куда записать ответ и (если нужно) заголовки;
---   max — предел размера, байт; time — предел времени, секунд; redirs, proto;
---   http_error(код) — текст ошибки для ответа не 200;
---   final(код) — true, если такой ответ окончательный и напрямую пробовать незачем;
---   direct = true — только напрямую (туннель заведомо не работает);
---   say(строка) — журнал.
--- Возвращает "tunnel" или "direct"; при неудаче — nil, причина, код HTTP (если ответ был).
function M.get(conf, o)
  local function try(via_socks)
    local http, err = once(conf, o, via_socks)
    if not http then return false, err end
    if http ~= 200 then return false, o.http_error(http), http end
    return true
  end
  local listening = not o.direct and sysinfo.listening(conf.PROC_DIR, conf.SOCKS_HOST, conf:num("SOCKS_PORT"))
  if listening then
    local ok, err, http = try(true)
    if ok then return "tunnel" end
    if http and o.final and o.final(http) then return nil, err, http end
    o.say(L("Через туннель не получилось: ", "Failed through the tunnel: ") .. err)
  end
  local ok, err, http = try(false)
  if ok then return "direct" end
  o.say((listening and L("Напрямую тоже не получилось: ", "Failed directly too: ") or L("Не получилось: ", "Failed: ")) .. err)
  return nil, err, http
end

--- «Через туннель» / «напрямую» — для журнала.
function M.via_text(via)
  return via == "tunnel" and L("через туннель", "through the tunnel") or L("напрямую", "directly")
end

return M
