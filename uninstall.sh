#!/bin/sh
# uninstall.sh — удаление keenetic-entware-xray-panel.
#
#   sh /opt/share/xray-panel/uninstall.sh            — только панель
#   sh /opt/share/xray-panel/uninstall.sh --all      — панель и Xray
#
# Без --all удаляются только файлы панели: Xray, его конфиг, резервные копии
# и S24xray остаются и работают как раньше; пакеты (lighttpd, lua5.4, flock,
# curl) тоже остаются.
#
# --all удаляет ещё и Xray:
#   - пакет xray-core (и мета-пакет xray, если он стоит — вместе с его S24xray);
#   - скрипт автозапуска S24xray, только если его создала панель (в нём есть
#     строка «Создан панелью keenetic-entware-xray-panel»): чужой остаётся;
#   - config.json, config.json.bak и config.json.failed (с --keep-xray-config — остаются),
#     резервную копию ядра xray.bak, PID-файл и журнал Xray;
#   - пакеты, которые поставил установщик панели (их список он сохраняет),
#     если они больше ничему не нужны (с --keep-packages — остаются).
# Настройки KeeneticOS (Proxy0, политики) панель не меняет — о Proxy0
# удаление только напомнит.
#
# Язык сообщений — как у панели (файл lang рядом с panel.conf) или --lang ru|en.
# shellcheck disable=SC1111

PATH="${PATH:+$PATH:}/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# Строка в S24xray, созданном панелью из etc/S24xray.in (как xray.INIT_MARKER).
INIT_MARKER="Создан панелью keenetic-entware-xray-panel" # i18n-ok: не переводить

UI_LANG=ru

