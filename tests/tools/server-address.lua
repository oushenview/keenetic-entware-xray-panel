-- server-address.lua — адрес сервера из config.json (или «<none>»).
local root = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
local json = require("json")
local builder = require("config_builder")
local f = io.open(arg[1] or "", "rb")
if not f then print("<none>") return end
local text = f:read("a")
f:close()
local cfg = json.decode(text, { comments = true })
local s = cfg and builder.summary(cfg)
print(s and s.address or "<none>")
