#!/bin/sh
# Автопереключение целиком, без интернета: настоящие Xray и curl. «Серверы» — входы
# второго Xray на 127.0.0.1, «сайт» — lighttpd. Поведение каждого сервера задаёт файл
# ctl/mode.<номер>: ok — работает; stall — соединение замирает после первых килобайт
# (короткие ответы проходят); mute — соединение есть, ответа нет; closed — порт закрыт.
#
#   sh tests/integration/test_failover.sh [dash|busybox] [stall|none|partial]
#   (без второго аргумента — все части; run_all.sh запускает их одновременно)
#
# Если можно, идёт в своих сети и списке процессов (unshare): тогда не мешает другим
# наборам и порт 1080 всегда свободен.

if [ -z "${XP_OWN_NS:-}" ]; then
    if unshare --net --pid --fork --mount-proc true 2>/dev/null; then
        XP_OWN_NS=1 exec unshare --net --pid --fork --mount-proc sh "$0" "$@"
    fi
    XP_OWN_NS=0
fi
[ "$XP_OWN_NS" = 0 ] || ip link set lo up

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

XRAY_REAL=$(sh "$TESTS_DIR/tools/fetch-xray.sh")
LIGHTTPD=$(command -v lighttpd || echo /usr/sbin/lighttpd)
if [ -z "$XRAY_REAL" ] || [ ! -x "$LIGHTTPD" ]; then
    say "Нет настоящего Xray или lighttpd — тест пропущен"
    exit 77
fi
if grep -qi ':0438 ' /proc/net/tcp; then
    say "Порт 1080 на этой машине занят — тест пропущен"
    exit 77
fi

PART=${2:-all}
case $PART in
    all | stall | none | partial) ;;
    *) say "неизвестная часть: $PART"; exit 1 ;;
esac
part() { [ "$PART" = all ] || [ "$PART" = "$1" ]; }
setup_sandbox "${1:-dash}"
SRV_PID=""
WEB_PID=""
stop_all() {
    [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null
    [ -n "$WEB_PID" ] && kill "$WEB_PID" 2>/dev/null
    teardown
}
trap stop_all EXIT
trap 'exit 130' INT TERM
CTL=$SB/ctl
CFG=$SB/opt/etc/xray/config.json
FO_STATE=$SB/tmp/xray-panel-failover.state
GUARD_LOG=$SB/tmp/xray-panel-watchdog.log
JOB_LOG=$SB/tmp/xray-panel-job.log

# --- «Сайт»: у каждого сервера свой порт, по нему и выбирается поведение ---------
SRV_BASE=22000
WEB_BASE=23000
N=12
cat >"$SB/site.sh" <<EOF
#!/bin/sh
n=\$((SERVER_PORT - $WEB_BASE))
mode=\$(cat "$CTL/mode.\$n" 2>/dev/null)
case \$REQUEST_URI in */data) what=data ;; *) what=small ;; esac
echo "\$n \$what" >>"$CTL/hits"
[ "\$mode" = mute ] && exec sleep 20
printf 'Content-Type: application/octet-stream\r\n'
if [ "\$what" = small ]; then
    printf 'Content-Length: 2\r\n\r\nok'
elif [ "\$mode" = stall ]; then
    printf 'Content-Length: 65536\r\n\r\n'
    head -c 12000 /dev/zero
    exec sleep 20
else
    printf 'Content-Length: 65536\r\n\r\n'
    head -c 65536 /dev/zero
fi
EOF
chmod 755 "$SB/site.sh"
{
    printf 'server.modules = ("mod_alias", "mod_cgi")\n'
    printf 'server.document-root = "%s"\nserver.bind = "127.0.0.1"\nserver.port = %s\n' "$SB" "$WEB_BASE"
    printf 'server.errorlog = "%s/web.log"\nserver.stream-response-body = 2\n' "$SB"
    printf 'alias.url = ("/" => "%s/site.sh/")\ncgi.assign = ("site.sh" => "/bin/sh")\n' "$SB"
    i=1
    while [ "$i" -le "$N" ]; do
        # shellcheck disable=SC2016  # $SERVER — это синтаксис lighttpd
        printf '$SERVER["socket"] == "127.0.0.1:%s" {}\n' $((WEB_BASE + i))
        i=$((i + 1))
    done
} >"$SB/web.conf"
"$LIGHTTPD" -D -f "$SB/web.conf" >"$SB/web.out" 2>&1 &
WEB_PID=$!

