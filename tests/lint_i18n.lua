-- tests/lint_i18n.lua — все сообщения для пользователя есть на двух языках.
--
--   lua5.4 tests/lint_i18n.lua        (из корня репозитория; запускает tests/run_all.sh)
--
-- Правила:
--   * Lua (lib/, bin/*.lua, www/cgi-bin/api.lua) и www/app.js: строковый литерал
--     с кириллицей (вне комментариев) — только первый аргумент L("по-русски", "in English"),
--     сразу за ним — запятая и английский вариант.
--   * sh-скрипты: строка в кавычках с кириллицей (вне комментариев и heredoc) —
--     только в паре: сразу за ней идёт английская строка ("ru" "en", можно через «\»).
--     Так устроены say/die/xp_log/xp_running/xp_finish/xp_guard_event/xp_t/xp_tr.
--   * www/index.html: строка с русским текстом должна нести data-en (или data-en-title,
--     data-en-placeholder, data-en-aria-label).
-- Намеренные исключения (метка INIT_MARKER, русские формы слов, служебные файлы,
-- двуязычные строки) — с пометкой «i18n-ok» в комментарии на той же строке.

local function read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

local function cyr(t) return t:find("[\208\209][\128-\191]") ~= nil end

local problems = 0
local function report(path, s, pos, what)
  local _, n = s:sub(1, pos):gsub("\n", "")
  local line = s:match("[^\n]*", s:sub(1, pos):match(".*\n()") or 1)
  problems = problems + 1
  io.write(path, ":", n + 1, ": ", what, ": ", line:gsub("^%s+", ""):sub(1, 120), "\n")
end

-- Строка, на которой стоит позиция pos, содержит пометку i18n-ok.
local function allowed(s, pos)
  local start = s:sub(1, pos):match(".*\n()") or 1
  local line = s:match("[^\n]*", start)
  return line:find("i18n-ok", 1, true) ~= nil
end

-- Литерал должен идти сразу после «L(» и сопровождаться «, английский».
local function check_wrapped(path, s, i, e)
  if allowed(s, i) then return end
  local before = s:sub(math.max(1, i - 40), i - 1)
  if not before:match("L%(%s*$") then
    report(path, s, i, "русская строка без L(ru, en)")
  elseif not s:match("^%s*,", e + 1) then
    report(path, s, i, "у L() нет английского варианта")
  end
end

---------------------------------------------------------------------------
-- Lua
local function scan_lua(path)
  local s = read(path)
  local i, n = 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if s:sub(i, i + 1) == "--" then
      local lvl = s:match("^%[(=*)%[", i + 2)
      if lvl then
        i = select(2, s:find("]" .. lvl .. "]", i, true)) + 1
      else
        i = (s:find("\n", i, true) or n) + 1
      end
    elseif c == "'" or c == '"' then
      local p = i + 1
      while p <= n do
        local d = s:sub(p, p)
        if d == "\\" then p = p + 2 elseif d == c then break else p = p + 1 end
      end
      if cyr(s:sub(i, p)) then check_wrapped(path, s, i, p) end
      i = p + 1
    elseif c == "[" and s:match("^%[=*%[", i) then
      local lvl = s:match("^%[(=*)%[", i)
      local e = select(2, s:find("]" .. lvl .. "]", i, true))
      if cyr(s:sub(i, e)) then check_wrapped(path, s, i, e) end
      i = e + 1
    else
      i = i + 1
    end
  end
end

---------------------------------------------------------------------------
-- JS
local function scan_js(path)
  local s = read(path)
  local n = #s
  local function skip_str(q, k) -- k — открывающая кавычка; вернуть позицию закрывающей
    local p = k + 1
    while p <= n do
      local c = s:sub(p, p)
      if c == "\\" then
        p = p + 2
      elseif c == q then
        return p
      elseif q == "`" and c == "$" and s:sub(p + 1, p + 1) == "{" then
        local depth = 1
        p = p + 2
        while p <= n and depth > 0 do
          local d = s:sub(p, p)
          if d == "{" then depth = depth + 1; p = p + 1
          elseif d == "}" then depth = depth - 1; p = p + 1
          elseif d == "'" or d == '"' or d == "`" then p = skip_str(d, p) + 1
          else p = p + 1 end
        end
      else
        p = p + 1
      end
    end
    error(path .. ": незакрытая строка")
  end
  local i, prev = 1, ""
  while i <= n do
    local c, two = s:sub(i, i), s:sub(i, i + 1)
    if two == "//" then
      i = (s:find("\n", i, true) or n) + 1
    elseif two == "/*" then
      i = (select(2, s:find("*/", i + 2, true)) or n) + 1
    elseif c == "'" or c == '"' or c == "`" then
      local e = skip_str(c, i)
      if cyr(s:sub(i, e)) then check_wrapped(path, s, i, e) end
      i, prev = e + 1, "a"
    elseif c == "/" and prev:match("[%(,=:%[!&|%?{};]") then
      local p, cls = i + 1, false -- регулярное выражение
      while p <= n do
        local d = s:sub(p, p)
        if d == "\\" then p = p + 2
        elseif d == "[" then cls = true; p = p + 1
        elseif d == "]" then cls = false; p = p + 1
        elseif d == "/" and not cls then break
        else p = p + 1 end
      end
      i, prev = p + 1, "a"
    else
      if not c:match("%s") then prev = c end
      i = i + 1
    end
  end
end

---------------------------------------------------------------------------
-- sh: строки в кавычках, $(…) внутри "…", комментарии, heredoc.
local function scan_sh(path)
  local s = read(path)
  local n = #s
  local strings = {} -- { start, stop, own_text }
  local heredocs = {} -- ожидающие heredoc текущей строки: { word, strip_tabs }

  local cmd -- forward
  -- После конца строки (позиция nl — символ \n) пропустить тела ожидающих heredoc.
  local function after_newline(nl)
    local p = nl + 1
    for _, hd in ipairs(heredocs) do
      while p <= n do
        local e = s:find("\n", p, true) or (n + 1)
        local line = s:sub(p, e - 1)
        if hd[2] then line = line:gsub("^\t+", "") end
        p = e + 1
        if line == hd[1] then break end
      end
    end
    heredocs = {}
    return p
  end

  local function dquote(k) -- k — открывающая "; вернуть позицию закрывающей
    local p, own = k + 1, {}
    while p <= n do
      local c = s:sub(p, p)
      if c == "\\" then
        own[#own + 1] = s:sub(p, p + 1); p = p + 2
      elseif c == '"' then
        strings[#strings + 1] = { k, p, table.concat(own) }
        return p
      elseif c == "$" and s:sub(p + 1, p + 1) == "(" then
        p = cmd(p + 2, ")") + 1
      else
        own[#own + 1] = c; p = p + 1
      end
    end
    error(path .. ": незакрытая строка")
  end

  -- Разбор команд с позиции p до символа stop (")" для $(…)) или до конца файла.
  cmd = function(p, stop)
    local depth = 0
    while p <= n do
      local c = s:sub(p, p)
      local prev = p > 1 and s:sub(p - 1, p - 1) or "\n"
      if c == "\\" then
        p = p + 2
      elseif c == "#" and prev:match("[%s;(|&]") then
        p = s:find("\n", p, true) or (n + 1)
      elseif c == "'" then
        local e = s:find("'", p + 1, true) or n
        strings[#strings + 1] = { p, e, s:sub(p + 1, e - 1) }
        p = e + 1
      elseif c == '"' then
        p = dquote(p) + 1
      elseif c == "$" and s:sub(p + 1, p + 1) == "(" then
        p = cmd(p + 2, ")") + 1
      elseif c == "<" and s:sub(p, p + 1) == "<<" and s:sub(p + 2, p + 2) ~= "<" then
        local q = p + 2
        local strip = s:sub(q, q) == "-"
        if strip then q = q + 1 end
        local word, e = s:match("^%s*['\"]?([%w_]+)['\"]?()", q)
        if word then
          heredocs[#heredocs + 1] = { word, strip }
          p = e
        else
          p = p + 2
        end
      elseif c == "\n" then
        p = after_newline(p)
      elseif stop and c == "(" then
        depth = depth + 1; p = p + 1
      elseif stop and c == ")" then
        if depth == 0 then return p end
        depth = depth - 1; p = p + 1
      else
        p = p + 1
      end
    end
    return p
  end

  cmd(1, nil)
  for _, st in ipairs(strings) do
    local i, e, own = st[1], st[2], st[3]
    if cyr(own) and not allowed(s, i) then
      -- Следующий аргумент — английская строка (возможно, после «\» и перевода строки).
      local rest = s:sub(e + 1, e + 200)
      local paired = rest:match("^[ \t]*[\"']") or rest:match("^[ \t]*\\\n[ \t]*[\"']")
      if not paired then report(path, s, i, "русская строка без английской пары") end
    end
  end
end

---------------------------------------------------------------------------
-- HTML: строка с русским текстом (вне комментариев) несёт data-en*.
local function scan_html(path)
  local s = read(path)
  local pos = 1
  for line in (s .. "\n"):gmatch("([^\n]*)\n") do
    local t = line:gsub("<!%-%-.-%-%->", ""):gsub('data%-en[%w-]*="[^"]*"', "")
    if cyr(t) and not line:find("data-en", 1, true) and not line:find("i18n-ok", 1, true) then
      report(path, s, pos, "русский текст без data-en")
    end
    pos = pos + #line + 1
  end
end

---------------------------------------------------------------------------
local function ls(pattern)
  local out = {}
  local p = io.popen("ls " .. pattern .. " 2>/dev/null")
  for l in p:lines() do out[#out + 1] = l end
  p:close()
  return out
end

local count = 0
for _, f in ipairs(ls("lib/*.lua bin/*.lua www/cgi-bin/api.lua")) do scan_lua(f); count = count + 1 end
scan_js("www/app.js"); count = count + 1
for _, f in ipairs({ "bin/common.sh", "bin/job.sh", "bin/log-guard.sh", "bin/tunnel-check.sh",
  "install.sh", "uninstall.sh", "scripts/set-password.sh", "etc/S85xray-panel.in", "etc/S24xray.in" }) do
  scan_sh(f); count = count + 1
end
scan_html("www/index.html"); count = count + 1

if problems > 0 then
  io.write("Сообщений без английского варианта: ", problems, " (файлов проверено: ", count, ")\n")
  os.exit(1)
end
io.write("Все сообщения двуязычные (файлов проверено: ", count, ")\n")
