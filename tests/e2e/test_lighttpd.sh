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

section "Установщик ставит только недостающие пакеты"
# opkg install для уже стоящего пакета может его обновить — при обновлении
# панели установщик opkg не трогает, если всё на месте.
PKG_STATUS=$ROOT/opt/lib/opkg/status
mkdir -p "$ROOT/opt/lib/opkg"
[ -f "$PKG_STATUS" ] && cp "$PKG_STATUS" "$SB/status.saved"
PANEL_PKGS="lighttpd lighttpd-mod-cgi lighttpd-mod-auth lighttpd-mod-authn_file lighttpd-mod-setenv lua5.4 flock curl"
pkg_status() {
    : >"$PKG_STATUS"
    for _p in "$@"; do
        printf 'Package: %s\nVersion: 1.0-1\nStatus: install user installed\n\n' "$_p" >>"$PKG_STATUS"
    done
}
# shellcheck disable=SC2086
pkg_status $PANEL_PKGS
: >"$SB/ctl/opkg.calls"
(cd "$REPO" && PATH="$SB/opt/bin:$PATH" sh install.sh --root "$ROOT" --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/install-pkg1.log" 2>&1
assert_eq "$?" 0 "обновление, когда все пакеты уже стоят"
assert_contains "$(cat "$SB/install-pkg1.log")" "Нужные пакеты уже установлены" "установщик так и пишет"
assert_eq "$(cat "$SB/ctl/opkg.calls")" "" "opkg не вызывался: ни update, ни install"
# shellcheck disable=SC2046,SC2086
pkg_status $(printf '%s\n' $PANEL_PKGS | grep -vx curl)
: >"$SB/ctl/opkg.calls"
(cd "$REPO" && PATH="$SB/opt/bin:$PATH" sh install.sh --root "$ROOT" --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/install-pkg2.log" 2>&1
assert_eq "$?" 0 "обновление, когда не хватает curl"
assert_eq "$(cat "$SB/ctl/opkg.calls")" "update
install curl" "opkg ставит только curl"
assert_eq "$(cat "$ROOT/opt/etc/xray-panel/.installed-packages" 2>/dev/null)" "curl" \
    "в списке «поставлено установщиком» — только curl"

section "Установщик: libcurl старее curl"
# На таком роутере curl работает по SSH, но не запускается при загрузке:
# KeeneticOS запускает сервисы с LD_BIND_NOW=1.
mkdir -p "$ROOT/opt/bin"
install_mock curl "$ROOT/opt/bin/curl"
# shellcheck disable=SC2086
pkg_status $PANEL_PKGS
libcurl_install() {
    _log=$1
    shift
    : >"$SB/ctl/opkg.calls"
    (cd "$REPO" && PATH="$SB/opt/bin:$PATH" sh install.sh --root "$ROOT" --no-start --yes "$@" \
        --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/$_log" 2>&1
}
touch "$SB/ctl/curl_old_lib"
libcurl_install install-curl1.log
assert_eq "$?" 0 "установка при несовпадении библиотек"
assert_eq "$(cat "$SB/ctl/opkg.calls")" "update
upgrade libcurl" "обновлена только libcurl"
assert_contains "$(cat "$SB/install-curl1.log")" "Библиотека libcurl не подходит" "установщик объясняет, что делает"
assert_not_contains "$(cat "$SB/install-curl1.log")" "ВНИМАНИЕ: curl" "и помогло — предупреждения нет"
touch "$SB/ctl/curl_old_lib" "$SB/ctl/libcurl_stuck"
libcurl_install install-curl2.log
assert_eq "$?" 0 "обновление библиотек не помогло — установка всё равно завершается"
assert_eq "$(cat "$SB/ctl/opkg.calls")" "update
upgrade libcurl
upgrade libnghttp2" "пробовал обе библиотеки curl и ничего больше"
assert_contains "$(cat "$SB/install-curl2.log")" "ВНИМАНИЕ: curl не запускается" "предупреждение с командой"
libcurl_install install-curl3.log --skip-packages
assert_eq "$(cat "$SB/ctl/opkg.calls")" "" "--skip-packages: opkg не вызывается"
assert_contains "$(cat "$SB/install-curl3.log")" "ВНИМАНИЕ: curl не запускается" "но предупреждение есть"
rm -f "$SB/ctl/curl_old_lib" "$SB/ctl/libcurl_stuck" "$ROOT/opt/bin/curl"
# Как было: следующие разделы списка пакетов не ждут.
rm -f "$ROOT/opt/etc/xray-panel/.installed-packages" "$PKG_STATUS"
[ -f "$SB/status.saved" ] && mv "$SB/status.saved" "$PKG_STATUS"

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
# Как при загрузке роутера: KeeneticOS запускает сервисы с LD_BIND_NOW=1.
LD_BIND_NOW=1 sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >/dev/null 2>&1
HTTPD_PID=$(cat "$ROOT/var/run/xray-panel-httpd.pid" 2>/dev/null)
GUARD_PID=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
check "после запуска с LD_BIND_NOW=1 оба процесса работают" sh -c "kill -0 '$HTTPD_PID' && kill -0 '$GUARD_PID'"
assert_not_contains "$(tr '\000' '\n' <"/proc/$GUARD_PID/environ" 2>/dev/null)" "LD_BIND_NOW" "сторожу LD_BIND_NOW не передаётся"
assert_not_contains "$(tr '\000' '\n' <"/proc/$HTTPD_PID/environ" 2>/dev/null)" "LD_BIND_NOW" "и веб-серверу тоже"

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
for f in manifest.webmanifest manifest.en.webmanifest icon.svg icon-180.png icon-192.png icon-512.png; do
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
section "Сторож: все проверки выключены — без фонового процесса"
OLD_GUARD=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
echo "LOG_GUARD_INTERVAL=0" >>"$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >"$SB/s85-logonly.log" 2>&1
GUARD_PID=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
check "без проверки журнала сторож нужен для Xray — работает" kill -0 "$GUARD_PID"
echo "WATCHDOG_INTERVAL=0" >>"$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >"$SB/s85-nowd.log" 2>&1
check "без сторожа Xray процесс нужен для проверки туннеля (подписка)" kill -0 "$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)"
echo "FAILOVER_INTERVAL=0" >>"$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >"$SB/s85-noup.log" 2>&1
check "и без неё — для связи роутера с облаком" kill -0 "$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)"
echo "UPLINK_INTERVAL=0" >>"$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >"$SB/s85-noguard.log" 2>&1
assert_contains "$(cat "$SB/s85-noguard.log")" "сторож отключён" "restart: сторож отключён"
check "прежний сторож остановлен" sh -c "[ -n '$OLD_GUARD' ] && ! kill -0 '$OLD_GUARD' 2>/dev/null && ! kill -0 '$GUARD_PID' 2>/dev/null"
check "PID-файла сторожа нет" test ! -e "$ROOT/var/run/xray-panel-logguard.pid"
assert_contains "$(sh "$ROOT/opt/etc/init.d/S85xray-panel" status 2>&1)" "отключён (LOG_GUARD_INTERVAL=0, WATCHDOG_INTERVAL=0, FAILOVER_INTERVAL=0, UPLINK_INTERVAL=0)" "status: сторож отключён"
write_panel_conf "$ROOT/opt/share/xray-panel" "PANEL_HOST=127.0.0.1
PANEL_PORT=$PORT"
chmod 600 "$PCONF"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >/dev/null 2>&1
GUARD_PID=$(cat "$ROOT/var/run/xray-panel-logguard.pid" 2>/dev/null)
check "без настройки сторож снова работает" kill -0 "$GUARD_PID"
HTTPD_PID=$(cat "$ROOT/var/run/xray-panel-httpd.pid" 2>/dev/null)

###########################################################################
section "Перезапуск и остановка"
# Связь роутера идёт через VPN: правило и маршруты (мок ip — вместо настоящего).
sed -i "s|^PATH=/opt/sbin|PATH=$SB/bin:/opt/sbin|" "$ROOT/opt/etc/init.d/S85xray-panel"
: >"$SB/ctl/ip.rule"
echo 95.213.200.1 >"$SB/ctl/ip.routes"
# И адреса VPN-серверов — в /etc/hosts (в песочнице он свой).
assert_eq "$(grep '^HOSTS_FILE=' "$ROOT/opt/etc/init.d/S85xray-panel")" "HOSTS_FILE=\"$ROOT/etc/hosts\"" "S85: свой /etc/hosts"
mkdir -p "$ROOT/etc"
printf '127.0.0.1 localhost\n45.10.20.30 vpn.example.org # xray-panel\n10.0.0.5 nas\n' >"$ROOT/etc/hosts"
sh "$ROOT/opt/etc/init.d/S85xray-panel" restart >/dev/null 2>&1
sh "$ROOT/opt/etc/init.d/S85xray-panel" stop update >/dev/null 2>&1
sh "$ROOT/opt/etc/init.d/S85xray-panel" start >/dev/null 2>&1
check "restart и обновление не рвут связь роутера, которая идёт через VPN" test -e "$SB/ctl/ip.rule" -a -s "$SB/ctl/ip.routes"
assert_contains "$(cat "$ROOT/etc/hosts")" "45.10.20.30 vpn.example.org" "и адреса VPN-серверов остаются"
NEW_PID=$(cat "$ROOT/var/run/xray-panel-httpd.pid" 2>/dev/null)
check "после restart новый процесс" test -n "$NEW_PID" -a "$NEW_PID" != "$HTTPD_PID"
# shellcheck disable=SC2086
CODE=$(curl $CURL_OPTS --digest -u "admin:$PASS" -o /dev/null -w '%{http_code}' "$BASE/")
assert_eq "$CODE" 200 "после restart отвечает"
sh "$ROOT/opt/etc/init.d/S85xray-panel" status >/dev/null 2>&1
assert_eq "$?" 0 "status: работает"
sh "$ROOT/opt/etc/init.d/S85xray-panel" stop >/dev/null 2>&1
check "веб-сервер остановлен" sh -c "! kill -0 $NEW_PID 2>/dev/null"
check "stop возвращает прямой путь: присматривать за ним некому" test ! -e "$SB/ctl/ip.rule" -a ! -s "$SB/ctl/ip.routes"
assert_eq "$(cat "$ROOT/etc/hosts")" "127.0.0.1 localhost
10.0.0.5 nas" "и убирает из hosts только свои строки"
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
check "ядро Xray не тронуто" test -x "$SB/opt/sbin/xray"

# Поставить панель в песочницу заново (панель управляет моками).
reinstall_panel() {
    printf '%s\n' "${1:-$PASS}" | sh "$REPO/install.sh" --root "$ROOT" --skip-packages --no-start --yes \
        --host 127.0.0.1 --port "$PORT" --user admin --password-stdin \
        --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD" >"$SB/reinstall.log" 2>&1 || return 1
    write_panel_conf "$ROOT/opt/share/xray-panel" "PANEL_HOST=127.0.0.1
PANEL_PORT=$PORT"
    chmod 600 "$PCONF"
}

# Вернуть Xray в песочницу: пакет xray-core, конфиг, мок S24xray (не панели).
restore_xray() {
    "$SB/opt/bin/opkg" install xray-core >/dev/null 2>&1
    mkdir -p "$SB/opt/etc/xray"
    "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_OLD" >"$SB/opt/etc/xray/config.json"
    install_mock S24xray "$SB/opt/etc/init.d/S24xray"
    xray_start
}

add_pkg() {
    printf 'Package: %s\nVersion: 1.0-1\nStatus: install user installed\n\n' "$1" >>"$SB/opt/lib/opkg/status"
}

###########################################################################
section "Полное удаление: uninstall.sh --all (скрипт запуска создала панель)"
check "панель поставлена заново" reinstall_panel
assert_contains "$(cat "$SB/opt/etc/init.d/S24xray")" "Создан панелью keenetic-entware-xray-panel" \
    "S24xray из шаблона панели (с пометкой)"
cp "$SB/opt/etc/xray/config.json" "$SB/opt/etc/xray/config.json.bak"
cp "$SB/opt/etc/xray/config.json" "$SB/opt/etc/xray/config.json.failed"
: >"$SB/opt/sbin/xray.bak"
printf 'lighttpd\nlua5.4\nbad;name\n' >"$ROOT/opt/etc/xray-panel/.installed-packages"
add_pkg lighttpd
add_pkg lua5.4
add_pkg curl
xray_start
XPID=$(xray_pid)
check "Xray работает до удаления" kill -0 "$XPID"
: >"$SB/ctl/opkg.calls"
sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --all --yes >"$SB/uninstall-all.log" 2>&1
assert_eq "$?" 0 "uninstall.sh --all"
check "Xray остановлен" sh -c "! kill -0 '$XPID' 2>/dev/null"
check "пакет xray-core удалён" sh -c "! grep -qx 'Package: xray-core' '$SB/opt/lib/opkg/status'"
check "бинарник Xray удалён" test ! -e "$SB/opt/sbin/xray"
check "резервная копия ядра удалена" test ! -e "$SB/opt/sbin/xray.bak"
check "S24xray панели удалён" test ! -e "$SB/opt/etc/init.d/S24xray"
check "конфиг и его копии удалены" test ! -e "$SB/opt/etc/xray/config.json" -a ! -e "$SB/opt/etc/xray/config.json.bak" -a ! -e "$SB/opt/etc/xray/config.json.failed"
check "пустой каталог конфигов удалён" test ! -e "$SB/opt/etc/xray"
check "PID-файл Xray удалён" test ! -e "$SB/var/run/opt-xray.pid"
check "пакеты, поставленные установщиком, удалены" \
    sh -c "! grep -qx 'Package: lighttpd' '$SB/opt/lib/opkg/status' && ! grep -qx 'Package: lua5.4' '$SB/opt/lib/opkg/status'"
check "чужой пакет curl остался" grep -qx 'Package: curl' "$SB/opt/lib/opkg/status"
assert_contains "$(cat "$SB/ctl/opkg.calls")" "--autoremove remove lua5.4" "пакеты удаляются с --autoremove"
assert_not_contains "$(cat "$SB/ctl/opkg.calls")" "bad;name" "имя пакета с недопустимыми символами пропущено"
assert_contains "$(cat "$SB/uninstall-all.log")" "осталось подключение Proxy0" "напоминание про Proxy0"
assert_contains "$(cat "$SB/uninstall-all.log")" "панель и Xray удалены" "итог"
check "файлы и настройки панели удалены" test ! -e "$ROOT/opt/share/xray-panel" -a ! -e "$ROOT/opt/etc/xray-panel"

section "uninstall.sh --all: чужой скрипт запуска и --keep-xray-config"
restore_xray
check "панель поставлена заново" reinstall_panel
XPID=$(xray_pid)
sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --all --keep-xray-config --yes >"$SB/uninstall-all2.log" 2>&1
assert_eq "$?" 0 "uninstall.sh --all --keep-xray-config"
check "Xray остановлен" sh -c "! kill -0 '$XPID' 2>/dev/null"
check "пакет xray-core удалён" test ! -e "$SB/opt/sbin/xray"
check "чужой S24xray оставлен" test -f "$SB/opt/etc/init.d/S24xray"
assert_contains "$(cat "$SB/uninstall-all2.log")" "создан не панелью" "объяснение, почему скрипт оставлен"
check "конфиг Xray сохранён" test -f "$SB/opt/etc/xray/config.json"

section "uninstall.sh --all: opkg занят — понятная ошибка, остальное удаляется"
restore_xray
check "панель поставлена заново" reinstall_panel
touch "$SB/ctl/remove_fail"
sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --all --yes >"$SB/uninstall-all3.log" 2>&1
assert_eq "$?" 0 "uninstall.sh --all при занятом opkg"
rm -f "$SB/ctl/remove_fail"
assert_contains "$(cat "$SB/uninstall-all3.log")" "Не удалось удалить пакеты: xray-core" "называет неудалённый пакет"
assert_contains "$(cat "$SB/uninstall-all3.log")" "opkg remove xray-core" "подсказывает команду"
check "конфиг всё равно удалён" test ! -e "$SB/opt/etc/xray/config.json"
check "панель всё равно удалена" test ! -e "$ROOT/opt/share/xray-panel"
"$SB/opt/bin/opkg" remove xray-core >/dev/null 2>&1

###########################################################################
section "Чистая переустановка: install.sh --clean"
restore_xray
add_pkg xray
add_pkg lighttpd
check "панель поставлена заново" reinstall_panel
echo "lighttpd" >"$ROOT/opt/etc/xray-panel/.installed-packages"
(cd "$REPO" && sh install.sh --root "$ROOT" --clean --skip-packages --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD" </dev/null) >"$SB/clean-nopass.log" 2>&1
assert_eq "$?" 1 "--clean без пароля и терминала — отказ"
assert_contains "$(cat "$SB/clean-nopass.log")" "нужен пароль" "причина отказа"
check "…и ничего не удалено" test -f "$ROOT/opt/share/xray-panel/lib/app.lua" -a -f "$SB/opt/etc/xray/config.json"
(cd "$REPO" && sh install.sh --root "$ROOT" --keep-xray-config --skip-packages --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD" </dev/null) >"$SB/clean-keep.log" 2>&1
assert_eq "$?" 1 "--keep-xray-config без --clean — ошибка"

# Системный автозапуск lighttpd отключила прежняя установка — пометка должна пережить --clean.
printf '#!/bin/sh\n' >"$ROOT/opt/etc/init.d/S80lighttpd"
: >"$ROOT/opt/etc/xray-panel/.s80lighttpd-disabled"
XPID=$(xray_pid)
NEWPASS=clean-pass-2
printf '%s\n' "$NEWPASS" | (cd "$REPO" && sh install.sh --root "$ROOT" --clean --skip-packages --no-start --yes \
    --password-stdin --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD") >"$SB/clean.log" 2>&1
assert_eq "$?" 0 "install.sh --clean"
assert_contains "$(cat "$SB/clean.log")" "Удаляю панель и Xray" "сначала удаление"
assert_contains "$(cat "$SB/clean.log")" "Ставлю заново" "затем установка"
check "Xray остановлен" sh -c "! kill -0 '$XPID' 2>/dev/null"
check "мета-пакет xray удалён" sh -c "! grep -qx 'Package: xray' '$SB/opt/lib/opkg/status'"
check "…вместе со своим S24xray" test ! -e "$SB/opt/etc/init.d/S24xray"
check "ядро удалено" test ! -e "$SB/opt/sbin/xray"
check "конфиг Xray удалён" test ! -e "$SB/opt/etc/xray/config.json"
check "панель поставлена" test -f "$ROOT/opt/share/xray-panel/lib/app.lua" -a -x "$ROOT/opt/etc/init.d/S85xray-panel"
assert_eq "$(cut -d: -f3 "$ROOT/opt/etc/xray-panel/htdigest")" \
    "$(printf 'admin:xray-panel:%s' "$NEWPASS" | md5sum | cut -d' ' -f1)" "новый пароль"
assert_contains "$(cat "$ROOT/opt/etc/xray-panel/panel.conf")" "PANEL_PORT=$PORT" "порт прежней установки сохранён"
assert_eq "$(cat "$ROOT/opt/etc/xray-panel/.installed-packages")" "lighttpd" "список пакетов панели пережил переустановку"
check "lighttpd при --clean не удалялся" grep -qx 'Package: lighttpd' "$SB/opt/lib/opkg/status"
check "пометка об отключённом автозапуске lighttpd пережила переустановку" \
    test -f "$ROOT/opt/etc/xray-panel/.s80lighttpd-disabled"
rm -f "$ROOT/opt/etc/init.d/S80lighttpd"

###########################################################################
section "Английский язык: install.sh --lang en"
OUT=$(sh "$REPO/install.sh" --lang en --help 2>&1)
assert_contains "$OUT" "Usage: sh install.sh [options]" "справка установщика — по-английски"
OUT=$(sh "$REPO/install.sh" --lang en --bogus 2>&1)
assert_contains "$OUT" "ERROR: unknown option: --bogus" "ошибка разбора параметров — по-английски"
OUT=$(sh "$REPO/install.sh" --lang de 2>&1)
assert_contains "$OUT" "--lang: укажите ru или en" "неверный --lang — отказ"
sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --yes --lang en >"$SB/uninstall-en.log" 2>&1
assert_eq "$?" 0 "uninstall.sh --lang en"
assert_contains "$(cat "$SB/uninstall-en.log")" "== Removing the panel" "удаление — по-английски"
printf '%s\n' "$PASS" | sh "$REPO/install.sh" --root "$ROOT" --skip-packages --no-start --yes --lang en \
    --host 127.0.0.1 --port "$PORT" --user admin --password-stdin \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD" >"$SB/install-en.log" 2>&1
assert_eq "$?" 0 "install.sh --lang en"
assert_eq "$(cat "$ROOT/opt/etc/xray-panel/lang" 2>/dev/null)" en "выбор языка записан (его читает и панель)"
assert_eq "$(file_mode "$ROOT/opt/etc/xray-panel/lang")" "-rw-------" "файл языка — 600, как остальные настройки"
assert_contains "$(head -n 1 "$ROOT/opt/etc/xray-panel/panel.conf")" "xray-panel settings" "panel.conf — из английского образца"
assert_contains "$(cat "$SB/install-en.log")" "Done! Panel: http://127.0.0.1:$PORT/" "итог установки — по-английски"
assert_not_contains "$(cat "$SB/install-en.log")" "Готово" "русского итога нет"
(cd "$REPO" && sh install.sh --root "$ROOT" --skip-packages --no-start --yes \
    --lua-bin "$(command -v lua5.4)" --lighttpd-bin "$LIGHTTPD" </dev/null) >"$SB/install-en2.log" 2>&1
assert_eq "$?" 0 "повторная установка без --lang"
assert_eq "$(cat "$ROOT/opt/etc/xray-panel/lang" 2>/dev/null)" en "прежний выбор языка сохранён"
assert_contains "$(cat "$SB/install-en2.log")" "Done! Panel:" "…и установщик говорит по-английски"
assert_contains "$(sh "$ROOT/opt/etc/init.d/S85xray-panel" status 2>&1)" "xray-panel: the web server is stopped" \
    "S85xray-panel — на языке панели"
OUT=$(printf 'short\n' | sh "$ROOT/opt/share/xray-panel/scripts/set-password.sh" \
    --conf "$ROOT/opt/etc/xray-panel/panel.conf" --password-stdin 2>&1)
assert_contains "$OUT" "the password is shorter than 8 characters" "set-password — на языке панели"
# Справка и ошибки в параметрах выводятся до их разбора — и всё равно на языке панели.
assert_contains "$(sh "$REPO/install.sh" --root "$ROOT" --help 2>&1)" "Usage: sh install.sh [options]" \
    "справка установщика без --lang — на языке прежней установки"
assert_contains "$(sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --help 2>&1)" \
    "Usage: sh uninstall.sh [options]" "справка удаления — на языке панели"
assert_contains "$(sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --bogus 2>&1)" \
    "unknown option: --bogus" "ошибка в параметрах удаления — на языке панели"
assert_contains "$(sh "$ROOT/opt/share/xray-panel/scripts/set-password.sh" \
    --conf "$ROOT/opt/etc/xray-panel/panel.conf" --help 2>&1)" "Usage: set-password.sh" "справка set-password — на языке панели"
assert_contains "$(sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --lang ru --help 2>&1)" \
    "Использование: sh uninstall.sh" "--lang ru важнее языка панели"
sh "$ROOT/opt/share/xray-panel/uninstall.sh" --root "$ROOT" --yes >"$SB/uninstall-en2.log" 2>&1
assert_eq "$?" 0 "uninstall.sh без --lang"
assert_contains "$(cat "$SB/uninstall-en2.log")" "Done: xray-panel is removed." "удаление — на языке панели"
check "файл языка удалён вместе с настройками" test ! -e "$ROOT/opt/etc/xray-panel/lang"

finish
