#!/bin/sh
# log-guard.sh — не даёт журналу Xray расти бесконечно.
#
# Журнал лежит в /tmp, то есть в оперативной памяти: без ограничения он
# за недели «съел» бы заметную часть 128 МБ. Раз в LOG_GUARD_INTERVAL секунд
# журнал больше XRAY_LOG_MAX_KB обрезается до последних XRAY_LOG_KEEP_KB.
# LOG_GUARD_INTERVAL=0 — без фонового процесса: журнал обрезается, когда
# открыта панель или выполняется операция.
#
#   log-guard.sh             — фоновый сторож (запускает S85xray-panel)
#   log-guard.sh --once      — одна проверка
#   log-guard.sh --interval  — напечатать интервал (0 — сторож отключён)

# «sh job.sh» из каталога скрипта: в $0 нет «/».
case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || XP_SELF_DIR=. ;;
    *) XP_SELF_DIR=$(pwd) ;;
esac
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

# Интервал: 0 — сторож отключён; меньше 10 секунд не бывает (без холостого цикла).
lg_interval() {
    if [ "$LOG_GUARD_INTERVAL" -eq 0 ]; then
        echo 0
    elif [ "$LOG_GUARD_INTERVAL" -lt 10 ]; then
        echo 10
    else
        echo "$LOG_GUARD_INTERVAL"
    fi
}

case ${1:-} in
    --once)
        xp_log_trim
        exit 0
        ;;
    --interval)
        lg_interval
        exit 0
        ;;
esac

LG_INTERVAL=$(lg_interval)
if [ "$LG_INTERVAL" = 0 ]; then
    xp_log_trim
    exit 0
fi

_sleep_pid=""
trap '[ -n "$_sleep_pid" ] && kill "$_sleep_pid" 2>/dev/null; exit 0' HUP INT TERM

while :; do
    xp_log_trim
    sleep "$LG_INTERVAL" &
    _sleep_pid=$!
    wait "$_sleep_pid"
done
