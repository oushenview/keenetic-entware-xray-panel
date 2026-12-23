#!/bin/sh
# E2E: обновление панели и её пакетов. Панель ставится install.sh в песочницу и
# работает под настоящим lighttpd; «сайт выпусков» — второй lighttpd на 127.0.0.1.
# Скрипты, как на роутере, выполняет BusyBox — через копию /bin/sh из KeeneticOS
# (tests/mocks/ndm-sh).
#
#   sh tests/e2e/test_update.sh panel     — кнопки, scripts/update.sh, плохие выпуски
#   sh tests/e2e/test_update.sh power     — обрыв посреди обновления, install.sh вручную
#   sh tests/e2e/test_update.sh packages  — пакеты: обновление, возврат, обрыв

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

PART=${1:-panel}
LIGHTTPD=$(command -v lighttpd || echo /usr/sbin/lighttpd)
[ -x "$LIGHTTPD" ] || { say "lighttpd не найден — e2e-тест пропущен"; exit 77; }
command -v curl >/dev/null || { say "curl не найден — e2e-тест пропущен"; exit 77; }

setup_sandbox busybox
PASS=e2e-update-pass1
SHARE=$SB/opt/share/xray-panel
CONF_DIR=$SB/opt/etc/xray-panel
S85=$SB/opt/etc/init.d/S85xray-panel
VER=$(head -n 1 "$REPO/VERSION")

# Выполнить скрипт так, как в сеансе SSH на роутере; запустить панель так, как при его
# включении: KeeneticOS запускает сервисы с LD_BIND_NOW=1.
ssh_sh() { PATH=$TEST_PATH "$SB/opt/bin/sh" "$@"; }
boot() { env -i LD_BIND_NOW=1 "$SB/bin/ndm-sh" "$S85" start >"$SB/boot.log" 2>&1; }

cleanup_e2e() {
    [ -f "$S85" ] && ssh_sh "$S85" stop >/dev/null 2>&1
    [ -f "$SB/site.pid" ] && kill "$(cat "$SB/site.pid")" 2>/dev/null
    teardown
}
trap cleanup_e2e EXIT
trap 'exit 130' INT TERM

free_port() {
    _fp=$1
    while grep -qi ":$(printf '%04X' "$_fp") " /proc/net/tcp 2>/dev/null; do _fp=$((_fp + 1)); done
    echo "$_fp"
}
# Части идут одновременно — у каждой свои порты.
case $PART in panel) _base=18200 ;; power) _base=18300 ;; packages) _base=18400 ;; *) exit 64 ;; esac
PORT=$(free_port "$_base")
SITE_PORT=$(free_port $((_base + 50)))
BASE=http://127.0.0.1:$PORT

# Программы панели — настоящие, но лежат в песочнице: их файлы «обновляет» мок opkg.
cp "$LIGHTTPD" "$SB/opt/sbin/lighttpd"
cp "$(command -v "$LUA")" "$SB/opt/bin/lua5.4"
cp "$FLOCK" "$SB/opt/bin/flock"
for _p in lighttpd lighttpd-mod-cgi lighttpd-mod-auth lighttpd-mod-authn_file lighttpd-mod-setenv lua5.4 flock curl; do
    printf 'Package: %s\nVersion: 1.0-1\nDepends: libc\nStatus: install user installed\n\n' "$_p" >>"$SB/opt/lib/opkg/status"
done

write_panel_conf "$SHARE" "PANEL_HOST=127.0.0.1
PANEL_PORT=$PORT
FLOCK_BIN=$SB/opt/bin/flock
LUA_BIN=$SB/opt/bin/lua5.4
UPDATE_URL=http://127.0.0.1:$SITE_PORT/latest"
chmod 600 "$PCONF"

install_panel() {
    # install_panel ЖУРНАЛ КАТАЛОГ_ИСХОДНИКОВ [параметры]
    _il=$1
    _is=$2
    shift 2
    ssh_sh "$_is/install.sh" --root "$SB" --yes "$@" </dev/null >"$SB/$_il" 2>&1
}

api() {
    # api METHOD PATH [BODY]
    if [ "$1" = POST ]; then
        curl -s --max-time 20 --digest -u "admin:$PASS" -o "$SB/resp.json" -w '%{http_code}' -X POST \
            -H 'Content-Type: application/json' -H 'X-Requested-With: xray-panel' \
            --data-binary "${3:-{\}}" "$BASE/cgi-bin/api.lua$2"
    else
        curl -s --max-time 20 --digest -u "admin:$PASS" -o "$SB/resp.json" -w '%{http_code}' "$BASE/cgi-bin/api.lua$2"
    fi
}

# Запустить задачу кнопкой и дождаться итога. Итог — в JOB_STATUS, сообщение — JOB_MSG.
# Пока меняются файлы, веб-сервер не отвечает — это нормально.
run_job() {
    _code=$(api POST "$1")
    if [ "$_code" != 200 ]; then
        JOB_STATUS="HTTP $_code"
        JOB_MSG=$(resp)
        return 1
    fi
    follow_job
}
follow_job() {
    _i=0
    while [ "$_i" -lt 300 ]; do
        JOB_STATUS=$(json_field "$SB/tmp/xray-panel-job.json" status 2>/dev/null)
        case $JOB_STATUS in ok | failed | rolled_back | critical | interrupted) wait_lock_free && break ;; esac
        sleep 0.2
        _i=$((_i + 1))
    done
    JOB_MSG=$(json_field "$SB/tmp/xray-panel-job.json" message)
}
job_log() { cat "$SB/tmp/xray-panel-job.log"; }