# Сообщение на языке панели: say "по-русски" "in English".
say() {
    if [ "$UI_LANG" = en ] && [ $# -ge 2 ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi
}

# То же без перевода строки (для вопросов).
ask_text() {
    if [ "$UI_LANG" = en ] && [ $# -ge 2 ]; then printf '%s' "$2"; else printf '%s' "$1"; fi
}

usage() {
    if [ "$UI_LANG" = en ]; then
        cat <<'EOF'
Removing keenetic-entware-xray-panel.

Usage: sh uninstall.sh [options]

  --all                also remove Xray: the xray-core package, its config and the
                       S24xray startup script (if the panel created it)
  --keep-xray-config   with --all: keep /opt/etc/xray/config.json
  --keep-packages      with --all: keep the packages installed by the installer
  --keep-config        keep the panel settings and password
  --yes                do not ask for confirmation
  --lang ru|en         message language (by default, the panel language)
  --root DIR           another root (for tests)
EOF
        return 0
    fi
    cat <<'EOF'
Удаление keenetic-entware-xray-panel.

Использование: sh uninstall.sh [параметры]

  --all                удалить и Xray: пакет xray-core, его конфиг и скрипт
                       автозапуска S24xray (если его создала панель)
  --keep-xray-config   с --all: оставить /opt/etc/xray/config.json
  --keep-packages      с --all: оставить пакеты, поставленные установщиком
  --keep-config        оставить настройки и пароль панели
  --yes                не спрашивать подтверждения
  --lang ru|en         язык сообщений (по умолчанию — язык панели)
  --root КАТАЛОГ       другой корень (для тестов)
EOF
}

# conf_get КЛЮЧ ЗНАЧЕНИЕ_ПО_УМОЛЧАНИЮ — значение из panel.conf (как install.sh).
conf_get() {
    _v=""
    if [ -r "$PANEL_CONF" ]; then
        _v=$(sed -n "s/^[[:space:]]*$1=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}[[:space:]]*\$/\1/p" "$PANEL_CONF" | tail -n 1)
    fi
    printf '%s\n' "${_v:-$2}"
}

pkg_installed() {
    grep -qx "Package: $1" "$OPKG_STATUS" 2>/dev/null
}

# PID демона xray из PID-файла (не `xray run -test`), если он жив.
xray_pidfile_pid() {
    [ -r "$XRAY_PIDFILE" ] || return 1
    _pid=$(head -n 1 "$XRAY_PIDFILE" 2>/dev/null | tr -cd '0-9')
    [ -n "$_pid" ] || return 1
    _comm=""
    read -r _comm <"/proc/$_pid/comm" 2>/dev/null || [ -n "$_comm" ] || return 1
    [ "$_comm" = xray ] || return 1
    echo "$_pid"
}

stop_xray() {
    if [ -f "$XRAY_INIT" ]; then
        if [ -x "$XRAY_INIT" ]; then
            "$XRAY_INIT" stop >/dev/null 2>&1
        else
            sh "$XRAY_INIT" stop >/dev/null 2>&1
        fi
    fi
    # Скрипт запуска мог не остановить Xray (или его уже нет) — PID-файл.
    if _p=$(xray_pidfile_pid); then
        kill "$_p" 2>/dev/null
        _i=0
        while [ "$_i" -lt 10 ] && kill -0 "$_p" 2>/dev/null; do
            sleep 1
            _i=$((_i + 1))
        done
        kill -0 "$_p" 2>/dev/null && kill -9 "$_p" 2>/dev/null
    fi
    rm -f "$XRAY_PIDFILE"
}

# opkg remove по одному пакету: если пакет нужен другим, opkg откажется —
# это не ошибка удаления, пакет просто останется.
opkg_remove() {
    for _p in "$@"; do
        pkg_installed "$_p" || continue
        if "$OPKG_BIN" --autoremove remove "$_p" >"$TMP_OUT" 2>&1 && ! pkg_installed "$_p"; then
            say "  удалён пакет $_p" "  removed package $_p"
        else
            say "  пакет $_p не удалён:" "  package $_p was not removed:" >&2
            sed 's/^/    /' "$TMP_OUT" | tail -n 5 >&2
            REMOVE_FAILED="$REMOVE_FAILED $_p"
        fi
    done
    rm -f "$TMP_OUT"
}

remove_xray() {
    say "== Удаляю Xray" "== Removing Xray"
    stop_xray
    say "  Xray остановлен" "  Xray stopped"

    if [ -x "$OPKG_BIN" ]; then
        # Мета-пакет xray зависит от xray-core — сначала он.
        opkg_remove xray xray-core
    elif [ -f "$XRAY_BIN" ]; then
        say "  нет $OPKG_BIN — пакет xray-core не удалён" "  there is no $OPKG_BIN, so the xray-core package was not removed" >&2
        REMOVE_FAILED="$REMOVE_FAILED xray-core"
    fi

    if [ -f "$XRAY_INIT" ]; then
        if grep -qF "$INIT_MARKER" "$XRAY_INIT" 2>/dev/null; then
            rm -f "$XRAY_INIT"
            say "  удалён скрипт автозапуска $XRAY_INIT (его создала панель)" "  removed the startup script $XRAY_INIT (the panel created it)"
        else
            KEPT_INIT=1
        fi
    fi

    rm -f "$XRAY_BIN.bak" "$XRAY_BIN.prev" "${XRAY_BIN%/*}/.${XRAY_BIN##*/}.tmp."* "${XRAY_BIN%/*}/.${XRAY_BIN##*/}.bak.tmp."*
    rm -f "$XRAY_LOG" "$XRAY_LOG.guard."*

    _xdir=${XRAY_CONFIG%/*}
    _xbase=${XRAY_CONFIG##*/}
    if [ "$KEEP_XRAY_CONFIG" = 1 ]; then
        [ -f "$XRAY_CONFIG" ] && say "  конфиг Xray оставлен: $XRAY_CONFIG" "  the Xray config is kept: $XRAY_CONFIG"
    else
        rm -f "$XRAY_CONFIG" "$XRAY_CONFIG.bak" "$XRAY_CONFIG.failed" "$_xdir/.$_xbase.new" \
            "$_xdir/.$_xbase.tmp."* "$_xdir/.$_xbase.bak.tmp."* "$_xdir/.$_xbase.failed.tmp."*
        if [ -d "$_xdir" ]; then
            if rmdir "$_xdir" 2>/dev/null; then
                say "  удалён каталог $_xdir" "  removed directory $_xdir"
            else
                KEPT_XDIR=1
            fi
        fi
    fi
}

main() {
    ROOT=""
    ASSUME_YES=0
    KEEP_CONFIG=0
    ALL=0
    KEEP_XRAY_CONFIG=0
    KEEP_PACKAGES=0
    # --for-reinstall: вызов из install.sh --clean — без подсказок про пакеты
    # и Proxy0 (всё сейчас поставится заново).
    FOR_REINSTALL=0
    LANG_ARG=""
    _prev=""
    for _a in "$@"; do
        [ "$_prev" = --lang ] && LANG_ARG=$_a
        [ "$_prev" = --root ] && ROOT=${_a%/}
        _prev=$_a
    done
    [ "$LANG_ARG" = en ] && UI_LANG=en
    # Без --lang — язык панели: справка и ошибки в параметрах тоже на нём.
    if [ -z "$LANG_ARG" ] && [ -r "$ROOT/opt/etc/xray-panel/lang" ]; then
        _l=""
        read -r _l <"$ROOT/opt/etc/xray-panel/lang" || :
        case $_l in en | en"$(printf '\r')") UI_LANG=en ;; esac
    fi
    while [ $# -gt 0 ]; do
        case $1 in
            --yes | -y) ASSUME_YES=1 ;;
            --keep-config) KEEP_CONFIG=1 ;;
            --all) ALL=1 ;;
            --keep-xray-config) KEEP_XRAY_CONFIG=1 ;;
            --keep-packages) KEEP_PACKAGES=1 ;;
            --for-reinstall) FOR_REINSTALL=1 ;;
            --lang)
                case ${2:-} in
                    ru | en) LANG_ARG=$2 ;;
                    *)
                        say "--lang: укажите ru или en" "--lang: use ru or en" >&2
                        return 1
                        ;;
                esac
                shift
                ;;
            --root)
                [ $# -ge 2 ] || { say "нет значения для --root" "no value for --root" >&2; return 1; }
                ROOT=${2%/}
                shift
                ;;
            -h | --help)
                usage
                return 0
                ;;
            *)
                say "неизвестный параметр: $1" "unknown option: $1" >&2
                usage >&2
                return 1
                ;;
        esac
        shift
    done

    OPT=$ROOT/opt
    SHARE_DIR=$OPT/share/xray-panel
    CONF_DIR=$OPT/etc/xray-panel
    PANEL_CONF=$CONF_DIR/panel.conf
    S85=$OPT/etc/init.d/S85xray-panel
    S80=$OPT/etc/init.d/S80lighttpd
    PKG_LIST=$CONF_DIR/.installed-packages

    # Пути Xray — из настроек панели, пока они не удалены.
    XRAY_BIN=$(conf_get XRAY_BIN "$OPT/sbin/xray")
    XRAY_CONFIG=$(conf_get XRAY_CONFIG "$OPT/etc/xray/config.json")
    XRAY_INIT=$(conf_get XRAY_INIT "$OPT/etc/init.d/S24xray")
    XRAY_PIDFILE=$(conf_get XRAY_PIDFILE "$ROOT/var/run/opt-xray.pid")
    XRAY_LOG=$(conf_get XRAY_LOG "$ROOT/tmp/opt-xray.log")
    OPKG_BIN=$(conf_get OPKG_BIN "$OPT/bin/opkg")
    OPKG_STATUS=$(conf_get OPKG_STATUS "$OPT/lib/opkg/status")
    NDMC_BIN=$(conf_get NDMC_BIN /bin/ndmc)
    PROXY_IFACE=$(conf_get PROXY_IFACE Proxy0)
    TMP_OUT=$ROOT/tmp/xray-panel-uninstall.$$
    REMOVE_FAILED=""
    KEPT_INIT=0
    KEPT_XDIR=0

    if [ -z "$ROOT" ] && [ "$(id -u)" != 0 ]; then
        say "запустите удаление от root" "run the removal as root" >&2
        return 1
    fi

    if [ "$ASSUME_YES" = 0 ]; then
        if [ -t 0 ]; then
            _tty=/dev/stdin
        elif [ -r /dev/tty ] && ( : </dev/tty ) 2>/dev/null; then
            _tty=/dev/tty
        else
            say "нет терминала для подтверждения: запустите с --yes" "no terminal for confirmation: run with --yes" >&2
            return 1
        fi
        if [ "$ALL" = 1 ]; then
            say "Будут удалены панель и Xray:" "The panel and Xray will be removed:" >&2
            say "  - пакет xray-core (и мета-пакет xray, если он установлен);" "  - the xray-core package (and the xray meta-package, if installed);" >&2
            say "  - скрипт автозапуска $XRAY_INIT, если его создала панель;" "  - the startup script $XRAY_INIT, if the panel created it;" >&2
            if [ "$KEEP_XRAY_CONFIG" = 0 ]; then
                say "  - конфиг Xray $XRAY_CONFIG и его резервная копия (ссылку на сервер потом придётся вставить заново);" "  - the Xray config $XRAY_CONFIG and its backup (you will need to paste the server link again later);" >&2
            fi
            if [ "$KEEP_PACKAGES" = 0 ] && [ -s "$PKG_LIST" ]; then
                _list=$(tr '\n' ' ' <"$PKG_LIST")
                say "  - пакеты, поставленные установщиком панели: $_list" \
                    "  - the packages installed by the panel installer: $_list" >&2
            fi
            say "Интернет у устройств, которые идут через Proxy0, перестанет работать." "Devices that go through Proxy0 will lose internet access." >&2
            ask_text "Удалить? [y/N]: " "Remove? [y/N]: " >&2
        else
            ask_text "Удалить xray-panel? Xray и его конфиг останутся. [y/N]: " \
                "Remove xray-panel? Xray and its config will stay. [y/N]: " >&2
        fi
        _a=""
        read -r _a <"$_tty" || _a=""
        case $_a in
            y | Y | yes | д | Д | да) ;;
            *)
                say "Отменено." "Cancelled."
                return 0
                ;;
        esac
    fi

    say "== Удаляю панель" "== Removing the panel"
    if [ -f "$S85" ]; then
        sh "$S85" stop >/dev/null 2>&1
        rm -f "$S85"
    fi
    # Временный Xray, если поиск сервера прервался и не остановил его сам.
    _p=$(cat "$ROOT/tmp/xray-panel-scout.pid" 2>/dev/null)
    case $_p in
        '' | *[!0-9]*) ;;
        *)
            # Под этим номером может работать уже другая программа.
            case $(tr '\000' ' ' 2>/dev/null <"/proc/$_p/cmdline") in
                *"/xray-panel-scout."*) kill "$_p" 2>/dev/null ;;
            esac
            ;;
    esac
    rm -f "$ROOT"/var/run/xray-panel-httpd.pid "$ROOT"/var/run/xray-panel-logguard.pid \
        "$ROOT"/var/run/xray-panel-update.pid "$ROOT"/var/run/xray-panel.lock
    # Остатки обновлений: распакованный архив, копия пакетов и скачанные пакеты.
    _opkg_tmp=$(conf_get OPKG_TMP_DIR "$OPT/tmp")
    rm -rf "$ROOT"/tmp/xray-panel-unpack.* "$_opkg_tmp/xray-panel-pkgs" "$_opkg_tmp/xray-panel-cache"
    rm -f "$ROOT"/tmp/xray-panel-*

    _s80_note=0
    [ -f "$CONF_DIR/.s80lighttpd-disabled" ] && _s80_note=1
    _pkgs=""
    if [ "$ALL" = 1 ] && [ "$KEEP_PACKAGES" = 0 ] && [ -s "$PKG_LIST" ]; then
        # Только безопасные имена пакетов.
        _pkgs=$(grep -xE '[A-Za-z0-9._+-]+' "$PKG_LIST" | tr '\n' ' ')
    fi

    if [ "$KEEP_CONFIG" = 1 ]; then
        rm -f "$CONF_DIR/.update" "$CONF_DIR/.packages"
        say "  настройки и пароль сохранены в $CONF_DIR" "  settings and password are kept in $CONF_DIR"
    else
        rm -rf "$CONF_DIR"
    fi
    # Вместе с прежней версией (.old) и остатками прерванных обновлений.
    rm -rf "$SHARE_DIR" "$SHARE_DIR.old" "$SHARE_DIR.prev" "$SHARE_DIR.failed" "$SHARE_DIR".new.*
    say "  файлы панели удалены" "  panel files removed"

    if [ "$ALL" = 1 ]; then
        remove_xray
        if [ -n "$_pkgs" ]; then
            say "== Удаляю пакеты, поставленные установщиком панели" "== Removing the packages installed by the panel installer"
            # Сначала модули, потом то, от чего они зависят: обратный порядок.
            _rev=""
            for _p in $_pkgs; do _rev="$_p $_rev"; done
            # shellcheck disable=SC2086
            opkg_remove $_rev
            # Настройки сохранены (--keep-config) — в списке только то, что осталось.
            if [ "$KEEP_CONFIG" = 1 ]; then
                _left=""
                for _p in $_pkgs; do
                    pkg_installed "$_p" && _left="$_left$_p
