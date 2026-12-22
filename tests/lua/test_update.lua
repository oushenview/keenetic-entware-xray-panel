local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")
local util = require("util")
local conf_mod = require("conf")
local fetch = require("fetch")
local update = require("update")
local i18n = require("i18n")

local SUM = ("ab"):rep(32)

-- Поддельный curl: отдаёт файлы из каталога site, пишет вызовы в calls. Файлы socks_rc и
-- direct_rc — код ошибки для запросов через туннель и напрямую.
local CURL = [[#!/bin/sh
d=${0%/*}
echo "$*" >>"$d/calls"
url=$1
via=direct
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2; shift 2 ;;
    --socks5-hostname) via=socks; shift 2 ;;
    *) shift ;;
  esac
done
rc=$(cat "$d/${via}_rc" 2>/dev/null || echo 0)
[ "$rc" = 0 ] || exit "$rc"
code=$(cat "$d/${via}_code" 2>/dev/null)
[ -z "$code" ] || { printf %s "$code"; exit 0; }
[ -f "$d/site/${url##*/}" ] || { printf 404; exit 0; }
cp "$d/site/${url##*/}" "$out"
printf 200
]]

local function mkconf(tunnel)
  local d = T.tmpdir()
  T.write(d .. "/curl", CURL, "755")
  os.execute("mkdir -p " .. d .. "/site " .. d .. "/proc/net " .. d .. "/share " .. d .. "/share.old/.saved")
  T.write(d .. "/proc/net/tcp", "  sl  local_address rem_address   st\n"
    .. (tunnel and "   0: 0100007F:0438 00000000:0000 0A 0 0 0\n" or ""))
  T.write(d .. "/share/VERSION", "1.5.0\n")
  local c = conf_mod.load(d .. "/nope.conf")
  c.CURL_BIN, c.RUN_DIR, c.PROC_DIR, c.SHARE_DIR = d .. "/curl", d, d .. "/proc", d .. "/share"
  c.OPKG_STATUS = d .. "/status"
  c.UPDATE_URL = "https://example.org/latest/"
  return c, d
end

local function calls(d) return util.read_file(d .. "/calls") or "" end

