#!/bin/sh
# pkgs.sh — копия пакетов opkg перед обновлением и возврат к ней.
#
# opkg не умеет возвращать прежнюю версию, и в Entware её уже нет. Поэтому перед
# обновлением (bin/job.sh pkgs-upgrade) сохраняются сами файлы пакетов и записи о них
# в базе opkg.
#
#   pkgs.sh save КАТАЛОГ ПАКЕТ…  — сохранить пакеты
#   pkgs.sh restore ОТМЕТКА      — вернуть их; каталог копии записан в файле-отметке
#   pkgs.sh keep ОТМЕТКА         — новые пакеты работают: убрать копию и отметку
#
# Отметка (/opt/etc/xray-panel/.packages) лежит, пока пакеты обновляются. Если в это
# время пропало питание, restore вызовет при загрузке S85xray-panel.
# Коды: 0 — готово, 1 — не удалось; 2 (только keep) — новые библиотеки не подходят другой
# программе, её файл напечатан в последней строке: копия остаётся, нужен restore.

case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || XP_SELF_DIR=. ;;
    *) XP_SELF_DIR=$(pwd) ;;
esac
# Нужны только программы BusyBox: файлов обновляемых пакетов в этот момент может не быть.
# grep и awk бывают и отдельными пакетами, которым нужны как раз обновляемые библиотеки
# (grep — libpcre2, gawk — libgmp), поэтому — явно из BusyBox.
if echo x | busybox grep -q x 2>/dev/null; then grep() { busybox grep "$@"; }; fi
if echo x | busybox awk '{ exit 0 }' 2>/dev/null; then awk() { busybox awk "$@"; }; fi
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

INFO=${OPKG_STATUS%/status}/info
OPT_LIB=${OPKG_STATUS%/opkg/status}

# Файлы пакета $1 в базе opkg: имя.list, имя.control, имя.postinst… (в FILES, через
# перевод строки). «lua5.*» захватил бы и lua5.4.list — такие имена пропускаются.
info_files() {
    FILES=""
    for _if in "$INFO/$1".*; do
        case ${_if#"$INFO/$1".} in *.* | '*') continue ;; esac
        FILES="$FILES$_if
"
    done
}

# Установленные пакеты не из $SET, которым нужен хотя бы один пакет из $SET.
dependents() {
    awk -v set=" $SET " '
        /^Package: / { name = $2 }
        /^Depends: / && !index(set, " " name " ") {
            gsub(/[,|]/, " ")
            n = split($0, dep, " ")
            for (i = 2; i <= n; i++) if (index(set, " " dep[i] " ")) { print name; break }
        }' "$OPKG_STATUS"
}

# Хватает ли файлу $1 библиотек и функций в них. Отвечает загрузчик Entware (так же
# работает «ldd -r»); сама программа не запускается.
loads() {
    _lo=$(LD_WARN=1 LD_BIND_NOW=1 "$LOADER" --list "$1" 2>&1) || return 1
    case $_lo in *'not found'* | *'undefined symbol'*) return 1 ;; esac
}

find_loader() {
    for LOADER in "$OPT_LIB"/ld*.so.[0-9]; do [ ! -x "$LOADER" ] || return 0; done
    return 1
}

# Чужие программы и библиотеки, которым нужны обновляемые пакеты и которым сейчас всего
# хватает: после обновления должно хватать и новых версий (keep). Не больше 300 файлов —
# это несколько секунд.
others() {
    find_loader || return 0
    for _p in $(dependents); do cat "$INFO/$_p.list" 2>/dev/null; done | while IFS= read -r _f; do
        case $_f in *.so | *.so.*) ;; *) [ -x "$_f" ] || continue ;; esac
        if [ -f "$_f" ] && [ ! -L "$_f" ] && loads "$_f"; then printf '%s\n' "$_f"; fi
    done | head -n 300
}

save() {
    _bk=$1
    shift
    SET=$*
    rm -rf "$_bk"
    mkdir -p "$_bk/files" "$_bk/info" && cp -p "$OPKG_STATUS" "$_bk/status" || return 1
    for _p in "$@"; do
        if [ ! -f "$INFO/$_p.list" ]; then
            xp_t "Нет списка файлов пакета $_p ($INFO/$_p.list)" \
                "The file list of the package $_p is missing ($INFO/$_p.list)"
            echo
            return 1
        fi
        info_files "$_p"
        while IFS= read -r _f; do
            [ -z "$_f" ] || cp -p "$_f" "$_bk/info/" || return 1
        done <<LIST
$FILES
LIST
        while IFS= read -r _f; do
            if [ -L "$_f" ] || [ -f "$_f" ]; then
                mkdir -p "$_bk/files${_f%/*}" && cp -a "$_f" "$_bk/files$_f" || return 1
            fi
        done <"$INFO/$_p.list"
    done
    others >"$_bk/others"
    printf '%s\n' "$SET" >"$_bk/packages" || return 1
    sync
}

