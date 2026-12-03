#!/bin/sh
# E2E: install.sh --root → настоящий lighttpd с нашим конфигом и S85xray-panel →
# запросы curl с Digest-авторизацией. Роутерные программы — моки из песочницы.
#
#   sh tests/e2e/test_lighttpd.sh [путь_к_lighttpd]

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

LIGHTTPD=${1:-$(command -v lighttpd || echo /usr/sbin/lighttpd)}
if [ ! -x "$LIGHTTPD" ]; then
    say "lighttpd не найден — e2e-тест пропущен"
    exit 77
fi
command -v curl >/dev/null || { say "curl не найден — e2e-тест пропущен"; exit 77; }

setup_sandbox dash
ROOT=$SB/root
PASS=e2e-test-pass1
CURL_OPTS="-s --max-time 20"

cleanup_e2e() {
    [ -f "$ROOT/opt/etc/init.d/S85xray-panel" ] && sh "$ROOT/opt/etc/init.d/S85xray-panel" stop >/dev/null 2>&1
    teardown
}
trap cleanup_e2e EXIT
trap 'exit 130' INT TERM

# Свободный порт на 127.0.0.1.
PORT=18088
while grep -qi ":$(printf '%04X' "$PORT") " /proc/net/tcp 2>/dev/null; do PORT=$((PORT + 1)); done
BASE=http://127.0.0.1:$PORT
xray_start

###########################################################################
section "Установка в песочницу"
printf '%s\n' "$PASS" | sh "$REPO/install.sh" --root "$ROOT" --skip-packages --no-start --yes \
    --host 127.0.0.1 --port "$PORT" --user admin --password-stdin \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD" >"$SB/install.log" 2>&1
assert_eq "$?" 0 "install.sh завершился успешно"
check "файлы панели скопированы" test -f "$ROOT/opt/share/xray-panel/lib/app.lua"
check "тесты не копируются" test ! -e "$ROOT/opt/share/xray-panel/tests"
check "S85xray-panel создан" test -x "$ROOT/opt/etc/init.d/S85xray-panel"
assert_eq "$(file_mode "$ROOT/opt/etc/xray-panel/htdigest")" "-rw-------" "htdigest: права 600"
assert_eq "$(file_mode "$ROOT/opt/etc/xray-panel/panel.conf")" "-rw-------" "panel.conf: права 600"
assert_eq "$(cut -d: -f1,2 "$ROOT/opt/etc/xray-panel/htdigest")" "admin:xray-panel" "логин и realm"
assert_eq "$(cut -d: -f3 "$ROOT/opt/etc/xray-panel/htdigest")" \
    "$(printf 'admin:xray-panel:%s' "$PASS" | md5sum | cut -d' ' -f1)" "хэш Digest = md5(user:realm:pass)"
check "пароля нет в файлах установки" sh -c "! grep -rq '$PASS' '$ROOT/opt' '$SB/install.log'"
assert_contains "$(cat "$SB/install.log")" "не обновляйте все пакеты разом" "предупреждение про opkg upgrade"
assert_contains "$(cat "$ROOT/opt/etc/xray-panel/lighttpd.conf")" "server.bind = \"127.0.0.1\"" "bind только на заданный адрес"

# Панель в песочнице должна управлять моками, а не системой.
PCONF=$ROOT/opt/etc/xray-panel/panel.conf
write_panel_conf "$ROOT/opt/share/xray-panel" "PANEL_HOST=127.0.0.1
PANEL_PORT=$PORT"
chmod 600 "$PCONF"

