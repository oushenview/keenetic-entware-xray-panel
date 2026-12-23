#!/bin/sh
# install.sh — установка keenetic-entware-xray-panel на роутер Keenetic с Entware.
#
#   sh install.sh                 — установка или обновление (спросит пароль)
#   sh install.sh --help          — все параметры
#
# Повторный запуск обновляет файлы панели и сохраняет настройки и пароль.
# Новая версия сначала проверяется на этом роутере, затем заменяет прежнюю, и если
# панель после этого не отвечает — прежняя возвращается сама (см. раздел «Замена»
# ниже). Так же ставит обновления и сама панель: bin/job.sh panel-upgrade запускает
# install.sh новой версии. Коды выхода: 0 — установлено; 1 — не установлено, ничего
# не изменено; 3 — не заработало, возвращена прежняя версия; 4 — не заработало, и
# прежняя тоже не отвечает.
# Установленный Xray, его конфиг и скрипт запуска S24xray установщик не меняет.
# Если ядра нет, он предложит поставить пакет xray-core и скрипт автозапуска
# (или сделает это сразу с --with-xray) — той же задачей, что кнопка в панели.
#
#   sh install.sh --clean         — чистая переустановка: удалить панель (с
#                                   настройками и паролем) и Xray (uninstall.sh
#                                   --all), затем поставить панель заново и
#                                   предложить поставить ядро (--with-xray — сразу)
#   sh install.sh --lang en       — язык установщика и панели (ru или en; без
#                                   него — прежний выбор, при первой установке —
#                                   вопрос). Его можно сменить и в самой панели.
#
# Сообщения — на двух языках: say/die "по-русски" "in English" (в английских —
# типографские кавычки “…”).
# shellcheck disable=SC1111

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
S80_MARK_RECORDED=0
LUA_ARG=""
LIGHTTPD_ARG=""
# Запущен задачей панели (bin/job.sh panel-upgrade): блокировку уже держит она. Через
# переменную, а не параметр: install.sh другой версии незнакомый параметр не поймёт.
# Договор между версиями: job.sh любой прошлой версии вызывает install.sh новой
# как «XRAY_PANEL_JOB=<id> sh install.sh --yes [--root КАТАЛОГ]» — не ломать.
FROM_JOB=${XRAY_PANEL_JOB:-}

# Язык (файл lang рядом с panel.conf, его читает и панель): --lang ru|en.
# Сообщения о параметрах (справка, ошибки) выводятся ещё до их разбора — поэтому
# --lang и --root ищутся заранее; без --lang — язык прежней установки.
LANG_ARG=""
_root_arg=""
_prev=""
for _a in "$@"; do
    [ "$_prev" = --lang ] && LANG_ARG=$_a
    [ "$_prev" = --root ] && _root_arg=${_a%/}
    _prev=$_a
done
case $LANG_ARG in en) XP_LANG=en ;; *) XP_LANG=ru ;; esac
if [ -z "$LANG_ARG" ] && [ -r "$_root_arg/opt/etc/xray-panel/lang" ]; then
    _l=""
    read -r _l <"$_root_arg/opt/etc/xray-panel/lang" || :
    case $_l in en | en"$(printf '\r')") XP_LANG=en ;; esac
fi

say() {
    if [ "$XP_LANG" = en ] && [ $# -ge 2 ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi
}

# Идёт замена файлов работающей панели: любая ошибка — вернуть прежнюю версию.
REPLACING=0

die() {
    if [ "$XP_LANG" = en ] && [ $# -ge 2 ]; then
        printf 'ERROR: %s\n' "$2" >&2
    else
        printf 'ОШИБКА: %s\n' "$1" >&2
    fi
    [ "$REPLACING" = 0 ] || put_back
    # Только заготовки: файлы работающей панели ещё не тронуты.
    [ -z "${S85_NEW:-}" ] || rm -rf "${STAGE:-}" "$PANEL_CONF.new" "$HTTPD_CONF.new" "$S85_NEW"
    exit 1
}

usage() {
    if [ "$XP_LANG" = en ]; then
        cat <<'EOF'
Installing keenetic-entware-xray-panel.

Usage: sh install.sh [options]

  --host IP            router LAN address for the panel (detected automatically by default)
  --port N             panel port (8088 by default)
  --user LOGIN         login name (admin by default)
  --password-stdin     read the password from stdin (the first line)
  --yes                do not ask questions
  --skip-packages      do not install packages with opkg
  --no-start           do not start the panel after installation
  --with-xray          if there is no Xray core, install the xray-core package and the
                       S24xray startup script with memory limits (without asking)
  --clean              clean reinstall: remove the panel (with its settings and
                       password) and Xray with its config, then install again
  --keep-xray-config   with --clean: keep the Xray config (the server link)
  --lang ru|en         installer and panel language (can also be changed in the panel)
  --root DIR           install into another root (for tests)
  --lua-bin PATH       Lua 5.4 interpreter (/opt/bin/lua5.4 by default)
  --lighttpd-bin PATH  lighttpd (/opt/sbin/lighttpd by default)
EOF
        return 0
    fi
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
  --lang ru|en         язык установщика и панели (его можно сменить и в панели)
  --root КАТАЛОГ       установить в другой корень (для тестов)
  --lua-bin ПУТЬ       интерпретатор Lua 5.4 (по умолчанию /opt/bin/lua5.4)
  --lighttpd-bin ПУТЬ  lighttpd (по умолчанию /opt/sbin/lighttpd)
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        --host) [ $# -ge 2 ] || die "нет значения для $1" "no value for $1"; HOST_ARG=$2; shift ;;
        --port) [ $# -ge 2 ] || die "нет значения для $1" "no value for $1"; PORT_ARG=$2; shift ;;
        --user) [ $# -ge 2 ] || die "нет значения для $1" "no value for $1"; USER_ARG=$2; shift ;;
        --root) [ $# -ge 2 ] || die "нет значения для $1" "no value for $1"; ROOT=$2; shift ;;
        --lua-bin) [ $# -ge 2 ] || die "нет значения для $1" "no value for $1"; LUA_ARG=$2; shift ;;
        --lighttpd-bin) [ $# -ge 2 ] || die "нет значения для $1" "no value for $1"; LIGHTTPD_ARG=$2; shift ;;
        --lang)
            case ${2:-} in
                ru | en) LANG_ARG=$2 ;;
                *) die "--lang: укажите ru или en" "--lang: use ru or en" ;;
            esac
            shift
            ;;
        --password-stdin) PASS_STDIN=1 ;;
        --yes | -y) ASSUME_YES=1 ;;
        --skip-packages) SKIP_PACKAGES=1 ;;
        --no-start) NO_START=1 ;;
        --with-xray) WITH_XRAY=1 ;;
        --clean) CLEAN=1 ;;
        --keep-xray-config) KEEP_XRAY_CONFIG=1 ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "неизвестный параметр: $1" "unknown option: $1" ;;
    esac
    shift
