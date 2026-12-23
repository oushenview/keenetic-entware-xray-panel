local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local i18n = require("i18n")
local U = require("uplink")

i18n.set("ru")

---------------------------------------------------------------------------
-- Разбор: ответы — как у настоящего роутера (KeeneticOS 5.2.2), адреса и имена заменены
---------------------------------------------------------------------------

local RELAYS = { "95.213.200.1", "31.135.14.1", "5.35.2.1" }

local function rci(over)
  local r = {
    cloud = [[{"agent":{"service":{"state":"ACTIVE","loop_interval":17,"direct_access":false,"transport":"udp",
      "target_list":"31.135.14.1, 95.213.200.1, 5.35.2.1","target_host":"95.213.200.1","target_port":"4044"},"domain":"netcraze.io"}}]],
    ndns = [[{"name":"myhome","booked":"myhome","domain":"keenetic.link","address":"0.0.0.0","updated":true,"access":"cloud",
      "ttp":{"direct":false,"interface":"GigabitEthernet1","address":"10.20.30.40","tunnel":[
        {"client":"x","target":"ndns112.omni.ru:8090","target-local":"10.20.30.40:49636","target-remote":"178.250.154.1:8090","uptime":2,"idle":0},
        {"client":"x","target":"ndns111.omni.ru:443","target-local":"","target-remote":"","uptime":0}]}}]],
    ndss = [[{"host":"ndss.keenetic.ru","registrator":{"state":"PERIODIC"}}]],
    acme = [[{"ndns-domain":"myhome.keenetic.link","directory-uri":"https://acme-v02.api.letsencrypt.org/directory"}]],
    ["internet status"] = [[{"internet":true,"captive":{"host":"captive.keenetic.ru","address":"31.135.14.122"}}]],
    ["dns-proxy"] = [[{"proxy-status":[{"proxy-name":"System",
      "proxy-config":"rpc_port = 54321\ntimeout = 7000\ndns_server = 127.0.0.1:40508 . # https://1.1.1.1/dns-query@dnsm\ndns_server = 9.9.9.9 .\ndns_server = 192.168.8.1 .\n",
      "proxy-stat":"# ndnproxy statistics file\n\nTotal incoming requests: 1265\n\nDNS Servers\n\n                      Ip   Port  R.Sent  A.Rcvd  NX.Rcvd  Med.Resp  Avg.Resp  Rank  \n               127.0.0.1  40509     142     116       21     102ms     111ms     4  \n               127.0.0.1  40508      64       4       60      98ms     139ms     1  \n",
      "proxy-tls":{"server-tls":[{"address":"dns.google","port":853,"sni":"dns.google"}]},
      "proxy-https":{"server-https":[{"uri":"https://1.1.1.1/dns-query","format":"dnsm"},{"uri":"https://[2606:4700::1111]/dns-query"}]}},
      {"proxy-name":"Policy1","proxy-config":"dns_server = 9.9.9.9 .\n",
      "proxy-stat":"DNS Servers\n\n                      Ip   Port  R.Sent  A.Rcvd  NX.Rcvd  Med.Resp  Avg.Resp  Rank  \n                 9.9.9.9     53    5000    4900        0     302ms     311ms     4  \n"}]}]],
    ["ip name-server"] = [[{"server":[{"address":"8.8.8.8","service":"Dns::Manager"},{"address":"10.0.0.1"}]}]],
  }
  for k, v in pairs(over or {}) do r[k] = v end
  local out = {}
  for k, v in pairs(r) do if v then out[k] = assert(json.decode(v)) end end
  return out
end

