#!/bin/sh
# Функции проверок вызываются косвенно — через step "имя" функция, поэтому
# начиная с версии 0.9 линтер ошибочно считает их тела недостижимыми (SC2317).
# shellcheck disable=SC2317
# run_all.sh — все проверки проекта одной командой.
#
#   sh tests/run_all.sh            — всё
#   sh tests/run_all.sh --quick    — без интеграционных, e2e и настоящего Xray
#
# Нужны: lua5.4, luac5.4, shellcheck, busybox, dash, flock; для e2e — lighttpd
# и curl; для проверки JS — node или bun; для теста с настоящим Xray — доступ
# к GitHub (бинарник кэшируется в tests/.cache).

REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1
QUICK=0
[ "${1:-}" = --quick ] && QUICK=1
LOGDIR=$(mktemp -d "${TMPDIR:-/tmp}/xp-runall.XXXXXX") || exit 1

SUMMARY=""
FAILED=0

record() {
    # record ИМЯ ok|fail|skip [подробности]
    case $2 in
        ok) _mark="OK  " ;;
        skip) _mark="SKIP" ;;
        *)
            _mark="FAIL"
            FAILED=$((FAILED + 1))
            ;;
    esac
    SUMMARY="$SUMMARY$_mark  $1${3:+ — $3}
"
    printf '[%s] %s%s\n' "$_mark" "$1" "${3:+ — $3}"
}

# step ИМЯ команда… — запустить, вывод в журнал; код 77 = пропуск.
step() {
    _name=$1
    shift
    _log=$LOGDIR/$(printf '%s' "$_name" | tr -c 'A-Za-z0-9' '_').log
    "$@" >"$_log" 2>&1
    step_result "$_name" "$_log" "$?"
}

# Долгие проверки независимы (у каждой своя песочница) и больше ждут, чем
# считают, поэтому идут одновременно: bg_step ИМЯ команда…, затем bg_wait.
# Исключение — настоящий Xray: он работает с настоящим /proc и принял бы за
# свой процесс мок xray соседнего набора, поэтому идёт вместе с быстрыми.
BG_N=0
BG_DONE=0
bg_step() {
    BG_N=$((BG_N + 1))
    printf '%s\n' "$1" >"$LOGDIR/bg$BG_N.name"
    shift
    (
        "$@" >"$LOGDIR/bg$BG_N.log" 2>&1
        echo "$?" >"$LOGDIR/bg$BG_N.rc"
    ) &
}

bg_wait() {
    wait
    while [ "$BG_DONE" -lt "$BG_N" ]; do
        BG_DONE=$((BG_DONE + 1))
        step_result "$(cat "$LOGDIR/bg$BG_DONE.name")" "$LOGDIR/bg$BG_DONE.log" \
            "$(cat "$LOGDIR/bg$BG_DONE.rc" 2>/dev/null || echo 1)"
    done
}

# step_result ИМЯ ЖУРНАЛ КОД — записать итог проверки в сводку.
step_result() {
    _name=$1
    _log=$2
    _rc=$3
    _last=$(grep -E 'Итого|пройдено' "$_log" | tail -n 1)
    if [ "$_rc" -eq 0 ]; then
        record "$_name" ok "$_last"
    elif [ "$_rc" -eq 77 ]; then
        record "$_name" skip "$(tail -n 1 "$_log")"
    else
        record "$_name" fail "код $_rc, журнал: $_log"
        # Журнал целиком (до 300 строк): в CI файл журнала потом не посмотреть.
        head -n 300 "$_log" | sed 's/^/      /'
    fi
}

# Все sh-скрипты проекта (моки тоже: они запускаются под sh).
SH_FILES="bin/common.sh bin/job.sh bin/job-update.sh bin/log-guard.sh bin/pkgs.sh bin/tunnel-check.sh
scripts/set-password.sh scripts/update.sh install.sh uninstall.sh etc/S85xray-panel.in etc/S24xray.in
tools/release.sh
tests/lib.sh tests/run_all.sh tests/tools/fetch-xray.sh
tests/integration/test_api.sh tests/integration/test_core.sh tests/integration/test_watch.sh
tests/integration/test_real_xray.sh tests/integration/test_failover.sh
tests/e2e/test_lighttpd.sh tests/e2e/test_update.sh
tests/mocks/xray tests/mocks/S24xray tests/mocks/opkg tests/mocks/ndmc tests/mocks/curl
tests/mocks/fsync tests/mocks/ip tests/mocks/nslookup tests/mocks/uplink-net"

