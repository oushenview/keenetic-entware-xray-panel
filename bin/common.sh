#!/bin/sh
# common.sh — общие функции sh-воркеров панели (строгий POSIX sh / BusyBox ash).
# Подключается командой «. common.sh» и сам ничего не выполняет.
#
# Важно: дескриптор 9 держит блокировку flock. Все внешние команды,
# которые могут оставить после себя долгоживущий процесс (S24xray, opkg),
# запускаются с «9>&-», иначе демон xray унаследовал бы блокировку и все
# следующие задачи считали бы панель занятой.
# shellcheck disable=SC2034

XP_KEYS="PANEL_HOST PANEL_PORT PANEL_REALM PANEL_EXTRA_HOSTS SHARE_DIR \
XRAY_BIN XRAY_CONFIG XRAY_INIT XRAY_PIDFILE XRAY_LOG \
XRAY_LOG_MAX_KB XRAY_LOG_KEEP_KB LOG_GUARD_INTERVAL WATCHDOG_INTERVAL \
XRAY_GOMEMLIMIT XRAY_GOGC SOCKS_HOST SOCKS_PORT \
NDMC_BIN PROXY_IFACE PROXY_TUN_DEV CURL_BIN IP_BIN HOSTS_FILE DATE_BIN \
OPKG_BIN OPKG_STATUS OPKG_TMP_DIR FLOCK_BIN SH_BIN \
CHECK_IP_URL CHECK_URL CHECK_TIMEOUT \
APPLY_TIMEOUT UPGRADE_TIMEOUT UPGRADE_SOAK STABLE_SECONDS \
UPGRADE_MIN_FREE_MB RUN_DIR LOCK_FILE PROC_DIR PROFILES_DIR \
SUB_FILE SUB_USER_AGENT LUA_BIN FAILOVER_INTERVAL DIRECT_CHECK_URL DATA_CHECK_URL \
UPDATE_URL UPDATE_CHECK_HOURS UPLINK_INTERVAL"

xp_defaults() {
    PANEL_HOST=192.168.1.1
    PANEL_PORT=8088
    PANEL_REALM=xray-panel
    PANEL_EXTRA_HOSTS=my.keenetic.net
    SHARE_DIR=/opt/share/xray-panel
    XRAY_BIN=/opt/sbin/xray
    XRAY_CONFIG=/opt/etc/xray/config.json
    XRAY_INIT=/opt/etc/init.d/S24xray
    XRAY_PIDFILE=/var/run/opt-xray.pid
    XRAY_LOG=/tmp/opt-xray.log
    XRAY_LOG_MAX_KB=512
    XRAY_LOG_KEEP_KB=64
    LOG_GUARD_INTERVAL=300
    WATCHDOG_INTERVAL=60
    XRAY_GOMEMLIMIT=auto
    XRAY_GOGC=auto
    SOCKS_HOST=127.0.0.1
    SOCKS_PORT=1080
    NDMC_BIN=/bin/ndmc
    PROXY_IFACE=Proxy0
    PROXY_TUN_DEV=t2s0
    CURL_BIN=/opt/bin/curl
    IP_BIN=/opt/sbin/ip
    HOSTS_FILE=/etc/hosts
    DATE_BIN=/opt/bin/date
    OPKG_BIN=/opt/bin/opkg
    OPKG_STATUS=/opt/lib/opkg/status
    OPKG_TMP_DIR=/opt/tmp
    FLOCK_BIN=/opt/bin/flock
    SH_BIN=/bin/sh
    CHECK_IP_URL=https://api.ipify.org
    CHECK_URL=https://www.gstatic.com/generate_204
    CHECK_TIMEOUT=6
    APPLY_TIMEOUT=10
    UPGRADE_TIMEOUT=15
    UPGRADE_SOAK=15
    STABLE_SECONDS=2
    UPGRADE_MIN_FREE_MB=128
    RUN_DIR=/tmp
    LOCK_FILE=/var/run/xray-panel.lock
    PROC_DIR=/proc
    PROFILES_DIR=/opt/etc/xray-panel/profiles
    SUB_FILE=/opt/etc/xray-panel/subscription.json
    SUB_USER_AGENT=xray-panel
    LUA_BIN=/opt/bin/lua5.4
    FAILOVER_INTERVAL=120
    DIRECT_CHECK_URL=https://ya.ru
    DATA_CHECK_URL=https://ajax.googleapis.com/ajax/libs/jquery/3.7.1/jquery.min.js
    UPDATE_URL=https://github.com/oushenview/keenetic-entware-xray-panel/releases/latest/download
    UPDATE_CHECK_HOURS=24
    UPLINK_INTERVAL=60
}

# Разобрать panel.conf как данные (файл не исполняется).
xp_load_conf() {
    _conf=${XRAY_PANEL_CONF:-/opt/etc/xray-panel/panel.conf}
    xp_defaults
    [ -r "$_conf" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line=${_line%"$XP_CR"}
        _line=${_line#"${_line%%[![:space:]]*}"}
        _line=${_line%"${_line##*[![:space:]]}"}
        case $_line in '' | '#'*) continue ;; esac
        case $_line in *=*) ;; *) continue ;; esac
        _key=${_line%%=*}
        _val=${_line#*=}
        case $_key in '' | *[!A-Z0-9_]* | [!A-Z]*) continue ;; esac
        case $_val in
            \"*\") _val=${_val#\"}; _val=${_val%\"} ;;
            \'*\') _val=${_val#\'}; _val=${_val%\'} ;;
        esac
        case " $XP_KEYS " in
            *" $_key "*) eval "$_key=\$_val" ;;
        esac
    done <"$_conf"
}

