#!/bin/sh
# Интеграционные тесты фоновой части: сторож Xray, подписка, автопереключение и
# отчёт (bin/log-guard.sh, bin/job.sh, bin/sub.lua) — с моками роутера. Запросы
# и конфиг проверяет test_api.sh, ядро — test_core.sh; наборы независимы, их можно
# запускать одновременно.
#
#   sh tests/integration/test_watch.sh dash|busybox [xray|repair|sub|failover|back|uplink]
#
# dash — воркеры под dash, busybox — воркеры и утилиты из BusyBox. Без последнего
# параметра — все части: сторож Xray, возврат испорченных файлов, подписка,
# автопереключение, возврат на выбранный сервер, связь самого роутера (они тоже не
# зависят друг от друга).

# shellcheck disable=SC2119  # у wait_job необязательный аргумент — сколько ждать
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

PART=${2:-all}
part() { [ "$PART" = all ] || [ "$PART" = "$1" ]; }

setup_sandbox "${1:-dash}"
trap teardown EXIT
trap 'exit 130' INT TERM
say "Песочница: $SB (оболочка воркеров: $SH_UNDER_TEST), часть: $PART"
xray_start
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

if part xray; then
###########################################################################
section "Сторож Xray"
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
hold_lock
xray_crash
wd
wd
assert_eq "$(wd_state state)" busy "идёт операция — сторож ждёт"
check "Xray не перезапускался во время операции" test ! -d "$SB/proc/$(xray_pid)"
unhold_lock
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
wd
assert_eq "$(wd_state state)" ok "порт снова слушается"

section "Сторож: Xray не запустился при включении роутера"
wait_lock_free
xray_stop
rm -f "$WD_STATE" "$WD_LOG"
wd
wd
assert_eq "$(wd_state state)" stopped "роутер работает давно, PID-файла нет — Xray остановили, сторож не вмешивается"
assert_eq "$(wd_state seen)" 0
printf '100.00 150.00\n' >"$SB/proc/uptime"
chmod a-x "$SB/opt/etc/init.d/S24xray"
wd
wd
assert_eq "$(wd_state state)" stopped "автозапуск отключён (S24xray не исполняемый) — не вмешивается"
chmod a+x "$SB/opt/etc/init.d/S24xray"
wd
assert_eq "$(wd_state state)" suspect "роутер только включился, а Xray не работает — подозрение"
printf '160.00 220.00\n' >"$SB/proc/uptime"
wd
assert_eq "$(wd_state state)" restarted "и на второй проверке — сторож запускает Xray"
assert_eq "$(wd_state last_reason)" boot "причина: не запустился при включении"
wait_job
assert_eq "$JOB_STATUS" ok
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
assert_contains "$(cat "$WD_LOG")" "Xray не запустился при включении роутера — запускаю его" "событие в журнале сторожа"
cgi GET /status
expect_json data.watchdog.last_reason boot "причина в статусе"
wait_lock_free
wd
assert_eq "$(wd_state seen)" 1 "Xray работал — это запомнено"
xray_stop
wd
wd
assert_eq "$(wd_state state)" stopped "остановлен командой stop сразу после включения — сторож не вмешивается"
check "Xray не запускался" test -z "$(xray_pid)"

fi

if part repair; then
###########################################################################
section "Сторож: отключение питания испортило config.json — возвращается предыдущий"
wait_lock_free
xray_stop
printf '160.00 220.00\n' >"$SB/proc/uptime"
CONF=$SB/opt/etc/xray/config.json
rm -f "$WD_STATE" "$WD_LOG" "$CONF.failed"
cp "$CONF" "$SB/config.good"
"$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_OLD" >"$CONF.bak"
chmod 600 "$CONF.bak"
: >"$CONF"
wd
wd
wait_job
expect_json data.job.kind watchdog
assert_eq "$JOB_STATUS" rolled_back "задача вернула резервную копию"
assert_contains "$(jget data.job.message)" "config.json был испорчен" "объяснение в итоге задачи"
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
assert_eq "$(server_address "$CONF")" "old.example.com" "в config.json — предыдущий сервер"
assert_eq "$(file_mode "$CONF")" "-rw-------" "config.json: права 600"
check "испорченный файл сохранён" test -f "$CONF.failed"
assert_eq "$(file_mode "$CONF.failed")" "-rw-------" "config.json.failed: права 600"
assert_contains "$(cat "$WD_LOG")" "config.json был испорчен" "событие в журнале сторожа"
cgi GET /status
assert_contains "$(jget data.warnings)" "config.json был испорчен" "предупреждение на вкладке «Статус»"
printf '90000.00 90000.00\n' >"$SB/proc/uptime"
cgi GET /status
assert_not_contains "$(jget data.warnings)" "config.json был испорчен" "через сутки предупреждение уходит"
printf '160.00 220.00\n' >"$SB/proc/uptime"

section "Сторож: config.json испорчен, а резервной копии нет"
wait_lock_free
xray_stop
rm -f "$WD_STATE" "$SB/tmp/xray-panel-repair.state" "$CONF.failed"
mv "$CONF.bak" "$SB/config.bak.saved"
echo '{"broken": ' >"$CONF"
wd
wd
wait_job
assert_eq "$JOB_STATUS" failed "вернуть нечего — ошибка"
assert_eq "$(cat "$CONF")" '{"broken": ' "config.json не тронут"
check "о возврате не сообщается" test ! -e "$SB/tmp/xray-panel-repair.state"
cp "$SB/config.good" "$CONF"
mv "$SB/config.bak.saved" "$CONF.bak"

section "Сторож: питание пропало во время обновления ядра — возвращается xray.bak"
wait_lock_free
xray_stop
rm -f "$WD_STATE" "$WD_LOG"
cp -p "$SB/opt/sbin/xray" "$SB/opt/sbin/xray.bak"
cp -p "$SB/opt/sbin/xray" "$SB/xray.good"
# Самое частое после отключения питания — пустой файл. sh «выполняет» его как
# пустой скрипт с кодом 0, и по одному коду ядро кажется исправным.
: >"$SB/opt/sbin/xray"
cgi GET /status
assert_contains "$(jget data.warnings)" "Ядро Xray не запускается" "предупреждение, пока ядро не возвращено"
wd
wd
wait_job
assert_eq "$JOB_STATUS" rolled_back "ядро возвращено из резервной копии"
check "ядро — то же, что было в копии" cmp -s "$SB/xray.good" "$SB/opt/sbin/xray"
check "прежний файл не удалён, а стал резервной копией" test -e "$SB/opt/sbin/xray.bak" -a ! -s "$SB/opt/sbin/xray.bak"
check "временной ссылки не осталось" test ! -e "$SB/opt/sbin/xray.prev"
assert_contains "$(jget data.job.message)" "ядро Xray не запускалось" "объяснение в итоге задачи"
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
check "config.json не тронут" cmp -s "$SB/config.good" "$CONF"
cgi GET /status
assert_contains "$(jget data.warnings)" "Ядро Xray не запускалось" "предупреждение на вкладке «Статус»"
assert_not_contains "$(jget data.warnings)" "Ядро Xray не запускается" "а про испорченное ядро — уже нет"

section "Сторож: ядро обновили по SSH, и оно не понимает прежнюю запись конфига"
wait_lock_free
xray_stop
rm -f "$WD_STATE" "$WD_LOG" "$SB/tmp/xray-panel-repair.state" "$CONF.failed"
MKCONFIG_NESTED=1 "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_NEW" >"$CONF"
cp "$CONF" "$SB/nested.json"
sed 's/^MOCK_BROKEN=.*/MOCK_BROKEN=novnext/' "$SB/xray.good" >"$SB/opt/sbin/xray"
printf '100.00 150.00\n' >"$SB/proc/uptime"
wd
wd
wait_job
assert_eq "$JOB_STATUS" rolled_back "сторож запустил Xray"
[ "$JOB_STATUS" = rolled_back ] || say "$(jget data.job.log)"
assert_contains "$(jget data.job.message)" "config.json переведён в новую" "сказано, что сделано"
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
assert_eq "$(server_address "$CONF")" new.example.net "сервер — прежний, а не из резервной копии"
check "в config.json новая запись" sh -c "! grep -q vnext '$CONF'"
check "прежний файл сохранён" cmp -s "$SB/nested.json" "$CONF.failed"
assert_contains "$(cat "$WD_LOG")" "не понимало прежнюю запись" "событие в журнале сторожа"
cgi GET /status
assert_not_contains "$(jget data.warnings)" "испорчен" "ложного предупреждения об испорченном файле нет"
wait_lock_free
xray_stop
cp -p "$SB/xray.good" "$SB/opt/sbin/xray"
cp "$SB/config.good" "$CONF"
xray_start