panel_version() {
    api GET /status >/dev/null
    jget data.panel.version
}
httpd_pid() { cat "$SB/var/run/xray-panel-httpd.pid" 2>/dev/null; }
pid_works() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }

# Панель работает, это версия $1, и от обновления ничего не осталось.
expect_panel() {
    assert_eq "$(panel_version)" "$1" "панель отвечает: версия $1"
    check "отметки обновления нет" test ! -e "$CONF_DIR/.update" -a ! -e "$CONF_DIR/.packages" -a ! -e "$SB/var/run/xray-panel-update.pid"
    assert_eq "$(ls -d "$SHARE".new.* "$SHARE.prev" "$SHARE.failed" "$SHARE/.saved" "$CONF_DIR"/*.new "$SB"/tmp/xray-panel-unpack.* \
        "$SB"/tmp/xray-panel-archive.* "$SB"/tmp/xray-panel-S85.* "$SB"/tmp/xray-panel-self.* 2>/dev/null)" "" "временных файлов нет"
    check "веб-сервер и сторож работают" sh -c "kill -0 '$(httpd_pid)' && kill -0 '$(cat "$SB/var/run/xray-panel-logguard.pid" 2>/dev/null)'"
    check "блокировка свободна (её не унаследовали веб-сервер и сторож)" wait_lock_free
}

# Исходники версии $1 — в SRC_NEW (копия репозитория с другим номером).
make_source() {
    SRC_NEW=$SB/src/keenetic-entware-xray-panel-$1
    rm -rf "$SRC_NEW"
    mkdir -p "$SRC_NEW"
    (cd "$REPO" && cp -R bin etc lib scripts www install.sh uninstall.sh "$SRC_NEW/")
    echo "$1" >"$SRC_NEW/VERSION"
}
# Опубликовать SRC_NEW как последний выпуск.
publish() {
    _pv=$(cat "$SRC_NEW/VERSION")
    mkdir -p "$SB/site/latest"
    rm -f "$SB"/site/latest/*
    _pa=$SB/site/latest/xray-panel-$_pv.tar.gz
    tar -C "$SB/src" -cf - "${SRC_NEW##*/}" | gzip -n >"$_pa"
    {
        echo "version=$_pv"
        echo "date=2027-01-20"
        echo "file=${_pa##*/}"
        echo "size=$(wc -c <"$_pa" | tr -d ' ')"
        echo "sha256=$(sha256sum "$_pa" | cut -d' ' -f1)"
        echo "ru=Первое новшество"
        echo "ru=Второе <b>новшество</b>"
        echo "en=The first novelty"
        echo "future_key=панель про такое ещё не знает"
    } >"$SB/site/latest/update.txt"
}

mkdir -p "$SB/site"
cat >"$SB/site.conf" <<EOT
server.document-root = "$SB/site"
server.bind = "127.0.0.1"
server.port = $SITE_PORT
server.pid-file = "$SB/site.pid"
server.stat-cache-engine = "disable" # файлы выпуска меняются чаще раза в секунду
EOT
"$LIGHTTPD" -f "$SB/site.conf"
xray_start

section "Установка"
printf '%s\n' "$PASS" | ssh_sh "$REPO/install.sh" --root "$SB" --yes --password-stdin --user admin \
    --lua-bin "$SB/opt/bin/lua5.4" --lighttpd-bin "$SB/opt/sbin/lighttpd" >"$SB/install.log" 2>&1
assert_eq "$?" 0 "install.sh — первая установка"
expect_panel "$VER"
check "прежней версии нет" test ! -e "$SHARE.old"
CONF_MD5=$(md5sum <"$PCONF")
HT_MD5=$(md5sum <"$CONF_DIR/htdigest")

###########################################################################
if [ "$PART" = panel ]; then
###########################################################################
section "Выпусков ещё нет (404)"
run_job /updates/check
assert_eq "$JOB_STATUS" ok "проверка обновлений"
assert_contains "$JOB_MSG" "опубликованных выпусков пока нет" "про панель — понятно"
assert_contains "$JOB_MSG" "Установлена последняя версия xray-core" "про ядро"
assert_contains "$JOB_MSG" "Пакеты панели: новых версий нет" "про пакеты"
api GET /updates >/dev/null
expect_json data.panel.version "$VER"
expect_json data.panel.check.none true "GET /updates: выпусков нет"
expect_json data.packages.list "[]" "GET /updates: пакеты обновлять не нужно"
run_job /panel/upgrade
assert_eq "$JOB_STATUS" ok "«Обновить» без выпусков — не ошибка"
assert_contains "$JOB_MSG" "обновлять нечего" "…и так и пишет"

section "Новая версия: проверка"
make_source 9.9.1
publish
echo "lua5.4 1.0-1 1.1-1" >"$SB/ctl/upgradable"
run_job /updates/check
assert_eq "$JOB_STATUS" ok "проверка обновлений"
assert_contains "$JOB_MSG" "вышла версия 9.9.1 (установлена $VER)" "сообщение о новой версии"
assert_contains "$JOB_MSG" "можно обновить 1 (lua5.4)" "и о пакетах"
api GET /updates >/dev/null
expect_json data.panel.check.available 9.9.1
expect_json data.panel.check.date 2027-01-20
expect_json data.panel.check.notes.2 "Второе <b>новшество</b>" "что нового (текст, не HTML)"
expect_json data.packages.list.1.new 1.1-1
api GET /status >/dev/null
expect_json data.panel.update 9.9.1 "«Статус» знает о новой версии"
rm -f "$SB/ctl/upgradable"

