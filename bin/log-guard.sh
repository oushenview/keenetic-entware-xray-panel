#!/bin/sh
# log-guard.sh — не даёт журналу Xray расти бесконечно.
#
# Журнал лежит в /tmp, то есть в оперативной памяти: без ограничения он
# за недели «съел» бы заметную часть 128 МБ. Раз в LOG_GUARD_INTERVAL секунд
# журнал больше XRAY_LOG_MAX_KB обрезается до последних XRAY_LOG_KEEP_KB.
# Запускается сервисом S85xray-panel. С аргументом --once — одна проверка.

# «sh job.sh» из каталога скрипта: в $0 нет «/».
case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || XP_SELF_DIR=. ;;
    *) XP_SELF_DIR=$(pwd) ;;
esac
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

lg_once() {
    [ -f "$XRAY_LOG" ] || return 0
    _size=$(wc -c <"$XRAY_LOG" 2>/dev/null | tr -d ' ')
    case $_size in '' | *[!0-9]*) return 0 ;; esac
    [ "$_size" -gt $((XRAY_LOG_MAX_KB * 1024)) ] || return 0
    _tmp=$XRAY_LOG.guard.$$
    if tail -c $((XRAY_LOG_KEEP_KB * 1024)) "$XRAY_LOG" >"$_tmp" 2>/dev/null; then
        cat "$_tmp" >"$XRAY_LOG"
        printf '[xray-panel] %s: журнал превысил %s КБ и обрезан до последних %s КБ\n' \
            "$(date '+%Y-%m-%d %H:%M:%S')" "$XRAY_LOG_MAX_KB" "$XRAY_LOG_KEEP_KB" >>"$XRAY_LOG"
    fi
    rm -f "$_tmp"
}

if [ "${1:-}" = --once ]; then
    lg_once
    exit 0
fi

_sleep_pid=""
trap '[ -n "$_sleep_pid" ] && kill "$_sleep_pid" 2>/dev/null; exit 0' HUP INT TERM

while :; do
    lg_once
    sleep "$LOG_GUARD_INTERVAL" &
    _sleep_pid=$!
    wait "$_sleep_pid"
done