section "Сторож: Xray не хватает памяти — ничего не подменяет и пробует ещё"
wait_lock_free
rm -f "$SB/tmp/xray-panel-repair.state" "$CONF.failed" "$WD_STATE" "$WD_LOG"
cp -p "$SB/xray.good" "$SB/opt/sbin/xray.bak"
printf '# резервная копия\n' >>"$SB/opt/sbin/xray.bak"
printf '86400.00 160000.00\n' >"$SB/proc/uptime"
wd
touch "$SB/ctl/oom"
xray_crash
wd
wd
wait_job
assert_eq "$JOB_STATUS" failed "перезапуск не помог"
check "ядро не подменено" cmp -s "$SB/xray.good" "$SB/opt/sbin/xray"
check "config.json не подменён" cmp -s "$SB/config.good" "$CONF"
check "о возврате не сообщается" test ! -e "$SB/tmp/xray-panel-repair.state"
check "PID-файла нет — как после команды stop" test ! -e "$SB/var/run/opt-xray.pid"
wait_lock_free
wd
assert_eq "$(wd_state state)" suspect "но это не остановка: сторож пробует снова"
wd
assert_eq "$(wd_state state)" restarted "вторая попытка"
assert_eq "$(wd_state last_reason)" dead "причина — прежняя"
assert_contains "$(cat "$WD_LOG")" "Xray не запустился и после перезапуска — пробую ещё раз" "событие в журнале сторожа"
wait_job
assert_eq "$JOB_STATUS" failed
wait_lock_free
rm -f "$SB/ctl/oom"
wd
wd
wait_job
assert_eq "$JOB_STATUS" ok "память освободилась — третья попытка удалась"
wait_lock_free
wd
assert_eq "$(wd_state state)" ok
check "отметка о неудаче снята" test ! -e "$SB/tmp/xray-panel-watchdog.failed"
xray_stop
wd
wd
assert_eq "$(wd_state state)" stopped "после команды stop сторож по-прежнему не вмешивается"
xray_start
touch "$SB/ctl/oom"
xray_crash
wd
wd
assert_eq "$(wd_state state)" gave_up "больше 3 раз в час не пробует"
rm -f "$SB/ctl/oom" "$SB/config.good" "$SB/xray.good" "$SB/opt/sbin/xray.bak" "$SB/tmp/xray-panel-version.cache"
xray_start
wd
assert_eq "$(wd_state state)" ok
rm -f "$WD_STATE"
wd

section "Накопитель с Entware: ошибки и «только чтение»"
cgi GET /status
expect_json data.storage.errors 0 "ошибок файловой системы нет"
assert_not_contains "$(jget data.warnings)" "Накопитель" "и предупреждения нет"
echo 3 >"$SB/sys/fs/ext4/sda2/errors_count"
cgi GET /status
assert_contains "$(jget data.warnings)" "ошибки файловой системы (3)" "ошибки ext4 — предупреждение"
sed -i 's/ ext4 rw,/ ext4 ro,/' "$SB/proc/mounts"
cgi GET /status
assert_contains "$(jget data.warnings)" "только для чтения" "накопитель только для чтения — предупреждение"
sed -i 's/ ext4 ro,/ ext4 rw,/' "$SB/proc/mounts"
echo 0 >"$SB/sys/fs/ext4/sda2/errors_count"

section "Сторож: интервал и выключение"
guard_interval() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --interval
}
assert_eq "$(guard_interval)" 60 "по умолчанию — меньший из интервалов (60 с сторожа Xray)"
echo "WATCHDOG_INTERVAL=0" >>"$PCONF"
echo "UPLINK_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 120 "сторож Xray выключен — интервал проверки туннеля (подписка)"
echo "UPLINK_INTERVAL=60" >>"$PCONF"
cgi GET /status
expect_json data.watchdog.enabled false "статус: сторож выключен"
echo "FAILOVER_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 60 "и проверка туннеля выключена — интервал проверки связи роутера"
echo "UPLINK_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 300 "и она выключена — интервал журнала"
echo "LOG_GUARD_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 0 "все выключены — без фонового процесса"
for _k in FAILOVER UPLINK; do
    write_panel_conf "$REPO" "FAILOVER_INTERVAL=0
UPLINK_INTERVAL=0
WATCHDOG_INTERVAL=0
LOG_GUARD_INTERVAL=0
${_k}_INTERVAL=5"
    assert_eq "$(guard_interval)" 30 "${_k}_INTERVAL — не чаще раза в 30 секунд"
done
write_panel_conf "$REPO"
echo "LOG_GUARD_INTERVAL=0" >>"$PCONF"
assert_eq "$(guard_interval)" 60 "журнал без сторожа, но сторож Xray включён — процесс нужен"
echo "WATCHDOG_INTERVAL=3" >>"$PCONF"
assert_eq "$(guard_interval)" 10 "не чаще раза в 10 секунд"
write_panel_conf "$REPO"

fi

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
# Одна проверка подписки и туннеля — как в фоновом цикле log-guard.sh.
subtick() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --subscription
}

if part sub; then
###########################################################################
section "Подписка: подключение"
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
cgi POST /sub/server "$(body key=../../x auto:=false)"
expect_status 400 "неверный ключ — 400"
cgi POST /sub/server "$(body key=0a0b0c0d auto:=false)"
expect_status 404 "нет такого сервера — 404"
cgi POST /sub/server "$(body key="$KEY_THIRD" auto:=1)"
expect_status 400 "не true/false — 400"
cgi POST /sub/server "$(body key="$KEY_THIRD" auto:=false)"
expect_status 200
expect_json data.excluded true
cgi POST /sub/server "$(body key="$KEY_NEW" star:=true)"
expect_status 200
expect_json data.star true
cgi GET /sub
expect_json data.servers.3.excluded true "сервер исключён из автовыбора"
expect_json data.servers.1.excluded false
expect_json data.servers.2.star true "сервер в избранном"
cgi POST /sub/prefs '{"auto_switch":false}'
cgi GET /sub
expect_json data.prefs.auto_switch false
expect_json data.failover.ready false
assert_contains "$(jget data.failover.reason)" "выключено" "причина"
expect_json data.failover.searchable true "искать кнопкой можно и так"
cgi POST /sub/prefs '{"only_star":true}'
cgi GET /sub
expect_json data.prefs.only_star true
expect_json data.failover.searchable false "в избранном — только текущий сервер, искать не из чего"
assert_contains "$(jget data.failover.reason)" "в избранном нет других" "причина"
check "отметки не потеряны" sh -c "grep -q 'exclude=$KEY_THIRD' '$SUB_PREFS' && grep -q 'star=$KEY_NEW' '$SUB_PREFS'"
assert_eq "$(file_mode "$SUB_PREFS")" "-rw-------" "файл выбора — 600"
# Провайдер переименовал сервер — отметки остаются за ним.
cp "$SB/ctl/sub_body" "$SB/ctl/sub_body.good"
sub_body "$LINK_OLD" "$LINK_NEW" "$(printf '%s' "$LINK_THIRD" | sed 's/#third$/#renamed/')"
cgi POST /sub/update '{}'
wait_job
cgi GET /sub
expect_json data.servers.3.name renamed
expect_json data.servers.3.excluded true "отметка перешла на новое название"
cp "$SB/ctl/sub_body.good" "$SB/ctl/sub_body"
cgi POST /sub/update '{}'
wait_job
cgi POST /sub/prefs '{"auto_switch":true,"only_star":false}'
expect_json data.prefs.auto_switch true
cgi POST /sub/server "$(body key="$KEY_THIRD" auto:=true)"
expect_json data.excluded false
cgi POST /sub/server "$(body key="$KEY_NEW" star:=false)"
expect_json data.star false
assert_eq "$(kv "$SUB_PREFS" exclude)$(kv "$SUB_PREFS" star)" "" "отметки сняты"

section "Подписка: автообновление (сторож)"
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

section "Подписка: сторож, запущенный при загрузке роутера (LD_BIND_NOW=1)"
# KeeneticOS запускает сервисы Entware с LD_BIND_NOW=1: curl новее своей libcurl
# с ней не запускается, а вручную (по SSH, из панели) — работает.
touch "$SB/ctl/curl_old_lib"
check "мок ведёт себя как на роутере: с LD_BIND_NOW=1 curl не запускается" \
    sh -c "! LD_BIND_NOW=1 '$SB/opt/bin/curl' --version >/dev/null 2>&1 && '$SB/opt/bin/curl' --version >/dev/null 2>&1"
boottick() {
    env LD_BIND_NOW=1 XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --subscription
}
printf 'auto_update=1\nauto_switch=1\nexclude=\n' >"$SUB_PREFS"
printf 'next_update=%s\n' "$((NOW - 10))" >"$SUB_STATE"
rm -f "$FO_STATE"
boottick
wait_job
expect_json data.job.kind sub-update
assert_eq "$JOB_STATUS" ok "автообновление работает и после перезагрузки роутера"
wait_lock_free
boottick
assert_eq "$(kv "$FO_STATE" state)" ok "и проверка туннеля тоже"
rm -f "$SB/ctl/curl_old_lib"