# --- «Серверы провайдера»: второй Xray -----------------------------------------
srv_restart() {
    if [ -n "$SRV_PID" ]; then
        kill "$SRV_PID" 2>/dev/null
        wait "$SRV_PID" 2>/dev/null
    fi
    _in=""
    _out=""
    _rules=""
    i=1
    while [ "$i" -le "$N" ]; do
        if [ "$(cat "$CTL/mode.$i" 2>/dev/null)" != closed ]; then
            _in="$_in${_in:+,}{\"tag\":\"i$i\",\"listen\":\"127.0.0.1\",\"port\":$((SRV_BASE + i)),\"protocol\":\"vless\",\"settings\":{\"decryption\":\"none\",\"clients\":[{\"id\":\"$UUID_TEST\"}]}}"
            _out="$_out${_out:+,}{\"tag\":\"o$i\",\"protocol\":\"freedom\",\"settings\":{\"redirect\":\"127.0.0.1:$((WEB_BASE + i))\",\"finalRules\":[{\"action\":\"allow\"}]}}"
            _rules="$_rules${_rules:+,}{\"type\":\"field\",\"inboundTag\":[\"i$i\"],\"outboundTag\":\"o$i\"}"
        fi
        i=$((i + 1))
    done
    printf '{"log":{"loglevel":"warning"},"inbounds":[%s],"outbounds":[%s],"routing":{"rules":[%s]}}\n' \
        "$_in" "$_out" "$_rules" >"$SB/server.json"
    "$XRAY_REAL" run -c "$SB/server.json" >"$SB/server.log" 2>&1 &
    SRV_PID=$!
    sleep 1
}

# modes ПОВЕДЕНИЕ [номер=поведение …] — у всех серверов одно, у названных — своё.
modes() {
    _all=$1
    shift
    i=1
    while [ "$i" -le "$N" ]; do
        echo "$_all" >"$CTL/mode.$i"
        i=$((i + 1))
    done
    for _m in "$@"; do echo "${_m#*=}" >"$CTL/mode.${_m%%=*}"; done
    srv_restart
}

# --- Панель ---------------------------------------------------------------------
ln -sf "$XRAY_REAL" "$SB/opt/sbin/xray"
write_panel_conf "$REPO" "PROC_DIR=/proc
APPLY_TIMEOUT=20
CURL_BIN=$(command -v curl)
CHECK_URL=http://check.test/small
CHECK_IP_URL=http://check.test/ip
DATA_CHECK_URL=http://check.test/data
DIRECT_CHECK_URL=http://127.0.0.1:$((WEB_BASE + 1))/small"

guard() {
    env -i PATH="$TEST_PATH" HOME=/tmp LANG=C.UTF-8 XRAY_PANEL_CONF="$PCONF" \
        "$SB/bin/ndm-sh" "$REPO/bin/log-guard.sh" --subscription
}
kv() { sed -n "s/^$1=//p" "$FO_STATE" 2>/dev/null; }
hits() { grep -cx "$1" "$CTL/hits" 2>/dev/null; }
port_now() { "$LUA" "$TESTS_DIR/tools/jget.lua" outbounds.1.settings.port <"$CFG"; }
restarts() { grep -c 'core: Xray .* started' "$SB/tmp/opt-xray.log"; }
link() { printf 'vless://%s@127.0.0.1:%s?type=tcp&security=none#%s' "$UUID_TEST" $((SRV_BASE + $1)) "$2"; }
# Две неудачные проверки — и поиск; ждать его итога.
search() {
    guard
    assert_eq "$(kv state)" suspect "первая неудача — ещё не повод"
    guard
    assert_eq "$(kv state)" switching "вторая подряд — идёт поиск"
    wait_job 600
    expect_json data.job.kind failover
}
# Как будто с последней проверки прошло достаточно времени.
later() { sed -i 's/^checked=.*/checked=0/' "$FO_STATE"; }
# После успешного поиска сторож убеждается, что всё работает.
settled() {
    wait_lock_free
    later
    guard
    assert_eq "$(kv state)" ok "дальше всё работает"
}

###########################################################################
section "Свои серверы: автопереключение работает и без подписки"
modes ok
LINKS=$(
    link 1 '🇩🇪 Первый'
    echo
    link 2 '🇳🇱 Второй'
    echo
    link 3 '🇩🇪 Третий'
    echo
    link 4 '🇩🇪 Четвёртый'
    for i in 5 6 7 8 9 10 11 12; do
        echo
        link "$i" "🇫🇮 Сервер $i"
    done
)
cgi POST /servers/add "$(body links="$LINKS")"
expect_status 200
assert_eq "$(jget data.added.12)" "🇫🇮 Сервер 12" "добавлены 12 серверов"
cgi GET /sub
expect_json data.configured false "подписки нет"
KEY1=$(jget data.servers.1.key)
cgi POST /sub/apply "$(body key="$KEY1")"
expect_status 200
wait_job
assert_eq "$JOB_STATUS" ok "первый сервер применён"
: >"$CTL/hits"
guard
assert_eq "$(kv state)" ok "сайты открываются"
assert_eq "$(hits '1 data')" 1 "проверено и то, что проходят данные"
guard
assert_eq "$(hits '1 data')" 1 "в следующий раз — только короткий запрос"
check "временного Xray нет" sh -c "! ls '$SB'/tmp/xray-panel-scout.* 2>/dev/null | grep -q ."