section "Испорченный архив"
echo мусор >>"$SB/site/latest/xray-panel-9.9.1.tar.gz"
PID=$(httpd_pid)
run_job /panel/upgrade
assert_eq "$JOB_STATUS" failed "не та контрольная сумма — отказ"
assert_contains "$JOB_MSG" "повреждён" "причина"
assert_eq "$(httpd_pid)" "$PID" "панель не перезапускалась"
expect_panel "$VER"

section "Обновление кнопкой"
publish
echo 97 >"$SB/ctl/local_socks_rc" # через туннель сайт не открывается — напрямую
: >"$SB/ctl/curl.calls"
: >"$SB/ctl/sh.calls"
run_job /panel/upgrade
rm -f "$SB/ctl/local_socks_rc"
assert_eq "$JOB_STATUS" ok "задача выполнена"
check "связь роутера, которая идёт через VPN, на время обновления не снималась" \
    sh -c "grep -qx '.*S85xray-panel stop update' '$SB/ctl/sh.calls' && ! grep -qx '.*S85xray-panel \(stop\|restore\|swap\)' '$SB/ctl/sh.calls'"
assert_contains "$JOB_MSG" "панель обновлена до версии 9.9.1" "итог"
assert_contains "$(job_log)" "Через туннель не получилось" "сначала — через туннель"
assert_contains "$(job_log)" "напрямую, контрольная сумма совпала" "потом — напрямую"
expect_panel 9.9.1
assert_eq "$(md5sum <"$PCONF")" "$CONF_MD5" "panel.conf не изменился"
assert_eq "$(md5sum <"$CONF_DIR/htdigest")" "$HT_MD5" "пароль тот же"
assert_eq "$(cat "$SHARE.old/VERSION")" "$VER" "прежняя версия сохранена"
check "настроек (panel.conf) в ней нет" test ! -e "$SHARE.old/.saved/panel.conf"
check "Xray не перезапускался" pid_works "$(xray_pid)"
api GET /updates >/dev/null
expect_json data.panel.previous "$VER" "GET /updates: куда вернуться"
expect_json data.panel.check.available "<missing>" "обновлений больше нет"
run_job /panel/upgrade
assert_contains "$JOB_MSG" "Установлена последняя версия панели (9.9.1)" "повторно — нечего"

section "Вернуть прежнюю версию и снова новую"
run_job /panel/rollback
assert_eq "$JOB_STATUS" ok "возврат"
assert_contains "$JOB_MSG" "работает версия $VER" "итог"
expect_panel "$VER"
assert_eq "$(cat "$SHARE.old/VERSION")" 9.9.1 "9.9.1 осталась рядом"
ssh_sh "$SHARE/scripts/update.sh" --rollback >"$SB/cli.log" 2>&1
assert_eq "$?" 0 "то же по SSH: update.sh --rollback"
assert_contains "$(cat "$SB/cli.log")" "работает версия 9.9.1" "журнал — в терминале"
expect_panel 9.9.1

section "В прежней версии ещё нет кнопок обновления (как в 1.4.1)"
api GET /updates >/dev/null
expect_json data.panel.back_by_ssh "<missing>" "у $VER кнопки есть"
mv "$SHARE.old/bin/job-update.sh" "$SB/job-update.saved"
api GET /updates >/dev/null
BACK=$(jget data.panel.back_by_ssh)
assert_eq "$BACK" "sh $SHARE.old/.saved/S85xray-panel swap" "GET /updates: команда для обратного пути"
run_job /panel/rollback
assert_eq "$JOB_STATUS" ok "возврат"
assert_contains "$JOB_MSG" "можно по SSH: $BACK" "и она же — в итоге"
expect_panel "$VER"
ssh_sh "$SHARE.old/.saved/S85xray-panel" swap >"$SB/cli.log" 2>&1
assert_eq "$?" 0 "команда выполнена"
expect_panel 9.9.1
api GET /updates >/dev/null
expect_json data.panel.previous "$VER" "к $VER снова можно вернуться кнопкой"
mv "$SB/job-update.saved" "$SHARE.old/bin/job-update.sh"

section "Прежняя версия не запускается"
mv "$SHARE.old/lib/app.lua" "$SB/app.lua.saved"
echo 'error("поломка")' >"$SHARE.old/lib/app.lua"
PID=$(httpd_pid)
run_job /panel/rollback
assert_eq "$JOB_STATUS" failed "возврат отменён"
assert_eq "$(httpd_pid)" "$PID" "панель не перезапускалась"
expect_panel 9.9.1
# Проходит проверку без сети, но не отвечает из веб-сервера.
printf 'if os.getenv("REMOTE_ADDR") then error("поломка") end\n' | cat - "$SB/app.lua.saved" >"$SHARE.old/lib/app.lua"
run_job /panel/rollback
assert_eq "$JOB_STATUS" rolled_back "не отвечает — возвращена нынешняя"
expect_panel 9.9.1
mv "$SB/app.lua.saved" "$SHARE.old/lib/app.lua"

