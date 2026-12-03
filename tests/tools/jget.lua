-- jget.lua — достать поле из JSON (stdin) по пути вида data.xray.running или data.lines.1.
-- Строки печатаются как есть, таблицы — в JSON, отсутствующее поле — «<missing>».
local root = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
local json = require("json")
local text = io.read("a")
local v, err = json.decode(text)
if v == nil then
  io.write("<invalid-json: ", tostring(err), ">\n")
  os.exit(2)
end
for part in (arg[1] or ""):gmatch("[^.]+") do
  if type(v) ~= "table" or v == json.null then v = nil break end
  local idx = tonumber(part)
  if idx and json.is_array(v) then v = v[idx] else v = v[part] end
  if v == nil then break end
end
if v == nil then
  io.write("<missing>\n")
elseif v == json.null then
  io.write("null\n")
elseif type(v) == "table" then
  io.write(json.encode(v), "\n")
else
  io.write(tostring(v), "\n")
end
