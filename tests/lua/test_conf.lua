local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local conf = require("conf")

T.test("parse: значения, кавычки, комментарии, неизвестные ключи", function()
  local v, unknown = conf.parse('# комментарий\n  PANEL_PORT=9000  \nPANEL_HOST="10.0.0.1"\r\nXRAY_LOG=\'/tmp/x.log\'\nFOO=1\nbad line\nlower=1\n')
  T.eq(v.PANEL_PORT, "9000")
  T.eq(v.PANEL_HOST, "10.0.0.1")
  T.eq(v.XRAY_LOG, "/tmp/x.log")
  T.eq(unknown, { "FOO" })
  T.eq(v.FOO, nil)
end)

T.test("load: файл поверх значений по умолчанию, num()", function()
  local d = T.tmpdir()
  T.write(d .. "/panel.conf", "PANEL_PORT=9000\nAPPLY_TIMEOUT=abc\n")
  local c = conf.load(d .. "/panel.conf")
  T.eq(c._loaded, true)
  T.eq(c.PANEL_PORT, "9000")
  T.eq(c:num("PANEL_PORT"), 9000)
  T.eq(c:num("APPLY_TIMEOUT"), 10, "нечисловое значение заменяется значением по умолчанию")
  T.eq(c.XRAY_BIN, "/opt/sbin/xray")
  local c2 = conf.load(d .. "/missing.conf")
  T.eq(c2._loaded, false)
  T.eq(c2.PANEL_HOST, "192.168.1.1")
end)

T.test("все ключи имеют значения по умолчанию", function()
  for _, k in ipairs(conf.KEYS) do T.ok(conf.DEFAULTS[k] ~= nil, "нет значения по умолчанию для " .. k) end
  local n = 0
  for _ in pairs(conf.DEFAULTS) do n = n + 1 end
  T.eq(n, #conf.KEYS, "лишние ключи в DEFAULTS")
end)

T.test("panel.conf.example и panel.conf.example.en совпадают с lib/conf.lua и между собой", function()
  local order = {}
  for _, name in ipairs({ "panel.conf.example", "panel.conf.example.en" }) do
    local text = assert(T.read(T.root .. "/etc/" .. name))
    local seen, keys = {}, {}
    for line in text:gmatch("[^\n]+") do
      local k, v = line:match("^#?%s*([A-Z][A-Z0-9_]*)=(.*)$")
      if k then
        T.ok(conf.DEFAULTS[k] ~= nil, "неизвестный ключ в " .. name .. ": " .. k)
        T.eq(v, conf.DEFAULTS[k], "значение " .. k .. " в " .. name)
        seen[k] = true
        keys[#keys + 1] = k
      end
    end
    for _, k in ipairs(conf.KEYS) do T.ok(seen[k], "ключа нет в " .. name .. ": " .. k) end
    order[#order + 1] = table.concat(keys, " ")
  end
  T.eq(order[2], order[1], "в английском примере те же ключи и в том же порядке")
end)

T.test("bin/common.sh совпадает с lib/conf.lua", function()
  local p = io.popen("cd '" .. T.root .. "' && sh -c '. bin/common.sh; xp_defaults; xp_print_conf' 2>&1")
  local out = p:read("a")
  p:close()
  local got = {}
  for k, v in out:gmatch("([A-Z][A-Z0-9_]*)=([^\n]*)") do got[k] = v end
  for _, k in ipairs(conf.KEYS) do T.eq(got[k], conf.DEFAULTS[k], "common.sh: " .. k) end
  for k in pairs(got) do T.ok(conf.DEFAULTS[k] ~= nil, "лишний ключ в common.sh: " .. k) end
end)

T.test("common.sh читает panel.conf так же, как Lua", function()
  local d = T.tmpdir()
  T.write(d .. "/panel.conf", '# x\nPANEL_PORT=9100\n  XRAY_LOG="/tmp/a b.log"  \nCHECK_TIMEOUT=oops\nEVIL=$(touch ' .. d .. '/pwned)\nXRAY_BIN=$(touch ' .. d .. '/pwned2)\n')
  local p = io.popen("cd '" .. T.root .. "' && XRAY_PANEL_CONF='" .. d .. "/panel.conf' sh -c '. bin/common.sh; xp_init; xp_print_conf' 2>&1")
  local out = p:read("a")
  p:close()
  T.match(out, "\nPANEL_PORT=9100\n")
  T.match(out, "\nXRAY_LOG=/tmp/a b%.log\n")
  T.match(out, "\nCHECK_TIMEOUT=6\n", "нечисловое значение заменено")
  T.match(out, "\nXRAY_BIN=%$%(touch ")
  T.eq(T.read(d .. "/pwned"), nil, "panel.conf не должен исполняться")
  T.eq(T.read(d .. "/pwned2"), nil, "значения panel.conf не должны исполняться")
end)

T.done()
