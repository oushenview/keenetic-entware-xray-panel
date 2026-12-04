#!/bin/sh
# install.sh — установка keenetic-entware-xray-panel на роутер Keenetic с Entware.
#
#   sh install.sh                 — установка или обновление (спросит пароль)
#   sh install.sh --help          — все параметры
#
# Повторный запуск обновляет файлы панели и сохраняет настройки и пароль.
# Установленный Xray, его конфиг и скрипт запуска S24xray установщик не меняет.
# Если ядра нет, он предложит поставить пакет xray-core и скрипт автозапуска
# (или сделает это сразу с --with-xray) — той же задачей, что кнопка в панели.
#
#   sh install.sh --clean         — чистая переустановка: удалить панель (с
#                                   настройками и паролем) и Xray (uninstall.sh
#                                   --all), затем поставить панель заново и
#                                   предложить поставить ядро (--with-xray — сразу)

umask 022
PATH="${PATH:+$PATH:}/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

PKGS="lighttpd lighttpd-mod-cgi lighttpd-mod-auth lighttpd-mod-authn_file lighttpd-mod-setenv lua5.4 flock curl"

ROOT=""
HOST_ARG=""
PORT_ARG=""
USER_ARG=""
PASS_STDIN=0
ASSUME_YES=0
SKIP_PACKAGES=0
NO_START=0
WITH_XRAY=0
CLEAN=0
KEEP_XRAY_CONFIG=0
LUA_BIN=/opt/bin/lua5.4
LIGHTTPD_BIN=/opt/sbin/lighttpd
SH_BIN=/bin/sh

say() {
    printf '%s\n' "$*"
}

die() {
    printf 'ОШИБКА: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Установка keenetic-entware-xray-panel.

Использование: sh install.sh [параметры]

  --host IP            LAN-адрес роутера для панели (по умолчанию определяется сам)
  --port N             порт панели (по умолчанию 8088)
  --user ЛОГИН         логин для входа (по умолчанию admin)
  --password-stdin     прочитать пароль из stdin (первая строка)
  --yes                не задавать вопросов
  --skip-packages      не устанавливать пакеты через opkg
  --no-start           не запускать панель после установки
  --with-xray          если ядра Xray нет — установить пакет xray-core и скрипт
                       автозапуска S24xray с лимитами памяти (без вопроса)
  --clean              чистая переустановка: удалить панель (с настройками
                       и паролем) и Xray с его конфигом, затем поставить заново
  --keep-xray-config   с --clean: сохранить конфиг Xray (ссылку на сервер)
  --root КАТАЛОГ       установить в другой корень (для тестов)
  --lua-bin ПУТЬ       интерпретатор Lua 5.4 (по умолчанию /opt/bin/lua5.4)
  --lighttpd-bin ПУТЬ  lighttpd (по умолчанию /opt/sbin/lighttpd)
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        --host) [ $# -ge 2 ] || die "нет значения для $1"; HOST_ARG=$2; shift ;;
        --port) [ $# -ge 2 ] || die "нет значения для $1"; PORT_ARG=$2; shift ;;
        --user) [ $# -ge 2 ] || die "нет значения для $1"; USER_ARG=$2; shift ;;
        --root) [ $# -ge 2 ] || die "нет значения для $1"; ROOT=$2; shift ;;
        --lua-bin) [ $# -ge 2 ] || die "нет значения для $1"; LUA_BIN=$2; shift ;;
        --lighttpd-bin) [ $# -ge 2 ] || die "нет значения для $1"; LIGHTTPD_BIN=$2; shift ;;
        --password-stdin) PASS_STDIN=1 ;;
        --yes | -y) ASSUME_YES=1 ;;
        --skip-packages) SKIP_PACKAGES=1 ;;
        --no-start) NO_START=1 ;;
        --with-xray) WITH_XRAY=1 ;;
        --clean) CLEAN=1 ;;
        --keep-xray-config) KEEP_XRAY_CONFIG=1 ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "неизвестный параметр: $1" ;;
    esac
    shift
done

