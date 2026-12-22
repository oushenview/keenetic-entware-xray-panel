#!/bin/sh
# job-update.sh — задачи обновления панели и её пакетов: updates-check, panel-upgrade,
# panel-rollback, pkgs-upgrade. Подключается из job.sh только для них и сам ничего
# не выполняет.
#
# Во время panel-upgrade и panel-rollback каталог панели заменяется вместе с этим
# файлом. Оболочка уже прочитала его целиком, но запускать после замены другие скрипты
# панели по старым путям нельзя: там уже другая версия.
# shellcheck disable=SC1111,SC2034

# Где установлена панель. $1 — шаг, на котором сообщить об ошибке. Кнопками обновляется
# только панель, поставленная install.sh.
up_paths() {
    UP_OPT=${SHARE_DIR%/share/xray-panel}
    UP_ROOT=${UP_OPT%/opt}
    UP_CONF=${XRAY_PANEL_CONF:-/opt/etc/xray-panel/panel.conf}
    UP_CONF_DIR=${UP_CONF%/*}
    UP_S85=$UP_OPT/etc/init.d/S85xray-panel
    UP_PID=$UP_ROOT/var/run/xray-panel-update.pid
    if [ "$SHARE_DIR" = "$UP_ROOT/opt/share/xray-panel" ] && [ -f "$UP_S85" ] && [ -f "$UP_CONF_DIR/lighttpd.conf" ]; then
        return 0
    fi
    xp_finish failed "$1" "Панель поставлена не установщиком (нет $UP_S85) — обновить её отсюда нельзя." \
        "The panel was not installed with the installer ($UP_S85 is missing), so it cannot be updated from here."
    return 1
}

# Отвечает ли панель по сети сейчас. Если нет (необычная настройка), такая проверка не
# годится и после обновления: остаётся проверить её скрипты без сети.
up_baseline() {
    UP_NET=1
    xp_panel_check "$PANEL_HOST" "$PANEL_PORT" "$UP_CONF_DIR/htdigest"
    [ $? != 1 ] || UP_NET=0
}

# Работает ли панель после замены файлов. $1 — какая версия должна ответить. Нечем
# проверить по сети (не работает curl) — проверяются только скрипты.
up_answers() {
    if [ "$UP_NET" = 1 ]; then
        xp_panel_check "$PANEL_HOST" "$PANEL_PORT" "$UP_CONF_DIR/htdigest" "${1:-}"
        case $? in
            0) return 0 ;;
            1) return 1 ;;
        esac
    fi
    xp_panel_cgi "$SHARE_DIR" "$UP_CONF" "$LUA_BIN" "$PANEL_HOST:$PANEL_PORT"
}

# Отметка «файлы меняются» $1 (с содержимым $2) и PID этой задачи: если она прервётся,
# прежние файлы вернёт S85xray-panel start.
up_mark() {
    echo "$$" >"$UP_PID" && printf '%s\n' "${2:-}" >"$1" && sync
}

###########################################################################
# Проверка обновлений
###########################################################################

# Какие пакеты панели можно обновить (после opkg update): PK_NAMES и PK_COUNT, список —
# в файле $1.
pk_plan() {
    "$OPKG_BIN" list-upgradable >"$1.all" 2>/dev/null 9>&-
    "$LUA_BIN" "$XP_SELF_DIR/update.lua" packages "$1.all" </dev/null >"$1" 2>>"$JOB_LOG" 9>&-
    _pk_rc=$?
    rm -f "$1.all"
    PK_NAMES=$(cut -d' ' -f1 "$1" | tr '\n' ' ')
    PK_NAMES=${PK_NAMES% }
    PK_COUNT=$(grep -c . "$1")
    return "$_pk_rc"
}

job_updates_check() {
    xp_steps "panel update compare"
    xp_running panel "Узнаю, не вышла ли новая версия панели…" \
        "Checking whether a new panel version is out…"
    _uc_out=$RUN_DIR/xray-panel-update-out.$JOB_ID
    _uc_status=ok
    xp_update_check "$JOB_ID" "$_uc_out" || _uc_status=failed
    xp_lua_report "$_uc_out"
    _uc_msg=$LR_MSG
    xp_log "$_uc_msg"
    xp_running update "Обновляю списки пакетов (opkg update)…" \
        "Updating the package lists (opkg update)…"
    if ! xp_opkg_update; then
        xp_finish failed update "$_uc_msg Ядро и пакеты: opkg update завершился с ошибкой — проверьте интернет на самом роутере." \
            "$_uc_msg Core and packages: opkg update failed; check the internet connection on the router itself."
        return 1
    fi
    xp_running compare "Сравниваю версии…" \
        "Comparing versions…"
    core_compare
    _uc_msg="$_uc_msg $CC_MSG"
    pk_plan "$_uc_out"
    rm -f "$_uc_out"
    if [ "$PK_COUNT" = 0 ]; then
        xp_tr "Пакеты панели: новых версий нет." "Panel packages: no new versions."
    else
        _uc_names=$(printf '%s' "$PK_NAMES" | sed 's/ /, /g')
        xp_tr "Пакеты панели: можно обновить $PK_COUNT ($_uc_names)." "Panel packages: $PK_COUNT can be upgraded ($_uc_names)."
    fi
    _uc_msg="$_uc_msg $XP_T"
    xp_finish "$_uc_status" compare "$_uc_msg"
    [ "$_uc_status" = ok ]
}

###########################################################################
# Панель
###########################################################################

# Распаковать архив $1 в каталог $2; каталог с установщиком — в PU_SRC. В архиве панели
# только обычные файлы и каталоги внутри одного каталога: ссылки и пути наружу («..»,
# «/…») значат, что это не он. gzip — отдельно: не всякий tar из BusyBox знает -z.
pu_unpack() {
    PU_SRC=""
    mkdir -p "$2/files" || return 1
    gzip -dc "$1" 2>/dev/null | tar -tvf - >"$2/list" 2>/dev/null || return 1
    gzip -dc "$1" 2>/dev/null | tar -tf - >"$2/names" 2>/dev/null || return 1
    ! grep -q '^[^d-]' "$2/list" || return 1
    awk -F/ '$1 == "" { bad = 1 } { for (i = 1; i <= NF; i++) if ($i == "..") bad = 1 } END { exit bad }' \
        "$2/names" || return 1
    gzip -dc "$1" 2>/dev/null | tar -xf - -C "$2/files" 2>/dev/null || return 1
    for _un_f in "$2"/files/*/install.sh; do
        [ -f "$_un_f" ] && [ -f "${_un_f%/*}/VERSION" ] || return 1
        [ -z "$PU_SRC" ] || return 1
        PU_SRC=${_un_f%/*}
    done
    [ -n "$PU_SRC" ]
}

# Архивы и распакованные файлы, в том числе от прерванных задач.
pu_cleanup() {
    rm -rf "$RUN_DIR"/xray-panel-unpack.* "$RUN_DIR"/xray-panel-archive.* "$RUN_DIR"/xray-panel-S85.*
}

# Запустить установщик новой версии. Его строки — в журнал сразу; строка с ошибкой — в
# PU_WHY, код — в PU_RC. Дескриптор 9 с блокировкой он наследует (см. install.sh).
pu_install() {
    {
        if [ -n "$UP_ROOT" ]; then
            XRAY_PANEL_JOB=$JOB_ID "$SH_BIN" "$PU_SRC/install.sh" --yes --root "$UP_ROOT"
        else
            XRAY_PANEL_JOB=$JOB_ID "$SH_BIN" "$PU_SRC/install.sh" --yes
        fi
        echo "$?" >"$_pu_dir/rc"
    } </dev/null 2>&1 | while IFS= read -r _pi_line; do
        [ -n "$_pi_line" ] || continue
        xp_log "$(printf '%s\n' "$_pi_line" | xp_redact)"
        case $_pi_line in
            "ОШИБКА: "* | "ERROR: "*) printf '%s\n' "${_pi_line#*: }" >"$_pu_dir/why" ;; # i18n-ok: метки на обоих языках
        esac
    done
    PU_RC=$(cat "$_pu_dir/rc" 2>/dev/null)
    PU_WHY=$(head -n 1 "$_pu_dir/why" 2>/dev/null)
}

# Новая версия — из UPDATE_URL или из файла: scripts/update.sh --file кладёт архив туда
# же, куда его скачивает update.lua fetch.
job_panel_upgrade() {
    _pu_arc=$RUN_DIR/xray-panel-archive.$JOB_ID
    _pu_dir=$RUN_DIR/xray-panel-unpack.$JOB_ID
    if [ -f "$_pu_arc" ]; then xp_steps "unpack install"; else xp_steps "download unpack install"; fi
    up_paths "${JOB_STEPS%% *}" || return 1
    _pu_old=$(head -n 1 "$SHARE_DIR/VERSION")
    if [ ! -f "$_pu_arc" ]; then
        xp_running download "Скачиваю новую версию панели…" \
            "Downloading the new panel version…"
        _pu_out=$RUN_DIR/xray-panel-update-out.$JOB_ID
        "$LUA_BIN" "$XP_SELF_DIR/update.lua" fetch "$JOB_ID" </dev/null >"$_pu_out" 2>>"$JOB_LOG" 9>&-
        _pu_rc=$?
        xp_lua_report "$_pu_out"
        case $_pu_rc in
            0) xp_log "$LR_MSG" ;;
            3)
                xp_finish ok download "$LR_MSG"
                return 0
                ;;
            *)
                xp_finish failed download "${LR_MSG:-Не удалось скачать новую версию.}" \
                    "${LR_MSG:-Could not download the new version.}"
                return 1
                ;;
        esac
    fi

    xp_running unpack "Распаковываю архив…" \
        "Unpacking the archive…"
    if ! pu_unpack "$_pu_arc" "$_pu_dir"; then
        pu_cleanup
        xp_finish failed unpack "Архив повреждён, или это не архив панели. Ничего не изменено." \
            "The archive is damaged or is not a panel archive. Nothing was changed."
        return 1
    fi
    _pu_new=$(head -n 1 "$PU_SRC/VERSION" | tr -cd '0-9.')

    xp_running install "Проверяю и ставлю версию $_pu_new — панель на несколько секунд перестанет отвечать…" \
        "Checking and installing version $_pu_new; the panel will stop responding for a few seconds…"
    pu_install
    # Установщик не дошёл до конца (не хватило памяти, его остановили) и не вернул
    # прежнюю версию сам.
    case $PU_RC in
        0 | 1 | 3 | 4) ;;
        *)
            xp_tr "установщик прервался" "the installer was interrupted"
            PU_WHY=$XP_T
            PU_RC=1
            if [ -f "$UP_CONF_DIR/.update" ]; then
                PU_RC=4
                xp_run "$SH_BIN" "$UP_S85" restore && PU_RC=3
            fi
            ;;
    esac
    pu_cleanup
    case $PU_RC in
        0)
            if [ "$_pu_new" = "$_pu_old" ]; then
                xp_finish ok install "Готово: версия $_pu_new установлена заново." \
                    "Done: version $_pu_new is installed again."
                return 0
            fi
            xp_finish ok install "Готово: панель обновлена до версии $_pu_new. Прежняя (${_pu_old:-?}) сохранена — к ней можно вернуться." \
                "Done: the panel is updated to version $_pu_new. The previous one (${_pu_old:-?}) is kept, so you can go back to it."
            return 0
            ;;
        1)
            xp_finish failed install "Версия $_pu_new не установлена: ${PU_WHY:-причина — в журнале ниже}. Ничего не изменено, работает прежняя версия." \
                "Version $_pu_new is not installed: ${PU_WHY:-see the log below}. Nothing was changed; the previous version is running."
            return 1
            ;;
    esac
    XP_FAILED_STEP=install
    xp_steps_add rollback
    if [ "$PU_RC" = 3 ]; then
        xp_finish rolled_back rollback "Версия $_pu_new не заработала: ${PU_WHY:-причина — в журнале ниже}. Возвращена прежняя (${_pu_old:-?}) — всё работает как раньше." \
            "Version $_pu_new did not work: ${PU_WHY:-see the log below}. The previous one (${_pu_old:-?}) is restored; everything works as before."
    else
        xp_finish critical rollback "Версия $_pu_new не заработала, и вернуть прежнюю не получилось. Поставьте панель заново по SSH (install.sh)." \
            "Version $_pu_new did not work, and the previous one could not be restored. Install the panel again over SSH (install.sh)."
    fi
    return 1
}

# Поменять местами нынешнюю и прежнюю версии (как «Вернуть ядро»): к нынешней потом
# тоже можно вернуться.
job_panel_rollback() {
    xp_steps "check swap verify"
    up_paths check || return 1
    _pr_old=$(head -n 1 "$SHARE_DIR.old/VERSION" 2>/dev/null | tr -cd '0-9.')
    _pr_cur=$(head -n 1 "$SHARE_DIR/VERSION" 2>/dev/null)
    if [ -z "$_pr_old" ] || [ ! -f "$SHARE_DIR.old/.saved/S85xray-panel" ]; then
        xp_finish failed check "Прежней версии панели на роутере нет." \
            "There is no previous panel version on the router."
        return 1
    fi
    xp_running check "Проверяю прежнюю версию ($_pr_old)…" \
        "Checking the previous version ($_pr_old)…"
    if ! xp_panel_cgi "$SHARE_DIR.old" "$UP_CONF" "$LUA_BIN" "$PANEL_HOST:$PANEL_PORT"; then
        xp_log "$XP_PANEL_ERR"
        xp_finish failed check "Прежняя версия не запускается — оставлена нынешняя." \
            "The previous version does not start; the current one is kept."
        return 1
    fi
    up_baseline

    xp_running swap "Возвращаю версию $_pr_old — панель на несколько секунд перестанет отвечать…" \
        "Switching back to version $_pr_old; the panel will stop responding for a few seconds…"
    # Адрес и порт могли с тех пор смениться.
    _pr_httpd=$SHARE_DIR.old/.saved/lighttpd.conf
    sed -e "s|^server\.bind = .*|server.bind = \"$PANEL_HOST\"|" -e "s|^server\.port = .*|server.port = $PANEL_PORT|" \
        "$_pr_httpd" >"$_pr_httpd.new" && mv -f "$_pr_httpd.new" "$_pr_httpd"
    rm -rf "$SHARE_DIR/.saved"
    if ! mkdir "$SHARE_DIR/.saved" || ! cp -p "$UP_CONF_DIR/lighttpd.conf" "$UP_S85" "$SHARE_DIR/.saved/" ||
        ! up_mark "$UP_CONF_DIR/.update"; then
        rm -f "$UP_CONF_DIR/.update" "$UP_PID"
        xp_finish failed swap "Не удалось подготовить замену — ничего не изменено." \
            "Could not prepare the replacement; nothing was changed."
        return 1
    fi
    xp_run "$SH_BIN" "$UP_S85" swap
    xp_running verify "Проверяю, что панель отвечает…" \
        "Checking that the panel responds…"
    if up_answers "$_pr_old"; then
        if [ -f "$SHARE_DIR/bin/job-update.sh" ]; then
            xp_finish ok verify "Готово: работает версия $_pr_old. Версия ${_pr_cur:-?} сохранена — к ней можно вернуться." \
                "Done: version $_pr_old is running. Version ${_pr_cur:-?} is kept, so you can go back to it."
        else
            # До 1.5.0 кнопок обновления не было (см. previous в lib/update.lua).
            xp_finish ok verify "Готово: работает версия $_pr_old. В ней ещё нет обновления кнопкой — перейти обратно на ${_pr_cur:-?} можно по SSH: sh $SHARE_DIR.old/.saved/S85xray-panel swap" \
                "Done: version $_pr_old is running. It cannot be updated with a button yet; to switch back to ${_pr_cur:-?}, run over SSH: sh $SHARE_DIR.old/.saved/S85xray-panel swap"
        fi
        return 0
    fi
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Версия $_pr_old не отвечает — возвращаю $_pr_cur…" \
        "Version $_pr_old does not respond, restoring $_pr_cur…"
    if [ -f "$SHARE_DIR.old/.saved/S85xray-panel" ]; then
        xp_run "$SH_BIN" "$SHARE_DIR.old/.saved/S85xray-panel" swap
    fi
    if up_answers "$_pr_cur"; then
        xp_finish rolled_back rollback "Версия $_pr_old не заработала, поэтому оставлена $_pr_cur." \
            "Version $_pr_old did not work, so $_pr_cur is kept."
    else
        xp_finish critical rollback "Панель не отвечает ни с одной из версий. Поставьте её заново по SSH (install.sh)." \
            "The panel does not respond with either version. Install it again over SSH (install.sh)."
    fi
    return 1
}

###########################################################################
# Пакеты
###########################################################################

# Сколько места нужно, МБ: копия, архивы и новые файлы вместе — до 30 (больше всего
# занимает libopenssl).
PK_FREE_MB=48

# Запускается ли curl так, как его запускает KeeneticOS при загрузке роутера.
pk_curl_starts() {
    LD_BIND_NOW=1 "$CURL_BIN" --version >/dev/null 2>>"$JOB_LOG" 9>&-
}

# Запускаются ли обновлённые программы и отвечает ли с ними панель. Причина — в PK_WHY.
# PK_CURL=0 — curl не работал и до обновления: на пакеты не пенять.
pk_works() {
    PK_WHY=""
    if [ "$("$LUA_BIN" -e 'io.write("ok")' 2>>"$JOB_LOG")" != ok ]; then
        PK_WHY=lua5.4
    elif ! "$FLOCK_BIN" -n "$RUN_DIR/xray-panel-flock.$$" true 2>>"$JOB_LOG"; then
        PK_WHY=flock
    elif [ "$PK_CURL" = 1 ] && ! pk_curl_starts; then
        PK_WHY=curl
    fi
    rm -f "$RUN_DIR/xray-panel-flock.$$"
    if [ -n "$PK_WHY" ]; then
        xp_tr "не запускается $PK_WHY" "$PK_WHY does not start"
        PK_WHY=$XP_T
        return 1
    fi
    if ! xp_run "$SH_BIN" "$UP_S85" restart || ! up_answers; then
        xp_tr "с новыми пакетами панель не отвечает" "the panel does not respond with the new packages"
        PK_WHY=$XP_T
        return 1
    fi
    return 0
}

# Вернуть прежние пакеты. $1 — почему.
pk_rollback() {
    _pb_why=$1
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Возвращаю прежние пакеты: $_pb_why…" \
        "Restoring the previous packages: $_pb_why…"
    _pb_rc=0
    xp_run "$SH_BIN" "$XP_SELF_DIR/pkgs.sh" restore "$_pk_mark" || _pb_rc=1
    rm -f "$UP_PID"
    rm -rf "$_pk_cache"
    if [ "$_pb_rc" = 0 ] && pk_works; then
        xp_finish rolled_back rollback "Обновить пакеты не удалось ($_pb_why). Возвращены прежние — панель работает." \
            "The packages could not be upgraded ($_pb_why). The previous ones are restored and the panel is running."
        return 1
    fi
    xp_finish critical rollback "Обновить пакеты не удалось ($_pb_why), и панель не заработала с прежними. Запустите по SSH install.sh ещё раз." \
        "The packages could not be upgraded ($_pb_why), and the panel does not work with the previous ones. Run install.sh again over SSH."
    return 1
}

job_pkgs_upgrade() {
    xp_steps "prepare download install check"
    up_paths prepare || return 1
    xp_running prepare "Проверяю, что можно обновить (opkg update)…" \
        "Checking what can be upgraded (opkg update)…"
    if ! xp_opkg_update; then
        xp_finish failed prepare "opkg update завершился с ошибкой. Проверьте интернет на самом роутере." \
            "opkg update failed. Check the internet connection on the router itself."
        return 1
    fi
    _pk_list=$RUN_DIR/xray-panel-update-out.$JOB_ID
    pk_plan "$_pk_list"
    if [ "$PK_COUNT" = 0 ]; then
        rm -f "$_pk_list"
        xp_finish ok prepare "Пакеты панели уже последних версий — обновлять нечего." \
            "The panel packages are already the latest versions; there is nothing to upgrade."
        return 0
    fi
    while read -r _pk_n _pk_o _pk_v; do xp_log "$_pk_n: $_pk_o → $_pk_v"; done <"$_pk_list"
    rm -f "$_pk_list"
    _pk_mark=$UP_CONF_DIR/.packages
    _pk_copy=$OPKG_TMP_DIR/xray-panel-pkgs
    _pk_cache=$OPKG_TMP_DIR/xray-panel-cache
    _pk_free=$(xp_free_kb "${OPKG_STATUS%/*}")
    case $_pk_free in '' | *[!0-9]*) _pk_free=0 ;; esac
    if [ "$_pk_free" -lt "$((PK_FREE_MB * 1024))" ]; then
        xp_finish failed prepare "Недостаточно места на накопителе: свободно $((_pk_free / 1024)) МБ, нужно $PK_FREE_MB МБ." \
            "Not enough space on the drive: $((_pk_free / 1024)) MB free, $PK_FREE_MB MB needed."
        return 1
    fi
    up_baseline
    PK_CURL=0
    ! pk_curl_starts || PK_CURL=1

    # Сначала скачать всё: пропавший интернет не оставит половину пакетов новыми.
    xp_running download "Скачиваю пакеты ($PK_COUNT)…" \
        "Downloading the packages ($PK_COUNT)…"
    rm -rf "$_pk_cache"
    # Список пакетов — имена из базы opkg (их проверил update.lua).
    # shellcheck disable=SC2086
    if ! mkdir -p "$_pk_cache" ||
        ! xp_run xp_opkg --tmp-dir "$OPKG_TMP_DIR" --cache "$_pk_cache" --download-only upgrade $PK_NAMES; then
        rm -rf "$_pk_cache"
        xp_finish failed download "Не удалось скачать пакеты — ничего не изменено. Причина — в журнале ниже." \
            "Could not download the packages; nothing was changed. The reason is in the log below."
        return 1
    fi

    xp_running install "Сохраняю прежние пакеты и ставлю новые…" \
        "Saving the previous packages and installing the new ones…"
    # shellcheck disable=SC2086
    if ! xp_run "$SH_BIN" "$XP_SELF_DIR/pkgs.sh" save "$_pk_copy" $PK_NAMES || ! up_mark "$_pk_mark" "$_pk_copy"; then
        rm -f "$_pk_mark" "$UP_PID"
        rm -rf "$_pk_cache" "$_pk_copy"
        xp_finish failed install "Не удалось сохранить копию пакетов — ничего не изменено." \
            "Could not save a copy of the packages; nothing was changed."
        return 1
    fi
    # shellcheck disable=SC2086
    if ! xp_run xp_opkg --tmp-dir "$OPKG_TMP_DIR" --cache "$_pk_cache" upgrade $PK_NAMES; then
        xp_tr "opkg не смог их установить" "opkg could not install them"
        pk_rollback "$XP_T"
        return 1
    fi

    xp_running check "Проверяю программы и перезапускаю панель…" \
        "Checking the programs and restarting the panel…"
    if ! pk_works; then
        pk_rollback "$PK_WHY"
        return 1
    fi
    "$SH_BIN" "$XP_SELF_DIR/pkgs.sh" keep "$_pk_mark" </dev/null >"$_pk_list" 2>&1 9>&-
    if [ $? = 2 ]; then
        xp_redact <"$_pk_list" >>"$JOB_LOG"
        xp_tr "новые библиотеки не подходят другой программе: $(tail -n 1 "$_pk_list")" \
            "the new libraries do not suit another program: $(tail -n 1 "$_pk_list")"
        rm -f "$_pk_list"
        pk_rollback "$XP_T"
        return 1
    fi
    rm -f "$UP_PID"
    rm -rf "$_pk_cache"
    _pk_done=$PK_COUNT
    pk_plan "$_pk_list"
    rm -f "$_pk_list"
    xp_finish ok check "Готово: обновлено пакетов — $_pk_done, панель с ними работает." \
        "Done: $_pk_done packages upgraded, and the panel works with them."
    return 0
}
