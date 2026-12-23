#!/bin/sh
# log-guard.sh — фоновый сторож панели: журнал Xray, сам Xray, подписка, связь роутера и новые
# версии.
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
# Xray не запустился при включении роутера (отключение питания могло испортить
# файл): S24xray тогда сам убирает PID-файл, и это похоже на команду stop.
# Поэтому, если роутер включён недавно, а Xray с тех пор не работал ни разу,
# сторож его запускает, и задача watchdog при необходимости возвращает ядро
# или config.json из резервной копии. Так же PID-файл пропадает после неудачного
# перезапуска самим сторожем — о нём задача оставляет отметку
# /tmp/xray-panel-watchdog.failed, и сторож пробует снова (в пределах 3 раз в час).
#
# Подписка (если подключена, см. lib/sub.lua). Автообновление: когда
# подходит срок (интервал задаёт провайдер), сторож запускает задачу
# job.sh sub-update. Автопереключение (FAILOVER_INTERVAL > 0; серверы — из подписки и
# свои): раз в FAILOVER_INTERVAL секунд сторож проверяет, что через Xray открываются
# сайты, и раз в час — что проходят не только короткие ответы, но и данные
# (xp_probe_data). Две неудачные проверки подряд, а интернет у роутера есть — задача
# job.sh failover ищет работающий сервер (lib/scout.lua). Не нашла — поиск повторяется с
# растущими паузами (fo_pause), но не прекращается: роутер может стоять там, где
# исправить это некому. Как только туннель заработал, счёт начинается заново. Если
# переключать всё равно нельзя (текущего сервера нет в списке, конфиг с ручными
# правками, других серверов для автовыбора нет), туннель не проверяется вовсе — это
# пересчитывается, только когда меняются конфиг или файлы со списком. Нет интернета
# у самого роутера (не открываются сайты и не отвечает ни один сервер списка) или не
# запускается curl — серверы не переключаются: событие об этом пишется один раз и
# ещё одно — когда всё наладилось. Состояние — в /tmp/xray-panel-failover.state,
# события — в журнале сторожа.
#
# Обновления панели (UPDATE_CHECK_HOURS > 0). Раз в столько часов сторож узнаёт, не
# вышла ли новая версия (bin/update.lua check): скачивается только её описание,
# устанавливает обновление пользователь. Первая проверка — через 10 минут после
# включения роутера, повтор после неудачи — через час. Это не задача job.sh: журнал
# последней операции пользователя остаётся на месте.
#
# Связь самого роутера (UPLINK_INTERVAL > 0): отвечают ли напрямую облако KeenDNS, через которое
# роутер доступен издалека, и DNS-серверы. Нет, а VPN работает — их соединения идут через VPN,
# пока прямой путь не откроется (bin/uplink.lua, всё описано в lib/uplink.lua).
#
# Проверка — раз в меньший из интервалов LOG_GUARD_INTERVAL, WATCHDOG_INTERVAL, FAILOVER_INTERVAL
# и UPLINK_INTERVAL (не чаще раза в 10 секунд). Все 0 — без фонового процесса: журнал
# обрезается, когда открыта панель или выполняется операция.
#
#   log-guard.sh                — фоновый сторож (запускает S85xray-panel)
#   log-guard.sh --once         — обрезать журнал один раз
#   log-guard.sh --watchdog     — одна проверка Xray (для тестов и отладки)
#   log-guard.sh --subscription — одна проверка подписки (для тестов и отладки)
#   log-guard.sh --updates      — проверка новой версии, если пора (то же)
#   log-guard.sh --uplink       — одна проверка связи роутера (то же)
#   log-guard.sh --interval     — напечатать интервал (0 — сторож отключён)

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
# Сколько секунд после включения роутера неработающий Xray без PID-файла —
# это неудачный автозапуск, а не команда stop.
WD_BOOT_WINDOW=900
# Сколько неудачных проверок туннеля подряд до поиска другого сервера и раз в сколько
# секунд проверять, что проходят данные (каждая такая проверка — около 70 КБ).
FO_FAILS_NEEDED=2
FO_DATA_EVERY=3600
# Как часто проверять, не заработал ли снова выбранный сервер (lib/back.lua, EVERY).
BACK_EVERY=300
# Не обновилась подписка (или задача не запустилась) — повтор через 15 минут.
SU_RETRY=900
# Новая версия панели: первая проверка после включения роутера и повтор после неудачи.
UP_FIRST=600
UP_RETRY=3600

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

