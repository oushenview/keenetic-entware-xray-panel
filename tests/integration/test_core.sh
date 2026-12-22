#!/bin/sh
# Интеграционные тесты ядра Xray: проверка обновлений, обновление с автооткатом,
# перевод прежней записи конфига, возврат к резервному ядру, установка с нуля.
# Настоящий CGI и настоящие фоновые задачи, моки роутера (см. tests/lib.sh).
#
#   sh tests/integration/test_core.sh dash|busybox [upgrade|migrate|install]
#
# Без последнего параметра — все части подряд. Части не зависят друг от друга:
# run_all.sh запускает их одновременно.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

PART=${2:-all}
part() { [ "$PART" = all ] || [ "$PART" = "$1" ]; }

setup_sandbox "${1:-dash}"
trap teardown EXIT
trap 'exit 130' INT TERM
say "Песочница: $SB (оболочка воркеров: $SH_UNDER_TEST), часть: $PART"
CFG=$SB/opt/etc/xray/config.json
xray_start

if part upgrade; then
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

section "Ядро: новый файл пустой (питание, место на диске) → откат"
echo 26.12.3-1 >"$SB/ctl/available_version"
echo empty >"$SB/ctl/new_broken"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" rolled_back "пустое ядро не принято за исправное"
assert_contains "$(jget data.job.message)" "не запускается" "причина: не запускается"
assert_contains "$(jget data.job.log)" "файл пуст или испорчен" "объяснение в журнале операции"
check "Xray работает на прежнем ядре" test -n "$(xray_pid)" -a -d "$SB/proc/$(xray_pid)"
rm -f "$SB/ctl/new_broken"

section "opkg update: не отвечает чужой источник пакетов"
touch "$SB/ctl/opkg_foreign_fail"
echo 26.12.8-1 >"$SB/ctl/available_version"
cgi POST /core/check '{}'
wait_job
assert_eq "$JOB_STATUS" ok "списки Entware обновились — проверка состоялась"
assert_contains "$(jget data.job.message)" "26.12.8-1" "новая версия найдена"
assert_contains "$(jget data.job.log)" "сторонний источник" "в журнале — кто не ответил"
rm -f "$SB/ctl/opkg_foreign_fail"
touch "$SB/ctl/opkg_update_fail"
cgi POST /core/check '{}'
wait_job
assert_eq "$JOB_STATUS" failed "а если не ответил сам Entware — ошибка"
rm -f "$SB/ctl/opkg_update_fail" "$SB/ctl/new_broken" "$CFG.failed"

section "Ядро: opkg занят → откат"
echo 26.12.9-1 >"$SB/ctl/available_version"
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
echo 26.12.10-1 >"$SB/ctl/available_version"
write_panel_conf "$REPO" "UPGRADE_MIN_FREE_MB=99999999"
XRAY_MD5=$(md5sum <"$SB/opt/sbin/xray")
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" failed
assert_contains "$(jget data.job.message)" "места" "сообщение о месте"
assert_eq "$(md5sum <"$SB/opt/sbin/xray")" "$XRAY_MD5" "ядро не тронуто"
write_panel_conf "$REPO"
rm -f "$SB/ctl/available_version"
fi