section "Плохие выпуски"
make_source 9.9.2
echo 'local x = = 1' >>"$SRC_NEW/lib/util.lua"
publish
PID=$(httpd_pid)
run_job /panel/upgrade
assert_eq "$JOB_STATUS" failed "ошибка в файле панели — не установлена"
assert_contains "$JOB_MSG" "скрипты новой версии не работают на этом роутере" "причина в итоге"
assert_contains "$(job_log)" "util.lua" "подробности в журнале"
assert_eq "$(httpd_pid)" "$PID" "панель не останавливалась"
assert_eq "$(cat "$SHARE.old/VERSION")" "$VER" "прежняя версия на месте"
expect_panel 9.9.1

make_source 9.9.3
sed 's/^server.modules = (/server.modules = ( "mod_nosuch",/' "$REPO/etc/lighttpd.conf.in" >"$SRC_NEW/etc/lighttpd.conf.in"
publish
run_job /panel/upgrade
assert_eq "$JOB_STATUS" failed "веб-сервер не принимает конфиг — не установлена"
assert_contains "$JOB_MSG" "lighttpd не принял конфиг" "причина"
assert_eq "$(httpd_pid)" "$PID" "панель не останавливалась"

make_source 9.9.4
printf 'if os.getenv("REMOTE_ADDR") then error("поломка") end\n' | cat - "$REPO/lib/app.lua" >"$SRC_NEW/lib/app.lua"
publish
run_job /panel/upgrade
assert_eq "$JOB_STATUS" rolled_back "не отвечает по сети — возвращена прежняя"
assert_contains "$JOB_MSG" "не отвечает на запросы. Возвращена прежняя (9.9.1)" "итог"
expect_panel 9.9.1
assert_eq "$(cat "$SHARE.old/VERSION")" "$VER" "и вернуться по-прежнему можно к $VER"
assert_eq "$(md5sum <"$PCONF")" "$CONF_MD5" "panel.conf тот же"

section "Установщик прервался посреди замены"
make_source 9.9.5
sed 's/^    STAGE=""$/    kill -9 $$/' "$REPO/install.sh" >"$SRC_NEW/install.sh"
check "место для обрыва нашлось" grep -q 'kill -9' "$SRC_NEW/install.sh"
publish
run_job /panel/upgrade
assert_eq "$JOB_STATUS" rolled_back "задача вернула прежнюю версию сама"
assert_contains "$JOB_MSG" "установщик прервался" "причина"
expect_panel 9.9.1

section "Из файла: scripts/update.sh --file"
sh "$REPO/tools/release.sh" "$SB/dist" >"$SB/release.log" 2>&1
assert_eq "$?" 0 "tools/release.sh собирает выпуск"
ssh_sh "$SHARE/scripts/update.sh" --file "$SB/dist/xray-panel-$VER.tar.gz" >"$SB/cli.log" 2>&1
assert_eq "$?" 0 "настоящий архив выпуска ставится"
expect_panel "$VER"
ssh_sh "$SHARE/scripts/update.sh" --file "$SB/dist/xray-panel-$VER.tar.gz" >"$SB/cli.log" 2>&1
assert_eq "$?" 0 "ещё раз та же версия"
assert_contains "$(cat "$SB/cli.log")" "версия $VER установлена заново" "итог"
assert_eq "$(cat "$SHARE.old/VERSION")" 9.9.1 "вернуться по-прежнему можно к 9.9.1"
expect_panel "$VER"
rm -rf "$SB/evil"
mkdir -p "$SB/evil/a"
echo 9.9.9 >"$SB/evil/a/VERSION"
echo "touch '$SB/tmp/evil.ran'" >"$SB/evil/a/install.sh"
ln -s /etc/passwd "$SB/evil/a/link"
tar -C "$SB/evil" -czf "$SB/link.tgz" a
rm "$SB/evil/a/link"
tar -C "$SB/evil" -czf "$SB/dots.tgz" --transform 's,^a/VERSION,a/../../VERSION,' a
echo "не архив" >"$SB/text.tgz"
for f in link dots text; do
    ssh_sh "$SHARE/scripts/update.sh" --file "$SB/$f.tgz" >"$SB/cli.log" 2>&1
    assert_eq "$?" 1 "$f.tgz — отказ"
    assert_contains "$(cat "$SB/cli.log")" "это не архив панели" "…с объяснением"
done
check "установщик из них не запускался" test ! -e "$SB/tmp/evil.ran"
expect_panel "$VER"
ssh_sh "$SHARE/scripts/update.sh" --file /nonexistent >"$SB/cli.log" 2>&1
assert_eq "$?" 1 "нет файла — отказ"
ssh_sh "$SHARE/scripts/update.sh" --check >"$SB/cli.log" 2>&1
assert_eq "$?" 0 "update.sh --check"
assert_contains "$(cat "$SB/cli.log")" "вышла версия 9.9.5" "…говорит о новой версии"

