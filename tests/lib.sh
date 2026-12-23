#!/bin/sh
# shellcheck disable=SC2034  # переменные используются в подключающих тестах
# lib.sh — общие функции для интеграционных и e2e-тестов (POSIX sh).
#
# Песочница повторяет файловую структуру роутера во временном каталоге:
#   $SB/opt/sbin/xray, $SB/opt/etc/xray/config.json, $SB/opt/etc/init.d/S24xray,
#   $SB/proc (поддельный /proc), $SB/tmp, $SB/var/run, $SB/ctl (управление моками).
# Вместо роутерных программ — моки из tests/mocks (см. комментарии в них).

TESTS_DIR=$(cd "$(dirname "$0")/.." && pwd)
REPO=$(cd "$TESTS_DIR/.." && pwd)
LUA=${LUA:-lua5.4}
FLOCK=$(command -v flock)

T_PASS=0
T_FAIL=0
UUID_TEST=11111111-2222-4333-8444-555555555555
PBK_TEST=AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde
LINK_OLD="vless://$UUID_TEST@old.example.com:443?type=tcp&security=reality&sni=www.example.org&fp=chrome&pbk=$PBK_TEST&sid=6ba8&flow=xtls-rprx-vision#old"
LINK_NEW="vless://$UUID_TEST@new.example.net:8443?type=tcp&security=reality&sni=www.example.org&fp=firefox&pbk=$PBK_TEST&sid=a1b2&flow=xtls-rprx-vision#new"

say() {
    printf '%s\n' "$*"
}

section() {
    printf '\n== %s\n' "$*"
}

ok() {
    T_PASS=$((T_PASS + 1))
    printf '  ✓ %s\n' "$*"
}

bad() {
    T_FAIL=$((T_FAIL + 1))
    printf '  ✗ %s\n' "$*"
}

# check "описание" команда… — пройдено, если команда вернула 0.
check() {
    _desc=$1
    shift
    if "$@"; then ok "$_desc"; else bad "$_desc"; fi
}

assert_eq() {
    if [ "$1" = "$2" ]; then
        ok "$3"
    else
        bad "$3 (ожидалось «$2», получено «$1»)"
    fi
}

assert_contains() {
    case $1 in
        *"$2"*) ok "$3" ;;
        *) bad "$3 (нет «$2» в «$(printf '%s' "$1" | head -c 300)»)" ;;
    esac
}

assert_not_contains() {
    case $1 in
        *"$2"*) bad "$3 (найдено «$2»)" ;;
        *) ok "$3" ;;
    esac
}

finish() {
    printf '\nИтого: пройдено %s, ошибок %s\n' "$T_PASS" "$T_FAIL"
    [ "$T_FAIL" -eq 0 ]
}

# Секретов нет ни в журнале задач, ни в stderr CGI (в конце каждого набора).
check_no_secrets() {
    section "Секреты не утекают"
    check "в журнале задач нет UUID" sh -c "! grep -q '$UUID_TEST' '$SB/tmp/xray-panel-job.log'"
    check "в журнале задач нет ключа" sh -c "! grep -q '$PBK_TEST' '$SB/tmp/xray-panel-job.log'"
    check "в stderr CGI нет UUID" sh -c "! grep -q '$UUID_TEST' '$SB/cgi-stderr.log' 2>/dev/null"
    assert_eq "$(cat "$SB/cgi-stderr.log" 2>/dev/null)" "" "CGI не писал ошибок в stderr"
}

# --- Песочница ---------------------------------------------------------------

install_mock() {
    sed -e "s|@SB@|$SB|g" -e "s|@REPO@|$REPO|g" "$TESTS_DIR/mocks/$1" >"$2"
    chmod 755 "$2"
}