section "Подписка: не запускается curl"
touch "$SB/ctl/curl_broken"
rm -f "$SB/tmp/xray-panel-watchdog.log"
subtick
assert_eq "$(kv "$FO_STATE" state)" nocurl "это не «нет интернета»"
hold_lock
subtick
assert_eq "$(kv "$FO_STATE" state)" busy "между проверками состояние меняется"
unhold_lock
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" nocurl
assert_eq "$(grep -c "не запускается curl" "$SB/tmp/xray-panel-watchdog.log")" 1 "событие — одно, без повторов"
cgi GET /status
assert_contains "$(jget data.warnings)" "Автопереключение не работает: curl не запускается" "предупреждение на вкладке «Статус»"
cgi GET /sub
expect_json data.failover.state nocurl "состояние для вкладки «Серверы»"
cgi POST /sub/update '{}'
wait_job
assert_eq "$JOB_STATUS" failed
assert_contains "$(jget data.job.message)" "curl не запускается" "честная причина: curl установлен, но не запускается"
rm -f "$SB/ctl/curl_broken"
wait_lock_free
subtick
assert_eq "$(kv "$FO_STATE" state)" ok "curl снова запускается"
assert_contains "$(cat "$SB/tmp/xray-panel-watchdog.log")" "curl снова работает" "событие о возвращении"

section "Подписка: давно не обновляется — предупреждение"
printf 'last_ok=%s\ninterval=12\nlast_try=%s\nerror=превышено время ожидания\n' \
    "$((NOW - 5 * 86400))" "$((NOW - 60))" >"$SUB_STATE"
cgi GET /status
assert_contains "$(jget data.warnings)" "не обновляется уже 5 дней" "предупреждение с числом дней"
assert_contains "$(jget data.warnings)" "превышено время ожидания" "и с причиной"
printf 'last_ok=%s\ninterval=12\nlast_try=%s\nerror=превышено время ожидания\n' \
    "$((NOW - 13 * 3600))" "$((NOW - 60))" >"$SUB_STATE"
cgi GET /status
assert_not_contains "$(jget data.warnings)" "не обновляется уже" "опоздание меньше суток — ещё не повод"
rm -f "$SUB_STATE"

section "Подписка: возвращаюсь на первый сервер"
wait_lock_free
cgi POST /sub/apply "$(body key="$KEY_OLD")"
wait_job
assert_eq "$JOB_STATUS" ok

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
assert_contains "$REPORT" "Работает без перезагрузки: 1 д 0 ч" "время работы роутера"
assert_contains "$REPORT" "Накопитель с Entware: ext4, чтение и запись, ошибок файловой системы: 0" "состояние накопителя"
assert_contains "$REPORT" "curl: 8.23.0, libcurl 8.23.0" "версии curl и libcurl"
assert_contains "$REPORT" "Лимиты для Xray (класс 128 МБ): GOMEMLIMIT=24MiB, GOGC=25" "класс памяти"
assert_contains "$REPORT" "Адрес: o***.com:443" "адрес сервера замаскирован"
assert_contains "$REPORT" "Proxy0: up" "Proxy0"
assert_contains "$REPORT" "== Журнал Xray" "журнал Xray"
assert_not_contains "$REPORT" "$UUID_TEST" "в отчёте нет UUID"
assert_not_contains "$REPORT" "$PBK_TEST" "в отчёте нет ключа REALITY"
assert_not_contains "$REPORT" "old.example.com" "в отчёте нет адреса сервера — даже из журнала"
assert_not_contains "$REPORT" "6ba8" "в отчёте нет shortId"
assert_contains "$(jget data.filename)" "xray-panel-report-" "имя файла"
assert_contains "$REPORT" "== Подписка и список серверов" "раздел о подписке"
assert_contains "$REPORT" "Серверов: 3 (своих: 0, избранных: 0, без автовыбора: 0), текущий в списке: да" "что в списке серверов"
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

fi

###########################################################################
# Общее для частей failover и back
###########################################################################
CFG=$SB/opt/etc/xray/config.json
OWN_FILE=$SB/opt/etc/xray-panel/servers.json
LINK_FOURTH="vless://$UUID_TEST@fourth.example.org:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=d4e5&flow=xtls-rprx-vision#fourth"
restarts() { grep -c 'core: Xray .* started' "$SB/tmp/opt-xray.log"; }
# Мёртвые серверы — по названиям: dead old new …
dead() {
    : >"$SB/ctl/dead_hosts"
    for _d in "$@"; do
        case $_d in
            old) echo old.example.com ;;
            new) echo new.example.net ;;
            own) echo own.example.com ;;
            *) echo "$_d.example.org" ;;
        esac
    done >>"$SB/ctl/dead_hosts"
}
prefs() {
    printf 'auto_update=0\nauto_switch=1\n' >"$SUB_PREFS"
    for _p in "$@"; do printf '%s\n' "$_p"; done >>"$SUB_PREFS"
}
# Две неудачные проверки подряд и поиск до конца.
search() {
    wait_lock_free
    rm -f "$FO_STATE"
    subtick
    subtick
    assert_eq "$(kv "$FO_STATE" state)" switching "вторая неудача подряд — поиск сервера"
    wait_job
    expect_json data.job.kind failover
}
settled() {
    wait_lock_free
    subtick
    assert_eq "$(kv "$FO_STATE" state)" ok "${1:-туннель работает}"
}
no_scout_left() {
    for _f in "$SB"/tmp/xray-panel-scout.*; do
        case $_f in *.tried) ;; *) [ -e "$_f" ] && return 1 ;; esac
    done
    while read -r _p; do
        kill -0 "$_p" 2>/dev/null && return 1
    done <"$SB/ctl/scout.pids"
    ! grep -q '0100007F:54C4' "$SB/proc/net/tcp"
}

# Подписка old, new, third; пользователь подключил new.
connect_new() {
    sub_body "$LINK_OLD" "$LINK_NEW" "$LINK_THIRD"
    printf 'profile-update-interval: 12\n' >"$SB/ctl/sub_headers"
    cgi POST /sub/set "$(body url="$SUB_URL")"
    wait_job
    assert_eq "$JOB_STATUS" ok "подписка подключена"
    cgi GET /sub
    KEY_OLD=$(jget data.servers.1.key)
    KEY_NEW=$(jget data.servers.2.key)
    KEY_THIRD=$(jget data.servers.3.key)
    cgi POST /sub/apply "$(body key="$KEY_NEW")"
    wait_job
    assert_eq "$JOB_STATUS" ok "подключён сервер new"
    prefs
}

if part failover; then
###########################################################################
section "Автопереключение: сервер не отвечает — переключение на работающий"
connect_new
rm -f "$FO_STATE" "$WD_LOG"
R0=$(restarts)
dead new
wait_lock_free
# DNS роутера идёт через туннель, который не работает: поиску это помешало бы.
: >"$SB/ctl/ip.rule"
echo 9.9.9.9 >"$SB/ctl/ip.routes"
subtick
assert_eq "$(kv "$FO_STATE" state)" suspect "первая неудачная проверка — только подозрение"
assert_eq "$(server_address "$CFG")" "new.example.net" "сервер ещё не менялся"
subtick
assert_eq "$(kv "$FO_STATE" state)" switching "вторая подряд — поиск сервера"
wait_job
expect_json data.job.kind failover
assert_eq "$JOB_STATUS" ok "переключился"
[ "$JOB_STATUS" = ok ] || cat "$SB/tmp/xray-panel-job.log"
assert_contains "$(jget data.job.message)" "«old»" "на первый работающий по порядку"
assert_eq "$(jget data.job.steps)" '["select","check","switch","probe"]' "шаги для интерфейса"
assert_eq "$(server_address "$CFG")" "old.example.com" "в config.json — old"
assert_eq "$(file_mode "$CFG")" "-rw-------" "права на config.json — 600"
check "прежний — в резервной копии" grep -q new.example.net "$CFG.bak"
assert_eq $(($(restarts) - R0)) 1 "рабочий Xray перезапущен один раз"
check "временные конфиги удалены" no_staged candidate
check "временный Xray был и убран вместе с файлами" no_scout_left
check "связь роутера через VPN на время поиска снята" test ! -e "$SB/ctl/ip.rule" -a ! -s "$SB/ctl/ip.routes"
assert_contains "$(cat "$WD_LOG")" "переключился на сервер «old»" "событие в журнале сторожа"
cgi GET /sub
expect_json data.active "$KEY_OLD"
check "время поиска — в ответе" test "$(jget data.failover.last_search)" -gt 1000000000
assert_contains "$(jget data.failover.events)" "переключился" "события в ответе"
settled "новый сервер отвечает"
assert_eq "$(kv "$FO_STATE" searches)" 0 "счёт поисков сброшен"

section "Автопереключение: во время операции панели не проверяет"
hold_lock
subtick
assert_eq "$(kv "$FO_STATE" state)" busy "идёт операция — ждёт"
unhold_lock

