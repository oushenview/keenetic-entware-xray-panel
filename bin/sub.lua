-- sub.lua — команды подписки для sh-воркеров (lib/sub.lua делает всю работу).
--
-- Запускается только bin/job.sh и bin/log-guard.sh с фиксированными
-- аргументами; <id> формирует api.lua или сторож (только [a-z0-9-]).
--   sub.lua update <id> stored|staged [direct] — скачать подписку (задачи sub-update,
--       sub-set; direct — мимо туннеля, при автопереключении); вывод — строки журнала,
--       последняя — итог; код 0 — успех
--   sub.lua can-failover    — код 0, если автопереключение возможно (иначе
--       код 3 и причина); сам поиск сервера — bin/scout.lua
--   sub.lua activate <ключ> [prev] — автопереключение перешло на этот сервер: запомнить,
--       что текущий конфиг — он. prev — конфиг менялся, прежний — в XRAY_CONFIG.bak: ушли с
--       выбранного пользователем сервера — запомнить и его, чтобы вернуться
--   sub.lua sched           — восстановить срок обновления в RUN_DIR (после
--       перезагрузки роутера)

local script = arg and arg[0] or ""
local base = script:match("^(.*)/bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local conf_mod = require("conf")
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
  local ok, msg, log = sub.update(conf, a1, a2, nil, arg[4] == "direct")
  for _, l in ipairs(log) do out(l) end
  out(msg)
  os.exit(ok and 0 or 1)
elseif cmd == "can-failover" then
  local pool, why = sub.failover_pool(conf, (sub.load_list(conf)), current_config())
  if not pool then
    out(why)
    os.exit(3)
  end
  os.exit(0)
elseif cmd == "activate" and sub.valid_key(a1) then
  local d = sub.load_list(conf)
  local s = sub.find(d, a1)
  local cfg = current_config()
  local fp = cfg and sub.config_fingerprint(cfg)
  if not (s and fp) then os.exit(1) end
  local prev = a2 == "prev" and sub.read_config(conf.XRAY_CONFIG .. ".bak") or nil
  require("back").note(conf, d, s, prev)
  local ok = sub.save_active(conf, s.key, fp, s.name)
  os.exit(ok and 0 or 1)
elseif cmd == "sched" then
  local d = sub.load(conf)
  if d then sub.write_sched(conf, d) end
  os.exit(0)
end

io.stderr:write(L("sub.lua: неизвестная команда\n", "sub.lua: unknown command\n"))
os.exit(64)
