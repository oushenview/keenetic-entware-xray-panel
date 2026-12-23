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

---------------------------------------------------------------------------
-- Ответы show: вид — как у настоящего роутера (KeeneticOS 5.2.2), адреса и имена заменены
---------------------------------------------------------------------------

local SHOW = {
  cloud = [[

            agent: 
              service: 
                         state: ACTIVE
         session_check_timeout: 74827
                   target_list: 31.135.14.1, 95.213.200.1,
                                5.35.2.1, 5.35.2.2, 178.250.154.3,
                                178.250.154.4
                   target_host: 95.213.200.1
                   status_code: 200

                   event_store: 
                           tx: 0
                      pending: 0

               domain: netcraze.io

]],
  ndns = [[

             name: myhome
           booked: myhome
           domain: keenetic.link
         address6: 
           access: cloud

              ttp: 
               direct: no
            interface: GigabitEthernet1

               tunnel: 
                   target: ndns112.omni.ru:8090
            target-remote: 178.250.154.1:8090
                 dialback: ndns
                   uptime: 1930

               tunnel: 
                   target: ndns112.omni.ru:443
            target-remote: 178.250.154.2:443
                   uptime: 1

]],
  acme = [[

             acme: 
                       server-enabled: yes
                       default-domain: 
                                       0123456789abcdef.netcraze.io
                        directory-uri: https://acme-
                                       v02.api.letsencrypt.org/directory
     default-domain-certificate-valid: yes

]],
  ["internet status"] = [[

          checked: Wed Dec 23 10:51:56 2026
         reliable: 
gateway-accessible: yes
   dns-accessible: yes

          gateway: 
            interface: GigabitEthernet1
             failures: 0

          captive: 
                 host: captive.keenetic.ru
             response: 200 (OK)

]],
  ["dns-proxy"] = [[

     proxy-status: 
              proxy-name: System

            proxy-config: 

rpc_port = 54321
dns_server = 127.0.0.1:40508 . # https://1.1.1.1/dns-query@dnsm
dns_server = 127.0.0.1:40510 . # https://8.8.4.4/dns-query@dnsm
set-safe-profile-ip ::1 0
timeout: 7000


              proxy-stat: 

# ndnproxy statistics file

Total incoming requests: 2084
DNS Servers

                      Ip   Port  R.Sent  A.Rcvd  NX.Rcvd  Med.Resp  Avg.Resp  Rank  
               127.0.0.1  40509       7       0        4     493ms     387ms     1  
               127.0.0.1  40508    1060    1056        0      61ms      60ms    10  

              proxy-safe: 


               proxy-tls: 
               server-tls: 
                      address: dns.google
                         port: 853

       proxy-tls-filters: 

             proxy-https: 
             server-https: 
                          uri: https://1.1.1.1/dns-query
                         spki: 

             server-https: 
                          uri: https://security-filter-
                               dns.example.org/dns-query

     proxy-https-filters: 

     proxy-status: 
              proxy-name: Policy1

]],
}

