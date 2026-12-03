-- t.lua — минимальный тестовый раннер для юнит-тестов (без зависимостей).
--
--   local T = dofile("tests/lua/t.lua")
--   T.test("название", function() T.eq(1 + 1, 2) end)
--   T.done()

local T = { passed = 0, failed = 0, root = "." }

local here = (arg and arg[0] or ""):match("^(.*)/tests/lua/[^/]+$")
T.root = here or "."
package.path = T.root .. "/lib/?.lua;" .. package.path

local json = require("json")

local function show(v)
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) == "table" and v ~= json.null then
    local ok, s = pcall(json.encode, v)
    if ok and s then return s end
  end
  return tostring(v)
end

local function deep_eq(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do
    if not deep_eq(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

local function fail(msg, level)
  error(msg, (level or 2) + 1)
end

function T.eq(got, want, msg)
  if not deep_eq(got, want) then
    fail(("%s\n      ожидалось: %s\n      получено:  %s"):format(msg or "значения различаются", show(want), show(got)), 2)
  end
end

function T.ok(v, msg)
  if not v then fail(msg or "ожидалось истинное значение", 2) end
end

function T.no(v, msg)
  if v then fail((msg or "ожидалось ложное значение") .. ": " .. show(v), 2) end
end

function T.match(s, pat, msg)
  if type(s) ~= "string" or not s:find(pat) then
    fail(("%s\n      строка: %s\n      шаблон: %s"):format(msg or "нет совпадения", show(s), pat), 2)
  end
end

function T.nomatch(s, pat, msg)
  if type(s) ~= "string" then return end
  local a, b = s:find(pat)
  if a then
    local ctx = s:sub(math.max(1, a - 40), b + 40)
    fail(("%s\n      фрагмент: %s\n      шаблон: %s"):format(msg or "лишнее совпадение", show(ctx), pat), 2)
  end
end

function T.contains(list, value, msg)
  for _, v in ipairs(list or {}) do
    if deep_eq(v, value) then return end
  end
  fail(("%s: %s нет в %s"):format(msg or "значение не найдено", show(value), show(list)), 2)
end

--- Есть ли в списке строка, совпадающая с шаблоном.
function T.any_match(list, pat, msg)
  for _, v in ipairs(list or {}) do
    if type(v) == "string" and v:find(pat) then return end
  end
  fail(("%s: ни одна строка не совпала с %q в %s"):format(msg or "нет совпадения", pat, show(list)), 2)
end

function T.test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    T.passed = T.passed + 1
  else
    T.failed = T.failed + 1
    io.stderr:write(("  ✗ %s\n      %s\n"):format(name, tostring(err)))
  end
end

--- Временный каталог (создаётся через mktemp, удаляется в T.done).
local tmpdirs = {}
function T.tmpdir()
  local p = io.popen('mktemp -d "${TMPDIR:-/tmp}/xp-test.XXXXXX" 2>/dev/null')
  local d = p and p:read("l")
  if p then p:close() end
  assert(d and d ~= "", "mktemp -d не сработал")
  tmpdirs[#tmpdirs + 1] = d
  return d
end

function T.write(path, data, mode)
  local dir = path:match("^(.*)/[^/]*$")
  if dir then os.execute("mkdir -p '" .. dir .. "'") end
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
  if mode then os.execute(("chmod %s '%s'"):format(mode, path)) end
end

function T.read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local d = f:read("a")
  f:close()
  return d
end

function T.done()
  for _, d in ipairs(tmpdirs) do
    if d:match("/xp%-test%.[%w]+$") then os.execute("rm -rf '" .. d .. "'") end
  end
  local name = (arg and arg[0] or "?"):match("([^/]+)$")
  print(("%-28s пройдено: %d, ошибок: %d"):format(name, T.passed, T.failed))
  os.exit(T.failed == 0 and 0 or 1)
end

return T
