local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local ndm = require("ndm")

local SAMPLE = [[
               id: Proxy0
            index: 0
   interface-name: Proxy0
             type: Proxy
      description: xray
  interface-name: t2s0
             link: up
        connected: yes
            state: up
              mtu: 1500
         tx-queue: 1000
          address: 172.20.12.1
             mask: 255.255.255.255
           uptime: 3725
           global: no
            proxy:
         protocol: socks5
         upstream: 127.0.0.1:1080
]]

local function conf_with(script_body)
  local d = T.tmpdir()
  T.write(d .. "/ndmc", "#!/bin/sh\n" .. script_body, "755")
  return { NDMC_BIN = d .. "/ndmc", PROXY_IFACE = "Proxy0" }
end

T.test("parse: первое значение побеждает, interface-name собираются", function()
  local kv, names = ndm.parse(SAMPLE)
  T.eq(kv.id, "Proxy0")
  T.eq(kv.link, "up")
  T.eq(kv.uptime, "3725")
  T.eq(names, { "Proxy0", "t2s0" })
end)

T.test("proxy_status: интерфейс поднят", function()
  local c = conf_with("cat <<'X'\n" .. SAMPLE .. "X\n")
  local st = ndm.proxy_status(c)
  T.eq(st.available, true)
  T.eq(st.found, true)
  T.eq(st.up, true)
  T.eq(st.address, "172.20.12.1")
  T.eq(st.uptime, 3725)
  T.eq(st.extra.upstream, "127.0.0.1:1080")
end)

T.test("proxy_status: интерфейс выключен", function()
  local c = conf_with("cat <<'X'\n" .. SAMPLE:gsub("link: up", "link: down"):gsub("state: up", "state: down"):gsub("connected: yes", "connected: no") .. "X\n")
  local st = ndm.proxy_status(c)
  T.eq(st.found, true)
  T.eq(st.up, false)
end)

T.test("proxy_status: нет такого интерфейса", function()
  local c = conf_with("echo 'Core::Configurator error[1179781]: Proxy0: interface not found.'\nexit 1\n")
  local st = ndm.proxy_status(c)
  T.eq(st.available, true)
  T.eq(st.found, false)
  T.ok(st.error)
end)

T.test("proxy_status: ndmc отсутствует", function()
  local st = ndm.proxy_status({ NDMC_BIN = "/nonexistent/ndmc", PROXY_IFACE = "Proxy0" })
  T.eq(st.available, false)
  T.ok(st.error)
end)

T.test("proxy_status: имя интерфейса проверяется", function()
  local st = ndm.proxy_status({ NDMC_BIN = "/bin/true", PROXY_IFACE = "Proxy0; reboot" })
  T.eq(st.available, false)
  T.match(st.error, "имя")
end)

T.done()
