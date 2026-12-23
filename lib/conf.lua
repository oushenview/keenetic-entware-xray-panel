-- conf.lua — чтение /opt/etc/xray-panel/panel.conf.
--
-- Формат: строки KEY=value (значение можно взять в "..." или '...'),
-- комментарии — отдельными строками, начинающимися с #.
-- Файл НЕ исполняется: и Lua, и sh-воркеры разбирают его как данные
-- и принимают только ключи из списка ниже.
-- Путь к файлу можно переопределить переменной окружения XRAY_PANEL_CONF.

local M = {}

M.DEFAULT_PATH = "/opt/etc/xray-panel/panel.conf"

-- Порядок важен только для вывода и тестов; значения — строки, как в sh.
M.KEYS = {
  "PANEL_HOST", "PANEL_PORT", "PANEL_REALM", "PANEL_EXTRA_HOSTS", "SHARE_DIR",
  "XRAY_BIN", "XRAY_CONFIG", "XRAY_INIT", "XRAY_PIDFILE", "XRAY_LOG",
  "XRAY_LOG_MAX_KB", "XRAY_LOG_KEEP_KB", "LOG_GUARD_INTERVAL", "WATCHDOG_INTERVAL",
  "XRAY_GOMEMLIMIT", "XRAY_GOGC", "SOCKS_HOST", "SOCKS_PORT",
  "NDMC_BIN", "PROXY_IFACE", "PROXY_TUN_DEV", "CURL_BIN", "IP_BIN", "HOSTS_FILE", "DATE_BIN",
  "OPKG_BIN", "OPKG_STATUS", "OPKG_TMP_DIR", "FLOCK_BIN", "SH_BIN",
  "CHECK_IP_URL", "CHECK_URL", "CHECK_TIMEOUT",
  "APPLY_TIMEOUT", "UPGRADE_TIMEOUT", "UPGRADE_SOAK", "STABLE_SECONDS",
  "UPGRADE_MIN_FREE_MB", "RUN_DIR", "LOCK_FILE", "PROC_DIR", "PROFILES_DIR",
  "SUB_FILE", "SUB_USER_AGENT", "LUA_BIN", "FAILOVER_INTERVAL", "DIRECT_CHECK_URL", "DATA_CHECK_URL",
  "UPDATE_URL", "UPDATE_CHECK_HOURS", "UPLINK_INTERVAL",
}

M.DEFAULTS = {
  PANEL_HOST = "192.168.1.1",
  PANEL_PORT = "8088",
  PANEL_REALM = "xray-panel",
  PANEL_EXTRA_HOSTS = "my.keenetic.net",
  SHARE_DIR = "/opt/share/xray-panel",
  XRAY_BIN = "/opt/sbin/xray",
  XRAY_CONFIG = "/opt/etc/xray/config.json",
  XRAY_INIT = "/opt/etc/init.d/S24xray",
  XRAY_PIDFILE = "/var/run/opt-xray.pid",
  XRAY_LOG = "/tmp/opt-xray.log",
  XRAY_LOG_MAX_KB = "512",
  XRAY_LOG_KEEP_KB = "64",
  LOG_GUARD_INTERVAL = "300",
  WATCHDOG_INTERVAL = "60",
  -- auto — по объёму памяти роутера (sysinfo.mem_profile, xp_mem_profile в sh).
  XRAY_GOMEMLIMIT = "auto",
  XRAY_GOGC = "auto",
  SOCKS_HOST = "127.0.0.1",
  SOCKS_PORT = "1080",
  NDMC_BIN = "/bin/ndmc",
  PROXY_IFACE = "Proxy0",
  PROXY_TUN_DEV = "t2s0",
  CURL_BIN = "/opt/bin/curl",
  IP_BIN = "/opt/sbin/ip",
  HOSTS_FILE = "/etc/hosts",
  DATE_BIN = "/opt/bin/date",
  OPKG_BIN = "/opt/bin/opkg",
  OPKG_STATUS = "/opt/lib/opkg/status",
  OPKG_TMP_DIR = "/opt/tmp",
  FLOCK_BIN = "/opt/bin/flock",
  SH_BIN = "/bin/sh",
  CHECK_IP_URL = "https://api.ipify.org",
  CHECK_URL = "https://www.gstatic.com/generate_204",
  CHECK_TIMEOUT = "6",
  APPLY_TIMEOUT = "10",
  UPGRADE_TIMEOUT = "15",
  UPGRADE_SOAK = "15",
  STABLE_SECONDS = "2",
  UPGRADE_MIN_FREE_MB = "128",
  RUN_DIR = "/tmp",
  LOCK_FILE = "/var/run/xray-panel.lock",
  PROC_DIR = "/proc",
  PROFILES_DIR = "/opt/etc/xray-panel/profiles",
  -- Подписка провайдера (lib/sub.lua): файл, User-Agent для её загрузки.
  SUB_FILE = "/opt/etc/xray-panel/subscription.json",
  SUB_USER_AGENT = "xray-panel",
  LUA_BIN = "/opt/bin/lua5.4",
  -- Автопереключение: как часто проверять туннель через сервер (0 — не проверять)
  -- и какой сайт открывать напрямую, чтобы понять, есть ли у роутера интернет.
  FAILOVER_INTERVAL = "120",
  DIRECT_CHECK_URL = "https://ya.ru",
  -- Файл не меньше 64 КБ: проходят ли через сервер данные, а не только короткие ответы
  -- (0 — не проверять).
  DATA_CHECK_URL = "https://ajax.googleapis.com/ajax/libs/jquery/3.7.1/jquery.min.js",
  UPDATE_URL = "https://github.com/oushenview/keenetic-entware-xray-panel/releases/latest/download",
  UPDATE_CHECK_HOURS = "24",
  -- Связь роутера с облаком KeenDNS и DNS (lib/uplink.lua): раз в сколько секунд проверять,
  -- 0 — не проверять и ничего не направлять через VPN.
  UPLINK_INTERVAL = "60",
}

local KNOWN = {}
for _, k in ipairs(M.KEYS) do KNOWN[k] = true end

--- Разобрать текст panel.conf. Возвращает таблицу значений и список
--- неизвестных ключей (они игнорируются).
function M.parse(text)
  local values, unknown = {}, {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local l = line:match("^%s*(.-)%s*$")
    if l ~= "" and l:sub(1, 1) ~= "#" then
      local k, v = l:match("^([A-Z][A-Z0-9_]*)=(.*)$")
      if k then
        local q = v:sub(1, 1)
        if (q == '"' or q == "'") and #v >= 2 and v:sub(-1) == q then
          v = v:sub(2, -2)
        end
        if KNOWN[k] then
          values[k] = v
        else
          unknown[#unknown + 1] = k
        end
      end
    end
  end
  return values, unknown
end

local Conf = {}
Conf.__index = Conf

--- Числовое значение ключа (с запасным значением по умолчанию).
function Conf:num(key)
  local v = tonumber(self[key])
  if v then return v end
  return tonumber(M.DEFAULTS[key]) or 0
end

--- Загрузить конфигурацию: значения по умолчанию + panel.conf.
function M.load(path)
  path = path or os.getenv("XRAY_PANEL_CONF") or M.DEFAULT_PATH
  local c = setmetatable({}, Conf)
  for k, v in pairs(M.DEFAULTS) do c[k] = v end
  local f = io.open(path, "rb")
  if f then
    local text = f:read("a") or ""
    f:close()
    local values = M.parse(text)
    for k, v in pairs(values) do c[k] = v end
    c._loaded = true
  else
    c._loaded = false
  end
  c._path = path
  return c
end

return M
