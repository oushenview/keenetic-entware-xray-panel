-- release-notes.lua — раздел версии из CHANGELOG для описания выпуска (update.txt).
--
--   lua5.4 tools/release-notes.lua CHANGELOG.md 1.5.0
-- Печатает дату, затем пункты «что нового» — по строке: выделенное начало пункта
-- (**…**), а если его нет — первое предложение. Разметка Markdown убирается. Код 1 —
-- раздела нет или он пуст.

local path, version = arg[1], arg[2]
local f = assert(io.open(path, "rb"))
local text = f:read("a")
f:close()

local date, items, cur, inside = nil, {}, nil, false
for line in (text .. "\n"):gmatch("(.-)\r?\n") do
  local v, d = line:match("^## (%d+%.%d+%.%d+) — (%d%d%d%d%-%d%d%-%d%d)")
  if line:match("^## ") then
    if inside then break end
    inside = v == version
    date = inside and d or date
  elseif inside then
    local item = line:match("^%- (.*)")
    if item then
      items[#items + 1] = item
      cur = #items
    elseif cur and line:match("^  %S") then
      items[cur] = items[cur] .. " " .. line:match("^%s*(.-)%s*$")
    else
      cur = nil
    end
  end
end

local function plain(s)
  s = s:gsub("%[([^%]]*)%]%([^)]*%)", "%1"):gsub("[`*]", "")
  return (s:gsub("%s+", " "):gsub("^%s+", ""):gsub("[%s.:]+$", ""))
end

local notes = {}
for _, item in ipairs(items) do
  local head = item:match("^%*%*(.-)%*%*")
  if not head then
    -- Первое предложение: до точки с пробелом, за которой идёт новое предложение.
    head = item:match("^(.-[^%.]%.) %u") or item:match("^(.-[^%.]%.) [\208\209]") or item
  end
  notes[#notes + 1] = plain(head)
end
if not date or #notes == 0 then
  io.stderr:write(("%s: нет раздела «## %s — ГГГГ-ММ-ДД» с пунктами\n"):format(path, version))
  os.exit(1)
end
io.write(date, "\n", table.concat(notes, "\n"), "\n")
