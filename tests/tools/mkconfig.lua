-- mkconfig.lua — собрать config.json из ссылки vless:// так же, как панель.
--   lua5.4 tests/tools/mkconfig.lua 'vless://…' [finalmask:on|off] [packets] [length]
-- MKCONFIG_NESTED=1 — прежняя, вложенная запись сервера (settings.vnext).
local root = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
local json = require("json")
local vless = require("vless")
local builder = require("config_builder")
local link = assert(vless.parse(arg[1]))
local fm = { enabled = (arg[2] or "on") == "on", packets = arg[3], length = arg[4] }
local nfm = assert(builder.normalize_finalmask(fm))
local cfg = builder.build(link, nfm, { nested = os.getenv("MKCONFIG_NESTED") == "1" })
local errs = builder.validate(json.decode(json.encode(cfg)))
assert(#errs == 0, table.concat(errs, "; "))
io.write(json.encode(cfg, { indent = "  " }), "\n")