# Проверка туннеля — сетевой запрос: не чаще раза в 30 секунд.
fo_interval() {
    if [ "$FAILOVER_INTERVAL" -eq 0 ]; then
        echo 0
    elif [ "$FAILOVER_INTERVAL" -lt 30 ]; then
        echo 30
    else
        echo "$FAILOVER_INTERVAL"
    fi
}

# То же — проверка связи роутера (как uplink.interval в Lua).
ul_interval() {
    if [ "$UPLINK_INTERVAL" -gt 0 ] && [ "$UPLINK_INTERVAL" -lt 30 ]; then echo 30; else echo "$UPLINK_INTERVAL"; fi
}

# Интервал фонового цикла: меньший из включённых.
lg_interval() {
    _li_min=0
    for _li_v in "$(lg_clamp "$LOG_GUARD_INTERVAL")" "$(lg_clamp "$WATCHDOG_INTERVAL")" "$(fo_interval)" "$(ul_interval)"; do
        [ "$_li_v" = 0 ] && continue
        if [ "$_li_min" = 0 ] || [ "$_li_v" -lt "$_li_min" ]; then _li_min=$_li_v; fi
    done
    echo "$_li_min"
}

# --- Сторож Xray ------------------------------------------------------------

wd_load() {
    WD_STATE=""
    WD_SEEN=0
    WD_FAILS=0
    WD_RESTARTS=""
    WD_GAVE_UP=0
    WD_LAST_RESTART=0
    WD_LAST_REASON=""
    [ -r "$WATCHDOG_STATE" ] || return 0
    while IFS='=' read -r _k _v; do
        case $_k in
            state) case $_v in *[!a-z_]*) ;; *) WD_STATE=$_v ;; esac ;;
            seen) [ "$_v" = 1 ] && WD_SEEN=1 ;;
            fails) case $_v in '' | *[!0-9]*) ;; *) WD_FAILS=$_v ;; esac ;;
            restarts) WD_RESTARTS=$(printf '%s' "$_v" | tr -cd '0-9 ') ;;
            gave_up) [ "$_v" = 1 ] && WD_GAVE_UP=1 ;;
            last_restart) case $_v in '' | *[!0-9]*) ;; *) WD_LAST_RESTART=$_v ;; esac ;;
            last_reason) case $_v in dead | port | boot) WD_LAST_REASON=$_v ;; esac ;;
        esac
    done <"$WATCHDOG_STATE"
}

wd_save() {
    WD_STATE=$1
    _ws_tmp=$WATCHDOG_STATE.tmp.$$
    printf 'state=%s\nchecked=%s\nfails=%s\nrestarts=%s\ngave_up=%s\nlast_restart=%s\nlast_reason=%s\nseen=%s\n' \
        "$1" "$(xp_now)" "$WD_FAILS" "$WD_RESTARTS" "$WD_GAVE_UP" "$WD_LAST_RESTART" "$WD_LAST_REASON" "$WD_SEEN" \
        >"$_ws_tmp" && mv -f "$_ws_tmp" "$WATCHDOG_STATE"
}

