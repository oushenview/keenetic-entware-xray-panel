#!/bin/sh
# log-guard.sh — фоновый сторож панели: журнал Xray и сам Xray.
#
# Журнал. Он лежит в /tmp, то есть в оперативной памяти: без ограничения он
# за недели «съел» бы заметную её часть. Журнал больше XRAY_LOG_MAX_KB
# обрезается до последних XRAY_LOG_KEEP_KB.
#
# Xray (WATCHDOG_INTERVAL > 0). Если Xray упал — процесса нет, а PID-файл
# остался (команда stop его удаляет) — или процесс жив, но не слушает
# SOCKS-порт, и так две проверки подряд, сторож перезапускает Xray задачей
# job.sh watchdog: под той же блокировкой, что операции панели, с проверкой
# и журналом. Не больше 3 перезапусков за час — дальше сторож только
# сообщает о проблеме (Xray, который падает снова и снова, перезапуском не
# вылечить). Пока идёт операция панели (применение конфига, обновление
# ядра), сторож Xray не трогает. Состояние — в /tmp/xray-panel-watchdog.state,
# события — в /tmp/xray-panel-watchdog.log (оперативная память).
#
# Проверка — раз в меньший из интервалов LOG_GUARD_INTERVAL и WATCHDOG_INTERVAL
# (не чаще раза в 10 секунд). Оба 0 — без фонового процесса: журнал
# обрезается, когда открыта панель или выполняется операция.
#
#   log-guard.sh             — фоновый сторож (запускает S85xray-panel)
#   log-guard.sh --once      — обрезать журнал один раз
#   log-guard.sh --watchdog  — одна проверка Xray (для тестов и отладки)
#   log-guard.sh --interval  — напечатать интервал (0 — сторож отключён)

# «sh log-guard.sh» из каталога скрипта: в $0 нет «/».
case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || XP_SELF_DIR=. ;;
    *) XP_SELF_DIR=$(pwd) ;;
esac
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

# Сколько перезапусков за час, и сколько неудачных проверок подряд до перезапуска.
WD_MAX_RESTARTS=3
WD_FAILS_NEEDED=2

# Интервал 0 — выключено; меньше 10 секунд не бывает (без холостого цикла).
lg_clamp() {
    if [ "$1" -eq 0 ]; then
        echo 0
    elif [ "$1" -lt 10 ]; then
        echo 10
    else
        echo "$1"
    fi
}

# Интервал фонового цикла: меньший из включённых.
lg_interval() {
    _li_log=$(lg_clamp "$LOG_GUARD_INTERVAL")
    _li_wd=$(lg_clamp "$WATCHDOG_INTERVAL")
    if [ "$_li_log" = 0 ]; then
        echo "$_li_wd"
    elif [ "$_li_wd" = 0 ] || [ "$_li_log" -le "$_li_wd" ]; then
        echo "$_li_log"
    else
        echo "$_li_wd"
    fi
}

# --- Сторож Xray ------------------------------------------------------------

wd_load() {
    WD_FAILS=0
    WD_RESTARTS=""
    WD_GAVE_UP=0
    WD_LAST_RESTART=0
    WD_LAST_REASON=""
    [ -r "$WATCHDOG_STATE" ] || return 0
    while IFS='=' read -r _k _v; do
        case $_k in
            fails) case $_v in '' | *[!0-9]*) ;; *) WD_FAILS=$_v ;; esac ;;
            restarts) WD_RESTARTS=$(printf '%s' "$_v" | tr -cd '0-9 ') ;;
            gave_up) [ "$_v" = 1 ] && WD_GAVE_UP=1 ;;
            last_restart) case $_v in '' | *[!0-9]*) ;; *) WD_LAST_RESTART=$_v ;; esac ;;
            last_reason) case $_v in dead | port) WD_LAST_REASON=$_v ;; esac ;;
        esac
    done <"$WATCHDOG_STATE"
}

wd_save() {
    _ws_tmp=$WATCHDOG_STATE.tmp.$$
    printf 'state=%s\nchecked=%s\nfails=%s\nrestarts=%s\ngave_up=%s\nlast_restart=%s\nlast_reason=%s\n' \
        "$1" "$(xp_now)" "$WD_FAILS" "$WD_RESTARTS" "$WD_GAVE_UP" "$WD_LAST_RESTART" "$WD_LAST_REASON" \
        >"$_ws_tmp" && mv -f "$_ws_tmp" "$WATCHDOG_STATE"
}

