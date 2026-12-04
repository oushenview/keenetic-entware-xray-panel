-- subconfigs.lua — собрать конфиги серверов подписки так же, как панель (sub.build_config).
--   lua5.4 tests/tools/subconfigs.lua файл_подписки каталог auto|on|off|none
-- auto — фрагментация по транспорту (как при автопереключении), on/off — выбор
-- пользователя; «текущий» конфиг — с фрагментацией 1-3/5-9. none — текущего
-- конфига нет. Печатает «файл<TAB>название<TAB>фрагментация: да|нет».
local root = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
local json = require("json")
local conf = require("conf")
local sub = require("sub")
local vless = require("vless")
local builder = require("config_builder")
local f = assert(io.open(arg[1], "rb"))
local body = f:read("a")
f:close()
local parsed = assert(sub.parse_body(body))
local c = conf.load(root .. "/tests/nonexistent.conf")
local mode = arg[3] or "auto"
local cur
if mode ~= "none" then
  local l = assert(vless.parse(parsed.servers[1].link))
  local fm = assert(builder.normalize_finalmask({ enabled = true, packets = "1-3", length = "5-9" }))
  cur = json.decode(json.encode(builder.build(l, fm)))
end
local fragment
if mode == "on" then fragment = true elseif mode == "off" then fragment = false end
for i, s in ipairs(parsed.servers) do
  local text = assert(sub.build_config(c, s, cur, fragment))
  local path = ("%s/sub-%s-%d.json"):format(arg[2], mode, i)
  local o = assert(io.open(path, "wb"))
  o:write(text)
  o:close()
  local fm = builder.extract_finalmask(json.decode(text))
  print(path .. "\t" .. s.name .. "\tфрагментация: " .. (fm.enabled and "да" or "нет"))
end