# Автозапуск Xray не удался: роутер включён недавно, скрипт запуска исполняемый
# (автозапуск не отключали), а Xray с тех пор не работал ни разу. Состояние
# сторожа лежит в /tmp, поэтому после перезагрузки WD_SEEN снова 0.
wd_boot_failed() {
    [ "$WD_SEEN" = 0 ] && [ -x "$XRAY_INIT" ] || return 1
    _wb_up=$(xp_uptime)
    [ "$_wb_up" -gt 0 ] && [ "$_wb_up" -lt "$WD_BOOT_WINDOW" ]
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
    xp_tr "перезапускаю Xray" "restarting Xray"
    _wc_do=$XP_T
    if xp_xray_pid >/dev/null; then
        WD_SEEN=1
        [ ! -f "$WATCHDOG_FAILED" ] || rm -f "$WATCHDOG_FAILED"
        if xp_listening; then
            [ "$WD_GAVE_UP" = 1 ] && xp_guard_event "Xray снова работает — сторож продолжает следить" \
                "Xray is working again, the watchdog keeps watching"
            WD_FAILS=0
            WD_GAVE_UP=0
            wd_save ok
            return 0
        fi
        _wc_reason=port
        xp_tr "Xray работает, но не слушает $SOCKS_HOST:$SOCKS_PORT" \
            "Xray is running but does not listen on $SOCKS_HOST:$SOCKS_PORT"
        _wc_why=$XP_T
    elif [ -f "$XRAY_PIDFILE" ]; then
        _wc_reason=dead
        xp_tr "процесс Xray завершился" "the Xray process has exited"
        _wc_why=$XP_T
    elif [ -f "$WATCHDOG_FAILED" ]; then
        # Прошлый запуск от сторожа не удался: stop никто не давал.
        _wc_reason=${WD_LAST_REASON:-dead}
        xp_tr "Xray не запустился и после перезапуска" "Xray did not start even after a restart"
        _wc_why=$XP_T
        xp_tr "пробую ещё раз" "trying again"
        _wc_do=$XP_T
    elif wd_boot_failed; then
        _wc_reason=boot
        xp_tr "Xray не запустился при включении роутера" "Xray did not start when the router booted"
        _wc_why=$XP_T
        xp_tr "запускаю его" "starting it"
        _wc_do=$XP_T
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
        xp_guard_event "$_wc_why. За последний час сторож уже перезапускал Xray $WD_RECENT раза — больше не перезапускает: причину ищите в журнале Xray" \
            "$_wc_why. The watchdog has already restarted Xray $WD_RECENT times in the last hour and stops restarting it: look for the cause in the Xray log"
        wd_save gave_up
        return 0
    fi
    # job.sh сам берёт блокировку; занято — повторить при следующей проверке.
    if "$SH_BIN" "$XP_SELF_DIR/job.sh" watchdog "wd-$_wc_now" </dev/null >/dev/null 2>&1 9>&-; then
        WD_RESTARTS="$WD_RESTARTS${WD_RESTARTS:+ }$_wc_now"
        WD_LAST_RESTART=$_wc_now
        WD_LAST_REASON=$_wc_reason
        WD_FAILS=0
        xp_guard_event "$_wc_why — $_wc_do" "$_wc_why, $_wc_do"
        wd_save restarted
    else
        # Один раз: иначе, пока задача не запускается, строка добавлялась бы каждую минуту.
        [ "$WD_STATE" = blocked ] ||
            xp_guard_event "$_wc_why, но сейчас идёт другая операция — повторю при следующей проверке" \
                "$_wc_why, but another operation is in progress; will retry at the next check"
        wd_save blocked
    fi
}

# --- Подписка: автообновление и автопереключение ------------------------------

# Выбор пользователя (subscription.prefs пишет панель): по умолчанию всё включено.
sub_prefs() {
    SUB_AUTO_UPDATE=1
    SUB_AUTO_SWITCH=1
    SUB_AUTO_RETURN=1
    [ "$(xp_kv_get "$SUB_PREFS" auto_update)" = 0 ] && SUB_AUTO_UPDATE=0
    [ "$(xp_kv_get "$SUB_PREFS" auto_switch)" = 0 ] && SUB_AUTO_SWITCH=0
    [ "$(xp_kv_get "$SUB_PREFS" auto_return)" = 0 ] && SUB_AUTO_RETURN=0
}

