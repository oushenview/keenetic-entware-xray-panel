#!/bin/sh
# set-password.sh — задать логин и пароль панели (HTTP Digest, файл htdigest).
#
#   sh /opt/share/xray-panel/scripts/set-password.sh            — спросит логин и пароль
#   sh set-password.sh --user admin --password-stdin < файл     — пароль из stdin
#
# Хэш считается через md5sum из BusyBox (openssl и htdigest не нужны):
#   user:realm:md5(user:realm:password)
# Пароль не передаётся в аргументах команд и не попадает в журналы.
# Веб-сервер перечитывает файл сам — перезапуск не нужен.
# Язык сообщений — как у панели (файл lang рядом с panel.conf) или --lang ru|en.
# shellcheck disable=SC1111

umask 077
PATH="${PATH:+$PATH:}/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin"

CONF=${XRAY_PANEL_CONF:-/opt/etc/xray-panel/panel.conf}
FILE=""
REALM=""
USER_NAME=""
FROM_STDIN=0
QUIET=0
UI_LANG=ru
LANG_ARG=""
_prev=""
for _a in "$@"; do
    [ "$_prev" = --lang ] && LANG_ARG=$_a
    [ "$_prev" = --conf ] && CONF=$_a
    _prev=$_a
done
[ "$LANG_ARG" = en ] && UI_LANG=en
# Без --lang — язык панели: справка и ошибки в параметрах тоже на нём.
if [ -z "$LANG_ARG" ] && [ -r "${CONF%/*}/lang" ]; then
    _l=""
    read -r _l <"${CONF%/*}/lang" || :
    case $_l in en | en"$(printf '\r')") UI_LANG=en ;; esac
fi

# Текст на языке панели: txt "по-русски" "in English" (без перевода строки).
txt() {
    if [ "$UI_LANG" = en ] && [ $# -ge 2 ]; then printf '%s' "$2"; else printf '%s' "$1"; fi
}

# То же с переводом строки.
msg() {
    txt "$@"
    echo
}

die() {
    echo "set-password: $(txt "$@")" >&2
    exit 1
}

usage() {
    if [ "$UI_LANG" = en ]; then
        cat <<'EOF'
Usage: set-password.sh [--user LOGIN] [--password-stdin] [--conf FILE]
                       [--file FILE] [--realm REALM] [--quiet] [--lang ru|en]
EOF
        return 0
    fi
    cat <<'EOF'
Использование: set-password.sh [--user ЛОГИН] [--password-stdin] [--conf ФАЙЛ]
                               [--file ФАЙЛ] [--realm REALM] [--quiet] [--lang ru|en]
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        --user) [ $# -ge 2 ] || die "нет значения для --user" "no value for --user"; USER_NAME=$2; shift ;;
        --file) [ $# -ge 2 ] || die "нет значения для --file" "no value for --file"; FILE=$2; shift ;;
        --realm) [ $# -ge 2 ] || die "нет значения для --realm" "no value for --realm"; REALM=$2; shift ;;
        --conf) [ $# -ge 2 ] || die "нет значения для --conf" "no value for --conf"; CONF=$2; shift ;;
        --lang)
            case ${2:-} in
                ru | en) LANG_ARG=$2 ;;
                *) die "--lang: укажите ru или en" "--lang: use ru or en" ;;
            esac
            shift
            ;;
        --password-stdin) FROM_STDIN=1 ;;
        --quiet) QUIET=1 ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "неизвестный параметр: $1" "unknown option: $1" ;;
    esac
    shift
done

conf_value() {
    [ -r "$CONF" ] || return 0
    sed -n "s/^[[:space:]]*$1=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}[[:space:]]*\$/\1/p" "$CONF" | tail -n 1
}

[ -n "$REALM" ] || REALM=$(conf_value PANEL_REALM)
[ -n "$REALM" ] || REALM=xray-panel
if [ -z "$FILE" ]; then
    FILE="${CONF%/*}/htdigest"
    [ "$FILE" = "$CONF" ] && FILE=./htdigest
fi

case $REALM in
    *[!A-Za-z0-9._\ -]*) die "realm может содержать только латиницу, цифры, пробел и . _ -" \
        "the realm may contain only Latin letters, digits, space and . _ -" ;;