section "Автопереключение: нет интернета у роутера — не переключает"
dead old
echo 7 >"$SB/ctl/curl_direct_rc"
: >"$SB/ctl/curl.calls"
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" offline "у роутера нет интернета"
assert_contains "$(cat "$SB/ctl/curl.calls")" "quick 3" "перед этим проверено, не отвечает ли хоть один сервер"
wait_lock_free
assert_eq "$(server_address "$CFG")" "old.example.com" "сервер не менялся"
assert_contains "$(cat "$WD_LOG")" "нет интернета" "объяснение в журнале"
for _i in 1 2 3 4; do subtick; done
assert_eq "$(kv "$FO_STATE" state)" offline "интернета всё ещё нет"
assert_eq "$(grep -c "нет интернета" "$WD_LOG")" 1 "событие — одно на всё время, журнал не засоряется"
assert_eq "$(grep -c "нет интернета" "$SB/tmp/opt-xray.log")" 1 "и в журнале Xray — одно"
printf '93900.00 160000.00\n' >"$SB/proc/uptime"
rm -f "$SB/ctl/curl_direct_rc"
subtick
assert_eq "$(kv "$FO_STATE" state)" suspect "интернет вернулся — серверу даётся ещё одна проверка"
assert_contains "$(cat "$WD_LOG")" "интернет у роутера снова есть (не было около 2 ч 5 мин)" \
    "событие о возвращении — с длительностью"
wait_lock_free
assert_eq "$(server_address "$CFG")" "old.example.com" "сервер сразу не переключается"
printf '86400.00 160000.00\n' >"$SB/proc/uptime"
dead
settled "туннель заработал сам"

section "Автопереключение: проверочные сайты закрыты, но серверы отвечают"
dead old
echo 7 >"$SB/ctl/curl_direct_rc"
echo third.example.org >"$SB/ctl/white_hosts"
search
assert_eq "$JOB_STATUS" ok "интернет есть — сервер найден"
assert_eq "$(server_address "$CFG")" "third.example.org" "первым проверен тот, чей адрес отвечает"
assert_contains "$(cat "$SB/tmp/xray-panel-job.log")" "Отвечают адреса: 1 из 3" "итог быстрой проверки — в журнале"
rm -f "$SB/ctl/curl_direct_rc" "$SB/ctl/white_hosts"
dead
settled

section "Автопереключение: сервер работает только без фрагментации"
dead old new
echo third.example.org >"$SB/ctl/nofrag_hosts"
check "сейчас фрагментация включена" grep -q '"fragment"' "$CFG"
search
assert_eq "$JOB_STATUS" ok "помогла другая фрагментация"
assert_eq "$(server_address "$CFG")" "third.example.org" "сервер тот же"
check "фрагментация выключена" sh -c "! grep -q '\"fragment\"' '$CFG'"
settled
dead
rm -f "$SB/ctl/nofrag_hosts"

section "Автопереключение: соединение замирает"
echo third.example.org >"$SB/ctl/stall_hosts"
search
assert_eq "$JOB_STATUS" ok "найден сервер, через который проходят данные"
check "не прежний" test "$(server_address "$CFG")" != third.example.org
assert_contains "$(cat "$WD_LOG")" "соединение через него замирает — ищу другой" "причина — в журнале"
rm -f "$SB/ctl/stall_hosts"
settled

section "Автопереключение: не заработал ни один — конфиг не тронут, поиск повторится"
dead old new third
: >"$WD_LOG"
M0=$(md5sum <"$CFG")
P0=$(xray_pid)
search
assert_eq "$JOB_STATUS" failed "ни один не заработал"
assert_eq "$(md5sum <"$CFG")" "$M0" "config.json не изменился"
assert_eq "$(xray_pid)" "$P0" "рабочий Xray не перезапускался"
assert_contains "$(cat "$WD_LOG")" "поищу ещё раз позже" "событие в журнале сторожа"
assert_contains "$(jget data.job.message)" "Панель поищет ещё раз сама" "и в итоге операции"
check "временный Xray убран" no_scout_left
wait_lock_free
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" switching "следующий поиск — сразу после двух проверок"
wait_job
wait_lock_free
subtick
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" waiting "дальше — с паузой"
assert_eq "$(kv "$FO_STATE" searches)" 2 "неудачных поисков подряд — 2"
cgi GET /sub
expect_json data.failover.next_in 300 "до следующего поиска — 5 минут"
cgi GET /status
assert_contains "$(jget data.warnings)" "другой рабочий сервер пока не нашёлся" "предупреждение на вкладке «Статус»"
printf '86710.00 160000.00\n' >"$SB/proc/uptime"
subtick
assert_eq "$(kv "$FO_STATE" state)" switching "пауза прошла — ищет снова"
wait_job
wait_lock_free
subtick
cgi GET /sub
expect_json data.failover.next_in 600 "пауза растёт"
assert_eq "$(grep -c . "$WD_LOG")" 2 "в журнале — только начало и первая неудача"
dead
subtick
assert_eq "$(kv "$FO_STATE" state)" ok "туннель снова работает"
assert_eq "$(kv "$FO_STATE" searches)" 0 "счёт начат заново"
assert_contains "$(tail -n 1 "$WD_LOG")" "туннель снова работает" "и это записано"
printf '86400.00 160000.00\n' >"$SB/proc/uptime"

section "Автопереключение выключено — поиск по кнопке"
wait_lock_free
dead old new third
printf 'auto_update=0\nauto_switch=0\n' >"$SUB_PREFS"
: >"$WD_LOG"
rm -f "$FO_STATE"
cgi GET /sub
expect_json data.failover.searchable true "кнопка работает и так"
cgi POST /sub/search '{}'
expect_status 200
wait_job
assert_eq "$JOB_STATUS" failed "рабочего сервера нет"
assert_contains "$(jget data.job.message)" "текущий конфиг не тронут" "итог"
assert_not_contains "$(jget data.job.message)" "сама" "искать снова сама панель не обещает"
assert_not_contains "$(cat "$WD_LOG")" "поищу" "и в журнале сторожа тоже"
rm -f "$SB/tmp/xray-panel-scout.tried"
prefs
dead
settled

section "Автопереключение: у провайдера новые серверы — подписка обновляется при поиске"
dead old new third
prefs auto_update=1
sub_body "$LINK_OLD" "$LINK_NEW" "$LINK_THIRD" "$LINK_FOURTH"
NOW=$(date +%s)
printf 'next_update=%s\nlast_try=%s\n' "$((NOW + 36000))" "$((NOW - 7200))" >"$SUB_STATE"
: >"$SB/ctl/curl.calls"
sed -i '/^auto_update=0$/d' "$SUB_PREFS"
search
assert_eq "$JOB_STATUS" ok "новый сервер найден"
[ "$JOB_STATUS" = ok ] || cat "$SB/tmp/xray-panel-job.log"
assert_eq "$(server_address "$CFG")" "fourth.example.org" "это сервер, которого раньше не было"
assert_contains "$(cat "$SB/ctl/curl.calls")" "sub direct $SUB_URL" "подписка скачана напрямую"
assert_not_contains "$(cat "$SB/ctl/curl.calls")" "sub socks" "неработающий туннель не использовался"
dead old new third fourth
: >"$SB/ctl/curl.calls"
search
assert_eq "$JOB_STATUS" failed
assert_not_contains "$(cat "$SB/ctl/curl.calls")" "sub " "чаще раза в полчаса подписка не обновляется"
prefs
dead
settled

section "Автопереключение: временный Xray не запускается — серверы пробует рабочий"
touch "$SB/ctl/scout_fail"
dead fourth old
search
assert_eq "$JOB_STATUS" ok "сервер найден и так"
assert_eq "$(server_address "$CFG")" "new.example.net" "первый работающий"
assert_contains "$(cat "$SB/tmp/xray-panel-job.log")" "Временный Xray не запустился" "причина — в журнале"
rm -f "$SB/ctl/scout_fail"
printf 'MemTotal: 124000 kB\nMemFree: 3000 kB\nMemAvailable: 9000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' >"$SB/proc/meminfo"
: >"$SB/ctl/scout.pids"
dead new old third
search
assert_eq "$JOB_STATUS" ok "мало памяти — тоже находит"
assert_eq "$(server_address "$CFG")" "fourth.example.org"
check "временный Xray не запускался" test ! -s "$SB/ctl/scout.pids"
dead new old third fourth
search
assert_eq "$JOB_STATUS" rolled_back "ни один не заработал — откат"
assert_eq "$(server_address "$CFG")" "fourth.example.org" "возвращён прежний"
check "Xray работает" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
printf 'MemTotal: 124000 kB\nMemFree: 9000 kB\nMemAvailable: 36500 kB\nSwapTotal: 1048572 kB\nSwapFree: 1040000 kB\n' >"$SB/proc/meminfo"
dead
settled

