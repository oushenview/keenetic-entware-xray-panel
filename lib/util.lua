-- util.lua — файловые операции и запуск внешних команд.
--
-- ПРАВИЛО БЕЗОПАСНОСТИ: только этот модуль вызывает os.execute / io.popen.
-- Команда всегда собирается из списка аргументов, каждый из которых
-- экранируется для sh. Пользовательский ввод сюда не передаётся вообще:
-- данные для воркеров идут через staging-файлы в /tmp (chmod 600).
-- Тест tests/lua/test_security.lua проверяет, что os.execute/io.popen
-- не встречаются в других модулях.

local L = require("i18n").L

local M = {}

--- Экранировать строку для POSIX sh (одинарные кавычки).
function M.shquote(s)
  s = tostring(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

--- Собрать командную строку из списка аргументов.
function M.cmdline(argv)
  local parts = {}
  for i, a in ipairs(argv) do parts[i] = M.shquote(a) end
  return table.concat(parts, " ")
end

--- Запустить команду и прочитать её stdout.
--- opts.stderr = true — добавить stderr к выводу.
--- Возвращает: вывод, успех (bool), код выхода.
function M.capture(argv, opts)
  opts = opts or {}
  local cmd = M.cmdline(argv) .. " </dev/null"
  cmd = cmd .. (opts.stderr and " 2>&1" or " 2>/dev/null")
  local f = io.popen(cmd, "r")
  if not f then return "", false, -1 end
  local out = f:read("a") or ""
  local ok, how, code = f:close()
  -- Завершена сигналом (например, упала): код — как у sh, 128 + номер.
  if how == "signal" then code = 128 + (code or 0) end
  return out, ok == true, code
end

--- Запустить команду, дождаться завершения; вывод отбрасывается.
function M.run(argv)
  local ok, _, code = os.execute(M.cmdline(argv) .. " </dev/null >/dev/null 2>&1")
  return ok == true, code
end

function M.exists(path)
  local f = io.open(path, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

--- Прочитать файл целиком (или не более max байт).
function M.read_file(path, max)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read(max or "a")
  f:close()
  return data
end

--- Размер файла в байтах без чтения содержимого.
function M.file_size(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local size = f:seek("end")
  f:close()
  return size
end

--- Записать файл атомарно: временный файл рядом + rename.
--- Права определяются umask (сервис панели запускается с umask 077).
--- durable = true — дождаться записи на накопитель (как xp_fsync в common.sh): для
--- данных пользователя на /opt, которые не восстановить после отключения питания.
function M.write_file_atomic(path, data, durable)
  local tmp = path .. ".tmp" .. tostring(math.random(100000, 999999))
  local f, err = io.open(tmp, "wb")
  if not f then return nil, err end
  local ok, werr = f:write(data)
  f:close()
  if not ok then
    os.remove(tmp)
    return nil, werr
  end
  if durable and not M.run({ "fsync", tmp }) then M.run({ "sync" }) end
  local rok, rerr = os.rename(tmp, path)
  if not rok then
    os.remove(tmp)
    return nil, rerr
  end
  return true
end

--- Время изменения файла (unix time) через `date -r` (есть в BusyBox).
function M.mtime(path)
  if not M.exists(path) then return nil end
  local out = M.capture({ "date", "-r", path, "+%s" })
  return tonumber((out:gsub("%s+", "")))
end

--- Список имён в каталоге (без скрытых). Lua не умеет читать каталоги.
function M.list_dir(path)
  local out, ok = M.capture({ "ls", "-1", path })
  if not ok then return {} end
  local names = {}
  for line in out:gmatch("[^\n]+") do names[#names + 1] = line end
  return names
end

--- Последние n строк файла; читается не более max_bytes с конца.
function M.tail_lines(path, n, max_bytes)
  local f = io.open(path, "rb")
  if not f then return nil end
  max_bytes = max_bytes or 65536
  local size = f:seek("end")
  local start = size > max_bytes and (size - max_bytes) or 0
  f:seek("set", start)
  local data = f:read("a") or ""
  f:close()
  data = data:gsub("\0", "")
  local lines = {}
  for line in (data .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
  if data:sub(-1) == "\n" or data == "" then table.remove(lines) end
  if start > 0 and #lines > 0 then table.remove(lines, 1) end
  local from = #lines - n + 1
  if from < 1 then from = 1 end
  local out = {}
  for i = from, #lines do out[#out + 1] = lines[i] end
  return out, size
end

--- Не работает сам curl: не установлен, не запускается (126, 127) или падает
--- (128 + сигнал; 138 — SIGBUS на MIPS). О сети такой код ничего не говорит.
--- Как xp_curl в common.sh.
function M.curl_broken(rc)
  return rc == 126 or rc == 127 or rc == 132 or rc == 134 or rc == 135 or rc == 138 or rc == 139
end

--- Понятное описание кода ошибки curl. bin — путь к curl (CURL_BIN): если файл
--- есть, а curl не запускается, дело не в установке.
function M.curl_error(rc, bin)
  if rc == nil then return L("проверка не выполнялась", "not checked") end
  if M.curl_broken(rc) then
    if bin and M.exists(bin) then
      return L("curl не запускается — скорее всего, его библиотека libcurl старее самого curl; обновите пакеты панели на вкладке «Обновления» или по SSH: opkg update && opkg upgrade libcurl",
        "curl does not start: most likely its libcurl library is older than curl itself; upgrade the panel packages on the “Updates” tab or over SSH: opkg update && opkg upgrade libcurl")
    end
    return L("curl не установлен (opkg install curl)", "curl is not installed (opkg install curl)")
  end
  local known = ({
    [1] = L("сайт перенаправил на адрес без https", "the site redirected to an address without https"),
    [5] = L("не удалось найти прокси", "could not resolve the proxy"),
    [6] = L("не удалось определить адрес сайта (DNS)", "could not resolve the site address (DNS)"),
    [7] = L("не удалось подключиться", "could not connect"),
    [28] = L("превышено время ожидания", "timed out"),
    [35] = L("ошибка TLS-рукопожатия", "TLS handshake error"),
    [45] = L("интерфейс туннеля недоступен (Proxy0 выключен?)", "the tunnel interface is unavailable (is Proxy0 off?)"),
    [47] = L("слишком много перенаправлений", "too many redirects"),
    [52] = L("сервер не прислал ответ", "the server sent no response"),
    [56] = L("соединение оборвалось", "the connection was dropped"),
    [60] = L("сертификат сайта не прошёл проверку — возможно, на роутере неверные дата и время", "the site certificate failed verification; the date and time on the router may be wrong"),
    [63] = L("ответ слишком большой", "the response is too large"),
    [97] = L("ошибка SOCKS5 — Xray не отвечает или сервер недоступен", "SOCKS5 error: Xray is not responding or the server is unreachable"),
  })[rc]
  return known or (L("ошибка curl, код ", "curl error, code ") .. tostring(rc))
end

--- Обрезать пробелы по краям.
function M.trim(s)
  return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Случайный идентификатор задачи: только [a-z0-9-].
function M.new_id()
  local rnd
  local f = io.open("/dev/urandom", "rb")
  if f then
    local b = f:read(4)
    f:close()
    if b and #b == 4 then
      rnd = string.format("%02x%02x%02x%02x", b:byte(1, 4))
    end
  end
  rnd = rnd or string.format("%08x", math.random(0, 0x7fffffff))
  return string.format("j%d-%s", os.time(), rnd)
end

--- Каталог и имя файла.
function M.dirname(path)
  return path:match("^(.*)/[^/]*$") or "."
end

function M.basename(path)
  return path:match("([^/]*)$")
end

return M
