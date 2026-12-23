local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local i18n = require("i18n")
local R = require("ready")

i18n.set("ru")

-- Настройки — как у настоящего роутера (KeeneticOS 5.2.2), имена, адреса и секреты заменены.
local CONFIG = [[
! $$$ Model: Keenetic Viva
system
    set net.ipv4.ip_forward 1
    clock timezone Europe/Moscow
!
user admin
    password md5 5f4dcc3b5aa765d61d8327deb882cf99
    password nt 8846f7eaee8fb117ad06bdd830b7586c
    tag cli
    tag http
    tag sstp
!
user guest
    password md5 0123456789abcdef0123456789abcdef
    tag cifs
!
interface GigabitEthernet1
    rename ISP
    description "Домашний интернет"
    mac address factory wan
    security-level public
    ip address dhcp
    ip global 58977
    up
!
interface UsbLte0
    description "Мой модем"
    security-level public
    ip global 29488
    ping-check profile default
    ping-check restart
    up
!
interface Wireguard0
    description Работа
    security-level public
    ip global 60000
    wireguard peer c2VjcmV0c2VjcmV0c2VjcmV0c2VjcmV0c2VjcmV0c2U= !srv
        endpoint 45.10.20.30:51820
        preshared-key c2VjcmV0
    !
    down
!
interface Proxy0
    description xray
    security-level public
    ip global 7372
    proxy protocol socks5
    proxy upstream 127.0.0.1 1080
    proxy socks5-udp
    up
!
interface Bridge0
    rename Home
    security-level private
    ip address 192.168.1.1 255.255.255.0
    up
!
ping-check profile _WEBADMIN_IKE0
    host 8.8.8.8
    host google.com
    port 53
    mode connect
!
ip policy Policy0
    description "Без VPN"
    permit global ISP
    no permit global Proxy0
!
ip policy Policy1
    description VPN
    permit global Proxy0
    no permit global ISP
!
ip hotspot
    policy Home permit
    policy Guest deny
    host 02:00:00:00:00:01 permit
    host 02:00:00:00:00:01 policy Policy1
    host 02:00:00:00:00:02 policy Policy1
    host 02:00:00:00:00:03 policy Policy0
    host 02:00:00:00:00:04 deny
!
service sstp-server
components
    auto-update disable
    auto-update channel stable
!
]]

T.test("настройки KeeneticOS: только нужное, секретов нет", function()
  local c = R.parse_config(CONFIG)
  T.eq({ c.sstp, c.sstp_users, c.auto_update }, { true, 1, false })
  T.eq(c.ifaces.GigabitEthernet1, { id = "GigabitEthernet1", name = "ISP", title = "Домашний интернет", public = true, priority = 58977, up = true })
  T.eq(c.ifaces.UsbLte0.check, "default")
  T.eq(c.ifaces.Wireguard0.up, nil, "«up» вложенного раздела и выключенное подключение не путаются")
  T.eq({ c.ifaces.Proxy0.udp, c.ifaces.Proxy0.upstream }, { true, "127.0.0.1:1080" })
  T.eq(c.profiles._WEBADMIN_IKE0, { "8.8.8.8", "google.com" })
  T.eq({ c.policies.Policy0.permit.Proxy0, c.policies.Policy1.permit.Proxy0, c.policies.Policy1.title }, { nil, true, "VPN" })
  T.eq({ c.hosts, c.nets }, { { Policy0 = 1, Policy1 = 2 }, { permit = 1, deny = 1 } })
  local function walk(t)
    for k, v in pairs(t) do
      if type(v) == "table" then walk(v) end
      for _, secret in ipairs({ "5f4dcc3b", "8846f7ea", "c2VjcmV0", "45.10.20.30", "02:00:00" }) do
        T.ok(not (tostring(k) .. " " .. tostring(v)):find(secret, 1, true), secret)
      end
    end
  end
  walk(c)
  c = R.parse_config((CONFIG:gsub("    auto%-update disable\n", ""):gsub("ip global 58977", "ip global auto"):gsub("\n", "\r\n")))
  T.eq({ c.auto_update, c.ifaces.GigabitEthernet1.priority }, { true, nil })
  T.eq(R.parse_config("").ifaces, {})
end)

T.test("узлы Ping Check из ответа роутера", function()
  T.eq(R.check_hosts({ pingcheck = { profile = "default", host = { "ya.ru", "vk.com" } } }), { default = { "ya.ru", "vk.com" } })
  T.eq(R.check_hosts({ pingcheck = { { profile = "default" }, { profile = "x", host = "a.example" } } }), { x = { "a.example" } })
  T.eq(R.check_hosts(nil), {})
  T.eq(R.check_hosts({ pingcheck = "" }), {})
end)