# «sh install.sh» из каталога установщика: в $0 нет «/».
case $0 in
    */*) SRC_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || die "не удалось определить каталог установщика" ;;
    *) SRC_DIR=$(pwd) ;;
esac
for f in lib/app.lua www/index.html www/cgi-bin/api.lua bin/job.sh bin/common.sh \
    etc/lighttpd.conf.in etc/S85xray-panel.in etc/S24xray.in etc/panel.conf.example scripts/set-password.sh \
    uninstall.sh VERSION; do
    [ -f "$SRC_DIR/$f" ] || die "не найден файл $f — запускайте install.sh из распакованного архива панели"
done
VERSION=$(head -n 1 "$SRC_DIR/VERSION")
# Общие функции воркеров: лимиты памяти Xray по объёму памяти (xp_mem_profile)
# и формат адресов /proc/net/tcp (xp_hex_endpoint). Файл только объявляет функции.
# shellcheck source=bin/common.sh
. "$SRC_DIR/bin/common.sh"

case $ROOT in
    '' | /*) ;;
    *) die "--root должен быть абсолютным путём" ;;
esac
ROOT=${ROOT%/}

OPT=$ROOT/opt
SHARE_DIR=$OPT/share/xray-panel
CONF_DIR=$OPT/etc/xray-panel
INIT_DIR=$OPT/etc/init.d
VAR_RUN=$ROOT/var/run
TMP_DIR=$ROOT/tmp
PANEL_CONF=$CONF_DIR/panel.conf
HTDIGEST=$CONF_DIR/htdigest
S85=$INIT_DIR/S85xray-panel
S80=$INIT_DIR/S80lighttpd

TTY=""
if [ "$ASSUME_YES" = 0 ]; then
    if [ -t 0 ]; then
        TTY=/dev/stdin
    elif [ -r /dev/tty ] && ( : </dev/tty ) 2>/dev/null; then
        TTY=/dev/tty
    fi
fi

ask() {
    # ask "вопрос" "значение по умолчанию" -> REPLY_VALUE
    REPLY_VALUE=$2
    [ -n "$TTY" ] || return 0
    printf '%s [%s]: ' "$1" "$2" >&2
    _a=""
    read -r _a <"$TTY" || _a=""
    [ -n "$_a" ] && REPLY_VALUE=$_a
    return 0
}

valid_ipv4() {
    case $1 in
        '' | *[!0-9.]* | .* | *. | *..*) return 1 ;;
    esac
    _old_ifs=$IFS
    IFS=.
    # shellcheck disable=SC2086
    set -- $1
    IFS=$_old_ifs
    [ $# -eq 4 ] || return 1
    for _o in "$@"; do
        [ "${#_o}" -le 3 ] && [ "$_o" -le 255 ] || return 1
    done
    return 0
}

valid_port() {
    case $1 in '' | *[!0-9]*) return 1 ;; esac
    [ "${#1}" -le 5 ] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

conf_get() {
    [ -r "$PANEL_CONF" ] || return 0
    sed -n "s/^[[:space:]]*$1=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}[[:space:]]*\$/\1/p" "$PANEL_CONF" | tail -n 1
}

# Записать КЛЮЧ=значение в panel.conf (значения уже проверены: без спецсимволов).
conf_set() {
    if grep -q "^[[:space:]]*$1=" "$PANEL_CONF" 2>/dev/null; then
        sed "s|^[[:space:]]*$1=.*|$1=$2|" "$PANEL_CONF" >"$PANEL_CONF.tmp" && mv -f "$PANEL_CONF.tmp" "$PANEL_CONF"
    else
        printf '%s=%s\n' "$1" "$2" >>"$PANEL_CONF"
    fi
}

detect_lan_ip() {
    _ip=""
    if command -v ip >/dev/null 2>&1; then
        _ip=$(ip -4 -o addr show dev br0 2>/dev/null | sed -n 's/.* inet \([0-9.]*\)\/.*/\1/p' | head -n 1)
    fi
    if [ -z "$_ip" ] && command -v ifconfig >/dev/null 2>&1; then
        _ip=$(ifconfig br0 2>/dev/null | sed -n 's/.*inet addr: *\([0-9.]*\).*/\1/p; s/.*inet \([0-9.]*\) .*/\1/p' | head -n 1)
    fi
    if [ -z "$_ip" ] && [ -x /bin/ndmc ]; then
        _ip=$(/bin/ndmc -c 'show interface Bridge0' 2>/dev/null | sed -n 's/^ *address: *\([0-9.]*\).*/\1/p' | head -n 1)
    fi
    if valid_ipv4 "$_ip"; then echo "$_ip"; else echo 192.168.1.1; fi
}