section "Проверка по расписанию (сторож)"
guard_check() {
    : >"$SB/ctl/curl.calls"
    ssh_sh "$SHARE/bin/log-guard.sh" --updates
    grep -c update.txt "$SB/ctl/curl.calls"
}
ssh_sh "$S85" stop >/dev/null 2>&1 # чтобы работающий сторож не проверил сам
rm -f "$SB/tmp/xray-panel-update.sched" "$SB/tmp/xray-panel-update.json"
JOB_BEFORE=$(cat "$SB/tmp/xray-panel-job.json")
echo "300.00 1.00" >"$SB/proc/uptime"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 0 "роутер только включён — рано"
echo "700.00 1.00" >"$SB/proc/uptime"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 1 "через 10 минут — проверка"
assert_contains "$(cat "$SB/tmp/xray-panel-update.json")" '"version":"9.9.5"' "новая версия замечена"
assert_eq "$(cat "$SB/tmp/xray-panel-job.json")" "$JOB_BEFORE" "журнал последней операции не тронут"
echo "80000.00 1.00" >"$SB/proc/uptime"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 0 "сутки не прошли — не проверяет"
echo "87200.00 1.00" >"$SB/proc/uptime"
mv "$SB/site/latest" "$SB/site/gone"
echo 7 >"$SB/ctl/local_direct_rc"
echo 7 >"$SB/ctl/local_socks_rc"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 2 "через сутки — снова (сайт не отвечает)"
assert_contains "$(cat "$SB/tmp/xray-panel-update.json")" '"version":"9.9.5"' "прошлый ответ не забыт"
echo "88000.00 1.00" >"$SB/proc/uptime"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 0 "повтор — не сразу"
echo "91000.00 1.00" >"$SB/proc/uptime"
rm -f "$SB/ctl/local_direct_rc" "$SB/ctl/local_socks_rc"
mv "$SB/site/gone" "$SB/site/latest"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 1 "через час после неудачи — ещё раз"
echo "UPDATE_CHECK_HOURS=0" >>"$PCONF"
echo "999000.00 1.00" >"$SB/proc/uptime"
assert_eq "$(XRAY_PANEL_CONF=$PCONF guard_check)" 0 "UPDATE_CHECK_HOURS=0 — не проверяет"

###########################################################################
elif [ "$PART" = power ]; then
###########################################################################
make_source 9.9.1

# Состояние каталогов, как если бы питание пропало на шаге $1 замены.
power_cut() {
    ssh_sh "$S85" stop >/dev/null 2>&1
    rm -rf "$SHARE.old" "$SHARE.prev" "$SHARE/.saved"
    cp -R "$REPO/etc" "$SHARE.prev" # более ранняя версия, к которой можно было вернуться
    echo 1.0.0 >"$SHARE.prev/VERSION"
    mkdir "$SHARE/.saved"
    cp -p "$PCONF" "$CONF_DIR/lighttpd.conf" "$S85" "$SHARE/.saved/"
    : >"$CONF_DIR/.update"
    [ "$1" -ge 2 ] && mv "$SHARE" "$SHARE.old"
    if [ "$1" -ge 3 ]; then
        cp -R "$SRC_NEW" "$SHARE"
        echo "испорчен" >"$CONF_DIR/lighttpd.conf"
        echo "PANEL_PORT=1" >"$PCONF"
    fi
    rm -f "$SB/var/run/"xray-panel-*.pid # /var/run — в памяти
}

for step in 1 2 3; do
    section "Питание пропало во время замены, шаг $step"
    power_cut "$step"
    boot
    assert_eq "$?" 0 "S85xray-panel start"
    assert_contains "$(cat "$SB/boot.log")" "обновление панели прервалось" "сообщает об этом"
    expect_panel "$VER"
    assert_eq "$(md5sum <"$PCONF")" "$CONF_MD5" "panel.conf прежний"
    api GET /status >/dev/null
    assert_contains "$(jget data.warnings)" "Обновление панели прервалось" "предупреждение на вкладке «Статус»"
    assert_eq "$(cat "$SHARE.old/VERSION")" 1.0.0 "более ранняя версия — снова на своём месте"
done
# S85xray-panel пишет настоящее время работы, а панель в тесте читает подставное.
echo "$(($(cut -d. -f1 /proc/uptime) + 86500)).00 1.00" >"$SB/proc/uptime"
api GET /status >/dev/null
assert_not_contains "$(jget data.warnings)" "прервалось" "через сутки предупреждение исчезает"

section "Питание пропало во время самого возврата"
power_cut 3
mv "$SHARE" "$SHARE.failed"
boot
expect_panel "$VER"
rm -rf "$SHARE.old"

section "Убиты и задача, и установщик"
sed "s|^    STAGE=\"\"\$|    for p in \$(pgrep -f '$SHARE/bin/job.sh'); do kill -9 \$p; done; kill -9 \$\$|" \
    "$REPO/install.sh" >"$SRC_NEW/install.sh"
publish
api POST /panel/upgrade >/dev/null
i=0
while [ "$i" -lt 100 ] && ! { [ -d "$SHARE.old" ] && lock_free; }; do sleep 0.2; i=$((i + 1)); done
check "отметка осталась" test -e "$CONF_DIR/.update"
assert_eq "$(cat "$SHARE/VERSION")" 9.9.1 "на месте — непроверенная новая версия"
boot
expect_panel "$VER"
assert_eq "$(json_field "$SB/tmp/xray-panel-job.json" status)" running "состояние задачи так и осталось «выполняется»"
api GET /job >/dev/null
expect_json data.job.status interrupted "но панель показывает, что она прервалась"