# Обновить подписку, когда подошёл срок (его пишет bin/sub.lua после каждой
# попытки; после перезагрузки роутера состояния нет — восстановить).
su_check() {
    _su_next=$(xp_kv_get "$SUB_STATE" next_update)
    if [ -z "$_su_next" ]; then
        # Состояние нужно и без автообновления: по нему вкладка «Статус»
        # предупреждает о конце срока и трафика.
        "$LUA_BIN" "$XP_SELF_DIR/sub.lua" sched </dev/null >/dev/null 2>&1 9>&-
        _su_next=$(xp_kv_get "$SUB_STATE" next_update)
    fi
    [ "$SUB_AUTO_UPDATE" = 1 ] || return 0
    case $_su_next in '' | *[!0-9]*) return 0 ;; esac
    [ "$1" -ge "$_su_next" ] || return 0
    # Задача сама запишет следующий срок; если она не запустится или
    # оборвётся — повтор через SU_RETRY, а не на каждом круге.
    xp_kv_set "$SUB_STATE" next_update $(($1 + SU_RETRY))
    "$SH_BIN" "$XP_SELF_DIR/job.sh" sub-update "su-$1" </dev/null >/dev/null 2>&1 9>&- ||
        xp_kv_set "$SUB_STATE" next_update $(($1 + 60))
}

fo_load() {
    FO_STATE=""
    FO_FAILS=0
    FO_CHECKED=0
    # Поисков подряд, после которых туннель так и не заработал; когда можно искать
    # снова (по xp_uptime); время последнего поиска.
    FO_SEARCHES=0
    FO_NEXT_UP=0
    FO_LAST_SEARCH=0
    # Когда проверять, проходят ли данные (по xp_uptime).
    FO_DATA_UP=0
    FO_SIG=""
    FO_READY=0
    FO_PROBLEM=""
    FO_PROBLEM_UP=0
    [ -r "$FAILOVER_STATE" ] || return 0
    while IFS='=' read -r _k _v; do
        case $_k in
            state) case $_v in *[!a-z_]*) ;; *) FO_STATE=$_v ;; esac ;;
            fails) case $_v in '' | *[!0-9]*) ;; *) FO_FAILS=$_v ;; esac ;;
            checked) case $_v in '' | *[!0-9]*) ;; *) FO_CHECKED=$_v ;; esac ;;
            searches) case $_v in '' | *[!0-9]*) ;; *) FO_SEARCHES=$_v ;; esac ;;
            next_up) case $_v in '' | *[!0-9]*) ;; *) FO_NEXT_UP=$_v ;; esac ;;
            last_search) case $_v in '' | *[!0-9]*) ;; *) FO_LAST_SEARCH=$_v ;; esac ;;
            data_up) case $_v in '' | *[!0-9]*) ;; *) FO_DATA_UP=$_v ;; esac ;;
            sig) case $_v in *[!0-9a-f]*) ;; *) FO_SIG=$_v ;; esac ;;
            ready) [ "$_v" = 1 ] && FO_READY=1 ;;
            problem) case $_v in offline | nocurl) FO_PROBLEM=$_v ;; esac ;;
            problem_up) case $_v in '' | *[!0-9]*) ;; *) FO_PROBLEM_UP=$_v ;; esac ;;
        esac
    done <"$FAILOVER_STATE"
}

fo_save() {
    FO_STATE=$1
    _fs_tmp=$FAILOVER_STATE.tmp.$$
    printf 'state=%s\nchecked=%s\nfails=%s\nsearches=%s\nnext_up=%s\nlast_search=%s\ndata_up=%s\nsig=%s\nready=%s\nproblem=%s\nproblem_up=%s\n' \
        "$1" "$FO_CHECKED" "$FO_FAILS" "$FO_SEARCHES" "$FO_NEXT_UP" "$FO_LAST_SEARCH" "$FO_DATA_UP" "$FO_SIG" "$FO_READY" \
        "$FO_PROBLEM" "$FO_PROBLEM_UP" >"$_fs_tmp" && mv -f "$_fs_tmp" "$FAILOVER_STATE"
}