# Занят ли TCP-порт (LISTEN в /proc/net/tcp) на адресе или на 0.0.0.0.
# Адрес — в обоих порядках байтов (см. xp_hex_endpoint в bin/common.sh).
port_busy() {
    _le=$(xp_hex_endpoint "$1" "$2") || return 1
    _be=$(xp_hex_endpoint "$1" "$2" be) || return 1
    _port=${_le#*:}
    grep -qE "^ *[0-9]+: (${_le%:*}|${_be%:*}|00000000):$_port [0-9A-F]{8}:[0-9A-F]{4} 0A " /proc/net/tcp 2>/dev/null
}

# Какие из пакетов $PKGS ещё не установлены (их потом удалит uninstall.sh --all).
missing_packages() {
    for _p in $PKGS; do
        grep -qx "Package: $_p" "$OPT/lib/opkg/status" 2>/dev/null || printf '%s\n' "$_p"
    done
}

sed_escape() {
    printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'
}

render() {
    # render шаблон результат
    sed -e "s|@PANEL_HOST@|$(sed_escape "$PANEL_HOST")|g" \
        -e "s|@PANEL_PORT@|$(sed_escape "$PANEL_PORT")|g" \
        -e "s|@PANEL_REALM@|$(sed_escape "$PANEL_REALM")|g" \
        -e "s|@SHARE_DIR@|$(sed_escape "$SHARE_DIR")|g" \
        -e "s|@CONF_DIR@|$(sed_escape "$CONF_DIR")|g" \
        -e "s|@VAR_RUN@|$(sed_escape "$VAR_RUN")|g" \
        -e "s|@TMP_DIR@|$(sed_escape "$TMP_DIR")|g" \
        -e "s|@LUA_BIN@|$(sed_escape "$LUA_BIN")|g" \
        -e "s|@LIGHTTPD_BIN@|$(sed_escape "$LIGHTTPD_BIN")|g" \
        -e "s|@SH_BIN@|$(sed_escape "$SH_BIN")|g" \
        "$1" >"$2.tmp" || return 1
    if grep -q '@[A-Z_]*@' "$2.tmp"; then
        rm -f "$2.tmp"
        return 1
    fi
    mv -f "$2.tmp" "$2"
}

say "== keenetic-entware-xray-panel $VERSION"
PROC_DIR=/proc
xp_mem_profile
_mem_kb=$(xp_mem_total_kb)
[ "$_mem_kb" -gt 0 ] && say "== Память роутера: $((_mem_kb / 1024)) МБ — лимиты для Xray: GOMEMLIMIT=$XP_AUTO_GOMEMLIMIT, GOGC=$XP_AUTO_GOGC"

# --- Проверки -------------------------------------------------------------
if [ -z "$ROOT" ]; then
    [ "$(id -u)" = 0 ] || die "запустите установку от root"
    [ -x /opt/bin/opkg ] || [ "$SKIP_PACKAGES" = 1 ] || die "не найден Entware (/opt/bin/opkg)"
fi
[ -z "$USER_ARG" ] || case $USER_ARG in
    *[!A-Za-z0-9._-]*) die "логин может содержать только латиницу, цифры и . _ -" ;;
esac
[ "$KEEP_XRAY_CONFIG" = 0 ] || [ "$CLEAN" = 1 ] || die "--keep-xray-config работает только вместе с --clean"

