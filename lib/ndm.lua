-- ndm.lua — сведения KeeneticOS: ответы команд show её CLI (`ndmc`). Только чтение: панель никогда
-- не меняет настройки KeeneticOS. RCI (http://127.0.0.1:79/rci/) отвечает готовым JSON, но с 5.2 без
-- токена считается устаревшим, скоро закроется и на каждый запрос пишет предупреждение в журнал роутера.

local util = require("util")
local json = require("json")
local L = require("i18n").L

local M = {}

local MAIN_KEYS = {
  "id", "description", "type", "link", "connected", "state", "address",
  "uptime", "mtu",
}
local EXTRA_KEY_HINTS = { "proxy", "endpoint", "remote", "server", "upstream", "socks" }

-- Сколько секунд ждать ответов на все команды show сразу (обычно — полсекунды).
M.TIME_LIMIT = 10

-- Без управляющих символов терминала; названия, заданные не в UTF-8, не должны испортить ответ API.
local function plain(text)
  return util.utf8((text:gsub("\27%[K", ""):gsub("\r", "")))
end

--- Разобрать вывод `show interface <name>` (строки «ключ: значение»).
function M.parse(text)
  local first, names = {}, {}
  for line in plain(text or ""):gmatch("[^\n]+") do
    local k, v = line:match("^%s*([%w][%w%-_]*):%s*(.-)%s*$")
    if k then
      k = k:lower()
      if k == "interface-name" then
        names[#names + 1] = v
      elseif first[k] == nil then
        first[k] = v
      end
    end
  end
  return first, names
end

local function looks_like_error(text)
  return text:find("error%[") ~= nil or text:find("not found", 1, true) ~= nil
    or text:find("no such", 1, true) ~= nil
end

--- Вывод команды show → таблица. Ключи выровнены по двоеточию, и вложенность видна по его столбцу:
---
---              ttp:
---               direct: no
---
---               tunnel:
---            target-remote: 192.0.2.1:443
---
--- Повторяющиеся разделы (tunnel) и ключи (host) становятся списком, пустое значение — пустая
--- строка. Длинное значение продолжается на следующей строке, а текст после пустой строки
--- (proxy-config) — как есть.
function M.tree(text)
  local levels = { { t = {} } } -- открытые разделы: таблица и столбец двоеточия
  local last, gap = nil, false
  for line in (plain(text) .. "\n"):gmatch("(.-)\n") do
    local indent, key, rest = line:match("^(%s*)([%w_%-]+):(.*)$")
    if key and (rest == "" or rest:find("^%s")) and not (last and last.text and indent == "") then
      local col, value = #indent + #key, rest:match("^%s*(.-)%s*$")
      local known
      for i = #levels, 1, -1 do
        if levels[i].col == col then known = i break end
      end
      if known then
        for i = #levels, known + 1, -1 do levels[i] = nil end
      elseif not last then
        levels[1].col = col
      elseif last.value == "" and indent ~= "" then
        -- Прежний ключ — раздел, и это его первая строка.
        local child, old = {}, last.t[last.k]
        if type(old) ~= "table" then
          last.t[last.k] = child
        elseif #old > 0 then
          old[#old + 1] = child
        else
          last.t[last.k] = { old, child }
        end
        levels[#levels + 1] = { t = child, col = col }
      end
      -- Иначе ключ длиннее отведённого ему места: он на том же уровне, что и прежний.
      local t = levels[#levels].t
      local old = t[key]
      last, gap = { t = t, k = key, value = value }, false
      if old == nil then
        t[key] = value
      elseif value ~= "" and type(old) == "string" then
        t[key], last.i = { old, value }, 2
      elseif value ~= "" and type(old[1]) == "string" then
        last.i = #old + 1
        old[last.i] = value
      else
        last.skip = true -- начало ещё одного раздела с тем же именем
      end
    elseif line:find("%S") then
      if last and not last.skip then
        last.text = last.text or gap
        last.value = last.text and (last.value .. (last.value ~= "" and "\n" or "") .. line)
          or (last.value .. line:match("^%s*(.-)%s*$"))
        if last.i then last.t[last.k][last.i] = last.value else last.t[last.k] = last.value end
      end
    else
      gap = true
    end
  end
  return levels[1].t
end

--- Несколько команд show: { [команда] = таблица }. Команды, которых нет в этой прошивке или наборе
--- компонентов, пропускаются. Второе значение — множество команд, на которые KeeneticOS ответила
--- ошибкой: это не то же, что «пусто». nil — она не ответила (или не успела за TIME_LIMIT секунд).
function M.show(conf, cmds)
  if not util.exists(conf.NDMC_BIN) then return nil end
  local list = {}
  for i, cmd in ipairs(cmds) do list[i] = { conf.NDMC_BIN, "-c", "show " .. cmd } end
  local got = util.capture_all(list, M.TIME_LIMIT)
  if #got < #cmds then return nil end
  local res, failed, any = {}, {}, false
  for i, cmd in ipairs(cmds) do
    local out, code = got[i][1], got[i][2]
    if out:find("no such command", 1, true) then
      any = true
    elseif code ~= 0 or out:find("error[", 1, true) then
      failed[cmd] = true
    else
      local t = M.tree(out)
      local own = t[cmd:match("%S+$")] -- show acme: всё — внутри раздела acme
      res[cmd], any = json.is_object(own) and own or t, true
    end
  end
  if not any then return nil end
  return res, failed
end

--- Ответ одной команды show как есть, nil — ошибка. limit — сколько секунд ждать.
function M.text(conf, cmd, limit)
  if not util.exists(conf.NDMC_BIN) then return nil end
  local got = util.capture_all({ { conf.NDMC_BIN, "-c", "show " .. cmd } }, limit or M.TIME_LIMIT)[1]
  if not got or got[2] ~= 0 or got[1]:find("error[", 1, true) then return nil end
  return plain(got[1])
end

--- Модель роутера и версия KeeneticOS (`show version`); nil — не Keenetic.
function M.version(conf)
  if not util.exists(conf.NDMC_BIN) then return nil end
  local out = util.capture({ conf.NDMC_BIN, "-c", "show version" })
  if out == "" or looks_like_error(out) then return nil end
  local kv = M.parse(out)
  local res = {}
  for _, k in ipairs({ "model", "device", "title", "release", "hw_id" }) do
    local v = kv[k] or kv[k:gsub("_", "-")]
    if v and v ~= "" then res[k] = v:sub(1, 80) end
  end
  return next(res) and res or nil
end

--- Статус Proxy0. Если ndmc нет (не Keenetic) — available = false.
function M.proxy_status(conf)
  local iface = conf.PROXY_IFACE or "Proxy0"
  local res = { available = false, found = false, name = iface }
  if not iface:match("^[%w_%-]+$") then
    res.error = L("Некорректное имя интерфейса в panel.conf", "Invalid interface name in panel.conf")
    return res
  end
  if not util.exists(conf.NDMC_BIN) then
    res.error = L("ndmc не найден — это не Keenetic или путь в panel.conf неверный", "ndmc not found: this is not a Keenetic, or the path in panel.conf is wrong")
    return res
  end
  res.available = true
  local out = util.capture({ conf.NDMC_BIN, "-c", "show interface " .. iface }, { stderr = true })
  if out == "" or looks_like_error(out) then
    res.error = L("Интерфейс ", "Interface ") .. iface .. L(" не найден в KeeneticOS", " not found in KeeneticOS")
    return res
  end
  local kv, names = M.parse(out)
  if next(kv) == nil then
    res.error = L("Не удалось разобрать ответ ndmc", "Could not parse the ndmc output")
    return res
  end
  res.found = true
  for _, k in ipairs(MAIN_KEYS) do
    if kv[k] ~= nil and kv[k] ~= "" then res[k] = kv[k] end
  end
  res.uptime = res.uptime and tonumber(res.uptime) or nil
  res.interface_names = (#names > 0) and names or nil
  local extra, count = {}, 0
  for k, v in pairs(kv) do
    for _, hint in ipairs(EXTRA_KEY_HINTS) do
      if k:find(hint, 1, true) and v ~= "" and count < 8 then
        extra[k] = v:sub(1, 120)
        count = count + 1
        break
      end
    end
  end
  res.extra = extra
  res.up = (res.link == "up" or res.state == "up") and res.connected ~= "no"
  return res
end

return M
