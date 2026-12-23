#!/bin/sh
# Проверка с настоящим Xray (linux x86_64, версия закреплена в
# tests/tools/fetch-xray.sh): конфиги, которые собирает панель, Xray должен
# принимать (`xray run -test`), а запущенный Xray — находиться через /proc.
#
#   sh tests/integration/test_real_xray.sh

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

XRAY_REAL=$(sh "$TESTS_DIR/tools/fetch-xray.sh")
rc=$?
if [ "$rc" = 77 ] || [ -z "$XRAY_REAL" ]; then
    say "Настоящий Xray недоступен — тест пропущен"
    exit 77
fi
[ "$rc" = 0 ] || { say "не удалось получить Xray"; exit 1; }

setup_sandbox dash
trap teardown EXIT
trap 'exit 130' INT TERM
say "Xray: $XRAY_REAL"

U=$UUID_TEST
P=$PBK_TEST
R="security=reality&sni=www.example.org&fp=chrome&pbk=$P"
# Синтетический ключ ML-DSA-65 нужной длины (1952 байта в base64url).
PQV=$("$LUA" -e 'io.write((string.rep("QUJD", 700)):sub(1, 2603))')

# Ссылки разных видов: «имя|ссылка».
LINKS="reality-vision|vless://$U@example.com:443?type=tcp&$R&sid=6ba8&flow=xtls-rprx-vision#a
reality-vision-ipv6|vless://$U@[2001:db8::1]:8443?type=tcp&$R&sid=6ba85179e30d4fc2&spx=%2Fx&flow=xtls-rprx-vision
reality-nosid|vless://$U@203.0.113.10:443?$R
reality-pqv|vless://$U@example.com:443?type=tcp&$R&flow=xtls-rprx-vision&pqv=$PQV
reality-xhttp|vless://$U@example.com:443?type=xhttp&$R&path=%2Fx&mode=stream-one
reality-xhttp-extra|vless://$U@example.com:443?type=xhttp&$R&mode=packet-up&extra=%7B%22xPaddingBytes%22%3A%22100-1000%22%7D
tls-vision|vless://$U@example.com:443?type=tcp&security=tls&sni=a.example&fp=firefox&alpn=h2%2Chttp%2F1.1&flow=xtls-rprx-vision
tls-ws|vless://$U@example.com:443?type=ws&security=tls&sni=cdn.example&host=cdn.example&path=%2Fws%3Fed%3D2048
tls-grpc|vless://$U@example.com:443?type=grpc&security=tls&sni=a.example&serviceName=svc&mode=multi
tls-xhttp|vless://$U@example.com:443?type=xhttp&security=tls&sni=a.example&path=%2Fx
tls-httpupgrade|vless://$U@example.com:443?type=httpupgrade&security=tls&sni=a.example&path=%2Fu&host=a.example
none-tcp-lan|vless://$U@192.168.50.10:8080?type=tcp&security=none
none-tcp-lan-domain|vless://$U@nas.lan:8080?type=tcp&security=none"

###########################################################################
section "Версия"
VER=$("$XRAY_REAL" version 2>&1 | "$LUA" -e "package.path='$REPO/lib/?.lua'; print(require('xray').parse_version(io.read('a')) or '<none>')")
assert_eq "$VER" "26.10.31" "панель распознаёт версию настоящего Xray"

###########################################################################
section "xray run -test для собранных панелью конфигов"
test_cfg() {
    # test_cfg имя ссылка finalmask [packets] [length]
    _cfg=$SB/real-$1.json
    if ! "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$2" "$3" ${4:+"$4"} ${5:+"$5"} >"$_cfg" 2>"$SB/mk.err"; then
        bad "$1: панель не собрала конфиг ($(head -c 200 "$SB/mk.err"))"
        return
    fi
    if "$XRAY_REAL" run -test -c "$_cfg" >"$SB/xt.out" 2>&1; then
        ok "$1 (finalmask: $3${4:+ $4}${5:+ $5})"
    else
        bad "$1: Xray отклонил конфиг: $(xp_tail "$SB/xt.out")"
    fi
}
xp_tail() {
    tail -n 3 "$1" | tr '\n' ' ' | head -c 300
}
printf '%s\n' "$LINKS" >"$SB/links.txt"
while IFS='|' read -r name link; do
    [ -n "$name" ] || continue
    test_cfg "$name" "$link" on
    test_cfg "$name" "$link" off