# Язык сообщений (lib/i18n.lua): файл lang рядом с panel.conf — ru или en.
xp_load_lang() {
    XP_LANG=ru
    [ -n "${XP_CR:-}" ] || XP_CR=$(printf '\r')
    _ll_file=${XRAY_PANEL_CONF:-/opt/etc/xray-panel/panel.conf}
    case $_ll_file in
        */*) _ll_file=${_ll_file%/*}/lang ;;
        *) _ll_file=./lang ;;
    esac
    [ -r "$_ll_file" ] || return 0
    _ll_word=
    read -r _ll_word <"$_ll_file" || :
    case $_ll_word in en | en"$XP_CR") XP_LANG=en ;; esac
}

# Текст на языке панели: xp_t "по-русски" "in English" (без перевода строки).
xp_t() {
    if [ "$XP_LANG" = en ] && [ $# -ge 2 ]; then printf '%s' "$2"; else printf '%s' "$1"; fi
}

# То же в переменную XP_T, без подоболочки: xp_tr "по-русски" "in English".
xp_tr() {
    if [ "$XP_LANG" = en ] && [ $# -ge 2 ]; then XP_T=$2; else XP_T=$1; fi
}

# Привести числовую настройку к числу (иначе — значение по умолчанию).
xp_num() {
    eval "_v=\${$1}"
    case $_v in '' | *[!0-9]*) eval "$1=\$2" ;; esac
}

# Вывести все настройки (для тестов согласованности с lib/conf.lua).
xp_print_conf() {
    for _k in $XP_KEYS; do
        eval "_v=\${$_k}"
        printf '%s=%s\n' "$_k" "$_v"
    done
}

# 127.0.0.1 1080 -> 0100007F:0438 (формат /proc/net/tcp). Ядро печатает
# адрес как число в порядке байтов процессора: на little-endian (mipsel,
# aarch64) — 0100007F, на big-endian MIPS — 7F000001; порт — всегда 0438.
# Третий аргумент be — вариант для big-endian.
xp_hex_endpoint() {
    _ip=$1
    _port=$2
    _he_order=${3:-le}
    _old_ifs=$IFS
    IFS=.
    # shellcheck disable=SC2086
    set -- $_ip
    IFS=$_old_ifs
    [ $# -eq 4 ] || return 1
    if [ "$_he_order" = be ]; then
        printf '%02X%02X%02X%02X:%04X' "$1" "$2" "$3" "$4" "$_port"
    else
        printf '%02X%02X%02X%02X:%04X' "$4" "$3" "$2" "$1" "$_port"
    fi
}

# Объём оперативной памяти роутера, КБ (MemTotal; 0 — не удалось прочитать).
xp_mem_total_kb() {
    _mt=$(sed -n 's/^MemTotal:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$PROC_DIR/meminfo" 2>/dev/null | head -n 1)
    case $_mt in '' | *[!0-9]*) _mt=0 ;; esac
    echo "$_mt"
}

# Лимиты памяти Go для Xray по объёму памяти роутера (как sysinfo.mem_profile
# в Lua). Ядро и KeeneticOS забирают часть памяти, поэтому MemTotal меньше
# номинала: у роутера на 128 МБ — около 120 МБ.
#   до 192 МБ — «128 МБ»: GOMEMLIMIT=24MiB,  GOGC=25
#   до 384 МБ — «256 МБ»: GOMEMLIMIT=64MiB,  GOGC=50
#   больше    — «512 МБ»: GOMEMLIMIT=128MiB, GOGC=100
# Если объём прочитать не удалось — самые осторожные значения.
xp_mem_profile() {
    _mp_kb=$(xp_mem_total_kb)
    if [ "$_mp_kb" -gt 393216 ]; then
        XP_MEM_CLASS=512
        XP_AUTO_GOMEMLIMIT=128MiB
        XP_AUTO_GOGC=100
    elif [ "$_mp_kb" -gt 196608 ]; then
        XP_MEM_CLASS=256
        XP_AUTO_GOMEMLIMIT=64MiB
        XP_AUTO_GOGC=50
    else
        XP_MEM_CLASS=128
        XP_AUTO_GOMEMLIMIT=24MiB
        XP_AUTO_GOGC=25
    fi
}

xp_init() {
    PATH="${PATH:+$PATH:}/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    export PATH
    # KeeneticOS при загрузке роутера запускает сервисы Entware с LD_BIND_NOW=1
    # (по SSH этой переменной нет). С ней загрузчик требует сразу все функции
    # библиотек, и curl новее своей libcurl — opkg ставит их порознь — не
    # запускается вовсе (код 127), хотя без неё работает.
    unset LD_BIND_NOW
    umask 077
    XP_CR=$(printf '\r')
    XP_ESC=$(printf '\033')
    xp_load_conf
    xp_load_lang
    for _k in XRAY_LOG_MAX_KB XRAY_LOG_KEEP_KB LOG_GUARD_INTERVAL WATCHDOG_INTERVAL SOCKS_PORT \
        CHECK_TIMEOUT APPLY_TIMEOUT UPGRADE_TIMEOUT UPGRADE_SOAK STABLE_SECONDS UPGRADE_MIN_FREE_MB \
        FAILOVER_INTERVAL UPDATE_CHECK_HOURS UPLINK_INTERVAL; do
        eval "_d=\$(xp_defaults; echo \"\${$_k}\")"
        xp_num "$_k" "$_d"
    done
    # Иначе обрезанный журнал сразу снова «больше лимита».
    [ "$XRAY_LOG_KEEP_KB" -lt "$XRAY_LOG_MAX_KB" ] || XRAY_LOG_KEEP_KB=$((XRAY_LOG_MAX_KB / 2))
    # auto — лимиты памяти Xray по объёму памяти роутера.
    xp_mem_profile
    case $XRAY_GOMEMLIMIT in '' | auto) XRAY_GOMEMLIMIT=$XP_AUTO_GOMEMLIMIT ;; esac
    case $XRAY_GOGC in '' | auto) XRAY_GOGC=$XP_AUTO_GOGC ;; esac
    JOB_STATE=$RUN_DIR/xray-panel-job.json
    JOB_LOG=$RUN_DIR/xray-panel-job.log
    CORE_CHECK=$RUN_DIR/xray-panel-core-check.json
    VERSION_CACHE=$RUN_DIR/xray-panel-version.cache
    SOCKS_HEX=$(xp_hex_endpoint "$SOCKS_HOST" "$SOCKS_PORT") || SOCKS_HEX=
    SOCKS_HEX_BE=$(xp_hex_endpoint "$SOCKS_HOST" "$SOCKS_PORT" be) || SOCKS_HEX_BE=
    WATCHDOG_STATE=$RUN_DIR/xray-panel-watchdog.state
    WATCHDOG_LOG=$RUN_DIR/xray-panel-watchdog.log
    # Подписка (lib/sub.lua): выбор пользователя рядом с файлом подписки,
    # состояние обновления и автопереключения — в оперативной памяти.
    SUB_PREFS=${SUB_FILE%/*}/subscription.prefs
    SUB_ACTIVE=${SUB_FILE%/*}/subscription.active
    # Выбранный пользователем сервер — есть, только пока работает запасной (lib/back.lua).
    SUB_MAIN=${SUB_FILE%/*}/subscription.main
    RETURN_STATE=$RUN_DIR/xray-panel-return.state
    SUB_STATE=$RUN_DIR/xray-panel-sub.state
    FAILOVER_STATE=$RUN_DIR/xray-panel-failover.state
    # Что возвращено из резервной копии и когда (по xp_uptime): config, core — сторож,
    # panel, packages — S85xray-panel после прерванного обновления.
    REPAIR_STATE=$RUN_DIR/xray-panel-repair.state
    # Когда в последний раз проверялись обновления панели (см. xp_update_check).
    UPDATE_SCHED=$RUN_DIR/xray-panel-update.sched
    # Вывод проверки связи роутера (bin/uplink.lua), пока сторож его не прочитал.
    UPLINK_OUT=$RUN_DIR/xray-panel-uplink.out
    # Есть, пока последний запуск Xray сторожем — неудачный (см. log-guard.sh).
    WATCHDOG_FAILED=$RUN_DIR/xray-panel-watchdog.failed
    # Свои серверы пользователя (lib/servers.lua) и поиск рабочего сервера
    # (lib/scout.lua): PID временного Xray и серверы, которые не заработали.
    OWN_FILE=${SUB_FILE%/*}/servers.json
    SCOUT_PIDFILE=$RUN_DIR/xray-panel-scout.pid
    SCOUT_TRIED=$RUN_DIR/xray-panel-scout.tried
    SCOUT_PID=""
    XP_TAB=$(printf '\t')
    JOB_ID=${JOB_ID:-}
    JOB_KIND=${JOB_KIND:-}
    JOB_STEPS=""
    JOB_STARTED=0
    JOB_FINISHED=0
    XP_CUR_STEP=""
    XP_FAILED_STEP=""
}

xp_now() {
    date +%s
}

# Сколько секунд работает роутер (0 — не удалось узнать). Для промежутков
# времени надёжнее часов: после отключения питания часы отстают, пока роутер
# не сверит время по сети, а потом прыгают вперёд.
xp_uptime() {
    _up=
    read -r _up 2>/dev/null <"$PROC_DIR/uptime" || :
    _up=${_up%%.*}
    case $_up in '' | *[!0-9]*) _up=0 ;; esac
    echo "$_up"
}

# Промежуток времени словами — в XP_T: xp_span СЕКУНДЫ.
xp_span() {
    _sp_m=$((($1 + 30) / 60))
    [ "$_sp_m" -gt 0 ] || _sp_m=1
    if [ "$_sp_m" -lt 60 ]; then
        xp_tr "$_sp_m мин" "$_sp_m min"
    elif [ "$_sp_m" -lt 1440 ]; then
        xp_tr "$((_sp_m / 60)) ч $((_sp_m % 60)) мин" "$((_sp_m / 60)) h $((_sp_m % 60)) min"
    else
        xp_tr "$((_sp_m / 1440)) д $((_sp_m % 1440 / 60)) ч" "$((_sp_m / 1440)) d $((_sp_m % 1440 / 60)) h"
    fi
}

# Дождаться, пока файл $1 окажется на накопителе. Новый файл до 30 секунд
# живёт только в памяти: пропади питание — он остался бы пустым.
# fsync есть в BusyBox; без него — sync (все диски сразу).
xp_fsync() {
    if command -v fsync >/dev/null 2>&1; then
        fsync "$1" 2>/dev/null
    else
        sync 2>/dev/null
    fi
    return 0
}

# Запись в журнал задачи: xp_log "по-русски" ["in English"].
xp_log() {
    xp_tr "$1" "${2:-$1}"
    printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$XP_T" >>"$JOB_LOG"
}

# Фильтр секретов и ANSI-цветов для вывода команд (stdin -> stdout).
xp_redact() {
    sed -E \
        -e "s/${XP_ESC}\\[[0-9;]*[A-Za-z]//g" \
        -e 's#(vless|vmess|trojan|ss|hysteria2|hy2|tuic)://[^[:space:]"<>]+#\1://***#g' \
        -e 's/("(id|password|pass|publicKey|privateKey|shortId|mldsa65Verify|mldsa65Seed|seed)"[[:space:]]*:[[:space:]]*")[^"]*"/\1***"/g' \
        -e 's/("(id|password|pass|publicKey|privateKey|shortId|mldsa65Verify|mldsa65Seed|seed)"[[:space:]]*:[[:space:]]*)[^[:space:]"{[][^[:space:],]*/\1***/g' \
        -e 's/([?&](pbk|sid|pqv|password)=)[^&[:space:]"]*/\1***/g' \
        -e 's/([0-9a-fA-F]{4})[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{8}([0-9a-fA-F]{4})/\1…\2/g' \
        -e 's/[A-Za-z0-9_-]{64,}/***/g' \
        -e 's/(^|[^A-Za-z0-9_-])[A-Za-z0-9_-]{43}([^A-Za-z0-9_-]|$)/\1***\2/g'
}

# Журнал Xray лежит в tmpfs, то есть в оперативной памяти: больше
# XRAY_LOG_MAX_KB — оставить последние XRAY_LOG_KEEP_KB. Файл переписывается
# на месте (тот же inode): Xray держит его открытым на дозапись.
xp_log_trim() {
    [ -f "$XRAY_LOG" ] || return 0
    _lt_size=$(wc -c <"$XRAY_LOG" 2>/dev/null | tr -d ' ')
    case $_lt_size in '' | *[!0-9]*) return 0 ;; esac
    [ "$_lt_size" -gt $((XRAY_LOG_MAX_KB * 1024)) ] || return 0
    _lt_tmp=$XRAY_LOG.guard.$$
    # Первая строка обрезка неполная: в ней может не хватать и половины буквы.
    if tail -c $((XRAY_LOG_KEEP_KB * 1024)) "$XRAY_LOG" 2>/dev/null | sed 1d >"$_lt_tmp"; then
        cat "$_lt_tmp" >"$XRAY_LOG"
        xp_tr "журнал превысил $XRAY_LOG_MAX_KB КБ и обрезан до последних $XRAY_LOG_KEEP_KB КБ" \
            "the log exceeded $XRAY_LOG_MAX_KB KB and was trimmed to the last $XRAY_LOG_KEEP_KB KB"
        printf '[xray-panel] %s: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$XP_T" >>"$XRAY_LOG"
    fi
    rm -f "$_lt_tmp"
}