section "Обновление вручную: install.sh"
make_source 9.9.1
install_panel manual1.log "$SRC_NEW"
assert_eq "$?" 0 "install.sh новой версии поверх работающей панели"
assert_contains "$(cat "$SB/manual1.log")" "Заменяю версию $VER на 9.9.1" "что происходит"
assert_contains "$(cat "$SB/manual1.log")" "Готово! Панель" "полный итог"
expect_panel 9.9.1
assert_eq "$(cat "$SHARE.old/VERSION")" "$VER" "прежняя версия сохранена"
install_panel manual2.log "$SRC_NEW"
assert_eq "$?" 0 "ещё раз та же версия"
expect_panel 9.9.1
assert_eq "$(cat "$SHARE.old/VERSION")" "$VER" "вернуться по-прежнему можно к $VER"
rm -rf "$SHARE.old"
PID=$(httpd_pid)
ssh_sh "$S85" swap >"$SB/cli.log" 2>&1
assert_eq "$?" 1 "S85xray-panel swap без прежней версии — отказ"
assert_eq "$(httpd_pid)" "$PID" "панель не останавливалась"
api GET /updates >/dev/null
expect_json data.panel.previous "<missing>" "GET /updates: возвращаться не к чему"
assert_eq "$(api POST /panel/rollback)" 409 "кнопка возврата — отказ"

section "install.sh: занятый порт и смена порта"
PID=$(httpd_pid)
install_panel busy.log "$SRC_NEW" --port "$SITE_PORT"
assert_eq "$?" 1 "порт занят другой программой — отказ"
assert_contains "$(cat "$SB/busy.log")" "уже занят другой программой" "причина"
assert_eq "$(httpd_pid)" "$PID" "панель не останавливалась"
expect_panel 9.9.1
OLD_BASE=$BASE
PORT=$(free_port $((PORT + 1)))
BASE=http://127.0.0.1:$PORT
install_panel port.log "$SRC_NEW" --port "$PORT"
assert_eq "$?" 0 "новый порт"
expect_panel 9.9.1
assert_eq "$(curl -s -o /dev/null -w '%{http_code}' "$OLD_BASE/")" 000 "прежний порт закрыт"

section "install.sh: новая версия не отвечает"
printf 'if os.getenv("REMOTE_ADDR") then error("поломка") end\n' | cat - "$REPO/lib/app.lua" >"$SRC_NEW/lib/app.lua"
echo 9.9.6 >"$SRC_NEW/VERSION"
CONF_MD5=$(md5sum <"$PCONF")
install_panel bad.log "$SRC_NEW" --port "$(free_port $((PORT + 1)))"
assert_eq "$?" 3 "код 3 — возвращена прежняя"
assert_contains "$(cat "$SB/bad.log")" "работает прежняя версия 9.9.1" "итог"
expect_panel 9.9.1
assert_eq "$(md5sum <"$PCONF")" "$CONF_MD5" "и порт прежний"

section "install.sh: у панели идёт операция"
# Блокировку держит посторонний процесс — установщик подождёт и продолжит.
"$FLOCK" "$SB/var/run/xray-panel.lock" sleep 3 &
make_source 9.9.7
START=$(date +%s)
install_panel lock.log "$SRC_NEW"
assert_eq "$?" 0 "установка после ожидания"
check "ждал освобождения блокировки" test $(($(date +%s) - START)) -ge 3
expect_panel 9.9.7

section "Удаление убирает всё"
mkdir -p "$SHARE.new.1" "$SHARE.failed" "$SB/opt/tmp/xray-panel-pkgs" "$SB/tmp/xray-panel-unpack.x"
ssh_sh "$SHARE/uninstall.sh" --root "$SB" --yes >"$SB/uninstall.log" 2>&1
assert_eq "$?" 0 "uninstall.sh"
check "нет ни панели, ни прежней версии, ни остатков" sh -c "! ls -d '$SHARE'* '$SB/opt/tmp/xray-panel-pkgs' '$SB'/tmp/xray-panel-* 2>/dev/null | grep -q ."

###########################################################################
else
###########################################################################
INFO=$SB/opt/lib/opkg/info
STATUS=$SB/opt/lib/opkg/status
NEWPKG=$SB/ctl/newpkg
mkdir -p "$INFO" "$SB/opt/lib" "$NEWPKG"