# --- Чистая переустановка -------------------------------------------------
if [ "$CLEAN" = 1 ]; then
    # Пароль понадобится после удаления: проверить заранее, а не на полпути.
    [ "$PASS_STDIN" = 1 ] || [ -n "$TTY" ] ||
        die "для --clean нужен пароль: запустите в терминале или с --password-stdin"
    # Адрес и порт прежней установки — значения по умолчанию для новой.
    [ -n "$HOST_ARG" ] || HOST_ARG=$(conf_get PANEL_HOST)
    [ -n "$PORT_ARG" ] || PORT_ARG=$(conf_get PANEL_PORT)
    # Список пакетов, поставленных панелью, переживает переустановку.
    PKGS_RECORDED=$(grep -xE '[A-Za-z0-9._+-]+' "$CONF_DIR/.installed-packages" 2>/dev/null)
    if [ "$ASSUME_YES" = 0 ]; then
        [ -n "$TTY" ] || die "нет терминала для подтверждения: запустите с --yes"
        say "Чистая переустановка удалит:"
        say "  - панель вместе с настройками и паролем;"
        say "  - Xray: пакет xray-core и скрипт автозапуска S24xray, если его создала панель;"
        if [ "$KEEP_XRAY_CONFIG" = 1 ]; then
            say "  конфиг Xray (ссылка на сервер) сохранится;"
        else
            say "  - конфиг Xray — ссылку vless:// на сервер потом нужно будет вставить заново;"
        fi
        say "затем поставит панель заново и предложит поставить ядро Xray (с --with-xray —"
        say "без вопроса). Пока идёт переустановка, интернет у устройств, которые ходят"
        say "через Proxy0, работать не будет."
        printf 'Продолжить? [y/N]: ' >&2
        _a=""
        read -r _a <"$TTY" || _a=""
        case $_a in
            y | Y | yes | д | Д | да) ;;
            *) say "Отменено."; exit 0 ;;
        esac
    fi
    say "== Удаляю панель и Xray"
    set -- --all --yes --keep-packages --for-reinstall
    [ "$KEEP_XRAY_CONFIG" = 1 ] && set -- "$@" --keep-xray-config
    [ -n "$ROOT" ] && set -- "$@" --root "$ROOT"
    "$SH_BIN" "$SRC_DIR/uninstall.sh" "$@" </dev/null || die "удаление не удалось — подробности выше"
    say "== Ставлю заново"
fi

# --- Пакеты ---------------------------------------------------------------
S80_EXISTED=0
[ -e "$S80" ] && S80_EXISTED=1
PKGS_NEW=${PKGS_RECORDED:-}
if [ "$SKIP_PACKAGES" = 0 ]; then
    # Только недостающие: opkg install для уже стоящего пакета может его
    # обновить (а пакеты обновляют по одному и осознанно), и обновлению
    # панели тогда не нужен интернет.
    PKGS_MISSING=$(missing_packages | tr '\n' ' ' | sed 's/ *$//')
    if [ -n "$PKGS_MISSING" ]; then
        PKGS_NEW="$PKGS_NEW $PKGS_MISSING"
        say "== Устанавливаю пакеты: $PKGS_MISSING"
        opkg update || die "opkg update не удался — проверьте интернет на роутере"
        # shellcheck disable=SC2086
        opkg install $PKGS_MISSING || die "не удалось установить пакеты"
    else
        say "== Нужные пакеты уже установлены"
    fi
fi

[ -x "$LUA_BIN" ] || die "не найден $LUA_BIN (пакет lua5.4)"
"$LUA_BIN" -v 2>&1 | grep -q 'Lua 5\.4' || die "$LUA_BIN — не Lua 5.4"
[ -x "$LIGHTTPD_BIN" ] || die "не найден $LIGHTTPD_BIN (пакет lighttpd)"
if [ -z "$ROOT" ]; then
    [ -x /opt/bin/flock ] || die "не найден /opt/bin/flock (пакет flock)"
    [ -x /opt/bin/curl ] || say "ВНИМАНИЕ: нет /opt/bin/curl — кнопка «Проверить туннель» работать не будет (opkg install curl)"
fi

# --- Адрес и порт ---------------------------------------------------------
OLD_HOST=$(conf_get PANEL_HOST)
OLD_PORT=$(conf_get PANEL_PORT)
if [ -n "$HOST_ARG" ]; then
    PANEL_HOST=$HOST_ARG
elif [ -n "$OLD_HOST" ]; then
    PANEL_HOST=$OLD_HOST