# Каталог копии из отметки $1 — в BK, пакеты — в SET. Имя каталога проверяется: его
# содержимое потом удаляется.
open_mark() {
    BK=$(head -n 1 "$1" 2>/dev/null)
    case $BK in /*/xray-panel-pkgs) ;; *) return 1 ;; esac
    [ -f "$BK/status" ] && [ -f "$BK/packages" ] || return 1
    read -r SET <"$BK/packages"
}

# Копия и скачанные архивы (их каталог — рядом, см. bin/job-update.sh) не нужны.
close_mark() {
    sync
    rm -f "$1"
    sync
    rm -rf "$BK" "${BK%/*}/xray-panel-cache"
}

# Одинаковы ли обычные файлы $1 и $2: содержимое и права.
same() {
    [ ! -L "$1" ] && [ ! -L "$2" ] && cmp -s "$1" "$2" 2>/dev/null || return 1
    # shellcheck disable=SC2012
    [ "$(ls -ln "$1" | cut -c1-10)" = "$(ls -ln "$2" | cut -c1-10)" ]
}

# Поставить на место файл из копии: рядом и переименованием. Не изменившиеся файлы не
# переписываются — накопитель бережём.
put() {
    ! same "$1" "$2" || return 0
    mkdir -p "${2%/*}" && cp -a "$1" "$2.xp-new" && mv -f "$2.xp-new" "$2"
}

restore() {
    open_mark "$1" || return 1
    _rs_rc=0
    # Файлы, которые появились только в новой версии.
    for _p in $SET; do
        [ -f "$INFO/$_p.list" ] || continue
        while IFS= read -r _f; do
            if [ -d "$_f" ] && [ ! -L "$_f" ]; then continue; fi
            if [ -L "$BK/files$_f" ] || [ -e "$BK/files$_f" ]; then continue; fi
            grep -qxF -- "$_f" "$BK/info/$_p.list" || rm -f "$_f"
        done <"$INFO/$_p.list"
    done
    _rs_list=$RUN_DIR/xray-panel-pkgs.$$
    (cd "$BK/files" && find . ! -type d) >"$_rs_list"
    while IFS= read -r _f; do
        put "$BK/files/${_f#./}" "/${_f#./}" || _rs_rc=1
    done <"$_rs_list"
    rm -f "$_rs_list"
    for _p in $SET; do
        info_files "$_p"
        while IFS= read -r _f; do
            [ -z "$_f" ] || [ -f "$BK/info/${_f##*/}" ] || rm -f "$_f"
        done <<LIST
$FILES
LIST
    done
    for _f in "$BK"/info/*; do
        put "$_f" "$INFO/${_f##*/}" || _rs_rc=1
    done
    put "$BK/status" "$OPKG_STATUS" || _rs_rc=1
    [ "$_rs_rc" = 0 ] || return 1
    close_mark "$1"
}

# Вернуть из копии библиотеки, которых не нашёл загрузчик (его ответ — в _lo): новая
# версия сменила номер (libX.so.8 → libX.so.9), а чужой программе нужна прежняя. Лежать
# рядом с новой она может. Код 0 — что-то вернули, можно проверить ещё раз.
bring_back() {
    _bb_rc=1
    for _bn in $(printf '%s\n' "$_lo" | sed -n 's/^[[:space:]]*\([A-Za-z0-9._+-]*\) => not found.*/\1/p'); do
        _bl=$(awk -v n="/$_bn" 'substr($0, length($0) - length(n) + 1) == n { print; exit }' "$BK"/info/*.list)
        [ -n "$_bl" ] || continue
        # Имя библиотеки — обычно ссылка на её файл: libX.so.8 → libX.so.8.10.
        _bt=""
        [ ! -L "$BK/files$_bl" ] || _bt=${_bl%/*}/$(readlink "$BK/files$_bl")
        for _bf in "$_bt" "$_bl"; do
            if [ -z "$_bf" ] || [ -e "$_bf" ]; then continue; fi
            cp -a "$BK/files$_bf" "$_bf" 2>/dev/null && _bb_rc=0
        done
    done
    return "$_bb_rc"
}

keep() {
    open_mark "$1" || return 1
    # Автозапуск, который был отключён (S80lighttpd), новый пакет снова включает.
    for _p in $SET; do
        while IFS= read -r _f; do
            case $_f in
                */init.d/S*) [ ! -f "$BK/files$_f" ] || [ -x "$BK/files$_f" ] || chmod a-x "$_f" ;;
            esac
        done <"$BK/info/$_p.list"
    done
    if [ -s "$BK/others" ] && find_loader; then
        while IFS= read -r _f; do
            [ -f "$_f" ] || continue
            _kt=0
            until loads "$_f"; do
                _kt=$((_kt + 1))
                if [ "$_kt" -gt 5 ] || ! bring_back; then
                    printf '%s\n%s\n' "$_lo" "$_f"
                    return 2
                fi
            done
        done <"$BK/others"
    fi
    close_mark "$1"
}

_cmd=${1:-}
[ $# -lt 2 ] || shift
case $_cmd in
    save) save "$@" ;;
    restore) restore "$1" ;;
    keep) keep "$1" ;;
    *) exit 64 ;;
esac