section "Повторная установка сохраняет пароль и настройки"
HT_MD5=$(md5sum <"$ROOT/opt/etc/xray-panel/htdigest")
# Запуск как в инструкции: «cd каталог && sh install.sh» (в $0 нет «/»).
(cd "$REPO" && sh install.sh --root "$ROOT" --skip-packages --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/install2.log" 2>&1
assert_eq "$?" 0 "повторный install.sh (запуск из каталога установщика)"
assert_eq "$(md5sum <"$ROOT/opt/etc/xray-panel/htdigest")" "$HT_MD5" "пароль не сброшен"
assert_contains "$(cat "$PCONF")" "XRAY_BIN=$SB/opt/sbin/xray" "panel.conf не перезаписан"

section "Установщик ставит ядро, если его нет (--with-xray)"
xray_stop
rm -f "$SB/opt/sbin/xray" "$SB/opt/etc/init.d/S24xray"
: >"$SB/opt/lib/opkg/status"
: >"$SB/ctl/opkg.calls"
(cd "$REPO" && sh install.sh --root "$ROOT" --skip-packages --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/install2b.log" 2>&1
assert_eq "$?" 0 "install.sh --yes без --with-xray"
assert_contains "$(cat "$SB/install2b.log")" "Ядро Xray не установлено" "без --with-xray — только подсказка"
assert_contains "$(cat "$SB/install2b.log")" "--with-xray" "подсказка называет --with-xray"
check "ядро не ставилось" test ! -e "$SB/opt/sbin/xray"
assert_not_contains "$(cat "$SB/ctl/opkg.calls")" "install" "opkg install не вызывался"
(cd "$REPO" && sh install.sh --root "$ROOT" --skip-packages --no-start --yes --with-xray \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/install3.log" 2>&1
assert_eq "$?" 0 "install.sh --with-xray"
assert_contains "$(cat "$SB/install3.log")" "Ядро Xray и скрипт автозапуска на месте" "установщик сообщает об успехе"
assert_contains "$(cat "$SB/install3.log")" "ИТОГ" "журнал установки показан"
check "шаблон S24xray установлен вместе с панелью" test -f "$ROOT/opt/share/xray-panel/etc/S24xray.in"
check "xray-core установлен" test -x "$SB/opt/sbin/xray"
check "S24xray создан" test -x "$SB/opt/etc/init.d/S24xray"
assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" 'GOMEMLIMIT="24MiB"' "S24xray с лимитом памяти"
check "Xray запущен" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
(cd "$REPO" && sh install.sh --root "$ROOT" --skip-packages --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/install4.log" 2>&1
assert_not_contains "$(cat "$SB/install4.log")" "Ядро Xray не установлено" "повторная установка про ядро молчит"
assert_not_contains "$(cat "$SB/install4.log")" "Нет скрипта автозапуска" "и про скрипт автозапуска тоже"

###########################################################################
section "Запуск сервиса"
sh "$ROOT/opt/etc/init.d/S85xray-panel" start >"$SB/s85.log" 2>&1
assert_eq "$?" 0 "S85xray-panel start"
HTTPD_PID=$(cat "$ROOT/var/run/xray-panel-httpd.pid" 2>/dev/null)
check "веб-сервер запущен" kill -0 "$HTTPD_PID"
COMM=$(cat "/proc/$HTTPD_PID/comm" 2>/dev/null)
case $COMM in
    xray-panel-http*) ok "имя процесса — xray-panel-httpd (не путается с системным lighttpd)" ;;
    lighttpd) say "  (жёсткая ссылка невозможна — другая файловая система, используется lighttpd)" ;;
    *) bad "неожиданное имя процесса: $COMM" ;;
esac
GUARD_PID=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
check "сторож журнала запущен" kill -0 "$GUARD_PID"
sh "$ROOT/opt/etc/init.d/S85xray-panel" start >/dev/null 2>&1
assert_eq "$(cat "$ROOT/var/run/xray-panel-httpd.pid")" "$HTTPD_PID" "повторный start не плодит процессы"

###########################################################################
section "Авторизация и заголовки"
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS -o /dev/null -w '%{http_code}' "$BASE/")
assert_eq "$CODE" 401 "без пароля → 401"
# shellcheck disable=SC2086
curl $CURL_OPTS -D "$SB/h.txt" -o /dev/null "$BASE/"
assert_contains "$(cat "$SB/h.txt")" 'WWW-Authenticate: Digest' "схема Digest"
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS --digest -u admin:wrong-pass -o /dev/null -w '%{http_code}' "$BASE/")
assert_eq "$CODE" 401 "неверный пароль → 401"
# shellcheck disable=SC2086
curl $CURL_OPTS --digest -u "admin:$PASS" -D "$SB/h.txt" -o "$SB/index.html" "$BASE/"
assert_contains "$(cat "$SB/h.txt")" "200 OK" "с паролем → 200"
assert_contains "$(cat "$SB/index.html")" "Xray-панель" "отдаётся index.html"
H=$(tr -d '\r' <"$SB/h.txt")
assert_contains "$H" "Content-Security-Policy: default-src 'self'" "CSP"
assert_contains "$H" "X-Frame-Options: DENY" "X-Frame-Options"
assert_contains "$H" "X-Content-Type-Options: nosniff" "nosniff"
assert_contains "$H" "Referrer-Policy: no-referrer" "Referrer-Policy"
assert_not_contains "$H" "Server: lighttpd" "версия сервера не раскрывается"
# shellcheck disable=SC2086
CT_JS=$(curl $CURL_OPTS --digest -u "admin:$PASS" -o /dev/null -w '%{content_type}' "$BASE/app.js")
assert_contains "$CT_JS" "text/javascript" "MIME для app.js (важно при nosniff)"
# shellcheck disable=SC2086
CT_CSS=$(curl $CURL_OPTS --digest -u "admin:$PASS" -o /dev/null -w '%{content_type}' "$BASE/app.css")
assert_contains "$CT_CSS" "text/css" "MIME для app.css"
for f in manifest.webmanifest icon.svg icon-180.png icon-192.png icon-512.png; do
    # shellcheck disable=SC2086
    CODE=$(curl $CURL_OPTS -o /dev/null -w '%{http_code}' "$BASE/$f")
    assert_eq "$CODE" 200 "$f доступен без пароля (значок на главный экран)"
