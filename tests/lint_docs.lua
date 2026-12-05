-- tests/lint_docs.lua — документация: ссылки, якоря и английские копии.
--
--   lua5.4 tests/lint_docs.lua        (из корня репозитория; запускает tests/run_all.sh)
--
-- * Относительные ссылки в README*.md, CHANGELOG*.md, docs/*.md и docs/en/*.md ведут
--   на существующие файлы, а якоря — на существующие заголовки (по правилам GitHub:
--   нижний регистр, без знаков препинания, пробелы → «-», повторы — с «-1», «-2»).
-- * У каждого документа docs/*.md (кроме исторической spec.md) есть английская копия
--   в docs/en/, у README.md — README.en.md, у CHANGELOG.md — CHANGELOG.en.md.
local function read(p) local f = io.open(p, "rb"); if not f then return nil end local s = f:read("a"); f:close(); return s end
local function lower_utf8(t)
  t = t:lower()
  -- А-П (D0 90-9F) -> а-п (D0 B0-BF); Р-Я (D0 A0-AF) -> р-я (D1 80-8F); Ё (D0 81) -> ё (D1 91)
  t = t:gsub("\208([\144-\159])", function(c) return "\208" .. string.char(c:byte() + 32) end)
  t = t:gsub("\208([\160-\175])", function(c) return "\209" .. string.char(c:byte() - 32) end)
  t = t:gsub("\208\129", "\209\145")
  return t
end
local function slug(text)
  text = text:gsub("`", "")
  text = lower_utf8(text)
  local out = {}
  for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if ch:match("^[%w%-_ ]$") then out[#out + 1] = ch
    elseif #ch == 2 and (ch:byte(1) == 208 or ch:byte(1) == 209) then out[#out + 1] = ch end
  end
  return (table.concat(out):gsub(" ", "-"))
end
local anchors_cache = {}
local function anchors(p)
  if anchors_cache[p] then return anchors_cache[p] end
  local s = read(p) or ""
  local set, seen, fence = {}, {}, false
  for line in (s .. "\n"):gmatch("([^\n]*)\n") do
    if line:match("^```") then fence = not fence
    elseif not fence then
      local t = line:match("^#+%s+(.-)%s*$")
      if t then
        local a = slug(t)
        if seen[a] then seen[a] = seen[a] + 1; a = a .. "-" .. seen[a] else seen[a] = 0 end
        set[a] = true
      end
    end
  end
  anchors_cache[p] = set
  return set
end
local bad = 0
local function check_links(p)
  local dir = p:match("^(.*)/[^/]*$") or "."
  local s = read(p)
  local fence = false
  local n = 0
  for line in (s .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    if line:match("^%s*```") then fence = not fence
    elseif not fence then
      local clean = line:gsub("`[^`]*`", "")
      for target in clean:gmatch("%]%(([^)%s]+)%)") do
        if not target:match("^https?:") and not target:match("^mailto:") then
          local file, anchor = target:match("^([^#]*)#?(.*)$")
          local path = file == "" and p or (dir .. "/" .. file)
          if file ~= "" and not read(path) and not io.open(path) then
            bad = bad + 1; print(p .. ":" .. n .. ": нет файла " .. target)
          elseif anchor ~= "" and path:match("%.md$") and not anchors(path)[anchor] then
            bad = bad + 1; print(p .. ":" .. n .. ": нет якоря " .. target)
          end
        end
      end
    end
  end
end

local function ls(pattern)
  local out = {}
  local p = io.popen("ls " .. pattern .. " 2>/dev/null")
  for l in p:lines() do out[#out + 1] = l end
  p:close()
  return out
end

local files = { "README.md", "README.en.md", "CHANGELOG.md", "CHANGELOG.en.md" }
for _, f in ipairs(ls("docs/*.md docs/en/*.md")) do files[#files + 1] = f end
for _, f in ipairs(ls("docs/*.md")) do
  local name = f:match("^docs/(.*)$")
  if name ~= "spec.md" and not read("docs/en/" .. name) then
    bad = bad + 1; print(f .. ": нет английской копии docs/en/" .. name)
  end
end
for _, f in ipairs(files) do check_links(f) end

if bad > 0 then
  io.write("Ошибок в документации: ", bad, "\n")
  os.exit(1)
end
io.write("Ссылки, якоря и английские копии документации в порядке (файлов: ", #files, ")\n")