# setup_sandbox dash|busybox
setup_sandbox() {
    VARIANT=${1:-dash}
    SB=$(mktemp -d "${TMPDIR:-/tmp}/xp-sandbox.XXXXXX") || exit 1
    mkdir -p "$SB/opt/sbin" "$SB/opt/bin" "$SB/opt/etc/xray" "$SB/opt/etc/init.d" \
        "$SB/opt/etc/xray-panel" "$SB/opt/lib/opkg" "$SB/opt/tmp" "$SB/var/run" "$SB/tmp" \
        "$SB/proc/net" "$SB/ctl" "$SB/bin"

    case $VARIANT in
        busybox)
            command -v busybox >/dev/null || { say "нет busybox"; exit 1; }
            mkdir -p "$SB/bbin"
            for a in $(busybox --list); do
                case $a in
                    flock | lua*) ;;
                    *) ln -s "$(command -v busybox)" "$SB/bbin/$a" ;;
                esac
            done
            SH_UNDER_TEST=$SB/bbin/sh
            TEST_PATH=$SB/bin:$SB/bbin:$PATH
            ;;
        dash)
            SH_UNDER_TEST=$(command -v dash)
            TEST_PATH=$SB/bin:$PATH
            ;;
        *)
            say "неизвестный вариант: $VARIANT"
            exit 1
            ;;
    esac

    # Как на роутере: /opt/bin/sh — сама оболочка, а /bin/sh (SH_BIN) — обёртка KeeneticOS.
    ln -s "$SH_UNDER_TEST" "$SB/opt/bin/sh"
    install_mock ndm-sh "$SB/bin/ndm-sh"

    printf 'MemTotal:         124000 kB\nMemFree:           9000 kB\nMemAvailable:      36500 kB\nSwapTotal:       1048572 kB\nSwapFree:        1040000 kB\n' >"$SB/proc/meminfo"
    printf '86400.00 160000.00\n' >"$SB/proc/uptime"
    # Накопитель с Entware: ext4 без ошибок (/sys лежит рядом с /proc).
    mkdir -p "$SB/sys/fs/ext4/sda2"
    echo 0 >"$SB/sys/fs/ext4/sda2/errors_count"
    printf 'tmpfs /tmp tmpfs rw,nosuid,nodev,relatime 0 0\n/dev/sda2 %s ext4 rw,noatime,data=ordered 0 0\n' "$SB/opt" >"$SB/proc/mounts"
    printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' >"$SB/proc/net/tcp"
    printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops\n' >"$SB/proc/net/udp"

    install_mock xray "$SB/opt/sbin/xray"
    install_mock xray "$SB/ctl/xray.pkg"
    install_mock S24xray "$SB/opt/etc/init.d/S24xray"
    install_mock opkg "$SB/opt/bin/opkg"
    install_mock ndmc "$SB/bin/ndmc"
    install_mock curl "$SB/opt/bin/curl"
    install_mock fsync "$SB/bin/fsync"
    # Маршруты и DNS роутера: настоящие ip и nslookup этой машины тестам трогать нельзя.
    install_mock ip "$SB/bin/ip"
    install_mock date-set "$SB/bin/date-set"
    install_mock nslookup "$SB/bin/nslookup"
    install_mock uplink-net "$SB/bin/uplink-net"
    # Вместо /etc/hosts этой машины.
    printf '127.0.0.1 localhost\n::1 localhost\n' >"$SB/ctl/hosts"

    "$LUA" "$TESTS_DIR/tools/mkconfig.lua" "$LINK_OLD" >"$SB/opt/etc/xray/config.json" || exit 1
    chmod 600 "$SB/opt/etc/xray/config.json"
    printf 'Package: xray-core\nVersion: 26.10.29-1\nStatus: install user installed\nArchitecture: mipsel-3.4\n\n' >"$SB/opt/lib/opkg/status"
    echo 26.10.29-1 >"$SB/ctl/installed_version"
    printf 'src/gz entware http://bin.entware.net/mipselsf-k3.4\ndest root /\nlists_dir ext /opt/var/opkg-lists\n' >"$SB/opt/etc/opkg.conf"

    PCONF=$SB/opt/etc/xray-panel/panel.conf
    write_panel_conf "$REPO"
}

# write_panel_conf SHARE_DIR [доп. строки]
write_panel_conf() {
    cat >"$PCONF" <<EOF
PANEL_HOST=192.168.1.1
PANEL_PORT=8088
SHARE_DIR=$1
XRAY_BIN=$SB/opt/sbin/xray
XRAY_CONFIG=$SB/opt/etc/xray/config.json
XRAY_INIT=$SB/opt/etc/init.d/S24xray
XRAY_PIDFILE=$SB/var/run/opt-xray.pid
XRAY_LOG=$SB/tmp/opt-xray.log
NDMC_BIN=$SB/bin/ndmc
CURL_BIN=$SB/opt/bin/curl
IP_BIN=$SB/bin/ip
HOSTS_FILE=$SB/ctl/hosts
DATE_BIN=$SB/bin/date-set
OPKG_BIN=$SB/opt/bin/opkg
OPKG_STATUS=$SB/opt/lib/opkg/status
OPKG_TMP_DIR=$SB/opt/tmp
FLOCK_BIN=$FLOCK
SH_BIN=$SB/bin/ndm-sh
RUN_DIR=$SB/tmp
LOCK_FILE=$SB/var/run/xray-panel.lock
PROC_DIR=$SB/proc
PROFILES_DIR=$SB/opt/etc/xray-panel/profiles
SUB_FILE=$SB/opt/etc/xray-panel/subscription.json
LUA_BIN=$(command -v "$LUA")
APPLY_TIMEOUT=5
UPGRADE_TIMEOUT=5
UPGRADE_SOAK=5
STABLE_SECONDS=1
UPGRADE_MIN_FREE_MB=1
CHECK_TIMEOUT=2
${2:-}
EOF
}

teardown() {
    if [ -n "${SB:-}" ] && [ -d "$SB" ]; then
        "$SB/opt/etc/init.d/S24xray" stop >/dev/null 2>&1
        # Добить оставшиеся процессы моков песочницы.
        for d in "$SB"/proc/[0-9]*; do
            [ -d "$d" ] && kill "${d##*/}" 2>/dev/null
        done
        if [ "${KEEP_SANDBOX:-0}" = 1 ]; then
            say "Песочница сохранена: $SB"
        else
            case $SB in
                */xp-sandbox.*) rm -rf "$SB" ;;
            esac
        fi
    fi
}