done

# «sh install.sh» из каталога установщика: в $0 нет «/».
case $0 in
    */*) SRC_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || die "не удалось определить каталог установщика" "cannot determine the installer directory" ;;
    *) SRC_DIR=$(pwd) ;;
esac
for f in lib/app.lua www/index.html www/cgi-bin/api.lua bin/job.sh bin/common.sh \
    etc/lighttpd.conf.in etc/S85xray-panel.in etc/S24xray.in etc/panel.conf.example etc/panel.conf.example.en \
    scripts/set-password.sh \
    uninstall.sh VERSION; do
    [ -f "$SRC_DIR/$f" ] || die "не найден файл $f — запускайте install.sh из распакованного архива панели" "file $f not found: run install.sh from the unpacked panel archive"
done
VERSION=$(head -n 1 "$SRC_DIR/VERSION")
# Общие функции воркеров: лимиты памяти Xray по объёму памяти (xp_mem_profile)
# и формат адресов /proc/net/tcp (xp_hex_endpoint). Файл только объявляет функции.
# shellcheck source=bin/common.sh
. "$SRC_DIR/bin/common.sh"

case $ROOT in
    '' | /*) ;;
    *) die "--root должен быть абсолютным путём" "--root must be an absolute path" ;;
esac
ROOT=${ROOT%/}

OPT=$ROOT/opt
SHARE_DIR=$OPT/share/xray-panel
CONF_DIR=$OPT/etc/xray-panel
INIT_DIR=$OPT/etc/init.d
VAR_RUN=$ROOT/var/run
HOSTS_FILE="$ROOT/etc/hosts"
TMP_DIR=$ROOT/tmp
PANEL_CONF=$CONF_DIR/panel.conf
HTDIGEST=$CONF_DIR/htdigest
S85=$INIT_DIR/S85xray-panel
S80=$INIT_DIR/S80lighttpd
UPDATE_MARK=$CONF_DIR/.update
UPDATE_PID=$VAR_RUN/xray-panel-update.pid

# Обновление без --lua-bin и --lighttpd-bin: те же программы, что у прежней установки.
LUA_BIN=${LUA_ARG:-$(sed -n 's/.*cgi\.assign.*"\.lua" => "\([^"]*\)".*/\1/p' "$CONF_DIR/lighttpd.conf" 2>/dev/null | head -n 1)}
LUA_BIN=${LUA_BIN:-/opt/bin/lua5.4}
LIGHTTPD_BIN=${LIGHTTPD_ARG:-$(sed -n 's/^LIGHTTPD="\([^"]*\)"$/\1/p' "$S85" 2>/dev/null | head -n 1)}
LIGHTTPD_BIN=${LIGHTTPD_BIN:-/opt/sbin/lighttpd}

TTY=""
if [ "$ASSUME_YES" = 0 ]; then
    if [ -t 0 ]; then
        TTY=/dev/stdin
    elif [ -r /dev/tty ] && ( : </dev/tty ) 2>/dev/null; then
        TTY=/dev/tty
    fi
fi

# Язык: --lang, иначе прежний выбор (файл lang), иначе при первой установке —
# вопрос (на двух языках), иначе русский.
LANG_FILE=$CONF_DIR/lang
LANG_SAVE=0
if [ -n "$LANG_ARG" ]; then
    XP_LANG=$LANG_ARG
    LANG_SAVE=1
elif [ -r "$LANG_FILE" ]; then
    _l=""
    read -r _l <"$LANG_FILE" || :
    case $_l in en | en"$(printf '\r')") XP_LANG=en ;; *) XP_LANG=ru ;; esac
elif [ ! -f "$PANEL_CONF" ] && [ -n "$TTY" ]; then
    printf 'Язык панели / Panel language: 1 — русский, 2 — English [1]: ' >&2 # i18n-ok: вопрос на двух языках
    _a=""
    read -r _a <"$TTY" || _a=""
    case $_a in 2 | e | E | en | EN | En | english | English) XP_LANG=en ;; esac
    LANG_SAVE=1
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

# Чем запускать скрипты. /bin/sh в KeeneticOS — не оболочка, а обёртка («NDM Shell
# Wrapper»): понимает только «sh файл [аргументы]» и «sh -c команда» и передаёт их в
# /opt/bin/sh. Ключей -n, -s, -x у неё нет.
SH_BIN=$(conf_get SH_BIN)
SH_BIN=${SH_BIN:-/bin/sh}

