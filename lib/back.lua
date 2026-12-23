-- back.lua — возврат с запасного сервера на выбранный.
--
-- Когда выбранный пользователем сервер перестаёт отвечать, автопереключение находит
-- запасной (задача failover в bin/job.sh). Запасной бывает медленнее или в другой стране,
-- и оставаться на нём навсегда нельзя. Какой сервер был выбран, хранит subscription.main
-- (lib/sub.lua, note_switch); файл есть, только пока работает запасной.
--
-- Сторож раз в M.EVERY секунд вызывает M.check: одно TLS-соединение с выбранным сервером
-- мимо туннеля (scout.quick) почти ничего не стоит. Отвечает без перерыва hold секунд —
-- сторож запускает задачу failback: та проверяет сервер по-настоящему, временным Xray, и
-- только потом переключает рабочий.
--
-- Переключение обрывает соединения, а сервер, который то появляется, то пропадает, хуже
-- запасного. Поэтому после неудачной попытки и после возврата, который не продержался и
-- M.SETTLED секунд, ждать перед следующим нужно вдвое дольше.

local util = require("util")
local sub = require("sub")
local scout = require("scout")
local sysinfo = require("sysinfo")

local M = {}

-- Как часто проверять выбранный сервер (столько же — BACK_EVERY в log-guard.sh) и другие:
-- они нужны, только если запасной — из scout.LAST_COUNTRY.
M.EVERY = 300
M.WIDE_EVERY = 1800
-- Сколько секунд и проверок подряд сервер должен отвечать; пределы, до которых время
-- растёт после неудачных попыток и после коротких возвратов.
M.HOLD = 600
M.CHECKS = 2
M.RETRY_MAX = 21600
M.HOLD_MAX = 86400
-- Продержался столько — следующий возврат снова без долгого ожидания.
M.SETTLED = 86400

-- Состояние — RUN_DIR/xray-panel-return.state, время — по /proc/uptime: since — к какой
-- записи о выбранном сервере оно относится; up — последняя проверка, ok — ответил ли он;
-- good_up и good_n — с каких пор и сколько проверок подряд есть на что перейти; wide_up и
-- wide_ok — то же, что up и ok, для других серверов; hold — сколько ждать; tries —
-- попыток вернуться; returned_up — когда туннель вернулся в прошлый раз.
local KEYS = { "since", "up", "ok", "good_up", "good_n", "wide_up", "wide_ok", "hold", "tries", "returned_up" }

local function state_path(conf)
  return conf.RUN_DIR .. "/xray-panel-return.state"
end

function M.load(conf)
  local st = {}
  for _, k in ipairs(KEYS) do st[k] = 0 end
  for k, v in (util.read_file(state_path(conf), 4096) or ""):gmatch("([%w_]+)=(%d+)") do
    if st[k] then st[k] = math.tointeger(tonumber(v)) or 0 end
  end
  return st
end

function M.save(conf, st)
  local out = {}
  for i, k in ipairs(KEYS) do out[i] = ("%s=%d\n"):format(k, st[k]) end
  return util.write_file_atomic(state_path(conf), table.concat(out))
end

local function uptime(conf)
  return math.floor(sysinfo.uptime_seconds(conf.PROC_DIR) or 0)
end

--- Одна проверка. since — время записи о выбранном сервере; main и others — функции
--- «отвечает ли он» и «отвечает ли кто-то ещё, кто лучше запасного» (nil — таких нет).
--- true — пора возвращаться: сторож сейчас запустит задачу.
function M.step(st, up, since, main, others)
  if st.since ~= since then
    -- Сервер перестал отвечать. Недавно с ним так уже было — теперь ждать дольше.
    local soon = st.returned_up > 0 and up - st.returned_up < M.SETTLED
    st.hold = soon and math.min(math.max(st.hold, M.HOLD) * 2, M.HOLD_MAX) or M.HOLD
    st.since, st.tries = since, 0
    st.good_up, st.good_n, st.wide_up, st.wide_ok = 0, 0, 0, 0
  end
  st.up, st.ok = up, main() and 1 or 0
  if not others then
    st.wide_ok = 0
  elseif st.ok == 0 and (st.wide_up == 0 or up - st.wide_up >= M.WIDE_EVERY) then
    st.wide_up, st.wide_ok = up, others() and 1 or 0
  end
  if st.ok == 0 and st.wide_ok == 0 then
    st.good_up, st.good_n = 0, 0
    return false
  end
  if st.good_n == 0 then st.good_up = up end
  st.good_n = st.good_n + 1
  if st.good_n < M.CHECKS or up - st.good_up < st.hold then return false end
  -- Не выйдет — следующая попытка позже; выйдет — это время пригодится, если сервер
  -- скоро пропадёт опять.
  st.good_up, st.good_n, st.tries = 0, 0, st.tries + 1
  st.hold = math.max(st.hold, math.min(st.hold * 2, M.RETRY_MAX))
  return true
end

--- Проверка сторожа (bin/scout.lua back): пора ли возвращаться.
function M.check(conf)
  local r = sub.load_main(conf)
  if not r then return false end
  local prefs = sub.load_prefs(conf)
  local pool = sub.failover_pool(conf, (sub.load_list(conf)), sub.current_config(conf), prefs)
  if not pool then return false end
  if not pool.spare then
    -- Туннель и так на выбранном сервере: например, сторож вернул прежний конфиг.
    sub.clear_main(conf)
    return false
  end
  local list, wide = scout.better(pool, scout.rank(pool, { prefs = prefs }))
  local rest = {}
  for _, s in ipairs(list) do
    if not (pool.main and s.fp == pool.main.fp) then rest[#rest + 1] = s end
  end
  local function answers(servers, max)
    local _, n = scout.quick(conf, "back", servers, max)
    return n > 0
  end
  local st = M.load(conf)
  local go = M.step(st, uptime(conf), r.since,
    function() return pool.main ~= nil and answers({ pool.main }) end,
    wide and #rest > 0 and function() return answers(rest, scout.ANY_MAX) end or nil)
  M.save(conf, st)
  return go
end

--- Автопереключение перешло на сервер s, до него был конфиг prev (см. sub.note_switch).
function M.note(conf, d, s, prev)
  if not sub.note_switch(conf, d, s, prev) then return end
  local st = M.load(conf)
  st.returned_up = uptime(conf)
  M.save(conf, st)
end

--- Пользователь сделал выбор сам: запасной сервер теперь и есть выбранный.
function M.forget(conf)
  sub.clear_main(conf)
  os.remove(state_path(conf))
end

--- Для интерфейса: { name, since, key = nil — в списке его нет, excluded — снят «автовыбор»,
--- fragment — была ли у него включена фрагментация, alive — отвечает ли (nil — ещё не
--- проверялся), wait — через сколько секунд туннель вернётся, если он не пропадёт }. nil —
--- туннель на выбранном сервере. d — результат sub.load_list.
function M.view(conf, d, cur_fp)
  local main, r = sub.main_server(conf, d)
  if not r or (main and main.fp == cur_fp) then return nil end
  local v = { name = main and main.name or r.name, since = r.since, key = main and main.key or nil }
  if r.mask then v.fragment = r.mask.enabled end
  v.excluded = main and sub.load_prefs(conf).exclude[main.key] or nil
  local st = M.load(conf)
  if main and not v.excluded and st.since == r.since and st.up > 0 then
    v.alive = st.ok == 1
    if v.alive and st.good_n > 0 then v.wait = math.max(0, st.hold - (uptime(conf) - st.good_up)) end
  end
  return v
end

return M