xray_start() {
    "$SB/opt/etc/init.d/S24xray" start >/dev/null 2>&1
}

xray_stop() {
    "$SB/opt/etc/init.d/S24xray" stop >/dev/null 2>&1
}

xray_pid() {
    cat "$SB/var/run/opt-xray.pid" 2>/dev/null
}

# --- Вызов API через CGI ------------------------------------------------------
# cgi METHOD PATH [BODY] — ответ: $RESP_STATUS, тело в $CGI_OUT.json
# (по умолчанию $SB/resp.json). Переменные HOST_HDR, CT, XRW, ORIGIN, SFS,
# QS, CLEN переопределяют заголовки. umask 077 — как у сервиса панели.
cgi() {
    _out=${CGI_OUT:-$SB/resp}
    _method=$1
    _path=$2
    _body=${3:-}
    printf '%s' "$_body" >"$_out.body"
    _len=$(wc -c <"$_out.body" | tr -d ' ')
    (
        umask 077
        env -i PATH="$TEST_PATH" HOME=/tmp LANG=C.UTF-8 \
            XRAY_PANEL_CONF="$PCONF" \
            REQUEST_METHOD="$_method" PATH_INFO="$_path" QUERY_STRING="${QS:-}" \
            SCRIPT_FILENAME="$REPO/www/cgi-bin/api.lua" \
            HTTP_HOST="${HOST_HDR-192.168.1.1:8088}" \
            CONTENT_TYPE="${CT-application/json}" \
            HTTP_X_REQUESTED_WITH="${XRW-xray-panel}" \
            HTTP_ORIGIN="${ORIGIN:-}" HTTP_SEC_FETCH_SITE="${SFS:-}" \
            CONTENT_LENGTH="${CLEN:-$_len}" \
            "$LUA" "$REPO/www/cgi-bin/api.lua" <"$_out.body" >"$_out.raw" 2>>"$SB/cgi-stderr.log"
    )
    RESP_STATUS=$(sed -n '1s/^Status: \([0-9]*\).*/\1/p' "$_out.raw")
    sed '1,/^\r\{0,1\}$/d' "$_out.raw" >"$_out.json"
}

# Поле ответа: jget data.xray.running
jget() {
    "$LUA" "$TESTS_DIR/tools/jget.lua" "$1" <"${CGI_OUT:-$SB/resp}.json"
}

resp() {
    cat "${CGI_OUT:-$SB/resp}.json"
}

# Нет ли временных файлов с конфигом: no_staged candidate|test
no_staged() {
    for _f in "$SB"/tmp/xray-panel-"$1".*; do
        [ -e "$_f" ] && return 1
    done
    return 0
}

expect_status() {
    assert_eq "$RESP_STATUS" "$1" "${2:-HTTP $1}"
}

expect_json() {
    assert_eq "$(jget "$1")" "$2" "${3:-$1 = $2}"
}

body() {
    "$LUA" "$TESTS_DIR/tools/jbody.lua" "$@"
}

# Дождаться завершения фоновой задачи; $JOB_STATUS — итог.
wait_job() {
    _i=0
    JOB_STATUS=""
    while [ "$_i" -lt "${1:-200}" ]; do
        cgi GET /job
        JOB_STATUS=$(jget data.job.status)
        case $JOB_STATUS in
            ok | failed | rolled_back | critical | interrupted) return 0 ;;
        esac
        sleep 0.2
        _i=$((_i + 1))
    done
    say "    (задача не завершилась, последнее состояние: $JOB_STATUS)"
    return 1
}

lock_free() {
    "$FLOCK" -n "$SB/var/run/xray-panel.lock" true
}

# Ждать освобождения блокировки: задача дописывает состояние и выходит, а сторож берёт её
# на миг, чтобы узнать, не идёт ли операция.
wait_lock_free() {
    _i=0
    while [ "$_i" -lt 50 ]; do
        lock_free && return 0
        sleep 0.1
        _i=$((_i + 1))
    done
    return 1
}

# Занять блокировку, как будто идёт операция панели, — до unhold_lock. Не «на пару секунд»: на
# занятом компьютере проверка началась бы уже после них.
hold_lock() {
    (
        exec 8>>"$SB/var/run/xray-panel.lock"
        "$FLOCK" 8
        exec sleep 120
    ) &
    LOCK_HOLDER=$!
    _i=0
    while lock_free && [ "$_i" -lt 100 ]; do
        sleep 0.1
        _i=$((_i + 1))
    done
}
unhold_lock() {
    kill "$LOCK_HOLDER"
    wait "$LOCK_HOLDER" 2>/dev/null
    return 0
}

json_field() {
    # json_field ФАЙЛ ПУТЬ
    "$LUA" "$TESTS_DIR/tools/jget.lua" "$2" <"$1"
}

server_address() {
    "$LUA" "$TESTS_DIR/tools/server-address.lua" "$1"
}

file_mode() {
    # shellcheck disable=SC2012
    ls -l "$1" | cut -c1-10
}
