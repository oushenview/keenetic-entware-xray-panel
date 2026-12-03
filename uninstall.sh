#!/bin/sh
# uninstall.sh — удаление keenetic-entware-xray-panel.
#
#   sh /opt/share/xray-panel/uninstall.sh [--yes] [--keep-config] [--root КАТАЛОГ]
#
# Удаляет только файлы панели. Xray, его конфиг, резервные копии и S24xray
# не трогаются. Пакеты (lighttpd, lua5.4, flock, curl) остаются — их можно
# удалить вручную, если они больше ничему не нужны.

PATH="${PATH:+$PATH:}/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin"

main() {
    ROOT=""
    ASSUME_YES=0
    KEEP_CONFIG=0
    while [ $# -gt 0 ]; do
        case $1 in
            --yes | -y) ASSUME_YES=1 ;;
            --keep-config) KEEP_CONFIG=1 ;;
            --root)
                [ $# -ge 2 ] || { echo "нет значения для --root" >&2; return 1; }
                ROOT=${2%/}
                shift
                ;;
            -h | --help)
                echo "Использование: uninstall.sh [--yes] [--keep-config] [--root КАТАЛОГ]"
                return 0
                ;;
            *)
                echo "неизвестный параметр: $1" >&2
                return 1
                ;;
        esac
        shift
    done

    OPT=$ROOT/opt
    SHARE_DIR=$OPT/share/xray-panel
    CONF_DIR=$OPT/etc/xray-panel
    S85=$OPT/etc/init.d/S85xray-panel
    S80=$OPT/etc/init.d/S80lighttpd

    if [ -z "$ROOT" ] && [ "$(id -u)" != 0 ]; then
        echo "запустите удаление от root" >&2
        return 1
    fi

    if [ "$ASSUME_YES" = 0 ]; then
        if [ -t 0 ]; then
            _tty=/dev/stdin
        elif [ -r /dev/tty ] && ( : </dev/tty ) 2>/dev/null; then
            _tty=/dev/tty
        else
            echo "нет терминала для подтверждения: запустите с --yes" >&2
            return 1
        fi
        printf 'Удалить xray-panel? Xray и его конфиг останутся. [y/N]: ' >&2
        _a=""
        read -r _a <"$_tty" || _a=""
        case $_a in
            y | Y | yes | д | Д | да) ;;
            *)
                echo "Отменено."
                return 0
                ;;
        esac
    fi

    if [ -f "$S85" ]; then
        sh "$S85" stop >/dev/null 2>&1
        rm -f "$S85"
    fi
    rm -f "$ROOT"/var/run/xray-panel-httpd.pid "$ROOT"/var/run/xray-panel-logguard.pid \
        "$ROOT"/var/run/xray-panel.lock
    rm -f "$ROOT"/tmp/xray-panel-*

    _s80_note=0
    [ -f "$CONF_DIR/.s80lighttpd-disabled" ] && _s80_note=1
    if [ "$KEEP_CONFIG" = 1 ]; then
        echo "Настройки и пароль сохранены в $CONF_DIR"
    else
        rm -rf "$CONF_DIR"
    fi
    rm -rf "$SHARE_DIR"

    echo "xray-panel удалена. Xray продолжает работать как раньше."
    if [ "$_s80_note" = 1 ] && [ -f "$S80" ]; then
        echo "Системный автозапуск lighttpd был отключён установщиком. Включить: chmod +x $S80"
    fi
    echo "Пакеты оставлены. Если они больше не нужны:"
    echo "  opkg remove lighttpd-mod-cgi lighttpd-mod-auth lighttpd-mod-authn_file lighttpd-mod-setenv lighttpd lua5.4"
    return 0
}

main "$@"
exit $?
