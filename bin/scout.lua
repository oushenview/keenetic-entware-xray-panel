-- scout.lua — команды поиска рабочего сервера для sh-воркеров (lib/scout.lua делает
-- всю работу).
--
-- Запускается только bin/job.sh (задача failover) и bin/log-guard.sh с фиксированными
-- аргументами; <id> формирует сторож или api.lua (только [a-z0-9-]).
--   scout.lua any             — код 0, если напрямую отвечает хоть один сервер списка
--   scout.lua back            — код 0, если с запасного сервера пора вернуться на выбранный
--       (сторож запустит задачу failback; решает lib/back.lua)
--   scout.lua start <id> [fresh|back] — быстрая проверка адресов; вывод — строка для
--       журнала. fresh — после обновления подписки: дальше только серверы, которых раньше
--       не было; back — только выбранный сервер (и те, что лучше запасного). Код 3 —
--       переключать нельзя (причина в выводе)
--   scout.lua group <id>      — конфиг временного Xray для следующей группы серверов
--       (RUN_DIR/xray-panel-scout.<id>.json); вывод: первый порт, затем строка с
--       названиями. Код 4 — серверы кончились
--   scout.lua probe <id>      — проверить группу через запущенный временный Xray. Код 1 —
--       никто не заработал (в выводе — строка для журнала)
--   scout.lua partial <id>    — серверы, которые отвечают, но соединение через них
--       замирает (если проверка не нашла ни одного полностью рабочего)
--   scout.lua unchecked <id>  — временный Xray не запустился: взять группу без проверки
--       Эти три пишут конфиги xray-panel-candidate.<id>-<n>.json и строки
--       «n<TAB>ключ<TAB>on|off<TAB>cur|main|-<TAB>full|part|new<TAB>название»; код 1 — ни
--       одного сервера

local script = arg and arg[0] or ""
local base = script:match("^(.*)/bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local conf = require("conf").load()
require("i18n").init(conf)
local scout = require("scout")
local L = require("i18n").L

local cmd, id = arg[1], arg[2]

local function out(s)
  io.write(s, "\n")
end

local function print_candidates(lines, note)
  for _, l in ipairs(lines) do out(l) end
  if #lines == 0 and note then out(note) end
  os.exit(#lines > 0 and 0 or 1)
end

if cmd == "any" then
  os.exit(scout.any(conf, "guard") and 0 or 1)
elseif cmd == "back" then
  os.exit(require("back").check(conf) and 0 or 1)
elseif type(id) == "string" and id:match("^[a-z0-9-]+$") and #id <= 64 then
  if cmd == "start" then
    local line, why = scout.start(conf, id, arg[3])
    out(line or why)
    os.exit(line and 0 or 3)
  elseif cmd == "group" then
    local port, names = scout.group(conf, id)
    if not port then os.exit(4) end
    out(port)
    out(names)
    os.exit(0)
  elseif cmd == "probe" then
    print_candidates(scout.probe(conf, id))
  elseif cmd == "partial" then
    print_candidates(scout.partial(conf, id))
  elseif cmd == "unchecked" then
    print_candidates(scout.unchecked(conf, id))
  end
end

io.stderr:write(L("scout.lua: неизвестная команда\n", "scout.lua: unknown command\n"))
os.exit(64)