local function facts(over)
  local f = {
    proxy = "Proxy0", init = "/opt/etc/init.d/S24xray", init_exists = true, autostart = true, watchdog = true, guard_stale = false,
    disk = { fs = "ext4", readonly = false, errors = 0 }, free_mb = 5000, failover = true, spare_hosts = 4,
    has_sub = true, auto_update = true, days_left = 60, uplink = true,
    link = { name = "myhome.keenetic.link", access = "cloud", outside = true, dns = 2 },
    os = R.parse_config(CONFIG), check_hosts = { default = { "ya.ru", "vk.com", "dzen.ru" } }, certificate = true,
  }
  for k, v in pairs(over or {}) do if v == json.null then f[k] = nil else f[k] = v end end
  return f
end
-- Замечания (не ok) одной строкой на каждое.
local function issues(f)
  local out = {}
  for _, i in ipairs(R.judge(f)) do
    if i.level ~= "ok" then
      out[#out + 1] = i.level .. ": " .. i.text
      T.ok(i.hint and #i.hint > 10, "у замечания есть совет: " .. i.text)
    end
  end
  return out
end
local function config(from, to)
  local text, n = CONFIG:gsub(from, to)
  assert(n > 0, from)
  return R.parse_config(text)
end

T.test("всё в порядке — замечаний нет", function()
  T.eq(issues(facts()), {})
  T.ok(#R.judge(facts()) >= 10)
  T.eq(issues(facts({ has_sub = false, auto_update = false, days_left = json.null })), {}, "без подписки, со своими серверами")
  T.eq(issues(facts({ link = { name = "a.b.link", access = "direct", dns = 1 } })), {}, "белый адрес, прямой доступ")
end)

T.test("замечания: Xray, накопитель, серверы", function()
  T.eq(issues(facts({ autostart = false })), { "bad: Xray не запустится после перезагрузки роутера" })
  T.eq(issues(facts({ autostart = false, init_exists = false })), { "bad: Xray не запустится после перезагрузки роутера" })
  T.eq(issues(facts({ watchdog = false })), { "bad: Сторож Xray выключен" })
  T.eq(issues(facts({ guard_stale = true })), { "bad: Фоновый процесс панели не работает" })
  T.eq(issues(facts({ disk = { fs = "ext4", readonly = true } })), { "bad: Накопитель с Entware доступен только для чтения" })
  T.eq(issues(facts({ disk = { fs = "ext4", errors = 3 } })), { "warn: На накопителе с Entware есть ошибки файловой системы" })
  T.eq(issues(facts({ free_mb = 4 })), { "warn: На накопителе с Entware мало места: 4 МБ" })
  local f = facts({ failover = false, failover_why = "других серверов нет" })
  T.eq(issues(f), { "bad: Автопереключение не сработает" })
  for _, i in ipairs(R.judge(f)) do if i.level == "bad" then T.match(i.hint, "^Причина: других серверов нет%. ") end end
  T.eq(issues(facts({ spare_hosts = 0 })), { "warn: Все запасные серверы — на том же адресе, что и текущий" })
  T.eq(issues(facts({ spare_hosts = 1 })), { "warn: Запасной сервер только один" })
  T.eq(issues(facts({ auto_update = false })), { "warn: Список серверов сам не обновляется" })
  T.eq(issues(facts({ days_left = 5 })), { "warn: Подписка закончится через 5 дн." })
  T.eq(issues(facts({ days_left = -2 })), { "bad: Срок действия подписки закончился" })
end)

T.test("замечания: удалённый доступ и DNS", function()
  local function link(over)
    local l = { name = "myhome.keenetic.link", access = "cloud", outside = true, dns = 2 }
    for k, v in pairs(over) do if v == json.null then l[k] = nil else l[k] = v end end
    return l
  end
  T.eq(issues(facts({ link = link({ name = json.null, access = json.null, outside = json.null }) })), { "warn: У роутера нет имени KeenDNS" })
  T.eq(issues(facts({ link = link({ access = "direct", private = true }) })), { "bad: Включён прямой доступ, но у роутера внутренний адрес" })
  T.eq(issues(facts({ link = link({ outside = false }) })), { "bad: Сейчас роутер не виден снаружи" })
  T.eq(issues(facts({ uplink = false })), { "bad: Панель не следит за связью самого роутера" })
  T.eq(issues(facts({ link = link({ dns = 0 }) })), { "warn: У роутера только DNS-серверы с внутренними адресами" })
  T.eq(issues(facts({ link = link({ names = 6, remembered = 2 }) })), { "warn: Адреса VPN-серверов ещё не запомнены: 2 из 6" })
  T.eq(issues(facts({ link = link({ names = 6, remembered = 5 }) })), {}, "одного из имён может и не быть")
  T.eq(issues(facts({ link = link({ names = 6, remembered = 0 }), uplink = false })), { "bad: Панель не следит за связью самого роутера" })
end)

T.test("замечания: настройки KeeneticOS", function()
  T.eq(issues(facts({ os = json.null })), { "warn: KeeneticOS не ответила, её настройки не проверены" })
  T.eq(issues(facts({ link = json.null })), { "warn: KeeneticOS не ответила, её настройки не проверены" })
  T.eq(issues(facts({ os = config("service sstp%-server\n", "") })), { "warn: Сервер SSTP выключен" })
  T.eq(issues(facts({ os = config("service sstp%-server\n", "service oc-server\n") })), {}, "вместо него — OpenConnect")
  T.eq(issues(facts({ os = config("service sstp%-server\n", ""), link = { name = "a.b.link", access = "direct", dns = 1 } })), {}, "прямой доступ: годится любой VPN-сервер")
  T.eq(issues(facts({ os = config("    tag sstp\n", "") })), { "warn: Сервер SSTP включён, но подключаться к нему некому" })
  T.eq(issues(facts({ certificate = false })), { "warn: Для сервера SSTP нет сертификата" })
  T.eq(issues(facts({ os = config("interface Proxy0", "interface Proxy1") })), { "bad: Нет подключения Proxy0" })
  T.eq(issues(facts({ os = config("(proxy socks5%-udp\n)    up\n", "%1    down\n") })), { "bad: Подключение Proxy0 выключено" })
  T.eq(issues(facts({ os = config("    proxy socks5%-udp\n", "") })), { "warn: В Proxy0 не включён UDP" })
  T.eq(issues(facts({ os = config("ip global 7372", "ip global 59000") })), { "bad: Proxy0 стоит выше подключения «Домашний интернет»" }, "одного замечания хватит")
  T.eq(issues(facts({ os = config("ip global 7372", "ip global 40000") })), { "bad: Proxy0 стоит выше подключения «Мой модем»" }, "резервный модем ниже Proxy0")
  T.eq(issues(facts({ os = config("ip global 7372", "ip global auto") })), {}, "порядок неизвестен — не гадать")
  T.eq(issues(facts({ os = config("ip global 60000\n    wireguard peer (.-)    down", "ip global 100\n    wireguard peer %1    up") })), {}, "туннель ниже Proxy0 не мешает")
  T.eq(issues(facts({ os = config("    permit global Proxy0\n", "    no permit global Proxy0\n") })), { "warn: Ни в одной политике не отмечен Proxy0" })
  T.eq(issues(facts({ os = config("(host 02:00:00:00:00:0[12] policy) Policy1", "%1 Policy0") })), { "warn: В политике «VPN» нет устройств" })
  T.eq(issues(facts({ os = R.parse_config((CONFIG:gsub("(host %S+) policy Policy1", "%1 permit"):gsub("policy Home permit", "policy Home Policy1"))) })), {}, "политика назначена сегменту")
  local devices
  for _, i in ipairs(R.judge(facts())) do devices = devices or i.text:match("^Через VPN выходят в интернет устройства: (%d+)$") end
  T.eq(devices, "2")
  T.eq(issues(facts({ os = config("    auto%-update disable\n", "") })), { "warn: KeeneticOS обновляется сама" })
end)

T.test("замечания: проверка интернета (Ping Check)", function()
  local f = facts({ check_hosts = { default = { "google.com", "facebook.com" } } })
  T.eq(issues(f), { "warn: Подключение «Мой модем» проверяется по узлам: google.com, facebook.com" })
  for _, i in ipairs(R.judge(f)) do if i.level == "warn" then T.match(i.hint, "перезагружать модем") end end
  T.eq(issues(facts({ check_hosts = { default = { "google.com", "www.ya.ru" } } })), {}, "хватает одного надёжного узла")
  T.eq(issues(facts({ check_hosts = { default = { "notya.ru" } } })), { "warn: Подключение «Мой модем» проверяется по узлам: notya.ru" })
  T.eq(issues(facts({ check_hosts = {} })), {}, "узлы неизвестны — не пугать")
  T.eq(issues(facts({ os = config("    ping%-check profile default\n", "") })), { "warn: Для модема «Мой модем» не включена проверка интернета" })
  T.eq(issues(facts({ os = config("    ping%-check profile default\n    ping%-check restart\n    up", "    down") })), {}, "модем выключен")
  f = facts({ os = config("(interface GigabitEthernet1\n)", "%1    ping-check profile _WEBADMIN_IKE0\n") })
  T.eq(issues(f), { "warn: Подключение «Домашний интернет» проверяется по узлам: 8.8.8.8, google.com" }, "узлы — из настроек профиля")
  for _, i in ipairs(R.judge(f)) do if i.level == "warn" then T.no(i.hint:find("модем", 1, true), "это не модем") end end
end)

T.test("по-английски", function()
  i18n.set("en")
  local n = 0
  for _, i in ipairs(R.judge(facts({ autostart = false, failover = false, failover_why = "x", certificate = false,
    link = { dns = 0 }, uplink = false, check_hosts = { default = { "google.com" } }, os = config('"Мой модем"', "Modem") }))) do
    n = n + 1
    T.ok(not (i.text .. (i.hint or "")):find("[\208\209]"), "русские буквы: " .. i.text .. " / " .. tostring(i.hint))
  end
  T.match(issues(facts({ link = { name = "a.b.link", access = "cloud", outside = true, dns = 1, names = 3, remembered = 0 },
    os = config('"Мой модем"', "Modem") }))[1], "^warn: VPN server addresses are not remembered yet: 0 of 3$")
  i18n.set("ru")
  T.ok(n > 10)
end)

T.done()