# Выполнить команду; её вывод — в журнал задачи через фильтр секретов.
xp_run() {
    _tmp=$RUN_DIR/xray-panel-cmd.$$
    "$@" >"$_tmp" 2>&1 9>&-
    _rc=$?
    xp_redact <"$_tmp" >>"$JOB_LOG"
    rm -f "$_tmp"
    return "$_rc"
}

# Экранирование строки для JSON.
xp_json_str() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\000-\037'
}

xp_steps() {
    JOB_STEPS=$1
}

xp_steps_add() {
    case " $JOB_STEPS " in
        *" $1 "*) ;;
        *) JOB_STEPS="$JOB_STEPS $1" ;;
    esac
}

# Записать состояние задачи атомарно: status step message [доп. JSON-поля].
xp_state() {
    _status=$1
    _step=$2
    _msg=$3
    _extra=${4:-}
    XP_CUR_STEP=$_step
    _steps_json=""
    for _s in $JOB_STEPS; do
        _steps_json="$_steps_json${_steps_json:+,}\"$_s\""
    done
    _tmp=$JOB_STATE.tmp.$$
    {
        printf '{"id":"%s","kind":"%s","status":"%s","step":"%s","steps":[%s],' \
            "$JOB_ID" "$JOB_KIND" "$_status" "$_step" "$_steps_json"
        printf '"started":%s,"updated":%s,"finished":%s,"message":"%s"' \
            "$JOB_STARTED" "$(xp_now)" "$JOB_FINISHED" "$(xp_json_str "$_msg")"
        if [ -n "$XP_FAILED_STEP" ]; then printf ',"failed_step":"%s"' "$XP_FAILED_STEP"; fi
        if [ -n "$_extra" ]; then printf ',%s' "$_extra"; fi
        printf '}\n'
    } >"$_tmp" && mv -f "$_tmp" "$JOB_STATE"
}