# Записать КЛЮЧ=значение в файл настроек $CONF_WORK: при первой установке это
# panel.conf, при обновлении — его копия (работающая панель читает panel.conf всё
# время). Значения уже проверены: без спецсимволов.
conf_set() {
    if grep -q "^[[:space:]]*$1=" "$CONF_WORK" 2>/dev/null; then
        (umask 077 && sed "s|^[[:space:]]*$1=.*|$1=$2|" "$CONF_WORK" >"$CONF_WORK.tmp") && mv -f "$CONF_WORK.tmp" "$CONF_WORK"
    else
        printf '%s=%s\n' "$1" "$2" >>"$CONF_WORK"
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

# Запустится ли curl при загрузке роутера: KeeneticOS запускает сервисы Entware
# с LD_BIND_NOW=1, и curl новее своей libcurl (opkg ставит их порознь и версии
# не сверяет) тогда не запускается, хотя по SSH работает.
curl_starts() {
    LD_BIND_NOW=1 "$OPT/bin/curl" --version >/dev/null 2>&1
}

# Библиотеки curl отстали от него — обновить их, и только их: сначала libcurl,
# потом, если не помогло, libnghttp2. Сами воркеры панели LD_BIND_NOW снимают,
# но curl могут запускать и другие сервисы. Неудача — не повод прерывать установку.
fix_curl_libs() {
    [ -x "$OPT/bin/curl" ] || return 0
    curl_starts && return 0
    if [ "$SKIP_PACKAGES" = 0 ]; then
        say "== Библиотека libcurl не подходит к установленному curl — обновляю её" "== The libcurl library does not match the installed curl, upgrading it"
        if [ "$OPKG_UPDATED" = 1 ] || opkg update; then
            for _p in libcurl libnghttp2; do
                opkg upgrade "$_p"
                curl_starts && return 0
            done
        fi
    fi
    say "ВНИМАНИЕ: curl не запускается с установленными библиотеками. Обновите их: opkg update && opkg upgrade libcurl" "WARNING: curl does not start with the installed libraries. Upgrade them: opkg update && opkg upgrade libcurl"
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
        -e "s|@INIT_DIR@|$(sed_escape "$INIT_DIR")|g" \
        -e "s|@VAR_RUN@|$(sed_escape "$VAR_RUN")|g" \
        -e "s|@TMP_DIR@|$(sed_escape "$TMP_DIR")|g" \
        -e "s|@HOSTS_FILE@|$(sed_escape "$HOSTS_FILE")|g" \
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

# Записать файл целиком: временный рядом (имя с точки — rc.unslung и xray -confdir его
# не подхватят), на накопитель, переименовать. put_file ОТКУДА КУДА ПРАВА
put_file() {
    _pf_tmp=${2%/*}/.${2##*/}.tmp
    if cp "$1" "$_pf_tmp" && chmod "$3" "$_pf_tmp" && xp_fsync "$_pf_tmp" && mv -f "$_pf_tmp" "$2"; then
        return 0
    fi
    rm -f "$_pf_tmp"
    return 1
}

say "== keenetic-entware-xray-panel $VERSION"
PROC_DIR=/proc
XP_ESC=$(printf '\033')
xp_mem_profile
_mem_kb=$(xp_mem_total_kb)
[ "$_mem_kb" -gt 0 ] && say "== Память роутера: $((_mem_kb / 1024)) МБ — лимиты для Xray: GOMEMLIMIT=$XP_AUTO_GOMEMLIMIT, GOGC=$XP_AUTO_GOGC" "== Router memory: $((_mem_kb / 1024)) MB, Xray limits: GOMEMLIMIT=$XP_AUTO_GOMEMLIMIT, GOGC=$XP_AUTO_GOGC"

# --- Проверки -------------------------------------------------------------
if [ -z "$ROOT" ]; then
    [ "$(id -u)" = 0 ] || die "запустите установку от root" "run the installer as root"
    [ -x /opt/bin/opkg ] || [ "$SKIP_PACKAGES" = 1 ] || die "не найден Entware (/opt/bin/opkg)" "Entware not found (/opt/bin/opkg)"
fi
[ -z "$USER_ARG" ] || case $USER_ARG in
    *[!A-Za-z0-9._-]*) die "логин может содержать только латиницу, цифры и . _ -" "the login may contain only Latin letters, digits and . _ -" ;;
esac
[ "$KEEP_XRAY_CONFIG" = 0 ] || [ "$CLEAN" = 1 ] || die "--keep-xray-config работает только вместе с --clean" "--keep-xray-config works only together with --clean"

# --- Чистая переустановка -------------------------------------------------
if [ "$CLEAN" = 1 ]; then
    # Пароль понадобится после удаления: проверить заранее, а не на полпути.
    [ "$PASS_STDIN" = 1 ] || [ -n "$TTY" ] ||
        die "для --clean нужен пароль: запустите в терминале или с --password-stdin" "--clean needs a password: run it in a terminal or with --password-stdin"
    # Адрес и порт прежней установки — значения по умолчанию для новой.
    [ -n "$HOST_ARG" ] || HOST_ARG=$(conf_get PANEL_HOST)
    [ -n "$PORT_ARG" ] || PORT_ARG=$(conf_get PANEL_PORT)
    # Список пакетов, поставленных панелью, переживает переустановку.
    PKGS_RECORDED=$(grep -xE '[A-Za-z0-9._+-]+' "$CONF_DIR/.installed-packages" 2>/dev/null)
    # И пометка «системный автозапуск lighttpd отключил установщик»: без неё удаление
    # потом не подскажет, как его вернуть.
    [ -f "$CONF_DIR/.s80lighttpd-disabled" ] && S80_MARK_RECORDED=1
    if [ "$ASSUME_YES" = 0 ]; then
        [ -n "$TTY" ] || die "нет терминала для подтверждения: запустите с --yes" "no terminal for confirmation: run with --yes"
        say "Чистая переустановка удалит:" "A clean reinstall will remove:"
        say "  - панель вместе с настройками и паролем;" "  - the panel with its settings and password;"
        say "  - Xray: пакет xray-core и скрипт автозапуска S24xray, если его создала панель;" "  - Xray: the xray-core package and the S24xray startup script, if the panel created it;"
        if [ "$KEEP_XRAY_CONFIG" = 1 ]; then
            say "  конфиг Xray (ссылка на сервер) сохранится;" "  the Xray config (the server link) will be kept;"
        else
            say "  - конфиг Xray — ссылку vless:// на сервер потом нужно будет вставить заново;" "  - the Xray config: you will need to paste the vless:// server link again;"
        fi
        say "затем поставит панель заново и предложит поставить ядро Xray (с --with-xray —" "then it will install the panel again and offer to install the Xray core (with --with-xray,"
        say "без вопроса). Пока идёт переустановка, интернет у устройств, которые ходят" "without asking). During the reinstall, the internet will not work on devices that go"
        say "через Proxy0, работать не будет." "through Proxy0."
        printf '%s [y/N]: ' "$(xp_t "Продолжить?" "Continue?")" >&2
        _a=""
        read -r _a <"$TTY" || _a=""
        case $_a in
            y | Y | yes | д | Д | да) ;;
            *) say "Отменено." "Cancelled."; exit 0 ;;
        esac
    fi
    say "== Удаляю панель и Xray" "== Removing the panel and Xray"
    set -- --all --yes --keep-packages --for-reinstall --lang "$XP_LANG"
    # Выбор языка удалится вместе с настройками — записать его заново.
    LANG_SAVE=1
    [ "$KEEP_XRAY_CONFIG" = 1 ] && set -- "$@" --keep-xray-config
    [ -n "$ROOT" ] && set -- "$@" --root "$ROOT"
    "$SH_BIN" "$SRC_DIR/uninstall.sh" "$@" </dev/null || die "удаление не удалось — подробности выше" "removal failed, see the details above"
    say "== Ставлю заново" "== Installing again"