# Событие сторожа: в журнал (последние 50 строк) и в журнал Xray, чтобы
# перезапуск был виден рядом с причиной падения.
wd_log() {
    _wl_ts=$(date '+%Y-%m-%d %H:%M:%S')
    printf '[%s] %s\n' "$_wl_ts" "$*" >>"$WATCHDOG_LOG"
    [ -f "$XRAY_LOG" ] && printf '[xray-panel] %s: сторож: %s\n' "$_wl_ts" "$*" >>"$XRAY_LOG"
    _wl_n=$(wc -l <"$WATCHDOG_LOG" 2>/dev/null | tr -d ' ')
    case $_wl_n in '' | *[!0-9]*) _wl_n=0 ;; esac
    if [ "$_wl_n" -gt 100 ]; then
        tail -n 50 "$WATCHDOG_LOG" >"$WATCHDOG_LOG.tmp.$$" && mv -f "$WATCHDOG_LOG.tmp.$$" "$WATCHDOG_LOG"
    fi
}

# Оставить в WD_RESTARTS перезапуски за последний час; их число — в WD_RECENT.
wd_recent() {
    _wr_keep=""
    WD_RECENT=0
    for _wr_t in $WD_RESTARTS; do
        if [ $(($1 - _wr_t)) -lt 3600 ]; then
            _wr_keep="$_wr_keep${_wr_keep:+ }$_wr_t"
            WD_RECENT=$((WD_RECENT + 1))
        fi
    done
    WD_RESTARTS=$_wr_keep
}

wd_check() {
    _wc_now=$(xp_now)
    wd_recent "$_wc_now"
    # Идёт операция панели — она сама управляет Xray. Только общий режим:
    # исключительный flock -n мешал бы операциям запускаться.
    if ! "$FLOCK_BIN" -n -s "$LOCK_FILE" true 2>/dev/null 9>&-; then
        WD_FAILS=0
        wd_save busy
        return 0
    fi
    # Нечего сторожить: ядра, конфига или скрипта запуска нет.
    if [ ! -f "$XRAY_BIN" ] || [ ! -f "$XRAY_CONFIG" ] || [ ! -f "$XRAY_INIT" ]; then
        WD_FAILS=0
        wd_save idle
        return 0
    fi
    if xp_xray_pid >/dev/null; then
        if xp_listening; then
            [ "$WD_GAVE_UP" = 1 ] && wd_log "Xray снова работает — сторож продолжает следить"
            WD_FAILS=0
            WD_GAVE_UP=0
            wd_save ok
            return 0
        fi
        _wc_reason=port
        _wc_why="Xray работает, но не слушает $SOCKS_HOST:$SOCKS_PORT"
    elif [ -f "$XRAY_PIDFILE" ]; then
        _wc_reason=dead
        _wc_why="процесс Xray завершился"
    else
        # Остановлен командой stop (она удаляет PID-файл) или не запускался.
        WD_FAILS=0
        wd_save stopped
        return 0
    fi
    WD_FAILS=$((WD_FAILS + 1))
    if [ "$WD_FAILS" -lt "$WD_FAILS_NEEDED" ]; then
        wd_save suspect
        return 0
    fi
    if [ "$WD_GAVE_UP" = 1 ]; then
        wd_save gave_up
        return 0
    fi
    if [ "$WD_RECENT" -ge "$WD_MAX_RESTARTS" ]; then
        WD_GAVE_UP=1
        wd_log "$_wc_why. За последний час сторож уже перезапускал Xray $WD_RECENT раза — больше не перезапускает: причину ищите в журнале Xray"
        wd_save gave_up
        return 0
    fi
    # job.sh сам берёт блокировку; занято — повторить при следующей проверке.
    if "$SH_BIN" "$XP_SELF_DIR/job.sh" watchdog "wd-$_wc_now" </dev/null >/dev/null 2>&1 9>&-; then
        WD_RESTARTS="$WD_RESTARTS${WD_RESTARTS:+ }$_wc_now"
        WD_LAST_RESTART=$_wc_now
        WD_LAST_REASON=$_wc_reason
        WD_FAILS=0
        wd_log "$_wc_why — перезапускаю Xray"
        wd_save restarted
    else
        wd_log "$_wc_why, но сейчас идёт другая операция — повторю при следующей проверке"
        wd_save busy
    fi
}

# --- Запуск -----------------------------------------------------------------

case ${1:-} in
    --once)
        xp_log_trim
        exit 0
        ;;
    --watchdog)
        wd_load
        wd_check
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
LG_WATCHDOG=$(lg_clamp "$WATCHDOG_INTERVAL")
wd_load

_sleep_pid=""
trap '[ -n "$_sleep_pid" ] && kill "$_sleep_pid" 2>/dev/null; exit 0' HUP INT TERM

while :; do
    xp_log_trim
    [ "$LG_WATCHDOG" = 0 ] || wd_check
    sleep "$LG_INTERVAL" &
    _sleep_pid=$!
    wait "$_sleep_pid"
done