lua_syntax() {
    _rc=0
    for f in $(git ls-files --cached --others --exclude-standard '*.lua'); do
        luac5.4 -p "$f" || _rc=1
    done
    return "$_rc"
}

shell_lint() {
    # shellcheck disable=SC2086
    shellcheck -s sh -x $SH_FILES
}

shell_parse() {
    _rc=0
    for f in $SH_FILES; do
        busybox sh -n "$f" || { echo "busybox sh: $f"; _rc=1; }
        dash -n "$f" || { echo "dash: $f"; _rc=1; }
    done
    return "$_rc"
}

js_check() {
    if command -v node >/dev/null 2>&1; then
        node --check www/app.js
    elif command -v bun >/dev/null 2>&1 || [ -x "$HOME/.bun/bin/bun" ]; then
        _bun=$(command -v bun || echo "$HOME/.bun/bin/bun")
        "$_bun" build --no-bundle www/app.js >/dev/null
    else
        echo "нет node и bun"
        return 77
    fi
}

json_files() {
    lua5.4 tests/tools/jcheck.lua www/manifest.webmanifest &&
        lua5.4 tests/tools/jcheck.lua www/manifest.en.webmanifest
}

# Сообщения для пользователя — на двух языках (L(ru, en), "ru" "en", data-en).
i18n_lint() {
    lua5.4 tests/lint_i18n.lua
}

# Документация: ссылки, якоря, английские копии в docs/en/.
docs_lint() {
    lua5.4 tests/lint_docs.lua
}

unit_tests() {
    _rc=0
    _total=0
    for t in tests/lua/test_*.lua; do
        _out=$(lua5.4 "$t" 2>&1) || _rc=1
        printf '%s\n' "$_out" | tail -n 1
        _n=$(printf '%s\n' "$_out" | tail -n 1 | sed -n 's/.*пройдено: \([0-9]*\).*/\1/p')
        _total=$((_total + ${_n:-0}))
        printf '%s\n' "$_out" | grep '✗' -A2
    done
    echo "Итого: пройдено $_total"
    return "$_rc"
}

# Поиск сервера с настоящими Xray и curl. В своих пространствах имён (сеть и процессы)
# набор никому не мешает; где их создать нельзя (не root, например в CI) — он идёт
# по частям и после остальных: порт 1080 и /proc у всех общие.
own_ns() {
    unshare --net --pid --fork --mount-proc true 2>/dev/null
}

failover_real() {
    "$1" "Поиск сервера на настоящем Xray (stall), busybox" sh tests/integration/test_failover.sh busybox stall
    "$1" "Поиск сервера на настоящем Xray (none), busybox" sh tests/integration/test_failover.sh busybox none
    "$1" "Поиск сервера на настоящем Xray (partial), dash" sh tests/integration/test_failover.sh dash partial
}

[ "$QUICK" = 1 ] || bg_step "Настоящий Xray" sh tests/integration/test_real_xray.sh
step "Синтаксис Lua (luac5.4 -p)" lua_syntax
step "shellcheck -s sh" shell_lint
step "Разбор busybox sh и dash" shell_parse
step "Синтаксис JS" js_check
step "Манифесты (manifest*.webmanifest) — корректный JSON" json_files
step "Двуязычные сообщения (ru/en)" i18n_lint
step "Документация: ссылки и английские копии" docs_lint
step "Юнит-тесты Lua" unit_tests

if [ "$QUICK" = 0 ]; then
    bg_wait
    for _sh in dash busybox; do
        bg_step "Интеграция: запросы и конфиг, $_sh" sh tests/integration/test_api.sh "$_sh"
        for _part in upgrade migrate install; do
            bg_step "Интеграция: ядро ($_part), $_sh" sh tests/integration/test_core.sh "$_sh" "$_part"
        done
        for _part in xray repair sub failover back uplink; do
            bg_step "Интеграция: сторож и подписка ($_part), $_sh" sh tests/integration/test_watch.sh "$_sh" "$_part"
        done
    done
    if own_ns; then failover_real bg_step; fi
    bg_step "E2E: lighttpd + Digest + install.sh" sh tests/e2e/test_lighttpd.sh
    for _part in panel power packages; do
        bg_step "E2E: обновления ($_part)" sh tests/e2e/test_update.sh "$_part"
    done
    bg_wait
    own_ns || failover_real step
fi

printf '\n===== Сводка =====\n%s' "$SUMMARY"
if [ "$FAILED" -eq 0 ]; then
    echo "Все проверки пройдены."
    rm -rf "$LOGDIR"
    exit 0
fi
echo "Не пройдено: $FAILED. Журналы: $LOGDIR"
exit 1
