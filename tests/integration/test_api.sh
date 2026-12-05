#!/bin/sh
# Интеграционные тесты API: настоящий CGI (api.lua) + настоящие фоновые задачи
# (bin/job.sh под flock) + моки роутера (xray, S24xray, opkg, ndmc, curl, /proc).
#
#   sh tests/integration/test_api.sh dash      — воркеры под dash
#   sh tests/integration/test_api.sh busybox   — воркеры и утилиты из BusyBox

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

setup_sandbox "${1:-dash}"
trap teardown EXIT
trap 'exit 130' INT TERM
say "Песочница: $SB (оболочка воркеров: $SH_UNDER_TEST)"
xray_start

###########################################################################
section "Статус"
cgi GET /status
expect_status 200
expect_json ok true
expect_json data.xray.running true "Xray запущен"
expect_json data.xray.listen_tcp true "порт 1080 слушается (TCP)"
# У Xray 26+ постоянного UDP-сокета нет (он открывается на время UDP ASSOCIATE),
# поэтому поля listen_udp в ответе нет — оно вводило бы в заблуждение.
expect_json data.xray.listen_udp "<missing>" "поля listen_udp нет"
expect_json data.xray.version 26.10.29 "версия ядра"
expect_json data.xray.finalmask_supported true
expect_json data.xray.rss_kb 23000
expect_json data.proxy.up true "Proxy0 поднят"
expect_json data.proxy.address 172.20.12.1
expect_json data.server.address old.example.com "сервер из config.json"
expect_json data.server.uuid_masked "1111…5555" "UUID замаскирован"
expect_json data.server.finalmask.enabled true
expect_json data.memory.ram_available_kb 36500
expect_json data.busy false
expect_json data.warnings "[]" "предупреждений нет"
assert_not_contains "$(resp)" "$UUID_TEST" "в статусе нет полного UUID"
assert_not_contains "$(resp)" "$PBK_TEST" "в статусе нет ключа REALITY"

###########################################################################
section "Защита запросов"
HOST_HDR=evil.example:8088 cgi GET /status
expect_status 403 "чужой Host → 403"
expect_json error.code bad_host
HOST_HDR=my.keenetic.net:8088 cgi GET /status
expect_status 200 "my.keenetic.net разрешён"
XRW='' cgi POST /xray/restart '{}'
expect_status 403 "POST без X-Requested-With → 403"
expect_json error.code csrf
CT=text/plain cgi POST /xray/restart '{}'
expect_status 403 "POST с text/plain → 403"
ORIGIN=http://evil.example cgi POST /xray/restart '{}'
expect_status 403 "чужой Origin → 403"
SFS=cross-site cgi POST /xray/restart '{}'
expect_status 403 "Sec-Fetch-Site: cross-site → 403"
CLEN=70000 cgi POST /link/parse '{}'
expect_status 413 "тело больше 64 КБ → 413"
cgi POST /link/parse '[1,2]'
expect_status 400 "тело не объект → 400"
cgi POST /link/parse '{"link": '
expect_status 400 "битый JSON → 400"
cgi GET /nope
expect_status 404 "неизвестный адрес → 404"
cgi GET /config/apply
expect_status 405 "GET на POST-адрес → 405"
cgi POST /status '{}'
expect_status 405 "POST на GET-адрес → 405"
check "ничего не запущено после отклонённых запросов" lock_free
assert_eq "$(cat "$SB/tmp/xray-panel-job.json" 2>/dev/null)" "" "состояние задачи не создано"

###########################################################################
section "Журнал и конфиг"
QS=lines=10 cgi GET /logs
expect_status 200
assert_contains "$(resp)" "started" "в журнале есть запуск Xray"
assert_contains "$(resp)" "1111…5555" "UUID в журнале замаскирован"
assert_not_contains "$(resp)" "$UUID_TEST" "в журнале нет полного UUID"
cgi GET /config
expect_status 200
assert_contains "$(jget data.text)" '"socks-in"' "GET /config отдаёт текст конфига"

###########################################################################
section "Разбор ссылки"
cgi POST /link/parse "$(body link="$LINK_NEW")"
expect_status 200
expect_json data.server.address new.example.net
expect_json data.server.port 8443
expect_json data.server.remark new
expect_json data.server.uuid_masked "1111…5555"
expect_json data.finalmask.enabled true
expect_json data.finalmask.packets tlshello
expect_json data.replaces_custom "[]"
assert_not_contains "$(resp)" "$PBK_TEST" "ключ не возвращается"
# Выход с сервером под другим тегом (как на роутере: «nl-vless») — не ручная
# настройка, предупреждать о потере «дополнительных выходов» не нужно.
cp "$SB/opt/etc/xray/config.json" "$SB/config.saved"
sed 's/"tag":[[:space:]]*"proxy"/"tag": "nl-vless"/' "$SB/config.saved" >"$SB/opt/etc/xray/config.json"
check "в конфиге выход с тегом nl-vless" grep -q '"nl-vless"' "$SB/opt/etc/xray/config.json"
cgi POST /link/parse "$(body link="$LINK_NEW")"
expect_json data.replaces_custom "[]" "тег nl-vless — без ложного предупреждения"
cp "$SB/config.saved" "$SB/opt/etc/xray/config.json"
cgi POST /link/parse "$(body link="vmess://abc")"
expect_status 400 "vmess:// → 400"
expect_json error.code bad_link

###########################################################################
section "Проверка конфига без применения"
cgi POST /config/test "$(body mode=link link="$LINK_NEW" finalmask:='{"enabled":true,"packets":"tlshello","length":"10-20"}')"
expect_status 200
expect_json data.passed true "xray run -test принял конфиг"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" old.example.com "рабочий конфиг не тронут"
touch "$SB/ctl/test_fail"
cgi POST /config/test "$(body mode=link link="$LINK_NEW")"
expect_json data.passed false "xray run -test отклонил конфиг"
assert_contains "$(jget data.output)" "Failed to start" "вывод xray передан"
assert_not_contains "$(resp)" "$UUID_TEST" "в выводе нет полного UUID"
assert_contains "$(resp)" "vless://***" "ссылка в выводе скрыта"
rm -f "$SB/ctl/test_fail"
check "временный файл проверки удалён" no_staged test
"$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_NEW" | sed 's/"port": 1080/"port": 1081/' >"$SB/bad1081.json"
cgi POST /config/test "$(body mode=json text@="$SB/bad1081.json")"
expect_status 422 "нарушение инвариантов → 422"
expect_json error.code invariants
assert_contains "$(jget error.details)" "1080" "подробности: порт 1080"
"$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_NEW" | sed 's/"127.0.0.0\/8",/"127.0.0.0\/8", "geoip:private",/' >"$SB/geo.json"
cgi POST /config/test "$(body mode=json text@="$SB/geo.json")"
expect_status 422 "geoip → 422"
cgi POST /config/test "$(body mode=link link="$LINK_NEW" finalmask:='{"enabled":true,"length":"0-5"}')"
expect_status 400 "length 0-5 → 400"
expect_json error.code bad_finalmask

