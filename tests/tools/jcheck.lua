-- jcheck.lua — код выхода 0, если файл — корректный JSON (комментарии разрешены).
local root = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
local json = require("json")
local f = io.open(arg[1] or "", "rb")
if not f then os.exit(1) end
local text = f:read("a")
f:close()
os.exit(json.decode(text, { comments = true }) and 0 or 1)