# Сначала журнал, потом состояние: увидев новый шаг или итог в состоянии,
# интерфейс уже найдёт соответствующую строку в журнале.
# xp_running ШАГ "по-русски" ["in English"]
xp_running() {
    xp_tr "$2" "${3:-$2}"
    _xr_msg=$XP_T
    xp_log "$_xr_msg"
    xp_state running "$1" "$_xr_msg"
}

# xp_finish ИТОГ ШАГ "по-русски" ["in English"] [доп. JSON-поля]
xp_finish() {
    JOB_FINISHED=$(xp_now)
    xp_tr "$3" "${4:-$3}"
    _xf_msg=$XP_T
    xp_log "ИТОГ: $_xf_msg" "RESULT: $_xf_msg"
    xp_state "$1" "$2" "$_xf_msg" "${5:-}"
}

# Это рабочий демон xray (а не `xray run -test`, `xray version` или временный Xray,
# которым панель проверяет серверы)?
xp_is_daemon() {
    _comm=
    read -r _comm <"$PROC_DIR/$1/comm" 2>/dev/null || [ -n "$_comm" ] || return 1
    [ "$_comm" = xray ] || return 1
    _args=$(tr '\000' ' ' <"$PROC_DIR/$1/cmdline" 2>/dev/null) || return 1
    [ -n "$_args" ] || return 1
    case " $_args " in
        *" -test "* | *" --test "* | *" version "* | *" -version "* | *"/xray-panel-scout."*) return 1 ;;
    esac
    return 0
}

# PID работающего Xray: PID-файл, иначе поиск по /proc.
xp_xray_pid() {
    if [ -r "$XRAY_PIDFILE" ]; then
        _pid=
        read -r _pid <"$XRAY_PIDFILE" 2>/dev/null || [ -n "$_pid" ]
        case $_pid in '' | *[!0-9]*) _pid= ;; esac
        if [ -n "$_pid" ] && xp_is_daemon "$_pid"; then
            echo "$_pid"
            return 0
        fi
    fi
    for _d in "$PROC_DIR"/[0-9]*; do
        [ -d "$_d" ] || continue
        _pid=${_d##*/}
        case $_pid in *[!0-9]*) continue ;; esac
        if xp_is_daemon "$_pid"; then
            echo "$_pid"
            return 0
        fi
    done
    return 1
}

# Слушает ли кто-то адрес (LISTEN = 0A в /proc/net/tcp). $1 и $2 — адрес:порт в обоих
# порядках байтов (см. xp_hex_endpoint).
xp_port_open() {
    grep -qiE "^ *[0-9]+: ($1|$2) [0-9A-Fa-f]{8}:[0-9A-Fa-f]{4} 0A " "$PROC_DIR/net/tcp" 2>/dev/null
}

# Слушает ли кто-то SOCKS-порт рабочего Xray.
xp_listening() {
    [ -n "$SOCKS_HEX" ] || return 1
    xp_port_open "$SOCKS_HEX" "$SOCKS_HEX_BE"
}

# Шаг ожидания: 0.5 с, если sleep понимает дроби (не POSIX), иначе 1 с.
xp_step_init() {
    if [ -z "${XP_STEP:-}" ]; then
        if sleep 0.1 2>/dev/null; then
            XP_STEP=0.5
            XP_PER_SEC=2
        else
            XP_STEP=1
            XP_PER_SEC=1
        fi
    fi
}

# Ждать до $1 секунд: процесс жив И порт слушается, затем убедиться,
# что процесс пережил STABLE_SECONDS.
xp_wait_healthy() {
    xp_step_init
    _max=$(($1 * XP_PER_SEC))
    _i=0
    _seen_pid=""
    while [ "$_i" -le "$_max" ]; do
        if _pid=$(xp_xray_pid); then
            _seen_pid=$_pid
            if xp_listening; then
                sleep "$STABLE_SECONDS"
                if _pid2=$(xp_xray_pid) && [ "$_pid2" = "$_pid" ] && xp_listening; then
                    xp_log "Xray работает: PID $_pid, порт $SOCKS_HOST:$SOCKS_PORT слушается" \
                        "Xray is running: PID $_pid, port $SOCKS_HOST:$SOCKS_PORT is listening"
                    return 0
                fi
                xp_log "Xray запустился, но завершился в первые секунды работы" "Xray started but exited within the first seconds"
                return 1
            fi
        fi
        sleep "$XP_STEP"
        _i=$((_i + 1))
    done
    if [ -n "$_seen_pid" ]; then
        xp_log "Процесс Xray есть (PID $_seen_pid), но порт $SOCKS_HOST:$SOCKS_PORT не слушается" \
            "The Xray process exists (PID $_seen_pid), but port $SOCKS_HOST:$SOCKS_PORT is not listening"
    else
        xp_log "Процесс Xray не найден" "Xray process not found"
    fi
    return 1
}

# Наблюдать $1 секунд: тот же PID жив и порт слушается.
xp_soak() {
    _left=$1
    _pid0=$(xp_xray_pid) || return 1
    while [ "$_left" -gt 0 ]; do
        sleep 1
        _left=$((_left - 1))
        if ! _p=$(xp_xray_pid); then
            xp_log "Xray завершился во время наблюдения" "Xray exited during the observation period"
            return 1
        fi
        if [ "$_p" != "$_pid0" ]; then
            xp_log "PID Xray сменился ($_pid0 -> $_p): процесс перезапускался" "The Xray PID changed ($_pid0 -> $_p): the process restarted"
            return 1
        fi
        if ! xp_listening; then
            xp_log "Порт $SOCKS_HOST:$SOCKS_PORT перестал слушаться" "Port $SOCKS_HOST:$SOCKS_PORT stopped listening"
            return 1
        fi
    done
    return 0
}

# Управление сервисом Xray: start | stop | restart.
xp_service() {
    xp_log "Команда: $XRAY_INIT $1" "Command: $XRAY_INIT $1"
    xp_run "$XRAY_INIT" "$1"
}

# Проверка конфига: xray run -test с теми же лимитами памяти, что у S24xray.
# Xray выбирает формат по расширению файла и отклоняет всё, что не .json
# (например config.json.bak), даже с -format json. Такой файл проверяется
# через временную копию в $RUN_DIR (tmpfs; права 600 — umask 077), которая
# сразу удаляется (при прерывании — в xp_on_signal).
xp_xray_test() {
    _bin=${2:-$XRAY_BIN}
    case $1 in
        *.json)
            xp_run env "GOMEMLIMIT=$XRAY_GOMEMLIMIT" "GOGC=$XRAY_GOGC" "$_bin" run -test -c "$1"
            return
            ;;
    esac
    XP_TEST_COPY=$RUN_DIR/xray-panel-check.$$.json
    if ! cp "$1" "$XP_TEST_COPY" 2>>"$JOB_LOG" || ! chmod 600 "$XP_TEST_COPY"; then
        rm -f "$XP_TEST_COPY"
        xp_log "Не удалось сделать временную копию $1 для проверки" "Could not make a temporary copy of $1 for the check"
        return 1
    fi
    xp_log "Xray проверяет только файлы .json — проверяю копию ${1##*/}" "Xray checks only .json files, so a copy of ${1##*/} is checked"
    xp_run env "GOMEMLIMIT=$XRAY_GOMEMLIMIT" "GOGC=$XRAY_GOGC" "$_bin" run -test -c "$XP_TEST_COPY"
    _rc=$?
    rm -f "$XP_TEST_COPY"
    return "$_rc"
}

