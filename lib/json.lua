-- json.lua — самодостаточный JSON-модуль (RFC 8259) на чистом Lua 5.4.
--
-- Почему свой: в Entware mipselsf-k3.4 нет lua-cjson, а C-расширения и jq
-- запрещены правилами проекта.
--
-- Особенности:
--   * целые числа остаются целыми (1080, а не 1080.0) — Xray не принимает
--     дробную запись для портов;
--   * пустой массив и пустой объект различаются (json.array / json.object);
--   * порядок ключей объектов сохраняется при decode -> encode;
--   * JSON null представлен значением json.null (ключ не теряется);
--   * опционально (opts.comments) понимает комментарии //, /* */ и # —
--     так же, как загрузчик конфигов Xray;
--   * ошибки возвращаются как nil, "сообщение (строка N, столбец M)".

local L = require("i18n").L

local M = {}

local byte, sub, find, format = string.byte, string.sub, string.find, string.format
local concat, utf8char = table.concat, utf8.char
local mtype, tointeger = math.type, math.tointeger

-- Уникальное значение JSON null.
M.null = setmetatable({}, {
  __tostring = function() return "json.null" end,
  __name = "json.null",
})

local ARRAY_MT = { __jsontype = "array" }

local function new_object(keys)
  return setmetatable({}, { __jsontype = "object", __keys = keys or {} })
end

--- Пометить таблицу как JSON-массив (нужно для пустых массивов).
function M.array(t)
  return setmetatable(t or {}, ARRAY_MT)
end