section "Автопереключение: временный Xray остался после аварии"
printf '{"inbounds":[{"listen":"127.0.0.1","port":21700}],"outbounds":[]}\n' >"$SB/tmp/xray-panel-scout.lost.json"
"$SB/opt/sbin/xray" run -c "$SB/tmp/xray-panel-scout.lost.json" >/dev/null 2>&1 &
LOST=$!
echo "$LOST" >"$SB/tmp/xray-panel-scout.pid"
sleep 0.5
cgi GET /status
expect_json data.xray.pid "$(xray_pid)" "за рабочий Xray он не принимается"
subtick
wait "$LOST" 2>/dev/null
check "сторож его остановил и убрал файлы" no_scout_left
check "рабочий Xray не тронут" test -d "$SB/proc/$(xray_pid)"

section "Автопереключение: отметки пользователя"
# Нынешний сервер — теперь выбранный: иначе в списке был бы ещё и прежний.
cgi POST /sub/keep '{}'
expect_status 200
prefs "exclude=$KEY_OLD $KEY_NEW $KEY_THIRD"
dead fourth
rm -f "$FO_STATE"
: >"$SB/ctl/curl.calls"
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" na "остальные исключены — переключать не на что"
check "переключить нельзя — туннель не проверяется (трафик не тратится)" sh -c "! grep -q '^socks ' '$SB/ctl/curl.calls'"
check "отпечаток файлов запомнен — Lua не запускается на каждом круге" test -n "$(kv "$FO_STATE" sig)"
cgi GET /sub
assert_contains "$(jget data.failover.reason)" "не на что" "причина в интерфейсе"
prefs only_star=1
cgi GET /sub
assert_contains "$(jget data.failover.reason)" "в избранном нет других серверов" "только избранные, а их нет"
cgi POST /sub/server "$(body key="$KEY_THIRD" star:=true)"
expect_json data.star true
search
assert_eq "$JOB_STATUS" ok
assert_eq "$(server_address "$CFG")" "third.example.org" "выбран избранный, хотя выше в списке есть рабочие"
prefs "star=$KEY_NEW"
dead third fourth
search
assert_eq "$(server_address "$CFG")" "new.example.net" "избранный — раньше остальных"
prefs
dead
settled

section "Свои серверы"
cgi POST /servers/add "$(body links='')"
expect_status 400 "пустой текст — 400"
cgi POST /servers/add "$(body links='vless://broken')"
expect_status 400 "непонятная ссылка — 400"
assert_contains "$(jget error.details)" "строка 1" "сказано, в какой строке ошибка"
LINK_OWN="vless://$UUID_TEST@own.example.com:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=e5f6&flow=xtls-rprx-vision#Мой сервер"
cgi POST /servers/add "$(body links="$LINK_OWN
$LINK_OWN")"
expect_status 200
expect_json data.added.1 "Мой сервер"
expect_json data.known 1 "повтор не добавлен"
assert_eq "$(file_mode "$OWN_FILE")" "-rw-------" "файл своих серверов — 600"
cgi GET /sub
expect_json data.servers.1.name "Мой сервер" "свой сервер — в начале списка"
expect_json data.servers.1.own true
expect_json data.servers.2.name old "за ним — серверы подписки"
assert_not_contains "$(resp)" "vless://" "ссылок в ответе нет"
KEY_OWN=$(jget data.servers.1.key)
dead old new third fourth
search
assert_eq "$JOB_STATUS" ok "автопереключение выбрало и свой"
assert_eq "$(server_address "$CFG")" "own.example.com"
cgi GET /status
expect_json data.server.sub_name "Мой сервер" "название — на вкладке «Статус»"
wait_lock_free
cgi POST /sub/server "$(body key="$KEY_OWN" star:=true)"
expect_status 200
cgi POST /sub/delete '{}'
wait_job
assert_eq "$JOB_STATUS" ok "подписка удалена"
check "отметки остались: они нужны своим серверам" grep -q "star=$KEY_OWN" "$SUB_PREFS"
cgi GET /sub
expect_json data.configured false
expect_json data.servers.1.key "$KEY_OWN" "свой сервер остался"
expect_json data.servers.2 "<missing>" "а серверов подписки нет"
expect_json data.servers.1.active true "он и подключён"
cgi POST /servers/delete "$(body key=0a0b0c0d)"
expect_status 400 "сервер подписки так не удалить"
cgi POST /servers/delete "$(body key="$KEY_OWN")"
expect_status 200
check "отметка удалена вместе с сервером" sh -c "! grep -q '$KEY_OWN' '$SUB_PREFS'"
check "файл без серверов удалён" test ! -e "$OWN_FILE"
cgi POST /servers/delete "$(body key="$KEY_OWN")"
expect_status 404 "уже удалён — 404"
cgi GET /sub
expect_json data.servers "[]" "список пуст"
dead

section "Автопереключение: сервер не из списка не трогается"
wait_lock_free
cgi POST /sub/set "$(body url="$SUB_URL")"
wait_job
wait_lock_free
prefs
cgi POST /config/apply "$(body mode=link link="vless://$UUID_TEST@other.example.com:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=6ba8#other")"
wait_job
echo other.example.com >"$SB/ctl/dead_hosts"
rm -f "$FO_STATE"
: >"$SB/ctl/curl.calls"
subtick
subtick
assert_eq "$(kv "$FO_STATE" state)" na "текущего сервера нет в списке — не переключает"
check "и туннель не проверяет" sh -c "! grep -q '^socks ' '$SB/ctl/curl.calls'"
wait_lock_free
assert_eq "$(server_address "$CFG")" "other.example.com" "конфиг не тронут"
cgi GET /sub
expect_json data.active "<missing>" "активного сервера в списке нет"
assert_contains "$(jget data.failover.reason)" "нет в списке" "причина в интерфейсе"
cgi POST /sub/search '{}'
expect_status 409 "и по кнопке искать нельзя — 409"
rm -f "$SB/ctl/dead_hosts"

fi

if part back; then
###########################################################################
MAIN_FILE=$SB/opt/etc/xray-panel/subscription.main
RT_STATE=$SB/tmp/xray-panel-return.state
UP=86400
# Прошло $1 секунд — и круг сторожа.
later() {
    UP=$((UP + $1))
    printf '%s.00 160000.00\n' "$UP" >"$SB/proc/uptime"
    wait_lock_free
    subtick
}
quicks() { grep -c '^quick ' "$SB/ctl/curl.calls"; }

section "Возврат на выбранный сервер: пока он не отвечает — работает запасной"
connect_new
check "выбранный и работает — запоминать нечего" test ! -e "$MAIN_FILE"
cgi GET /sub
assert_eq "$(jget data.main)" "<missing>" "и сообщать не о чем"
expect_json data.prefs.auto_return true "возвращаться — по умолчанию"
dead new
search
assert_eq "$(server_address "$CFG")" "old.example.com" "перешёл на запасной"
assert_contains "$(jget data.job.message)" "Когда сервер «new» снова заработает, панель вернётся на него." "обещание — в итоге операции"
assert_contains "$(tail -n 1 "$WD_LOG")" "когда «new» снова заработает, вернусь на него" "и в журнале"
assert_eq "$(kv "$MAIN_FILE" key)" "$KEY_NEW" "выбранный запомнен"
assert_eq "$(file_mode "$MAIN_FILE")" "-rw-------" "права — 600"
cgi GET /sub
expect_json data.main.key "$KEY_NEW" "он есть в ответе"
expect_json data.main.name new
assert_eq "$(jget data.main.alive)" "<missing>" "ещё не проверялся"
cgi GET /status
expect_json data.server.main_name new "и на вкладке «Статус»"
cgi GET /report
assert_contains "$(jget data.text)" "Туннель на запасном сервере" "и в отчёте"

section "Возврат: выбранный сервер проверяется раз в 5 минут"
: >"$SB/ctl/curl.calls"
settled
cgi GET /sub
expect_json data.main.alive false "не отвечает"
Q=$(quicks)
later 60
assert_eq "$(quicks)" "$Q" "минуту спустя — без новой проверки"
later 240
assert_eq "$(quicks)" $((Q + 1)) "через 5 минут — ещё одна"
assert_contains "$(tail -n 1 "$SB/ctl/curl.calls")" "quick 1" "только к выбранному серверу"
dead
later 300
cgi GET /sub
expect_json data.main.alive true "снова отвечает"
expect_json data.main.wait 600 "вернётся через 10 минут, если не пропадёт"
dead new
later 300
cgi GET /sub
expect_json data.main.alive false "пропал — отсчёт сначала"
assert_eq "$(server_address "$CFG")" "old.example.com" "туннель на запасном"

