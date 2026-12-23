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
assert_contains "$(cat "$SB/ctl/fsync.calls" 2>/dev/null)" "$SB/opt/etc/xray/.config.json.new" \
    "новый конфиг записан на накопитель до замены рабочего (питание может пропасть)"
assert_contains "$(cat "$SB/ctl/fsync.calls" 2>/dev/null)" "$SB/opt/etc/xray/.config.json.bak.tmp" "и резервная копия тоже"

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
hold_lock
cgi POST /xray/restart '{}'
expect_status 409 "во время другой операции → 409"
expect_json error.code busy
cgi POST /config/test "$(body mode=link link="$LINK_NEW")"
expect_status 409 "проверка конфига во время операции → 409"
cgi GET /status
expect_json data.busy true "статус показывает занятость"
unhold_lock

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
UPLINK_INTERVAL=0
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
echo 60 >"$SB/ctl/curl_iface_rc"
echo 60 >"$SB/ctl/curl_socks_rc"
cgi POST /tunnel-check '{}'
expect_json data.verdict ok "сертификат не прошёл проверку — туннель всё равно работает"
assert_contains "$(jget data.message)" "дата и время" "подсказка о часах роутера"
rm -f "$SB/ctl/curl_iface_rc" "$SB/ctl/curl_socks_rc"
server_address "$SB/opt/etc/xray/config.json" >"$SB/ctl/stall_hosts"
cgi POST /tunnel-check '{}'
expect_json data.verdict stall "короткие ответы проходят, а данные — нет"
assert_contains "$(jget data.message)" "Выберите другой сервер" "что делать"
rm -f "$SB/ctl/stall_hosts"
cgi GET /status
expect_json data.xray.running false "статус: Xray остановлен"
xray_start
touch "$SB/ctl/curl_broken"
cgi POST /tunnel-check '{}'
expect_status 503 "curl не запускается — это не «сервер недоступен»"
expect_json error.code no_curl
assert_contains "$(jget error.message)" "opkg upgrade libcurl" "подсказка: обновить libcurl"
rm -f "$SB/ctl/curl_broken"
touch "$SB/ctl/ndmc_down"
cgi GET /status
expect_json data.proxy.up false "Proxy0 выключен"
rm -f "$SB/ctl/ndmc_down"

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
section "Готовность к работе без присмотра"
cgi GET /ready
expect_status 200
assert_contains "$(resp)" "KeeneticOS не ответила, её настройки не проверены" "настроек KeeneticOS нет — так и сказано"
assert_contains "$(resp)" "Автопереключение не сработает" "запасных серверов нет"
cat >"$SB/ctl/running-config" <<'EOF'
user admin
    password md5 5f4dcc3b5aa765d61d8327deb882cf99
    tag sstp
!
ip policy Policy1
    description VPN
    permit global Proxy0
!
ip hotspot
    host 02:00:00:00:00:01 policy Policy1
!
interface UsbLte0
    description "Модем"
    security-level public
    ip global 58977
    ping-check profile default
    up
!
interface Proxy0
    security-level public
    ip global 7372
    proxy protocol socks5
    proxy upstream 127.0.0.1 1080
    up
!
service sstp-server
components
    auto-update disable
!
EOF
printf 'google.com\nfacebook.com\n' >"$SB/ctl/ping_hosts"
touch "$SB/ctl/ndm_show"
cgi GET /ready
expect_status 200
assert_contains "$(resp)" "В Proxy0 не включён UDP" "настройки прочитаны"
assert_contains "$(resp)" "Подключение «Модем» проверяется по узлам: google.com, facebook.com" "узлы Ping Check — из ответа роутера"
assert_contains "$(resp)" "Сервер SSTP включён, пользователь для него есть" "SSTP"
assert_contains "$(resp)" "Имя KeenDNS есть" "KeenDNS"
assert_contains "$(resp)" "Через VPN выходят в интернет устройства: 1" "политика с Proxy0"
assert_not_contains "$(resp)" "5f4dcc3b" "паролей в ответе нет"
assert_not_contains "$(resp)" "02:00:00" "адресов устройств в ответе нет"
check "счётчики сходятся" test "$(($(jget data.bad) + $(jget data.warn) + $(jget data.ok)))" = "$(resp | grep -o '"level"' | wc -l)"
cgi GET /report
expect_status 200
assert_contains "$(jget data.text)" "- замечание: В Proxy0 не включён UDP" "замечания есть и в отчёте"
assert_not_contains "$(jget data.text)" "5f4dcc3b" "паролей в отчёте нет"
rm -f "$SB/ctl/running-config" "$SB/ctl/ping_hosts" "$SB/ctl/ndm_show"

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
UPLINK_INTERVAL=0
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
check_no_secrets

finish