# Может ли автопереключение что-то сделать: текущий сервер есть в списке, есть
# другие серверы для автовыбора, в конфиге нет ручных настроек? Если нет,
# туннель не проверяется — проверки только тратили бы трафик. Lua запускается,
# только когда изменился конфиг Xray или файлы со списком (сверка по md5).
fo_ready() {
    _fr_sig=$(md5sum "$XRAY_CONFIG" "$SUB_FILE" "$OWN_FILE" "$SUB_PREFS" "$SUB_ACTIVE" 2>/dev/null | md5sum 2>/dev/null)
    _fr_sig=${_fr_sig%% *}
    if [ -z "$_fr_sig" ] || [ "$_fr_sig" != "$FO_SIG" ]; then
        if "$LUA_BIN" "$XP_SELF_DIR/sub.lua" can-failover </dev/null >/dev/null 2>&1 9>&-; then
            FO_READY=1
        else
            FO_READY=0
        fi
        FO_SIG=$_fr_sig
        # Возможно, сервер уже другой.
        FO_DATA_UP=0
    fi
    [ "$FO_READY" = 1 ]
}

# Серверы ни при чём, проверить их нельзя: offline — нет интернета у самого
# роутера, nocurl — не работает curl. Событие — одно на всё время проблемы:
# сравнивать с прошлым состоянием нельзя, между проверками оно меняется
# (suspect, busy…), и журнал заполнялся бы повторами.
# fo_problem offline|nocurl "по-русски" "in English"
fo_problem() {
    FO_FAILS=0
    if [ "$FO_PROBLEM" != "$1" ]; then
        FO_PROBLEM=$1
        FO_PROBLEM_UP=$(xp_uptime)
        xp_guard_event "автопереключение: $2" "failover: $3"
    fi
    fo_save "$1"
}

fo_problem_nocurl() {
    fo_problem nocurl "не запускается curl — проверять серверы нечем, серверы не переключаю. Проверьте по SSH: $CURL_BIN --version" \
        "curl does not start, so servers cannot be checked and are not switched. Check over SSH: $CURL_BIN --version"
}

# Проблема прошла. Сколько она длилась — по времени работы роутера, а не по часам.
fo_problem_over() {
    [ -n "$FO_PROBLEM" ] || return 0
    xp_span $(($(xp_uptime) - FO_PROBLEM_UP))
    _fp_span=$XP_T
    if [ "$FO_PROBLEM" = offline ]; then
        xp_guard_event "автопереключение: интернет у роутера снова есть (не было около $_fp_span) — проверки продолжаются" \
            "failover: the router has internet again (it was down for about $_fp_span), checks continue"
    else
        xp_guard_event "автопереключение: curl снова работает — проверки продолжаются" \
            "failover: curl works again, checks continue"
    fi
    FO_PROBLEM=""
    FO_PROBLEM_UP=0
}

# Пауза после поиска номер $1, секунд. Поиск и сам занимает до пары минут, и перед
# следующим туннель проверяется дважды, поэтому после первого паузы нет.
fo_pause() {
    case $1 in
        1) echo 0 ;;
        2) echo 300 ;;
        3) echo 600 ;;
        4) echo 1200 ;;
        *) echo 1800 ;;
    esac
}

# Туннель работает: следующий поиск, если понадобится, начнётся без паузы.
fo_reset() {
    # Этот файл остаётся, только если последний поиск не удался (об удачном сообщила сама
    # задача).
    if [ -f "$SCOUT_TRIED" ]; then
        rm -f "$SCOUT_TRIED"
        xp_guard_event "автопереключение: туннель снова работает — проверки продолжаются" \
            "failover: the tunnel works again, checks continue"
    fi
    FO_FAILS=0
    FO_SEARCHES=0
    FO_NEXT_UP=0
}

