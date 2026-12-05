-- sub.lua — команды подписки для sh-воркеров (lib/sub.lua делает всю работу).
--
-- Запускается только bin/job.sh и bin/log-guard.sh с фиксированными
-- аргументами; <id> формирует api.lua или сторож (только [a-z0-9-]).
--   sub.lua update <id> stored|staged — скачать подписку (задачи sub-update,
--       sub-set); вывод — строки журнала, последняя — итог; код 0 — успех
--   sub.lua candidates <id> — конфиги серверов для автопереключения:
--       RUN_DIR/xray-panel-candidate.<id>-<n>.json и строки «n<TAB>ключ<TAB>название»;
--       код 3 — переключать нельзя (причина в выводе)
--   sub.lua can-failover    — код 0, если автопереключение возможно (иначе
--       код 3 и причина)
--   sub.lua activate <ключ> — запомнить, что текущий конфиг — этот сервер
--   sub.lua sched           — восстановить срок обновления в RUN_DIR (после
--       перезагрузки роутера)

local script = arg and arg[0] or ""
local base = script:match("^(.*)/bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local conf_mod = require("conf")
local util = require("util")
local sub = require("sub")
local L = require("i18n").L

local conf = conf_mod.load()
require("i18n").init(conf)
local cmd, a1, a2 = arg[1], arg[2], arg[3]

local function valid_id(id)
  return type(id) == "string" and id:match("^[a-z0-9-]+$") ~= nil and #id <= 64
end

local function current_config()
  return sub.current_config(conf)
end

local function out(s)
  io.write(s, "\n")
end

if cmd == "update" and valid_id(a1) and (a2 == "stored" or a2 == "staged") then
  local ok, msg, log = sub.update(conf, a1, a2)
  for _, l in ipairs(log) do out(l) end
  out(msg)
  os.exit(ok and 0 or 1)
elseif cmd == "candidates" and valid_id(a1) then
  local d = sub.load(conf)
  local cfg = current_config()
  local plan, why = sub.failover_plan(conf, d, cfg)
  if not plan then
    out(why)
    os.exit(3)
  end
  local n = 0
  for _, s in ipairs(plan) do
    local text, err = sub.build_config(conf, s, cfg)
    if text then
      n = n + 1
      local path = conf.RUN_DIR .. "/xray-panel-candidate." .. a1 .. "-" .. n .. ".json"
      local ok, werr = util.write_file_atomic(path, text)
      if ok then
        out(("%d\t%s\t%s"):format(n, s.key, (s.name:gsub("%c", " "))))
      else
        io.stderr:write(L("Не удалось записать конфиг сервера «%s»: %s\n", "Could not write the config of server “%s”: %s\n"):format(s.name, tostring(werr)))
      end
    else
      io.stderr:write(L("Сервер «%s» пропущен: %s\n", "Server “%s” skipped: %s\n"):format(s.name, tostring(err)))
    end
  end
  if n == 0 then
    out(L("ни для одного сервера не удалось собрать конфиг", "could not build a config for any server"))
    os.exit(3)
  end
  os.exit(0)
elseif cmd == "can-failover" then
  local plan, why = sub.failover_plan(conf, sub.load(conf), current_config())
  if not plan then
    out(why)
    os.exit(3)
  end
  os.exit(0)
elseif cmd == "activate" and sub.valid_key(a1) then
  local d = sub.load(conf)
  local s = sub.find(d, a1)
  local cfg = current_config()
  local fp = cfg and sub.config_fingerprint(cfg)
  if not (s and fp) then os.exit(1) end
  local ok = sub.save_active(conf, s.key, fp, s.name)
  os.exit(ok and 0 or 1)
elseif cmd == "sched" then
  local d = sub.load(conf)
  if d then sub.write_sched(conf, d) end
  os.exit(0)
end

io.stderr:write(L("sub.lua: неизвестная команда\n", "sub.lua: unknown command\n"))
os.exit(64)
