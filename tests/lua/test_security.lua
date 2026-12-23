-- Статические проверки правил безопасности проекта (CLAUDE.md, раздел 3).
local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")

local root = T.root

local function list(cmd)
  local p = io.popen("cd '" .. root .. "' && " .. cmd .. " 2>/dev/null")
  local out = {}
  for l in p:lines() do out[#out + 1] = l end
  p:close()
  return out
end

-- Код без комментариев: для Lua убираем "--…" до конца строки (грубо, но
-- в наших модулях нет строк, содержащих "--").
local function lua_code(path)
  local text = assert(T.read(root .. "/" .. path))
  text = text:gsub("%-%-%[%[.-%]%]", "")
  return (text:gsub("%-%-[^\n]*", ""))
end

T.test("os.execute / io.popen / load — только в lib/util.lua", function()
  local files = list("ls lib/*.lua bin/*.lua www/cgi-bin/*.lua")
  T.ok(#files >= 10, "не найдены файлы lib/*.lua")
  for _, f in ipairs(files) do
    local code = lua_code(f)
    if f ~= "lib/util.lua" then
      T.nomatch(code, "os%.execute", f)
      T.nomatch(code, "io%.popen", f)
    end
    T.nomatch(code, "loadstring", f)
    T.nomatch(code, "dofile", f)
    T.nomatch(code, "[^%w_.]load%s*%(", f)
  end
end)

T.test("util.lua экранирует все аргументы команд", function()
  local util = require("util")
  T.eq(util.shquote("a'b"), "'a'\\''b'")
  T.eq(util.cmdline({ "echo", "$(reboot)", "a b" }), "'echo' '$(reboot)' 'a b'")
  local out = util.capture({ "printf", "%s", "$(echo pwned);`id`" })
  T.eq(out, "$(echo pwned);`id`")
end)

T.test("фронтенд: никаких внешних адресов (offline-first)", function()
  for _, f in ipairs(list("ls www/*.html www/*.js www/*.css www/*.webmanifest www/*.svg")) do
    local text = assert(T.read(root .. "/" .. f))
    text = text:gsub('xmlns="http://www%.w3%.org/2000/svg"', "")
    T.nomatch(text, "https?://", f .. ": внешний адрес")
    T.nomatch(text, "//[%w%-]+%.[%w%-]+%.[a-z]+/", f .. ": адрес без схемы")
  end
end)

T.test("index.html совместим с CSP (без inline-скриптов, стилей и обработчиков)", function()
  local html = assert(T.read(root .. "/www/index.html"))
  for attrs, body in html:gmatch("<script([^>]*)>(.-)</script>") do
    T.match(attrs, 'src="', "inline <script>")
    T.eq(body:match("^%s*$") ~= nil, true, "<script> с содержимым")
  end
  T.nomatch(html, "<style", "inline <style>")
  T.nomatch(html, "%sstyle%s*=", "атрибут style")
  T.nomatch(html, "%son%a+%s*=", "обработчик on*=")
  T.nomatch(html, "javascript:", "javascript: URL")
end)

T.test("app.js не вставляет HTML и не исполняет строки", function()
  local js = assert(T.read(root .. "/www/app.js"))
  for _, bad in ipairs({ "innerHTML", "outerHTML", "insertAdjacentHTML", "document%.write", "eval%(",
    "new Function", "setAttribute%(['\"]on", "setAttribute%(['\"]style", "cssText" }) do
    T.nomatch(js, bad, "app.js: " .. bad)
  end
end)

T.test("все элементы, которые ищет app.js, есть в index.html", function()
  local html = assert(T.read(root .. "/www/index.html"))
  local js = assert(T.read(root .. "/www/app.js"))
  local ids = {}
  for id in html:gmatch('id="([^"]+)"') do
    T.no(ids[id], "повторяющийся id: " .. id)
    ids[id] = true
  end
  local used = {}
  for id in js:gmatch("%$%('([%w%-]+)'%)") do used[id] = true end
  for id in js:gmatch("on%('([%w%-]+)',") do used[id] = true end
  for list_ in js:gmatch("for %(const id of %[([^%]]+)%]") do
    for id in list_:gmatch("'([%w%-]+)'") do used[id] = true end
  end
  for _, t in ipairs({ "status", "servers", "config", "updates" }) do used["tab-" .. t] = true end
  local n = 0
  for id in pairs(used) do
    n = n + 1
    T.ok(ids[id], "в index.html нет элемента #" .. id)
  end
  T.ok(n > 40, "слишком мало найденных id — проверка сломалась")
end)

T.test("sh-скрипты: только POSIX", function()
  local files = list("ls bin/*.sh scripts/*.sh install.sh uninstall.sh etc/S85xray-panel.in tests/*.sh tests/*/*.sh tests/mocks/*")
  T.ok(#files >= 8)
  for _, f in ipairs(files) do
    local text = assert(T.read(root .. "/" .. f))
    T.match(text, "^#!/bin/sh\n", f .. ": shebang должен быть #!/bin/sh")
    local code = text:gsub("\n%s*#[^\n]*", "\n")
    T.nomatch(code, "%[%[%s", f .. ": [[ ]]")
    T.nomatch(code, "\nfunction ", f .. ": function")
    T.nomatch(code, "\n%s*local ", f .. ": local")
    T.nomatch(code, "\n%s*source ", f .. ": source")
    T.nomatch(code, "echo %-e", f .. ": echo -e")
    T.nomatch(code, "%$'", f .. ": $'…'")
    T.nomatch(code, "pipefail", f .. ": pipefail")
  end
end)

T.test("запрещённые инструменты не используются", function()
  local files = list("ls bin/*.sh scripts/*.sh install.sh uninstall.sh etc/S85xray-panel.in lib/*.lua")
  for _, f in ipairs(files) do
    local text = assert(T.read(root .. "/" .. f))
    local code = text:gsub("\n%s*#[^\n]*", "\n"):gsub("%-%-[^\n]*", "")
      :gsub("ping%%?%-check", "") -- раздел настроек KeeneticOS, а не программа ping
    for _, bad in ipairs({ "%f[%w]jq%f[^%w]", "%f[%w]netstat%f[^%w]", "%f[%w]ss %-", "python", "node ", "%f[%w]ping%f[^%w]" }) do
      T.nomatch(code, bad, f .. ": " .. bad)
    end
  end
end)

T.test("в репозитории нет настоящих секретов", function()
  local allowed_uuid = { ["11111111-2222-4333-8444-555555555555"] = true }
  local allowed_key = { ["AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"] = true }
  local files = list("git ls-files --cached --others --exclude-standard | grep -v '%.png$'")
  T.ok(#files > 20, "git ls-files вернул мало файлов")
  for _, f in ipairs(files) do
    local text = T.read(root .. "/" .. f) or ""
    for u in text:gmatch("%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x") do
      T.ok(allowed_uuid[u:lower()], f .. ": похоже на настоящий UUID: " .. u)
    end
    for k in text:gmatch("pbk=([%w_%-]+)") do
      T.ok(allowed_key[k] or #k < 40, f .. ": похоже на настоящий ключ REALITY")
    end
  end
end)

T.test("типы задач согласованы между jobs.lua и job.sh", function()
  local jobs = require("jobs")
  local sh = assert(T.read(root .. "/bin/job.sh"))
  for kind in pairs(jobs.KINDS) do
    T.match(sh, "\n    " .. kind:gsub("%-", "%%-") .. "%) job_", "job.sh не обрабатывает задачу " .. kind)
  end
end)

T.test("версия панели одна и та же", function()
  local app = require("app")
  local v = (T.read(root .. "/VERSION") or ""):match("^%s*(.-)%s*$")
  T.eq(app.VERSION, v, "lib/app.lua и VERSION")
end)

T.done()
