-- sysinfo.lua — чтение /proc: память, процессы, слушающие сокеты.
-- Никаких ss/netstat: порт проверяется по /proc/net/tcp (состояние 0A = LISTEN).

local util = require("util")

local M = {}

M.CLK_TCK = 100 -- USER_HZ в Linux (в т.ч. MIPS)

--- Разобрать /proc/meminfo в таблицу { Key = kB }.
function M.parse_meminfo(text)
  local t = {}
  for k, v in (text or ""):gmatch("([%w_()]+):%s+(%d+)") do t[k] = tonumber(v) end
  return t
end

--- Сводка памяти в килобайтах.
function M.memory(proc_dir)
  local mi = M.parse_meminfo(util.read_file(proc_dir .. "/meminfo") or "")
  local total = mi.MemTotal
  if not total then return nil end
  local avail = mi.MemAvailable
  if not avail then avail = (mi.MemFree or 0) + (mi.Buffers or 0) + (mi.Cached or 0) end
  local swap_total = mi.SwapTotal or 0
  local swap_free = mi.SwapFree or 0
  return {
    ram_total_kb = total,
    ram_available_kb = avail,
    swap_total_kb = swap_total,
    swap_used_kb = math.max(0, swap_total - swap_free),
  }
end

--- Состояние накопителя, подключённого в mountpoint (/opt): файловая система,
--- «только чтение» и число ошибок ext4, которые записало ядро. Отключения
--- питания могут повредить файловую систему, а другого признака этого нет.
--- /sys лежит рядом с /proc.
function M.storage(proc_dir, mountpoint)
  local dev, fs, opts
  for line in (util.read_file(proc_dir .. "/mounts", 65536) or ""):gmatch("[^\n]+") do
    local d, m, f, o = line:match("^(%S+) (%S+) (%S+) (%S+)")
    if m == mountpoint then dev, fs, opts = d, f, o end
  end
  if not dev then return nil end
  local res = { fs = fs, readonly = ("," .. opts .. ","):find(",ro,", 1, true) ~= nil }
  local part = dev:match("^/dev/([%w_-]+)$")
  if part and fs:match("^ext%d$") then
    res.errors = tonumber((util.read_file(proc_dir .. "/../sys/fs/ext4/" .. part .. "/errors_count", 32) or ""):match("%d+"))
  end
  return res
end

--- Лимиты памяти Go для Xray по объёму памяти роутера (MemTotal, КБ) —
--- так же, как xp_mem_profile в bin/common.sh. MemTotal меньше номинала:
--- у роутера на 128 МБ — около 120 МБ.
M.MEM_PROFILES = {
  { max_kb = 196608, class = 128, gomemlimit = "24MiB", gogc = "25" },
  { max_kb = 393216, class = 256, gomemlimit = "64MiB", gogc = "50" },
  { max_kb = math.huge, class = 512, gomemlimit = "128MiB", gogc = "100" },
}

function M.mem_profile(total_kb)
  total_kb = tonumber(total_kb) or 0
  for _, p in ipairs(M.MEM_PROFILES) do
    if total_kb <= p.max_kb then
      return { class = p.class, gomemlimit = p.gomemlimit, gogc = p.gogc }
    end
  end
end

--- "127.0.0.1" -> "0100007F" (формат /proc/net/tcp). Ядро печатает адрес
--- числом в порядке байтов процессора: little-endian (mipsel, aarch64) —
--- "0100007F", big-endian MIPS — "7F000001" (be = true).
function M.hex_ipv4(ip, be)
  local a, b, c, d = tostring(ip):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  if be then
    return string.format("%02X%02X%02X%02X", tonumber(a), tonumber(b), tonumber(c), tonumber(d))
  end
  return string.format("%02X%02X%02X%02X", tonumber(d), tonumber(c), tonumber(b), tonumber(a))
end