# Проверить конфиг $1 (ядром $2). Если ядро его отклонило, возможно, дело только
# в прежней записи сервера (settings.vnext): версии Xray после 26.11.9 её не
# понимают. Тогда перевести конфиг в новую запись, проверить ещё раз и заменить
# файл (прежний config.json остаётся как config.json.failed). XP_MIGRATED=1 — файл
# переведён; код — как у xp_xray_test.
xp_xray_test_migrate() {
    XP_MIGRATED=0
    _tm_rc=0
    xp_xray_test "$1" "${2:-$XRAY_BIN}" || _tm_rc=$?
    [ "$_tm_rc" = 23 ] || return "$_tm_rc"
    XP_MIGRATE_TMP=$RUN_DIR/xray-panel-migrate.$$.json
    if "$LUA_BIN" "$XP_SELF_DIR/migrate-config.lua" "$1" "$XP_MIGRATE_TMP" </dev/null >/dev/null 2>&1 9>&-; then
        xp_log "Это ядро не понимает прежнюю запись сервера в конфиге (settings.vnext) — проверяю тот же конфиг в новой записи" \
            "This core does not understand the old way the server is written in the config (settings.vnext); checking the same config written the new way"
        # Прежний рабочий конфиг не выбрасывать: в нём могли быть комментарии.
        if xp_xray_test "$XP_MIGRATE_TMP" "${2:-$XRAY_BIN}" &&
            { [ "$1" != "$XRAY_CONFIG" ] || xp_copy_secure "$1" "$1.failed"; } &&
            xp_install_config "$XP_MIGRATE_TMP" "$1"; then
            xp_log "${1##*/} переведён в новую запись: сервер и настройки те же" \
                "${1##*/} is converted to the new form: the server and settings are the same"
            XP_MIGRATED=1
            _tm_rc=0
        fi
    fi
    rm -f "$XP_MIGRATE_TMP"
    return "$_tm_rc"
}

# Запускается ли ядро $1. Кода 0 мало: пустой или забитый нулями файл (питание
# пропало во время записи) sh «выполняет» как пустой скрипт, и ошибки нет.
xp_core_runs() {
    _cr_tmp=$RUN_DIR/xray-panel-core.$$
    "$1" version >"$_cr_tmp" 2>&1 9>&-
    _rc=$?
    xp_redact <"$_cr_tmp" >>"$JOB_LOG"
    if [ "$_rc" = 0 ] && ! grep -q 'Xray  *v*[0-9]' "$_cr_tmp"; then
        xp_log "${1##*/} — не программа Xray: файл пуст или испорчен" \
            "${1##*/} is not the Xray program: the file is empty or damaged"
        _rc=126
    fi
    rm -f "$_cr_tmp"
    return "$_rc"
}

# Копия файла с правами 600 (временный файл рядом + rename).
xp_copy_secure() {
    _dst_tmp="${2%/*}/.${2##*/}.tmp.$$"
    if cp "$1" "$_dst_tmp" 2>>"$JOB_LOG" && chmod 600 "$_dst_tmp" && xp_fsync "$_dst_tmp" && mv -f "$_dst_tmp" "$2"; then
        return 0
    fi
    rm -f "$_dst_tmp"
    return 1
}

# Копия бинарника с сохранением прав.
xp_copy_bin() {
    _dst_tmp="${2%/*}/.${2##*/}.tmp.$$"
    if cp -p "$1" "$_dst_tmp" 2>>"$JOB_LOG" && xp_fsync "$_dst_tmp" && mv -f "$_dst_tmp" "$2"; then
        return 0
    fi
    rm -f "$_dst_tmp"
    return 1
}

# Атомарно установить конфиг: временное имя без суффикса .json (чтобы
# xray -confdir его не подхватил) и rename на месте.
xp_install_config() {
    _dst_tmp="${2%/*}/.${2##*/}.new"
    # Пакет xray-core каталога конфигов не создаёт.
    if [ ! -d "${2%/*}" ] && mkdir -p "${2%/*}" 2>>"$JOB_LOG"; then
        xp_log "Создан каталог ${2%/*}" "Created directory ${2%/*}"
    fi
    if cp "$1" "$_dst_tmp" 2>>"$JOB_LOG" && chmod 600 "$_dst_tmp" && xp_fsync "$_dst_tmp" && mv -f "$_dst_tmp" "$2"; then
        return 0
    fi
    rm -f "$_dst_tmp"
    return 1
}

xp_md5() {
    if [ -f "$1" ]; then
        md5sum "$1" 2>/dev/null | cut -d' ' -f1
    else
        echo none
    fi
}

# Свободное место (КБ) на разделе с каталогом $1.
xp_free_kb() {
    _line=$( (df -Pk "$1" 2>/dev/null || df -k "$1" 2>/dev/null) | tail -n 1)
    # shellcheck disable=SC2086
    set -- $_line
    if [ $# -ge 6 ]; then
        echo "$4"
    elif [ $# -eq 5 ]; then
        echo "$3"
    else
        echo 0
    fi
}

# Версия пакета: только безопасные символы.
xp_clean_version() {
    case $1 in
        *[!0-9A-Za-z.~+_-]*) echo "" ;;
        *) echo "$1" ;;
    esac
}

# opkg update. Он считается неудачным, если не ответил хоть один источник, а у
# пользователя могут быть подключены и чужие (/opt/etc/opkg/*.conf): такой источник
# однажды исчезает и не должен мешать обновлению из Entware. Достаточно, чтобы
# обновились списки источников самого Entware (они — в opkg.conf).
xp_opkg_update() {
    _ou_out=$RUN_DIR/xray-panel-opkg.$$
    xp_opkg update >"$_ou_out" 2>&1 9>&-
    _rc=$?
    xp_redact <"$_ou_out" >>"$JOB_LOG"
    if [ "$_rc" != 0 ]; then
        _ou_ok=0
        while read -r _ou_src _ou_name _; do
            case $_ou_src in src*) ;; *) continue ;; esac
            case $_ou_name in '' | *[!A-Za-z0-9_.-]*) continue ;; esac
            if grep -q "^Updated list of available packages in .*/$_ou_name\$" "$_ou_out"; then
                _ou_ok=1
            else
                _ou_ok=0
                break
            fi
        done 2>/dev/null <"${OPKG_BIN%/bin/*}/etc/opkg.conf"
        if [ "$_ou_ok" = 1 ]; then
            xp_log "Не ответил сторонний источник пакетов (он подключён в ${OPKG_BIN%/bin/*}/etc/opkg/) — списки Entware обновлены, продолжаю" \
                "A third-party package source did not respond (it is connected in ${OPKG_BIN%/bin/*}/etc/opkg/); the Entware lists are updated, continuing"
            _rc=0
        fi
    fi
    rm -f "$_ou_out"
    return "$_rc"
}

