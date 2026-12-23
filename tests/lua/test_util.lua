local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local util = require("util")
local L = require("i18n")

T.test("curl_error: curl не установлен и не запускается — разные причины", function()
  local d = T.tmpdir()
  T.write(d .. "/curl", "#!/bin/sh\n", "755")
  T.match(util.curl_error(127, d .. "/curl"), "не запускается")
  T.match(util.curl_error(127, d .. "/curl"), "opkg upgrade libcurl", "подсказка, что обновить")
  T.match(util.curl_error(126, d .. "/curl"), "не запускается")
  T.match(util.curl_error(139, d .. "/curl"), "не запускается", "падает при запуске")
  T.match(util.curl_error(127, d .. "/missing"), "не установлен")
  T.match(util.curl_error(127), "не установлен")
  T.match(util.curl_error(28, d .. "/curl"), "превышено время")
  T.match(util.curl_error(99), "код 99")
  T.match(util.curl_error(nil), "не выполнялась")
end)

T.test("curl_broken: только коды, при которых не работает сам curl", function()
  for _, rc in ipairs({ 126, 127, 132, 134, 135, 138, 139 }) do T.ok(util.curl_broken(rc), rc) end
  for _, rc in ipairs({ 0, 1, 6, 7, 28, 35, 60, 97, 137 }) do T.no(util.curl_broken(rc), rc) end
  T.no(util.curl_broken(nil))
end)

T.test("capture: ограничение по времени", function()
  local t = os.time()
  local out, ok, code = util.capture({ "sh", "-c", "echo before; exec sleep 9" }, { timeout = 1 })
  T.eq({ out, ok, code }, { "before\n", false, 143 }, "не успела — прервана, а вывод остался")
  T.ok(os.time() - t <= 4, "ждать дольше не пришлось")
  out, ok, code = util.capture({ "sh", "-c", "echo out; echo err >&2; exit 7" }, { timeout = 30, stderr = true })
  T.eq({ out, ok, code }, { "out\nerr\n", false, 7 }, "успела — её вывод и код")
  T.ok(os.time() - t <= 5, "и ждать остаток времени не пришлось")
end)

T.test("capture: код программы, завершённой сигналом, — 128 + номер", function()
  local _, ok, code = util.capture({ "sh", "-c", "kill -9 $$" })
  T.eq(ok, false)
  T.eq(code, 137)
  _, ok, code = util.capture({ "sh", "-c", "exit 7" })
  T.eq(ok, false)
  T.eq(code, 7)
end)

T.test("capture_all: ответы и коды по порядку, общий предел времени", function()
  local r = util.capture_all({ { "printf", "%s", "а'б\n\nв" }, { "sh", "-c", "echo x; echo ошибка >&2; exit 3" }, { "true" } }, 5)
  T.eq(r, { { "а'б\n\nв", 0 }, { "x\n", 3 }, { "", 0 } })
  local mark = "31" .. os.time() % 100000
  local t = os.time()
  r = util.capture_all({ { "echo", "1" }, { "sleep", mark }, { "echo", "3" } }, 1)
  T.eq(r, { { "1\n", 0 } }, "вторая не ответила — дальше не идём")
  T.ok(os.time() - t <= 4, "ждали не дольше предела")
  T.eq(util.capture({ "sh", "-c", "sleep 0.3; pgrep -f '^sleep " .. mark .. "'" }), "", "зависшая команда прервана")
end)

T.test("предел времени не оставляет после себя процессов", function()
  local sec = 70000 + os.time() % 10000
  for _ = 1, 30 do -- сигнал приходит в разные моменты запуска часов
    T.eq({ util.capture({ "echo", "быстро" }, { timeout = sec }) }, { "быстро\n", true, 0 })
    T.eq(#util.capture_all({ { "true" }, { "true" } }, sec), 2)
  end
  T.eq(util.capture({ "sh", "-c", "sleep 0.3; pgrep -f '[-]lt " .. sec .. " '" }), "")
end)

T.test("curl_error по-английски", function()
  L.set("en")
  local msg = util.curl_error(127)
  L.set("ru")
  T.match(msg, "not installed")
end)

T.test("запись файла: нет места — прежний файл цел", function()
  local path = os.tmpname()
  T.ok(util.write_file_atomic(path, "старое"))
  local real = io.open
  -- Короткие данные уходят на диск при закрытии: тогда и выясняется, что места нет.
  io.open = function(p, mode)
    if mode ~= "wb" then return real(p, mode) end
    local f = real(p, mode)
    return { write = function(self) return self end, close = function() f:close() return nil, "No space left on device" end }
  end
  local ok, err = util.write_file_atomic(path, "новое")
  local ok2, err2 = util.write_file(path .. ".other", "новое")
  io.open = real
  T.eq({ ok, err }, { nil, "No space left on device" })
  T.eq({ ok2, err2 }, { nil, "No space left on device" })
  T.eq(util.read_file(path), "старое")
  T.ok(util.write_file(path, "на месте"))
  T.eq(util.read_file(path), "на месте")
  os.remove(path)
  os.remove(path .. ".other")
end)

T.test("utf8: испорченные байты", function()
  T.eq(util.utf8("журнал №1"), "журнал №1")
  T.eq(util.utf8(""), "")
  T.eq(util.utf8("\xBEка журнала"), "?ка журнала", "начало обрезано посреди буквы")
  T.eq(util.utf8("конец \xD0"), "конец ?")
  T.eq(util.utf8("a\xFF\xFEb\xC0\xAFc"), "a??b??c")
  T.eq(util.utf8("\xED\xA0\x80"), "???", "суррогат")
  local f = T.tmpdir() .. "/log"
  T.write(f, "\xBEка\nвторая\n")
  T.eq(util.tail_lines(f, 10), { "?ка", "вторая" })
end)

T.done()