# Туннель работает, но через запасной сервер: не пора ли вернуться на выбранный? Решает
# lib/back.lua, на выбранном сервере (файла нет) она не запускается.
fo_back() {
    [ -f "$SUB_MAIN" ] && [ "$SUB_AUTO_RETURN" = 1 ] || return 0
    _fb_up=$(xp_kv_get "$RETURN_STATE" up)
    case $_fb_up in '' | *[!0-9]*) ;; *) [ $((_fo_up - _fb_up)) -ge "$BACK_EVERY" ] || return 0 ;; esac
    "$LUA_BIN" "$XP_SELF_DIR/scout.lua" back </dev/null >/dev/null 2>&1 9>&- || return 0
    "$SH_BIN" "$XP_SELF_DIR/job.sh" failback "fb-$_fo_now" </dev/null >/dev/null 2>&1 9>&- || :
}

# Проверить туннель и при необходимости запустить поиск рабочего сервера.
# Второй аргумент 1 — проверить сейчас, не дожидаясь FAILOVER_INTERVAL.
fo_check() {
    _fo_now=$1
    if [ "$(fo_interval)" = 0 ] || [ "$SUB_AUTO_SWITCH" != 1 ]; then
        FO_FAILS=0
        [ "$FO_STATE" = off ] || fo_save off
        return 0
    fi
    # После неудачной проверки следующая — на ближайшем круге. Прошлая проверка
    # «в будущем» — часы перевели назад: ждать этого времени нельзя.
    _fo_age=$((_fo_now - FO_CHECKED))
    if [ "${2:-0}" = 0 ] && [ "$FO_FAILS" = 0 ] && [ "$_fo_age" -ge 0 ] && [ "$_fo_age" -lt "$(fo_interval)" ]; then
        return 0
    fi
    # Идёт операция панели — она сама управляет Xray (только общий режим flock).
    if ! "$FLOCK_BIN" -n -s "$LOCK_FILE" true 2>/dev/null 9>&-; then
        fo_save busy
        return 0
    fi
    xp_scout_reap
    # Xray не работает — это дело сторожа Xray, сервер тут ни при чём.
    if ! xp_xray_pid >/dev/null || ! xp_listening; then
        FO_FAILS=0
        fo_save idle
        return 0
    fi
    # Переключать всё равно нельзя (причину показывает вкладка «Серверы»).
    if ! fo_ready; then
        FO_FAILS=0
        fo_save na
        return 0
    fi
    FO_CHECKED=$_fo_now
    _fo_up=$(xp_uptime)
    _fo_stalls=0
    xp_probe_socks
    _fo_rc=$?
    if [ "$_fo_rc" = 0 ] && [ "$_fo_up" -ge "$FO_DATA_UP" ]; then
        if xp_probe_data; then
            FO_DATA_UP=$((_fo_up + FO_DATA_EVERY))
        else
            _fo_stalls=1
            _fo_rc=1
        fi
    fi
    case $_fo_rc in
        0)
            fo_problem_over
            fo_reset
            fo_save ok
            fo_back
            return 0
            ;;
        2)
            fo_problem_nocurl
            return 0
            ;;
    esac
    FO_FAILS=$((FO_FAILS + 1))
    # Недавний поиск ничего не нашёл — следующий ещё не скоро.
    if [ "$_fo_up" -lt "$FO_NEXT_UP" ]; then
        fo_save waiting
        return 0
    fi
    # Интернета не было и в прошлый раз — сразу узнать, вернулся ли он.
    if [ "$FO_FAILS" -lt "$FO_FAILS_NEEDED" ] && [ "$FO_PROBLEM" != offline ]; then
        fo_save suspect
        return 0
    fi
    xp_probe_direct
    case $? in
        0) fo_problem_over ;;
        2)
            fo_problem_nocurl
            return 0
            ;;
        *)
            # Проверочные сайты напрямую не открываются, но в сети оператора могут работать
            # только отдельные адреса. Отвечает хоть один сервер списка — искать есть где.
            if ! "$LUA_BIN" "$XP_SELF_DIR/scout.lua" any </dev/null >/dev/null 2>&1 9>&-; then
                fo_problem offline "сайты не открываются и напрямую — у роутера нет интернета, серверы не переключаю" \
                    "sites do not open directly either: the router has no internet, servers are not switched"
                return 0
            fi
            fo_problem_over
            ;;
    esac
    # Интернет только что вернулся: дать туннелю подняться и проверить ещё раз.
    if [ "$FO_FAILS" -lt "$FO_FAILS_NEEDED" ]; then
        fo_save suspect
        return 0
    fi
    # Состояние — до запуска задачи: по числу поисков она решает, писать ли событие.
    FO_SEARCHES=$((FO_SEARCHES + 1))
    fo_save switching
    # job.sh сам берёт блокировку; занято — повторить при следующей проверке.
    if "$SH_BIN" "$XP_SELF_DIR/job.sh" failover "fo-$_fo_now" </dev/null >/dev/null 2>&1 9>&-; then
        FO_LAST_SEARCH=$_fo_now
        FO_NEXT_UP=$((_fo_up + $(fo_pause "$FO_SEARCHES")))
        FO_FAILS=0
        # Одно событие на всё время, пока связи нет.
        if [ "$FO_SEARCHES" = 1 ] && [ "$_fo_stalls" = 1 ]; then
            xp_guard_event "автопереключение: сервер отвечает, но соединение через него замирает — ищу другой" \
                "failover: the server responds, but connections through it stall; looking for another one"
        elif [ "$FO_SEARCHES" = 1 ]; then
            xp_guard_event "автопереключение: сервер не отвечает — ищу работающий" \
                "failover: the server is not responding, looking for a working one"
        fi
        fo_save switching
    else
        FO_SEARCHES=$((FO_SEARCHES - 1))
        fo_save busy
    fi
}