# opkg с обычными правами на новые файлы: у задач панели umask 077, а то, что создают
# сценарии пакетов, может понадобиться и программам, которые работают не от root.
xp_opkg() (
    umask 022
    exec "$OPKG_BIN" "$@"
)

xp_opkg_installed() {
    _v=$("$OPKG_BIN" list-installed xray-core 2>/dev/null 9>&- | sed -n 's/^xray-core - \([^ ]*\).*/\1/p' | head -n 1)
    xp_clean_version "$_v"
}

xp_opkg_available() {
    _v=$("$OPKG_BIN" list-upgradable 2>/dev/null 9>&- | sed -n 's/^xray-core - [^ ]* - \([^ ]*\).*/\1/p' | head -n 1)
    xp_clean_version "$_v"
}

# xp_write_core_check УСТАНОВЛЕНА ДОСТУПНА [missing] — missing: пакета xray-core
# нет в opkg (тогда ДОСТУПНА — версия, которую можно установить).
xp_write_core_check() {
    _tmp=$CORE_CHECK.tmp.$$
    _upg=false
    _missing=false
    if [ "${3:-}" = missing ]; then
        _missing=true
    elif [ -n "$2" ]; then
        _upg=true
    fi
    printf '{"time":%s,"installed":"%s","available":"%s","upgradable":%s,"missing":%s}\n' \
        "$(xp_now)" "$1" "$2" "$_upg" "$_missing" >"$_tmp" && mv -f "$_tmp" "$CORE_CHECK"
}

# Есть ли пакет в базе opkg. Файл status читается напрямую: без блокировки
# opkg, которую может держать другой процесс.
xp_pkg_listed() {
    grep -qx "Package: $1" "$OPKG_STATUS" 2>/dev/null
}

# Версия xray-core, которую opkg может установить (после opkg update).
xp_opkg_candidate() {
    _v=$("$OPKG_BIN" list xray-core 2>/dev/null 9>&- | sed -n 's/^xray-core - \([^ ]*\).*/\1/p' | head -n 1)
    xp_clean_version "$_v"
}

# Другие скрипты автозапуска, которые запускают Xray (S99xray, XKeen…): с ними
# свой S24xray запустил бы второй Xray.
xp_other_xray_inits() {
    for _f in "${XRAY_INIT%/*}"/S*; do
        # rc.unslung запускает только исполняемые файлы.
        if [ ! -f "$_f" ] || [ ! -x "$_f" ]; then continue; fi
        [ "$_f" = "$XRAY_INIT" ] && continue
        case ${_f##*/} in S85xray-panel) continue ;; esac
        if grep -qi xray "$_f" 2>/dev/null && grep -q -e '-confdir' -e '-config' -e 'run -c' "$_f" 2>/dev/null; then
            printf '%s ' "${_f##*/}"
        fi
    done
}

# Создать скрипт автозапуска Xray из шаблона etc/S24xray.in. Значения берутся
# из panel.conf (их задаёт администратор) и проверяются, чтобы не испортить
# скрипт. Временное имя начинается с точки — rc.unslung его не запустит.
xp_write_init() {
    _it_tpl=$SHARE_DIR/etc/S24xray.in
    if [ ! -f "$_it_tpl" ]; then
        xp_log "Не найден шаблон $_it_tpl — переустановите панель" "Template $_it_tpl not found: reinstall the panel"
        return 1
    fi
    _it_confdir=${XRAY_CONFIG%/*}
    for _it_v in "$XRAY_BIN" "$_it_confdir" "$XRAY_PIDFILE" "$XRAY_LOG" "$XRAY_GOMEMLIMIT" "$XRAY_GOGC"; do
        case $_it_v in
            '' | *[!A-Za-z0-9_./-]*)
                xp_log "Недопустимое значение для скрипта запуска (panel.conf): $_it_v" "Invalid value for the startup script (panel.conf): $_it_v"
                return 1
                ;;
        esac
    done
    mkdir -p "${XRAY_INIT%/*}" 2>/dev/null
    _it_tmp=${XRAY_INIT%/*}/.${XRAY_INIT##*/}.tmp.$$
    if sed -e "s|@XRAY_BIN@|$XRAY_BIN|g" -e "s|@XRAY_CONFDIR@|$_it_confdir|g" \
        -e "s|@XRAY_PIDFILE@|$XRAY_PIDFILE|g" -e "s|@XRAY_LOG@|$XRAY_LOG|g" \
        -e "s|@XRAY_GOMEMLIMIT@|$XRAY_GOMEMLIMIT|g" -e "s|@XRAY_GOGC@|$XRAY_GOGC|g" -e "s|@LANG@|$XP_LANG|g" \
        "$_it_tpl" >"$_it_tmp" 2>>"$JOB_LOG" && ! grep -q '@[A-Z_]*@' "$_it_tmp" &&
        chmod 755 "$_it_tmp" && xp_fsync "$_it_tmp" && mv -f "$_it_tmp" "$XRAY_INIT"; then
        return 0
    fi
    rm -f "$_it_tmp"
    xp_log "Не удалось записать $XRAY_INIT" "Could not write $XRAY_INIT"
    return 1
}

xp_forget_versions() {
    rm -f "$VERSION_CACHE"
}

# --- Сторож и подписка --------------------------------------------------------

# Событие сторожа: в его журнал (последние 50 строк) и в журнал Xray, чтобы
# событие было видно рядом с причиной (падением Xray, ошибками сервера).
# xp_guard_event "по-русски" ["in English"]
xp_guard_event() {
    xp_tr "$1" "${2:-$1}"
    _ge_msg=$XP_T
    xp_tr "сторож" "watchdog"
    _ge_who=$XP_T
    _ge_ts=$(date '+%Y-%m-%d %H:%M:%S')
    printf '[%s] %s\n' "$_ge_ts" "$_ge_msg" >>"$WATCHDOG_LOG"
    [ -f "$XRAY_LOG" ] && printf '[xray-panel] %s: %s: %s\n' "$_ge_ts" "$_ge_who" "$_ge_msg" >>"$XRAY_LOG"
    _ge_n=$(wc -l <"$WATCHDOG_LOG" 2>/dev/null | tr -d ' ')
    case $_ge_n in '' | *[!0-9]*) _ge_n=0 ;; esac
    if [ "$_ge_n" -gt 100 ]; then
        tail -n 50 "$WATCHDOG_LOG" >"$WATCHDOG_LOG.tmp.$$" && mv -f "$WATCHDOG_LOG.tmp.$$" "$WATCHDOG_LOG"
    fi
}