done <"$SB/links.txt"
L1="vless://$U@example.com:443?type=tcp&$R&flow=xtls-rprx-vision"
test_cfg custom-1 "$L1" on 1-3 5-10
test_cfg custom-2 "$L1" on tlshello 1
test_cfg custom-3 "$L1" on tlshello 100-200

section "Ссылку без шифрования к серверу в интернете панель не принимает"
# Xray 26+ сам отклоняет такой конфиг; панель говорит об этом раньше и по-русски.
PLAIN="vless://$U@example.com:8080?type=tcp&security=none"
if "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$PLAIN" off >"$SB/plain.json" 2>"$SB/plain.err"; then
    bad "панель приняла ссылку без шифрования к публичному серверу"
else
    ok "панель отклонила ссылку: $(grep -o 'Xray запрещает[^.]*' "$SB/plain.err")"
fi
"$LUA" "$TESTS_DIR/tools/mkconfig.lua" "vless://$U@192.168.50.10:8080?type=tcp&security=none" off |
    sed 's/192\.168\.50\.10/example.com/' >"$SB/plain-forced.json"
if "$XRAY_REAL" run -test -c "$SB/plain-forced.json" >"$SB/plain-forced.out" 2>&1; then
    bad "Xray принял VLESS без шифрования к публичному адресу — правило в vless.lua устарело"
else
    assert_contains "$(cat "$SB/plain-forced.out")" "prohibited" "Xray действительно отклоняет такой конфиг"
fi

section "Финальная маска действительно попадает в конфиг"
"$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$L1" on >"$SB/fm.json"
assert_eq "$(json_field "$SB/fm.json" outbounds.1.streamSettings.finalmask.tcp.1.type)" fragment "тип fragment"
assert_eq "$(json_field "$SB/fm.json" outbounds.1.streamSettings.finalmask.tcp.1.settings.packets)" tlshello "packets"
assert_eq "$(json_field "$SB/fm.json" outbounds.1.streamSettings.finalmask.tcp.1.settings.length)" 10-20 "length"
sed 's/"fragment"/"fragment-bogus"/' "$SB/fm.json" >"$SB/fm-bad.json"
if "$XRAY_REAL" run -test -c "$SB/fm-bad.json" >/dev/null 2>&1; then
    bad "Xray принял неизвестный тип маски — значит, секция не читается"
else
    ok "Xray читает секцию finalmask (неизвестный тип отклоняется)"
fi

###########################################################################
section "Проверка через API с настоящим Xray"
write_panel_conf "$REPO" "XRAY_BIN=$XRAY_REAL"
cgi POST /config/test "$(body mode=link link="$L1")"
expect_status 200
expect_json data.passed true "настоящий Xray принял конфиг из ссылки"
sed 's/"network": "tcp"/"network": "bogus-net"/' "$SB/fm.json" >"$SB/bad-net.json"
cgi POST /config/test "$(body mode=json text@="$SB/bad-net.json")"
expect_status 200
expect_json data.passed false "настоящий Xray отклонил неизвестный транспорт"
check "вывод Xray передан" test -n "$(jget data.output)"
assert_not_contains "$(resp)" "$UUID_TEST" "в выводе нет полного UUID"
assert_not_contains "$(resp)" "$PBK_TEST" "в выводе нет ключа"
check "временные файлы проверки удалены" no_staged test

###########################################################################
section "Запущенный Xray виден панели через настоящий /proc"
if grep -qi ':0438 ' /proc/net/tcp /proc/net/udp 2>/dev/null; then
    say "  порт 1080 на этой машине занят — проверка пропущена"
