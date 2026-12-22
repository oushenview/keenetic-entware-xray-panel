-- migrate-config.lua — перевести конфиг Xray в запись, которую понимают новые ядра.
--
-- Раньше сервер записывался вложенно (settings.vnext, settings.servers). Версии
-- Xray после 26.11.9 такую запись не принимают: ядро с ней не запускается.
-- Панель пишет новую (плоскую), а этот скрипт переводит прежние config.json,
-- config.json.bak и конфиги, вставленные вручную.
--
-- Запускает только bin/job.sh (xp_xray_test_migrate в common.sh), когда ядро
-- отклонило конфиг:
--   migrate-config.lua <исходный файл> <новый файл>
-- Код 0 — новый файл записан; 3 — переводить нечего; 1 — ошибка (не JSON,
-- не записать). Комментарии из исходного файла не переносятся.

local script = arg and arg[0] or ""
local base = script:match("^(.*)/bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local json = require("json")
local util = require("util")
local builder = require("config_builder")

local src, dst = arg[1], arg[2]
if not src or not dst then os.exit(64) end

local cfg = json.decode(util.read_file(src, 262144) or "", { comments = true })
if not json.is_object(cfg) then os.exit(1) end
if builder.flatten_outbounds(cfg) == 0 then os.exit(3) end
local text = json.encode(cfg, { indent = "  " })
if not text or not util.write_file_atomic(dst, text .. "\n") then os.exit(1) end
os.exit(0)