# Значение из файла key=value (состояния в /tmp, выбор пользователя).
xp_kv_get() {
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1
}

# Записать key=value, сохранив остальные строки (атомарно).
xp_kv_set() {
    _kv_tmp=$1.tmp.$$
    { grep -v "^$2=" "$1" 2>/dev/null; printf '%s=%s\n' "$2" "$3"; } >"$_kv_tmp" && mv -f "$_kv_tmp" "$1"
}

# Запрос curl без вывода: 0 — сайт ответил, 1 — нет, 2 — не работает сам curl
# (не установлен, не запускается или падает): о сети это ничего не говорит.
# 138 — SIGBUS на MIPS (у других процессоров — 135). 60 — сертификат не прошёл проверку,
# но сайт ответил, значит, связь есть: после отключения питания часы роутера отстают,
# пока он не сверит время, и все сертификаты кажутся ему ещё не действующими.
xp_curl() {
    "$CURL_BIN" "$@" </dev/null >/dev/null 2>&1 9>&-
    _cu_rc=$?
    case $_cu_rc in
        0 | 60) return 0 ;;
        126 | 127 | 132 | 134 | 135 | 138 | 139) return 2 ;;
    esac
    return 1
}

# Работает ли туннель через Xray и сервер: хоть один из двух проверочных
# адресов отвечает через SOCKS (любой HTTP-ответ — туннель работает).
# Коды — как у xp_curl.
xp_probe_socks() {
    for _pr_url in "$CHECK_URL" "$CHECK_IP_URL"; do
        xp_curl -s -o /dev/null --max-time "$CHECK_TIMEOUT" \
            --socks5-hostname "$SOCKS_HOST:$SOCKS_PORT" "$_pr_url"
        _pr_rc=$?
        [ "$_pr_rc" = 1 ] || return "$_pr_rc"
    done
    return 1
}

# Проходят ли через туннель данные, а не только короткие ответы: у части серверов
# соединение замирает после первых 16–20 КБ — xp_probe_socks проходит, а сайты не
# открываются. Скачивается 64 КБ (не меньше 40 должны прийти за тройное время ожидания;
# те же числа — в lib/scout.lua). 0 — проходят или проверить не удалось (сам сайт не
# ответил), 1 — соединение замерло. Сертификат не проверяется, см. scout.probe_config.
xp_probe_data() {
    case $DATA_CHECK_URL in http://* | https://*) ;; *) return 0 ;; esac
    _pd_out=$("$CURL_BIN" -k -s -o /dev/null -r 0-65535 --max-time $((CHECK_TIMEOUT * 3)) \
        -w '%{http_code} %{size_download}' --socks5-hostname "$SOCKS_HOST:$SOCKS_PORT" \
        "$DATA_CHECK_URL" </dev/null 2>/dev/null 9>&-)
    # 28 — вышло время, 18, 56, 92 — соединение оборвалось на середине.
    case $? in 28 | 18 | 56 | 92) ;; *) return 0 ;; esac
    _pd_size=${_pd_out#* }
    _pd_size=${_pd_size%%[!0-9]*}
    case $_pd_out in '' | 000*) return 0 ;; esac
    [ "${_pd_size:-0}" -ge 40960 ]
}

# Есть ли интернет у самого роутера (напрямую, мимо Xray): без него
# переключать серверы бесполезно. Запрос HEAD: страница не скачивается.
# Коды — как у xp_curl.
xp_probe_direct() {
    for _pr_url in "$DIRECT_CHECK_URL" "$CHECK_URL"; do
        xp_curl -s -I -o /dev/null --max-time "$CHECK_TIMEOUT" "$_pr_url"
        _pr_rc=$?
        [ "$_pr_rc" = 1 ] || return "$_pr_rc"
    done
    return 1
}

# Больше не вести связь самого роутера (облако KeenDNS, DNS) через VPN: снять правило и
# маршруты, которые ставит lib/uplink.lua (номера — те же). Если она ещё нужна, следующая
# проверка вернёт их.
xp_uplink_drop() {
    "$IP_BIN" rule del iif lo lookup 880 prio 88 2>/dev/null && "$IP_BIN" route flush table 880 2>/dev/null
    return 0
}

# Убрать из /etc/hosts адреса VPN-серверов, записанные на время, пока DNS не отвечает. При поиске
# рабочего сервера не вызывать: без них серверы, заданные именем, не нашлись бы.
xp_hosts_drop() {
    _hd_text=$(cat "$HOSTS_FILE" 2>/dev/null)
    case $_hd_text in
        *"# xray-panel"*) ;;
        *) return 0 ;;
    esac
    _hd_text=$(printf '%s\n' "$_hd_text" | sed '/# xray-panel[[:space:]]*$/d')
    ( printf '%s\n' "$_hd_text" >"$HOSTS_FILE" ) 2>/dev/null
    return 0
}

# Панель больше не следит за связью роутера.
xp_uplink_off() {
    xp_uplink_drop
    xp_hosts_drop
}

# --- Временный Xray: проверка серверов рядом с рабочим (lib/scout.lua) ------------

# Хватит ли памяти на второй Xray. На деле он добавляет до 10 МБ: код программы у него
# общий с рабочим.
xp_scout_memory() {
    _sm_ram=0
    _sm_swap=0
    while read -r _sm_k _sm_v _; do
        case $_sm_k in
            MemAvailable:) _sm_ram=$_sm_v ;;
            SwapFree:) _sm_swap=$_sm_v ;;
        esac
    done 2>/dev/null <"$PROC_DIR/meminfo"
    [ "$_sm_ram" -ge 16384 ] || [ "$_sm_swap" -ge 65536 ]
}

# Запустить временный Xray с конфигом $1 (журнал — $2) и дождаться порта $3.
xp_scout_start() {
    (
        # Не хватит памяти — система завершит этот процесс, а не рабочий Xray.
        { echo 1000 >/proc/self/oom_score_adj; } 2>/dev/null
        exec env "GOMEMLIMIT=$XRAY_GOMEMLIMIT" "GOGC=$XRAY_GOGC" "$XRAY_BIN" run -c "$1"
    ) </dev/null >"$2" 2>&1 9>&- &
    SCOUT_PID=$!
    echo "$SCOUT_PID" >"$SCOUT_PIDFILE"
    xp_step_init
    _sc_le=$(xp_hex_endpoint 127.0.0.1 "$3")
    _sc_be=$(xp_hex_endpoint 127.0.0.1 "$3" be)
    _sc_i=0
    while [ "$_sc_i" -lt $((15 * XP_PER_SEC)) ]; do
        xp_port_open "$_sc_le" "$_sc_be" && return 0
        sleep "$XP_STEP"
        kill -0 "$SCOUT_PID" 2>/dev/null || return 1
        _sc_i=$((_sc_i + 1))
    done
    return 1
}