fi

# --- Блокировка -----------------------------------------------------------
# Пока меняются файлы панели, её задач быть не должно: ни применения конфига, ни
# перезапуска Xray сторожем. Блокировка — та же, что у bin/job.sh (дескриптор 9);
# задача panel-upgrade уже держит её и передаёт установщику. Всё, что остаётся
# работать после установщика, запускается с «9>&-».
FLOCK_C=$(conf_get FLOCK_BIN)
FLOCK_C=${FLOCK_C:-/opt/bin/flock}
LOCK_C=$(conf_get LOCK_FILE)
LOCK_C=${LOCK_C:-/var/run/xray-panel.lock}
if [ -z "$FROM_JOB" ] && [ -f "$SHARE_DIR/bin/job.sh" ] && [ -x "$FLOCK_C" ] && ( : >>"$LOCK_C" ) 2>/dev/null; then
    exec 9>"$LOCK_C"
    "$FLOCK_C" -w 60 9 ||
        die "в панели сейчас выполняется другая операция — повторите через пару минут" "another operation is in progress in the panel: try again in a couple of minutes"
fi
# Прошлое обновление прервалось на замене файлов: сначала вернуть прежнюю версию — её
# каталог может лежать под другим именем (xray-panel.old).
if [ -f "$UPDATE_MARK" ] && [ -f "$S85" ]; then
    say "== Прошлое обновление панели прервалось — возвращаю прежнюю версию" "== The last panel update was interrupted, restoring the previous version"
    "$SH_BIN" "$S85" restore >/dev/null 2>&1 9>&-
fi

# --- Пакеты ---------------------------------------------------------------
mkdir -p "$OPT/share" "$INIT_DIR" "$VAR_RUN" "$TMP_DIR" "$CONF_DIR" || die "не удалось создать каталоги" "could not create the directories"
chmod 700 "$CONF_DIR"
S80_EXISTED=0
[ -e "$S80" ] && S80_EXISTED=1
PKGS_NEW=${PKGS_RECORDED:-}
OPKG_UPDATED=0
if [ "$SKIP_PACKAGES" = 0 ]; then
    # Только недостающие: opkg install для уже стоящего пакета может его обновить (а
    # для этого есть отдельная кнопка — с копией и откатом), и обновлению панели
    # тогда не нужен интернет.
    PKGS_MISSING=$(missing_packages | tr '\n' ' ' | sed 's/ *$//')
    if [ -n "$PKGS_MISSING" ]; then
        PKGS_NEW="$PKGS_NEW $PKGS_MISSING"
        say "== Устанавливаю пакеты: $PKGS_MISSING" "== Installing packages: $PKGS_MISSING"
        opkg update 9>&- || die "opkg update не удался — проверьте интернет на роутере" "opkg update failed: check the internet connection on the router"
        OPKG_UPDATED=1
        # shellcheck disable=SC2086
        opkg install $PKGS_MISSING 9>&- || die "не удалось установить пакеты" "could not install the packages"
    else
        say "== Нужные пакеты уже установлены" "== The required packages are already installed"
    fi
fi
# Пакеты, которые поставил этот установщик (а не были до него): их удалит
# uninstall.sh --all. Уже записанные не дублируются.
if [ -n "$(printf '%s' "$PKGS_NEW" | tr -d ' \n')" ]; then
    for _p in $PKGS_NEW; do
        grep -qx "$_p" "$CONF_DIR/.installed-packages" 2>/dev/null ||
            printf '%s\n' "$_p" >>"$CONF_DIR/.installed-packages"
    done
    chmod 600 "$CONF_DIR/.installed-packages"
fi
if [ "$S80_EXISTED" = 0 ] && [ -f "$S80" ]; then
    # lighttpd поставлен только ради панели: системный экземпляр не нужен,
    # а при загрузке он пытался бы занять порт 80 веб-интерфейса Keenetic.
    chmod a-x "$S80" && : >"$CONF_DIR/.s80lighttpd-disabled"
    say "== Системный автозапуск lighttpd ($S80) отключён — панели он не нужен" "== The system lighttpd autostart ($S80) is disabled: the panel does not need it"
elif [ "$S80_MARK_RECORDED" = 1 ] && [ -f "$S80" ] && [ ! -x "$S80" ]; then
    # Чистая переустановка: автозапуск отключила прежняя установка.
    : >"$CONF_DIR/.s80lighttpd-disabled"
fi
fix_curl_libs

[ -x "$LUA_BIN" ] || die "не найден $LUA_BIN (пакет lua5.4)" "$LUA_BIN not found (package lua5.4)"
"$LUA_BIN" -v 2>&1 | grep -q 'Lua 5\.4' || die "$LUA_BIN — не Lua 5.4" "$LUA_BIN is not Lua 5.4"
[ -x "$LIGHTTPD_BIN" ] || die "не найден $LIGHTTPD_BIN (пакет lighttpd)" "$LIGHTTPD_BIN not found (package lighttpd)"
if [ -z "$ROOT" ]; then
    [ -x /opt/bin/flock ] || die "не найден /opt/bin/flock (пакет flock)" "/opt/bin/flock not found (package flock)"
    [ -x /opt/bin/curl ] || say "ВНИМАНИЕ: нет /opt/bin/curl — кнопка «Проверить туннель» работать не будет (opkg install curl)" "WARNING: there is no /opt/bin/curl, so the “Check the tunnel” button will not work (opkg install curl)"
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
    ask "$(xp_t "LAN-адрес роутера для панели" "Router LAN address for the panel")" "$PANEL_HOST"
    PANEL_HOST=$REPLY_VALUE
fi
valid_ipv4 "$PANEL_HOST" || die "некорректный IP-адрес: $PANEL_HOST" "invalid IP address: $PANEL_HOST"
case $PANEL_HOST in
    0.0.0.0) die "панель нельзя открывать на всех интерфейсах — укажите LAN-адрес роутера" "the panel must not listen on all interfaces: enter the router LAN address" ;;
esac
PANEL_PORT=${PORT_ARG:-${OLD_PORT:-8088}}
valid_port "$PANEL_PORT" || die "некорректный порт: $PANEL_PORT" "invalid port: $PANEL_PORT"