if part migrate; then
###########################################################################
section "Ядро: новое не понимает прежнюю запись сервера → конфиг переведён"
nested_cfg() { MKCONFIG_NESTED=1 "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$1"; }
CFG=$SB/opt/etc/xray/config.json
nested_cfg "$LINK_OLD" >"$CFG"
nested_cfg "$LINK_NEW" >"$CFG.bak"
cp "$CFG" "$SB/nested.json"
echo 26.12.4-1 >"$SB/ctl/available_version"
echo novnext >"$SB/ctl/new_broken"
cgi POST /core/upgrade '{}'
wait_job
assert_eq "$JOB_STATUS" ok "ядро обновлено, а не откатилось"
[ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
assert_contains "$(jget data.job.log)" "config.json переведён в новую запись" "в журнале — что сделано"
check "в config.json больше нет vnext" sh -c "! grep -q vnext '$CFG'"
assert_eq "$(server_address "$CFG")" old.example.com "сервер тот же"
assert_eq "$(file_mode "$CFG")" "-rw-------" "права config.json — 600"
check "прежний файл сохранён как config.json.failed" cmp -s "$SB/nested.json" "$CFG.failed"
cgi GET /status
expect_json data.xray.running true "Xray работает на новом ядре"
expect_json data.xray.version 26.12.4
assert_not_contains "$(jget data.warnings)" "испорчен" "ложного «файл испорчен» нет"

section "Прежняя запись в резервной копии, в редакторе и после opkg по SSH"
cgi POST /config/rollback '{}'
wait_job
assert_eq "$JOB_STATUS" ok "возврат к config.json.bak в прежней записи"
assert_eq "$(server_address "$CFG")" new.example.net "сервер — из резервной копии"
check "и она переведена" sh -c "! grep -q vnext '$CFG'"
cgi POST /config/test "$(body mode=json text@="$SB/nested.json")"
expect_status 200
expect_json data.passed true "проверка из редактора не пугает: применение переведёт сама"
assert_contains "$(jget data.output)" "сама переведёт" "и объясняет это"
cgi POST /config/apply "$(body mode=json text@="$SB/nested.json")"
wait_job
assert_eq "$JOB_STATUS" ok "конфиг в прежней записи применён"
assert_eq "$(server_address "$CFG")" old.example.com "сервер — из применённого конфига"
check "записан в новой" sh -c "! grep -q vnext '$CFG'"
# Ядро обновили по SSH (opkg upgrade xray-core): конфиг в прежней записи, Xray стоит.
xray_stop
cp "$SB/nested.json" "$CFG"
cgi POST /xray/restart '{}'
wait_job
assert_eq "$JOB_STATUS" ok "кнопка «Перезапустить» переводит конфиг и запускает Xray"
[ "$JOB_STATUS" = ok ] || say "$(jget data.job.log)"
assert_contains "$(jget data.job.message)" "переведён в новую" "и говорит об этом"
cgi POST /config/test "$(body mode=json text='{"log":{"access":"none","loglevel":"warning"},"inbounds":[{"tag":"socks-in","listen":"127.0.0.1","port":1080,"protocol":"socks","settings":{"udp":true}}],"outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"a.example"},{"address":"b.example"}]}},{"tag":"blocked","protocol":"blackhole"}],"routing":{"rules":[{"type":"field","ip":["127.0.0.0/8","169.254.0.0/16","::1/128"],"outboundTag":"blocked"}]}}')"
expect_json data.passed false "два сервера в одном выходе перевести нельзя — отказ"
assert_contains "$(jget data.output)" "has been removed" "вывод Xray показан"
check "временных файлов перевода не осталось" no_staged migrate

section "Ядро: с новым не открываются сайты → откат"
echo 26.12.5-1 >"$SB/ctl/available_version"
echo 26.12.5 >"$SB/ctl/dead_core"
echo none >"$SB/ctl/new_broken"
CFG_MD5=$(md5sum <"$CFG")
cgi POST /core/upgrade '{}'
wait_job 300
assert_eq "$JOB_STATUS" rolled_back "туннель с новым ядром не работает — прежнее вернулось"
expect_json data.job.failed_step verify
assert_contains "$(jget data.job.message)" "не открываются сайты" "понятная причина"
cgi GET /core
expect_json data.version 26.12.4 "работает прежняя версия"
assert_eq "$(md5sum <"$CFG")" "$CFG_MD5" "config.json не изменился"

section "Ядро: туннель не работал и до обновления → обновление не виновато"
echo 26.12.6-1 >"$SB/ctl/available_version"
echo 97 >"$SB/ctl/curl_socks_rc"
cgi POST /core/upgrade '{}'
wait_job 300
assert_eq "$JOB_STATUS" ok "обновилось"
rm -f "$SB/ctl/curl_socks_rc" "$SB/ctl/dead_core"

section "Ядро: у роутера пропал интернет во время обновления → не откат"
echo 26.12.7-1 >"$SB/ctl/available_version"
echo 26.12.7 >"$SB/ctl/dead_core"
echo 7 >"$SB/ctl/curl_direct_rc"
cgi POST /core/upgrade '{}'
wait_job 300
assert_eq "$JOB_STATUS" ok "сайты не открываются и напрямую — ядро ни при чём"
rm -f "$SB/ctl/curl_direct_rc" "$SB/ctl/dead_core"
fi

if part install; then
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
fi

###########################################################################
check_no_secrets

finish