# Один круг для списка серверов. $1 = 1 — проверить туннель сразу.
sub_tick() {
    [ -f "$SUB_FILE" ] || [ -f "$OWN_FILE" ] || return 0
    _st_now=$(xp_now)
    sub_prefs
    [ ! -f "$SUB_FILE" ] || su_check "$_st_now"
    fo_check "$_st_now" "${1:-0}"
}

# --- Новые версии панели ------------------------------------------------------

# Промежутки — по времени работы роутера: часы после включения отстают.
up_tick() {
    [ "$UPDATE_CHECK_HOURS" -gt 0 ] || return 0
    _ut_now=$(xp_uptime)
    [ "$_ut_now" -ge "$UP_FIRST" ] || return 0
    _ut_last=$(xp_kv_get "$UPDATE_SCHED" tried)
    case $_ut_last in
        '' | *[!0-9]*) ;;
        *)
            _ut_wait=$((UPDATE_CHECK_HOURS * 3600))
            [ "$(xp_kv_get "$UPDATE_SCHED" ok)" = 1 ] || _ut_wait=$UP_RETRY
            [ $((_ut_now - _ut_last)) -ge "$_ut_wait" ] || return 0
            ;;
    esac
    # Идёт операция панели (возможно, её же обновление) — в следующий раз.
    "$FLOCK_BIN" -n -s "$LOCK_FILE" true 2>/dev/null 9>&- || return 0
    xp_update_check "auto-$_ut_now" /dev/null
}

# --- Связь самого роутера: облако KeenDNS и DNS -------------------------------

# Проверка ждёт ответов из сети, иногда до минуты, поэтому идёт в фоне: сторож Xray и
# автопереключение её не ждут. UL_PID — она идёт, UL_SOON=1 — следующая нужна скоро, UL_NEXT —
# не раньше этого времени (по xp_uptime), UL_BAD — сколько подряд не закончились.
UL_PID=""
UL_SOON=0
UL_NEXT=0
UL_BAD=0

