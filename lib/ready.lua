-- ready.lua — готов ли роутер работать без присмотра: что помешает ему самому вернуть связь, когда
-- рядом никого нет. Кнопка «Проверить готовность» на вкладке «Статус» (GET /ready). Только чтение.
--
-- M.facts собирает сведения, M.judge решает — без обращений к системе. Настройки KeeneticOS берутся
-- из show running-config: её формат постоянен (настройки переносятся между версиями), а в ответах
-- других команд есть не всё. В ней же лежат пароли и ключи, поэтому M.parse_config оставляет только
-- нужные строки, а остальной текст сразу забывается и никуда не попадает.

local util = require("util")
local ndm = require("ndm")
local xray = require("xray")
local sub = require("sub")
local uplink = require("uplink")
local sysinfo = require("sysinfo")
local L = require("i18n").L

local M = {}

-- KeeneticOS отдаёт настройки несколько секунд, на занятом роутере — дольше.
M.CONFIG_LIMIT = 25
-- За сколько дней предупреждать об окончании подписки: на удалённом роутере продлить её в последний
-- момент труднее. И сколько места на накопителе уже мало, МБ.
M.EXPIRE_DAYS = 14
M.FREE_MB = 10

-- Модем: такие имена KeeneticOS даёт подключениям через USB-модем и встроенный модем.
local MODEMS = { "^UsbLte", "^UsbQmi", "^UsbModem", "^CdcEthernet", "^UsbEthernet", "^Yota" }
-- Подключения, которые сами идут поверх других: выше или ниже них Proxy0 — не важно.
local TUNNELS = { "^Proxy", "^Wireguard", "^OpenVPN", "^OpenConnect", "^SSTP", "^L2TP", "^PPTP", "^IKE", "^IPIP", "^Gre", "^EoIP", "^ZeroTier", "^OpkgTun" }
-- Узлы, по которым удобно судить, есть ли интернет: крупные сайты, доступные у всех операторов.
local STEADY = { "ya.ru", "yandex.ru", "vk.com", "vk.ru", "dzen.ru", "mail.ru", "ok.ru", "gosuslugi.ru" }

---------------------------------------------------------------------------
-- Разбор
---------------------------------------------------------------------------

local function unquote(s) return s and (s:match('^"(.*)"$') or s) end