###########################################################################
section "Применение по ссылке"
PID_BEFORE=$(xray_pid)
cgi POST /config/apply "$(body mode=link link="$LINK_NEW" finalmask:='{"enabled":true,"packets":"tlshello","length":"10-20"}')"
expect_status 200
JOB_ID=$(jget data.job_id)
check "получен id задачи" test -n "$JOB_ID"
wait_job
assert_eq "$JOB_STATUS" ok "задача завершилась успешно"
expect_json data.job.id "$JOB_ID" "та же задача"
expect_json data.job.kind apply
assert_contains "$(jget data.job.log)" "ИТОГ" "журнал задачи отдаётся"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" new.example.net "config.json — новый сервер"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json.bak")" old.example.com "config.json.bak — старый сервер"
assert_eq "$(file_mode "$SB/opt/etc/xray/config.json")" "-rw-------" "config.json: права 600"
assert_eq "$(file_mode "$SB/opt/etc/xray/config.json.bak")" "-rw-------" "config.json.bak: права 600"
check "Xray перезапущен (новый PID)" test "$(xray_pid)" != "$PID_BEFORE"
check "блокировка свободна при работающем Xray (fd 9 не унаследован)" wait_lock_free
check "файл-кандидат удалён" no_staged candidate
JSON_COUNT=0
for f in "$SB"/opt/etc/xray/*.json "$SB"/opt/etc/xray/.*.json; do
    [ -e "$f" ] && JSON_COUNT=$((JSON_COUNT + 1))
done
assert_eq "$JSON_COUNT" 1 "в каталоге Xray нет временных *.json"
cgi GET /status
expect_json data.server.address new.example.net
expect_json data.backups.config.exists true
expect_json data.backups.config.address old.example.com

###########################################################################
section "Возврат предыдущего конфига"
# Настоящий Xray (и мок) не читает файл config.json.bak: формат определяется
# по расширению. Резервная копия должна проверяться через временный .json.
: >"$SB/ctl/xray-test.calls"
cgi POST /config/rollback '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "откат выполнен"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" old.example.com "текущий — старый сервер"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json.bak")" new.example.net "в резерве — новый (можно вернуться)"
TEST_CALL=$(grep 'xray-panel-check\.[0-9]*\.json' "$SB/ctl/xray-test.calls" | head -n 1)
check "резервная копия проверена через временный файл .json" test -n "$TEST_CALL"
assert_eq "${TEST_CALL%% *}" "-rw-------" "временная копия: права 600"
assert_not_contains "$(cat "$SB/ctl/xray-test.calls")" "config.json.bak" "файл .bak в Xray напрямую не передавался"
check "временная копия удалена" no_staged check
assert_contains "$(jget data.job.log)" "проверяю копию config.json.bak" "журнал объясняет проверку копии"
assert_eq "$(file_mode "$SB/opt/etc/xray/config.json")" "-rw-------" "config.json: права 600"
assert_eq "$(file_mode "$SB/opt/etc/xray/config.json.bak")" "-rw-------" "config.json.bak: права 600"

section "Возврат: резервная копия не проходит проверку Xray"
cp "$SB/opt/etc/xray/config.json.bak" "$SB/bak.saved"
{
    echo "// MOCK_INVALID: мок xray отклонит этот конфиг"
    cat "$SB/bak.saved"
} >"$SB/opt/etc/xray/config.json.bak"
PID_BEFORE=$(xray_pid)
cgi POST /config/rollback '{}'
wait_job
assert_eq "$JOB_STATUS" failed "задача: ошибка проверки"
expect_json data.job.step test
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" old.example.com "config.json не тронут"
assert_eq "$(xray_pid)" "$PID_BEFORE" "Xray не перезапускался"
check "временная копия удалена и после ошибки" no_staged check
cp "$SB/bak.saved" "$SB/opt/etc/xray/config.json.bak"
chmod 600 "$SB/opt/etc/xray/config.json.bak"

###########################################################################
section "Автооткат: новый конфиг роняет Xray"
{
    echo "// MOCK_CRASH: мок xray упадёт с этим конфигом"
    "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_NEW"
} >"$SB/crash.json"
cgi POST /config/apply "$(body mode=json text@="$SB/crash.json")"
expect_status 200
wait_job
assert_eq "$JOB_STATUS" rolled_back "задача: откат"
expect_json data.job.failed_step verify "сбой на шаге проверки работы"
expect_json data.job.step rollback
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" old.example.com "рабочий конфиг восстановлен"
cgi GET /status
expect_json data.xray.running true "Xray снова работает"
expect_json data.xray.listen_tcp true

section "Автооткат: Xray не открыл порт"
touch "$SB/ctl/nolisten"
cgi POST /config/apply "$(body mode=link link="$LINK_NEW")"
wait_job 100 &
WAITER=$!
sleep 3
rm -f "$SB/ctl/nolisten"
wait "$WAITER"
cgi GET /job
assert_eq "$(jget data.job.status)" rolled_back "без LISTEN на 1080 — откат"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" old.example.com "рабочий конфиг восстановлен"

section "Ошибка проверки: ничего не меняется"
touch "$SB/ctl/test_fail"
PID_BEFORE=$(xray_pid)
cgi POST /config/apply "$(body mode=link link="$LINK_NEW")"
wait_job
assert_eq "$JOB_STATUS" failed "задача: ошибка"
expect_json data.job.step test
assert_eq "$(xray_pid)" "$PID_BEFORE" "Xray не перезапускался"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" old.example.com "config.json не тронут"
rm -f "$SB/ctl/test_fail"

###########################################################################
section "Перезапуск и занятость"
PID_BEFORE=$(xray_pid)
cgi POST /xray/restart '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "перезапуск выполнен"
check "новый PID" test "$(xray_pid)" != "$PID_BEFORE"
"$FLOCK" "$SB/var/run/xray-panel.lock" sleep 3 &
HOLDER=$!
sleep 0.3
cgi POST /xray/restart '{}'
expect_status 409 "во время другой операции → 409"
expect_json error.code busy
cgi POST /config/test "$(body mode=link link="$LINK_NEW")"
expect_status 409 "проверка конфига во время операции → 409"
cgi GET /status
expect_json data.busy true "статус показывает занятость"
wait "$HOLDER"

section "Опрос статуса не мешает запуску задач"
# Панель опрашивает /status и /job, а каждый опрос на миллисекунды берёт
# блокировку. Раньше (1) задача, столкнувшись с опросом, молча не стартовала,
# (2) опрос, пришедшийся на момент завершения задачи, видел «прервалась».
# Здесь опрос идёт непрерывно: два CGI-опросчика и цикл, который проверяет
# блокировку так же, как jobs.busy(). Опросчики записывают, если увидели
# «interrupted» — в этом разделе ни одна задача не прерывается.
touch "$SB/ctl/poll"
(
    CGI_OUT=$SB/poll1
    while [ -f "$SB/ctl/poll" ]; do
        cgi GET /status
        cgi GET /job
        [ "$(jget data.job.status)" = interrupted ] && jget data.job.id >>"$SB/ctl/seen_interrupted"
    done
) &
P1=$!
(
    CGI_OUT=$SB/poll2
    while [ -f "$SB/ctl/poll" ]; do
        cgi GET /job
        [ "$(jget data.job.status)" = interrupted ] && jget data.job.id >>"$SB/ctl/seen_interrupted"
    done
) &
P2=$!
(
    while [ -f "$SB/ctl/poll" ]; do "$FLOCK" -n -s "$SB/var/run/xray-panel.lock" true; done
) &
P3=$!
FALSE_BUSY=0
i=0
while [ "$i" -lt 10 ]; do
    cgi GET /status
    [ "$(jget data.busy)" = false ] || FALSE_BUSY=$((FALSE_BUSY + 1))
    i=$((i + 1))
done
assert_eq "$FALSE_BUSY" 0 "одновременные опросы не дают ложного «занято»"
RACE_OK=0
RACE_TOTAL=6
i=0
while [ "$i" -lt "$RACE_TOTAL" ]; do
    cgi POST /xray/restart '{}'
    if [ "$RESP_STATUS" = 200 ] && wait_job 100 && [ "$JOB_STATUS" = ok ]; then
        RACE_OK=$((RACE_OK + 1))
    else
        say "    (попытка $i: HTTP $RESP_STATUS, задача: $JOB_STATUS)"
    fi
    wait_lock_free
    i=$((i + 1))
done
assert_eq "$RACE_OK" "$RACE_TOTAL" "все перезапуски во время опроса выполнены"
TESTS_OK=0
i=0
while [ "$i" -lt 4 ]; do
    cgi POST /config/test "$(body mode=link link="$LINK_NEW")"
    [ "$RESP_STATUS" = 200 ] && [ "$(jget data.passed)" = true ] && TESTS_OK=$((TESTS_OK + 1))
    i=$((i + 1))
done
assert_eq "$TESTS_OK" 4 "проверки конфига во время опроса не получают ложный 409"
rm -f "$SB/ctl/poll"
wait "$P1" "$P2" "$P3"
check "опрос ни разу не увидел ложное «прервалась»" test ! -e "$SB/ctl/seen_interrupted"
check "временные файлы проверки удалены" no_staged test

section "Прерванная задача"
wait_lock_free
printf '{"id":"j1-dead","kind":"apply","status":"running","step":"restart","steps":["test","restart"],"started":1,"updated":1,"finished":0,"message":"…"}\n' >"$SB/tmp/xray-panel-job.json"
cgi GET /job
expect_json data.job.status interrupted "задача без воркера → interrupted"

###########################################################################
section "Очистка журнала"
cgi POST /logs/clear '{}'
expect_status 200
assert_eq "$(wc -c <"$SB/tmp/opt-xray.log" | tr -d ' ')" 0 "журнал пуст"

section "Журнал Xray обрезается и без фонового сторожа (все интервалы 0)"
write_panel_conf "$REPO" "LOG_GUARD_INTERVAL=0
WATCHDOG_INTERVAL=0
FAILOVER_INTERVAL=0
XRAY_LOG_MAX_KB=8
XRAY_LOG_KEEP_KB=2"
GUARD="$SH_UNDER_TEST $REPO/bin/log-guard.sh"
# shellcheck disable=SC2086
assert_eq "$(XRAY_PANEL_CONF=$PCONF $GUARD --interval)" 0 "интервал 0 — сторож отключён"
# shellcheck disable=SC2086
check "сторож с интервалом 0 сразу завершается" env XRAY_PANEL_CONF="$PCONF" timeout 5 $GUARD
fill_log() {
    _n=0
    while [ "$_n" -lt 300 ]; do
        echo "2026/12/03 12:00:00 [Warning] тестовая строка журнала номер $_n"
        _n=$((_n + 1))
    done >>"$SB/tmp/opt-xray.log"
    echo "ПОСЛЕДНЯЯ СТРОКА" >>"$SB/tmp/opt-xray.log"
}
fill_log
check "журнал больше лимита (8 КБ)" test "$(wc -c <"$SB/tmp/opt-xray.log")" -gt 8192
cgi GET /status
expect_status 200
LOG_SIZE=$(wc -c <"$SB/tmp/opt-xray.log" | tr -d ' ')
check "открытие панели обрезало журнал до 2 КБ" test "$LOG_SIZE" -le 2400
assert_contains "$(tail -n 2 "$SB/tmp/opt-xray.log")" "ПОСЛЕДНЯЯ СТРОКА" "конец журнала сохранён"
assert_contains "$(tail -n 1 "$SB/tmp/opt-xray.log")" "обрезан до последних 2 КБ" "отметка об обрезке"
expect_json data.log.size "$LOG_SIZE" "статус показывает размер после обрезки"
fill_log
cgi POST /xray/restart '{}'
wait_job
assert_eq "$JOB_STATUS" ok "перезапуск выполнен"
check "операция тоже обрезает журнал" test "$(wc -c <"$SB/tmp/opt-xray.log")" -le 4096
write_panel_conf "$REPO" "LOG_GUARD_INTERVAL=3"
# shellcheck disable=SC2086
assert_eq "$(XRAY_PANEL_CONF=$PCONF $GUARD --interval)" 10 "интервал меньше 10 с поднимается до 10"
write_panel_conf "$REPO"
# shellcheck disable=SC2086
assert_eq "$(XRAY_PANEL_CONF=$PCONF $GUARD --interval)" 60 "по умолчанию — раз в 60 с (сторож Xray)"

###########################################################################
section "Проверка туннеля"
cgi POST /tunnel-check '{}'
expect_status 200
expect_json data.verdict ok "всё работает"
expect_json data.iface.ip 203.0.113.7
expect_json data.iface.http_code 204
expect_json data.socks.time_ms 142
echo 45 >"$SB/ctl/curl_iface_rc"
cgi POST /tunnel-check '{}'
expect_json data.verdict proxy0 "через SOCKS работает, через Proxy0 нет"
assert_contains "$(jget data.iface.ip_error)" "Proxy0" "понятная причина"
echo 97 >"$SB/ctl/curl_socks_rc"
cgi POST /tunnel-check '{}'
expect_json data.verdict server "оба пути не работают — сервер"
xray_stop
cgi POST /tunnel-check '{}'
expect_json data.verdict xray_down "Xray остановлен"
rm -f "$SB/ctl/curl_iface_rc" "$SB/ctl/curl_socks_rc"
cgi GET /status
expect_json data.xray.running false "статус: Xray остановлен"
xray_start
touch "$SB/ctl/ndmc_down"
cgi GET /status
expect_json data.proxy.up false "Proxy0 выключен"
rm -f "$SB/ctl/ndmc_down"

###########################################################################
section "Ядро: проверка обновлений"
cgi GET /core
expect_status 200
expect_json data.version 26.10.29
expect_json data.opkg_version 26.10.29-1
expect_json data.mismatch false
expect_json data.backup.exists false
echo 26.11.9-1 >"$SB/ctl/available_version"
cgi POST /core/check '{}'
wait_job
assert_eq "$JOB_STATUS" ok "проверка выполнена"
assert_contains "$(jget data.job.message)" "26.11.9-1" "найдена новая версия"
cgi GET /core
expect_json data.last_check.upgradable true
expect_json data.last_check.available 26.11.9-1

section "Ядро: обновление (opkg затирает S24xray и config.json)"
INIT_MD5=$(md5sum <"$SB/opt/etc/init.d/S24xray")
CFG_MD5=$(md5sum <"$SB/opt/etc/xray/config.json")
touch "$SB/ctl/clobber_init" "$SB/ctl/clobber_config"
: >"$SB/ctl/opkg.calls"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" ok "обновление выполнено"
rm -f "$SB/ctl/clobber_init" "$SB/ctl/clobber_config"
cgi GET /core
expect_json data.version 26.11.9 "новая версия работает"
expect_json data.backup.exists true "копия старого ядра есть"
expect_json data.backup.version 26.10.29
assert_eq "$(md5sum <"$SB/opt/etc/init.d/S24xray")" "$INIT_MD5" "S24xray восстановлен после opkg"
assert_eq "$(md5sum <"$SB/opt/etc/xray/config.json")" "$CFG_MD5" "config.json восстановлен после opkg"
assert_contains "$(cat "$SB/ctl/opkg.calls")" "--tmp-dir $SB/opt/tmp upgrade xray-core" "opkg: только xray-core, с --tmp-dir"
assert_not_contains "$(cat "$SB/ctl/opkg.calls")" "upgrade xray-core " "никаких других пакетов"
check "временные копии убраны" test ! -e "$SB/tmp/xray-panel-init.saved"
check "блокировка свободна" wait_lock_free

section "Ядро: возврат к резервному и обратно"
cgi POST /core/rollback '{}'
wait_job
assert_eq "$JOB_STATUS" ok "возврат выполнен"
cgi GET /core
expect_json data.version 26.10.29 "работает прежняя версия"
expect_json data.backup.version 26.11.9 "в резерве — новая"
expect_json data.mismatch true "opkg и файл различаются — это показано"
cgi POST /core/rollback '{}'
wait_job
cgi GET /core
expect_json data.version 26.11.9 "можно вернуться обратно"

section "Ядро: удаление резервной копии"
cgi POST /core/backup/delete '{}'
wait_job
assert_eq "$JOB_STATUS" ok
check "xray.bak удалён" test ! -e "$SB/opt/sbin/xray.bak"
cgi POST /core/rollback '{}'
expect_status 409 "откат без копии → 409"

section "Ядро: новое падает во время наблюдения → откат"
echo 26.12.1-1 >"$SB/ctl/available_version"
echo crash >"$SB/ctl/new_broken"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" rolled_back "откат после падения"
expect_json data.job.failed_step verify
cgi GET /core
expect_json data.version 26.11.9 "вернулась рабочая версия"
cgi GET /status
expect_json data.xray.running true "Xray работает"

section "Ядро: новое не запускается на роутере → откат"
echo 26.12.2-1 >"$SB/ctl/available_version"
echo version >"$SB/ctl/new_broken"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" rolled_back
expect_json data.job.failed_step check "сбой на проверке ядра"
cgi GET /core
expect_json data.version 26.11.9

section "Ядро: opkg занят → откат"
# После автоотката opkg считает 26.12.2-1 установленной (как и на роутере),
# поэтому предлагаем следующую версию.
rm -f "$SB/ctl/new_broken"
echo 26.12.4-1 >"$SB/ctl/available_version"
touch "$SB/ctl/upgrade_lock"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" rolled_back
assert_contains "$(jget data.job.message)" "opkg занят" "понятная причина"
rm -f "$SB/ctl/upgrade_lock"

section "Ядро: обновлять нечего"
rm -f "$SB/opt/sbin/xray.bak" "$SB/ctl/available_version"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" ok
assert_contains "$(jget data.job.message)" "обновлять нечего" "сообщение"
check "лишняя копия ядра не создана" test ! -e "$SB/opt/sbin/xray.bak"

section "Ядро: мало места"
echo 26.12.3-1 >"$SB/ctl/available_version"
write_panel_conf "$REPO" "UPGRADE_MIN_FREE_MB=99999999"
XRAY_MD5=$(md5sum <"$SB/opt/sbin/xray")
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" failed
assert_contains "$(jget data.job.message)" "места" "сообщение о месте"
assert_eq "$(md5sum <"$SB/opt/sbin/xray")" "$XRAY_MD5" "ядро не тронуто"
write_panel_conf "$REPO"
rm -f "$SB/ctl/available_version"

###########################################################################
section "Предупреждения статуса"
echo '{}' >"$SB/opt/etc/xray/05_extra.json"
cgi GET /status
assert_contains "$(jget data.warnings)" "05_extra.json" "лишний *.json в каталоге Xray"
rm -f "$SB/opt/etc/xray/05_extra.json"
mv "$SB/opt/etc/xray/config.json" "$SB/config.moved"
cgi GET /status
expect_status 200 "без config.json статус работает"
expect_json data.server null
assert_contains "$(jget data.config_error)" "не найден" "причина"
cgi GET /config
expect_status 404
mv "$SB/config.moved" "$SB/opt/etc/xray/config.json"

###########################################################################
section "Ядро: установка с нуля (нет ни xray-core, ни S24xray)"
xray_stop
cp "$SB/opt/etc/init.d/S24xray" "$SB/S24xray.mock"
rm -f "$SB/opt/sbin/xray" "$SB/opt/sbin/xray.bak" "$SB/opt/etc/init.d/S24xray"
: >"$SB/opt/lib/opkg/status"
cgi GET /status
assert_contains "$(jget data.warnings)" "Ядро Xray не установлено" "статус: ядра нет"
assert_contains "$(jget data.warnings)" "Нет скрипта автозапуска" "статус: нет S24xray"
cgi GET /core
expect_json data.binary_exists false
expect_json data.init_exists false
cgi POST /core/check '{}'
wait_job
assert_contains "$(jget data.job.message)" "Ядро Xray не установлено" "проверка обновлений: «ядра нет», а не «последняя версия»"
cgi GET /core
expect_json data.last_check.missing true
expect_json data.last_check.available "$(cat "$SB/ctl/installed_version")" "версия, которую можно установить"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" failed "обновлять нечего — ядра нет"
assert_contains "$(jget data.job.message)" "Установить ядро" "подсказка про установку"

: >"$SB/ctl/opkg.calls"
cgi POST /core/install '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "ядро установлено"
[ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
assert_eq "$(jget data.job.steps)" '["prepare","install","check","init","test","restart","verify"]' "все шаги установки"
check "xray-core установлен" test -x "$SB/opt/sbin/xray"
assert_contains "$(cat "$SB/ctl/opkg.calls")" "--tmp-dir $SB/opt/tmp install xray-core" "только пакет xray-core, временные файлы — на /opt"
check "S24xray создан и исполняемый" test -x "$SB/opt/etc/init.d/S24xray"
assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" 'GOMEMLIMIT="24MiB"' "S24xray: лимит памяти"
assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" 'GOGC="25"' "S24xray: GOGC"
assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" "run -confdir" "S24xray: Xray читает каталог конфигов"
check "в S24xray подставлены все значения" sh -c "! grep -q '@[A-Z_]*@' '$SB/opt/etc/init.d/S24xray'"
assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" 'UI_LANG="ru"' "S24xray: язык сообщений — язык панели"
check "S24xray разбирается проверяемой оболочкой" "$SH_UNDER_TEST" -n "$SB/opt/etc/init.d/S24xray"
check "PID-файл записан" test -s "$SB/var/run/opt-xray.pid"
cgi GET /status
expect_json data.xray.running true "Xray запущен новым S24xray"
expect_json data.xray.listen_tcp true
assert_not_contains "$(jget data.warnings)" "не установлено" "предупреждение о ядре ушло"
assert_not_contains "$(jget data.warnings)" "автозапуска" "предупреждение о S24xray ушло"

section "Ядро: всё уже установлено — делать нечего"
: >"$SB/ctl/opkg.calls"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" ok
assert_contains "$(jget data.job.message)" "уже установлены" "сообщение"
assert_eq "$(cat "$SB/ctl/opkg.calls")" "" "opkg не вызывался"

section "Ядро есть, S24xray нет: создаётся только скрипт"
"$SB/opt/etc/init.d/S24xray" stop >/dev/null 2>&1
rm -f "$SB/opt/etc/init.d/S24xray"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" ok "скрипт создан, Xray запущен"
assert_contains "$(jget data.job.message)" "Скрипт автозапуска создан" "сообщение"
assert_eq "$(cat "$SB/ctl/opkg.calls")" "" "opkg не вызывался"
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"

section "Ядро: Xray запущен, а скрипта нет — S24xray не создаётся"
mv "$SB/opt/etc/init.d/S24xray" "$SB/S24xray.gen"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" failed "отказ"
assert_contains "$(jget data.job.message)" "уже работает" "причина: Xray уже запущен"
check "S24xray не создан" test ! -e "$SB/opt/etc/init.d/S24xray"
"$SH_UNDER_TEST" "$SB/S24xray.gen" stop >/dev/null 2>&1

section "Ядро: Xray запускает другой скрипт — S24xray не создаётся"
cp "$SB/S24xray.gen" "$SB/opt/etc/init.d/S99xray"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" failed "отказ"
assert_contains "$(jget data.job.message)" "S99xray" "называет мешающий скрипт"
check "S24xray не создан" test ! -e "$SB/opt/etc/init.d/S24xray"
chmod a-x "$SB/opt/etc/init.d/S99xray"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" ok "выключенный (неисполняемый) скрипт не мешает"
"$SB/opt/etc/init.d/S24xray" stop >/dev/null 2>&1
rm -f "$SB/opt/etc/init.d/S99xray"

section "Ядро: opkg не скачал пакет — ничего не меняется"
rm -f "$SB/opt/sbin/xray"
: >"$SB/opt/lib/opkg/status"
touch "$SB/ctl/install_fail"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" failed
expect_json data.job.step install
check "ядро не появилось" test ! -e "$SB/opt/sbin/xray"
rm -f "$SB/ctl/install_fail"

section "Ядро: установленное ядро не запускается — пакет удаляется"
echo version >"$SB/ctl/new_broken"
: >"$SB/ctl/opkg.calls"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" rolled_back "откат: пакет удалён"
expect_json data.job.failed_step check
assert_contains "$(cat "$SB/ctl/opkg.calls")" "remove xray-core" "opkg remove xray-core"
check "ядра нет, как и до установки" test ! -e "$SB/opt/sbin/xray"
check "в базе opkg пакета нет" sh -c "! grep -q xray-core '$SB/opt/lib/opkg/status'"
rm -f "$SB/ctl/new_broken"

section "Чистый роутер: ни конфига, ни каталога /opt/etc/xray"
mv "$SB/opt/etc/xray" "$SB/xray.moved"
cgi POST /core/install '{}'
wait_job
assert_eq "$JOB_STATUS" ok "ядро установлено"
assert_eq "$(jget data.job.steps)" '["prepare","install","check"]' "без шагов запуска"
assert_contains "$(jget data.job.message)" "вставить ссылку" "подсказка: вставить ссылку vless://"
check "Xray не запущен" test -z "$(xray_pid)"
check "каталог конфигов создан" test -d "$SB/opt/etc/xray"

section "Чистый роутер: первая ссылка создаёт конфиг и запускает Xray"
rmdir "$SB/opt/etc/xray"
cgi POST /config/apply "$(body mode=link link="$LINK_NEW")"
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "конфиг применён"
[ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" new.example.net "config.json создан"
assert_eq "$(file_mode "$SB/opt/etc/xray/config.json")" "-rw-------" "config.json: права 600"
check "резервной копии нет — сохранять было нечего" test ! -e "$SB/opt/etc/xray/config.json.bak"
cgi GET /status
expect_json data.xray.running true "Xray работает"
expect_json data.xray.listen_tcp true
"$SB/opt/etc/init.d/S24xray" stop >/dev/null 2>&1
rm -rf "$SB/opt/etc/xray"
mv "$SB/xray.moved" "$SB/opt/etc/xray"
cp "$SB/S24xray.mock" "$SB/opt/etc/init.d/S24xray"
xray_start

###########################################################################
section "Сторож Xray"
WD_STATE=$SB/tmp/xray-panel-watchdog.state
WD_LOG=$SB/tmp/xray-panel-watchdog.log
# Одна проверка сторожа — как в фоновом цикле log-guard.sh.
wd() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --watchdog
}
wd_state() {
    sed -n "s/^$1=//p" "$WD_STATE" 2>/dev/null
}
# «Падение»: процесс завершается сам, PID-файл остаётся (stop его удаляет).
xray_crash() {
    kill "$(xray_pid)" 2>/dev/null
    _i=0
    while [ "$_i" -lt 30 ] && [ -d "$SB/proc/$(xray_pid)" ]; do sleep 0.1; _i=$((_i + 1)); done
}
rm -f "$WD_STATE" "$WD_LOG"
wait_lock_free
xray_start
wd
assert_eq "$(wd_state state)" ok "Xray работает — сторож доволен"
cgi GET /status
expect_json data.watchdog.enabled true "сторож включён"
expect_json data.watchdog.interval 60
expect_json data.watchdog.state ok
expect_json data.watchdog.stale false "сторож отмечается"
expect_json data.watchdog.pidfile true "скрипт запуска пишет PID-файл — сторож может следить"

OLD_XPID=$(xray_pid)
xray_crash
check "PID-файл остался после падения" test -f "$SB/var/run/opt-xray.pid"
wd
assert_eq "$(wd_state state)" suspect "первая неудачная проверка — только подозрение"
check "после первой проверки Xray не перезапускался" test ! -d "$SB/proc/$(xray_pid)"
wd
assert_eq "$(wd_state state)" restarted "вторая подряд — перезапуск"
wait_job
assert_eq "$JOB_STATUS" ok "задача сторожа завершилась успешно"
expect_json data.job.kind watchdog "задача — от сторожа"
check "Xray снова работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)" -a "$(xray_pid)" != "$OLD_XPID"
assert_contains "$(cat "$WD_LOG")" "процесс Xray завершился — перезапускаю Xray" "событие в журнале сторожа"
assert_contains "$(cat "$SB/tmp/opt-xray.log")" "сторож: процесс Xray завершился" "событие видно и в журнале Xray"
assert_eq "$(wd_state last_reason)" dead "причина: процесс завершился"
cgi GET /status
expect_json data.watchdog.restarts_hour 1 "один перезапуск за час"
assert_contains "$(jget data.watchdog.events)" "перезапускаю Xray" "события сторожа в статусе"

section "Сторож: остановка командой stop — не падение"
wait_lock_free
xray_stop
wd
wd
assert_eq "$(wd_state state)" stopped "остановлен вручную — сторож не вмешивается"
check "Xray не запускался" test -z "$(xray_pid)"
xray_start

section "Сторож: во время операции панели Xray не трогает"
wait_lock_free
"$FLOCK" "$SB/var/run/xray-panel.lock" sleep 2 &
LOCK_HOLDER=$!
sleep 0.3
xray_crash
wd
wd
assert_eq "$(wd_state state)" busy "идёт операция — сторож ждёт"
check "Xray не перезапускался во время операции" test ! -d "$SB/proc/$(xray_pid)"
wait "$LOCK_HOLDER"
wd
wd
assert_eq "$(wd_state state)" restarted "операция закончилась — перезапуск"
wait_job

section "Сторож: не больше 3 перезапусков за час"
wait_lock_free
NOW=$(date +%s)
printf 'state=ok\nchecked=%s\nfails=0\nrestarts=%s %s %s\ngave_up=0\nlast_restart=%s\nlast_reason=dead\n' \
    "$NOW" "$((NOW - 100))" "$((NOW - 50))" "$((NOW - 10))" "$((NOW - 10))" >"$WD_STATE"
xray_crash
wd
wd
assert_eq "$(wd_state state)" gave_up "после 3 перезапусков за час — сдаётся"
check "Xray не перезапускался" test ! -d "$SB/proc/$(xray_pid)"
assert_contains "$(cat "$WD_LOG")" "больше не перезапускает" "объяснение в журнале сторожа"
cgi GET /status
assert_contains "$(jget data.warnings)" "падает снова и снова" "предупреждение в статусе"
expect_json data.watchdog.gave_up true
wd
assert_eq "$(wd_state state)" gave_up "и дальше не перезапускает"
xray_start
wd
assert_eq "$(wd_state state)" ok "Xray запустили вручную — сторож снова следит"
assert_eq "$(wd_state gave_up)" 0 "флаг «сдался» сброшен"
assert_contains "$(cat "$WD_LOG")" "снова работает" "событие «снова работает»"
# Перезапуски старше часа не считаются.
printf 'state=ok\nchecked=%s\nfails=0\nrestarts=%s %s %s\ngave_up=0\nlast_restart=0\nlast_reason=\n' \
    "$NOW" "$((NOW - 7300))" "$((NOW - 7200))" "$((NOW - 3700))" >"$WD_STATE"
wd
assert_eq "$(wd_state restarts)" "" "старые перезапуски забыты"

section "Сторож: процесс жив, но порт не слушается"
wait_lock_free
xray_stop
touch "$SB/ctl/nolisten"
xray_start
wd
wd
assert_eq "$(wd_state state)" restarted "порт не слушается две проверки — перезапуск"
assert_eq "$(wd_state last_reason)" port "причина: порт"
wait_job
rm -f "$SB/ctl/nolisten"
wait_lock_free
xray_stop
xray_start

section "Сторож: интервал и выключение"
guard_interval() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --interval
}
assert_eq "$(guard_interval)" 60 "по умолчанию — меньший из интервалов (60 с сторожа Xray)"
echo "WATCHDOG_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 120 "сторож Xray выключен — интервал проверки туннеля (подписка)"
cgi GET /status
expect_json data.watchdog.enabled false "статус: сторож выключен"
echo "FAILOVER_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 300 "и проверка туннеля выключена — интервал журнала"
echo "LOG_GUARD_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 0 "все выключены — без фонового процесса"
write_panel_conf "$REPO" "FAILOVER_INTERVAL=5
WATCHDOG_INTERVAL=0
LOG_GUARD_INTERVAL=0"
assert_eq "$(guard_interval)" 30 "проверка туннеля — не чаще раза в 30 секунд"
write_panel_conf "$REPO"
echo "LOG_GUARD_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 60 "журнал без сторожа, но сторож Xray включён — процесс нужен"
echo "WATCHDOG_INTERVAL=3" >>"$PCONF"
assert_eq "$(guard_interval)" 10 "не чаще раза в 10 секунд"
write_panel_conf "$REPO"

###########################################################################
section "Подписка: подключение"
SUB_URL="https://sub.example.net/api/sub/TOKENsecret42"
LINK_THIRD="vless://$UUID_TEST@third.example.org:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=c3d4&flow=xtls-rprx-vision#third"
SUBF=$SB/opt/etc/xray-panel/subscription.json
SUB_PREFS=$SB/opt/etc/xray-panel/subscription.prefs
SUB_STATE=$SB/tmp/xray-panel-sub.state
FO_STATE=$SB/tmp/xray-panel-failover.state
sub_body() {
    printf '%s\n' "$@" | base64 | tr -d '\n' >"$SB/ctl/sub_body"
}
kv() {
    sed -n "s/^$2=//p" "$1" 2>/dev/null
}
no_sub_temp() {
    for _f in "$SB"/tmp/xray-panel-sub-*; do
        [ -e "$_f" ] && return 1
    done
    return 0
}
sub_body "$LINK_OLD" "$LINK_NEW" "trojan://pw@t.example.com:443#trojan" "$LINK_THIRD"
printf 'profile-title: base64:%s\nprofile-update-interval: 12\nsubscription-userinfo: upload=1073741824; download=2147483648; total=107374182400; expire=%s\nsupport-url: https://t.example/support\nprofile-web-page-url: %s\n' \
    "$(printf 'Тестовый VPN' | base64)" "$(($(date +%s) + 30 * 86400))" "$SUB_URL" >"$SB/ctl/sub_headers"
wait_lock_free
"$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_OLD" >"$SB/opt/etc/xray/config.json"
xray_stop
xray_start
: >"$SB/ctl/curl.argv"

cgi GET /sub
expect_status 200
expect_json data.configured false "подписки ещё нет"
cgi POST /sub/set "$(body url=http://sub.example.net/x)"
expect_status 400 "http:// — отклонено"
expect_json error.code bad_url
cgi POST /sub/set "$(body url="$LINK_NEW")"
expect_status 400 "ссылка на сервер вместо подписки — отклонено"
assert_contains "$(jget error.message)" "один сервер" "понятное сообщение"
XRW='' cgi POST /sub/set "$(body url="$SUB_URL")"
expect_status 403 "без X-Requested-With — 403"
cgi POST /sub/update '{}'
expect_status 409 "обновлять нечего — 409"
cgi POST /sub/set "$(body url="$SUB_URL")"
expect_status 200 "подписка принята"
wait_job
assert_eq "$JOB_STATUS" ok "задача sub-set завершилась успешно"
expect_json data.job.kind sub-set
assert_contains "$(jget data.job.message)" "Тестовый VPN" "в итоге — название подписки"
assert_contains "$(jget data.job.message)" "серверов — 3" "три сервера VLESS"
assert_not_contains "$(cat "$SB/tmp/xray-panel-job.log")" "TOKENsecret42" "в журнале задачи нет токена"
check "файл подписки создан" test -f "$SUBF"
assert_eq "$(file_mode "$SUBF")" "-rw-------" "файл подписки — 600"
assert_eq "$(cat "$SB/ctl/sub_cfg_mode")" "-rw-------" "файл настроек curl — 600"
assert_eq "$(cat "$SB/ctl/sub_ua")" "xray-panel" "User-Agent по умолчанию"
assert_not_contains "$(cat "$SB/ctl/curl.argv")" "TOKENsecret42" "адреса подписки нет в аргументах curl"
assert_contains "$(cat "$SB/ctl/curl.calls")" "sub socks $SUB_URL" "сначала — через туннель"
check "временные файлы подписки удалены" no_sub_temp
check "файл с адресом подписки удалён" no_staged candidate
check "срок обновления записан" test -n "$(kv "$SUB_STATE" next_update)"
cgi GET /status
expect_json data.server.sub_name old "текущий сервер узнан в подписке — его название на вкладке «Статус»"
check "запись о текущем сервере — 600" test "$(file_mode "$SB/opt/etc/xray-panel/subscription.active")" = "-rw-------"

cgi GET /sub
expect_json data.configured true
expect_json data.title "Тестовый VPN"
expect_json data.url_host sub.example.net
expect_json data.via tunnel
expect_json data.interval_hours 12
expect_json data.servers.1.name old
expect_json data.servers.2.address new.example.net
expect_json data.servers.3.name third
expect_json data.servers.1.active true "текущий сервер узнан в списке"
expect_json data.prefs.auto_switch true
expect_json data.failover.ready true "автопереключение готово"
expect_json data.support_url https://t.example/support
expect_json data.userinfo.total 107374182400
assert_contains "$(jget data.skipped)" "trojan — 1" "пропущенный trojan показан"
assert_not_contains "$(resp)" "TOKENsecret42" "в ответе нет токена подписки"
assert_not_contains "$(resp)" "$UUID_TEST" "в ответе нет UUID"
assert_not_contains "$(resp)" "$PBK_TEST" "в ответе нет ключа"
assert_not_contains "$(resp)" "vless://" "в ответе нет ссылок"
KEY_OLD=$(jget data.servers.1.key)
KEY_NEW=$(jget data.servers.2.key)
KEY_THIRD=$(jget data.servers.3.key)

section "Подписка: обновление и ошибки"
echo 7 >"$SB/ctl/sub_socks_rc"
cgi POST /sub/update '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "через туннель не вышло — скачано напрямую"
cgi GET /sub
expect_json data.via direct
echo 6 >"$SB/ctl/sub_direct_rc"
NOW=$(date +%s)
cgi POST /sub/update '{}'
wait_job
assert_eq "$JOB_STATUS" failed "ни через туннель, ни напрямую — ошибка"
assert_contains "$(jget data.job.message)" "Не удалось скачать подписку" "понятное сообщение"
NEXT=$(kv "$SUB_STATE" next_update)
check "повтор — примерно через 15 минут" test "$NEXT" -ge $((NOW + 800)) -a "$NEXT" -le $((NOW + 1000))
cgi GET /sub
expect_json data.servers.3.name third "прежний список сохранён"
assert_contains "$(jget data.last_error)" "DNS" "ошибка видна в интерфейсе"
rm -f "$SB/ctl/sub_socks_rc" "$SB/ctl/sub_direct_rc"
echo 404 >"$SB/ctl/sub_http"
cgi POST /sub/update '{}'
wait_job
assert_contains "$(jget data.job.message)" "404" "код 404 — объяснение"
rm -f "$SB/ctl/sub_http"
cp "$SB/ctl/sub_body" "$SB/ctl/sub_body.good"
printf '<html><body>Subscription page</body></html>' >"$SB/ctl/sub_body"
cgi POST /sub/update '{}'
wait_job
assert_contains "$(jget data.job.message)" "веб-страницу" "веб-страница вместо подписки"
sub_body "trojan://pw@t.example.com:443#only-trojan"
cgi POST /sub/update '{}'
wait_job
assert_eq "$JOB_STATUS" failed "нет серверов VLESS — ошибка"
assert_contains "$(jget data.job.message)" "Прежний список серверов сохранён" "старый список не стёрт"
cp "$SB/ctl/sub_body.good" "$SB/ctl/sub_body"
cgi POST /sub/update '{}'
wait_job
assert_eq "$JOB_STATUS" ok "снова обновилась"
cgi GET /sub
expect_json data.last_error "<missing>" "после успеха ошибки нет"

section "Подписка: переключение сервера"
cgi POST /sub/apply "$(body key=zzz)"
expect_status 400 "неверный ключ — 400"
cgi POST /sub/apply "$(body key=0a0b0c0d)"
expect_status 404 "нет такого сервера — 404"
cgi POST /sub/apply "$(body key="$KEY_NEW")"
expect_status 200
expect_json data.name new
wait_job
assert_eq "$JOB_STATUS" ok "переключение — обычное применение с проверкой"
expect_json data.job.kind apply
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "new.example.net" "в config.json — новый сервер"
check "предыдущий конфиг — в резервной копии" grep -q old.example.com "$SB/opt/etc/xray/config.json.bak"
check "фрагментация сохранена" grep -q '"fragment"' "$SB/opt/etc/xray/config.json"
cgi GET /sub
expect_json data.active "$KEY_NEW" "активный — новый"
expect_json data.servers.2.active true
cgi GET /status
expect_json data.server.sub_name new "на вкладке «Статус» — название сервера из подписки"
cgi POST /sub/apply "$(body key="$KEY_NEW" fragment:='"no"')"
expect_status 400 "fragment не true/false — 400"
cgi POST /sub/apply "$(body key="$KEY_NEW" fragment:=false)"
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "переподключение без фрагментации"
check "фрагментации в конфиге нет" sh -c "! grep -q '\"fragment\"' '$SB/opt/etc/xray/config.json'"
cgi GET /sub
expect_json data.active "$KEY_NEW" "сервер тот же"
cgi POST /sub/apply "$(body key="$KEY_NEW" fragment:=true)"
wait_job
assert_eq "$JOB_STATUS" ok
check "фрагментация снова включена" grep -q '"fragment"' "$SB/opt/etc/xray/config.json"

section "Подписка: выбор пользователя"
cgi POST /sub/prefs '{"auto_switch":"yes"}'
expect_status 400 "не логическое значение — 400"
cgi POST /sub/prefs '{"exclude":["../../x"]}'
expect_status 400 "неверный ключ в списке — 400"
cgi POST /sub/prefs "{\"exclude\":[\"$KEY_THIRD\"]}"
expect_status 200
cgi GET /sub
expect_json data.servers.3.excluded true "сервер исключён из автовыбора"
expect_json data.servers.1.excluded false
cgi POST /sub/prefs '{"auto_switch":false}'
cgi GET /sub
expect_json data.prefs.auto_switch false
expect_json data.failover.ready false
assert_contains "$(jget data.failover.reason)" "выключено" "причина"
check "исключения не потеряны" grep -q "exclude=$KEY_THIRD" "$SUB_PREFS"
assert_eq "$(file_mode "$SUB_PREFS")" "-rw-------" "файл выбора — 600"
cgi POST /sub/prefs '{"auto_switch":true,"exclude":[]}'
expect_json data.prefs.auto_switch true

section "Подписка: автообновление (сторож)"
subtick() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --subscription
}
wait_lock_free
NOW=$(date +%s)
printf 'auto_update=1\nauto_switch=0\nexclude=\n' >"$SUB_PREFS"
printf 'next_update=%s\n' "$((NOW + 3600))" >"$SUB_STATE"
: >"$SB/ctl/curl.calls"
subtick
wait_lock_free
assert_not_contains "$(cat "$SB/ctl/curl.calls")" "sub " "срок не подошёл — не скачивает"
printf 'next_update=%s\n' "$((NOW - 10))" >"$SUB_STATE"
subtick
wait_job
expect_json data.job.kind sub-update "срок подошёл — задача обновления"
assert_eq "$JOB_STATUS" ok "обновление по сроку прошло"
check "следующий срок — через интервал провайдера" test "$(kv "$SUB_STATE" next_update)" -ge $((NOW + 12 * 3600 - 60))
rm -f "$SUB_STATE"
: >"$SB/ctl/curl.calls"
subtick
wait_lock_free
check "после перезагрузки срок восстановлен из файла подписки" test -n "$(kv "$SUB_STATE" next_update)"
assert_not_contains "$(cat "$SB/ctl/curl.calls")" "sub " "и не скачивает раньше срока"
printf 'auto_update=0\nauto_switch=0\nexclude=\n' >"$SUB_PREFS"
printf 'next_update=%s\n' "$((NOW - 10))" >"$SUB_STATE"
subtick
wait_lock_free
assert_not_contains "$(cat "$SB/ctl/curl.calls")" "sub " "автообновление выключено — не скачивает"
rm -f "$SUB_STATE"
subtick
wait_lock_free
check "без автообновления состояние после перезагрузки тоже восстановлено (предупреждения о сроке)" \
    test -n "$(kv "$SUB_STATE" expire)"
assert_not_contains "$(cat "$SB/ctl/curl.calls")" "sub " "и всё равно не скачивает"
assert_eq "$(kv "$FO_STATE" state)" off "автопереключение выключено — не проверяет"

section "Автопереключение: сервер не отвечает — переключение на работающий"
printf 'auto_update=0\nauto_switch=1\nexclude=\n' >"$SUB_PREFS"
rm -f "$FO_STATE" "$SB/tmp/xray-panel-watchdog.log"
echo new.example.net >"$SB/ctl/dead_hosts"
wait_lock_free
subtick
assert_eq "$(kv "$FO_STATE" state)" suspect "первая неудачная проверка — только подозрение"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "new.example.net" "сервер ещё не менялся"
subtick
assert_eq "$(kv "$FO_STATE" state)" switching "вторая подряд — поиск сервера"
wait_job
expect_json data.job.kind failover
assert_eq "$JOB_STATUS" ok "переключился"
assert_contains "$(jget data.job.message)" "«old»" "на первый работающий по порядку"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "old.example.com" "в config.json — old"
check "прежний — в резервной копии" grep -q new.example.net "$SB/opt/etc/xray/config.json.bak"
check "временные конфиги удалены" no_staged candidate
assert_contains "$(cat "$SB/tmp/xray-panel-watchdog.log")" "переключился на сервер «old»" "событие в журнале сторожа"
cgi GET /sub
expect_json data.active "$KEY_OLD"
expect_json data.failover.switches_hour 1
assert_contains "$(jget data.failover.events)" "переключился" "события в ответе"
wait_lock_free
subtick
assert_eq "$(kv "$FO_STATE" state)" ok "новый сервер отвечает"

section "Автопереключение: во время операции панели не проверяет"
"$FLOCK" "$SB/var/run/xray-panel.lock" sleep 2 &
LOCK_HOLDER=$!
sleep 0.3
subtick
assert_eq "$(kv "$FO_STATE" state)" busy "идёт операция — ждёт"
wait "$LOCK_HOLDER"

section "Автопереключение: нет интернета у роутера — не переключает"
echo old.example.com >"$SB/ctl/dead_hosts"
echo 7 >"$SB/ctl/curl_direct_rc"
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" offline "у роутера нет интернета"
wait_lock_free
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "old.example.com" "сервер не менялся"
assert_contains "$(cat "$SB/tmp/xray-panel-watchdog.log")" "нет интернета" "объяснение в журнале"
rm -f "$SB/ctl/curl_direct_rc"

section "Автопереключение: не заработал ни один — прежний сервер возвращается"
printf 'old.example.com\nnew.example.net\nthird.example.org\n' >"$SB/ctl/dead_hosts"
rm -f "$FO_STATE"
subtick
subtick
wait_job
expect_json data.job.kind failover
assert_eq "$JOB_STATUS" rolled_back "ни один не заработал — откат"
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "old.example.com" "возвращён прежний"
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
assert_contains "$(cat "$SB/tmp/xray-panel-watchdog.log")" "оставлен прежний" "событие в журнале сторожа"

section "Автопереключение: исключённые серверы и лимит в час"
printf 'auto_update=0\nauto_switch=1\nexclude=%s %s\n' "$KEY_NEW" "$KEY_THIRD" >"$SUB_PREFS"
rm -f "$FO_STATE"
wait_lock_free
: >"$SB/ctl/curl.calls"
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" na "остальные исключены — переключать не на что"
check "переключить нельзя — туннель не проверяется (трафик не тратится)" sh -c "! grep -q '^socks ' '$SB/ctl/curl.calls'"
check "отпечаток файлов запомнен — Lua не запускается на каждом круге" test -n "$(kv "$FO_STATE" sig)"
cgi GET /sub
assert_contains "$(jget data.failover.reason)" "не на что" "причина в интерфейсе"
printf 'auto_update=0\nauto_switch=1\nexclude=\n' >"$SUB_PREFS"
NOW=$(date +%s)
printf 'state=suspect\nchecked=0\nfails=1\nswitches=%s %s %s\ngave_up=0\nlast_switch=%s\n' \
    "$((NOW - 300))" "$((NOW - 200))" "$((NOW - 100))" "$((NOW - 100))" >"$FO_STATE"
subtick
assert_eq "$(kv "$FO_STATE" state)" gave_up "3 переключения за час — больше не переключает"
wait_lock_free
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "old.example.com" "сервер не менялся"
cgi GET /status
assert_contains "$(jget data.warnings)" "Автопереключение" "предупреждение на вкладке «Статус»"
rm -f "$SB/ctl/dead_hosts"
subtick
assert_eq "$(kv "$FO_STATE" state)" ok "туннель снова работает"
assert_eq "$(kv "$FO_STATE" gave_up)" 0 "флаг «больше не переключает» сброшен"

section "Автопереключение: сервер не из подписки не трогается"
wait_lock_free
cgi POST /config/apply "$(body mode=link link="vless://$UUID_TEST@other.example.com:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=6ba8#other")"
wait_job
echo other.example.com >"$SB/ctl/dead_hosts"
rm -f "$FO_STATE"
: >"$SB/ctl/curl.calls"
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" na "текущий сервер не из подписки — не переключает"
check "и туннель не проверяет" sh -c "! grep -q '^socks ' '$SB/ctl/curl.calls'"
wait_lock_free
assert_eq "$(server_address "$SB/opt/etc/xray/config.json")" "other.example.com" "конфиг не тронут"
cgi GET /sub
expect_json data.active "<missing>" "активного сервера подписки нет"
assert_contains "$(jget data.failover.reason)" "не из подписки" "причина в интерфейсе"
rm -f "$SB/ctl/dead_hosts"

###########################################################################
section "Отчёт для диагностики"
printf '2026/12/04 10:00:00 [Warning] failed to dial old.example.com:443 > vless://%s@old.example.com:443?pbk=%s\n' \
    "$UUID_TEST" "$PBK_TEST" >>"$SB/tmp/opt-xray.log"
cgi GET /report
expect_status 200
REPORT=$(jget data.text)
assert_contains "$REPORT" "Модель: Viva (KN-1910), KeeneticOS 5.1.10" "модель и версия KeeneticOS"
assert_contains "$REPORT" "Ядро: 26." "версия ядра"
assert_contains "$REPORT" "SOCKS-порт слушается: да" "порт"
assert_contains "$REPORT" "Лимиты для Xray (класс 128 МБ): GOMEMLIMIT=24MiB, GOGC=25" "класс памяти"
assert_contains "$REPORT" "Адрес: o***.com:443" "адрес сервера замаскирован"
assert_contains "$REPORT" "Proxy0: up" "Proxy0"
assert_contains "$REPORT" "== Журнал Xray" "журнал Xray"
assert_not_contains "$REPORT" "$UUID_TEST" "в отчёте нет UUID"
assert_not_contains "$REPORT" "$PBK_TEST" "в отчёте нет ключа REALITY"
assert_not_contains "$REPORT" "old.example.com" "в отчёте нет адреса сервера — даже из журнала"
assert_not_contains "$REPORT" "6ba8" "в отчёте нет shortId"
assert_contains "$(jget data.filename)" "xray-panel-report-" "имя файла"
assert_contains "$REPORT" "== Подписка" "раздел о подписке"
assert_contains "$REPORT" "Серверов: 3" "число серверов подписки"
assert_not_contains "$REPORT" "third.example.org" "адреса серверов подписки замаскированы"
assert_not_contains "$REPORT" "sub.example.net" "сайт подписки замаскирован"
assert_not_contains "$REPORT" "TOKENsecret42" "токена подписки нет"
CT=text/plain cgi POST /report '{}'
expect_status 405 "отчёт — только GET"

###########################################################################
section "Подписка: удаление"
wait_lock_free
cgi POST /sub/delete '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "подписка удалена"
check "файл подписки удалён" test ! -f "$SUBF"
check "выбор пользователя удалён" test ! -f "$SUB_PREFS"
check "состояние автопереключения удалено" test ! -f "$FO_STATE"
cgi GET /sub
expect_json data.configured false
cgi POST /sub/delete '{}'
expect_status 409 "удалять нечего — 409"
check "в журнале сторожа нет токена подписки" sh -c "! grep -q TOKENsecret42 '$SB/tmp/xray-panel-watchdog.log'"
check "в журнале Xray нет токена подписки" sh -c "! grep -q TOKENsecret42 '$SB/tmp/opt-xray.log'"

###########################################################################
section "Язык: английский (POST /lang)"
wait_lock_free
LANGF=$SB/opt/etc/xray-panel/lang
cgi GET /status
expect_json data.lang ru "по умолчанию — русский"
cgi POST /lang '{"lang":"de"}'
expect_status 400 "неизвестный язык → 400"
expect_json error.code bad_lang
XRW='' cgi POST /lang '{"lang":"en"}'
expect_status 403 "смена языка защищена от CSRF"
check "отклонённые запросы не создали файл языка" test ! -f "$LANGF"
cgi POST /lang '{"lang":"en"}'
expect_status 200
expect_json data.lang en
assert_eq "$(cat "$LANGF" 2>/dev/null)" en "выбор записан в файл lang"
cgi GET /status
expect_json data.lang en "статус отдаёт выбранный язык"
cgi GET /nope
expect_status 404
expect_json error.message "Unknown API path: /nope" "ошибки API — по-английски"
cgi POST /xray/restart '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "перезапуск выполнен"
expect_json data.job.message "Xray has been restarted and is running." "итог задачи — по-английски"
assert_contains "$(cat "$SB/tmp/xray-panel-job.log")" "RESULT: Xray has been restarted and is running." "журнал задачи — по-английски"
assert_not_contains "$(cat "$SB/tmp/xray-panel-job.log")" "ИТОГ" "русского итога в журнале нет"
write_panel_conf "$REPO" "LOG_GUARD_INTERVAL=0
WATCHDOG_INTERVAL=0
FAILOVER_INTERVAL=0
XRAY_LOG_MAX_KB=8
XRAY_LOG_KEEP_KB=2"
fill_log
cgi GET /status
assert_contains "$(tail -n 1 "$SB/tmp/opt-xray.log")" "was trimmed to the last 2 KB" "сторож пишет в журнал Xray на языке панели"
write_panel_conf "$REPO"
cgi POST /lang '{"lang":"ru"}'
expect_status 200
assert_eq "$(cat "$LANGF" 2>/dev/null)" ru "вернулись к русскому"
cgi GET /nope
expect_json error.message "Неизвестный адрес API: /nope" "ошибки API снова по-русски"

###########################################################################
section "Секреты не утекают"
check "в журнале задач нет UUID" sh -c "! grep -q '$UUID_TEST' '$SB/tmp/xray-panel-job.log'"
check "в журнале задач нет ключа" sh -c "! grep -q '$PBK_TEST' '$SB/tmp/xray-panel-job.log'"
check "в stderr CGI нет UUID" sh -c "! grep -q '$UUID_TEST' '$SB/cgi-stderr.log' 2>/dev/null"
assert_eq "$(cat "$SB/cgi-stderr.log" 2>/dev/null)" "" "CGI не писал ошибок в stderr"

finish