# Обновление: есть все файлы прежней установки, и к ней можно вернуться. Иначе — первая
# установка (или поверх неполной).
UPGRADE=0
OLD_VERSION=""
if [ -f "$S85" ] && [ -f "$SHARE_DIR/lib/app.lua" ] && [ -f "$CONF_DIR/lighttpd.conf" ] && [ -f "$PANEL_CONF" ]; then
    UPGRADE=1
    OLD_VERSION=$(head -n 1 "$SHARE_DIR/VERSION" 2>/dev/null)
elif [ -f "$S85" ]; then
    "$SH_BIN" "$S85" stop >/dev/null 2>&1
fi
# Где панель слушает сейчас и работает ли она.
OLD_BIND=$(sed -n 's/^server\.bind = "\([^"]*\)".*/\1/p' "$CONF_DIR/lighttpd.conf" 2>/dev/null | head -n 1)
OLD_BIND_PORT=$(sed -n 's/^server\.port = \([0-9]*\).*/\1/p' "$CONF_DIR/lighttpd.conf" 2>/dev/null | head -n 1)
WAS_RUNNING=0
[ "$UPGRADE" = 0 ] || ! "$SH_BIN" "$S85" status >/dev/null 2>&1 || WAS_RUNNING=1
if [ "$WAS_RUNNING" = 1 ] && [ "$PANEL_HOST:$PANEL_PORT" = "$OLD_BIND:$OLD_BIND_PORT" ]; then
    : # порт занимает сама панель
elif port_busy "$PANEL_HOST" "$PANEL_PORT"; then
    die "порт $PANEL_PORT на $PANEL_HOST уже занят другой программой — выберите другой: sh install.sh --port 8090" "port $PANEL_PORT on $PANEL_HOST is already used by another program: choose another one: sh install.sh --port 8090"
fi

# --- Новая версия: подготовка и проверка ------------------------------------
# Всё готовится рядом, в xray-panel.new.<pid> и файлах *.new: прежняя панель в это
# время работает, и любая ошибка здесь ничего в ней не меняет.
say "== Готовлю файлы новой версии и проверяю их на этом роутере" "== Preparing the new version and checking it on this router"
CURL_BIN=$(conf_get CURL_BIN)
CURL_BIN=${CURL_BIN:-$OPT/bin/curl}
RUN_DIR=$(conf_get RUN_DIR)
RUN_DIR=${RUN_DIR:-$TMP_DIR}
HTTPD_CONF=$CONF_DIR/lighttpd.conf
S85_NEW=$TMP_DIR/xray-panel-S85.$$
rm -rf "$SHARE_DIR".new.* "$PANEL_CONF.new" "$HTTPD_CONF.new" "$TMP_DIR"/xray-panel-S85.*
STAGE=$SHARE_DIR.new.$$
mkdir -p "$STAGE" || die "не удалось создать $STAGE" "could not create $STAGE"
if ! cp -R "$SRC_DIR/lib" "$SRC_DIR/bin" "$SRC_DIR/www" "$SRC_DIR/scripts" "$STAGE/" ||
    ! cp "$SRC_DIR/VERSION" "$SRC_DIR/uninstall.sh" "$SRC_DIR/etc/panel.conf.example" \
        "$SRC_DIR/etc/panel.conf.example.en" "$STAGE/" ||
    ! mkdir -p "$STAGE/etc" || ! cp "$SRC_DIR/etc/S24xray.in" "$STAGE/etc/"; then
    die "не удалось скопировать файлы — возможно, на накопителе нет места" "could not copy the files: the drive may be full"