else
    "$XRAY_REAL" run -c "$SB/fm.json" >"$SB/real-xray.log" 2>&1 &
    XPID=$!
    echo "$XPID" >"$SB/var/run/real-xray.pid"
    i=0
    while [ "$i" -lt 50 ] && ! grep -qi '0100007F:0438 00000000:0000 0A' /proc/net/tcp; do
        sleep 0.1
        i=$((i + 1))
    done
    write_panel_conf "$REPO" "XRAY_BIN=$XRAY_REAL
XRAY_PIDFILE=$SB/var/run/real-xray.pid
PROC_DIR=/proc"
    cgi GET /status
    expect_json data.xray.running true "процесс найден по PID-файлу"
    expect_json data.xray.pid "$XPID"
    expect_json data.xray.listen_tcp true "TCP 127.0.0.1:1080 в состоянии LISTEN"
    # Постоянного UDP-сокета у Xray 26+ нет: SOCKS открывает его на время
    # UDP ASSOCIATE (proxy/socks/server.go), поэтому UDP здесь не проверяется.
    expect_json data.xray.version 26.10.31
    check "потребление памяти прочитано" test "$(jget data.xray.rss_kb)" -gt 0
    kill "$XPID" 2>/dev/null
    wait "$XPID" 2>/dev/null
    cgi GET /status
    # Параллельно идущие тесты с моками тоже создают процессы «xray»,
    # поэтому проверяем, что остановленный процесс больше не показывается.
    check "после остановки процесс не показывается" test "$(jget data.xray.pid)" != "$XPID"
    expect_json data.xray.listen_tcp false "порт 1080 закрыт"
fi

###########################################################################
section "Применение и возврат конфига с настоящим Xray (S24xray, -confdir, /proc)"
# Сценарий с роутера: «Вернуть предыдущий конфиг» проверяет config.json.bak,
# а настоящий Xray определяет формат по расширению и не читает файлы не .json.
cp "$SB/opt/etc/xray/config.json" "$SB/x.json.bak"
if "$XRAY_REAL" run -test -c "$SB/x.json.bak" >"$SB/bak-test.out" 2>&1; then
    bad "Xray принял файл .bak — проверка через временную копию больше не нужна?"
else
    assert_contains "$(cat "$SB/bak-test.out")" "Failed to get format" "Xray не читает файл с расширением .bak"
fi
if grep -qi ':0438 ' /proc/net/tcp /proc/net/udp 2>/dev/null; then
    say "  порт 1080 на этой машине занят — проверка пропущена"
else
    # Мок S24xray запускает $SB/opt/sbin/xray с -confdir — подставляем настоящий.
    ln -sf "$XRAY_REAL" "$SB/opt/sbin/xray"
    write_panel_conf "$REPO" "PROC_DIR=/proc