else
    PANEL_HOST=$(detect_lan_ip)
    ask "LAN-адрес роутера для панели" "$PANEL_HOST"
    PANEL_HOST=$REPLY_VALUE
fi
valid_ipv4 "$PANEL_HOST" || die "некорректный IP-адрес: $PANEL_HOST"
case $PANEL_HOST in
    0.0.0.0) die "панель нельзя открывать на всех интерфейсах — укажите LAN-адрес роутера" ;;
esac
PANEL_PORT=${PORT_ARG:-${OLD_PORT:-8088}}
valid_port "$PANEL_PORT" || die "некорректный порт: $PANEL_PORT"

# Остановить уже установленную панель (обновление).
if [ -f "$S85" ]; then
    say "== Останавливаю работающую панель"
    "$SH_BIN" "$S85" stop >/dev/null 2>&1
fi
if port_busy "$PANEL_HOST" "$PANEL_PORT"; then
    die "порт $PANEL_PORT на $PANEL_HOST уже занят другой программой — выберите другой: sh install.sh --port 8090"
fi

# --- Файлы панели ---------------------------------------------------------
say "== Копирую файлы в $SHARE_DIR"
mkdir -p "$OPT/share" "$INIT_DIR" "$VAR_RUN" "$TMP_DIR" || die "не удалось создать каталоги"
STAGE=$SHARE_DIR.new.$$
rm -rf "$STAGE"
mkdir -p "$STAGE" || die "не удалось создать $STAGE"
if ! cp -R "$SRC_DIR/lib" "$SRC_DIR/bin" "$SRC_DIR/www" "$SRC_DIR/scripts" "$STAGE/" ||
    ! cp "$SRC_DIR/VERSION" "$SRC_DIR/uninstall.sh" "$SRC_DIR/etc/panel.conf.example" "$STAGE/" ||
    ! mkdir -p "$STAGE/etc" || ! cp "$SRC_DIR/etc/S24xray.in" "$STAGE/etc/"; then
    rm -rf "$STAGE"
    die "не удалось скопировать файлы"