fi
chmod -R u=rwX,go=rX "$STAGE"
chmod 755 "$STAGE"/bin/*.sh "$STAGE"/scripts/*.sh "$STAGE/uninstall.sh"

if [ -f "$PANEL_CONF" ]; then
    CONF_WORK=$PANEL_CONF.new
    (umask 077 && cp "$PANEL_CONF" "$CONF_WORK") || die "не удалось создать $CONF_WORK" "could not create $CONF_WORK"
else
    CONF_WORK=$PANEL_CONF
    _example=$SRC_DIR/etc/panel.conf.example
    [ "$XP_LANG" = en ] && _example=$_example.en
    (umask 077 && cp "$_example" "$PANEL_CONF") || die "не удалось создать $PANEL_CONF" "could not create $PANEL_CONF"
    if [ -n "$ROOT" ]; then
        printf '\n# %s (--root)\nSHARE_DIR=%s\n' "$(xp_t "Установка в другой корень" "Installed into another root")" \
            "$SHARE_DIR" >>"$PANEL_CONF"
    fi
fi
conf_set PANEL_HOST "$PANEL_HOST"
conf_set PANEL_PORT "$PANEL_PORT"
chmod 600 "$CONF_WORK"
PANEL_REALM=$(conf_get PANEL_REALM)
PANEL_REALM=${PANEL_REALM:-xray-panel}
case $PANEL_REALM in
    *[!A-Za-z0-9._\ -]*) die "PANEL_REALM в $PANEL_CONF: только латиница, цифры, пробел и . _ -" "PANEL_REALM in $PANEL_CONF: only Latin letters, digits, space and . _ -" ;;
esac
render "$SRC_DIR/etc/lighttpd.conf.in" "$HTTPD_CONF.new" || die "не удалось создать lighttpd.conf" "could not create lighttpd.conf"
chmod 600 "$HTTPD_CONF.new"
# Проверить скрипт ключом -n нельзя (см. SH_BIN), поэтому он запускается с командой,
# которая ничего не меняет: 0 — панель работает, 1 — нет, другое — скрипт неисправен.
s85_runs() {
    "$SH_BIN" "$S85_NEW" status >/dev/null
    case $? in 0 | 1) return 0 ;; *) return 1 ;; esac
}
if ! render "$SRC_DIR/etc/S85xray-panel.in" "$S85_NEW" || ! s85_runs; then
    die "не удалось создать $S85" "could not create $S85"
fi

check_httpd_conf() {
    _out=$("$LIGHTTPD_BIN" -tt -f "$1" 2>&1) && return 0
    printf '%s\n' "$_out" >&2
    die "lighttpd не принял конфиг — проверьте, что установлены все модули: $PKGS" "lighttpd rejected the config: check that all modules are installed: $PKGS"
}
# При первой установке каталога www ещё нет, и lighttpd отклонил бы любой конфиг.
[ "$UPGRADE" = 0 ] || check_httpd_conf "$HTTPD_CONF.new"
if ! xp_panel_cgi "$STAGE" "$CONF_WORK" "$LUA_BIN" "$PANEL_HOST:$PANEL_PORT"; then
    printf '%s\n' "$XP_PANEL_ERR" >&2
    die "скрипты новой версии не работают на этом роутере" "the scripts of the new version do not work on this router"
fi

# --- Язык и пароль ----------------------------------------------------------
if [ "$LANG_SAVE" = 1 ]; then
    (umask 077 && printf '%s\n' "$XP_LANG" >"$LANG_FILE") || die "не удалось записать $LANG_FILE" "could not write $LANG_FILE"
fi
if [ ! -s "$HTDIGEST" ] || [ "$PASS_STDIN" = 1 ] || [ -n "$USER_ARG" ]; then
    say "== Логин и пароль для входа в панель" "== Login and password for the panel"
    set -- --conf "$CONF_WORK" --file "$HTDIGEST" --realm "$PANEL_REALM" --quiet --lang "$XP_LANG"
    [ -n "$USER_ARG" ] && set -- "$@" --user "$USER_ARG"
    if [ "$PASS_STDIN" = 1 ]; then
        "$SH_BIN" "$STAGE/scripts/set-password.sh" "$@" --password-stdin || die "пароль не задан" "the password was not set"
    else
        [ -n "$TTY" ] || die "нужен пароль: запустите установку в терминале или с --password-stdin" "a password is needed: run the installer in a terminal or with --password-stdin"
        "$SH_BIN" "$STAGE/scripts/set-password.sh" "$@" <"$TTY" || die "пароль не задан" "the password was not set"
    fi
fi
chmod 600 "$HTDIGEST"

# --- Замена -----------------------------------------------------------------
# В любой момент — ошибка, обрыв SSH, пропало питание — у роутера должна остаться
# рабочая панель: новая или прежняя. Поэтому:
#   1) файлы прежней версии, которые будут заменены, копируются в её же каталог
#      (.saved);
#   2) ставится новый S85xray-panel — он умеет возвращать прежнюю версию, — и только
#      потом появляется отметка .update («файлы меняются»);
#   3) панель останавливается, каталоги меняются местами переименованием, прежний
#      остаётся рядом как xray-panel.old;
#   4) новая версия запускается и должна ответить по сети. Не ответила — S85xray-panel
#      restore. Если роутер выключили, то же самое при загрузке сделает S85xray-panel
#      start: отметка есть, а установщика уже нет.
# Прежняя версия остаётся в xray-panel.old: к ней можно вернуться кнопкой в панели.

# Запустить S85xray-panel со стандартной реакцией на сигналы: на время замены
# установщик их не слушает, а игнорируемый сигнал достался бы и сторожу.
run_s85() (
    trap - HUP INT PIPE TERM
    exec "$SH_BIN" "$@" 9>&-
)

on_term() {
    die "установка прервана" "the installation was interrupted"
}

# Вернуть прежнюю версию и сообщить, чем кончилось (коды — в начале файла).
put_back() {
    REPLACING=0
    say "== Возвращаю прежнюю версию панели" "== Restoring the previous panel version" >&2
    run_s85 "$S85_NEW" restore >/dev/null 2>&1
    _pb_rc=$?
    rm -f "$S85_NEW" "$PANEL_CONF.new" "$HTTPD_CONF.new"
    if [ "$NO_START" = 1 ]; then
        run_s85 "$S85" stop >/dev/null 2>&1
    elif [ "$_pb_rc" = 0 ] && [ "$NET_CHECK" = 1 ]; then
        xp_panel_check "$OLD_BIND" "$OLD_BIND_PORT" "$HTDIGEST"
        [ $? != 1 ] || _pb_rc=1
    fi
    if [ "$_pb_rc" = 0 ]; then
        say "Обновление не установлено: работает прежняя версия ${OLD_VERSION:-}." "The update is not installed: the previous version ${OLD_VERSION:-} is running." >&2
        exit 3
    fi
    say "Прежняя версия тоже не отвечает. Журнал: $TMP_DIR/xray-panel-httpd.log. Панель можно поставить заново: sh install.sh" "The previous version does not respond either. Log: $TMP_DIR/xray-panel-httpd.log. You can install the panel again: sh install.sh" >&2
    exit 4
}

# Отвечает ли установленная панель: по сети, а если проверить так нельзя (не работает
# curl или на такую проверку не отвечала и прежняя версия) — хотя бы её скрипты.
panel_answers() {
    if [ "$NET_CHECK" = 1 ]; then
        xp_panel_check "$PANEL_HOST" "$PANEL_PORT" "$HTDIGEST" "$VERSION"
        case $? in
            0) return 0 ;;
            1) return 1 ;;
        esac
        say "   (curl не работает — проверяю без сети)" "   (curl does not work, checking without the network)"
    fi
    xp_panel_cgi "$SHARE_DIR" "$PANEL_CONF" "$LUA_BIN" "$PANEL_HOST:$PANEL_PORT"
}

NET_CHECK=1
if [ "$UPGRADE" = 1 ]; then
    if [ "$WAS_RUNNING" = 1 ]; then
        # Проверка по сети годится, только если её проходит и прежняя версия.
        xp_panel_check "$OLD_BIND" "$OLD_BIND_PORT" "$HTDIGEST"
        [ $? != 1 ] || NET_CHECK=0
    fi
    say "== Заменяю версию ${OLD_VERSION:-?} на $VERSION" "== Replacing version ${OLD_VERSION:-?} with $VERSION"
    rm -rf "$SHARE_DIR.failed" "$SHARE_DIR/.saved"
    # Более ранняя версия, к которой можно было вернуться до сих пор, ждёт исхода в
    # xray-panel.prev: она снова понадобится, если обновление не удастся.
    if ! mkdir "$SHARE_DIR/.saved" || ! chmod 700 "$SHARE_DIR/.saved" ||
        ! cp -p "$PANEL_CONF" "$HTTPD_CONF" "$S85" "$SHARE_DIR/.saved/" ||
        { [ -d "$SHARE_DIR.old" ] && ! { rm -rf "$SHARE_DIR.prev" && mv "$SHARE_DIR.old" "$SHARE_DIR.prev"; }; }; then
        die "не удалось сохранить файлы прежней версии" "could not save the files of the previous version"
    fi
    sync
    # Обрыв SSH и Ctrl+C посреди замены не должны её прервать: это несколько секунд.
    trap '' HUP INT PIPE
    trap on_term TERM
    REPLACING=1
    put_file "$S85_NEW" "$S85" 755 || die "не удалось создать $S85" "could not create $S85"
    if ! echo "$$" >"$UPDATE_PID" || ! : >"$UPDATE_MARK"; then
        die "не удалось записать $UPDATE_MARK" "could not write $UPDATE_MARK"
    fi
    sync
    run_s85 "$S85" stop update >/dev/null 2>&1
    if ! mv "$SHARE_DIR" "$SHARE_DIR.old" || ! mv "$STAGE" "$SHARE_DIR"; then
        die "не удалось установить файлы в $SHARE_DIR" "could not install the files to $SHARE_DIR"
    fi
    STAGE=""
    if ! mv -f "$PANEL_CONF.new" "$PANEL_CONF" || ! mv -f "$HTTPD_CONF.new" "$HTTPD_CONF"; then
        die "не удалось записать настройки в $CONF_DIR" "could not write the settings to $CONF_DIR"
    fi
    sync
else
    rm -rf "$SHARE_DIR.old"
    [ ! -d "$SHARE_DIR" ] || mv "$SHARE_DIR" "$SHARE_DIR.old"
    mv "$STAGE" "$SHARE_DIR" || die "не удалось установить файлы в $SHARE_DIR" "could not install the files to $SHARE_DIR"
    STAGE=""
    rm -rf "$SHARE_DIR.old"
    [ "$CONF_WORK" = "$PANEL_CONF" ] || mv -f "$CONF_WORK" "$PANEL_CONF"
    mv -f "$HTTPD_CONF.new" "$HTTPD_CONF"
    check_httpd_conf "$HTTPD_CONF"
    put_file "$S85_NEW" "$S85" 755 || die "не удалось создать $S85" "could not create $S85"
fi

if [ "$NO_START" = 0 ]; then
    run_s85 "$S85" start || die "панель не запустилась — см. $TMP_DIR/xray-panel-httpd.log" "the panel did not start: see $TMP_DIR/xray-panel-httpd.log"
    say "== Проверяю, что панель отвечает" "== Checking that the panel responds"
    if ! panel_answers; then
        [ -z "${XP_PANEL_ERR:-}" ] || printf '%s\n' "$XP_PANEL_ERR" >&2
        if [ "$UPGRADE" = 1 ]; then
            die "новая версия запустилась, но не отвечает на запросы" "the new version started but does not respond to requests"
        fi
        say "ВНИМАНИЕ: панель запущена, но на проверочный запрос не ответила. Попробуйте открыть её; журнал: $TMP_DIR/xray-panel-httpd.log" "WARNING: the panel is running but did not answer the test request. Try to open it; log: $TMP_DIR/xray-panel-httpd.log"
    fi
fi
if [ "$UPGRADE" = 1 ]; then
    rm -f "$UPDATE_MARK"
    sync
    rm -f "$UPDATE_PID"
    REPLACING=0
    trap - HUP INT PIPE TERM
    # Из прежней версии: ссылка на lighttpd больше не нужна, а panel.conf при возврате
    # через неделю был бы уже старым.
    rm -f "$SHARE_DIR.old/bin/xray-panel-httpd" "$SHARE_DIR.old/.saved/panel.conf"
    # Переустановка той же версии (сменили адрес или порт): вернуться, как и раньше,
    # можно к более ранней.
    if [ "$OLD_VERSION" = "$VERSION" ]; then
        rm -rf "$SHARE_DIR.old"
        [ ! -d "$SHARE_DIR.prev" ] || mv "$SHARE_DIR.prev" "$SHARE_DIR.old"
    fi
    rm -rf "$SHARE_DIR.prev"
fi
rm -f "$S85_NEW"
if [ -n "$FROM_JOB" ]; then
    say "== Установлена версия $VERSION" "== Version $VERSION is installed"
    exit 0
fi

# --- Xray: проверки без изменений -----------------------------------------
# Копия скрипта запуска Xray на случай, если его затрёт «opkg upgrade».
backup_init() {
    if [ -n "$ROOT" ] || [ ! -f "$INIT_DIR/S24xray" ] || [ -f /opt/root/S24xray.backup ]; then
        return 0
    fi
    mkdir -p /opt/root && cp -p "$INIT_DIR/S24xray" /opt/root/S24xray.backup &&
        say "== Резервная копия скрипта запуска Xray: /opt/root/S24xray.backup" "== Backup of the Xray startup script: /opt/root/S24xray.backup"
}

XRAY_DIR=$OPT/etc/xray
if [ -z "$ROOT" ]; then
    if [ -f "$XRAY_DIR/config.json" ]; then
        chmod 600 "$XRAY_DIR/config.json"
    else
        say "ВНИМАНИЕ: нет $XRAY_DIR/config.json — его можно создать в панели (вкладка «Конфиг»)" "WARNING: there is no $XRAY_DIR/config.json; you can create it in the panel (the “Config” tab)"
    fi
    if [ -f "$INIT_DIR/S24xray" ]; then
        backup_init
        grep -q GOMEMLIMIT "$INIT_DIR/S24xray" ||
            say "ВНИМАНИЕ: в $INIT_DIR/S24xray нет GOMEMLIMIT — для этого роутера задайте GOMEMLIMIT=\"$XP_AUTO_GOMEMLIMIT\" и GOGC=\"$XP_AUTO_GOGC\"" "WARNING: there is no GOMEMLIMIT in $INIT_DIR/S24xray; for this router set GOMEMLIMIT=\"$XP_AUTO_GOMEMLIMIT\" and GOGC=\"$XP_AUTO_GOGC\""
    fi
    for _j in "$XRAY_DIR"/*.json; do
        [ -f "$_j" ] || continue
        [ "${_j##*/}" = config.json ] && continue
        say "ВНИМАНИЕ: рядом с config.json лежит ${_j##*/} — Xray с -confdir склеит все *.json, панель управляет только config.json" "WARNING: ${_j##*/} is next to config.json; Xray with -confdir merges all *.json, while the panel manages only config.json"
    done
