#!/bin/sh
# Интеграционные тесты фоновой части: сторож Xray, подписка, автопереключение и
# отчёт (bin/log-guard.sh, bin/job.sh, bin/sub.lua) — с моками роутера. Запросы
# и конфиг проверяет test_api.sh, ядро — test_core.sh; наборы независимы, их можно
# запускать одновременно.
#
#   sh tests/integration/test_watch.sh dash|busybox [xray|repair|sub|failover]
#
# dash — воркеры под dash, busybox — воркеры и утилиты из BusyBox. Без последнего
# параметра — все части: сторож Xray, возврат испорченных файлов, подписка,
# автопереключение (они тоже не зависят друг от друга).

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
"$FLOCK" "$SB/var/run/xray-panel.lock" sleep 1 &
LOCK_HOLDER=$!
sleep 0.3
subtick
assert_eq "$(kv "$FO_STATE" state)" busy "между проверками состояние меняется"
wait "$LOCK_HOLDER"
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

if part failover; then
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

section "Автопереключение: сервер не отвечает — переключение на работающий"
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
rm -f "$FO_STATE" "$WD_LOG"
R0=$(restarts)
dead new
wait_lock_free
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
assert_contains "$(cat "$WD_LOG")" "переключился на сервер «old»" "событие в журнале сторожа"
cgi GET /sub
expect_json data.active "$KEY_OLD"
check "время поиска — в ответе" test "$(jget data.failover.last_search)" -gt 1000000000
assert_contains "$(jget data.failover.events)" "переключился" "события в ответе"
settled "новый сервер отвечает"
assert_eq "$(kv "$FO_STATE" searches)" 0 "счёт поисков сброшен"

section "Автопереключение: во время операции панели не проверяет"
"$FLOCK" "$SB/var/run/xray-panel.lock" sleep 2 &
LOCK_HOLDER=$!
sleep 0.3
subtick
assert_eq "$(kv "$FO_STATE" state)" busy "идёт операция — ждёт"
wait "$LOCK_HOLDER"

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
dead third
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

###########################################################################
check_no_secrets

finish