section "Возврат: сервер снова работает"
dead
R0=$(restarts)
later 300
later 300
assert_eq "$(server_address "$CFG")" "old.example.com" "5 минут — ещё рано"
later 300
wait_job
expect_json data.job.kind failback "10 минут подряд отвечает — операция возврата"
assert_eq "$JOB_STATUS" ok "вернулся"
[ "$JOB_STATUS" = ok ] || cat "$SB/tmp/xray-panel-job.log"
assert_contains "$(jget data.job.message)" "Вернулся на выбранный сервер «new»" "итог"
assert_eq "$(server_address "$CFG")" "new.example.net" "в config.json — выбранный"
assert_eq $(($(restarts) - R0)) 1 "Xray перезапущен один раз"
check "запасной — в резервной копии" grep -q old.example.com "$CFG.bak"
check "запись удалена" test ! -e "$MAIN_FILE"
assert_contains "$(tail -n 1 "$WD_LOG")" "выбранный сервер «new» снова работает — вернулся на него" "событие"
check "временный Xray был и убран" no_scout_left
cgi GET /sub
assert_eq "$(jget data.main)" "<missing>"
expect_json data.active "$KEY_NEW"
settled

section "Возврат: сервер то появляется, то пропадает — ждать дольше"
dead new
search
assert_eq "$(server_address "$CFG")" "old.example.com" "снова запасной"
dead
later 300
assert_eq "$(kv "$RT_STATE" hold)" 2400 "теперь ждать 40 минут"
later 1200
later 900
assert_eq "$(server_address "$CFG")" "old.example.com" "35 минут — рано"
later 300
wait_job
assert_eq "$(server_address "$CFG")" "new.example.net" "40 минут — вернулся"

section "Возврат: сервер отвечает, но сайты через него не открываются"
wait_lock_free
dead new
search
dead
echo new.example.net >"$SB/ctl/stall_hosts"
: >"$WD_LOG"
R0=$(restarts)
later 300
later 9600
wait_job
expect_json data.job.kind failback
assert_eq "$JOB_STATUS" failed "проверка не прошла"
assert_contains "$(jget data.job.message)" "Туннель остаётся на запасном" "итог"
assert_eq "$(server_address "$CFG")" "old.example.com" "сервер прежний"
assert_eq $(($(restarts) - R0)) 0 "рабочий Xray не перезапускался"
check "в журнале сторожа об этом — ничего" test ! -s "$WD_LOG"
check "это не поиск: список неработающих не ведётся" test ! -e "$SB/tmp/xray-panel-scout.tried"
assert_eq "$(kv "$RT_STATE" tries)" 1
cgi GET /sub
expect_json data.main.alive true "сервер отвечает"
assert_eq "$(jget data.main.wait)" "<missing>" "но когда вернётся — неизвестно"
rm -f "$SB/ctl/stall_hosts"

section "Возврат: Xray с выбранным сервером не запустился — снова запасной"
rm -f "$RT_STATE"
later 300
echo new.example.net >"$SB/ctl/start_fail"
later 600
wait_job
expect_json data.job.kind failback
assert_eq "$JOB_STATUS" rolled_back "возвращён запасной"
assert_eq "$(server_address "$CFG")" "old.example.com"
check "Xray работает" test -d "$SB/proc/$(xray_pid)"
check "выбранный не забыт" test -e "$MAIN_FILE"
assert_contains "$(tail -n 1 "$WD_LOG")" "вернуться на сервер «new» не получилось — оставлен запасной" "событие"
rm -f "$SB/ctl/start_fail"

section "Возврат: решает пользователь"
wait_lock_free
cgi POST /sub/prefs '{"auto_return":false}'
expect_json data.prefs.auto_return false "выключено"
: >"$SB/ctl/curl.calls"
later 900
assert_eq "$(quicks)" 0 "выбранный сервер не проверяется"
cgi POST /sub/prefs '{"auto_return":true}'
cgi POST /sub/server "$(body key="$KEY_NEW" auto:=false)"
later 900
cgi GET /sub
expect_json data.main.excluded true "снят «автовыбор»"
assert_eq "$(quicks)" 0 "сама панель на него не вернётся"
cgi POST /sub/server "$(body key="$KEY_NEW" auto:=true)"
cgi POST /sub/keep '{}'
expect_status 200
check "«остаться на запасном»: он теперь выбранный" test ! -e "$MAIN_FILE" -a ! -e "$RT_STATE"
dead old
search
assert_eq "$(kv "$MAIN_FILE" key)" "$KEY_OLD" "и вернётся панель уже на него"
cgi POST /sub/apply "$(body key="$KEY_THIRD")"
wait_job
assert_eq "$JOB_STATUS" ok
check "пользователь выбрал другой — возвращаться некуда" test ! -e "$MAIN_FILE"
dead third
search
cgi POST /config/rollback '{}'
wait_job
check "вернул прежний конфиг сам — тоже" test ! -e "$MAIN_FILE"
dead
settled

section "Возврат: выбранный сервер исчез из подписки и вернулся"
wait_lock_free
cgi POST /sub/apply "$(body key="$KEY_NEW")"
wait_job
dead new
search
sub_body "$LINK_OLD" "$LINK_THIRD"
cgi POST /sub/update '{}'
wait_job
cgi GET /sub
expect_json data.main.name new "провайдер его убрал — название осталось"
assert_eq "$(jget data.main.key)" "<missing>" "но в списке его нет"
later 300
assert_eq "$(server_address "$CFG")" "old.example.com"
sub_body "$LINK_OLD" "$LINK_NEW" "$LINK_THIRD"
cgi POST /sub/update '{}'
wait_job
cgi GET /sub
expect_json data.main.key "$KEY_NEW" "снова в списке"
sub_body "$LINK_OLD" "$LINK_THIRD"
cgi POST /sub/set "$(body url="$SUB_URL-2")"
wait_job
assert_eq "$JOB_STATUS" ok "другая подписка"
check "возвращаться больше некуда" test ! -e "$MAIN_FILE"

section "Возврат: удаление подписки и своего сервера"
wait_lock_free
cgi POST /servers/add "$(body links="$LINK_NEW")"
cgi GET /sub
KEY_OWN=$(jget data.servers.1.key)
cgi POST /sub/apply "$(body key="$KEY_OWN")"
wait_job
dead new
search
assert_eq "$(kv "$MAIN_FILE" key)" "$KEY_OWN" "выбран свой сервер"
cgi POST /sub/delete '{}'
wait_job
check "подписка удалена — свой сервер остаётся выбранным" test -e "$MAIN_FILE"
cgi POST /servers/delete "$(body key="$KEY_OWN")"
expect_status 200
check "удалён и он" test ! -e "$MAIN_FILE"
###########################################################################
fi

if part uplink; then
###########################################################################
UL_STATE=$SB/tmp/xray-panel-uplink.state
UL_KNOWN=$SB/opt/etc/xray-panel/uplink.known
CTL=$SB/ctl
RELAY=95.213.200.1
VPN_IP=45.10.20.30
LINK_IP="vless://$UUID_TEST@$VPN_IP:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=6ba8&flow=xtls-rprx-vision#ip"
# Одна проверка связи роутера — как в фоновом цикле log-guard.sh.
ul() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --uplink
}
# Роутер проработал ещё столько секунд.
later() {
    awk -v d="$1" '{ printf "%.2f %s\n", $1 + d, $2 }' "$SB/proc/uptime" >"$SB/proc/uptime.new"
    mv "$SB/proc/uptime.new" "$SB/proc/uptime"
}
routed() { [ -f "$CTL/ip.rule" ] && grep -qxF "$1" "$CTL/ip.routes"; }
not_routed() { ! routed "$1"; }
no_routes() { [ ! -e "$CTL/ip.rule" ] && [ ! -s "$CTL/ip.routes" ]; }
events() {
    touch "$WD_LOG"
    grep -c 'удалённый доступ:\|DNS:\|remote access:' "$WD_LOG"
}

section "Часы роутера: серверы времени молчат — время с сайта"
CLOCK_STATE=$SB/tmp/xray-panel-clock.state
http_date() { LC_ALL=C date -u -d "@$1" '+%a, %d %b %Y %H:%M:%S GMT'; }
rm -f "$WD_LOG"
touch "$CTL/ndm_show"
ul
assert_eq "$(cat "$CLOCK_STATE")" "$(printf 'done=1\nnext_up=0')" "время сверено — больше не спрашивает"
rm -f "$CLOCK_STATE"
touch "$CTL/ntp_off"
ul
check "никто не ответил — часы не тронуты" test ! -e "$CTL/date.calls"
assert_contains "$(cat "$CTL/date.asked")" "--noproxy * " "сначала — напрямую"
assert_contains "$(cat "$CTL/date.asked")" "--socks5-hostname 127.0.0.1:1080" "потом — через VPN"
FUTURE=$(($(date +%s) + 86400 * 12))
http_date "$FUTURE" >"$CTL/web_date_vpn"
touch "$CTL/date_fail"
later 60
ul
assert_eq "$(cat "$CTL/date.calls")" "-s @$FUTURE" "ответили через VPN — поставить часы"
check "не получилось — события нет" test ! -s "$WD_LOG"
rm -f "$CTL/date_fail" "$CTL/date.calls"
later 60
ul
check "повтор — не сразу" test ! -e "$CTL/date.calls"
http_date "$FUTURE" >"$CTL/web_date"
later 3600
ul
assert_eq "$(cat "$CTL/date.calls")" "-s @$FUTURE" "через час — ещё раз"
assert_contains "$(cat "$WD_LOG")" "часы роутера отставали на 12 дн: серверы времени не отвечают, время взято с сайта" "событие в журнале"
http_date "$(($(date +%s) - 86400))" >"$CTL/web_date"
rm "$CTL/date.calls"
later 3700
ul
check "назад часы не переводятся" test ! -e "$CTL/date.calls"
rm -f "$CTL/ntp_off" "$CTL/ndm_show" "$CTL/web_date" "$CTL/web_date_vpn" "$CTL/uplink.calls"
rm -f "$UL_STATE" "$UL_KNOWN" "${UL_KNOWN%.known}.hosts" # следующий раздел начинает с чистого листа