fi

# --- Ядро Xray, если его нет ------------------------------------------------
# Та же задача, что кнопка «Установить ядро» в панели (bin/job.sh core-install):
# ставит только недостающее, а ядро, которое не запускается, сама удаляет.
install_core() {
    # Блокировку возьмёт сама задача.
    exec 9>&-
    if [ -f "$XRAY_BIN_C" ]; then
        say "== Создаю скрипт автозапуска Xray…" "== Creating the Xray startup script…"
    else
        say "== Устанавливаю ядро Xray — обычно 1–3 минуты…" "== Installing the Xray core, usually 1–3 minutes…"
    fi
    if ! XRAY_PANEL_CONF=$PANEL_CONF "$SH_BIN" "$SHARE_DIR/bin/job.sh" core-install "install-$(date +%s)"; then
        say "ВНИМАНИЕ: установку ядра запустить не удалось (идёт другая операция?) — повторите в панели" "WARNING: could not start the core installation (another operation in progress?): try again in the panel"
        return 1
    fi
    # Задача держит блокировку до конца: общий режим flock дождётся её.
    "$FLOCK_C" -w 1800 -s "$LOCK_C" true
    sed 's/^/   /' "$RUN_DIR/xray-panel-job.log" 2>/dev/null
    grep -q '"status":"ok"' "$RUN_DIR/xray-panel-job.json" 2>/dev/null
}