done
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS -o /dev/null -w '%{http_code}' "$BASE/cgi-bin/api.lua/status")
assert_eq "$CODE" 401 "API без пароля → 401"

###########################################################################
section "API через lighttpd"
api() {
    # api METHOD PATH [BODY] [доп. заголовок]
    if [ "$1" = POST ]; then
        # shellcheck disable=SC2086
        curl $CURL_OPTS --digest -u "admin:$PASS" -D "$SB/api.h" -o "$SB/resp.json" -w '%{http_code}' \
            -X POST -H 'Content-Type: application/json' ${4:+-H "$4"} --data-binary "${3:-{\}}" "$BASE/cgi-bin/api.lua$2"
    else
        # shellcheck disable=SC2086
        curl $CURL_OPTS --digest -u "admin:$PASS" -D "$SB/api.h" -o "$SB/resp.json" -w '%{http_code}' \
            ${4:+-H "$4"} "$BASE/cgi-bin/api.lua$2"
    fi
}
CODE=$(api GET /status)
assert_eq "$CODE" 200 "GET /status → 200"
expect_json data.xray.running true "CGI видит (мок) Xray"
expect_json data.server.address old.example.com
H=$(tr -d '\r' <"$SB/api.h")
assert_contains "$H" "Cache-Control: no-store" "API не кэшируется"
assert_contains "$H" "Content-Security-Policy: default-src 'none'" "строгая CSP для API"
assert_contains "$H" "application/json" "JSON"
CODE=$(api GET /status "" "Host: evil.example:$PORT")
assert_eq "$CODE" 403 "чужой Host → 403 (защита от DNS rebinding)"
CODE=$(api POST /xray/restart '{}')
assert_eq "$CODE" 403 "POST без X-Requested-With → 403"
START=$(date +%s)
CODE=$(api POST /xray/restart '{}' "X-Requested-With: xray-panel")
END=$(date +%s)
assert_eq "$CODE" 200 "POST /xray/restart → 200"
check "ответ не ждёт окончания задачи" test $((END - START)) -le 3
i=0
STATUS=""
while [ "$i" -lt 100 ]; do
    api GET /job >/dev/null
    STATUS=$(jget data.job.status)
    case $STATUS in ok | failed | rolled_back | critical | interrupted) break ;; esac
    sleep 0.2
    i=$((i + 1))
