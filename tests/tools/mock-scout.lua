-- mock-scout.lua — ответ мока curl на проверки серверов при автопереключении (lib/scout.lua).
--
--   lua5.4 mock-scout.lua <песочница> <файл настроек curl>
--
-- Быстрая проверка (в блоке есть head): не отвечают адреса из ctl/dead_hosts; если
-- напрямую не открывается ничего (ctl/curl_direct_rc), отвечают только адреса из
-- ctl/white_hosts. Проверка через временный Xray (в блоке есть proxy): порт должен
-- слушать мок xray (или настоящий, test_real_xray.sh), сервер за портом — из конфига
-- временного Xray. Не работают
-- серверы из ctl/dead_hosts, из ctl/nofrag_hosts — с фрагментацией; у серверов из
-- ctl/stall_hosts соединение замирает после 12 КБ.

local repo = arg[0]:match("^(.*)/tests/tools/[^/]+$") or "."
package.path = repo .. "/lib/?.lua"
local json = require("json")
local sb, path = arg[1], arg[2]

local function read(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("a")
  f:close()
  return s
end

local function set(name)
  local t = {}
  for l in (read(sb .. "/ctl/" .. name) or ""):gmatch("[^\n]+") do t[l] = true end
  return t
end

local dead, white, nofrag, stall = set("dead_hosts"), set("white_hosts"), set("nofrag_hosts"), set("stall_hosts")
local direct_down = (tonumber(read(sb .. "/ctl/curl_direct_rc") or "0") or 0) ~= 0
local calls = assert(io.open(sb .. "/ctl/curl.calls", "ab"))

-- Серверы временного Xray: порт → адрес и фрагментация.
local function scout_servers()
  local p = io.popen("ls " .. sb .. "/tmp/xray-panel-scout.*.json 2>/dev/null")
  local file = p:read("l")
  p:close()
  local servers = {}
  for _, ob in ipairs((file and json.decode(read(file)) or {}).outbounds or {}) do
    servers[ob.tag:match("^out%-(%d+)$")] = {
      address = ob.settings.address, frag = json.encode(ob):find('"fragment"', 1, true) ~= nil,
    }
  end
  return servers
end

local quick, servers = 0, nil
-- Действует последняя строка PROC_DIR в panel.conf (test_real_xray.sh: /proc).
local proc = sb .. "/proc"
for v in (read(sb .. "/opt/etc/xray-panel/panel.conf") or ""):gmatch("\nPROC_DIR=(%S+)") do proc = v end
local tcp = read(proc .. "/net/tcp") or ""
for block in (read(path) .. "\nnext\n"):gmatch("(.-)\nnext\n") do
  local id = block:match('write%-out = "(%d+) ')
  local port = block:match('proxy = "socks5h://127%.0%.0%.1:(%d+)"')
  if port then
    servers = servers or scout_servers()
    local s = servers[port]
    calls:write("scout ", s and s.address or "?", s and s.frag and " frag " or " plain ", block:match('url = "(.-)"'), "\n")
    if not s or not tcp:find((":%04X 00000000:0000 0A"):format(port), 1, true) then
      print(id .. " 000 0 7")
    elseif dead[s.address] or (nofrag[s.address] and s.frag) then
      print(id .. " 000 0 97")
    elseif stall[s.address] then
      print(id .. " 206 12000 28")
    else
      print(id .. " 206 65536 0")
    end
  elseif id then
    quick = quick + 1
    local host = block:match('connect%-to = "[^:]*:%d+:(.-):%d+"') or block:match('url = "https?://(.-):%d+/"')
    local up = not dead[host]
    if direct_down then up = white[host] end
    print(id .. (up and " 0.010000 0.020000" or " 0.000000 0.000000"))
  end
end
if quick > 0 then calls:write("quick ", quick, "\n") end
calls:close()