xp_scout_stop() {
    [ -n "$SCOUT_PID" ] || return 0
    kill "$SCOUT_PID" 2>/dev/null
    xp_step_init
    _sc_i=0
    while [ "$_sc_i" -lt $((5 * XP_PER_SEC)) ] && kill -0 "$SCOUT_PID" 2>/dev/null; do
        sleep "$XP_STEP"
        _sc_i=$((_sc_i + 1))
    done
    kill -9 "$SCOUT_PID" 2>/dev/null
    wait "$SCOUT_PID" 2>/dev/null
    SCOUT_PID=""
    rm -f "$SCOUT_PIDFILE"
}

# Убрать временный Xray и его файлы, если задачу завершила система (не хватило памяти) и
# сама она этого не сделала. Вызывать, только когда операция панели не идёт.
xp_scout_reap() {
    [ -f "$SCOUT_PIDFILE" ] || return 0
    _sc_pid=
    read -r _sc_pid 2>/dev/null <"$SCOUT_PIDFILE" || :
    case $_sc_pid in
        '' | *[!0-9]*) ;;
        *)
            # Под этим номером может работать уже другая программа.
            case $(tr '\000' ' ' 2>/dev/null <"$PROC_DIR/$_sc_pid/cmdline") in
                *"/xray-panel-scout."*) kill "$_sc_pid" 2>/dev/null ;;
            esac
            ;;
    esac
    for _sc_f in "$RUN_DIR"/xray-panel-scout.*; do
        case $_sc_f in "$SCOUT_TRIED") ;; *) rm -f "$_sc_f" ;; esac
    done
}

# --- Обновление панели и пакетов ------------------------------------------------

# Есть ли новая версия панели (bin/update.lua check). Вывод — в файл $2, <id> — $1.
# Когда проверяли и успешно ли — для сторожа, в UPDATE_SCHED; отметка о попытке
# ставится заранее: если не запустится сама Lua, сторож не будет пробовать каждую минуту.
xp_update_check() {
    printf 'tried=%s\nok=0\n' "$(xp_uptime)" >"$UPDATE_SCHED"
    "$LUA_BIN" "$XP_SELF_DIR/update.lua" check "$1" </dev/null >"$2" 2>/dev/null 9>&- || return 1
    printf 'tried=%s\nok=1\n' "$(xp_uptime)" >"$UPDATE_SCHED"
}

# Ответ панели из каталога $1 на GET /status без веб-сервера, прямо через Lua ($3):
# $2 — panel.conf, $4 — адрес:порт панели. Окружение — чистое: у задачи, запущенной
# кнопкой, в нём остались переменные её собственного запроса.
xp_cgi_status() {
    env -i PATH="$PATH" XRAY_PANEL_CONF="$2" REQUEST_METHOD=GET PATH_INFO=/status QUERY_STRING="" \
        SCRIPT_FILENAME="$1/www/cgi-bin/api.lua" HTTP_HOST="$4" \
        "$3" "$1/www/cgi-bin/api.lua" </dev/null 9>&-
}

# Работают ли скрипты панели из каталога $1 (параметры — как у xp_cgi_status). Так
# новая версия проверяется на этом роутере ещё до замены файлов. Причина неудачи —
# в XP_PANEL_ERR.
xp_panel_cgi() {
    XP_PANEL_ERR=""
    _pg_out=$(xp_cgi_status "$@" 2>/dev/null)
    case $_pg_out in
        "Status: 200"*'"ok":true'*) return 0 ;;
    esac
    XP_PANEL_ERR=$(xp_cgi_status "$@" 2>&1 >/dev/null | xp_redact | tail -n 3)
    [ -n "$XP_PANEL_ERR" ] || XP_PANEL_ERR=$(printf '%s\n' "$_pg_out" | xp_redact | tail -n 1 | cut -c1-300)
    return 1
}

# Отвечает ли панель по сети: вход по паролю и запрос /status.
# xp_panel_check АДРЕС ПОРТ ФАЙЛ_HTDIGEST [ВЕРСИЯ] — коды: 0 — отвечает (и версия та),
# 1 — нет, 2 — не работает curl, проверить нечем. Сам пароль не нужен: для Digest
# хватает хэша из htdigest. Он и ответ на запрос пароля — в файле (права 600), а не
# в аргументах curl. Нужны CURL_BIN и RUN_DIR.
xp_panel_check() {
    _pc_uri=/cgi-bin/api.lua/status
    _pc_tmp=$RUN_DIR/xray-panel-self.$$
    _pc_line=$(head -n 1 "$3" 2>/dev/null)
    _pc_user=${_pc_line%%:*}
    _pc_realm=${_pc_line#*:}
    _pc_ha1=${_pc_realm##*:}
    _pc_realm=${_pc_realm%:*}
    _pc_rc=1
    for _pc_n in 1 2 3; do
        [ "$_pc_n" = 1 ] || sleep 2
        "$CURL_BIN" -s -o /dev/null -D "$_pc_tmp" --noproxy '*' --connect-timeout 5 --max-time 20 \
            "http://$1:$2$_pc_uri" </dev/null >/dev/null 2>&1 9>&-
        case $? in
            0) ;;
            126 | 127 | 132 | 134 | 135 | 138 | 139)
                _pc_rc=2
                break
                ;;
            *) continue ;;
        esac
        _pc_nonce=$(tr -d '\r' <"$_pc_tmp" | sed -n 's/^[Ww][Ww][Ww]-[Aa]uthenticate: Digest .*nonce="\([^"]*\)".*/\1/p' | head -n 1)
        [ -n "$_pc_nonce" ] || continue
        _pc_cn=$(printf '%s:%s:%s' "$$" "$(xp_now)" "$_pc_nonce" | md5sum | cut -c1-16)
        _pc_ha2=$(printf 'GET:%s' "$_pc_uri" | md5sum | cut -d' ' -f1)
        _pc_resp=$(printf '%s:%s:00000001:%s:auth:%s' "$_pc_ha1" "$_pc_nonce" "$_pc_cn" "$_pc_ha2" | md5sum | cut -d' ' -f1)
        rm -f "$_pc_tmp"
        (
            umask 077
            printf 'header = "Authorization: Digest username=\\"%s\\", realm=\\"%s\\", nonce=\\"%s\\", uri=\\"%s\\", algorithm=MD5, qop=auth, nc=00000001, cnonce=\\"%s\\", response=\\"%s\\""\n' \
                "$_pc_user" "$_pc_realm" "$_pc_nonce" "$_pc_uri" "$_pc_cn" "$_pc_resp" >"$_pc_tmp"
        )
        _pc_body=$("$CURL_BIN" -s -K "$_pc_tmp" --noproxy '*' --connect-timeout 5 --max-time 30 \
            "http://$1:$2$_pc_uri" </dev/null 2>/dev/null 9>&-)
        case $_pc_body in
            *'"ok":true'*) ;;
            *) continue ;;
        esac
        case $_pc_body in
            *"\"version\":\"${4:+$4\"}"*)
                _pc_rc=0
                break
                ;;
        esac
    done
    rm -f "$_pc_tmp"
    return "$_pc_rc"
}
