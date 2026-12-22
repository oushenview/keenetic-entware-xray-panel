-- update.lua — команды обновлений для sh-воркеров (lib/update.lua делает всю работу).
--
-- Запускается только bin/job.sh и сторожем (bin/log-guard.sh) с фиксированными
-- аргументами; <id> формирует api.lua или сторож (только [a-z0-9-]).
--   update.lua check <id>  — есть ли новая версия панели (ответ запоминается)
--   update.lua fetch <id>  — скачать и проверить архив новой версии:
--       RUN_DIR/xray-panel-archive.<id>; код 3 — обновлять нечего
--   update.lua packages <файл> — какие пакеты панели можно обновить (файл — вывод
--       «opkg list-upgradable»): строки «имя старая новая»; план запоминается
-- check и fetch печатают строки журнала, последняя — итог; код 0 — успех.

local script = arg and arg[0] or ""
local base = script:match("^(.*)/bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local conf = require("conf").load()
require("i18n").init(conf)
local util = require("util")
local update = require("update")
local L = require("i18n").L

local cmd, a1 = arg[1], arg[2]
local valid_id = type(a1) == "string" and a1:match("^[a-z0-9-]+$") ~= nil and #a1 <= 64

local function report(ok, msg, log)
  for _, l in ipairs(log) do io.write(l, "\n") end
  io.write(msg, "\n")
  os.exit(ok and 0 or (ok == nil and 3 or 1))
end

if cmd == "check" and valid_id then
  report(update.check(conf, a1))
elseif cmd == "fetch" and valid_id then
  report(update.fetch(conf, a1))
elseif cmd == "packages" and a1 then
  local plan = update.package_plan(util.read_file(conf.OPKG_STATUS), util.read_file(a1))
  local ok, err = update.save_packages(conf, plan)
  if not ok then io.stderr:write(tostring(err), "\n") end
  for _, p in ipairs(plan) do io.write(p.name, " ", p.old, " ", p.new, "\n") end
  os.exit(0)
end

io.stderr:write(L("update.lua: неизвестная команда\n", "update.lua: unknown command\n"))
os.exit(64)
