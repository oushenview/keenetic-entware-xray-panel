-- uplink.lua — связь самого роутера (облако KeenDNS, DNS) через VPN и его часы: команда для
-- сторожа (всю работу делают lib/uplink.lua и lib/clock.lua).
--
-- Запускается только bin/log-guard.sh:
--   uplink.lua tick — одна проверка. Вывод: строки «event ТЕКСТ» для журнала сторожа и последней —
--       «end» или, если следующая проверка нужна скоро, «end soon». Нет «end» — проверка не
--       закончилась.

local script = arg and arg[0] or ""
local base = script:match("^(.*)/bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local conf = require("conf").load()
require("i18n").init(conf)

if arg[1] == "tick" then
  -- Часы — первыми: пока они неверны, проверки по https не проходят.
  for _, text in ipairs(require("clock").tick(conf)) do io.write("event ", text, "\n") end
  local events, soon = require("uplink").tick(conf)
  for _, text in ipairs(events) do io.write("event ", text, "\n") end
  io.write(soon and "end soon\n" or "end\n")
  os.exit(0)
end

io.stderr:write(require("i18n").L("uplink.lua: неизвестная команда\n", "uplink.lua: unknown command\n"))
os.exit(64)
