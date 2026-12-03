-- gen-icons.lua — рисует PNG-значки панели без внешних программ.
--
--   lua5.4 tools/gen-icons.lua www
--
-- Создаёт icon-180.png (apple-touch-icon), icon-192.png и icon-512.png
-- (манифест, purpose "any maskable"). Геометрия совпадает с www/icon.svg:
-- белый «X» на бирюзовом фоне. Фон без прозрачности и во весь квадрат —
-- система сама скругляет углы; «X» лежит внутри безопасной зоны maskable.
-- PNG собирается вручную: RGB 8 бит, фильтр Up, deflate с фиксированными
-- кодами Хаффмана и LZ77.

local out_dir = arg[1] or "www"

local BG = { 14, 116, 144 }   -- #0e7490
local FG = { 255, 255, 255 }
-- Отрезки «X» в координатах 0..64 (как в icon.svg) и половина толщины линии.
local STROKES = { { 21, 19, 43, 45 }, { 43, 19, 21, 45 } }
local HALF_WIDTH = 3.6
local SS = 4 -- суперсэмплинг 4x4 для сглаживания

---------------------------------------------------------------------------
-- CRC-32 и Adler-32
---------------------------------------------------------------------------
local crc_table = {}
for n = 0, 255 do
  local c = n
  for _ = 1, 8 do
    if c & 1 == 1 then c = 0xEDB88320 ~ (c >> 1) else c = c >> 1 end
  end
  crc_table[n] = c
end

local function crc32(s)
  local c = 0xFFFFFFFF
  for i = 1, #s do
    c = crc_table[(c ~ s:byte(i)) & 0xFF] ~ (c >> 8)
  end
  return c ~ 0xFFFFFFFF
end

local function adler32(bytes, n)
  local a, b = 1, 0
  for i = 1, n do
    a = (a + bytes[i]) % 65521
    b = (b + a) % 65521
  end
  return (b << 16) | a
end

---------------------------------------------------------------------------
-- Deflate: фиксированные коды Хаффмана + LZ77 (окно 32 КБ)
---------------------------------------------------------------------------
local LEN_BASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
  67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEN_EXTRA = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DIST_BASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
  1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DIST_EXTRA = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10,
  11, 11, 12, 12, 13, 13 }