esac

# Логин по умолчанию — из текущего файла, иначе admin.
if [ -z "$USER_NAME" ] && [ -r "$FILE" ]; then
    USER_NAME=$(head -n 1 "$FILE" | cut -d: -f1)
fi

TTY=""
if [ "$FROM_STDIN" = 0 ]; then
    if [ -t 0 ]; then
        TTY=/dev/stdin
    elif [ -r /dev/tty ] && ( : </dev/tty ) 2>/dev/null; then
        TTY=/dev/tty
    else
        die "нет терминала: используйте --password-stdin" "no terminal: use --password-stdin"
    fi
fi

if [ -z "$USER_NAME" ]; then
    if [ -n "$TTY" ]; then
        txt "Логин для входа в панель [admin]: " "Panel login [admin]: " >&2
        read -r USER_NAME <"$TTY" || USER_NAME=""
    fi
    [ -n "$USER_NAME" ] || USER_NAME="admin"
fi

case $USER_NAME in
    *[!A-Za-z0-9._-]*) die "логин может содержать только латиницу, цифры и . _ -" \
        "the login may contain only Latin letters, digits and . _ -" ;;
esac
[ "${#USER_NAME}" -le 32 ] || die "логин длиннее 32 символов" "the login is longer than 32 characters"

read_secret() {
    # $1 — приглашение. Ввод не отображается на экране.
    printf '%s' "$1" >&2
    stty -echo <"$TTY" 2>/dev/null
    _s=""
    read -r _s <"$TTY" || _s=""
    stty echo <"$TTY" 2>/dev/null
    printf '\n' >&2
    REPLY_SECRET=$_s
}

if [ "$FROM_STDIN" = 1 ]; then
    PASS=""
    IFS= read -r PASS || [ -n "$PASS" ] || die "пароль не получен из stdin" "no password received from stdin"
else
    trap 'stty echo <"$TTY" 2>/dev/null; exit 1' INT TERM HUP
    while :; do
        read_secret "$(txt "Пароль (не меньше 8 символов, латиница/цифры/знаки): " \
            "Password (at least 8 characters, Latin letters/digits/symbols): ")"
        PASS=$REPLY_SECRET
        read_secret "$(txt "Повторите пароль: " "Repeat the password: ")"
        if [ "$PASS" != "$REPLY_SECRET" ]; then
            msg "Пароли не совпадают, попробуйте ещё раз." "The passwords do not match, try again." >&2
            continue
        fi
        break
    done
    trap - INT TERM HUP
fi

PASS=$(printf '%s' "$PASS" | tr -d '\r')
[ "${#PASS}" -ge 8 ] || die "пароль короче 8 символов" "the password is shorter than 8 characters"
if [ -n "$(printf '%s' "$PASS" | tr -d ' -~')" ]; then
    die "пароль: только латиница, цифры и обычные знаки (без кириллицы)" \
        "password: only Latin letters, digits and common symbols"
fi

HASH=$(printf '%s:%s:%s' "$USER_NAME" "$REALM" "$PASS" | md5sum | cut -d' ' -f1)
PASS=""
case $HASH in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
    *) die "md5sum не сработал" "md5sum failed" ;;
esac
[ "${#HASH}" -eq 32 ] || die "md5sum вернул неожиданный результат" "md5sum returned an unexpected result"

DIR=${FILE%/*}
[ "$DIR" = "$FILE" ] && DIR=.
mkdir -p "$DIR" || die "не удалось создать каталог $DIR" "could not create directory $DIR"
TMP="$DIR/.htdigest.tmp.$$"
if ! printf '%s:%s:%s\n' "$USER_NAME" "$REALM" "$HASH" >"$TMP"; then
    rm -f "$TMP"
    die "не удалось записать $FILE" "could not write $FILE"
fi
chmod 600 "$TMP"
mv -f "$TMP" "$FILE" || die "не удалось записать $FILE" "could not write $FILE"
chmod 600 "$FILE"

[ "$QUIET" = 1 ] || msg "Готово: логин «$USER_NAME», пароль сохранён в $FILE" \
    "Done: login “$USER_NAME”, the password is saved to $FILE"