--- Создать упорядоченный JSON-объект из пар ключ/значение:
--- json.obj("a", 1, "b", 2). Пары со значением nil пропускаются.
function M.obj(...)
  local n = select("#", ...)
  local o = new_object()
  local keys = getmetatable(o).__keys
  for i = 1, n, 2 do
    local k, v = select(i, ...)
    if v ~= nil then
      if o[k] == nil then keys[#keys + 1] = k end
      o[k] = v
    end
  end
  return o
end

--- Создать JSON-массив из аргументов: json.arr(1, 2, 3).
function M.arr(...)
  return setmetatable({ ... }, ARRAY_MT)
end

--- Пометить обычную таблицу как JSON-объект (порядок ключей — сортировка).
function M.object(t)
  local mt = getmetatable(t)
  if mt and mt.__jsontype then return t end
  return setmetatable(t or {}, { __jsontype = "object", __keys = {} })
end

--- Установить поле объекта с сохранением порядка (новый ключ — в конец).
function M.set(o, k, v)
  local mt = getmetatable(o)
  if mt and mt.__jsontype == "object" and o[k] == nil and v ~= nil then
    mt.__keys[#mt.__keys + 1] = k
  end
  o[k] = v
  return o
end

function M.is_array(v)
  if type(v) ~= "table" then return false end
  local mt = getmetatable(v)
  if mt and mt.__jsontype then return mt.__jsontype == "array" end
  if v == M.null then return false end
  local n = #v
  if n == 0 then return false end
  local count = 0
  for k in pairs(v) do
    if mtype(k) ~= "integer" or k < 1 or k > n then return false end
    count = count + 1
  end
  return count == n
end

function M.is_object(v)
  if type(v) ~= "table" or v == M.null then return false end
  local mt = getmetatable(v)
  if mt and mt.__jsontype then return mt.__jsontype == "object" end
  return not M.is_array(v)
end

--- Ключи объекта в порядке: сначала исходный порядок, затем новые (сортировка).
function M.keys(o)
  local mt = getmetatable(o)
  local order = mt and mt.__keys
  local out, seen = {}, {}
  if order then
    for _, k in ipairs(order) do
      if o[k] ~= nil and not seen[k] then
        out[#out + 1] = k
        seen[k] = true
      end
    end
  end
  local rest = {}
  for k in pairs(o) do
    if not seen[k] then rest[#rest + 1] = k end
  end
  if #rest > 0 then
    table.sort(rest, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(rest) do out[#out + 1] = k end
  end
  return out
end

---------------------------------------------------------------------------
-- Декодер
---------------------------------------------------------------------------

local ESCAPES = {
  [34] = '"', [92] = "\\", [47] = "/", [98] = "\b",
  [102] = "\f", [110] = "\n", [114] = "\r", [116] = "\t",
}

local function position(s, i)
  local line, last = 1, 0
  local p = 1
  while true do
    local nl = find(s, "\n", p, true)
    if not nl or nl >= i then break end
    line = line + 1
    last = nl
    p = nl + 1
  end
  return line, i - last
end

--- Разобрать JSON-строку. opts: { comments = bool, max_depth = int }.
--- Возвращает значение или nil, сообщение об ошибке.
function M.decode(s, opts)
  if type(s) ~= "string" then return nil, L("ожидалась строка с JSON", "a JSON string was expected") end
  opts = opts or {}
  local allow_comments = opts.comments and true or false
  local max_depth = opts.max_depth or 128
  local len = #s

  local valid, bad = utf8.len(s)
  if not valid then
    local line, col = position(s, bad)
    return nil, format(L("некорректная кодировка UTF-8 (строка %d, столбец %d)", "invalid UTF-8 encoding (line %d, column %d)"), line, col)
  end

  local function fail(i, msg)
    error({ json_error = true, pos = i, msg = msg }, 0)
  end

  local function skip(i)
    while true do
      local j = find(s, "[^ \t\r\n]", i)
      if not j then return len + 1 end
      i = j
      if not allow_comments then return i end
      local c = byte(s, i)
      if c == 47 then -- '/'
        local c2 = byte(s, i + 1)
        if c2 == 47 then
          local e = find(s, "\n", i + 2, true)
          i = e and e + 1 or len + 1
        elseif c2 == 42 then
          local e = find(s, "*/", i + 2, true)
          if not e then fail(i, L("незакрытый комментарий /*", "unclosed comment /*")) end
          i = e + 2
        else
          return i
        end
      elseif c == 35 then -- '#'
        local e = find(s, "\n", i + 1, true)
        i = e and e + 1 or len + 1
      else
        return i
      end
    end
  end

  local function parse_string(i)
    local buf, n = nil, 0
    local j = i + 1
    while true do
      local k = find(s, '["\\\0-\31]', j)
      if not k then fail(i, L("незакрытая строка", "unterminated string")) end
      local c = byte(s, k)
      if c == 34 then
        if buf then
          n = n + 1
          buf[n] = sub(s, j, k - 1)
          return concat(buf), k + 1
        end
        return sub(s, j, k - 1), k + 1
      elseif c == 92 then
        buf = buf or {}
        n = n + 1
        buf[n] = sub(s, j, k - 1)
        local e = byte(s, k + 1)
        if e == 117 then -- \uXXXX
          local hex = sub(s, k + 2, k + 5)
          if not find(hex, "^%x%x%x%x$") then fail(k, L("некорректная escape-последовательность \\u", "invalid \\u escape sequence")) end
          local cp = tonumber(hex, 16)
          local nexti = k + 6
          if cp >= 0xD800 and cp <= 0xDBFF then
            if sub(s, nexti, nexti + 1) ~= "\\u" then fail(k, L("одиночный суррогат UTF-16", "lone UTF-16 surrogate")) end
            local hex2 = sub(s, nexti + 2, nexti + 5)
            if not find(hex2, "^%x%x%x%x$") then fail(nexti, L("некорректная escape-последовательность \\u", "invalid \\u escape sequence")) end
            local lo = tonumber(hex2, 16)
            if lo < 0xDC00 or lo > 0xDFFF then fail(nexti, L("некорректная суррогатная пара UTF-16", "invalid UTF-16 surrogate pair")) end
            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
            nexti = nexti + 6
          elseif cp >= 0xDC00 and cp <= 0xDFFF then
            fail(k, L("одиночный суррогат UTF-16", "lone UTF-16 surrogate"))
          end
          n = n + 1
          buf[n] = utf8char(cp)
          j = nexti
        else
          local r = e and ESCAPES[e]
          if not r then fail(k, L("недопустимая escape-последовательность", "invalid escape sequence")) end
          n = n + 1
          buf[n] = r
          j = k + 2
        end
      else
        fail(k, L("управляющий символ внутри строки (используйте \\n, \\t и т.п.)", "control character inside a string (use \\n, \\t and so on)"))
      end
    end
  end

  local function parse_number(i)
    local p = i
    if byte(s, p) == 45 then p = p + 1 end
    local c = byte(s, p)
    if c == 48 then
      p = p + 1
    elseif c and c >= 49 and c <= 57 then
      p = find(s, "[^0-9]", p) or len + 1
    else
      fail(i, L("некорректное число", "invalid number"))
    end
    local is_float = false
    if byte(s, p) == 46 then
      local q = find(s, "[^0-9]", p + 1) or len + 1
      if q == p + 1 then fail(p, L("некорректное число: после точки нужны цифры", "invalid number: digits are required after the point")) end
      p = q
      is_float = true
    end
    c = byte(s, p)
    if c == 101 or c == 69 then
      p = p + 1
      c = byte(s, p)
      if c == 43 or c == 45 then p = p + 1 end
      local q = find(s, "[^0-9]", p) or len + 1
      if q == p then fail(p, L("некорректное число: неполная экспонента", "invalid number: incomplete exponent")) end
      p = q
      is_float = true
    end
    local tok = sub(s, i, p - 1)
    local v = tonumber(tok)
    if not is_float then
      v = tointeger(v) or v
    elseif mtype(v) == "integer" then
      v = v + 0.0
    end
    return v, p
  end

  local parse_value

  local function parse_array(i, depth)
    if depth > max_depth then fail(i, L("слишком глубокая вложенность", "nesting is too deep")) end
    local arr, n = {}, 0
    i = skip(i + 1)
    if byte(s, i) == 93 then return setmetatable(arr, ARRAY_MT), i + 1 end
    while true do
      local v
      v, i = parse_value(i, depth)
      n = n + 1
      arr[n] = v
      i = skip(i)
      local c = byte(s, i)
      if c == 44 then
        i = i + 1
      elseif c == 93 then
        return setmetatable(arr, ARRAY_MT), i + 1
      elseif not c then
        fail(i, L("неожиданный конец данных: не закрыт массив", "unexpected end of data: an array is not closed"))
      else
        fail(i, L("ожидалась ',' или ']'", "',' or ']' expected"))
      end
    end
  end

  local function parse_object(i, depth)
    if depth > max_depth then fail(i, L("слишком глубокая вложенность", "nesting is too deep")) end
    local keys, nk = {}, 0
    local obj = new_object(keys)
    i = skip(i + 1)
    if byte(s, i) == 125 then return obj, i + 1 end
    while true do
      local c = byte(s, i)
      if c ~= 34 then
        if not c then fail(i, L("неожиданный конец данных: не закрыт объект", "unexpected end of data: an object is not closed")) end
        fail(i, L("ожидался ключ в двойных кавычках", "a key in double quotes expected"))
      end
      local k
      k, i = parse_string(i)
      i = skip(i)
      if byte(s, i) ~= 58 then fail(i, L("ожидалось ':' после ключа", "':' expected after the key")) end
      local v
      v, i = parse_value(i + 1, depth)
      if obj[k] == nil then
        nk = nk + 1
        keys[nk] = k
      end
      obj[k] = v
      i = skip(i)
      c = byte(s, i)
      if c == 44 then
        i = skip(i + 1)
      elseif c == 125 then
        return obj, i + 1
      elseif not c then
        fail(i, L("неожиданный конец данных: не закрыт объект", "unexpected end of data: an object is not closed"))
      else
        fail(i, L("ожидалась ',' или '}'", "',' or '}' expected"))
      end
    end
  end

  parse_value = function(i, depth)
    i = skip(i)
    local c = byte(s, i)
    if c == 123 then
      return parse_object(i, depth + 1)
    elseif c == 91 then
      return parse_array(i, depth + 1)
    elseif c == 34 then
      return parse_string(i)
    elseif c == 116 then
      if sub(s, i, i + 3) == "true" then return true, i + 4 end
    elseif c == 102 then
      if sub(s, i, i + 4) == "false" then return false, i + 5 end
    elseif c == 110 then
      if sub(s, i, i + 3) == "null" then return M.null, i + 4 end
    elseif c == 45 or (c and c >= 48 and c <= 57) then
      return parse_number(i)
    elseif not c then
      fail(i, L("неожиданный конец данных", "unexpected end of data"))
    end
    fail(i, L("неожиданный символ", "unexpected character"))
  end

  local ok, res = pcall(function()
    local i = 1
    if sub(s, 1, 3) == "\239\187\191" then i = 4 end -- UTF-8 BOM
    local v
    v, i = parse_value(i, 0)
    i = skip(i)
    if i <= len then fail(i, L("лишние данные после JSON", "extra data after JSON")) end
    return v
  end)
  if ok then return res end
  if type(res) == "table" and res.json_error then
    local line, col = position(s, res.pos)
    return nil, format(L("%s (строка %d, столбец %d)", "%s (line %d, column %d)"), res.msg, line, col)
  end
  return nil, L("внутренняя ошибка разбора JSON: ", "internal JSON parser error: ") .. tostring(res)
end

---------------------------------------------------------------------------
-- Кодировщик
---------------------------------------------------------------------------

local ESC_OUT = {
  ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function esc_char(c)
  return ESC_OUT[c] or format("\\u%04x", byte(c))
end

local function encode_string(str)
  if not utf8.len(str) then
    error({ json_error = true, msg = L("строка содержит некорректный UTF-8", "the string contains invalid UTF-8") }, 0)
  end
  return '"' .. str:gsub('[%c"\\]', esc_char) .. '"'
end

local function encode_number(n)
  if mtype(n) == "integer" then return format("%d", n) end
  if n ~= n or n == math.huge or n == -math.huge then
    error({ json_error = true, msg = L("недопустимое число (NaN или бесконечность)", "invalid number (NaN or infinity)") }, 0)
  end
  local iv = tointeger(n)
  if iv and n > -2 ^ 53 and n < 2 ^ 53 then return format("%d", iv) end
  local str = format("%.14g", n)
  if tonumber(str) ~= n then str = format("%.17g", n) end
  return str
end

--- Сериализовать значение. opts: { indent = "  " } для красивого вывода.
--- Возвращает строку или nil, сообщение об ошибке.
function M.encode(value, opts)
  opts = opts or {}
  local indent = opts.indent
  local buf, n = {}, 0
  local seen = {}

  local function put(x)
    n = n + 1
    buf[n] = x
  end

  local enc

  local function newline(level)
    if indent then put("\n" .. string.rep(indent, level)) end
  end

  enc = function(v, level)
    local t = type(v)
    if v == nil or v == M.null then
      put("null")
    elseif t == "boolean" then
      put(v and "true" or "false")
    elseif t == "number" then
      put(encode_number(v))
    elseif t == "string" then
      put(encode_string(v))
    elseif t == "table" then
      if seen[v] then error({ json_error = true, msg = L("циклическая ссылка в данных", "circular reference in the data") }, 0) end
      seen[v] = true
      if M.is_array(v) then
        local count = #v
        if count == 0 then
          put("[]")
        else
          put("[")
          for i = 1, count do
            if i > 1 then put(",") end
            newline(level + 1)
            enc(v[i], level + 1)
          end
          newline(level)
          put("]")
        end
      else
        local keys = M.keys(v)
        if #keys == 0 then
          put("{}")
        else
          put("{")
          for i, k in ipairs(keys) do
            if type(k) ~= "string" then
              error({ json_error = true, msg = L("ключ объекта должен быть строкой", "an object key must be a string") }, 0)
            end
            if i > 1 then put(",") end
            newline(level + 1)
            put(encode_string(k))
            put(indent and ": " or ":")
            enc(v[k], level + 1)
          end
          newline(level)
          put("}")
        end
      end
      seen[v] = nil
    else
      error({ json_error = true, msg = L("тип ", "type ") .. t .. L(" нельзя записать в JSON", " cannot be written to JSON") }, 0)
    end
  end

  local ok, err = pcall(enc, value, 0)
  if not ok then
    if type(err) == "table" and err.json_error then return nil, err.msg end
    return nil, tostring(err)
  end
  return concat(buf)
end

return M
