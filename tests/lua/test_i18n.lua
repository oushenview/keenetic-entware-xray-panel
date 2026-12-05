local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local i18n = require("i18n")

local function ls(dir)
  local p = io.popen("ls -A '" .. dir .. "'")
  local out = p:read("a")
  p:close()
  return out
end

T.test("path: файл lang рядом с panel.conf", function()
  T.eq(i18n.path("/opt/etc/xray-panel/panel.conf"), "/opt/etc/xray-panel/lang")
  T.eq(i18n.path("/tmp/x/panel.conf"), "/tmp/x/lang")
  T.eq(i18n.path("panel.conf"), "./lang")
end)

T.test("read: нет файла или не ru/en — русский", function()
  local d = T.tmpdir()
  local f = d .. "/lang"
  T.eq(i18n.read(f), "ru", "нет файла")
  for _, c in ipairs({
    { "en\n", "en" }, { "en", "en" }, { "  en  \r\n", "en" }, { "ru\n", "ru" },
    { "de\n", "ru" }, { "english\n", "ru" }, { "EN\n", "ru" }, { "", "ru" }, { "en ru\n", "ru" },
  }) do
    T.write(f, c[1])
    T.eq(i18n.read(f), c[2], ("%q"):format(c[1]))
  end
end)

T.test("init, L, save: выбор из каталога panel.conf", function()
  local d = T.tmpdir()
  local conf = { _path = d .. "/panel.conf" }
  T.eq(i18n.init(conf), "ru", "по умолчанию — русский")
  T.eq(i18n.L("да", "yes"), "да")
  T.eq(i18n.save(conf, "en"), true)
  T.eq(T.read(d .. "/lang"), "en\n")
  T.eq(i18n.get(), "en", "save меняет текущий язык")
  T.eq(i18n.L("да", "yes"), "yes")
  T.eq(i18n.L("только по-русски"), "только по-русски", "без английского варианта — русский")
  T.eq(i18n.init(conf), "en", "перечитывается из файла")

  local ok, err = i18n.save(conf, "de")
  T.eq(ok, nil, "неверный язык")
  T.ok(err)
  T.eq(T.read(d .. "/lang"), "en\n", "неверный язык не записывается")
  T.eq(i18n.save(conf, "ru"), true)
  T.eq(i18n.L("да", "yes"), "да")
  T.eq(ls(d), "lang\n", "временных файлов не остаётся")

  local bad = { _path = d .. "/missing-dir/panel.conf" }
  ok, err = i18n.save(bad, "en")
  T.eq(ok, nil, "каталога нет — ошибка, а не исключение")
  T.ok(err)
  T.eq(i18n.get(), "ru", "при ошибке язык не меняется")
end)

T.test("set: только ru или en", function()
  i18n.set("en")
  T.eq(i18n.get(), "en")
  i18n.set("de")
  T.eq(i18n.get(), "en", "неверный язык не принимается")
  i18n.set("ru")
  T.eq(i18n.get(), "ru")
end)

T.test("xp_load_lang в bin/common.sh читает файл так же, как Lua", function()
  for _, c in ipairs({ "en\n", "en\r\n", " en \n", "ru\n", "de\n", "english\n", "EN\n", "", nil }) do
    local d = T.tmpdir()
    if c then T.write(d .. "/lang", c) end
    local p = io.popen("cd '" .. T.root .. "' && XRAY_PANEL_CONF='" .. d .. "/panel.conf' sh -c '"
      .. ". bin/common.sh; xp_load_lang; printf %s \"$XP_LANG\"'")
    local out = p:read("a")
    p:close()
    T.eq(out, i18n.read(d .. "/lang"), ("%q"):format(c or "нет файла"))
  end
end)

T.test("xp_t, xp_tr, xp_log: строка на языке панели", function()
  local d = T.tmpdir()
  local run = function(lang)
    local p = io.popen("cd '" .. T.root .. "' && JOB_LOG='" .. d .. "/job.log'"
      .. " sh -c '. bin/common.sh; XP_LANG=$1; xp_t \"да\" \"yes\"; echo; xp_tr \"нет\" \"no\"; "
      .. "echo \"$XP_T\"; xp_t \"только по-русски\"; echo; xp_log \"запись\" \"entry\"; xp_log \"одна\"' x " .. lang)
    local out = p:read("a")
    p:close()
    return out
  end
  T.eq(run("ru"), "да\nнет\nтолько по-русски\n")
  T.eq(run("en"), "yes\nno\nтолько по-русски\n", "без английского варианта — русский")
  local log = T.read(d .. "/job.log") or ""
  T.match(log, "%] запись\n")
  T.match(log, "%] entry\n")
  T.match(log, "%] одна\n.*%] одна\n", "без английского варианта — русский в обоих языках")
end)

T.done()