done
assert_eq "$STATUS" ok "фоновая задача выполнена"
head -c 70000 /dev/zero | tr '\0' 'a' >"$SB/big.txt"
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS --digest -u "admin:$PASS" -o /dev/null -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' -H 'X-Requested-With: xray-panel' \
    --data-binary @"$SB/big.txt" "$BASE/cgi-bin/api.lua/link/parse")
assert_eq "$CODE" 413 "тело больше 64 КБ отсекает lighttpd → 413"
# shellcheck disable=SC2086
curl $CURL_OPTS --digest -u "admin:$PASS" -o "$SB/src.txt" "$BASE/cgi-bin/api.lua"
assert_not_contains "$(cat "$SB/src.txt")" "package.path" "исходник api.lua не отдаётся"
for p in /lib/app.lua /bin/job.sh /../../opt/etc/xray-panel/htdigest /cgi-bin/../../lib/json.lua; do
    # shellcheck disable=SC2086
    curl $CURL_OPTS --path-as-is --digest -u "admin:$PASS" -o "$SB/leak.txt" "$BASE$p"
    assert_not_contains "$(cat "$SB/leak.txt")" "local M = {}" "$p не отдаёт исходники"
    assert_not_contains "$(cat "$SB/leak.txt")" "admin:xray-panel" "$p не отдаёт htdigest"
done

###########################################################################
section "Сторож журнала: LOG_GUARD_INTERVAL=0 — без фонового процесса"
OLD_GUARD=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
echo "LOG_GUARD_INTERVAL=0" >>"$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >"$SB/s85-noguard.log" 2>&1
assert_contains "$(cat "$SB/s85-noguard.log")" "сторож журнала отключён" "restart: сторож отключён"
check "прежний сторож остановлен" sh -c "[ -n '$OLD_GUARD' ] && ! kill -0 '$OLD_GUARD' 2>/dev/null"
check "PID-файла сторожа нет" test ! -e "$ROOT/var/run/xray-panel-logguard.pid"
assert_contains "$(sh "$ROOT/opt/etc/init.d/S85xray-panel" status 2>&1)" "отключён (LOG_GUARD_INTERVAL=0)" "status: сторож отключён"
write_panel_conf "$ROOT/opt/share/xray-panel" "PANEL_HOST=127.0.0.1
PANEL_PORT=$PORT"
chmod 600 "$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >/dev/null 2>&1
GUARD_PID=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
check "без настройки сторож снова работает" kill -0 "$GUARD_PID"
HTTPD_PID=$(cat "$ROOT/var/run/xray-panel-httpd.pid" 2>/dev/null)

###########################################################################
section "Перезапуск и остановка"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >/dev/null 2>&1
NEW_PID=$(cat "$ROOT/var/run/xray-panel-httpd.pid" 2>/dev/null)
check "после restart новый процесс" test -n "$NEW_PID" -a "$NEW_PID" != "$HTTPD_PID"
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS --digest -u "admin:$PASS" -o /dev/null -w '%{http_code}' "$BASE/")
assert_eq "$CODE" 200 "после restart отвечает"
sh "$ROOT/opt/etc/init.d/S85xray-panel" status >/dev/null 2>&1
assert_eq "$?" 0 "status: работает"
sh "$ROOT/opt/etc/init.d/S85xray-panel" stop >/dev/null 2>&1
check "веб-сервер остановлен" sh -c "! kill -0 $NEW_PID 2>/dev/null"
GUARD_PID=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
check "PID-файлы убраны" test -z "$GUARD_PID" -a ! -e "$ROOT/var/run/xray-panel-httpd.pid"
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS -o /dev/null -w '%{http_code}' "$BASE/")
assert_eq "$CODE" 000 "порт закрыт"
check "Xray продолжает работать без панели" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"

###########################################################################
section "Удаление"
sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --yes >"$SB/uninstall.log" 2>&1
assert_eq "$?" 0 "uninstall.sh"
check "файлы панели удалены" test ! -e "$ROOT/opt/share/xray-panel"
check "настройки удалены" test ! -e "$ROOT/opt/etc/xray-panel"
check "автозапуск удалён" test ! -e "$ROOT/opt/etc/init.d/S85xray-panel"
check "конфиг Xray не тронут" test -f "$SB/opt/etc/xray/config.json"

finish