T.test("tree: вложенность, списки, переносы строк", function()
  local t = ndm.tree(SHOW.cloud .. "\27[K")
  T.eq(t.agent.service.state, "ACTIVE")
  T.eq(t.agent.service.target_list, "31.135.14.1, 95.213.200.1,5.35.2.1, 5.35.2.2, 178.250.154.3,178.250.154.4")
  T.eq(t.agent.service.event_store.pending, "0")
  T.eq(t.agent.domain, "netcraze.io", "после вложенного раздела — снова уровень выше")
  t = ndm.tree(SHOW.ndns:gsub("\n", "\r\n"))
  T.eq({ t.booked, t.address6, t.access }, { "myhome", "", "cloud" })
  T.eq(#t.ttp.tunnel, 2)
  T.eq({ t.ttp.tunnel[1].uptime, t.ttp.tunnel[2]["target-remote"] }, { "1930", "178.250.154.2:443" })
  t = ndm.tree(SHOW.acme).acme
  T.eq(t["directory-uri"], "https://acme-v02.api.letsencrypt.org/directory")
  T.eq(t["default-domain"], "0123456789abcdef.netcraze.io", "значение целиком на следующей строке")
  T.eq(t["default-domain-certificate-valid"], "yes")
end)

T.test("tree: длинные ключи, свободный текст, пустые разделы", function()
  local t = ndm.tree(SHOW["internet status"])
  T.eq({ t.reliable, t["gateway-accessible"], t["dns-accessible"] }, { "", "yes", "yes" }, "ключ длиннее своего места — на том же уровне")
  T.eq({ t.gateway.failures, t.captive.host, t.checked }, { "0", "captive.keenetic.ru", "Wed Dec 23 10:51:56 2026" })
  t = ndm.tree(SHOW["dns-proxy"])["proxy-status"]
  T.eq(#t, 2)
  T.eq(t[1]["proxy-config"], "rpc_port = 54321\ndns_server = 127.0.0.1:40508 . # https://1.1.1.1/dns-query@dnsm\ndns_server = 127.0.0.1:40510 . # https://8.8.4.4/dns-query@dnsm\nset-safe-profile-ip ::1 0\ntimeout: 7000")
  T.match(t[1]["proxy-stat"], "127%.0%.0%.1  40508    1060    1056")
  T.eq(t[1]["proxy-safe"], "")
  T.eq(t[1]["proxy-tls"]["server-tls"].address, "dns.google", "единственный раздел — не список")
  T.eq(t[1]["proxy-https"]["server-https"][2].uri, "https://security-filter-dns.example.org/dns-query")
  T.eq(t[2]["proxy-name"], "Policy1")
  t = ndm.tree("        pingcheck: \n              profile: default\n                 host: ya.ru\n                 host: vk.com\n                 host: long-\n"
    .. "                       name.example.org\n             interface: \n                 name: UsbLte0\n")
  T.eq(t.pingcheck.host, { "ya.ru", "vk.com", "long-name.example.org" }, "повторяющийся ключ — список")
  T.eq(ndm.tree(""), {})
  T.eq(ndm.tree("  обычный текст\n\nбез ключей: совсем\n"), {})
end)

T.test("show: несколько команд, неизвестная команда, ошибка, нет ответа", function()
  local d = T.tmpdir()
  for k, v in pairs(SHOW) do T.write(d .. "/" .. k:gsub(" ", "_"), v) end
  local c = conf_with(([[
case $2 in
  "show nosuch") echo "Command::Base error[7405600]: no such command: nosuch."; exit 127 ;;
  "show busy") echo "Core::Configurator error[1]: system failed."; exit 1 ;;
  "show hang") exec sleep 30 ;;
esac
f=${2#show }; [ "$f" != "internet status" ] || f=internet_status
cat %s/$f; printf '\033[K'
]]):format(d))
  local r, failed = ndm.show(c, { "cloud", "acme", "nosuch", "busy", "internet status" })
  T.eq(r.cloud.agent.service.target_host, "95.213.200.1")
  T.eq(r.acme["server-enabled"], "yes", "раздел с именем команды снят")
  T.eq(r["internet status"].captive.host, "captive.keenetic.ru")
  T.eq(r.nosuch, nil)
  T.eq(failed, { busy = true }, "неизвестная команда — не ошибка, а отказ — ошибка")
  T.eq(ndm.show(c, { "busy" }), nil)
  ndm.TIME_LIMIT = 1
  T.eq(ndm.show(c, { "cloud", "hang", "acme" }), nil, "не успела ответить на всё — ответа нет: часть сведений обманула бы")
  ndm.TIME_LIMIT = 10
  T.eq(ndm.show({ NDMC_BIN = "/nonexistent/ndmc" }, { "cloud" }), nil)
end)

T.test("show: сведения для связи роутера получаются из настоящего текста", function()
  local r = {}
  for k, v in pairs(SHOW) do r[k] = ndm.tree(v) end
  r.acme = r.acme.acme
  local f = require("uplink").facts_of(r)
  T.eq({ f.name, f.access, f.agent, f.session }, { "myhome.keenetic.link", "cloud", "ACTIVE", true })
  T.eq(f.relays, { "95.213.200.1", "31.135.14.1", "5.35.2.1", "5.35.2.2", "178.250.154.3", "178.250.154.4", "178.250.154.1", "178.250.154.2" })
  T.eq({ f.hosts[1], f.hosts[2] }, { "captive.keenetic.ru", "acme-v02.api.letsencrypt.org" })
  T.eq(f.dns, { ["1.1.1.1"] = true, ["8.8.4.4"] = true }, "настоящий адрес — и из примечания к строке dns_server")
  T.eq(f.dns_hosts, { ["dns.google"] = true, ["security-filter-dns.example.org"] = true })
  T.eq(f.answers, 1056)
end)

T.done()