local function new_writer()
  local w = { buf = 0, cnt = 0, out = {} }
  function w.bits(v, n)
    w.buf = w.buf | (v << w.cnt)
    w.cnt = w.cnt + n
    while w.cnt >= 8 do
      w.out[#w.out + 1] = string.char(w.buf & 0xFF)
      w.buf = w.buf >> 8
      w.cnt = w.cnt - 8
    end
  end
  function w.huff(code, len) -- коды Хаффмана пишутся старшим битом вперёд
    local r = 0
    for _ = 1, len do
      r = (r << 1) | (code & 1)
      code = code >> 1
    end
    w.bits(r, len)
  end
  function w.flush()
    if w.cnt > 0 then w.out[#w.out + 1] = string.char(w.buf & 0xFF) end
    w.buf, w.cnt = 0, 0
    return table.concat(w.out)
  end
  return w
end

local function lit(w, v)
  if v <= 143 then w.huff(0x30 + v, 8)
  elseif v <= 255 then w.huff(0x190 + v - 144, 9)
  elseif v <= 279 then w.huff(v - 256, 7)
  else w.huff(0xC0 + v - 280, 8) end
end

local function put_match(w, len, dist)
  local li = #LEN_BASE
  while LEN_BASE[li] > len do li = li - 1 end
  lit(w, 256 + li)
  if LEN_EXTRA[li] > 0 then w.bits(len - LEN_BASE[li], LEN_EXTRA[li]) end
  local di = #DIST_BASE
  while DIST_BASE[di] > dist do di = di - 1 end
  w.huff(di - 1, 5)
  if DIST_EXTRA[di] > 0 then w.bits(dist - DIST_BASE[di], DIST_EXTRA[di]) end
end

local function deflate(bytes, n)
  local w = new_writer()
  w.bits(1, 1) -- BFINAL
  w.bits(1, 2) -- BTYPE = 01, фиксированные коды
  local head, prev = {}, {}
  local MAX_CHAIN, WINDOW = 16, 32768
  local i = 1
  local function insert(pos)
    if pos + 2 <= n then
      local hsh = (bytes[pos] << 16) | (bytes[pos + 1] << 8) | bytes[pos + 2]
      prev[pos] = head[hsh]
      head[hsh] = pos
    end
  end
  while i <= n do
    local best_len, best_dist = 0, 0
    if i + 2 <= n then
      local hsh = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2]
      local cand = head[hsh]
      local chain = 0
      local max_len = math.min(258, n - i + 1)
      while cand and i - cand <= WINDOW and chain < MAX_CHAIN do
        local l = 0
        while l < max_len and bytes[cand + l] == bytes[i + l] do l = l + 1 end
        if l > best_len then
          best_len, best_dist = l, i - cand
          if l == max_len then break end
        end
        cand = prev[cand]
        chain = chain + 1
      end
    end
    if best_len >= 3 then
      put_match(w, best_len, best_dist)
      for p = i, i + best_len - 1 do insert(p) end
      i = i + best_len
    else
      lit(w, bytes[i])
      insert(i)
      i = i + 1
    end
  end
  lit(w, 256) -- конец блока
  return w.flush()
end

local function zlib(bytes, n)
  local a = adler32(bytes, n)
  return "\120\1" .. deflate(bytes, n) .. string.pack(">I4", a)
end

---------------------------------------------------------------------------
-- Рисование
---------------------------------------------------------------------------
local function seg_dist(px, py, x1, y1, x2, y2)
  local dx, dy = x2 - x1, y2 - y1
  local t = ((px - x1) * dx + (py - y1) * dy) / (dx * dx + dy * dy)
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  local cx, cy = x1 + t * dx - px, y1 + t * dy - py
  return math.sqrt(cx * cx + cy * cy)
end

local function coverage(x, y, size)
  local hit = 0
  local scale = 64 / size
  for sy = 0, SS - 1 do
    for sx = 0, SS - 1 do
      local px = (x + (sx + 0.5) / SS) * scale
      local py = (y + (sy + 0.5) / SS) * scale
      for _, s in ipairs(STROKES) do
        if seg_dist(px, py, s[1], s[2], s[3], s[4]) <= HALF_WIDTH then
          hit = hit + 1
          break
        end
      end
    end
  end
  return hit / (SS * SS)
end

local function render(size)
  local rows = {}
  for y = 0, size - 1 do
    local row = {}
    for x = 0, size - 1 do
      local c = coverage(x, y, size)
      for k = 1, 3 do
        row[#row + 1] = math.floor(BG[k] + (FG[k] - BG[k]) * c + 0.5)
      end
    end
    rows[y + 1] = row
  end
  -- Фильтр Up (тип 2) для всех строк, кроме первой (тип 0).
  local bytes, n = {}, 0
  for y = 1, size do
    local row, up = rows[y], rows[y - 1]
    n = n + 1
    bytes[n] = up and 2 or 0
    for i = 1, #row do
      n = n + 1
      bytes[n] = up and ((row[i] - up[i]) & 0xFF) or row[i]
    end
  end
  return bytes, n
end

local function chunk(kind, data)
  return string.pack(">I4", #data) .. kind .. data .. string.pack(">I4", crc32(kind .. data))
end

local function png(size)
  local bytes, n = render(size)
  local ihdr = string.pack(">I4I4BBBBB", size, size, 8, 2, 0, 0, 0)
  return "\137PNG\r\n\26\n" .. chunk("IHDR", ihdr) .. chunk("IDAT", zlib(bytes, n)) .. chunk("IEND", "")
end

for _, size in ipairs({ 180, 192, 512 }) do
  local path = ("%s/icon-%d.png"):format(out_dir, size)
  local f = assert(io.open(path, "wb"))
  local data = png(size)
  f:write(data)
  f:close()
  print(("%s: %d байт"):format(path, #data))
end
