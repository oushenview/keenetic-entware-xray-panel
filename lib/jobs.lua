-- jobs.lua — фоновые задачи (применение конфига, откаты, рестарт,
-- обновление ядра). Все изменения выполняет bin/job.sh под flock;
-- CGI только запускает его и читает состояние из /tmp.
--
-- Блокировка: задача держит её в исключительном режиме, а проверка
-- занятости (busy) берёт на миллисекунды в общем (`flock -s`) — проверки
-- из разных запросов не мешают друг другу, а задача, столкнувшись
-- с проверкой, ждёт до 3 с (job.sh), а не сдаётся.
--
-- Почему не внутри HTTP-запроса: lighttpd завершает CGI-процесс при обрыве
-- соединения (погас экран телефона). Применение конфига, оборванное между
-- «заменил» и «проверил/откатил», оставило бы роутер без туннеля.

local util = require("util")
local L = require("i18n").L
local json = require("json")
local redact = require("redact")

local M = {}

M.KINDS = {
  apply = true,
  ["rollback-config"] = true,
  restart = true,
  ["core-check"] = true,
  ["core-upgrade"] = true,
  ["core-rollback"] = true,
  ["core-delete-backup"] = true,
  ["core-install"] = true,
  ["sub-set"] = true,
  ["sub-update"] = true,
  ["sub-delete"] = true,
  ["updates-check"] = true,
  ["panel-upgrade"] = true,
  ["panel-rollback"] = true,
  ["pkgs-upgrade"] = true,
}

M.FINAL = { ok = true, failed = true, rolled_back = true, critical = true, interrupted = true }

function M.paths(conf)
  local run = conf.RUN_DIR
  return {
    state = run .. "/xray-panel-job.json",
    log = run .. "/xray-panel-job.log",
    core_check = run .. "/xray-panel-core-check.json",
  }
end

--- Файл с конфигом для конкретной задачи или проверки: свой у каждого
--- запроса, чтобы два одновременных запроса не подменили файлы друг друга.
--- id — из util.new_id(), только [a-z0-9-].
function M.staging_path(conf, which, id)
  local prefix = (which == "test") and "/xray-panel-test." or "/xray-panel-candidate."
  return conf.RUN_DIR .. prefix .. id .. ".json"
end

function M.job_script(conf)
  return conf.SHARE_DIR .. "/bin/job.sh"
end

--- Занята ли блокировка (идёт другая операция). Общий режим (-s): две
--- проверки одновременно не дают ложного «занято».
function M.busy(conf)
  local free = util.run({ conf.FLOCK_BIN, "-n", "-s", conf.LOCK_FILE, "true" })
  return not free
end

--- Запустить задачу в фоне. Возвращает id или nil, сообщение.
--- candidate — текст конфига для задачи "apply" или JSON с адресом подписки
--- для "sub-set" (иначе nil). Задачу failover запускает только сторож.
--- Возвращает id или nil и "busy" | сообщение об ошибке.
function M.start(conf, kind, candidate)
  if not M.KINDS[kind] then return nil, L("Неизвестная задача", "Unknown task") end
  if M.busy(conf) then return nil, "busy" end
  local id = util.new_id()
  local staged
  if candidate then
    staged = M.staging_path(conf, "apply", id)
    local ok, err = util.write_file_atomic(staged, candidate)
    if not ok then return nil, L("Не удалось записать временный файл: ", "Could not write a temporary file: ") .. tostring(err) end
  end
  -- job.sh завершается, когда фоновый воркер уже владеет блокировкой
  -- и состояние «в очереди» записано (см. bin/job.sh).
  local _, _, code = util.capture({ conf.SH_BIN, M.job_script(conf), kind, id })
  if code == 0 then return id end
  if staged then os.remove(staged) end
  if code == 75 then return nil, "busy" end
  return nil, (L("Не удалось запустить фоновую задачу (код %s)", "Could not start the background task (code %s)")):format(tostring(code))
end

--- Прочитать состояние текущей/последней задачи и её журнал.
local function read_state(p)
  local text = util.read_file(p.state)
  if not text then return nil end
  local st = json.decode(text)
  if not json.is_object(st) then
    return { status = "unknown", message = L("Состояние задачи повреждено", "The task state is damaged") }
  end
  return st
end

local function unfinished(st)
  return st.status == "running" or st.status == "queued"
end

function M.read(conf, with_log, log_lines)
  local p = M.paths(conf)
  local st = read_state(p)
  if not st then return nil end
  if unfinished(st) and not M.busy(conf) then
    -- Задача пишет итог до того, как отпустит блокировку. Блокировка
    -- свободна — значит, итог (если он есть) уже на диске: перечитать,
    -- иначе задача, завершившаяся между чтением и проверкой, выглядела бы
    -- прерванной. «В очереди» задача бывает только под блокировкой.
    st = read_state(p) or st
    if unfinished(st) then
      st.status = "interrupted"
      st.message = L("Задача прервалась, не завершившись. Проверьте состояние Xray на вкладке «Статус».", "The task was interrupted before it finished. Check the Xray state on the “Status” tab.")
    end
  end
  if with_log then
    local lines = util.tail_lines(p.log, log_lines or 200, 65536) or {}
    st.log = json.array(redact.lines(lines))
  end
  return st
end


--- Синхронная проверка `xray run -test` (без изменения системы).
--- Возвращает: результат ("ok" | "fail" | "busy" | "error"), вывод.
--- Файл для проверки — свой у каждого запроса (права 600 даёт umask 077).
function M.test_sync(conf, text)
  local id = util.new_id()
  local path = M.staging_path(conf, "test", id)
  local ok, err = util.write_file_atomic(path, text)
  if not ok then return "error", L("Не удалось записать временный файл: ", "Could not write a temporary file: ") .. tostring(err) end
  local out, _, code = util.capture({ conf.SH_BIN, M.job_script(conf), "test-sync", id }, { stderr = true })
  os.remove(path)
  out = redact.text(out or "")
  if code == 0 then return "ok", out end
  if code == 75 then return "busy", out end
  if code == 1 then return "fail", out end
  return "error", out
end

--- Последний результат проверки обновлений ядра.
function M.core_check(conf)
  local text = util.read_file(M.paths(conf).core_check)
  if not text then return nil end
  local v = json.decode(text)
  return json.is_object(v) and v or nil
end

return M