"
                done
                printf '%s' "$_left" >"$PKG_LIST"
            fi
        fi
    fi

    if [ "$FOR_REINSTALL" = 1 ]; then
        [ -z "$REMOVE_FAILED" ] || say "Не удалось удалить пакеты:$REMOVE_FAILED — причина выше." "Could not remove packages:$REMOVE_FAILED (the reason is above)."
        return 0
    fi
    echo
    if [ "$ALL" = 1 ]; then
        say "Готово: панель и Xray удалены." "Done: the panel and Xray are removed."
    else
        say "Готово: xray-panel удалена. Xray продолжает работать как раньше." "Done: xray-panel is removed. Xray keeps working as before."
    fi
    if [ "$KEPT_INIT" = 1 ]; then
        say "Скрипт запуска $XRAY_INIT создан не панелью, поэтому оставлен." "The startup script $XRAY_INIT was not created by the panel, so it is kept."
        say "  Если он больше не нужен: rm $XRAY_INIT" "  If you no longer need it: rm $XRAY_INIT"
    fi
    if [ "$KEPT_XDIR" = 1 ]; then
        say "В ${XRAY_CONFIG%/*} остались другие файлы — их панель не создавала:" "Other files remain in ${XRAY_CONFIG%/*}; the panel did not create them:"
        for _f in "${XRAY_CONFIG%/*}"/* "${XRAY_CONFIG%/*}"/.[!.]*; do
            [ -e "$_f" ] && echo "  ${_f##*/}"
        done
    fi
    if [ -n "$REMOVE_FAILED" ]; then
        say "Не удалось удалить пакеты:$REMOVE_FAILED — причина выше." "Could not remove packages:$REMOVE_FAILED (the reason is above)."
        say "  Повторить вручную: opkg remove$REMOVE_FAILED" "  To retry manually: opkg remove$REMOVE_FAILED"
    fi
    if [ "$ALL" = 1 ] && [ -f "$ROOT/opt/root/S24xray.backup" ]; then
        say "Копия скрипта запуска осталась: /opt/root/S24xray.backup — удалите, если не нужна." "A backup of the startup script remains: /opt/root/S24xray.backup; delete it if you do not need it."
    fi
    if [ "$_s80_note" = 1 ] && [ -f "$S80" ]; then
        say "Системный автозапуск lighttpd был отключён установщиком. Включить: chmod +x $S80" "The installer disabled the system lighttpd autostart. To enable it: chmod +x $S80"
    fi
    if [ "$ALL" = 0 ] || [ "$KEEP_PACKAGES" = 1 ] || [ -z "$_pkgs" ]; then
        say "Пакеты оставлены. Если они больше не нужны:" "The packages are kept. If you no longer need them:"
        echo "  opkg remove lighttpd-mod-cgi lighttpd-mod-auth lighttpd-mod-authn_file lighttpd-mod-setenv lighttpd lua5.4"
    fi
    if [ "$ALL" = 1 ] && [ -x "$NDMC_BIN" ]; then
        case $PROXY_IFACE in
            '' | *[!A-Za-z0-9_-]*) ;;
            *)
                if "$NDMC_BIN" -c "show interface $PROXY_IFACE" 2>/dev/null | grep -q '^ *id: '; then
                    echo
                    say "ВНИМАНИЕ: в Keenetic осталось подключение $PROXY_IFACE (SOCKS5 127.0.0.1:1080)." "WARNING: the $PROXY_IFACE connection (SOCKS5 127.0.0.1:1080) remains in Keenetic."
                    say "Без Xray оно не работает: если оно стоит первым в «Приоритетах подключений»" "It does not work without Xray: if it is first in “Connection priorities”"
                    say "или назначено политике, у этих устройств пропадёт интернет. Отключите или" "or assigned to a policy, those devices will lose internet access. Disable or"
                    say "удалите его в веб-интерфейсе: «Другие подключения» → «Прокси-подключения»." "delete it in the web interface: “Other connections” → “Proxy connections”."
                fi
                ;;
        esac
    fi
    return 0
}

main "$@"
exit $?