# Проверка закончилась: события — в журнал.
ul_done() {
    UL_PID=""
    UL_SOON=0
    _ue_end=0
    while IFS= read -r _ue_line; do
        case $_ue_line in
            'event '*) xp_guard_event "${_ue_line#event }" ;;
            end) _ue_end=1 ;;
            'end soon')
                _ue_end=1
                UL_SOON=1
                ;;
        esac
    done 2>/dev/null <"$UPLINK_OUT"
    rm -f "$UPLINK_OUT"
    if [ "$_ue_end" = 1 ]; then
        UL_BAD=0
        return 0
    fi
    # Проверка не работает — нельзя оставлять связь роутера на VPN без присмотра.
    UL_BAD=$((UL_BAD + 1))
    [ "$UL_BAD" != 3 ] || xp_uplink_off
}

ul_tick() {
    [ "$UPLINK_INTERVAL" -gt 0 ] || return 0
    if [ -n "$UL_PID" ]; then
        kill -0 "$UL_PID" 2>/dev/null && return 0
        ul_done
    fi
    _ul_now=$(xp_uptime)
    if [ "$UL_SOON" = 0 ] && [ "$_ul_now" -lt "$UL_NEXT" ]; then return 0; fi
    # Идёт операция панели: туннель может не отвечать как раз из-за неё.
    if ! "$FLOCK_BIN" -n -s "$LOCK_FILE" true 2>/dev/null 9>&-; then
        UL_SOON=1
        return 0
    fi
    UL_NEXT=$((_ul_now + $(ul_interval)))
    "$LUA_BIN" "$XP_SELF_DIR/uplink.lua" tick </dev/null >"$UPLINK_OUT" 2>/dev/null 9>&- &
    UL_PID=$!
}

# Ждать следующего круга. Пока идёт проверка связи роутера или она скоро понадобится —
# короткими шагами, остальные проверки ждут своего времени.
lg_wait() {
    _lw_left=$LG_INTERVAL
    while [ "$_lw_left" -gt 0 ]; do
        _lw_nap=$_lw_left
        if [ -n "$UL_PID" ]; then
            [ "$_lw_nap" -le 5 ] || _lw_nap=5
        elif [ "$UL_SOON" = 1 ]; then
            [ "$_lw_nap" -le 20 ] || _lw_nap=20
        fi
        sleep "$_lw_nap" &
        _sleep_pid=$!
        wait "$_sleep_pid"
        _lw_left=$((_lw_left - _lw_nap))
        ul_tick
    done
}

# --- Запуск -----------------------------------------------------------------

case ${1:-} in
    --once)
        xp_log_trim
        [ "$UPLINK_INTERVAL" -gt 0 ] || xp_uplink_off
        exit 0
        ;;
    --watchdog)
        wd_load
        wd_check
        exit 0
        ;;
    --subscription)
        fo_load
        sub_tick 1
        exit 0
        ;;
    --updates)
        up_tick
        exit 0
        ;;
    --uplink)
        "$LUA_BIN" "$XP_SELF_DIR/uplink.lua" tick </dev/null >"$UPLINK_OUT" 2>/dev/null
        ul_done
        exit 0
        ;;
    --interval)
        lg_interval
        exit 0
        ;;
esac

LG_INTERVAL=$(lg_interval)
# Проверку связи роутера выключили в panel.conf — не оставлять её на VPN.
[ "$UPLINK_INTERVAL" -gt 0 ] || xp_uplink_off
if [ "$LG_INTERVAL" = 0 ]; then
    xp_log_trim
    exit 0
fi
LG_WATCHDOG=$(lg_clamp "$WATCHDOG_INTERVAL")
wd_load
fo_load

_sleep_pid=""
trap '[ -n "$_sleep_pid$UL_PID" ] && kill $_sleep_pid $UL_PID 2>/dev/null; exit 0' HUP INT TERM

while :; do
    # Язык могли сменить в панели (POST /lang): события — на текущем.
    xp_load_lang
    xp_log_trim
    [ "$LG_WATCHDOG" = 0 ] || wd_check
    ul_tick
    sub_tick
    up_tick
    lg_wait
done
