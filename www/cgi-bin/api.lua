-- keenetic-entware-xray-panel — CGI-точка входа API.
-- Запускается lighttpd через cgi.assign = (".lua" => "/opt/bin/lua5.4").
-- Модули лежат в <SHARE_DIR>/lib рядом с каталогом www.

local script = os.getenv("SCRIPT_FILENAME") or (arg and arg[0]) or ""
local base = script:match("^(.*)/www/cgi%-bin/[^/]+$") or "/opt/share/xray-panel"
package.path = base .. "/lib/?.lua"
package.cpath = ""

local ok, app = pcall(require, "app")
if not ok then
  io.stderr:write("xray-panel: cannot load modules from " .. base .. "/lib: " .. tostring(app) .. "\n")
  io.write("Status: 500 Internal Server Error\r\n",
    "Content-Type: application/json; charset=utf-8\r\n",
    "Cache-Control: no-store\r\n\r\n",
    '{"ok":false,"error":{"code":"bootstrap","message":"Панель установлена не полностью: не найдены модули lib/ (the panel is not fully installed: lib/ modules not found)"}}') -- i18n-ok: на двух языках
  return
end

app.main()