fi
chmod -R u=rwX,go=rX "$STAGE"
chmod 755 "$STAGE"/bin/*.sh "$STAGE"/scripts/*.sh "$STAGE/uninstall.sh"
rm -rf "$SHARE_DIR.old"
[ -d "$SHARE_DIR" ] && mv "$SHARE_DIR" "$SHARE_DIR.old"
mv "$STAGE" "$SHARE_DIR" || die "не удалось установить файлы в $SHARE_DIR"
rm -rf "$SHARE_DIR.old"

# --- Настройки ------------------------------------------------------------
mkdir -p "$CONF_DIR" || die "не удалось создать $CONF_DIR"
chmod 700 "$CONF_DIR"
# Пакеты, которые поставил этот установщик (а не были до него): их удалит
# uninstall.sh --all. Уже записанные не дублируются.
if [ -n "$(printf '%s' "$PKGS_NEW" | tr -d ' \n')" ]; then
    for _p in $PKGS_NEW; do
        grep -qx "$_p" "$CONF_DIR/.installed-packages" 2>/dev/null ||
            printf '%s\n' "$_p" >>"$CONF_DIR/.installed-packages"
    done
    chmod 600 "$CONF_DIR/.installed-packages"
fi
if [ ! -f "$PANEL_CONF" ]; then
    (umask 077 && cp "$SRC_DIR/etc/panel.conf.example" "$PANEL_CONF") || die "не удалось создать $PANEL_CONF"
    if [ -n "$ROOT" ]; then
        printf '\n# Установка в другой корень (--root)\nSHARE_DIR=%s\n' "$SHARE_DIR" >>"$PANEL_CONF"
    fi
fi
conf_set PANEL_HOST "$PANEL_HOST"
conf_set PANEL_PORT "$PANEL_PORT"
chmod 600 "$PANEL_CONF"
PANEL_REALM=$(conf_get PANEL_REALM)
PANEL_REALM=${PANEL_REALM:-xray-panel}
case $PANEL_REALM in
    *[!A-Za-z0-9._\ -]*) die "PANEL_REALM в $PANEL_CONF: только латиница, цифры, пробел и . _ -" ;;
esac

if [ "$S80_EXISTED" = 0 ] && [ -f "$S80" ]; then
    # lighttpd поставлен только ради панели: системный экземпляр не нужен,
    # а при загрузке он пытался бы занять порт 80 веб-интерфейса Keenetic.
    chmod a-x "$S80" && : >"$CONF_DIR/.s80lighttpd-disabled"
    say "== Системный автозапуск lighttpd ($S80) отключён — панели он не нужен"
fi

if [ ! -s "$HTDIGEST" ] || [ "$PASS_STDIN" = 1 ] || [ -n "$USER_ARG" ]; then
    say "== Логин и пароль для входа в панель"
    set -- --conf "$PANEL_CONF" --file "$HTDIGEST" --realm "$PANEL_REALM" --quiet
    [ -n "$USER_ARG" ] && set -- "$@" --user "$USER_ARG"
    if [ "$PASS_STDIN" = 1 ]; then
        "$SH_BIN" "$SHARE_DIR/scripts/set-password.sh" "$@" --password-stdin || die "пароль не задан"
    else
        [ -n "$TTY" ] || die "нужен пароль: запустите установку в терминале или с --password-stdin"
        "$SH_BIN" "$SHARE_DIR/scripts/set-password.sh" "$@" <"$TTY" || die "пароль не задан"
    fi
fi
chmod 600 "$HTDIGEST"

# --- Веб-сервер и автозапуск ----------------------------------------------
render "$SRC_DIR/etc/lighttpd.conf.in" "$CONF_DIR/lighttpd.conf" || die "не удалось создать lighttpd.conf"
chmod 600 "$CONF_DIR/lighttpd.conf"
if ! _out=$("$LIGHTTPD_BIN" -tt -f "$CONF_DIR/lighttpd.conf" 2>&1); then
    printf '%s\n' "$_out" >&2
    die "lighttpd не принял конфиг — проверьте, что установлены все модули: $PKGS"
fi
render "$SRC_DIR/etc/S85xray-panel.in" "$S85" || die "не удалось создать $S85"
chmod 755 "$S85"

# --- Xray: проверки без изменений -----------------------------------------
# Копия скрипта запуска Xray на случай, если его затрёт «opkg upgrade».
backup_init() {
    if [ -n "$ROOT" ] || [ ! -f "$INIT_DIR/S24xray" ] || [ -f /opt/root/S24xray.backup ]; then
        return 0
    fi
    mkdir -p /opt/root && cp -p "$INIT_DIR/S24xray" /opt/root/S24xray.backup &&
        say "== Резервная копия скрипта запуска Xray: /opt/root/S24xray.backup"
}

XRAY_DIR=$OPT/etc/xray
if [ -z "$ROOT" ]; then
    if [ -f "$XRAY_DIR/config.json" ]; then
        chmod 600 "$XRAY_DIR/config.json"
    else
        say "ВНИМАНИЕ: нет $XRAY_DIR/config.json — его можно создать в панели (вкладка «Конфиг»)"
    fi
    if [ -f "$INIT_DIR/S24xray" ]; then
        backup_init
        grep -q GOMEMLIMIT "$INIT_DIR/S24xray" ||
            say "ВНИМАНИЕ: в $INIT_DIR/S24xray нет GOMEMLIMIT — для этого роутера задайте GOMEMLIMIT=\"$XP_AUTO_GOMEMLIMIT\" и GOGC=\"$XP_AUTO_GOGC\""
    fi
    for _j in "$XRAY_DIR"/*.json; do
        [ -f "$_j" ] || continue
        [ "${_j##*/}" = config.json ] && continue
        say "ВНИМАНИЕ: рядом с config.json лежит ${_j##*/} — Xray с -confdir склеит все *.json, панель управляет только config.json"
    done
fi

# --- Запуск ---------------------------------------------------------------
if [ "$NO_START" = 0 ]; then
    "$SH_BIN" "$S85" start || die "панель не запустилась — см. $TMP_DIR/xray-panel-httpd.log"
fi

