-- ndm.lua — статус интерфейса Proxy0 через CLI KeeneticOS (`ndmc`).
-- Только чтение: панель никогда не меняет настройки KeeneticOS.

local util = require("util")

local M = {}

local MAIN_KEYS = {
  "id", "description", "type", "link", "connected", "state", "address",
  "uptime", "mtu",
}
local EXTRA_KEY_HINTS = { "proxy", "endpoint", "remote", "server", "upstream", "socks" }

--- Разобрать вывод `show interface <name>` (строки «ключ: значение»).
function M.parse(text)
  local first, names = {}, {}
  for line in (text or ""):gmatch("[^\n]+") do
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
    res.error = "Некорректное имя интерфейса в panel.conf"
    return res
  end
  if not util.exists(conf.NDMC_BIN) then
    res.error = "ndmc не найден — это не Keenetic или путь в panel.conf неверный"
    return res
  end
  res.available = true
  local out = util.capture({ conf.NDMC_BIN, "-c", "show interface " .. iface }, { stderr = true })
  if out == "" or looks_like_error(out) then
    res.error = "Интерфейс " .. iface .. " не найден в KeeneticOS"
    return res
  end
  local kv, names = M.parse(out)
  if next(kv) == nil then
    res.error = "Не удалось разобрать ответ ndmc"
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