--- show running-config → { ifaces = { [id] = {…} }, profiles = { [имя] = { узлы } }, policies =
--- { [id] = { permit = { [подключение] = true } } }, hosts и nets — сколько устройств и сегментов
--- назначено политике, sstp — сервер SSTP включён (sstp_users — сколько пользователей к нему
--- допущено), oc — сервер OpenConnect, auto_update — KeeneticOS обновляется сама }.
function M.parse_config(text)
  local c = { ifaces = {}, profiles = {}, policies = {}, hosts = {}, nets = {}, sstp = false, sstp_users = 0, oc = false, auto_update = true }
  local kind, cur
  for line in (text or ""):gmatch("[^\r\n]+") do
    local rest = line:match("^%s*(.-)%s*$")
    if not line:find("^%s") then
      kind, cur = rest:match("^%S+"), nil
      if kind == "interface" then
        local id = rest:match("^interface (%S+)$")
        cur = id and { id = id } or nil
        if id then c.ifaces[id] = cur end
      elseif kind == "ping-check" then
        local name = rest:match("^ping%-check profile (%S+)$")
        cur = name and {} or nil
        if name then c.profiles[name] = cur end
      elseif kind == "ip" then
        local id = rest:match("^ip policy (%S+)$")
        kind = id and "ip policy" or rest
        cur = id and { id = id, permit = {} } or nil
        if id then c.policies[id] = cur end
      elseif rest == "service sstp-server" then
        c.sstp = true
      elseif rest:find("^service oc") or rest:find("^service openconnect") then
        -- На тестовом роутере этого компонента нет: точное имя службы не проверено.
        c.oc = true
      end
    elseif kind == "interface" and cur then
      if rest == "up" then
        cur.up = true
      elseif rest == "security-level public" then
        cur.public = true
      elseif rest == "proxy socks5-udp" then
        cur.udp = true
      elseif rest:find("^ip global ") then
        -- Место в политике по умолчанию: больше — выше. Вместо числа бывает auto.
        cur.priority = tonumber(rest:match("^ip global (%d+)$"))
      elseif rest:find("^ping%-check profile ") then
        cur.check = rest:match("(%S+)$")
      elseif rest:find("^proxy upstream ") then
        cur.upstream = table.concat({ rest:match("^proxy upstream (%S+) (%d+)") }, ":")
      elseif rest:find("^description ") then
        cur.title = unquote(rest:match("^description (.+)$"))
      elseif rest:find("^rename ") then
        cur.name = rest:match("^rename (%S+)$")
      end
    elseif kind == "ping-check" and cur then
      local host = rest:match("^host (%S+)$") or rest:match("^uri %a+://([^/:%s]+)")
      if host then cur[#cur + 1] = host end
    elseif kind == "ip policy" then
      local id = rest:match("^permit global (%S+)$")
      if id then cur.permit[id] = true end
      if rest:find("^description ") then cur.title = unquote(rest:match("^description (.+)$")) end
    elseif kind == "ip hotspot" then
      -- «host MAC policy Policy1» и «policy Home Policy1»; вместо политики бывает permit или deny.
      local id = rest:match("^host %S+ policy (%S+)$")
      if id then c.hosts[id] = (c.hosts[id] or 0) + 1 end
      id = rest:match("^policy %S+ (%S+)$")
      if id then c.nets[id] = (c.nets[id] or 0) + 1 end
    elseif kind == "user" then
      if rest == "tag sstp" then c.sstp_users = c.sstp_users + 1 end
    elseif kind == "components" then
      if rest == "auto-update disable" then c.auto_update = false end
    end
  end
  return c
end

--- Узлы профилей Ping Check из ответа show ping-check: в настройках нет узлов встроенного профиля.
function M.check_hosts(answer)
  local out = {}
  local list = type(answer) == "table" and answer.pingcheck
  if type(list) ~= "table" then return out end
  if #list == 0 then list = { list } end
  for _, p in ipairs(list) do
    if type(p) == "table" and type(p.profile) == "string" and p.host then
      out[p.profile] = type(p.host) == "table" and p.host or { p.host }
    end
  end
  return out
end

local function id_matches(i, list)
  for _, p in ipairs(list) do if i.id:find(p) then return true end end
  return false
end

local function is_steady(host)
  host = host:lower()
  for _, h in ipairs(STEADY) do
    if host == h or host:sub(-#h - 1) == "." .. h then return true end
  end
  return false
end

-- Подключение — как оно названо в веб-интерфейсе.
local function name(i)
  local t = i.title or i.name or i.id
  return L("«" .. t .. "»", "“" .. t .. "”")
end

---------------------------------------------------------------------------
-- Решение
---------------------------------------------------------------------------

--- Сведения (M.facts) → список { level, text, hint }: level — bad (без этого связь сама не вернётся),
--- warn (стоит поправить), ok.
function M.judge(f)
  local out = {}
  local function add(level, text, hint) out[#out + 1] = { level = level, text = text, hint = hint } end

  -- Роутер и Xray после включения -----------------------------------------
  if f.autostart then
    add("ok", L("Xray запускается вместе с роутером", "Xray starts together with the router"))
  else
    add("bad", L("Xray не запустится после перезагрузки роутера", "Xray will not start after a router reboot"),
      f.init_exists and (L("В скрипте %s должно быть ENABLED=yes и право на выполнение (chmod 755).", "The script %s must have ENABLED=yes and be executable (chmod 755).")):format(f.init)
        or L("Нет скрипта запуска. Панель создаст его на вкладке «Обновления».", "The startup script is missing. The panel will create it on the “Updates” tab."))
  end
  if not f.watchdog then
    add("bad", L("Сторож Xray выключен", "The Xray watchdog is off"),
      L("Если Xray остановится, перезапустить его будет некому. Уберите WATCHDOG_INTERVAL=0 из panel.conf.", "If Xray stops, nothing will restart it. Remove WATCHDOG_INTERVAL=0 from panel.conf."))
  elseif f.guard_stale then
    add("bad", L("Фоновый процесс панели не работает", "The panel's background process is not running"),
      L("Перезапустите панель: /opt/etc/init.d/S85xray-panel restart", "Restart the panel: /opt/etc/init.d/S85xray-panel restart"))
  else
    add("ok", L("Сторож следит за Xray", "The watchdog is watching Xray"))
  end
  if f.disk then
    if f.disk.readonly then
      add("bad", L("Накопитель с Entware доступен только для чтения", "The Entware drive is read-only"),
        L("Перезагрузите роутер; если не поможет — проверьте накопитель на компьютере.", "Reboot the router; if that does not help, check the drive on a computer."))
    elseif (f.disk.errors or 0) > 0 then
      add("warn", L("На накопителе с Entware есть ошибки файловой системы", "The Entware drive has file system errors"),
        L("Проверьте его на компьютере, пока он рядом: после следующего отключения питания роутер может не прочитать его.", "Check it on a computer while it is at hand: after the next power outage the router may fail to read it."))
    elseif f.free_mb and f.free_mb < M.FREE_MB then
      add("warn", (L("На накопителе с Entware мало места: %d МБ", "The Entware drive is almost full: %d MB left")):format(f.free_mb),
        L("Панель не сможет сохранить новый список серверов и настройки. Удалите лишнее.", "The panel will not be able to save a new server list or settings. Delete what you do not need."))
    else
      add("ok", L("Накопитель с Entware исправен", "The Entware drive is fine"))
    end
  end

  -- Запасные серверы -------------------------------------------------------
  if not f.failover then
    add("bad", L("Автопереключение не сработает", "Failover will not work"), L("Причина: ", "Reason: ") .. (f.failover_why or "?") .. ". "
      .. L("Настройка — на вкладке «Серверы», в разделе «Автоматически».", "See “Automatically” on the “Servers” tab."))
  elseif f.spare_hosts == 0 then
    add("warn", L("Все запасные серверы — на том же адресе, что и текущий", "All spare servers have the same address as the current one"),
      L("Если этот адрес перестанет отвечать, переключиться будет не на что. Добавьте на вкладке «Серверы» сервер с другим адресом.", "If that address stops responding, there will be nothing to switch to. Add a server with another address on the “Servers” tab."))
  elseif f.spare_hosts == 1 then
    add("warn", L("Запасной сервер только один", "There is only one spare server"),
      L("Лучше, когда их несколько, и хотя бы один — у другого провайдера. Добавить сервер можно на вкладке «Серверы».", "Several are better, at least one of them from another provider. You can add a server on the “Servers” tab."))
  else
    add("ok", (L("Автопереключение включено, адресов запасных серверов: %d", "Failover is on, addresses of spare servers: %d")):format(f.spare_hosts))
  end
  if f.has_sub then
    if not f.auto_update then
      add("warn", L("Список серверов сам не обновляется", "The server list is not updated automatically"),
        L("Провайдер время от времени меняет серверы. Включите обновление на вкладке «Серверы», в разделе «Автоматически».", "The provider changes servers from time to time. Turn on updates on the “Servers” tab, under “Automatically”."))
    end
    if f.days_left and f.days_left < 0 then
      add("bad", L("Срок действия подписки закончился", "The subscription has expired"), L("Продлите её у провайдера.", "Renew it with the provider."))
    elseif f.days_left and f.days_left < M.EXPIRE_DAYS then
      add("warn", (L("Подписка закончится через %d дн.", "The subscription expires in %d days")):format(f.days_left),
        L("Продлите её заранее: без VPN роутер может оказаться недоступен и для вас.", "Renew it in advance: without the VPN you may lose access to the router too."))
    elseif f.auto_update then
      add("ok", L("Подписка действует и обновляется сама", "The subscription is active and updated automatically"))
    end
  end

  -- Удалённый доступ и DNS -------------------------------------------------
  local link = f.link
  if link then
    if not link.name then
      add("warn", L("У роутера нет имени KeenDNS", "The router has no KeenDNS name"),
        L("Без него к роутеру с мобильным интернетом издалека не подключиться. Задайте имя: «Сетевые правила» → «Доменное имя», режим «Через облако».", "Without it you cannot connect remotely to a router on mobile internet. Set a name: “Network Rules” → “Domain Name”, “Cloud access” mode."))
    elseif link.access == "direct" and link.private then
      add("bad", L("Включён прямой доступ, но у роутера внутренний адрес", "Direct access is on, but the router has a private address"),
        L("Снаружи он не виден. Выберите режим «Через облако»: «Сетевые правила» → «Доменное имя».", "It is not visible from outside. Choose the “Cloud access” mode: “Network Rules” → “Domain Name”."))
    elseif link.outside == false then
      add("bad", L("Сейчас роутер не виден снаружи", "The router is not visible from outside now"), L("Подробности — в разделе «Удалённый доступ» выше.", "See “Remote access” above."))
    else
      add("ok", L("Имя KeenDNS есть", "The KeenDNS name is set") .. (link.outside and L(", роутер виден снаружи", ", the router is visible from outside") or ""))
    end
    if not f.uplink and (link.access == "cloud" or not link.name) then
      add("bad", L("Панель не следит за связью самого роутера", "The panel does not watch the router's own connections"),
        L("Если облако KeenDNS или DNS-серверы перестанут отвечать напрямую, роутер пропадёт из виду. Отметьте «Если напрямую не работает — вести через VPN» в разделе «Удалённый доступ» (и уберите UPLINK_INTERVAL=0 из panel.conf, если оно там есть).",
          "If the KeenDNS cloud or the DNS servers stop responding directly, the router will drop out of sight. Select “If the direct path does not work, use the VPN” under “Remote access” (and remove UPLINK_INTERVAL=0 from panel.conf if it is there)."))
    end
    if link.dns == 0 then
      add("warn", L("У роутера только DNS-серверы с внутренними адресами", "The router only has DNS servers with private addresses"),
        L("Их выдают модем или провайдер. Если они перестанут отвечать, провести запросы через VPN нельзя. Добавьте сервер с обычным адресом: «Интернет-фильтры» → «Настройка DNS».", "They come from the modem or the provider. If they stop responding, requests to them cannot go through the VPN. Add a server with a public address: “Internet Safety” → “DNS Configuration”."))
    elseif f.uplink then
      add("ok", L("Если DNS или облако перестанут отвечать напрямую, запросы пойдут через VPN", "If DNS or the cloud stop responding directly, requests will go through the VPN"))
    end
    if f.uplink and (link.names or 0) > 0 then
      if link.remembered * 2 < link.names then
        add("warn", (L("Адреса VPN-серверов ещё не запомнены: %d из %d", "VPN server addresses are not remembered yet: %d of %d")):format(link.remembered, link.names),
          L("Серверы заданы именами, и если DNS откажет, найти их помогут только запомненные адреса. Панель запоминает их сама за несколько минут, когда VPN работает. Проверьте ещё раз, прежде чем оставлять роутер без присмотра.",
            "The servers are set by name, and if DNS fails, only the remembered addresses will help to find them. The panel remembers them by itself within a few minutes while the VPN works. Check again before leaving the router unattended."))
      else
        add("ok", (L("Адреса VPN-серверов запомнены на случай отказа DNS: %d из %d", "VPN server addresses are remembered in case DNS fails: %d of %d")):format(link.remembered, link.names))
      end
    end
  end

  -- Настройки KeeneticOS ---------------------------------------------------
  local c = f.os
  if not c or not link then
    add("warn", L("KeeneticOS не ответила, её настройки не проверены", "KeeneticOS did not answer, its settings were not checked"), L("Попробуйте ещё раз через минуту.", "Try again in a minute."))
  end
  if not c then return out end
  if not c.sstp then
    -- Прямой доступ: подключаться можно и любым другим VPN-сервером.
    if c.oc then
      add("ok", L("Сервер OpenConnect включён", "The OpenConnect server is on"))
    elseif not (link and link.access == "direct") then
      add("warn", L("Сервер SSTP выключен", "The SSTP server is off"),
        L("Через облако KeenDNS к домашней сети роутера подключаются по SSTP. Включите его: «Управление» → «Приложения» → «VPN-сервер SSTP».", "SSTP is how you connect to the router's home network through the KeenDNS cloud. Turn it on: “Management” → “Applications” → “SSTP VPN Server”."))
    end
  elseif c.sstp_users == 0 then
    add("warn", L("Сервер SSTP включён, но подключаться к нему некому", "The SSTP server is on, but no user may connect to it"),
      L("Разрешите доступ своему пользователю: «Управление» → «Пользователи и доступ».", "Allow access for your user: “Management” → “Users and Access”."))
  elseif f.certificate == false then
    add("warn", L("Для сервера SSTP нет сертификата", "There is no certificate for the SSTP server"),
      L("Без него устройства откажутся подключаться. KeeneticOS получает его сама, когда у роутера есть имя KeenDNS и интернет.", "Devices will refuse to connect without it. KeeneticOS obtains it by itself when the router has a KeenDNS name and internet access."))
  else
    add("ok", L("Сервер SSTP включён, пользователь для него есть", "The SSTP server is on and has a user"))
  end

  local ifaces = {}
  for _, i in pairs(c.ifaces) do ifaces[#ifaces + 1] = i end
  table.sort(ifaces, function(a, b) return a.id < b.id end)
  local proxy = c.ifaces[f.proxy]
  if not proxy or not proxy.up then
    add("bad", proxy and (L("Подключение %s выключено", "The %s connection is off")):format(f.proxy) or (L("Нет подключения %s", "There is no %s connection")):format(f.proxy),
      L("Без него трафик не попадает в Xray: «Интернет» → «Другие подключения» → «Прокси-подключения».", "Without it traffic does not reach Xray: “Internet” → “Other Connections” → “Proxy Connections”."))
  else
    -- Подключения к интернету, которые в политике по умолчанию стоят ниже Proxy0. Одного достаточно:
    -- когда останется только оно (резервный модем), роутер выберет Proxy0.
    for _, i in ipairs(ifaces) do
      if i.up and i.public and i.priority and proxy.priority and i.priority < proxy.priority and not id_matches(i, TUNNELS) then
        add("bad", (L("%s стоит выше подключения %s", "%s is above the %s connection")):format(f.proxy, name(i)),
          (L("По «Политике по умолчанию» в интернет выходит и сам роутер. Когда %s окажется единственным подключением, Xray пойдёт к VPN-серверу через %s, то есть через самого себя, и интернет пропадёт. Поставьте %s последним: «Приоритеты подключений» → «Политика по умолчанию».",
            "The router itself uses the “Default policy” to access the internet. When %s is the only connection left, Xray will go to the VPN server through %s, that is, through itself, and the internet will be lost. Put %s last: “Connection Policies” → “Default policy”.")):format(name(i), f.proxy, f.proxy))
        break
      end
    end
    local policy, hosts, nets = nil, 0, 0
    for id, p in pairs(c.policies) do
      if p.permit[f.proxy] then
        hosts, nets = hosts + (c.hosts[id] or 0), nets + (c.nets[id] or 0)
        if not policy or id < policy.id then policy = p end
      end
    end
    if not policy then
      add("warn", (L("Ни в одной политике не отмечен %s", "%s is not selected in any policy")):format(f.proxy),
        (L("Все устройства выходят в интернет мимо VPN. Создайте политику, отметьте в ней только %s и назначьте её устройствам: «Приоритеты подключений».", "All devices access the internet without the VPN. Create a policy, select only %s in it and assign it to devices: “Connection Policies”.")):format(f.proxy))
    elseif hosts + nets == 0 then
      add("warn", (L("В политике %s нет устройств", "There are no devices in the %s policy")):format(name(policy)),
        L("Все устройства выходят в интернет мимо VPN. Добавьте те, которым он нужен: «Приоритеты подключений» → «Применение политик».", "All devices access the internet without the VPN. Add those that need it: “Connection Policies” → “Policy Bindings”."))
    elseif nets > 0 then
      add("ok", L("Через VPN выходит в интернет весь сегмент сети", "An entire network segment accesses the internet through the VPN"))
    else
      add("ok", (L("Через VPN выходят в интернет устройства: %d", "Devices that access the internet through the VPN: %d")):format(hosts))
    end
    if not proxy.udp then
      add("warn", (L("В %s не включён UDP", "UDP is not enabled in %s")):format(f.proxy),
        (L("Без него через VPN не пройдут звонки и обычные запросы DNS. Включается по SSH двумя командами: ndmc -c 'interface %s proxy socks5-udp' и ndmc -c 'system configuration save'", "Without it calls and plain DNS requests cannot go through the VPN. Turn it on over SSH with two commands: ndmc -c 'interface %s proxy socks5-udp' and ndmc -c 'system configuration save'")):format(f.proxy))
    else
      add("ok", (L("%s включён, UDP работает", "%s is on, UDP is enabled")):format(f.proxy))
    end
  end

  for _, i in ipairs(ifaces) do
    if i.up and not i.check and id_matches(i, MODEMS) then
      add("warn", (L("Для модема %s не включена проверка интернета", "The internet check is not enabled for the %s modem")):format(name(i)),
        L("Если модем зависнет, перезагрузить его будет некому. Включите в его настройках «Проверка доступности интернета (Ping Check)» и «Перезагружать модем».", "If the modem hangs, nobody will be there to reboot it. Enable “Check the Availability of the Internet (Ping Check)” and “Reboot modem” in its settings."))
    elseif i.up and i.check and i.id ~= f.proxy then
      local hosts = c.profiles[i.check] or {}
      if #hosts == 0 then hosts = f.check_hosts[i.check] or {} end
      local steady = #hosts == 0
      for _, h in ipairs(hosts) do steady = steady or is_steady(h) end
      if not steady then
        add("warn", (L("Подключение %s проверяется по узлам: %s", "The %s connection is checked against: %s")):format(name(i), table.concat(hosts, ", ")),
          (id_matches(i, MODEMS) and L("Если они перестанут отвечать, роутер решит, что интернета нет, и будет перезагружать модем, хотя тот работает. ", "If they stop responding, the router will decide there is no internet and keep rebooting the modem although it works. ")
            or L("Если они перестанут отвечать, роутер решит, что интернета нет, и отключит это подключение, хотя оно работает. ", "If they stop responding, the router will decide there is no internet and turn this connection off although it works. "))
          .. L("Укажите в настройках «Проверка доступности интернета (Ping Check)» крупные сайты: ya.ru, vk.com, dzen.ru.", "Enter large sites in “Check the Availability of the Internet (Ping Check)”: ya.ru, vk.com, dzen.ru."))
      else
        add("ok", (L("Проверка интернета (Ping Check) для %s настроена", "The internet check (Ping Check) for %s is fine")):format(name(i)))
      end
    end
  end

  if c.auto_update then
    add("warn", L("KeeneticOS обновляется сама", "KeeneticOS updates itself"),
      L("После обновления роутер перезагружается, и если что-то пойдёт не так, рядом никого не будет. На удалённом роутере лучше выключить «Автоматическое обновление» («Управление» → «Настройки системы») и обновлять его, когда вы рядом.",
        "After an update the router reboots, and if something goes wrong, nobody will be around. On a remote router it is better to turn off “Automatic updates” (“Management” → “System Settings”) and update it when you are there."))
  else
    add("ok", L("Автообновление KeeneticOS выключено", "KeeneticOS auto-update is off"))
  end
  return out
end

---------------------------------------------------------------------------
-- Сведения
---------------------------------------------------------------------------

-- Сколько у запасных серверов адресов, кроме адреса текущего.
local function spare_hosts(pool, current)
  local seen, n = {}, 0
  if current then seen[current] = true end
  for _, s in ipairs(pool.servers) do
    if not seen[s.address] then
      seen[s.address] = true
      n = n + 1
    end
  end
  return n
end

function M.facts(conf, now)
  now = now or os.time()
  local f = { proxy = conf.PROXY_IFACE, init = conf.XRAY_INIT }
  local init = xray.init_info(conf)
  f.init_exists = init.exists
  f.autostart = init.exists and init.enabled and util.run({ "test", "-x", conf.XRAY_INIT })
  local wd = xray.watchdog_status(conf, now)
  f.watchdog, f.guard_stale = wd.enabled, wd.stale

  local opt = (conf.OPKG_STATUS or ""):match("^(.*)/lib/opkg/status$")
  f.disk = opt and sysinfo.storage(conf.PROC_DIR, opt)
  local kb = f.disk and (util.capture({ "df", "-Pk", opt })):match("\n%S+%s+%d+%s+%d+%s+(%d+)")
  f.free_mb = kb and tonumber(kb) // 1024

  local cfg, d, prefs = sub.current_config(conf), sub.load_list(conf), sub.load_prefs(conf)
  local pool, why = sub.failover_pool(conf, d, cfg, prefs)
  if pool and not prefs.auto_switch then
    pool, why = nil, L("автопереключение выключено", "failover is turned off")
  elseif pool and sub.failover_interval(conf) == 0 then
    pool, why = nil, L("в panel.conf стоит FAILOVER_INTERVAL=0", "FAILOVER_INTERVAL=0 is set in panel.conf")
  end
  f.failover, f.failover_why = pool ~= nil, why
  if pool then f.spare_hosts = spare_hosts(pool, pool.current and pool.current.address) end
  f.has_sub, f.auto_update = d ~= nil and d.sub ~= nil, prefs.auto_update
  local expire = f.has_sub and tonumber((d.sub.userinfo or {}).expire) or 0
  if expire > 0 then f.days_left = (expire - now) // 86400 end

  f.uplink = uplink.interval(conf) > 0 and uplink.load_prefs(conf).enabled
  f.link = uplink.brief(conf)

  local text = ndm.text(conf, "running-config", M.CONFIG_LIMIT)
  f.os = text and M.parse_config(text)
  local r = f.os and ndm.show(conf, { "ping-check", "sstp-server" }) or {}
  f.check_hosts = M.check_hosts(r["ping-check"])
  local cert = (r["sstp-server"] or {})["has-ndns-certificate"]
  if cert == "yes" or cert == "no" then f.certificate = cert == "yes" end
  return f
end

--- Ответ GET /ready: { items, bad, warn, ok }.
function M.check(conf)
  local items = M.judge(M.facts(conf))
  local res = { items = require("json").array(items), bad = 0, warn = 0, ok = 0 }
  for _, i in ipairs(items) do res[i.level] = res[i.level] + 1 end
  return res
end

return M
