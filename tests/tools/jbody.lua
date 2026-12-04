-- jbody.lua — собрать JSON-объект для тела запроса.
--   k=строка   k@=файл (строка из файла)   k:=сырой JSON
local root = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
local json = require("json")
local o = json.obj()
for _, a in ipairs(arg) do
  local k, v = a:match("^([%w_]+)@=(.*)$")
  if k then
    local f = assert(io.open(v, "rb"))
    json.set(o, k, f:read("a"))
    f:close()
  else
    k, v = a:match("^([%w_]+):=(.*)$")
    if k then
      -- Значение может быть false — проверяется ошибка разбора, а не значение.
      local val, err = json.decode(v)
      if val == nil then error("bad raw JSON for " .. k .. ": " .. tostring(err)) end
      json.set(o, k, val)
    else
      k, v = a:match("^([%w_]+)=(.*)$")
      assert(k, "bad argument: " .. a)
      json.set(o, k, v)
    end
  end
end
io.write(json.encode(o))