section "Связь роутера: всё открыто — ничего не меняется"
rm -f "$WD_LOG"
cgi POST /config/apply "$(body mode=link link="$LINK_IP")"
wait_job
assert_eq "$JOB_STATUS" ok "подключён сервер с IP-адресом"
wait_lock_free
cgi GET /status
expect_json data.uplink.state wait "ещё не проверялась"
ul
assert_eq "$(kv "$UL_STATE" state)" na "KeeneticOS не отвечает — панель ничего не делает"
touch "$CTL/ndm_show"
ul
assert_eq "$(kv "$UL_STATE" state) $(kv "$UL_STATE" cloud) $(kv "$UL_STATE" outside) $(kv "$UL_STATE" dns_ok)" "ok direct yes yes" "роутер виден снаружи, DNS отвечает"
assert_eq "$(cat "$CTL/ip.calls" 2>/dev/null)" "" "маршруты не тронуты"
assert_contains "$(cat "$UL_KNOWN")" "relay $RELAY " "адреса реле запомнены"
assert_contains "$(cat "$UL_KNOWN")" "cloud 178.72.134.100 " "и адреса имён, которые нужны роутеру"
assert_not_contains "$(cat "$UL_KNOWN")" "$VPN_IP" "адрес VPN-сервера не запомнен"
assert_eq "$(file_mode "$UL_KNOWN")" "-rw-------" "права — 600"
cgi GET /status
expect_json data.uplink.state ok
expect_json data.uplink.enabled true
expect_json data.uplink.outside true
expect_json data.uplink.cloud direct
expect_json data.uplink.name myhome.keenetic.link
expect_json data.uplink.stale false
: >"$CTL/uplink.calls"
later 60
ul
assert_eq "$(cat "$CTL/uplink.calls")" ndm "через минуту — только вопросы самой KeeneticOS, без интернета"

section "Связь роутера: облако закрылось — через VPN"
KNOWN_MD5=$(md5sum <"$UL_KNOWN")
touch "$CTL/cloud_closed"
ul
assert_eq "$(kv "$UL_STATE" outside) $(kv "$UL_STATE" fails)" "no 1" "роутер не виден снаружи"
later 20
ul
check "две неудачи — ещё рано" not_routed "$RELAY"
later 20
ul
check "третья — маршрут к реле через VPN" routed "$RELAY"
check "и к остальным адресам облака" routed 178.72.134.100
check "но не к VPN-серверу" not_routed "$VPN_IP"
check "и не к DNS: он отвечает" not_routed 9.9.9.9
later 20
ul
assert_eq "$(kv "$UL_STATE" cloud) $(kv "$UL_STATE" outside)" "vpn yes" "роутер снова виден"
assert_eq "$(events)" 1 "одно событие в журнале"
assert_contains "$(cat "$WD_LOG")" "удалённый доступ: облако KeenDNS не отвечает напрямую — связь роутера с ним идёт через VPN" "какое"
assert_eq "$(md5sum <"$UL_KNOWN")" "$KNOWN_MD5" "флешка не тронута"
cgi GET /status
expect_json data.uplink.cloud vpn
assert_contains "$(jget data.uplink.events)" "через VPN" "событие — в ответе панели"
: >"$CTL/ip.calls"
later 60
ul
assert_eq "$(cat "$CTL/ip.calls")" "" "дальше маршруты не трогаются"
echo 1.2.3.4 >"$CTL/ip.routes"
rm "$CTL/ip.rule"
later 60
ul
check "маршруты снял поиск сервера — возвращаются на следующей проверке" routed "$RELAY"
check "чужого в таблице не остаётся" not_routed 1.2.3.4

section "Связь роутера: DNS закрылся — запросы через VPN"
touch "$CTL/dns_closed"
later 130
ul
check "одна неудача — ещё рано" not_routed 9.9.9.9
later 20
ul
check "DNS-сервер — через VPN" routed 9.9.9.9
assert_eq "$(kv "$UL_STATE" dns) $(kv "$UL_STATE" dns_ok)" "vpn yes" "DNS отвечает"
assert_contains "$(cat "$WD_LOG")" "DNS: серверы роутера не отвечают напрямую" "событие в журнале"

section "Связь роутера: KeeneticOS отвечает не на всё — маршруты не трогаются"
: >"$CTL/ip.calls"
for c in "show ndns" "show dns-proxy" "show ip name-server"; do
    echo "$c" >"$CTL/ndm_fail"
    later 60
    ul
    assert_eq "$(kv "$UL_STATE" state) $(kv "$UL_STATE" cloud) $(kv "$UL_STATE" dns)" "na vpn vpn" "«$c» — ошибка"
done
assert_eq "$(cat "$CTL/ip.calls")" "" "ни одного изменения"
echo "show acme" >"$CTL/ndm_fail"
later 60
ul
assert_eq "$(kv "$UL_STATE" state) $(kv "$UL_STATE" cloud)" "ok vpn" "без необязательных сведений панель обходится"
rm "$CTL/ndm_fail"

section "Связь роутера: отчёт для диагностики"
cgi GET /report
assert_contains "$(jget data.text)" "Связь самого роутера: облако KeenDNS и DNS" "раздел есть"
assert_contains "$(jget data.text)" "через VPN с " "видно, что связь идёт через VPN"
assert_not_contains "$(jget data.text)" "myhome" "имя роутера скрыто"

section "Связь роутера: VPN пропал и вернулся"
echo 97 >"$CTL/curl_socks_rc"
later 1900
ul
later 20
ul
check "напрямую закрыто — маршруты к облаку остаются" routed "$RELAY"
check "запросы к DNS снова идут напрямую" not_routed 9.9.9.9
assert_eq "$(kv "$UL_STATE" outside)" "" "виден ли роутер — не узнать"
cgi POST /uplink/check '{}'
expect_status 200
expect_json data.outside "<missing>"
assert_contains "$(jget data.reason)" "VPN не отвечает" "по кнопке — почему не узнать"
rm "$CTL/curl_socks_rc"
later 20
ul
assert_eq "$(kv "$UL_STATE" outside)" yes "VPN вернулся — роутер снова виден"

section "Связь роутера: прямой путь открылся — возврат"
rm "$CTL/cloud_closed" "$CTL/dns_closed"
later 700
ul
check "открыт недавно — рано" routed "$RELAY"
later 3700
ul
later 20
ul
later 20
ul
check "правила и маршрутов нет" no_routes
assert_eq "$(kv "$UL_STATE" cloud) $(kv "$UL_STATE" dns) $(kv "$UL_STATE" outside)" "direct direct yes" "всё идёт напрямую"
assert_contains "$(cat "$WD_LOG")" "облако KeenDNS снова отвечает напрямую" "событие в журнале"

section "Связь роутера: проверка по кнопке"
cgi POST /uplink/check '{}'
expect_json data.outside true "виден"
touch "$CTL/cloud_closed"
cgi POST /uplink/check '{}'
expect_json data.outside false "не виден"
touch "$CTL/cloud_refuses"
cgi POST /uplink/check '{}'
expect_json data.outside false "облако отказывает — по сведениям KeeneticOS"
rm "$CTL/cloud_closed"
cgi POST /uplink/check '{}'
expect_json data.outside true
rm "$CTL/cloud_refuses"