local function manifest(extra)
  local t = { version = "1.6.0", date = "2027-01-20", file = "xray-panel-1.6.0.tar.gz", size = "9", sha256 = SUM }
  for k, v in pairs(extra or {}) do t[k] = v end
  local out = {}
  for k, v in pairs(t) do if v ~= "" then out[#out + 1] = k .. "=" .. v end end
  return table.concat(out, "\n") .. "\nru=Первое\nru=Второе\nen=First\n"
end

T.test("parse_manifest: описание выпуска", function()
  local m = assert(update.parse_manifest(manifest()))
  T.eq({ m.version, m.date, m.file, m.size, m.sha256 }, { "1.6.0", "2027-01-20", "xray-panel-1.6.0.tar.gz", 9, SUM })
  T.eq(m.notes.ru, { "Первое", "Второе" })
  T.eq(m.notes.en, { "First" })
  m = assert(update.parse_manifest((manifest({ sha256 = SUM:upper(), future_key = "x" }):gsub("\n", "\r\n"))))
  T.eq(m.sha256, SUM, "CRLF и большие буквы допустимы")
  T.eq(m.notes.ru[2], "Второе")
  T.eq(assert(update.parse_manifest(manifest({ date = "вчера" }))).date, nil, "без даты можно")
end)

T.test("parse_manifest: негодное описание — отказ", function()
  for _, bad in ipairs({
    { version = "1.6" }, { version = "v1.6.0" }, { version = "1.6.0-rc1" }, { version = "" },
    { file = "../../etc/passwd.tar.gz" }, { file = "a b.tar.gz" }, { file = "panel.zip" }, { file = "" },
    { size = "0" }, { size = "-5" }, { size = "много" }, { size = "99999999999" }, { size = "" },
    { sha256 = "abc" }, { sha256 = ("zz"):rep(32) }, { sha256 = "" },
  }) do
    local m, err = update.parse_manifest(manifest(bad))
    T.no(m, json.encode(bad))
    T.match(err, "не удалось разобрать")
  end
  T.no(update.parse_manifest("<html>404</html>"))
  T.no(update.parse_manifest(nil))
end)

T.test("parse_manifest: число и длина пунктов ограничены", function()
  local text = manifest() .. ("ru=ещё\n"):rep(50) .. "en=" .. ("x"):rep(601) .. "\n"
  local m = assert(update.parse_manifest(text))
  T.eq(#m.notes.ru, update.MAX_NOTES)
  T.eq(#m.notes.en, 1, "слишком длинный пункт пропущен")
end)

T.test("file_url: только https, а http — если так задано в panel.conf", function()
  local c = mkconf()
  local url, proto = update.file_url(c, "update.txt")
  T.eq({ url, proto }, { "https://example.org/latest/update.txt", "=https" })
  c.UPDATE_URL = "http://192.168.1.10:8000"
  url, proto = update.file_url(c, "update.txt")
  T.eq({ url, proto }, { "http://192.168.1.10:8000/update.txt", "=http,https" })
  for _, bad in ipairs({ "", "ftp://example.org", "file:///etc", "example.org", "https://a b", "https://a\"b", "-o/etc/passwd" }) do
    c.UPDATE_URL = bad
    local u, err = update.file_url(c, "update.txt")
    T.no(u, bad)
    T.match(err, "UPDATE_URL")
  end
end)

T.test("fetch.get: через туннель, при неудаче — напрямую", function()
  local c, d = mkconf(true)
  local log = {}
  local o = { source = { "https://example.org/f" }, path = d .. "/out", max = 100, http_error = function(n) return "код " .. n end,
    final = function(n) return n == 404 end, say = function(s) log[#log + 1] = s end }
  T.write(d .. "/site/f", "данные")
  T.eq(fetch.get(c, o), "tunnel")
  T.eq(util.read_file(o.path), "данные")
  T.match(calls(d), "%-%-socks5%-hostname 127%.0%.0%.1:1080")
  T.match(calls(d), "%-%-proto =https %-%-proto%-redir =https")
  T.match(calls(d), "%-%-max%-filesize 100")
  T.eq(log, {})
  T.write(d .. "/socks_rc", "97")
  T.eq(fetch.get(c, o), "direct")
  T.match(log[1], "Через туннель не получилось")
  T.write(d .. "/direct_rc", "28")
  local via, err = fetch.get(c, o)
  T.eq(via, nil)
  T.match(err, "превышено время")
  os.remove(d .. "/socks_rc")
  T.write(d .. "/socks_code", "404")
  os.remove(d .. "/calls")
  local code
  via, err, code = fetch.get(c, o)
  T.eq({ via, err, code }, { nil, "код 404", 404 })
  T.nomatch(calls(d), "\n.+\n", "ответ «нет такого файла» — окончательный, напрямую не пробует")
  T.write(d .. "/socks_code", "503")
  os.remove(d .. "/direct_rc")
  T.eq(fetch.get(c, o), "direct", "а другие ошибки — повод попробовать напрямую")
end)

T.test("fetch.get: Xray не работает — сразу напрямую", function()
  local c, d = mkconf(false)
  T.write(d .. "/site/f", "x")
  T.eq(fetch.get(c, { source = { "https://example.org/f" }, path = d .. "/out", max = 10, say = function() end }), "direct")
  T.nomatch(calls(d), "socks5")
end)

T.test("check: новая версия, последняя, нет выпусков, нет связи", function()
  local c, d = mkconf()
  T.write(d .. "/site/update.txt", manifest())
  local ok, msg = update.check(c, "t1", 1000)
  T.ok(ok)
  T.match(msg, "вышла версия 1%.6%.0 %(установлена 1%.5%.0%)")
  T.eq(update.available(c, "1.5.0"), "1.6.0")
  T.eq(update.available(c, "1.6.0"), nil, "уже установлена")
  local s = update.summary(c, "1.5.0", "ru").panel
  T.eq({ s.check.available, s.check.date, s.check.size, s.check.time }, { "1.6.0", "2027-01-20", 9, 1000 })
  T.eq(s.check.notes, { "Первое", "Второе" })
  T.eq(update.summary(c, "1.5.0", "en").panel.check.notes, { "First" })
  -- Связь пропала: прошлый ответ не забыт.
  T.write(d .. "/direct_rc", "6")
  ok, msg = update.check(c, "t2", 2000)
  T.no(ok)
  T.match(msg, "проверить обновления не удалось")
  s = update.summary(c, "1.5.0", "ru").panel.check
  T.eq({ s.available, s.time }, { "1.6.0", 2000 })
  T.ok(s.error)
  -- Версию поставили по SSH.
  s = update.summary(c, "1.6.0", "ru").panel.check
  T.eq(s.available, nil)
  T.eq(#s.notes, 0)
  os.remove(d .. "/direct_rc")
  T.write(d .. "/share/VERSION", "1.6.0\n")
  ok, msg = update.check(c, "t3", 3000)
  T.ok(ok)
  T.match(msg, "установлена последняя версия %(1%.6%.0%)")
  os.remove(d .. "/site/update.txt")
  ok, msg = update.check(c, "t4", 4000)
  T.ok(ok, "выпусков нет — не ошибка")
  T.match(msg, "выпусков пока нет")
  T.eq(update.summary(c, "1.6.0", "ru").panel.check.none, true)
  T.eq(update.available(c, "1.0.0"), nil)
end)

T.test("check: описание не разобрать — ошибка, а не «обновлений нет»", function()
  local c, d = mkconf()
  T.write(d .. "/site/update.txt", "<html>вход в сеть отеля</html>")
  local ok, msg = update.check(c, "t1")
  T.no(ok)
  T.match(msg, "не удалось разобрать")
end)

T.test("fetch: архив проверяется по размеру и контрольной сумме", function()
  local c, d = mkconf()
  T.write(d .. "/site/xray-panel-1.6.0.tar.gz", "архив")
  local size = #"архив"
  local sum = util.capture({ "sha256sum", d .. "/site/xray-panel-1.6.0.tar.gz" }):match("^%x+")
  local path = update.archive_path(c, "t1")
  for _, bad in ipairs({ { size = size, sha256 = SUM }, { size = size + 1, sha256 = sum } }) do
    T.write(d .. "/site/update.txt", manifest({ size = tostring(bad.size), sha256 = bad.sha256 }))
    local ok, msg = update.fetch(c, "t1")
    T.eq(ok, false)
    T.match(msg, "повреждён")
    T.no(util.exists(path), "негодный архив удалён")
  end
  T.write(d .. "/site/update.txt", manifest({ size = tostring(size), sha256 = sum }))
  local ok, msg, log = update.fetch(c, "t1")
  T.eq(ok, true)
  T.match(msg, "напрямую, контрольная сумма совпала")
  T.match(log[1], "Последняя версия — 1%.6%.0")
  T.eq(util.read_file(path), "архив")
  T.write(d .. "/share/VERSION", "1.6.0\n")
  T.eq((update.fetch(c, "t2")), nil, "обновлять нечего")
  T.no(util.exists(update.archive_path(c, "t2")))
  os.remove(d .. "/site/update.txt")
  T.eq((update.fetch(c, "t3")), nil, "выпусков нет")
end)

T.test("newer, installed, previous", function()
  T.ok(update.newer("1.10.0", "1.9.9"))
  T.no(update.newer("1.5.0", "1.5.0"))
  T.no(update.newer("1.4.9", "1.5.0"))
  T.ok(update.newer("1.5.0", nil), "установленная неизвестна")
  T.no(update.newer(nil, "1.5.0"))
  T.no(update.newer("новая", "1.5.0"))
  local c, d = mkconf()
  T.eq(update.installed(c), "1.5.0")
  T.eq(update.previous(c), nil, "каталог есть, но вернуться нечем")
  T.write(d .. "/share.old/VERSION", "1.4.1\n")
  T.eq(update.previous(c), nil)
  T.write(d .. "/share.old/.saved/S85xray-panel", "#!/bin/sh\n")
  local v, back = update.previous(c)
  T.eq(v, "1.4.1")
  T.eq(back, "sh " .. d .. "/share.old/.saved/S85xray-panel swap", "в 1.4.1 кнопок нет — обратно по SSH")
  T.write(d .. "/share.old/bin/job-update.sh", "#!/bin/sh\n")
  v, back = update.previous(c)
  T.eq(v, "1.4.1")
  T.eq(back, nil, "кнопки есть")
  T.write(d .. "/share.old/VERSION", "$(reboot)\n")
  T.eq(update.previous(c), nil)
end)

local function pkg(name, version, depends, extra)
  return ("Package: %s\nVersion: %s\nDepends: %s\n%sStatus: install user installed\nArchitecture: mipsel-3.4\n\n")
    :format(name, version, depends or "libc", extra or "")
end
local STATUS = pkg("libc", "2.27-11") .. pkg("lighttpd", "1.4.80-1", "libc, libpcre2, libnettle")
  .. pkg("lighttpd-mod-cgi", "1.4.80-1", "libc, lighttpd") .. pkg("lighttpd-mod-status", "1.4.80-1", "libc, lighttpd")
  .. pkg("lua5.4", "5.4.7-3", "libc, liblua5.4") .. pkg("liblua5.4", "5.4.7-3") .. pkg("flock", "2.42-1")
  .. pkg("curl", "8.20.0-1", "libc, libcurl (>= 8.0), ca-certs | ca-bundle")
  .. pkg("libcurl", "8.20.0-1", "libc, libopenssl, zlib") .. pkg("libopenssl", "3.5.1-1") .. pkg("zlib", "1.3-1")
  .. pkg("ca-bundle", "2026-1", "libc", "Provides: ca-certs\n") .. pkg("libpcre2", "10-1") .. pkg("libnettle", "3.9-1", "libc, libgmp")
  .. pkg("libgmp", "6.3-1") .. pkg("nano", "8.0-1", "libc, libncurses") .. pkg("libncurses", "6-1") .. pkg("xray-core", "26.10.29-1")
  .. "Package: removed-one\nVersion: 1\nStatus: deinstall ok not-installed\n"

T.test("package_plan: только пакеты панели и их библиотеки", function()
  local up = {}
  for name in STATUS:gmatch("Package: (%S+)") do up[#up + 1] = name .. " - 1.0-1 - 9.0-1" end
  up[#up + 1] = "lighttpd-mod-webdav - 1.4.80-1 - 1.4.85-1" -- не установлен
  up[#up + 1] = "Downloading something"
  local names = {}
  for _, p in ipairs(update.package_plan(STATUS, table.concat(up, "\n") .. "\n")) do
    names[#names + 1] = p.name
    T.eq({ p.old, p.new }, { "1.0-1", "9.0-1" })
  end
  T.eq(table.concat(names, " "), "ca-bundle curl flock libcurl libgmp liblua5.4 libnettle libopenssl libpcre2 "
    .. "lighttpd lighttpd-mod-cgi lighttpd-mod-status lua5.4 zlib")
  T.eq(update.package_plan(STATUS, ""), {})
  T.eq(update.package_plan("", "curl - 1 - 2"), {})
  T.eq(update.package_plan(nil, nil), {})
end)

T.test("package_versions: для отчёта", function()
  local v = update.package_versions(STATUS)
  T.eq(v[2], "curl 8.20.0-1")
  T.eq(#v, 14)
end)

T.test("summary: обновлённые по SSH пакеты из списка исчезают", function()
  local c, d = mkconf()
  T.write(d .. "/status", STATUS)
  T.eq(update.summary(c, "1.5.0", "ru").packages, json.null, "ещё не проверялось")
  assert(update.save_packages(c, { { name = "curl", old = "8.20.0-1", new = "8.23.0-1" }, { name = "zlib", old = "1.2-1", new = "1.3-1" } }, 500))
  local p = update.summary(c, "1.5.0", "ru").packages
  T.eq(p.time, 500)
  T.eq(#p.list, 1)
  T.eq(p.list[1].name, "curl")
  assert(update.save_packages(c, {}, 600))
  T.eq(json.encode(update.summary(c, "1.5.0", "ru").packages.list), "[]")
end)

T.test("сообщения по-английски", function()
  local c, d = mkconf()
  T.write(d .. "/site/update.txt", manifest())
  i18n.set("en")
  local _, msg = update.check(c, "t1")
  i18n.set("ru")
  T.match(msg, "version 1%.6%.0 is available")
end)

T.done()
