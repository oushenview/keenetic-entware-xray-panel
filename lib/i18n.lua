-- i18n.lua — язык панели: русский (по умолчанию) или английский.
--
-- Выбор хранится в файле lang рядом с panel.conf (одно слово: ru или en).
-- Его пишут установщик (--lang) и POST /lang; sh-воркеры читают тот же файл
-- (xp_init в bin/common.sh). Строки выбираются на месте вызова, обе версии
-- лежат рядом: L("Русский текст", "English text").
--
-- Язык читается один раз — при первом обращении (из каталога panel.conf по
-- XRAY_PANEL_CONF) или явно через init(conf). Таблицы сообщений на уровне
-- модуля не заводить: они вычислились бы до init(conf) — строки собирать
-- внутри функций.

local M = {}

M.DEFAULT = "ru"
M.FILE = "lang"

local current

function M.valid(lang)
  return lang == "ru" or lang == "en"
end

--- Путь к файлу выбора языка: рядом с panel.conf.
function M.path(conf_path)
  conf_path = conf_path or os.getenv("XRAY_PANEL_CONF") or "/opt/etc/xray-panel/panel.conf"
  return (conf_path:match("^(.*)/[^/]*$") or ".") .. "/" .. M.FILE
end

--- Прочитать выбор из файла; нет файла или в нём не ru/en — язык по умолчанию.
function M.read(path)
  local f = io.open(path, "rb")
  if not f then return M.DEFAULT end
  local word = (f:read(64) or ""):match("^%s*(%a+)%s*$")
  f:close()
  return M.valid(word) and word or M.DEFAULT
end

--- Взять язык из каталога panel.conf (conf — таблица conf.load()).
function M.init(conf)
  current = M.read(M.path(conf and conf._path))
  return current
end

function M.get()
  if not current then M.init() end
  return current
end

function M.set(lang)
  if M.valid(lang) then current = lang end
end

--- Строка на текущем языке: L("по-русски", "in English").
function M.L(ru, en)
  if en ~= nil and M.get() == "en" then return en end
  return ru
end

--- Сохранить выбор (атомарно; права — по umask сервиса).
function M.save(conf, lang)
  if not M.valid(lang) then return nil, "bad lang" end
  local path = M.path(conf and conf._path)
  local tmp = path .. ".tmp" .. tostring(math.random(100000, 999999))
  local f, err = io.open(tmp, "wb")
  if not f then return nil, err end
  local ok, werr = f:write(lang, "\n")
  f:close()
  if not ok then
    os.remove(tmp)
    return nil, werr
  end
  local rok, rerr = os.rename(tmp, path)
  if not rok then
    os.remove(tmp)
    return nil, rerr
  end
  current = lang
  return true
end

return M