if part stall; then
###########################################################################
section "Соединение замирает после первых килобайт"
modes ok 1=stall 3=stall
R0=$(restarts)
sed -i 's/^data_up=.*/data_up=0/' "$FO_STATE"
search
assert_eq "$JOB_STATUS" ok "нашёлся рабочий сервер"
[ "$JOB_STATUS" = ok ] || cat "$JOB_LOG"
assert_eq "$(port_now)" $((SRV_BASE + 4)) "выбран рабочий сервер той же страны, замирающий пропущен"
assert_eq $(($(restarts) - R0)) 1 "рабочий Xray перезапущен один раз"
assert_contains "$(cat "$GUARD_LOG")" "соединение через него замирает — ищу другой" "в журнале — что случилось"
assert_contains "$(cat "$GUARD_LOG")" "переключился на сервер «🇩🇪 Четвёртый» — сайты открываются" "и чем кончилось"
check "временные файлы удалены" sh -c "! ls '$SB'/tmp/ | grep -E 'scout|candidate'"
check "временный Xray остановлен" sh -c "! grep -l '[x]ray-panel-scout' /proc/[0-9]*/cmdline 2>/dev/null | grep -q ."
cgi GET /status
expect_json data.server.sub_name "🇩🇪 Четвёртый" "«Статус» показывает название"
settled

###########################################################################
section "Работает только сервер из второй группы"
modes mute 12=ok 2=closed 5=closed
later
search
assert_eq "$JOB_STATUS" ok "найден"
[ "$JOB_STATUS" = ok ] || cat "$JOB_LOG"
assert_eq "$(port_now)" $((SRV_BASE + 12)) "это сервер 12"
assert_contains "$(cat "$JOB_LOG")" "(группа 2)" "понадобилась вторая группа"
assert_contains "$(cat "$JOB_LOG")" "Отвечают адреса: 10 из 12" "быстрая проверка заметила закрытые порты"
settled

###########################################################################
section "Поиск по кнопке"
modes ok 12=mute
wait_lock_free
cgi POST /sub/search '{}'
expect_status 200
wait_job 300
assert_eq "$JOB_STATUS" ok "сервер найден"
check "это другой сервер" test "$(port_now)" != $((SRV_BASE + 12))
wait_lock_free
R0=$(restarts)
cgi POST /sub/search '{}'
wait_job 300
assert_contains "$(jget data.job.message)" "работает — переключать не понадобилось" "текущий работает — переключать незачем"
assert_eq "$(restarts)" "$R0" "и Xray не перезапущен"
fi

if part none; then
###########################################################################
section "Не работает ни один: конфиг не тронут, поиск повторяется"
modes mute
M0=$(md5sum <"$CFG")
R0=$(restarts)
P0=$(xray_pid)
later
search
assert_eq "$JOB_STATUS" failed "рабочего сервера нет"
assert_eq "$(md5sum <"$CFG")" "$M0" "config.json не изменился"
assert_eq "$(restarts) $(xray_pid)" "$R0 $P0" "рабочий Xray не перезапускался"
check "запомнено, кого пробовали" test -s "$SB/tmp/xray-panel-scout.tried"
wait_lock_free
later
search
assert_eq "$JOB_STATUS" failed "второй поиск тоже без результата"
wait_lock_free
guard
assert_eq "$(kv state)" waiting "дальше — пауза"
assert_eq "$(kv searches)" 2 "поисков подряд — 2"
cgi GET /sub
expect_json data.failover.state waiting
check "видно, когда следующий поиск" test "$(jget data.failover.next_in)" -gt 100
cgi GET /status
assert_contains "$(jget data.warnings)" "Панель поищет снова" "на вкладке «Статус» — предупреждение"
assert_eq "$(grep -c 'ищу работающий' "$GUARD_LOG")" 1 "об этой пропаже связи — одна запись"

###########################################################################
section "Туннель заработал сам"
modes ok
guard
assert_eq "$(kv state)" ok "проверка прошла"
assert_eq "$(kv searches)" 0 "счёт поисков начат заново"
check "список неудач забыт" test ! -e "$SB/tmp/xray-panel-scout.tried"
assert_contains "$(tail -n 1 "$GUARD_LOG")" "туннель снова работает" "в журнале — что всё наладилось"
fi

if part partial; then
###########################################################################
section "Рабочих нет, но один сервер хотя бы отвечает"
modes mute 6=stall
later
search
assert_eq "$JOB_STATUS" ok "лучше такой, чем никакого"
[ "$JOB_STATUS" = ok ] || cat "$JOB_LOG"
assert_eq "$(port_now)" $((SRV_BASE + 6)) "выбран сервер 6"
assert_contains "$(jget data.job.message)" "соединение через него замирает" "итог говорит правду"
wait_lock_free
later
M0=$(md5sum <"$CFG")
search
assert_eq "$JOB_STATUS" failed "лучшего не нашлось"
assert_eq "$(md5sum <"$CFG")" "$M0" "остались на нём же"
fi

check_no_secrets
finish