XRAY_BIN_C=$(conf_get XRAY_BIN)
XRAY_BIN_C=${XRAY_BIN_C:-/opt/sbin/xray}
XRAY_INIT_C=$(conf_get XRAY_INIT)
XRAY_INIT_C=${XRAY_INIT_C:-/opt/etc/init.d/S24xray}
CORE_NOTE=""
if [ ! -f "$XRAY_BIN_C" ] || [ ! -f "$XRAY_INIT_C" ]; then
    if [ -f "$XRAY_BIN_C" ]; then
        _missing=$(xp_t "Нет скрипта автозапуска Xray ($XRAY_INIT_C): без него Xray не запустится после перезагрузки роутера." \
            "There is no Xray startup script ($XRAY_INIT_C): without it Xray will not start after a router reboot.")
        _question=$(xp_t "Создать его с лимитами памяти? (да/нет)" "Create it with memory limits? (yes/no)")
    else
        _missing=$(xp_t "Ядро Xray не установлено." "The Xray core is not installed.")
        _question=$(xp_t "Установить пакет xray-core и скрипт автозапуска? (да/нет)" \
            "Install the xray-core package and the startup script? (yes/no)")
    fi
    if [ "$WITH_XRAY" = 0 ] && [ -n "$TTY" ]; then
        ask "$_missing $_question" "$(xp_t да yes)"
        case $REPLY_VALUE in
            да | Да | ДА | д | Д | y | Y | yes | Yes | YES) WITH_XRAY=1 ;;
        esac
    fi
    if [ "$WITH_XRAY" = 1 ]; then
        if install_core; then
            say "== Ядро Xray и скрипт автозапуска на месте" "== The Xray core and the startup script are in place"
            backup_init
        else
            CORE_NOTE=$(xp_t "Установка ядра не удалась — подробности выше. Повторить: в панели (вкладка «Обновления») или sh install.sh --with-xray" \
                "The core installation failed, see the details above. To retry: in the panel (the “Updates” tab) or sh install.sh --with-xray")
        fi
    else
        CORE_NOTE="$_missing $(xp_t "Это можно сделать в панели (вкладка «Обновления») или командой: sh install.sh --with-xray" \
            "You can do it in the panel (the “Updates” tab) or with: sh install.sh --with-xray")"
    fi
fi

# Новые файлы — сразу на накопитель: роутер могут выключить в любой момент.
sync

_user=$(head -n 1 "$HTDIGEST" | cut -d: -f1)
[ -z "$CORE_NOTE" ] || printf '\n%s: %s\n' "$(xp_t ВНИМАНИЕ WARNING)" "$CORE_NOTE"
if [ "$XP_LANG" = en ]; then
    cat <<EOF

Done! Panel: http://$PANEL_HOST:$PANEL_PORT/   (login: $_user)
Open it from a phone or computer on your home network.
Change the password:  sh $SHARE_DIR/scripts/set-password.sh
Update the panel:     the “Updates” tab or sh $SHARE_DIR/scripts/update.sh
Remove the panel:     sh $SHARE_DIR/uninstall.sh   (together with Xray: --all)
The panel language can be switched in the panel itself (the RU/EN button).

======================================================================
 IMPORTANT: do not upgrade all packages at once with “opkg upgrade”.
 It will overwrite $INIT_DIR/S24xray with the stock version without
 memory limits (GOMEMLIMIT/GOGC), and a router with little memory
 may hang.
 Upgrade the Xray core and the packages the panel needs (lighttpd with
 its modules, curl, lua5.4) with the buttons on the “Updates” tab: the
 panel checks the new versions and restores the previous ones if they
 do not work. Upgrade your other packages one by one, by name.
EOF
else
    cat <<EOF

Готово! Панель: http://$PANEL_HOST:$PANEL_PORT/   (логин: $_user)
Открывайте с телефона или компьютера в домашней сети.
Сменить пароль:   sh $SHARE_DIR/scripts/set-password.sh
Обновить панель:  вкладка «Обновления» или sh $SHARE_DIR/scripts/update.sh
Удалить панель:   sh $SHARE_DIR/uninstall.sh   (вместе с Xray: --all)

======================================================================
 ВАЖНО: не обновляйте все пакеты разом командой «opkg upgrade».
 Она перезапишет $INIT_DIR/S24xray стандартной версией без лимитов
 памяти (GOMEMLIMIT/GOGC) — роутеру с небольшой памятью это грозит
 зависаниями.
 Ядро Xray и пакеты, которые нужны панели (lighttpd с модулями, curl,
 lua5.4), обновляйте кнопками на вкладке «Обновления»: панель проверит
 новые версии и вернёт прежние, если они не заработают. Остальные свои
 пакеты — по одному, по имени.
EOF
fi
[ -f "$ROOT/opt/root/S24xray.backup" ] && say " Копия скрипта запуска: /opt/root/S24xray.backup" " Backup of the startup script: /opt/root/S24xray.backup"
say "======================================================================"