section "Связь роутера: VPN-сервер задан именем, DNS закрылся"
UL_HOSTS=$SB/opt/etc/xray-panel/uplink.hosts
SYS_HOSTS=$(cat "$CTL/hosts")
check "у сервера с IP-адресом запоминать нечего" test ! -e "$UL_HOSTS"
cgi POST /servers/add "$(body links="$LINK_NEW")"
expect_status 200
cgi POST /config/apply "$(body mode=link link="$LINK_OLD")"
wait_job
assert_eq "$JOB_STATUS" ok "подключён сервер, заданный именем"
wait_lock_free
echo old.example.com >"$CTL/vpn_named"
later 60
ul
assert_eq "$(cat "$UL_HOSTS")" "45.10.20.51 new.example.net
45.10.20.41 old.example.com
45.10.20.42 old.example.com" "адреса текущего сервера и остальных из списка запомнены сразу"
assert_eq "$(file_mode "$UL_HOSTS")" "-rw-------" "права — 600"
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "пока DNS отвечает, /etc/hosts не тронут"
touch "$CTL/dns_closed" "$CTL/cloud_closed"
later 130
ul
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "одна неудача — ещё рано"
later 20
ul
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS
45.10.20.51 new.example.net # xray-panel
45.10.20.41 old.example.com # xray-panel
45.10.20.42 old.example.com # xray-panel" "вторая — адреса серверов в /etc/hosts"
later 20
ul
check "VPN снова работает — запросы к DNS идут через него" routed 9.9.9.9
for _i in 1 2 3; do
    later 20
    ul
done
assert_eq "$(kv "$UL_STATE" dns) $(kv "$UL_STATE" dns_ok) $(kv "$UL_STATE" cloud) $(kv "$UL_STATE" outside)" "vpn yes vpn yes" "роутер виден снаружи, DNS отвечает"
printf '%s\n' "$SYS_HOSTS" >"$CTL/hosts"
later 60
ul
assert_contains "$(cat "$CTL/hosts")" "old.example.com # xray-panel" "KeeneticOS переписала файл — строки возвращаются"
cgi GET /report
assert_contains "$(jget data.text)" "записаны в /etc/hosts" "видно в отчёте"
assert_not_contains "$(jget data.text)" "45.10.20.4" "без самих адресов"
# Функции common.sh — как их вызывают поиск сервера и сторож.
in_common() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" -c "XP_SELF_DIR='$REPO/bin'; . '$REPO/bin/common.sh'; xp_init; $1"
}
in_common xp_uplink_drop
check "поиск рабочего сервера снимает маршруты" no_routes
assert_contains "$(cat "$CTL/hosts")" "old.example.com # xray-panel" "но не адреса серверов: без них их не найти"
in_common xp_uplink_off
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "сторож больше не следит — убраны и они"
later 60
ul
rm "$CTL/dns_closed" "$CTL/cloud_closed"
later 700
ul
later 3700
ul
later 130
ul
assert_eq "$(kv "$UL_STATE" dns) $(kv "$UL_STATE" dns_ok)" "direct yes" "DNS снова отвечает напрямую"
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "/etc/hosts — как был"

section "Связь роутера: DNS отвечает, но узнаёт не все имена"
touch "$CTL/dns_partial"
later 310
ul
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "одна неудача — ещё рано"
later 20
ul
assert_contains "$(cat "$CTL/hosts")" "old.example.com # xray-panel" "имени VPN-сервера DNS не узнаёт — в /etc/hosts запомненный адрес"
assert_eq "$(kv "$UL_STATE" dns) $(kv "$UL_STATE" dns_ok)" "direct yes" "сам DNS работает"
for _i in 1 2; do
    later 310
    ul
done
assert_contains "$(cat "$CTL/hosts")" "old.example.com # xray-panel" "собственные строки — не ответ DNS"
_ev=$(events)
touch "$CTL/cloud_closed" "$CTL/cloud_no_vpn"
later 1900
for _i in 1 2 3 4 5 6 7 8; do
    ul
    later 20
done
assert_eq "$(kv "$UL_STATE" dns) $(kv "$UL_STATE" dns_name)" "vpn ndss.keenetic.ru" "не узнаёт и имён облака — запросы к DNS идут через VPN"
assert_contains "$(tail -n 3 "$WD_LOG")" "узнают не все имена" "событие в журнале"
rm "$CTL/cloud_closed" "$CTL/cloud_no_vpn" "$CTL/dns_partial"
later 700
ul
later 3700
ul
later 130
ul
assert_eq "$(kv "$UL_STATE" dns) $(kv "$UL_STATE" cloud) $(kv "$UL_STATE" outside)" "direct direct yes" "ограничение снято — всё идёт напрямую"
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "/etc/hosts — как был"
check "событий — не по одному на каждую проверку" test $(($(events) - _ev)) -le 5
rm "$CTL/vpn_named"
later 20
ul

section "Связь роутера: выключение"
cgi POST /uplink/prefs '{}'
expect_status 400 "без поля enabled — 400"
CT=text/plain cgi POST /uplink/prefs '{"enabled":false}'
expect_status 403 "без нужных заголовков — 403"
to_vpn() {
    touch "$CTL/cloud_closed"
    for _i in 1 2 3 4; do
        later 20
        ul
    done
    check "связь идёт через VPN" routed "$RELAY"
}
printf 'en\n' >"$SB/opt/etc/xray-panel/lang"
to_vpn
assert_contains "$(cat "$WD_LOG")" "remote access: the KeenDNS cloud does not respond directly" "событие на выбранном языке"
rm "$SB/opt/etc/xray-panel/lang"
echo "45.10.20.41 old.example.com # xray-panel" >>"$CTL/hosts"
cgi POST /uplink/prefs '{"enabled":false}'
expect_status 200
check "выключили в панели — маршруты сняты сразу" no_routes
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "и адреса серверов из /etc/hosts"
later 60
ul
check "и не возвращаются" no_routes
cgi GET /status
expect_json data.uplink.state off
expect_json data.uplink.enabled false
cgi POST /uplink/prefs '{"enabled":true}'
to_vpn
echo "UPLINK_INTERVAL=0" >>"$PCONF"
echo "45.10.20.41 old.example.com # xray-panel" >>"$CTL/hosts"
env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --once
check "выключили в panel.conf — сняты при запуске панели" no_routes
assert_eq "$(cat "$CTL/hosts")" "$SYS_HOSTS" "и /etc/hosts — как был"
cgi GET /status
expect_json data.uplink.interval 0
write_panel_conf "$REPO"

section "Связь роутера: Proxy0 выключен"
rm -f "$UL_STATE" "$WD_LOG"
touch "$CTL/no_tun" "$CTL/cloud_closed"
for _i in 1 2 3 4; do
    later 20
    ul
done
check "направлять некуда — правила нет" no_routes
assert_eq "$(kv "$UL_STATE" cloud) $(events)" "direct 0" "и журнал молчит"
rm "$CTL/no_tun"

section "Связь роутера: фоновый процесс"
# Время ускорено: sleep самого сторожа не ждёт, а сдвигает часы работы роутера. Функция, а не
# файл в PATH: BusyBox на этой машине берёт свои sleep и ip, минуя PATH.
cat >"$SB/fast.sh" <<EOF
sleep() {
    awk -v d="\$1" '{ printf "%.2f %s\n", \$1 + d, \$2 }' "$SB/proc/uptime" >"$SB/proc/uptime.next"
    mv "$SB/proc/uptime.next" "$SB/proc/uptime"
    $(command -v sleep) 0.1
}
. "\$0"
EOF
guard_start() {
    env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" -c ". '$SB/fast.sh'" "$REPO/bin/log-guard.sh" 2>"$SB/guard.err" &
    GUARD=$!
}
guard_stop() {
    kill "$GUARD" 2>/dev/null
    wait "$GUARD" 2>/dev/null
}
# until_ok СКОЛЬКО_ДЕСЯТЫХ команда… — дождаться, пока команда не вернёт 0.
until_ok() {
    _n=$1
    shift
    while [ "$_n" -gt 0 ]; do
        "$@" && return 0
        sleep 0.1
        _n=$((_n - 1))
    done
    return 1
}
said() { grep -q "$1" "$WD_LOG" 2>/dev/null; }
rm -f "$UL_STATE" "$WD_LOG"
T0=$(cut -d. -f1 "$SB/proc/uptime")
guard_start
check "облако закрыто — фоновый процесс направил связь через VPN" until_ok 200 said "идёт через VPN"
T1=$(cut -d. -f1 "$SB/proc/uptime")
check "быстрее, чем за три минуты (прошло $((T1 - T0)) с)" test $((T1 - T0)) -le 180
rm "$CTL/cloud_closed"
check "открылось — вернул прямой путь" until_ok 600 said "снова отвечает напрямую"
check "правила и маршрутов нет" until_ok 20 no_routes
touch "$CTL/cloud_closed"
check "закрылось снова" until_ok 200 routed "$RELAY"
guard_stop
check "остановка сторожа (перезапуск панели) связь не рвёт" routed "$RELAY"
# Проверка сломалась: без присмотра связь на VPN не остаётся.
echo "LUA_BIN=$(command -v false)" >>"$PCONF"
guard_start
check "проверка не работает — маршруты сняты" until_ok 200 no_routes
guard_stop
write_panel_conf "$REPO"
assert_eq "$(cat "$SB/guard.err")" "" "ошибок в выводе сторожа нет"
rm -f "$CTL/cloud_closed" "$CTL/ndm_show"

fi

###########################################################################
check_no_secrets

finish