# pkg_old ИМЯ ЗАВИСИМОСТИ ФАЙЛ… — установленный пакет версии 1.0-1 (файлы уже на месте).
pkg_old() {
    _n=$1
    _d=$2
    shift 2
    : >"$INFO/$_n.list"
    for _f in "$@"; do printf '%s\n' "$SB$_f" >>"$INFO/$_n.list"; done
    printf 'Package: %s\nVersion: 1.0-1\n' "$_n" >"$INFO/$_n.control"
    printf 'Package: %s\nVersion: 1.0-1\nDepends: %s\nStatus: install user installed\n\n' "$_n" "$_d" >>"$STATUS"
}
# pkg_new ИМЯ — версия 1.1-1: по умолчанию те же файлы, что и сейчас.
pkg_new() {
    mkdir -p "$NEWPKG/$1"
    while IFS= read -r _f; do
        _rel=${_f#"$SB"/}
        mkdir -p "$NEWPKG/$1/${_rel%/*}"
        cp -a "$_f" "$NEWPKG/$1/$_rel"
    done <"$INFO/$1.list"
    echo "$1 1.0-1 1.1-1" >>"$SB/ctl/upgradable"
}

printf 'Package: xray-core\nVersion: 26.10.29-1\nStatus: install user installed\n\n' >"$STATUS"
printf '#!/bin/sh\n' >"$SB/opt/etc/init.d/S80lighttpd"
chmod 644 "$SB/opt/etc/init.d/S80lighttpd" # автозапуск отключён установщиком
echo "nettle 8" >"$SB/opt/lib/libnettle.so.8.10"
ln -s libnettle.so.8.10 "$SB/opt/lib/libnettle.so.8"
echo "curl lib 1" >"$SB/opt/lib/libcurl.so.4.8"
ln -s libcurl.so.4.8 "$SB/opt/lib/libcurl.so.4"
echo "libc" >"$SB/opt/lib/libc.so.6"
echo "liblua" >"$SB/opt/lib/liblua5.4.so.0"
echo "mod" >"$SB/opt/lib/mod_cgi.so"
echo "needs libnettle.so.8" >"$SB/opt/bin/other"
echo "needs libcurl.so.4" >"$SB/opt/bin/socat"
chmod 755 "$SB/opt/bin/other" "$SB/opt/bin/socat"
pkg_old lighttpd "libc, libnettle" /opt/sbin/lighttpd /opt/etc/init.d/S80lighttpd
pkg_old lighttpd-mod-cgi "libc, lighttpd" /opt/lib/mod_cgi.so
for _p in lighttpd-mod-auth lighttpd-mod-authn_file lighttpd-mod-setenv; do pkg_old "$_p" "libc, lighttpd"; done
pkg_old lua5.4 "libc, liblua5.4" /opt/bin/lua5.4
pkg_old liblua5.4 "libc" /opt/lib/liblua5.4.so.0
pkg_old flock "libc" /opt/bin/flock
pkg_old curl "libc, libcurl (>= 1.0)" /opt/bin/curl
pkg_old libcurl "libc" /opt/lib/libcurl.so.4.8 /opt/lib/libcurl.so.4
pkg_old libnettle "libc" /opt/lib/libnettle.so.8.10 /opt/lib/libnettle.so.8
pkg_old libc "" /opt/lib/libc.so.6
pkg_old other "libc, libnettle" /opt/bin/other
pkg_old socat "libc, libcurl" /opt/bin/socat
install_mock ld.so "$SB/opt/lib/ld.so.1"
# grep и awk бывают отдельными пакетами, которым нужны обновляемые библиотеки (на роутере
# grep — libpcre2). Здешние не запускаются, пока нет прежней libnettle: ни проверка новых
# пакетов, ни возврат прежних от них зависеть не должны.
install_mock needs-lib "$SB/bin/grep"
install_mock needs-lib "$SB/bin/awk"

for _p in lighttpd lighttpd-mod-cgi lua5.4 liblua5.4 curl libcurl libnettle libc other; do pkg_new "$_p"; done
echo "new module" >"$NEWPKG/lighttpd-mod-cgi/opt/lib/mod_cgi.so"
chmod 755 "$NEWPKG/lighttpd/opt/etc/init.d/S80lighttpd" # в пакете он включён
echo "new file" >"$NEWPKG/lighttpd/opt/sbin/lighttpd-angel"
rm "$NEWPKG"/libcurl/opt/lib/* "$NEWPKG"/libnettle/opt/lib/*
echo "curl lib 2" >"$NEWPKG/libcurl/opt/lib/libcurl.so.4.9"
ln -s libcurl.so.4.9 "$NEWPKG/libcurl/opt/lib/libcurl.so.4"
echo "nettle 9" >"$NEWPKG/libnettle/opt/lib/libnettle.so.9.0"
ln -s libnettle.so.9.0 "$NEWPKG/libnettle/opt/lib/libnettle.so.9"

# Все файлы пакетов, их права и база opkg — одной строкой, для сравнения «до» и «после».
snapshot() {
    (cd "$SB/opt" && find bin sbin lib etc/init.d ! -type d | LC_ALL=C sort | while IFS= read -r _f; do
        if [ -L "$_f" ]; then echo "$_f -> $(readlink "$_f")"; else echo "$_f $(file_mode "$_f") $(md5sum <"$_f")"; fi
    done)
}
snapshot >"$SB/before.txt"
# После неудачи всё в точности как было.
expect_untouched() {
    snapshot >"$SB/after.txt"
    assert_eq "$(diff "$SB/before.txt" "$SB/after.txt")" "" "файлы пакетов и база opkg — в точности прежние"
    check "копия и скачанные пакеты убраны" test ! -e "$SB/opt/tmp/xray-panel-pkgs" -a ! -e "$SB/opt/tmp/xray-panel-cache"
    expect_panel "$VER"
}
ALL_NAMES="curl, libcurl, liblua5.4, libnettle, lighttpd, lighttpd-mod-cgi, lua5.4"

section "Что можно обновить"
run_job /updates/check
assert_contains "$JOB_MSG" "можно обновить 7 ($ALL_NAMES)" "пакеты панели с библиотеками, без libc и чужих"
api GET /updates >/dev/null
expect_json data.packages.list.7.name lua5.4

section "Пакеты не скачались"
touch "$SB/ctl/download_fail"
: >"$SB/ctl/opkg.calls"
run_job /packages/upgrade
rm -f "$SB/ctl/download_fail"
assert_eq "$JOB_STATUS" failed "отказ"
assert_not_contains "$(grep -v download-only "$SB/ctl/opkg.calls")" "upgrade" "до установки дело не дошло"
expect_untouched

section "opkg не смог установить пакет"
echo lighttpd >"$SB/ctl/pkg_fail"
run_job /packages/upgrade
rm -f "$SB/ctl/pkg_fail"
assert_eq "$JOB_STATUS" rolled_back "возвращены прежние"
assert_contains "$(job_log)" "No space left on device" "причина в журнале"
expect_untouched

section "Новая программа не запускается"
cp -a "$NEWPKG/lua5.4" "$SB/ctl/lua5.4.good"
: >"$NEWPKG/lua5.4/opt/bin/lua5.4"
run_job /packages/upgrade
assert_eq "$JOB_STATUS" rolled_back "пустой lua5.4 — возвращены прежние"
assert_contains "$JOB_MSG" "не запускается lua5.4" "причина"
expect_untouched
rm -rf "$NEWPKG/lua5.4"
mv "$SB/ctl/lua5.4.good" "$NEWPKG/lua5.4"
cp -a "$NEWPKG/lighttpd/opt/sbin/lighttpd" "$SB/ctl/lighttpd.good"
printf '#!/bin/sh\necho "(plugin.c.177) plugin-version doesnt match" >&2\nexit 255\n' >"$NEWPKG/lighttpd/opt/sbin/lighttpd"
run_job /packages/upgrade
assert_eq "$JOB_STATUS" rolled_back "веб-сервер не запускается — возвращены прежние"
assert_contains "$JOB_MSG" "панель не отвечает" "причина"
expect_untouched
mv "$SB/ctl/lighttpd.good" "$NEWPKG/lighttpd/opt/sbin/lighttpd"

section "Новая библиотека не подходит чужой программе"
echo nosym >"$NEWPKG/libcurl/opt/lib/libcurl.so.4.9"
run_job /packages/upgrade
assert_eq "$JOB_STATUS" rolled_back "возвращены прежние"
assert_contains "$JOB_MSG" "не подходят другой программе: $SB/opt/bin/socat" "причина"
assert_contains "$(job_log)" "undefined symbol: SSL_new" "подробности в журнале"
expect_untouched
echo "curl lib 2" >"$NEWPKG/libcurl/opt/lib/libcurl.so.4.9"

section "Питание пропало во время установки пакетов"
echo lua5.4 >"$SB/ctl/pkg_kill" # к этому моменту curl и lighttpd уже новые
api POST /packages/upgrade >/dev/null
i=0
while [ "$i" -lt 100 ] && ! { [ -e "$CONF_DIR/.packages" ] && lock_free; }; do sleep 0.2; i=$((i + 1)); done
rm -f "$SB/ctl/pkg_kill"
check "отметка осталась" test -e "$CONF_DIR/.packages"
check "lua5.4 испорчен" test ! -s "$SB/opt/bin/lua5.4"
kill -9 "$(httpd_pid)" "$(cat "$SB/var/run/xray-panel-logguard.pid")"
rm -f "$SB/var/run/"xray-panel-*.pid
boot
assert_eq "$?" 0 "S85xray-panel start"
assert_contains "$(cat "$SB/boot.log")" "обновление пакетов прервалось" "сообщает об этом"
expect_untouched
api GET /status >/dev/null
assert_contains "$(jget data.warnings)" "Обновление пакетов прервалось" "предупреждение на вкладке «Статус»"

section "Удачное обновление (по SSH)"
: >"$SB/ctl/opkg.calls"
ssh_sh "$SHARE/scripts/update.sh" --packages >"$SB/cli.log" 2>&1
assert_eq "$?" 0 "update.sh --packages"
assert_contains "$(cat "$SB/cli.log")" "обновлено пакетов — 7" "итог"
expect_panel "$VER"
assert_eq "$(cat "$SB/opt/lib/mod_cgi.so")" "new module" "файлы новые"
assert_contains "$(cat "$STATUS")" "Version: 1.1-1" "база opkg — с новыми версиями"
assert_eq "$(readlink "$SB/opt/lib/libcurl.so.4")" libcurl.so.4.9 "libcurl обновлена"
check "прежней libcurl нет: она больше никому не нужна" test ! -e "$SB/opt/lib/libcurl.so.4.8"
check "прежняя libnettle оставлена: ею пользуется другой пакет" test -f "$SB/opt/lib/libnettle.so.8.10" -a -L "$SB/opt/lib/libnettle.so.8" -a -f "$SB/opt/lib/libnettle.so.9.0"
check "системный автозапуск lighttpd остался отключённым" test ! -x "$SB/opt/etc/init.d/S80lighttpd"
assert_eq "$(cat "$SB/opt/lib/libc.so.6" "$SB/opt/bin/other")" "libc
needs libnettle.so.8" "libc и чужие пакеты не тронуты"
check "S85xray-panel обходится без grep, awk и sed: они могут не запускаться" sh -c "! /usr/bin/sed 's/^ *#.*//' '$S85' | /usr/bin/grep -qwE 'grep|awk|sed'"
check "копия и скачанные пакеты убраны" test ! -e "$SB/opt/tmp/xray-panel-pkgs" -a ! -e "$SB/opt/tmp/xray-panel-cache"
assert_not_contains "$(cat "$SB/ctl/opkg.calls")" "upgrade
" "opkg upgrade без имён не вызывался"
api GET /updates >/dev/null
expect_json data.packages.list "[]" "обновлять больше нечего"
run_job /packages/upgrade
assert_contains "$JOB_MSG" "уже последних версий" "повторно — нечего"
fi

finish