# --- Ядро Xray, если его нет ------------------------------------------------
# Та же задача, что кнопка «Установить ядро» в панели (bin/job.sh core-install):
# ставит только недостающее, а ядро, которое не запускается, сама удаляет.
install_core() {
    _lock=$(conf_get LOCK_FILE)
    _flock=$(conf_get FLOCK_BIN)
    _run=$(conf_get RUN_DIR)
    if [ -f "$XRAY_BIN_C" ]; then
        say "== Создаю скрипт автозапуска Xray…"
    else
        say "== Устанавливаю ядро Xray — обычно 1–3 минуты…"
    fi
    if ! XRAY_PANEL_CONF=$PANEL_CONF "$SH_BIN" "$SHARE_DIR/bin/job.sh" core-install "install-$(date +%s)"; then
        say "ВНИМАНИЕ: установку ядра запустить не удалось (идёт другая операция?) — повторите в панели"
        return 1
    fi
    # Задача держит блокировку до конца: общий режим flock дождётся её.
    "${_flock:-/opt/bin/flock}" -w 1800 -s "${_lock:-/var/run/xray-panel.lock}" true
    sed 's/^/   /' "${_run:-/tmp}/xray-panel-job.log" 2>/dev/null
    grep -q '"status":"ok"' "${_run:-/tmp}/xray-panel-job.json" 2>/dev/null
}

XRAY_BIN_C=$(conf_get XRAY_BIN)
XRAY_BIN_C=${XRAY_BIN_C:-/opt/sbin/xray}
XRAY_INIT_C=$(conf_get XRAY_INIT)
XRAY_INIT_C=${XRAY_INIT_C:-/opt/etc/init.d/S24xray}
CORE_NOTE=""
if [ ! -f "$XRAY_BIN_C" ] || [ ! -f "$XRAY_INIT_C" ]; then
    if [ -f "$XRAY_BIN_C" ]; then
        _missing="Нет скрипта автозапуска Xray ($XRAY_INIT_C): без него Xray не запустится после перезагрузки роутера."
        _question="Создать его с лимитами памяти? (да/нет)"
    else
        _missing="Ядро Xray не установлено."
        _question="Установить пакет xray-core и скрипт автозапуска? (да/нет)"
    fi
    if [ "$WITH_XRAY" = 0 ] && [ -n "$TTY" ]; then
        ask "$_missing $_question" "да"
        case $REPLY_VALUE in
            да | Да | ДА | д | Д | y | Y | yes | Yes | YES) WITH_XRAY=1 ;;
        esac
    fi
    if [ "$WITH_XRAY" = 1 ]; then
        if install_core; then
            say "== Ядро Xray и скрипт автозапуска на месте"
            backup_init
        else
            CORE_NOTE="Установка ядра не удалась — подробности выше. Повторить: в панели (вкладка «Ядро») или sh install.sh --with-xray"
        fi
    else
        CORE_NOTE="$_missing Это можно сделать в панели (вкладка «Ядро») или командой: sh install.sh --with-xray"
    fi
fi

_user=$(head -n 1 "$HTDIGEST" | cut -d: -f1)
[ -z "$CORE_NOTE" ] || printf '\nВНИМАНИЕ: %s\n' "$CORE_NOTE"
cat <<EOF

Готово! Панель: http://$PANEL_HOST:$PANEL_PORT/   (логин: $_user)
Открывайте с телефона или компьютера в домашней сети.
Сменить пароль:  sh $SHARE_DIR/scripts/set-password.sh
Удалить панель:  sh $SHARE_DIR/uninstall.sh   (вместе с Xray: --all)

======================================================================
 ВАЖНО: не обновляйте все пакеты разом командой «opkg upgrade».
 Она перезапишет $INIT_DIR/S24xray стандартной версией без лимитов
 памяти (GOMEMLIMIT/GOGC) — роутеру с небольшой памятью это грозит
 зависаниями.
 Ядро Xray обновляйте кнопкой в панели (или: opkg upgrade xray-core),
 остальные пакеты — по одному, по имени.
EOF
[ -f "$ROOT/opt/root/S24xray.backup" ] && say " Копия скрипта запуска: /opt/root/S24xray.backup"
say "======================================================================"