--- Есть ли в тексте /proc/net/{tcp,udp} сокет ip:port в состоянии state.
--- Адрес сравнивается в обоих порядках байтов (порт печатается одинаково).
function M.socket_in_state(text, ip, port, state)
  local hip, hip_be = M.hex_ipv4(ip), M.hex_ipv4(ip, true)
  if not hip then return false end
  local hport = string.format("%04X", tonumber(port) or 0)
  for line in (text or ""):gmatch("[^\n]+") do
    local lip, lport, st = line:match("^%s*%d+:%s+(%x+):(%x+)%s+%x+:%x+%s+(%x%x)")
    if lip then
      lip = lip:upper()
      if (lip == hip or lip == hip_be) and lport:upper() == hport and st:upper() == state then
        return true
      end
    end
  end
  return false
end

--- Слушает ли процесс ip:port по TCP (LISTEN = 0A). UDP не проверяется:
--- у Xray 26+ постоянного UDP-сокета на порту SOCKS нет — он открывается
--- на время UDP ASSOCIATE на случайном порту.
function M.listening(proc_dir, ip, port)
  return M.socket_in_state(util.read_file(proc_dir .. "/net/tcp") or "", ip, port, "0A")
end

--- Разобрать /proc/<pid>/status.
function M.parse_status(text)
  local t = {}
  for k, v in (text or ""):gmatch("([%w_]+):%s*([^\n]*)") do t[k] = v end
  local function kb(v) return v and tonumber(v:match("(%d+)")) or nil end
  return {
    name = t.Name,
    state = t.State,
    vmrss_kb = kb(t.VmRSS),
    vmhwm_kb = kb(t.VmHWM),
  }
end

--- Разобрать /proc/<pid>/stat: имя процесса в скобках может содержать пробелы.
function M.parse_stat(text)
  if not text then return nil end
  local comm, rest = text:match("^%d+%s+%((.*)%)%s+(.*)$")
  if not comm then return nil end
  local fields = {}
  for f in rest:gmatch("%S+") do fields[#fields + 1] = f end
  -- В rest поле 1 — это поле 3 (state) исходной строки; starttime — поле 22.
  return { comm = comm, state = fields[1], starttime = tonumber(fields[20]) }
end

function M.uptime_seconds(proc_dir)
  local t = util.read_file(proc_dir .. "/uptime")
  return t and tonumber(t:match("^(%d+%.?%d*)")) or nil
end

--- Аргументы процесса из /proc/<pid>/cmdline.
function M.cmdline(proc_dir, pid)
  local raw = util.read_file(proc_dir .. "/" .. pid .. "/cmdline")
  if not raw or raw == "" then return nil end
  local args = {}
  for a in raw:gmatch("([^\0]*)\0") do args[#args + 1] = a end
  if #args == 0 then args[1] = raw end
  return args
end

--- Это рабочий демон xray (а не `xray run -test`, `xray version` или временный Xray,
--- которым панель проверяет серверы)?
function M.is_xray_daemon(proc_dir, pid)
  local comm = util.read_file(proc_dir .. "/" .. pid .. "/comm")
  if not comm or comm:gsub("%s+$", "") ~= "xray" then return false end
  local args = M.cmdline(proc_dir, pid)
  if not args then return false end
  for i = 2, #args do
    local a = args[i]
    if a == "-test" or a == "--test" or a == "version" or a == "-version" or a:find("/xray-panel-scout.", 1, true) then
      return false
    end
  end
  return true
end

--- PID работающего Xray: сначала PID-файл, затем поиск по /proc.
function M.find_xray_pid(proc_dir, pidfile)
  local p = pidfile and util.read_file(pidfile)
  local pid = p and tonumber(p:match("(%d+)"))
  if pid and M.is_xray_daemon(proc_dir, pid) then return pid end
  for _, name in ipairs(util.list_dir(proc_dir)) do
    if name:match("^%d+$") and M.is_xray_daemon(proc_dir, name) then return tonumber(name) end
  end
  return nil
end

--- Сколько секунд работает процесс.
function M.process_uptime(proc_dir, pid)
  local st = M.parse_stat(util.read_file(proc_dir .. "/" .. pid .. "/stat"))
  local up = M.uptime_seconds(proc_dir)
  if not st or not st.starttime or not up then return nil end
  local secs = math.floor(up - st.starttime / M.CLK_TCK)
  if secs < 0 then secs = 0 end
  return secs
end

return M