local function keys(t)
  local out = {}
  for k in pairs(t) do out[#out + 1] = k end
  table.sort(out)
  return out
end

T.test("сведения KeeneticOS: имя, реле, имена серверов, DNS", function()
  local f = U.facts_of(rci())
  T.eq(f.access, "cloud")
  T.eq(f.name, "myhome.keenetic.link")
  T.eq(f.agent, "ACTIVE")
  T.eq(f.relays, { "95.213.200.1", "31.135.14.1", "5.35.2.1", "178.250.154.1" }, "сначала — то, с которым связь сейчас")
  T.eq(f.session, nil, "короткое соединение — не чья-то работа через облако")
  T.eq(f.hosts, { "ndss.keenetic.ru", "captive.keenetic.ru", "acme-v02.api.letsencrypt.org", "master.keenetic.cloud", "master.netcraze.cloud" })
  T.eq(keys(f.dns), { "1.1.1.1", "8.8.8.8", "9.9.9.9" }, "внутренние адреса и 127.0.0.1 — не в счёт")
  T.eq(keys(f.dns_hosts), { "dns.google" })
  T.eq(f.dns_private, true)
  T.eq(f.answers, 120, "только настоящие ответы: ошибки связи прокси считает в NX.Rcvd, а у политики ответы — через VPN")
end)

T.test("сведения KeeneticOS: нет имени, белый адрес, пустые и испорченные ответы", function()
  local f = U.facts_of(rci({ ndns = [[{"name":"","booked":"","domain":"","access":""}]] }))
  T.eq({ f.name, f.access }, {})
  f = U.facts_of(rci({ ndns = [[{"booked":"myhome","domain":"netcraze.link","access":"direct"}]] }))
  T.eq({ f.name, f.access }, { "myhome.netcraze.link", "direct" }, "домен может быть любой")
  f = U.facts_of(rci({ ndns = [[{"booked":"my home; reboot","domain":"x.link","access":"cloud"}]] }))
  T.eq(f.name, nil, "странное имя в команды не попадает")
  f = U.facts_of(rci({ ndns = [[{"booked":"a","domain":"b.link","access":"cloud","ttp":{"tunnel":{"target-remote":"5.35.2.9:443","uptime":87,"idle":0,"linger":198}}}]] }))
  T.eq(f.session, nil, "соединение уже закрыто, но ещё в списке")
  f = U.facts_of(rci({ ndns = [[{"booked":"a","domain":"b.link","access":"cloud","ttp":{"tunnel":{"target-remote":"5.35.2.9:443","uptime":600}}}]] }))
  T.eq(f.relays[#f.relays], "5.35.2.9", "единственное соединение — не массив")
  T.eq(f.session, true, "кто-то подключён через облако давно")
  f = U.facts_of({})
  T.eq({ f.relays, f.hosts, f.dns }, { {}, {}, {} })
  T.eq(U.facts_of({ ndns = json.null, cloud = 5, ["dns-proxy"] = "x" }).name, nil)
end)

T.test("адреса в интернете", function()
  for _, ip in ipairs({ "1.1.1.1", "95.213.200.1", "100.63.0.1", "172.32.0.1", "192.169.0.1", "223.255.255.255" }) do
    T.ok(U.public_ipv4(ip), ip)
  end
  for _, ip in ipairs({ "10.1.2.3", "100.64.0.1", "127.0.0.1", "169.254.1.1", "172.16.0.1", "172.31.9.9", "192.168.1.1", "0.0.0.0",
    "224.0.0.187", "255.255.255.255", "192.0.2.1", "198.18.0.1", "300.1.1.1", "1.1.1", "ya.ru", "" }) do
    T.no(U.public_ipv4(ip), ip)
  end
end)

T.test("ответ на запрос к имени роутера", function()
  local name = "myhome.keenetic.link"
  local function v(...) return U.verdict(table.concat({ ... }, "\n") .. "\n", name) end
  T.eq(v("302\tWeb server\t\thttps://myhome.keenetic.link/"), "yes", "ответил сам роутер")
  T.eq(v("200\tWeb server\t\t"), "yes")
  T.eq(v("302\tnginx\t\thttps://myhome.keenetic.link/login"), "yes", "другой веб-сервер, но ведёт на то же имя")
  T.eq(v("503\tNDM NDNS\tNot Reachable\t"), "no", "облако не видит роутер")
  T.eq(v("404\tNDM NDNS\t\t"), "no")
  T.eq(v("403\tNDM NDNS\tUnclassified (0x0e)\t"), "refused", "реле не пускает — о роутере это не говорит")
  T.eq(v("503\tNDM NDNS\t0x91\t"), "refused", "слишком много соединений — роутер на связи")
  T.eq(v("410\tNDM NDNS\tUnknown Name\t"), "refused")
  T.eq(v("302\tnginx\t\thttp://warning.example/"), "refused", "заглушка провайдера — не ответ роутера")
  T.eq(v("000\t\t\t"), nil, "никто не ответил")
  T.eq(U.verdict("", name), nil)
  T.eq(v("403\tNDM NDNS\tUnclassified (0x0e)\t", "000\t\t\t", "302\tWeb server\t\t"), "yes", "хватит одного реле")
  T.eq(v("403\tNDM NDNS\tx\t", "503\tNDM NDNS\tNot Reachable\t"), "no")
end)

T.test("ответы nslookup", function()
  local ips, ok = U.parse_nslookup("Server:    127.0.0.1\nAddress 1: 127.0.0.1 localhost\n\nName:      ndss.keenetic.ru\n"
    .. "Address 1: 85.198.119.89 vlan1846.dci\nAddress 2: 178.72.134.100\nAddress 3: 2a01:230:2:124::89\n")
  T.eq({ ips, ok }, { { "85.198.119.89", "178.72.134.100" }, true }, "BusyBox в Entware")
  ips, ok = U.parse_nslookup("Server:\t\t127.0.0.1\nAddress:\t127.0.0.1:53\n\nNon-authoritative answer:\nName:\tya.ru\nAddress: 77.88.55.242\n")
  T.eq({ ips, ok }, { { "77.88.55.242" }, true }, "полный вариант BusyBox")
  ips, ok = U.parse_nslookup("Server:    127.0.0.1\nAddress 1: 127.0.0.1 localhost\n\nnslookup: can't resolve 'x.example': Name or service not known\n")
  T.eq({ ips, ok }, { {}, true }, "имени нет, но DNS ответил")
  ips, ok = U.parse_nslookup("Server:    127.0.0.1\nAddress 1: 127.0.0.1 localhost\n\nnslookup: can't resolve 'x.ya.ru': Temporary failure in name resolution\n")
  T.eq({ ips, ok }, { {}, false })
  T.eq({ U.parse_nslookup("") }, { {}, false }, "время вышло")
end)

T.test("соединения роутера с облаком из nf_conntrack", function()
  local text = table.concat({
    "ipv4     2 udp      17 153 src=10.20.30.40 dst=82.202.218.1 sport=54474 dport=5685 packets=634 bytes=1 src=82.202.218.1 dst=10.20.30.40 sport=5685 dport=54474 [ASSURED]",
    "ipv4     2 udp      17 20 src=10.20.30.40 dst=95.213.181.1 sport=54474 dport=5683 packets=3 bytes=1 [UNREPLIED] src=95.213.181.1 dst=10.20.30.40 sport=5683 dport=54474",
    "ipv4     2 udp      17 3 src=10.20.30.40 dst=224.0.0.187 sport=5683 dport=5683 packets=1 bytes=45 [UNREPLIED] src=224.0.0.187 dst=10.20.30.40",
    "ipv4     2 tcp      6 100 ESTABLISHED src=192.168.1.50 dst=8.8.4.4 sport=40000 dport=8090 packets=3 bytes=1 src=8.8.4.4 dst=10.20.30.40",
    "ipv4     2 tcp      6 100 ESTABLISHED src=10.20.30.40 dst=77.88.8.8 sport=40000 dport=443 packets=3 bytes=1 src=77.88.8.8 dst=10.20.30.40",
  }, "\n")
  T.eq(keys(U.own_flows(text, { ["10.20.30.40"] = true })), { "82.202.218.1", "95.213.181.1" },
    "только сам роутер и только порты облака; видны и попытки без ответа")
  T.eq(U.own_flows(nil, {}), {})
end)

T.test("прямой выход в интернет и своя таблица маршрутов", function()
  T.eq(U.wan_device("default via 192.168.0.1 dev eth3  metric 1000 \n10.0.0.0/8 dev nwg0 \n", "t2s0"), "eth3")
  T.eq(U.wan_device("default dev t2s0 metric 10\ndefault dev ppp0 scope link metric 900\ndefault via 10.1.1.1 dev lte0 metric 700\n", "t2s0"), "lte0")
  T.eq(U.wan_device("default dev t2s0 scope link\n", "t2s0"), nil)
  T.eq(U.wan_device("", "t2s0"), nil)
  local ips, rule = U.parse_table("5.35.7.1 dev t2s0 scope link \n5.35.7.2 dev t2s0 scope link \n",
    "0:\tfrom all lookup local \n88:\tfrom all iif lo lookup 880 \n32766:\tfrom all lookup main \n")
  T.eq({ keys(ips), rule }, { { "5.35.7.1", "5.35.7.2" }, true })
  ips, rule = U.parse_table("", "0:\tfrom all lookup local \n88:\tfrom all lookup 8801 \n")
  T.eq({ ips, rule }, { {}, false })
end)

T.test("известные адреса: дополняются, стареют и не растут без конца", function()
  local known = {}
  local a, b = { kind = "relay", ip = "5.35.2.1" }, { kind = "dns", ip = "8.8.8.8", host = "dns.google" }
  T.ok(U.merge_known(known, { a, b }, 20000), "новые адреса — записать")
  T.no(U.merge_known(known, { a, b }, 20003), "те же — флешку не трогать")
  T.ok(U.merge_known(known, { a }, 20000 + U.REFRESH_DAYS), "давно не обновлялась отметка")
  T.eq(U.format_known(known), ("relay 5.35.2.1 %d -\ndns 8.8.8.8 20000 dns.google\n"):format(20000 + U.REFRESH_DAYS))
  T.eq(U.parse_known(U.format_known(known)), known, "файл читается обратно")
  T.ok(U.merge_known(known, { a }, 20001 + U.KEEP_DAYS))
  T.eq(#known, 1, "адрес, которого давно не видно, забыт")
  T.no(U.merge_known(known, { a }, 100), "часы после отключения питания отстают — ничего не терять")
  T.eq(#known, 1)
  local many = {}
  for i = 1, 250 do many[i] = { kind = "cloud", ip = "5.5.5." .. i } end
  U.merge_known(known, many, 20100)
  T.eq(#known, U.MAX_KNOWN)
  T.eq(U.parse_known("relay 192.168.1.1 1 -\nbad 5.5.5.5 1 -\nrelay 5.5.5.5 x -\n\0\0\0\nrelay 5.5.5.6 7 -\n"),
    { { kind = "relay", ip = "5.5.5.6", day = 7, host = "-" } }, "испорченные строки пропускаются")
end)

T.test("адреса VPN-серверов: файл и строки в /etc/hosts", function()
  local text = "45.10.20.30 vpn.example.org\n45.10.20.31 vpn.example.org\n5.35.2.9 nl.example.org\n"
  local hosts = U.parse_hosts(text .. "10.0.0.1 inner.example.org\n5.5.5.5 bad_name\n5.5.5.5 a b\nмусор\n")
  T.eq(hosts, { ["nl.example.org"] = { "5.35.2.9" }, ["vpn.example.org"] = { "45.10.20.30", "45.10.20.31" } }, "внутренние адреса и мусор — мимо")
  T.eq(U.format_hosts(hosts), "5.35.2.9 nl.example.org\n45.10.20.30 vpn.example.org\n45.10.20.31 vpn.example.org\n")
  T.eq(U.format_hosts({}), "")

  local sys = "127.0.0.1 localhost\n::1 localhost\n"
  local full = U.merge_hosts(sys, hosts)
  T.eq(full, sys .. "5.35.2.9 nl.example.org # xray-panel\n45.10.20.30 vpn.example.org # xray-panel\n45.10.20.31 vpn.example.org # xray-panel\n")
  T.eq(U.merge_hosts(full, hosts), full, "второй раз — без изменений")
  T.eq(U.merge_hosts(full, nil), sys, "убираются только свои строки")
  T.eq(U.merge_hosts(full, {}), sys)
  T.eq(U.merge_hosts("1.1.1.1 a", { ["b.example.org"] = { "5.5.5.5" } }), "1.1.1.1 a\n5.5.5.5 b.example.org # xray-panel\n", "файл без перевода строки в конце")
  T.eq(U.merge_hosts("1.1.1.1 a", nil), "1.1.1.1 a")
  T.eq(U.merge_hosts("", nil), "")
  local user = "9.9.9.9 VPN.example.org my # xray-panel здесь ни при чём\n"
  T.eq(U.merge_hosts(user, hosts), user .. "5.35.2.9 nl.example.org # xray-panel\n", "адрес, который задал пользователь, важнее")
  T.eq(U.hosts_names("# 1.1.1.1 no\n1.1.1.1\tA.example.org  b # c\n"), { ["a.example.org"] = true, b = true })

  local h = {}
  T.eq(U.merge_host(h, "a.b", {}), false, "ответа нет — прежнее не портить")
  T.eq(U.merge_host(h, "a.b", { "127.0.0.1", "10.1.1.1" }), false)
  T.eq(h, {})
  T.eq(U.merge_host(h, "a.b", { "5.5.5.1", "5.5.5.1", "5.5.5.2" }), true)
  T.eq(U.merge_host(h, "a.b", { "5.5.5.2", "5.5.5.1" }), false, "тот же ответ в другом порядке")
  T.eq(U.merge_host(h, "a.b", { "5.5.5.2" }), true, "одного адреса больше нет")
  T.eq(h["a.b"], { "5.5.5.2" })
  T.eq(U.merge_host(h, "a.b", { "5.5.5.1", "5.5.5.2", "5.5.5.3", "5.5.5.4", "5.5.5.5" }), true)
  T.eq(h["a.b"], { "5.5.5.1", "5.5.5.2", "5.5.5.3" }, "не больше трёх")
  T.eq(U.merge_host(h, "a.b", { "5.5.5.5", "5.5.5.3", "5.5.5.4", "5.5.5.2", "5.5.5.1" }), false)
  local many = {}
  for i = 1, 200 do many[i] = ("5.5.%d.%d n%d.example.org\n"):format(i // 100, i % 100 + 1, i) end
  local n = 0
  for _ in pairs(U.parse_hosts(table.concat(many))) do n = n + 1 end
  T.eq(n, U.MAX_NAMES)
end)

T.test("состояние: запись и чтение, посторонние значения отбрасываются", function()
  local st = U.parse_state("")
  T.eq({ st.cloud, st.dns, st.fails, st.outside }, { "direct", "direct", 0, "" })
  st.cloud, st.outside, st.fails, st.name, st.check_up = "vpn", "no", 3, "myhome.keenetic.link", 12345
  T.eq(U.parse_state(U.format_state(st)), st)
  st = U.parse_state("cloud=evil\nfails=abc\noutside=maybe\nname=a b\nopen_up=-\n")
  T.eq({ st.cloud, st.fails, st.outside, st.name, st.open_up }, { "direct", 0, "", "", 0 })
end)

---------------------------------------------------------------------------
-- Поведение: поддельный роутер, время идёт по секундам
---------------------------------------------------------------------------

local VPN, DNS = "45.10.20.30", "1.1.1.1"
local MIN, HOUR = 60, 3600

-- net — что происходит в сети (функции от времени в секундах с начала):
--   link(t) — облако напрямую работает, probe(t) — реле напрямую отвечают (по умолчанию то же),
--   vpn(t) — работает VPN, carries(t) — через него работает облако, dns(t) — DNS напрямую,
--   session(t) — кто-то подключён через облако, queries — устройства спрашивают DNS,
--   named — VPN-сервер задан именем: чтобы соединиться с ним, Xray каждый раз узнаёт адрес;
--   hosts — адреса, запомненные раньше; moved(t) — у сервера сменился адрес; added — когда
--   серверы появились в списке; partial(t) — DNS узнаёт напрямую только разрешённые имена (облака
--   и VPN-серверов среди них нет), gone — множество имён, которых нет нигде.
local function sim(net)
  local yes, no = function() return true end, function() return false end
  net.link = net.link or yes
  net.probe = net.probe or net.link
  net.vpn = net.vpn or yes
  net.carries = net.carries or yes
  net.dns = net.dns or yes
  net.session = net.session or no
  net.partial = net.partial or no
  net.gone = net.gone or {}
  local start = 5000
  local w = { now = start, time = 1766480000, enabled = true, st = U.parse_state(""), known = {}, events = {}, hosts = net.hosts or {} }
  local s = { w = w, t = 0, down = 0, longest = 0, outside = 0, directs = 0, dns_asked = 0, saves = 0, dns_down = 0, switches = 0 }
  local routed, linked, wait, lost_at, answers, streak, dns_streak = {}, true, 0, nil, 100, 0, 0
  local pins, pinned_at = nil, 0
  -- Роутер только что включился: связи с облаком ещё нет.
  if net.boot then linked, lost_at = false, -1000 end

  local function real_ip() return net.moved and net.moved(s.t) and "5.35.9.9" or "5.35.2.9" end
  local function vpn_ok()
    if not net.vpn(s.t) then return false end
    if not net.named then return true end
    if pins and pins[1] and s.t - pinned_at >= 5 then return pins[1] == real_ip() end
    -- Запросы к DNS идут через VPN, а ему самому нужен DNS: круг.
    return not routed[DNS] and net.dns(s.t) and not net.partial(s.t)
  end
  local function path_ok()
    if routed[RELAYS[1]] then return vpn_ok() and net.carries(s.t) end
    return net.link(s.t)
  end
  local function dns_ok()
    if routed[DNS] then return vpn_ok() end
    return net.dns(s.t)
  end
  -- Узнаёт ли DNS любые имена, а не только разрешённые.
  local function names_ok()
    return dns_ok() and (routed[DNS] or not net.partial(s.t))
  end
  local function second()
    s.t = s.t + 1
    w.now, w.time = start + s.t, w.time + 1
    -- Чтобы соединиться с облаком заново, роутеру нужно узнать адрес по имени.
    if path_ok() and (linked or not net.names_first or names_ok()) then
      wait = wait + 1
      if not linked and wait >= 17 then linked, lost_at = true, nil end -- столько роутер возвращается в облако
    else
      wait = 0
      if linked then linked, lost_at = false, s.t end
    end
    if linked then
      streak = 0
    else
      s.down, streak = s.down + 1, streak + 1
      s.longest = math.max(s.longest, streak)
    end
    if dns_ok() then
      dns_streak = 0
      if net.queries then answers = answers + 1 end
    else
      s.dns_down, dns_streak = s.dns_down + 1, dns_streak + 1
    end
  end

  function w:facts()
    if net.silent and net.silent(s.t) then return nil end
    return {
      access = net.access or "cloud", name = net.noname ~= true and "myhome.keenetic.link" or nil,
      -- KeeneticOS замечает обрыв не сразу.
      agent = (linked or s.t - lost_at < 120) and "ACTIVE" or "SEARCH",
      relays = net.norelays and {} or RELAYS, hosts = { "ndss.keenetic.ru", "master.keenetic.cloud" }, dns = net.dns_list or { [DNS] = true }, dns_hosts = {},
      session = net.session(s.t) or nil, answers = net.queries and answers or nil,
    }
  end
  function w:outside()
    s.outside = s.outside + 1
    if not vpn_ok() then return nil end
    if net.refused then return "refused" end
    return linked and "yes" or "no"
  end
  function w:tunnel() return vpn_ok() end
  function w:direct() s.directs = s.directs + 1; return net.probe(s.t) end
  function w:dns() s.dns_asked = s.dns_asked + 1; return dns_ok() end
  function w:resolve(host)
    s.asked = (s.asked or 0) + 1
    if not names_ok() or net.gone[host] then return {} end
    if host:match("^vpn%d") then return { real_ip() } end
    return { "85.198.119.89", VPN }
  end
  function w:spent() return net.slow and (s.asked or 0) % 3 * 8 or 0 end
  function w:server_names()
    local out = {}
    if s.t < (net.added or 0) then return out end
    for i = 1, (net.named or net.names) and (net.names or 2) or 0 do out[i] = "vpn" .. i .. ".example.org" end
    return out
  end
  function w:lists() return s.t < (net.added or 0) and "a1" or "b2" end
  function w:server_name() return net.named and s.t >= (net.added or 0) and "vpn1.example.org" or nil end
  function w:save_hosts() s.host_saves = (s.host_saves or 0) + 1 end
  function w:pin(on)
    local ips = on and not net.nohosts and self.hosts["vpn1.example.org"] or nil
    local was = pins and pins[1]
    if was == (ips and ips[1]) then return false end
    pins, pinned_at = ips, s.t
    return true
  end
  function w:flows() return { ["82.202.218.1"] = true } end
  function w:excluded() return { [VPN] = true } end
  function w:server_named() return net.named == true and not pins end
  function w:apply(want)
    if net.noproxy and net.noproxy(s.t) then routed = {}; return next(want) == nil end
    if (routed[RELAYS[1]] ~= nil) ~= (want[RELAYS[1]] ~= nil) then s.switches = s.switches + 1 end
    routed = want
    return true
  end
  function w:save_known() s.saves = s.saves + 1 end
  function w:event(text) self.events[#self.events + 1] = text end

  -- Прожить до времени t: круги раз в минуту, а когда нужно скоро — раз в U.SOON секунд.
  function s.run(t)
    while s.t < t do
      U.step(w)
      -- Состояние между кругами живёт в файле.
      w.st = U.parse_state(U.format_state(w.st))
      for _ = 1, w.soon and U.SOON or 60 do second() end
    end
    return s
  end
  -- Сколько секунд уже нет связи с облаком и DNS.
  function s.outage() return streak, dns_streak end
  function s.routed(ip) return routed[ip] == true end
  function s.pinned() return pins and pins[1] or nil end
  function s.forget_routes() routed = {} end
  return s
end

local function between(a, b) return function(t) return t < a or t >= b end end
local function before(a) return function(t) return t < a end end
local function after(a) return function(t) return t >= a end end
local function within(a, b) return function(t) return t >= a and t < b end end

T.test("всё работает напрямую: ничего не трогать и почти ничего не спрашивать", function()
  local s = sim({ queries = true }).run(24 * HOUR)
  T.eq({ s.down, s.switches, s.w.events }, { 0, 0, {} })
  T.ok(s.outside <= 50, "проверок снаружи за сутки: " .. s.outside)
  T.eq(s.directs, 0)
  T.eq(s.dns_asked, 1, "DNS проверяется по счётчику ответов, свой запрос — только первый")
  T.eq(s.saves, 2, "известные адреса записаны и больше не переписываются")
  T.eq(s.w.st.outside, "yes")
end)

T.test("облако закрылось на 10 часов: связь идёт через VPN, потом возвращается", function()
  local s = sim({ link = between(HOUR, 11 * HOUR) }).run(HOUR)
  s.run(HOUR + 6 * MIN)
  T.eq(s.w.st.cloud, "vpn")
  T.ok(s.down <= 5 * MIN, "без связи, секунд: " .. s.down)
  T.ok(s.routed(RELAYS[2]) and s.routed("85.198.119.89") and s.routed("82.202.218.1"), "реле, имена и найденные соединения")
  T.no(s.routed(VPN), "адрес VPN-сервера через VPN не направляется никогда")
  T.no(s.routed(DNS), "DNS работает напрямую — его не трогать")
  s.run(11 * HOUR + 50 * MIN)
  T.eq(s.w.st.cloud, "vpn", "прямой путь открыт меньше часа — рано")
  s.run(14 * HOUR)
  T.eq({ s.w.st.cloud, s.w.st.outside, s.switches }, { "direct", "yes", 2 })
  T.ok(s.down <= 6 * MIN, "без связи всего, секунд: " .. s.down)
  T.eq(#s.w.events, 2)
  T.match(s.w.events[1], "не отвечает напрямую — связь роутера с ним идёт через VPN$")
  T.match(s.w.events[2], "снова отвечает напрямую — .*около 1[01] ч")
end)

T.test("облако закрыто всегда, в том числе при включении роутера", function()
  local s = sim({ link = before(0), boot = true }).run(3 * 24 * HOUR)
  T.eq({ s.w.st.cloud, s.w.st.outside, s.switches, #s.w.events }, { "vpn", "yes", 1, 1 }, "один раз — и больше не трогать")
  T.ok(s.longest <= MIN, "после включения без связи, секунд: " .. s.longest)
  T.eq(s.longest, s.down)
  T.ok(s.outside <= 150, "проверок снаружи за трое суток: " .. s.outside)
end)

T.test("обычное включение роутера: пока он выходит на связь, не переключать", function()
  local s = sim({ boot = true, link = after(45), vpn = after(50) }).run(HOUR)
  T.eq({ s.w.st.cloud, s.switches, s.w.events, s.w.st.outside }, { "direct", 0, {}, "yes" })
end)

T.test("реле напрямую отвечают, а связь не работает: попытки вернуться — всё реже", function()
  local s = sim({ link = before(HOUR), probe = function(t) return t < HOUR or t > 2 * HOUR end }).run(72 * HOUR)
  T.eq({ s.w.st.cloud, s.w.st.outside }, { "vpn", "yes" })
  T.eq(#s.w.events, 1, "о неудачных попытках журнал молчит")
  T.ok(s.switches >= 7 and s.switches <= 15, "переключений за трое суток: " .. s.switches)
  T.ok(s.longest <= 4 * MIN, "самый долгий обрыв, секунд: " .. s.longest)
end)

T.test("облако закрыто, хотя реле по обычному порту отвечают: переключиться чуть позже", function()
  local s = sim({ link = before(HOUR), probe = function() return true end }).run(HOUR + 8 * MIN)
  T.eq({ s.w.st.cloud, s.w.st.outside }, { "vpn", "yes" })
  T.ok(s.down <= 7 * MIN, "без связи, секунд: " .. s.down)
end)

T.test("короткий обрыв: роутер вернулся в облако сам — не переключать", function()
  for _, b in ipairs({ { HOUR, 25 }, { HOUR + 90, 130 }, { HOUR + 10, 145 } }) do
    local s = sim({ link = between(b[1], b[1] + b[2]) }).run(3 * HOUR)
    T.eq({ s.w.st.cloud, s.switches, s.w.events }, { "direct", 0, {} }, "обрыв на " .. b[2] .. " с")
  end
end)

T.test("VPN пропал, а напрямую закрыто: маршруты остаются, связь вернётся вместе с VPN", function()
  local s = sim({ link = before(HOUR), vpn = between(3 * HOUR, 4 * HOUR) }).run(4 * HOUR)
  T.eq({ s.w.st.cloud, s.switches, s.w.st.outside }, { "vpn", 1, "" })
  local was = s.down
  s.run(4 * HOUR + 3 * MIN)
  T.ok(s.down - was <= 20, "после возвращения VPN без связи, секунд: " .. s.down - was)
  T.eq(s.w.st.outside, "yes")
  T.eq(#s.w.events, 1)
end)

T.test("VPN пропал, а напрямую уже можно: сразу вернуться на прямой путь", function()
  local s = sim({ link = between(HOUR, 2 * HOUR + 40 * MIN), vpn = before(3 * HOUR) }).run(3 * HOUR + 5 * MIN)
  T.eq(s.w.st.cloud, "direct")
  T.ok(s.longest <= 5 * MIN, "без связи, секунд: " .. s.longest)
  T.match(s.w.events[2], "VPN не отвечает, а облако KeenDNS доступно напрямую")
end)

T.test("VPN не помогает (например, не пропускает UDP): сказать один раз и ждать прямого пути", function()
  local s = sim({ link = between(HOUR, 9 * HOUR), carries = before(0) }).run(8 * HOUR)
  T.eq({ s.w.st.cloud, s.w.st.outside }, { "vpn", "no" })
  T.eq(#s.w.events, 1)
  T.match(s.w.events[1], "не виден снаружи ни напрямую, ни через VPN")
  T.ok(s.outside < 200, "проверок за семь часов: " .. s.outside)
  s.run(9 * HOUR + 15 * MIN)
  T.eq({ s.w.st.cloud, s.w.st.outside }, { "direct", "yes" }, "прямой путь открылся — часа не ждать")
  T.match(s.w.events[2], "снова виден снаружи")
  T.eq(#s.w.events, 2)
end)

T.test("кто-то подключён через облако: связь ему не рвать", function()
  local s = sim({ link = between(HOUR, 2 * HOUR), session = between(6 * HOUR, 6 * HOUR + 1) }).run(5 * HOUR)
  T.eq(s.w.st.cloud, "vpn", "прямой путь давно открыт, но идёт сеанс")
  s = sim({ link = between(HOUR, 2 * HOUR), session = before(5 * HOUR) }).run(6 * HOUR)
  T.eq(s.w.st.cloud, "direct", "сеанс закончился")
end)

T.test("DNS закрылся вместе с облаком: запросы идут через VPN", function()
  local s = sim({ link = between(HOUR, 9 * HOUR), dns = between(HOUR, 9 * HOUR), queries = true }).run(HOUR + 10 * MIN)
  T.eq({ s.w.st.cloud, s.w.st.dns, s.w.st.dns_ok }, { "vpn", "vpn", "yes" })
  T.ok(s.routed(DNS))
  T.ok(s.dns_down <= 5 * MIN, "без DNS, секунд: " .. s.dns_down)
  s.run(9 * HOUR + 30 * MIN)
  T.eq(s.w.st.dns, "vpn", "прямой путь открыт недавно")
  s.run(12 * HOUR)
  T.eq({ s.w.st.cloud, s.w.st.dns, s.w.st.dns_ok }, { "direct", "direct", "yes" })
  T.ok(s.dns_down <= 5 * MIN, "при возврате DNS не пропадал")
  T.eq(#s.w.events, 4)
end)

T.test("DNS: сети нет совсем, серверы с внутренними адресами, VPN-сервер задан именем", function()
  local s = sim({ link = before(HOUR), dns = before(HOUR), vpn = before(HOUR) }).run(3 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.dns_note, s.w.events }, { "direct", "vpn", {} }, "VPN тоже нет — ничего не менять")
  s = sim({ dns = before(HOUR), dns_list = {} }).run(2 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.dns_note }, { "direct", "private" })
  s = sim({ dns = before(0), named = true }).run(2 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.dns_note, s.pinned() }, { "direct", "named" }, "адрес сервера неизвестен: Xray искал бы его через самого себя")
end)

T.test("DNS закрылся, а VPN-сервер задан именем: выручают запомненные адреса", function()
  local s = sim({ named = true, dns = between(HOUR, 9 * HOUR), link = between(HOUR, 9 * HOUR), queries = true }).run(HOUR)
  T.eq({ s.w.hosts, s.host_saves }, { { ["vpn1.example.org"] = { "5.35.2.9" }, ["vpn2.example.org"] = { "5.35.2.9" } }, 1 }, "адреса узнаны заранее")
  T.eq(s.pinned(), nil, "пока DNS отвечает, в /etc/hosts их нет")
  s.run(HOUR + 8 * MIN)
  T.eq({ s.pinned(), s.w.st.dns, s.w.st.dns_ok, s.w.st.cloud, s.w.st.outside }, { "5.35.2.9", "vpn", "yes", "vpn", "yes" })
  T.ok(s.dns_down <= 5 * MIN, "без DNS, секунд: " .. s.dns_down)
  T.ok(s.down <= 7 * MIN, "без связи с облаком, секунд: " .. s.down)
  s.run(12 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.cloud, s.pinned() }, { "direct", "direct" }, "DNS снова отвечает напрямую — строки убраны")
  T.eq(s.host_saves, 1, "флешка больше не тронута")
  -- Роутер включился, когда DNS уже закрыт.
  s = sim({ named = true, boot = true, dns = before(0), link = before(0), hosts = { ["vpn1.example.org"] = { "5.35.2.9" } } }).run(6 * MIN)
  T.eq({ s.w.st.dns, s.w.st.cloud, s.w.st.outside }, { "vpn", "vpn", "yes" }, "и сразу после включения")
end)

T.test("запомненные адреса: сервер переехал, файл не записать, имён много, туннель не работает", function()
  local s = sim({ named = true, dns = before(HOUR), moved = after(3 * HOUR) }).run(2 * HOUR)
  T.eq(s.w.st.dns, "vpn")
  s.run(4 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.dns_ok, s.w.st.dns_note }, { "direct", "no", "vpn" }, "устаревший адрес не помогает — честно сказать")
  s = sim({ named = true, dns = between(HOUR, 2 * HOUR), moved = after(90 * MIN) }).run(3 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.dns_ok, s.pinned() }, { "direct", "yes" }, "DNS вернулся — туннель сразу находит новый адрес")
  s = sim({ named = true, dns = before(HOUR), nohosts = true }).run(2 * HOUR)
  T.eq(s.w.st.dns_note, "named", "записать не вышло")
  s = sim({ named = true, names = 12, slow = true }).run(20 * MIN)
  local n = 0
  for _ in pairs(s.w.hosts) do n = n + 1 end
  T.eq({ n, s.w.st.learn_pos }, { 12, 0 }, "имена узнаются частями")
  T.ok(s.asked <= 19, "каждое — один раз, а имя текущего сервера — ещё и раз в 5 минут: " .. s.asked)
  s = sim({ named = true, vpn = before(0), hosts = { ["vpn1.example.org"] = { "5.35.2.7" } } }).run(HOUR)
  T.eq(s.w.hosts["vpn1.example.org"], { "5.35.2.7" }, "туннель не работает — прежним адресам веры больше")
end)

T.test("адреса новых серверов узнаются сразу, а не на плановом круге через 6 часов", function()
  -- Подписку добавили дома, а через 10 минут роутер уже там, где DNS не отвечает.
  local s = sim({ named = true, added = HOUR, dns = between(HOUR + 10 * MIN, 9 * HOUR), link = between(HOUR + 10 * MIN, 9 * HOUR) }).run(HOUR + 3 * MIN)
  T.eq(s.w.hosts, { ["vpn1.example.org"] = { "5.35.2.9" }, ["vpn2.example.org"] = { "5.35.2.9" } })
  s.run(HOUR + 20 * MIN)
  T.eq({ s.w.st.dns, s.w.st.cloud, s.w.st.outside }, { "vpn", "vpn", "yes" }, "связь есть")
  -- При включении роутера туннель ещё не работал.
  s = sim({ named = true, vpn = after(4 * MIN) }).run(6 * MIN)
  T.eq(s.w.hosts["vpn2.example.org"], { "5.35.2.9" }, "туннель заработал — адреса узнаны")
  -- Имён много, некоторых нет нигде: остальные узнаются, и по кругу никто не спрашивается.
  s = sim({ named = true, names = 12, slow = true, added = HOUR, gone = { ["vpn1.example.org"] = true, ["vpn5.example.org"] = true } }).run(HOUR)
  local before_add = s.asked
  s.run(HOUR + 20 * MIN)
  local n = 0
  for _ in pairs(s.w.hosts) do n = n + 1 end
  T.eq({ n, s.w.st.learn_new, s.asked - before_add }, { 10, 0, 12 }, "по одному вопросу на имя")
  s.run(5 * HOUR)
  T.eq(s.host_saves <= 5, true, "записей на флешку: " .. s.host_saves)
end)

T.test("DNS отвечает, но имён VPN-серверов не узнаёт: выручают запомненные адреса", function()
  local s = sim({ named = true, queries = true, partial = within(HOUR, 5 * HOUR) }).run(HOUR)
  T.eq(s.pinned(), nil)
  s.run(HOUR + 8 * MIN)
  T.eq({ s.pinned(), s.w.st.dns, s.w.st.dns_ok }, { "5.35.2.9", "direct", "yes" }, "сам DNS работает — его не трогать")
  s.run(5 * HOUR - MIN)
  T.eq({ s.pinned(), s.w.events }, { "5.35.2.9", {} }, "и так, пока имя не найдётся")
  s.run(5 * HOUR + 7 * MIN)
  T.eq(s.pinned(), nil, "имя снова узнаётся — строки убраны")
  T.ok(s.asked <= 90, "вопросов за 5 часов: " .. s.asked)
  -- Сервер задан адресом, но запасные — именами: они понадобятся поиску.
  s = sim({ names = 3, partial = after(HOUR) }).run(HOUR + 10 * MIN)
  T.eq(s.pinned(), "5.35.2.9")
  -- Провайдер убрал имя одного из них: DNS в порядке.
  s = sim({ names = 3, hosts = { ["vpn1.example.org"] = { "5.35.2.9" }, ["vpn2.example.org"] = { "5.35.2.9" } }, gone = { ["vpn1.example.org"] = true } }).run(HOUR)
  T.eq(s.pinned(), nil)
end)

T.test("DNS отвечает, но имён облака не узнаёт: запросы к нему — через VPN", function()
  -- Роутер включился там, где открыты не все имена; само облако напрямую доступно.
  local s = sim({ boot = true, names_first = true, partial = after(0), queries = true }).run(12 * MIN)
  T.eq({ s.w.st.dns, s.w.st.outside }, { "vpn", "yes" })
  T.ok(s.down <= 9 * MIN, "без связи с облаком, секунд: " .. s.down)
  local text = table.concat(s.w.events, "\n")
  T.ok(text:find("узнают не все имена", 1, true) ~= nil, text)
  s.run(20 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.outside }, { "vpn", "yes" }, "имён напрямую всё ещё нет — назад не возвращаться")
  T.ok(s.longest <= 9 * MIN, "и связь не пропадала: " .. s.longest)
  -- Ограничение сняли.
  s = sim({ boot = true, names_first = true, partial = within(0, 3 * HOUR), queries = true }).run(12 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.cloud, s.w.st.outside }, { "direct", "direct", "yes" })
  -- Одного из имён больше нет нигде — о других это ничего не говорит.
  s = sim({ boot = true, names_first = true, partial = after(0), gone = { ["ndss.keenetic.ru"] = true } }).run(12 * MIN)
  T.eq({ s.w.st.dns, s.w.st.dns_name, s.w.st.outside }, { "vpn", "master.keenetic.cloud", "yes" })
  -- А если оно одно и не узнаётся, дело не в DNS, и VPN тут не поможет.
  s = sim({ names_first = true, link = before(HOUR), carries = before(0), gone = { ["ndss.keenetic.ru"] = true } }).run(3 * HOUR)
  T.eq({ s.w.st.dns, s.w.st.dns_ok }, { "direct", "yes" })
end)

T.test("DNS через VPN, и VPN пропал: запросы снова напрямую", function()
  local s = sim({ dns = between(HOUR, 5 * HOUR), vpn = before(3 * HOUR) }).run(2 * HOUR)
  T.eq(s.w.st.dns, "vpn")
  s.run(3 * HOUR + 5 * MIN)
  T.eq({ s.w.st.dns, s.routed(DNS) }, { "direct", false })
  s.run(5 * HOUR + 5 * MIN)
  T.eq({ s.w.st.dns, s.w.st.dns_ok }, { "direct", "yes" })
end)

T.test("нет имени KeenDNS или адрес белый: снаружи не проверять, DNS — следить", function()
  local s = sim({ noname = true, link = before(HOUR), dns = before(HOUR) }).run(3 * HOUR)
  T.eq({ s.outside, s.w.st.access, s.w.st.cloud, s.w.st.dns }, { 0, "none", "direct", "vpn" })
  s = sim({ access = "direct" }).run(3 * HOUR)
  T.eq({ s.outside, s.w.st.access }, { 0, "direct" })
end)

T.test("облако отказывает без объяснений: верить сведениям KeeneticOS", function()
  local s = sim({ refused = true, link = between(HOUR, 4 * HOUR) }).run(HOUR + 8 * MIN)
  T.eq({ s.w.st.cloud, s.w.st.outside }, { "vpn", "yes" })
  s.run(8 * HOUR)
  T.eq({ s.w.st.cloud, s.w.st.outside, #s.w.events }, { "direct", "yes", 2 })
end)

T.test("маршруты пропали (Proxy0 перезапустили, шёл поиск сервера) — вернуть на следующем круге", function()
  local s = sim({ link = before(HOUR) }).run(2 * HOUR)
  s.forget_routes()
  s.run(2 * HOUR + MIN)
  T.ok(s.routed(RELAYS[1]))
  s = sim({ link = before(HOUR), noproxy = after(0) }).run(2 * HOUR)
  T.eq({ s.w.st.cloud, s.w.events }, { "direct", {} }, "Proxy0 нет — направлять некуда")
end)

T.test("KeeneticOS не отвечает — ничего не менять; выключили в панели — убрать всё", function()
  local s = sim({ link = before(HOUR), silent = after(2 * HOUR) }).run(3 * HOUR)
  T.eq({ s.w.st.state, s.w.st.cloud, s.routed(RELAYS[1]) }, { "na", "vpn", true })
  s = sim({ link = before(HOUR) }).run(2 * HOUR)
  s.w.enabled = false
  s.run(2 * HOUR + MIN)
  T.eq({ s.w.st.state, s.w.st.cloud, s.routed(RELAYS[1]) }, { "off", "direct", false })
end)

-- Случайные обрывы: «есть» и «нет» чередуются отрезками от секунд до часов.
local function flip(p_on, long, till)
  local marks, t, on = {}, 0, math.random() < p_on
  local first = on
  while t < till do
    local len = math.random() < 0.5 and math.random() * long / 20 or math.random() * long
    t = t + math.max(5, math.floor(on and len or len * (1 - p_on) * 2))
    marks[#marks + 1], on = t, not on
  end
  return function(x)
    local v = first
    for _, m in ipairs(marks) do if x < m then break end v = not v end
    return v
  end
end

T.test("случайные обрывы: пока хоть один путь открыт, связь есть (или вернётся за 5 минут)", function()
  local till = 12 * HOUR
  for i = 1, 14 do
    math.randomseed(i)
    local net = { queries = i % 2 == 0, boot = i % 3 == 0, link = flip(0.5, 6 * HOUR, till), vpn = flip(0.9, 8 * HOUR, till) }
    net.dns = i % 2 == 0 and net.link or flip(0.6, 6 * HOUR, till)
    if i % 4 == 1 then -- реле напрямую отвечают, даже когда связь через них не работает
      local p = flip(0.5, 5 * HOUR, till)
      net.probe = function(t) return net.link(t) or p(t) end
    elseif i % 4 == 2 then
      net.carries = flip(0.8, 6 * HOUR, till)
    elseif i % 4 == 3 then
      net.session = flip(0.4, 3 * HOUR, till)
    end
    if i % 3 == 1 then -- VPN-сервер задан именем, адрес запомнен раньше
      net.named, net.hosts = true, { ["vpn1.example.org"] = { "5.35.2.9" } }
    end
    local s = sim(net)
    local since = { link = 0, vpn = 0, dns = 0, vpn_dns = 0 }
    while s.t < till do
      s.run(s.t + 1)
      local t = s.t
      since.link = net.link(t) and since.link or t
      since.vpn = net.vpn(t) and net.carries(t) and since.vpn or t
      since.dns = net.dns(t) and since.dns or t
      since.vpn_dns = net.vpn(t) and since.vpn_dns or t
      local cloud_out, dns_out = s.outage()
      cloud_out = math.min(cloud_out, t - math.min(since.link, since.vpn))
      dns_out = math.min(dns_out, t - math.min(since.dns, since.vpn_dns))
      T.ok(cloud_out <= 330, ("сценарий %d, секунда %d: без связи %d с"):format(i, t, cloud_out))
      T.ok(dns_out <= 240, ("сценарий %d, секунда %d: без DNS %d с"):format(i, t, dns_out))
      T.no(s.routed(VPN), "адрес VPN-сервера")
    end
  end
end)

---------------------------------------------------------------------------
-- Для панели
---------------------------------------------------------------------------

local function tmpdir()
  local d = os.tmpname()
  os.remove(d)
  os.execute("mkdir -p '" .. d .. "/proc'")
  T.write(d .. "/proc/uptime", "10000.00 1.00\n")
  return d
end

T.test("состояние для вкладки «Статус» и предупреждения", function()
  local d = tmpdir()
  local conf = { RUN_DIR = d, SUB_FILE = d .. "/subscription.json", PROC_DIR = d .. "/proc", UPLINK_INTERVAL = "60" }
  T.eq(U.status(conf), { interval = 60, enabled = true, state = "wait", events = {} }, "ещё не проверялось")
  T.write(d .. "/xray-panel-watchdog.log", "10:00 Xray перезапущен\n10:01 удалённый доступ: 1\n10:02 DNS: 2\n10:03 remote access: 3\n10:04 DNS: 4\n")
  local st = U.parse_state("")
  st.time, st.state, st.access, st.name, st.outside, st.checked_at = 1000, "ok", "cloud", "myhome.keenetic.link", "no", 990
  st.cloud, st.cloud_at, st.down_up, st.dns_ok, st.dns_note = "vpn", 700, 8000, "no", "private"
  T.write(d .. "/xray-panel-uplink.state", U.format_state(st))
  local s = U.status(conf, 1010)
  T.eq(s.events, { "10:02 DNS: 2", "10:03 remote access: 3", "10:04 DNS: 4" }, "последние события — только об этом")
  T.eq({ s.state, s.stale, s.outside, s.checked, s.cloud, s.cloud_since, s.down_for }, { "ok", false, false, 990, "vpn", 700, 2000 })
  local w = U.warnings(s)
  T.eq(#w, 2)
  T.match(w[1], "не виден снаружи уже около 33 мин")
  T.match(w[2], "внутренние адреса")
  i18n.set("en")
  T.match(U.warnings(s)[1], "not been visible from outside for about 33 min")
  i18n.set("ru")
  T.eq(U.status(conf, 9999).stale, true, "фоновый процесс давно не отмечался")
  T.eq(U.warnings(U.status(conf, 9999)), {})
  T.ok(U.save_prefs(conf, { enabled = false }))
  s = U.status(conf, 1010)
  T.eq({ s.interval, s.enabled, s.state, s.name }, { 60, false, "off" })
  T.ok(U.save_prefs(conf, { enabled = true }))
  T.eq(U.status(conf, 1010).state, "ok")
  conf.UPLINK_INTERVAL = "0"
  s = U.status(conf, 1010)
  T.eq({ s.interval, s.enabled, s.state }, { 0, false, "off" })
  T.eq({ U.interval({ UPLINK_INTERVAL = "5" }), U.interval({ UPLINK_INTERVAL = "x" }) }, { 30, 60 })
  os.execute("rm -r '" .. d .. "'")
end)

T.done()