APPLY_TIMEOUT=20"
    CFG=$SB/opt/etc/xray/config.json
    xray_start
    i=0
    while [ "$i" -lt 50 ] && ! grep -qi '0100007F:0438 00000000:0000 0A' /proc/net/tcp; do
        sleep 0.1
        i=$((i + 1))
    done
    cgi GET /status
    expect_json data.xray.running true "S24xray запустил настоящий Xray"
    expect_json data.xray.listen_tcp true

    cgi POST /config/apply "$(body mode=link link="$LINK_NEW")"
    expect_status 200
    wait_job 150
    assert_eq "$JOB_STATUS" ok "новый конфиг применён"
    [ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
    assert_eq "$(server_address "$CFG")" new.example.net "config.json — новый сервер"
    assert_eq "$(server_address "$CFG.bak")" old.example.com "config.json.bak — старый сервер"

    cgi POST /config/rollback '{}'
    expect_status 200
    wait_job 150
    assert_eq "$JOB_STATUS" ok "предыдущий конфиг возвращён: config.json.bak прошёл проверку настоящего Xray"
    [ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
    assert_eq "$(server_address "$CFG")" old.example.com "config.json — снова старый сервер"
    assert_eq "$(server_address "$CFG.bak")" new.example.net "config.json.bak — новый (можно вернуться)"
    check "временная копия удалена" no_staged check
    cgi GET /status
    expect_json data.xray.running true "Xray работает после возврата"
    expect_json data.xray.listen_tcp true

    cgi POST /config/rollback '{}'
    wait_job 150
    assert_eq "$JOB_STATUS" ok "и обратно — на новый сервер"
    assert_eq "$(server_address "$CFG")" new.example.net "config.json — снова новый сервер"
    xray_stop
fi

###########################################################################
section "Серверы подписки: конфиги принимает настоящий Xray"
SUBLINKS="vless://$U@nl.example.com:443?type=tcp&$R&sid=6ba8&flow=xtls-rprx-vision#NL
vless://$U@de.example.com:8443?type=xhttp&$R&path=%2Fx&mode=auto#DE
trojan://pw@t.example.com:443#trojan
vless://$U@fi.example.com:443?type=ws&security=tls&sni=cdn.example&host=cdn.example&path=%2Fws#FI
vless://$U@se.example.com:443?type=grpc&security=tls&sni=a.example&serviceName=svc#SE"
printf '%s\n' "$SUBLINKS" | base64 | tr -d '\n' >"$SB/sub-body.txt"
TAB=$(printf '\t')
for mode in auto on off none; do
    if ! "$LUA" "$TESTS_DIR/tools/subconfigs.lua" "$SB/sub-body.txt" "$SB" "$mode" >"$SB/sub-list.txt" 2>"$SB/sub-mk.err"; then
        bad "панель не собрала конфиги серверов подписки ($mode): $(head -c 200 "$SB/sub-mk.err")"
        continue
    fi
    while IFS=$TAB read -r path name fm; do
        if "$XRAY_REAL" run -test -c "$path" >"$SB/xt.out" 2>&1; then
            ok "сервер подписки «$name» (режим $mode, $fm)"
        else
            bad "сервер подписки «$name» (режим $mode, $fm): Xray отклонил конфиг: $(xp_tail "$SB/xt.out")"
        fi
    done <"$SB/sub-list.txt"
    [ "$mode" = auto ] && cp "$SB/sub-list.txt" "$SB/sub-list-auto.txt"
done
assert_eq "$(grep -c . "$SB/sub-list.txt")" 4 "четыре сервера VLESS, trojan пропущен"
assert_eq "$(grep -c 'фрагментация: нет' "$SB/sub-list-auto.txt")" 1 "по умолчанию без фрагментации — только XHTTP"
check "XHTTP (DE) — без фрагментации" grep -q "${TAB}DE${TAB}фрагментация: нет" "$SB/sub-list-auto.txt"

###########################################################################
section "Автопереключение с настоящим Xray"
# Сервер «не отвечает» по списку мока curl (dead_hosts); всё остальное — настоящее:
# временный Xray рядом с рабочим и его порты, xray run -test для кандидатов, перезапуск,
# PID и порт в /proc. Настоящая связь — в test_failover.sh.
if grep -qi ':0438 ' /proc/net/tcp /proc/net/udp 2>/dev/null; then
    say "  порт 1080 на этой машине занят — проверка пропущена"
else
    ln -sf "$XRAY_REAL" "$SB/opt/sbin/xray"
    write_panel_conf "$REPO" "PROC_DIR=/proc
APPLY_TIMEOUT=20"
    CFG=$SB/opt/etc/xray/config.json
    rm -f "$SB/ctl/dead_hosts"
    cp "$SB/sub-body.txt" "$SB/ctl/sub_body"
    "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "vless://$U@nl.example.com:443?type=tcp&$R&sid=6ba8&flow=xtls-rprx-vision" >"$CFG"
    xray_start
    i=0
    while [ "$i" -lt 50 ] && ! grep -qi '0100007F:0438 00000000:0000 0A' /proc/net/tcp; do
        sleep 0.1
        i=$((i + 1))
    done
    cgi POST /sub/set "$(body url=https://sub.example.net/api/sub/TOKENsecret42)"
    expect_status 200
    wait_job 150
    assert_eq "$JOB_STATUS" ok "подписка загружена"
    cgi GET /sub
    expect_json data.servers.1.active true "текущий сервер узнан в подписке"
    expect_json data.via tunnel "скачана через работающий Xray"
    guard_sub() {
        env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/log-guard.sh" --subscription
    }
    echo nl.example.com >"$SB/ctl/dead_hosts"
    guard_sub
    guard_sub
    wait_job 150
    expect_json data.job.kind failover
    assert_eq "$JOB_STATUS" ok "переключился на следующий сервер"
    [ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
    assert_contains "$(jget data.job.log)" "группа 1" "проверил временный Xray"
    assert_not_contains "$(jget data.job.log)" "Временный Xray не запустился" "настоящий Xray принял его конфиг"
    assert_eq "$(server_address "$CFG")" de.example.com "config.json — сервер DE"
    assert_eq "$(server_address "$CFG.bak")" nl.example.com "config.json.bak — прежний NL"
    cgi GET /status
    expect_json data.xray.running true "Xray работает"
    expect_json data.xray.listen_tcp true
    expect_json data.server.sub_name DE "на вкладке «Статус» — DE"

    printf 'nl.example.com\nde.example.com\nfi.example.com\nse.example.com\n' >"$SB/ctl/dead_hosts"
    rm -f "$SB/tmp/xray-panel-failover.state"
    xpid=$(xray_pid)
    guard_sub
    guard_sub
    wait_job 300
    expect_json data.job.kind failover
    assert_eq "$JOB_STATUS" failed "ни один не заработал — остаётся прежний"
    [ "$JOB_STATUS" = failed ] || say "$(jget data.job.log)"
    assert_eq "$(server_address "$CFG")" de.example.com "config.json — по-прежнему DE"
    assert_eq "$(xray_pid)" "$xpid" "рабочий Xray не перезапускался"
    cgi GET /status
    expect_json data.xray.running true "Xray работает"
    expect_json data.xray.listen_tcp true
    expect_json data.xray.pid "$xpid" "за рабочий принят он, а не временный"
    check "временные конфиги удалены" no_staged candidate
    check "временный Xray остановлен" sh -c "! grep -qi '0100007F:54C4 ' /proc/net/tcp"
    rm -f "$SB/ctl/dead_hosts"
    xray_stop
fi

###########################################################################
section "Сторож с настоящим Xray: отключение питания испортило файлы"
if grep -qi ':0438 ' /proc/net/tcp /proc/net/udp 2>/dev/null; then
    say "  порт 1080 на этой машине занят — проверка пропущена"
else
    ln -sf "$XRAY_REAL" "$SB/opt/sbin/xray"
    write_panel_conf "$REPO" "PROC_DIR=/proc
APPLY_TIMEOUT=6"
    CFG=$SB/opt/etc/xray/config.json
    run_watchdog() {
        env XRAY_PANEL_CONF="$PCONF" PATH="$TEST_PATH" "$SH_UNDER_TEST" "$REPO/bin/job.sh" watchdog "$1" </dev/null >/dev/null 2>&1
        wait_job 90
    }
    "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "vless://$U@nl.example.com:443?type=tcp&$R&sid=6ba8&flow=xtls-rprx-vision" >"$CFG.bak"
    : >"$CFG"
    run_watchdog wd-config
    assert_eq "$JOB_STATUS" rolled_back "config.json пустой — возвращён предыдущий"
    [ "$JOB_STATUS" = rolled_back ] || say "$(jget data.job.log)"
    assert_eq "$(server_address "$CFG")" nl.example.com "сервер — из резервной копии"
    cgi GET /status
    expect_json data.xray.running true "Xray работает"
    expect_json data.xray.listen_tcp true
    xray_stop

    # Обрезанный файл ядра. Сначала убрать ссылку: иначе испортился бы сам XRAY_REAL.
    rm -f "$SB/opt/sbin/xray"
    head -c 20000000 "$XRAY_REAL" >"$SB/opt/sbin/xray"
    cp "$XRAY_REAL" "$SB/opt/sbin/xray.bak"
    chmod 755 "$SB/opt/sbin/xray" "$SB/opt/sbin/xray.bak"
    run_watchdog wd-core
    assert_eq "$JOB_STATUS" rolled_back "ядро обрезано — возвращена резервная копия"
    [ "$JOB_STATUS" = rolled_back ] || say "$(jget data.job.log)"
    check "ядро — из резервной копии" cmp -s "$XRAY_REAL" "$SB/opt/sbin/xray"
    assert_eq "$(server_address "$CFG")" nl.example.com "конфиг не тронут"
    cgi GET /status
    expect_json data.xray.running true "Xray работает"
    expect_json data.xray.listen_tcp true
    xray_stop
    rm -f "$SB/opt/sbin/xray" "$SB/opt/sbin/xray.bak"
fi

###########################################################################
section "Скрипт автозапуска из шаблона запускает настоящий Xray"
if grep -qi ':0438 ' /proc/net/tcp /proc/net/udp 2>/dev/null; then
    say "  порт 1080 на этой машине занят — проверка пропущена"
else
    ln -sf "$XRAY_REAL" "$SB/opt/sbin/xray"
    rm -f "$SB/opt/etc/init.d/S24xray"
    write_panel_conf "$REPO" "PROC_DIR=/proc
APPLY_TIMEOUT=20"
    cgi POST /core/install '{}'
    expect_status 200
    wait_job 150
    assert_eq "$JOB_STATUS" ok "панель создала S24xray и запустила с ним настоящий Xray"
    [ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
    assert_eq "$(jget data.job.steps)" '["prepare","init","test","restart","verify"]' "ядро не ставилось — только скрипт"
    cgi GET /status
    expect_json data.xray.running true "Xray работает"
    expect_json data.xray.listen_tcp true
    expect_json data.xray.version 26.10.31
    XPID=$(cat "$SB/var/run/opt-xray.pid" 2>/dev/null)
    assert_contains "$(tr '\000' ' ' <"/proc/$XPID/cmdline" 2>/dev/null)" "run -confdir $SB/opt/etc/xray" "Xray запущен с -confdir"
    # PROC_DIR=/proc: лимиты подобраны по памяти этой машины (xp_mem_profile).
    # shellcheck disable=SC2016
    EXP=$(PROC_DIR=/proc sh -c '. "$1/bin/common.sh"; xp_mem_profile; echo "$XP_AUTO_GOMEMLIMIT $XP_AUTO_GOGC"' sh "$REPO")
    EXP_GM=${EXP% *}
    EXP_GC=${EXP#* }
    assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" "GOMEMLIMIT=\"$EXP_GM\"" "в S24xray лимит по объёму памяти ($EXP_GM)"
    check "GOMEMLIMIT=$EXP_GM дошёл до процесса Xray" sh -c "tr '\\000' '\\n' </proc/$XPID/environ | grep -qx GOMEMLIMIT=$EXP_GM"
    check "GOGC=$EXP_GC дошёл до процесса Xray" sh -c "tr '\\000' '\\n' </proc/$XPID/environ | grep -qx GOGC=$EXP_GC"
    "$SB/opt/etc/init.d/S24xray" stop >/dev/null 2>&1
    check "после stop процесса нет" test ! -d "/proc/$XPID"
    check "после stop порт закрыт" sh -c "! grep -qi '0100007F:0438 00000000:0000 0A' /proc/net/tcp"
    check "PID-файл убран" test ! -e "$SB/var/run/opt-xray.pid"
fi

finish
