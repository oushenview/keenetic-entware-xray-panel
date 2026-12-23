#!/bin/sh
# job.sh — фоновые задачи панели (строгий POSIX sh / BusyBox ash).
#
# Запускается только из api.lua с фиксированными аргументами:
#     job.sh <тип> <id>        — запустить фоновую задачу (состояние —
#                                 в /tmp/xray-panel-job.json);
#     job.sh test-sync <id>    — синхронная проверка /tmp/xray-panel-test.<id>.json;
#     job.sh watchdog <id>     — перезапуск упавшего Xray (вызывает сторож
#                                 log-guard.sh, а не api.lua);
#     job.sh failback <id>     — вернуться с запасного сервера на выбранный (сторож)
#     job.sh failover <id>     — поиск работающего сервера в подписке (тоже
#                                 от сторожа). Задачу sub-update запускают и
#                                 api.lua, и сторож (автообновление).
# Задачи обновления панели и пакетов — в job-update.sh; их запускает и
# scripts/update.sh (обновление по SSH).
# <id> формирует api.lua (только [a-z0-9-]). Пользовательские данные сюда
# не передаются: кандидат конфига лежит в /tmp/xray-panel-candidate.<id>.json
# (права 600), свой файл у каждого запроса.
#
# Запуск фоновой задачи синхронный: этот процесс берёт блокировку, записывает
# состояние «в очереди», передаёт дескриптор 9 (вместе с блокировкой) фоновому
# воркеру (`job.sh <тип> <id> worker`) и только потом завершается. Поэтому
# ответ API «задача запущена» означает, что она уже владеет блокировкой.
#
# Коды выхода: 0 — успех (для фоновой задачи — запущена), 1 — ошибка/откат
# (подробности в состоянии задачи), 2 — нет входного файла, 64 — неверные
# аргументы, 70 — не открыть файл блокировки, 75 — идёт другая операция.
#
# Сообщения — на двух языках (xp_log "по-русски" "in English", см. xp_tr
# в common.sh); в английских — типографские кавычки “…”.
# shellcheck disable=SC1111

# «sh job.sh» из каталога скрипта: в $0 нет «/».
case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || XP_SELF_DIR=. ;;
    *) XP_SELF_DIR=$(pwd) ;;
esac
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

JOB_KIND=${1:-}
JOB_ID=${2:-}
XP_ROLE=${3:-launch}
# Сколько ждать блокировку: проверка занятости в api.lua (`flock -s`) держит
# её считанные миллисекунды, сдаваться из-за этого нельзя.
XP_LOCK_WAIT=3

case $JOB_KIND in
    apply | rollback-config | restart | watchdog | core-check | core-upgrade | core-rollback | core-delete-backup | core-install | test-sync) ;;
    sub-set | sub-update | sub-delete | failover | failback) ;;
    updates-check | panel-upgrade | panel-rollback | pkgs-upgrade)
        # shellcheck source-path=SCRIPTDIR
        # shellcheck source=job-update.sh
        . "$XP_SELF_DIR/job-update.sh"
        ;;
    *)
        echo "job.sh: $(xp_t "неизвестная задача" "unknown task"): $JOB_KIND" >&2
        exit 64
        ;;
esac

case $JOB_ID in
    '' | *[!a-z0-9-]*)
        echo "job.sh: $(xp_t "некорректный идентификатор задачи" "invalid task id")" >&2
        exit 64
        ;;
esac
case $XP_ROLE in
    launch) ;;
    worker) [ "$JOB_KIND" != test-sync ] || exit 64 ;;
    *)
        echo "job.sh: $(xp_t "неизвестный режим" "unknown mode"): $XP_ROLE" >&2
        exit 64
        ;;
esac
CANDIDATE=$RUN_DIR/xray-panel-candidate.$JOB_ID.json
TEST_FILE=$RUN_DIR/xray-panel-test.$JOB_ID.json

# Одна операция за раз: исключительная блокировка flock на дескрипторе 9.
if [ "$XP_ROLE" = worker ]; then
    # Дескриптор 9 с уже взятой блокировкой унаследован от запускающего
    # процесса; повторный flock на нём лишь подтверждает владение.
    "$FLOCK_BIN" -n 9 2>/dev/null || exit 75
else
    if ! exec 9>"$LOCK_FILE"; then
        echo "job.sh: $(xp_t "не удалось открыть" "cannot open") $LOCK_FILE" >&2
        exit 70
    fi
    "$FLOCK_BIN" -w "$XP_LOCK_WAIT" 9
    case $? in
        0) ;;
        1)
            [ "$JOB_KIND" = test-sync ] && xp_t "Сейчас выполняется другая операция — дождитесь её завершения." \
                "Another operation is in progress: wait for it to finish." && echo
            exit 75
            ;;
        *)
            echo "job.sh: $(xp_t "не запускается" "does not start") $FLOCK_BIN" >&2
            exit 70
            ;;
    esac
fi

###########################################################################
# Проверка конфига без изменений системы
###########################################################################

job_test_sync() {
    if [ ! -s "$TEST_FILE" ]; then
        xp_t "Нет файла для проверки" "No file to check"
        echo
        return 2
    fi
    _out=$RUN_DIR/xray-panel-test.out.$$
    env "GOMEMLIMIT=$XRAY_GOMEMLIMIT" "GOGC=$XRAY_GOGC" "$XRAY_BIN" run -test -c "$TEST_FILE" >"$_out" 2>&1 9>&-
    _rc=$?
    xp_redact <"$_out"
    # Применение перевело бы прежнюю запись конфига в новую (xp_xray_test_migrate):
    # проверка должна ответить то же самое.
    if [ "$_rc" = 23 ] &&
        "$LUA_BIN" "$XP_SELF_DIR/migrate-config.lua" "$TEST_FILE" "$TEST_FILE" </dev/null >/dev/null 2>&1 9>&-; then
        env "GOMEMLIMIT=$XRAY_GOMEMLIMIT" "GOGC=$XRAY_GOGC" "$XRAY_BIN" run -test -c "$TEST_FILE" >"$_out" 2>&1 9>&-
        _rc=$?
        if [ "$_rc" = 0 ]; then
            echo
            xp_t "Это ядро не понимает прежнюю запись сервера (settings.vnext). При применении панель сама переведёт конфиг в новую — с ней проверка пройдена:" \
                "This core does not understand the old way the server is written (settings.vnext). When applying, the panel converts the config to the new form itself; with it the check passes:"
            echo
            xp_redact <"$_out"
        fi
    fi
    rm -f "$_out" "$TEST_FILE"
    [ "$_rc" -eq 0 ] && return 0
    return 1
}

###########################################################################
# Конфиг
###########################################################################

# Вернуть резервную копию после неудачного применения.
apply_rollback() {
    _had_config=$1
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Новый конфиг не заработал — возвращаю предыдущий…" \
        "The new config did not work, restoring the previous one…"
    if [ "$_had_config" != 1 ] || [ ! -f "$XRAY_CONFIG.bak" ]; then
        mv -f "$XRAY_CONFIG" "$XRAY_CONFIG.failed" 2>/dev/null
        xp_service stop
        xp_finish failed rollback "Xray не запустился с новым конфигом, а предыдущего конфига не было. Новый конфиг отложен в config.json.failed." \
            "Xray did not start with the new config, and there was no previous config. The new config is set aside as config.json.failed."
        return 1
    fi
    if ! xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
        xp_finish critical rollback "Не удалось вернуть предыдущий конфиг из config.json.bak. Нужна ручная проверка." \
            "Could not restore the previous config from config.json.bak. A manual check is needed."
        return 1
    fi
    xp_service restart
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish rolled_back rollback "Новый конфиг не заработал (Xray не запустился или не открыл порт), поэтому автоматически возвращён предыдущий. Туннель работает как раньше." \
            "The new config did not work (Xray did not start or did not open the port), so the previous one was restored automatically. The tunnel works as before."
        return 1
    fi
    xp_finish critical rollback "Откат не помог: Xray не запускается и с предыдущим конфигом. Посмотрите журнал ниже и проверьте ядро на вкладке «Обновления»." \
        "The rollback did not help: Xray does not start with the previous config either. See the log below and check the core on the “Updates” tab."
    return 1
}

# Конфиг выбрал сам пользователь: возвращаться с запасного сервера больше некуда.
forget_main() {
    rm -f "$SUB_MAIN" "$RETURN_STATE"
}

job_apply() {
    xp_steps "test backup replace restart verify"
    xp_running test "Проверяю новый конфиг (xray run -test)…" \
        "Checking the new config (xray run -test)…"
    if [ ! -s "$CANDIDATE" ]; then
        xp_finish failed test "Не найден подготовленный конфиг. Повторите применение." \
            "The prepared config was not found. Apply it again."
        return 1
    fi
    chmod 600 "$CANDIDATE"
    if ! xp_xray_test_migrate "$CANDIDATE"; then
        rm -f "$CANDIDATE"
        xp_finish failed test "Xray отклонил новый конфиг — рабочий конфиг не тронут. Причина — в журнале ниже." \
            "Xray rejected the new config; the working config is untouched. The reason is in the log below."
        return 1
    fi

    xp_running backup "Сохраняю резервную копию текущего конфига…" \
        "Saving a backup of the current config…"
    _had=0
    if [ -f "$XRAY_CONFIG" ]; then
        _had=1
        if ! xp_copy_secure "$XRAY_CONFIG" "$XRAY_CONFIG.bak"; then
            rm -f "$CANDIDATE"
            xp_finish failed backup "Не удалось сохранить резервную копию — ничего не изменено." \
                "Could not save the backup; nothing was changed."
            return 1
        fi
    fi

    xp_running replace "Записываю новый конфиг…" \
        "Writing the new config…"
    if ! xp_install_config "$CANDIDATE" "$XRAY_CONFIG"; then
        rm -f "$CANDIDATE"
        xp_finish failed replace "Не удалось записать конфиг — ничего не изменено." \
            "Could not write the config; nothing was changed."
        return 1
    fi
    rm -f "$CANDIDATE"

    xp_running restart "Перезапускаю Xray…" \
        "Restarting Xray…"
    xp_service restart

    xp_running verify "Проверяю, что Xray запустился и слушает $SOCKS_HOST:$SOCKS_PORT…" \
        "Checking that Xray has started and listens on $SOCKS_HOST:$SOCKS_PORT…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        forget_main
        xp_finish ok verify "Готово: новый конфиг применён, Xray работает." \
            "Done: the new config is applied and Xray is running."
        return 0
    fi
    apply_rollback "$_had"
}

job_rollback_config() {
    xp_steps "test swap restart verify"
    if [ ! -f "$XRAY_CONFIG.bak" ]; then
        xp_finish failed test "Резервной копии конфига нет." \
            "There is no config backup."
        return 1
    fi
    xp_running test "Проверяю резервную копию конфига (xray run -test)…" \
        "Checking the config backup (xray run -test)…"
    if ! xp_xray_test_migrate "$XRAY_CONFIG.bak"; then
        xp_finish failed test "Резервная копия не проходит проверку Xray — текущий конфиг не тронут." \
            "The backup does not pass the Xray check; the current config is untouched."
        return 1
    fi

    xp_running swap "Меняю местами текущий и предыдущий конфиг…" \
        "Swapping the current and the previous config…"
    _prev=$RUN_DIR/xray-panel-prev.json
    _had=0
    if [ -f "$XRAY_CONFIG" ]; then
        _had=1
        if ! cp "$XRAY_CONFIG" "$_prev"; then
            xp_finish failed swap "Не удалось сохранить текущий конфиг — ничего не изменено." \
                "Could not save the current config; nothing was changed."
            return 1
        fi
        chmod 600 "$_prev"
    fi
    if ! xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
        rm -f "$_prev"
        xp_finish failed swap "Не удалось записать конфиг — ничего не изменено." \
            "Could not write the config; nothing was changed."
        return 1
    fi

    xp_running restart "Перезапускаю Xray…" \
        "Restarting Xray…"
    xp_service restart
    xp_running verify "Проверяю работу Xray…" \
        "Checking that Xray works…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        if [ "$_had" = 1 ]; then
            xp_copy_secure "$_prev" "$XRAY_CONFIG.bak"
        fi
        rm -f "$_prev"
        forget_main
        xp_finish ok verify "Предыдущий конфиг возвращён и работает. Тот, что был до него, сохранён как резервная копия — можно переключиться обратно." \
            "The previous config is restored and works. The one before it is saved as the backup, so you can switch back."
        return 0
    fi

    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Предыдущий конфиг не заработал — возвращаю текущий…" \
        "The previous config did not work, restoring the current one…"
    if [ "$_had" = 1 ] && xp_install_config "$_prev" "$XRAY_CONFIG"; then
        rm -f "$_prev"
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            xp_finish rolled_back rollback "Предыдущий конфиг не заработал, поэтому оставлен текущий. Туннель работает как раньше." \
                "The previous config did not work, so the current one is kept. The tunnel works as before."
            return 1
        fi
    fi
    rm -f "$_prev"
    xp_finish critical rollback "Xray не запускается ни с одним из конфигов. Посмотрите журнал ниже." \
        "Xray does not start with either config. See the log below."
    return 1
}

job_restart() {
    xp_steps "restart verify"
    xp_running restart "Перезапускаю Xray…" \
        "Restarting Xray…"
    xp_service restart
    xp_running verify "Проверяю работу Xray…" \
        "Checking that Xray works…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish ok verify "Xray перезапущен и работает." \
            "Xray has been restarted and is running."
        return 0
    fi
    # Ядро могли обновить командой opkg, а новое не понимает прежнюю запись конфига.
    if xp_xray_test_migrate "$XRAY_CONFIG" && [ "$XP_MIGRATED" = 1 ]; then
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            xp_finish ok verify "Xray перезапущен и работает. Новое ядро не понимало прежнюю запись конфига — config.json переведён в новую, сервер и настройки те же." \
                "Xray has been restarted and is running. The new core did not understand the old form of the config, so config.json was converted to the new one; the server and settings are the same."
            return 0
        fi
    fi
    xp_finish failed verify "Xray не запустился после перезапуска. Посмотрите журнал ниже и раздел «Журнал Xray»." \
        "Xray did not start after the restart. See the log below and the “Xray log” section."
    return 1
}

# Ядро не запускается два раза подряд: при нехватке памяти целое ядро тоже может
# упасть при запуске, но это проходит.
wd_core_broken() {
    xp_core_runs "$XRAY_BIN" && return 1
    sleep 3
    ! xp_core_runs "$XRAY_BIN"
}

# Xray не запускается и после перезапуска. Питание могло пропасть во время
# записи файла или обновления ядра: если испорчены ядро или config.json, а
# резервная копия исправна, — вернуть её. Прежний файл не удаляется. Что сделано —
# в WR_DONE; код 1 — возвращать нечего (дело не в файлах или исправной копии нет).
# Конфиг в прежней записи, которую новое ядро не понимает, — переводится в новую.
WR_DONE=""
wd_repair() {
    _wr_what=""
    xp_log "Проверяю, не испорчены ли ядро и конфиг…" "Checking whether the core or the config is damaged…"
    if wd_core_broken; then
        if [ ! -f "$XRAY_BIN.bak" ] || ! xp_core_runs "$XRAY_BIN.bak"; then
            xp_log "Ядро Xray не запускается, а рабочей резервной копии нет. Переустановите его по SSH: opkg update && opkg install --force-reinstall xray-core" \
                "The Xray core does not start and there is no working backup. Reinstall it over SSH: opkg update && opkg install --force-reinstall xray-core"
            return 1
        fi
        # Поменять местами. Жёсткая ссылка — чтобы ядро всё время было на месте.
        ln -f "$XRAY_BIN" "$XRAY_BIN.prev" 2>>"$JOB_LOG"
        if ! mv -f "$XRAY_BIN.bak" "$XRAY_BIN" 2>>"$JOB_LOG"; then
            rm -f "$XRAY_BIN.prev"
            return 1
        fi
        [ ! -f "$XRAY_BIN.prev" ] || mv -f "$XRAY_BIN.prev" "$XRAY_BIN.bak"
        xp_forget_versions
        _wr_what=core
        xp_tr "ядро Xray не запускалось — возвращена предыдущая версия (xray.bak)" \
            "the Xray core did not start, the previous version (xray.bak) is restored"
        WR_DONE=$XP_T
    fi
    _wr_rc=0
    xp_xray_test_migrate "$XRAY_CONFIG" || _wr_rc=$?
    if [ "$XP_MIGRATED" = 1 ]; then
        # Файл не испорчен: ядро обновили командой opkg, а оно не понимает прежнюю запись.
        xp_tr "новое ядро не понимало прежнюю запись конфига — config.json переведён в новую, сервер и настройки те же" \
            "the new core did not understand the old form of the config; config.json is converted to the new one, the server and settings are the same"
        WR_DONE=$WR_DONE${WR_DONE:+; }$XP_T
    fi
    # 23 — Xray не принял сам файл. Другие коды (не хватило памяти, упал) —
    # не повод его менять.
    if [ "$_wr_rc" = 23 ] && [ -f "$XRAY_CONFIG.bak" ] && xp_xray_test_migrate "$XRAY_CONFIG.bak"; then
        # Испорченный файл не выбрасывать: в нём могли быть ручные правки.
        xp_copy_secure "$XRAY_CONFIG" "$XRAY_CONFIG.failed"
        if xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
            _wr_what=$_wr_what${_wr_what:+ }config
            xp_tr "config.json был испорчен — возвращён предыдущий конфиг (испорченный сохранён как config.json.failed)" \
                "config.json was damaged, the previous config is restored (the damaged one is kept as config.json.failed)"
            WR_DONE=$WR_DONE${WR_DONE:+; }$XP_T
        fi
    fi
    [ -n "$WR_DONE" ] || return 1
    # Для предупреждения на вкладке «Статус» — только о файлах из резервной копии.
    [ -z "$_wr_what" ] || printf 'what=%s\nuptime=%s\n' "$_wr_what" "$(xp_uptime)" >"$REPAIR_STATE"
    xp_guard_event "$WR_DONE"
    return 0
}

# Запуск от сторожа (log-guard.sh): Xray упал, не слушает порт или не запустился
# при включении роутера.
job_watchdog() {
    xp_steps "restart verify"
    xp_running restart "Сторож: Xray не работал — перезапускаю…" \
        "Watchdog: Xray was not running, restarting it…"
    xp_service restart
    xp_running verify "Проверяю работу Xray…" \
        "Checking that Xray works…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        rm -f "$WATCHDOG_FAILED"
        xp_finish ok verify "Сторож перезапустил Xray — он снова работает." \
            "The watchdog restarted Xray and it works again."
        return 0
    fi
    # S24xray после неудачного запуска убирает PID-файл, как и команда stop:
    # по этой отметке сторож их различает и попробует ещё раз.
    : >"$WATCHDOG_FAILED"
    XP_FAILED_STEP=$XP_CUR_STEP
    if wd_repair; then
        xp_steps_add rollback
        xp_running rollback "Запускаю Xray ещё раз…" \
            "Starting Xray again…"
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            rm -f "$WATCHDOG_FAILED"
            xp_finish rolled_back rollback "Xray не запускался: $WR_DONE. Теперь Xray работает." \
                "Xray did not start: $WR_DONE. Now Xray is running."
            return 1
        fi
        xp_finish failed rollback "Xray не запускался: $WR_DONE, но он всё равно не заработал. Причина — в журнале ниже и в разделе «Журнал Xray»." \
            "Xray did not start: $WR_DONE, but it still does not work. The reason is in the log below and in the “Xray log” section."
        return 1
    fi
    xp_finish failed verify "Сторож перезапустил Xray, но он не заработал. Причина — в журнале ниже и в разделе «Журнал Xray»." \
        "The watchdog restarted Xray, but it did not start working. The reason is in the log below and in the “Xray log” section."
    return 1
}

###########################################################################
# Подписка (данные разбирает и хранит bin/sub.lua — lib/sub.lua)
###########################################################################

# Вывод команды Lua из файла $1: строки журнала — в журнал (с отметкой времени, как
# остальные), последняя — итог — в LR_MSG.
xp_lua_report() {
    sed '$d' "$1" | xp_redact | while IFS= read -r _lr_line; do xp_log "$_lr_line"; done
    LR_MSG=$(tail -n 1 "$1" | xp_redact)
    rm -f "$1"
}

# Скачать подписку и сохранить список серверов. $1: stored — по сохранённому
# адресу, staged — по новому адресу из файла задачи ($CANDIDATE, его пишет
# api.lua). Строки вывода sub.lua — в журнал, последняя — итог.
job_sub_update() {
    xp_steps "download save"
    xp_running download "Скачиваю подписку…" \
        "Downloading the subscription…"
    _su_out=$RUN_DIR/xray-panel-sub-out.$JOB_ID
    "$LUA_BIN" "$XP_SELF_DIR/sub.lua" update "$JOB_ID" "$1" </dev/null >"$_su_out" 2>&1 9>&-
    _su_rc=$?
    rm -f "$CANDIDATE"
    xp_lua_report "$_su_out"
    _su_msg=$LR_MSG
    if [ "$_su_rc" -eq 0 ]; then
        xp_running save "Список серверов сохранён" \
            "Server list saved"
        chmod 600 "$SUB_FILE" 2>/dev/null
        xp_fsync "$SUB_FILE"
        xp_finish ok save "$_su_msg"
        return 0
    fi
    xp_finish failed download "${_su_msg:-Не удалось обновить подписку.}" \
        "${_su_msg:-Could not update the subscription.}"
    return 1
}

job_sub_delete() {
    xp_steps "delete"
    xp_running delete "Удаляю подписку…" \
        "Deleting the subscription…"
    rm -f "$SUB_FILE" "$SUB_STATE"
    # Своим серверам пользователя нужны и выбор, и запись о текущем сервере.
    [ -f "$OWN_FILE" ] || rm -f "$SUB_PREFS" "$SUB_ACTIVE" "$FAILOVER_STATE"
    # Выбранного сервера больше нет — если только он не свой.
    case $(xp_kv_get "$SUB_MAIN" key) in own-*) ;; *) forget_main ;; esac
    if [ -f "$SUB_FILE" ]; then
        xp_finish failed delete "Не удалось удалить файл подписки $SUB_FILE." \
            "Could not delete the subscription file $SUB_FILE."
        return 1
    fi
    xp_finish ok delete "Подписка удалена. Текущий сервер продолжает работать." \
        "The subscription is deleted. The current server keeps working."
}

# --- Автопереключение: поиск рабочего сервера ----------------------------------
#
# Сайты через текущий сервер не открываются (так решил сторож). Серверы проверяются, не
# трогая рабочий Xray (lib/scout.lua, bin/scout.lua): сначала — какие адреса вообще
# отвечают, затем группами — через временный Xray. Рабочий переключается один раз, на
# уже проверенный сервер. Временный не запустился (мало памяти, ядро не приняло конфиг) —
# серверы одной группы пробует по очереди сам рабочий Xray.

# Групп серверов за один поиск (в группе — до 8) и как часто можно обновлять подписку.
FO_GROUPS=3
FO_REFRESH=1800

fo_cleanup() {
    xp_scout_stop
    rm -f "$RUN_DIR/xray-panel-candidate.$JOB_ID-"*.json "$RUN_DIR/xray-panel-scout.$JOB_ID".*
}

# Команда bin/scout.lua: вывод — в файл $FO_OUT.
fo_lua() {
    "$LUA_BIN" "$XP_SELF_DIR/scout.lua" "$@" </dev/null >"$FO_OUT" 2>>"$JOB_LOG" 9>&-
}

# Событие о неудаче — только после первой попытки ($FO_TRY — какая она по счёту): дальше
# они повторяются, пока ничего не изменится, и вытеснили бы из журнала всё остальное.
fo_event_once() {
    case $FO_TRY in '' | *[!0-9]*) FO_TRY=1 ;; esac
    [ "$FO_TRY" -gt 1 ] || xp_guard_event "$1" "$2"
}

# Проверить группу через временный Xray (порт — $1). 0 — есть рабочие серверы (список —
# в $FO_OUT), 1 — нет (в $FO_OUT — строка для журнала), 2 — временный Xray не запустился.
fo_scout() {
    if ! xp_scout_memory; then
        xp_log "Для временного Xray мало свободной памяти" "Not enough free memory for a temporary Xray"
        return 2
    fi
    _fc_log=$RUN_DIR/xray-panel-scout.$JOB_ID.log
    if ! xp_scout_start "$RUN_DIR/xray-panel-scout.$JOB_ID.json" "$_fc_log" "$1"; then
        xp_scout_stop
        xp_log "Временный Xray не запустился:" "The temporary Xray did not start:"
        tail -n 3 "$_fc_log" 2>/dev/null | xp_redact >>"$JOB_LOG"
        return 2
    fi
    _fc_rc=1
    fo_lua probe "$JOB_ID" && _fc_rc=0
    xp_scout_stop
    return "$_fc_rc"
}

# Поищет ли панель снова сама: поиск по кнопке работает и с выключенным
# автопереключением. Продолжения для итога и для события — в FO_AGAIN и FO_LATER.
fo_again() {
    FO_AGAIN=""
    FO_LATER=""
    [ "$FAILOVER_INTERVAL" -gt 0 ] && [ "$(xp_kv_get "$SUB_PREFS" auto_switch)" != 0 ] || return 0
    xp_tr " Панель поищет ещё раз сама." " The panel will search again by itself."
    FO_AGAIN=$XP_T
    xp_tr ", поищу ещё раз позже" "; will search again later"
    FO_LATER=$XP_T
}

# Туннель на запасном сервере, и сторож сам вернёт его на выбранный: продолжения для
# события и для итога — в FO_HOME и FO_HOME_MSG.
fo_home() {
    FO_HOME=""
    FO_HOME_MSG=""
    [ -n "$FO_AGAIN" ] && [ -f "$SUB_MAIN" ] && [ "$(xp_kv_get "$SUB_PREFS" auto_return)" != 0 ] || return 0
    _fh_name=$(xp_kv_get "$SUB_MAIN" name)
    xp_tr "; когда «$_fh_name» снова заработает, вернусь на него" "; when “$_fh_name” works again, will switch back to it"
    FO_HOME=$XP_T
    xp_tr " Когда сервер «$_fh_name» снова заработает, панель вернётся на него." \
        " When server “$_fh_name” works again, the panel will switch back to it."
    FO_HOME_MSG=$XP_T
}

# Никто не ответил: возможно, у провайдера уже другие адреса серверов. Туннель не
# работает, поэтому подписка скачивается напрямую. 0 — в ней появились новые серверы.
fo_refresh() {
    [ -f "$SUB_FILE" ] && [ "$(xp_kv_get "$SUB_PREFS" auto_update)" != 0 ] || return 1
    _fr_last=$(xp_kv_get "$SUB_STATE" last_try)
    case $_fr_last in '' | *[!0-9]*) _fr_last=0 ;; esac
    _fr_age=$(($(xp_now) - _fr_last))
    # Отрицательный возраст — часы переводили назад.
    if [ "$_fr_age" -ge 0 ] && [ "$_fr_age" -lt "$FO_REFRESH" ]; then return 1; fi
    xp_running select "Рабочий сервер пока не найден — обновляю подписку…" \
        "No working server yet, updating the subscription…"
    _fr_out=$RUN_DIR/xray-panel-sub-out.$JOB_ID
    "$LUA_BIN" "$XP_SELF_DIR/sub.lua" update "$JOB_ID" stored direct </dev/null >"$_fr_out" 2>&1 9>&-
    _fr_rc=$?
    xp_lua_report "$_fr_out"
    xp_log "$LR_MSG"
    [ "$_fr_rc" = 0 ] || return 1
    chmod 600 "$SUB_FILE" 2>/dev/null
    xp_fsync "$SUB_FILE"
    _fr_rc=0
    fo_lua start "$JOB_ID" fresh || _fr_rc=1
    xp_log "$(cat "$FO_OUT")"
    return "$_fr_rc"
}

# Кандидат из строки номер $1 файла $FO_OUT (что в ней — см. bin/scout.lua).
fo_line() {
    IFS=$XP_TAB read -r FL_N FL_KEY FL_FRAG FL_CUR FL_GRADE FL_NAME <<EOF
$(sed -n "${1}p" "$FO_OUT")
EOF
}

# Туннель работает: убрать временное, записать событие и итог.
# fo_done "событие" "event" "итог" "result"
fo_done() {
    fo_cleanup
    xp_guard_event "автопереключение: $1" "failover: $2"
    xp_finish ok probe "$3" "$4"
}

# Переключить рабочий Xray на сервер из списка $FO_OUT — на первый, через который
# открываются сайты. 0 — готово (итог записан). FO_BACKED=1 — конфиг менялся, прежний —
# в .bak.
fo_switch() {
    fo_line 1
    # Пока шёл поиск, туннель мог заработать сам. А частичный сервер нужен, только если
    # туннель не отвечает совсем.
    if { [ "$FL_CUR" = cur ] || [ "$FL_GRADE" = part ]; } && xp_probe_socks; then
        if [ "$FL_GRADE" = part ]; then
            xp_log "Текущий сервер отвечает не хуже — остаюсь на нём" \
                "The current server responds no worse, staying on it"
            return 1
        fi
        if xp_probe_data; then
            rm -f "$SCOUT_TRIED"
            fo_done "текущий сервер «$FL_NAME» работает — переключать не понадобилось" \
                "the current server “$FL_NAME” works, no switch was needed" \
                "Текущий сервер «$FL_NAME» работает — переключать не понадобилось." \
                "The current server “$FL_NAME” works, no switch was needed."
            return 0
        fi
    fi
    _fs_total=$(grep -c . "$FO_OUT")
    _fs_i=0
    while [ "$_fs_i" -lt "$_fs_total" ]; do
        _fs_i=$((_fs_i + 1))
        fo_line "$_fs_i"
        case $FL_N in '' | *[!0-9]*) continue ;; esac
        _fs_cand=$RUN_DIR/xray-panel-candidate.$JOB_ID-$FL_N.json
        xp_running switch "Переключаюсь на сервер «$FL_NAME»…" \
            "Switching to server “$FL_NAME”…"
        if [ "$FL_FRAG" = on ]; then
            xp_log "Фрагментация ClientHello включена" "ClientHello fragmentation is on"
        else
            xp_log "Фрагментация ClientHello выключена" "ClientHello fragmentation is off"
        fi
        if ! xp_xray_test "$_fs_cand"; then
            xp_log "Xray отклонил конфиг сервера «$FL_NAME» — пропускаю" \
                "Xray rejected the config of server “$FL_NAME”, skipping it"
            continue
        fi
        # Тот же сервер с той же фрагментацией — достаточно перезапуска.
        _fs_same=1
        if [ "$(xp_md5 "$_fs_cand")" != "$(xp_md5 "$XRAY_CONFIG")" ]; then
            _fs_same=0
            if [ "$FO_BACKED" = 0 ]; then
                if ! xp_copy_secure "$XRAY_CONFIG" "$XRAY_CONFIG.bak"; then
                    xp_log "Не удалось сохранить резервную копию конфига" "Could not save the config backup"
                    return 1
                fi
                FO_BACKED=1
            fi
            if ! xp_install_config "$_fs_cand" "$XRAY_CONFIG"; then
                xp_log "Не удалось записать конфиг сервера «$FL_NAME»" \
                    "Could not write the config of server “$FL_NAME”"
                return 1
            fi
        fi
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            xp_running probe "Проверяю, что через сервер «$FL_NAME» открываются сайты…" \
                "Checking that sites open through server “$FL_NAME”…"
            # Сервер, который временный Xray не проверял, — ещё и на объём.
            if xp_probe_socks && { [ "$FL_GRADE" != new ] || xp_probe_data; }; then
                _fs_prev=
                [ "$FO_BACKED" = 0 ] || _fs_prev=prev
                "$LUA_BIN" "$XP_SELF_DIR/sub.lua" activate "$FL_KEY" "$_fs_prev" </dev/null >/dev/null 2>>"$JOB_LOG" 9>&-
                fo_home
                if [ "$FL_GRADE" = part ]; then
                    fo_done "переключился на сервер «$FL_NAME»: он отвечает, но соединение замирает — лучшего пока нет$FO_LATER" \
                        "switched to server “$FL_NAME”: it responds, but connections stall, and there is no better one yet$FO_LATER" \
                        "Переключился на сервер «$FL_NAME»: он отвечает, но соединение через него замирает. Лучшего пока нет.$FO_AGAIN" \
                        "Switched to server “$FL_NAME”: it responds, but connections through it stall. There is no better one yet.$FO_AGAIN"
                    return 0
                fi
                rm -f "$SCOUT_TRIED"
                if [ "$_fs_same" = 1 ]; then
                    fo_done "перезапустил Xray — через сервер «$FL_NAME» снова открываются сайты" \
                        "restarted Xray, sites open through server “$FL_NAME” again" \
                        "Перезапустил Xray: через текущий сервер «$FL_NAME» снова открываются сайты." \
                        "Restarted Xray: sites open through the current server “$FL_NAME” again."
                elif [ "$FL_CUR" = main ]; then
                    fo_done "выбранный сервер «$FL_NAME» снова работает — вернулся на него" \
                        "the selected server “$FL_NAME” works again, switched back to it" \
                        "Вернулся на выбранный сервер «$FL_NAME»: через него снова открываются сайты." \
                        "Switched back to the selected server “$FL_NAME”: sites open through it again."
                else
                    fo_done "переключился на сервер «$FL_NAME» — сайты открываются$FO_HOME" \
                        "switched to server “$FL_NAME”, sites open$FO_HOME" \
                        "Переключился на сервер «$FL_NAME»: через него открываются сайты.$FO_HOME_MSG Прежний конфиг сохранён как резервная копия." \
                        "Switched to server “$FL_NAME”: sites open through it.$FO_HOME_MSG The previous config is saved as the backup."
                fi
                return 0
            fi
        fi
        xp_log "Сервер «$FL_NAME» не заработал" \
            "Server “$FL_NAME” did not work"
    done
    return 1
}

# Рабочий конфиг менялся, но ни один сервер с ним не заработал — вернуть прежний (.bak).
# fo_restore "событие" "event" "итог" "result"
fo_restore() {
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Не получилось — возвращаю прежний сервер…" \
        "It did not work, restoring the previous server…"
    if [ -f "$XRAY_CONFIG.bak" ] && xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            fo_event_once "$1" "$2"
            xp_finish rolled_back rollback "$3" "$4"
            return 1
        fi
    fi
    xp_guard_event "автопереключение: не удалось вернуть прежний конфиг — нужна ручная проверка" \
        "failover: could not restore the previous config, a manual check is needed"
    xp_finish critical rollback "Не удалось вернуть прежний конфиг: Xray с ним не запускается. Посмотрите журнал ниже." \
        "Could not restore the previous config: Xray does not start with it. See the log below."
    return 1
}

job_failover() {
    xp_steps "select check switch probe"
    FO_OUT=$RUN_DIR/xray-panel-scout.$JOB_ID.out
    FO_BACKED=0
    FO_TRY=$(xp_kv_get "$FAILOVER_STATE" searches)
    fo_again
    xp_scout_reap
    # Туннель не работает. Если через него шли запросы роутера к DNS-серверам, не нашлись бы
    # серверы, заданные именем (адреса, записанные в /etc/hosts, остаются — они как раз для этого).
    xp_uplink_drop
    xp_running select "Проверяю, какие серверы отвечают…" \
        "Checking which servers respond…"
    if ! fo_lua start "$JOB_ID"; then
        _fo_msg=$(head -n 1 "$FO_OUT")
        fo_cleanup
        xp_finish failed select "Переключить сервер нельзя: ${_fo_msg:-нет данных о серверах}." \
            "Cannot switch the server: ${_fo_msg:-no server data}."
        return 1
    fi
    xp_log "$(cat "$FO_OUT")"
    _fo_group=0
    _fo_fresh=0
    while :; do
        if [ "$_fo_group" -ge "$FO_GROUPS" ] || ! fo_lua group "$JOB_ID"; then
            if [ "$_fo_fresh" = 0 ]; then
                _fo_fresh=1
                if fo_refresh; then
                    _fo_group=0
                    continue
                fi
            fi
            break
        fi
        _fo_group=$((_fo_group + 1))
        _fo_port=$(sed -n 1p "$FO_OUT")
        xp_running check "Проверяю серверы, не трогая рабочий туннель (группа $_fo_group)…" \
            "Checking servers without touching the working tunnel (group $_fo_group)…"
        xp_log "$(sed -n 2p "$FO_OUT")"
        fo_scout "$_fo_port"
        case $? in
            0) ;;
            1)
                xp_log "$(cat "$FO_OUT")"
                continue
                ;;
            *)
                # Перезапуски рабочего Xray долгие — одной группы достаточно.
                _fo_group=$FO_GROUPS
                xp_log "Пробую серверы по очереди на рабочем Xray" "Trying the servers one by one on the working Xray"
                fo_lua unchecked "$JOB_ID" || continue
                ;;
        esac
        fo_switch && return 0
    done
    if fo_lua partial "$JOB_ID" && fo_switch; then return 0; fi
    fo_cleanup
    if [ "$FO_BACKED" = 0 ]; then
        fo_event_once "автопереключение: ни один сервер не заработал — сервер прежний$FO_LATER" \
            "failover: no server worked, the server is the same$FO_LATER"
        xp_finish failed "$XP_CUR_STEP" "Рабочий сервер пока не нашёлся, текущий конфиг не тронут.$FO_AGAIN" \
            "No working server has been found yet, the current config is untouched.$FO_AGAIN"
        return 1
    fi
    fo_restore "автопереключение: ни один сервер не заработал — оставлен прежний$FO_LATER" \
        "failover: no server worked, the previous one is kept$FO_LATER" \
        "Ни один сервер не заработал, поэтому оставлен прежний.$FO_AGAIN" \
        "No server worked, so the previous one is kept.$FO_AGAIN"
}

# Вернуться с запасного сервера на выбранный пользователем: он снова отвечает (так решил
# сторож, lib/back.lua). Туннель через запасной работает, поэтому рабочий Xray
# переключается, только если временный скачал через выбранный проверочный файл.
job_failback() {
    xp_steps "select check switch probe"
    FO_OUT=$RUN_DIR/xray-panel-scout.$JOB_ID.out
    FO_BACKED=0
    FO_TRY=$(xp_kv_get "$RETURN_STATE" tries)
    _fb_name=$(xp_kv_get "$SUB_MAIN" name)
    fo_again
    xp_scout_reap
    xp_running select "Проверяю, отвечает ли выбранный сервер…" \
        "Checking whether the selected server responds…"
    if ! fo_lua start "$JOB_ID" back; then
        _fb_msg=$(head -n 1 "$FO_OUT")
        fo_cleanup
        xp_finish failed select "Вернуться на выбранный сервер нельзя: ${_fb_msg:-нет данных о серверах}." \
            "Cannot switch back to the selected server: ${_fb_msg:-no server data}."
        return 1
    fi
    xp_log "$(cat "$FO_OUT")"
    if fo_lua group "$JOB_ID"; then
        xp_running check "Проверяю выбранный сервер, не трогая рабочий туннель…" \
            "Checking the selected server without touching the working tunnel…"
        _fb_port=$(sed -n 1p "$FO_OUT")
        xp_log "$(sed -n 2p "$FO_OUT")"
        fo_scout "$_fb_port"
        case $? in
            0) fo_switch && return 0 ;;
            1) xp_log "$(cat "$FO_OUT")" ;;
        esac
    fi
    fo_cleanup
    if [ "$FO_BACKED" = 0 ]; then
        xp_finish failed "$XP_CUR_STEP" "Сервер «$_fb_name» ещё не работает как следует. Туннель остаётся на запасном." \
            "Server “$_fb_name” does not work properly yet. The tunnel stays on the spare one."
        return 1
    fi
    fo_restore "автопереключение: вернуться на сервер «$_fb_name» не получилось — оставлен запасной" \
        "failover: could not switch back to server “$_fb_name”, the spare one is kept" \
        "Вернуться на сервер «$_fb_name» не получилось, поэтому оставлен запасной." \
        "Could not switch back to server “$_fb_name”, so the spare one is kept."
}

###########################################################################
# Ядро xray-core
###########################################################################

# Сравнить версию ядра с той, что есть в Entware (после opkg update), и запомнить ответ
# для интерфейса. Итог словами — в CC_MSG.
core_compare() {
    _inst=$(xp_opkg_installed)
    _avail=$(xp_opkg_available)
    if [ -z "$_inst" ] && ! xp_pkg_listed xray-core; then
        _cand=$(xp_opkg_candidate)
        xp_write_core_check "" "$_cand" missing
        if [ -f "$XRAY_BIN" ]; then
            xp_tr "Пакета xray-core нет в opkg: ядро $XRAY_BIN поставлено другим способом. Панель обновляет только пакет xray-core${_cand:+ (в Entware сейчас версия $_cand)}." \
                "There is no xray-core package in opkg: the core $XRAY_BIN was installed another way. The panel updates only the xray-core package${_cand:+ (Entware now has version $_cand)}."
        else
            xp_tr "Ядро Xray не установлено${_cand:+ — в Entware доступна версия $_cand}. Установите его кнопкой «Установить ядро»." \
                "The Xray core is not installed${_cand:+; Entware has version $_cand}. Install it with the “Install the core” button."
        fi
    else
        xp_write_core_check "$_inst" "$_avail"
        if [ -n "$_avail" ]; then
            xp_tr "Доступна новая версия xray-core: $_avail (установлена ${_inst:-неизвестно})." \
                "A new xray-core version is available: $_avail (installed: ${_inst:-unknown})."
        else
            xp_tr "Установлена последняя версия xray-core (${_inst:-неизвестно})." \
                "The latest xray-core version is installed (${_inst:-unknown})."
        fi
    fi
    CC_MSG=$XP_T
}

job_core_check() {
    xp_steps "update compare"
    xp_running update "Обновляю списки пакетов (opkg update)…" \
        "Updating the package lists (opkg update)…"
    if ! xp_opkg_update; then
        xp_finish failed update "opkg update завершился с ошибкой. Проверьте интернет на самом роутере." \
            "opkg update failed. Check the internet connection on the router itself."
        return 1
    fi
    xp_running compare "Сравниваю версии…" \
        "Comparing versions…"
    core_compare
    xp_finish ok compare "$CC_MSG"
}

# Откат ядра после неудачного обновления.
# core_rollback "причина" "reason"
core_rollback() {
    xp_tr "$1" "${2:-$1}"
    _reason=$XP_T
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Откатываю ядро: $_reason…" \
        "Rolling back the core: $_reason…"
    xp_service stop
    if ! mv -f "$XRAY_BIN.bak" "$XRAY_BIN"; then
        xp_finish critical rollback "Обновление не удалось ($_reason), и не получилось вернуть xray.bak. Нужна ручная проверка." \
            "The upgrade failed ($_reason), and xray.bak could not be restored. A manual check is needed."
        return 1
    fi
    core_restore_files
    xp_forget_versions
    xp_service start
    if xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        xp_finish rolled_back rollback "Обновление не удалось ($_reason). Возвращена предыдущая версия ядра — Xray работает. opkg может показывать новую версию как установленную, хотя работает прежняя." \
            "The upgrade failed ($_reason). The previous core version is restored and Xray is running. opkg may show the new version as installed, although the previous one is running."
        return 1
    fi
    xp_finish critical rollback "Обновление не удалось ($_reason), и предыдущая версия ядра тоже не запустилась. Нужна ручная проверка." \
        "The upgrade failed ($_reason), and the previous core version did not start either. A manual check is needed."
    return 1
}

# Вернуть S24xray и config.json, если opkg их изменил.
core_restore_files() {
    if [ -f "$RUN_DIR/xray-panel-init.saved" ] && [ "$(xp_md5 "$XRAY_INIT")" != "$_init_sum" ]; then
        cp -p "$RUN_DIR/xray-panel-init.saved" "$XRAY_INIT"
        xp_log "opkg изменил $XRAY_INIT — восстановлена ваша версия (с лимитами памяти)" \
            "opkg changed $XRAY_INIT; your version (with memory limits) is restored"
    fi
    if [ -f "$RUN_DIR/xray-panel-config.saved" ] && [ "$(xp_md5 "$XRAY_CONFIG")" != "$_cfg_sum" ]; then
        xp_install_config "$RUN_DIR/xray-panel-config.saved" "$XRAY_CONFIG"
        xp_log "Возвращён прежний $XRAY_CONFIG (его изменил opkg или перевод в новую запись)" \
            "The previous $XRAY_CONFIG is restored (it was changed by opkg or by the conversion to the new form)"
    fi
}

core_cleanup() {
    rm -f "$RUN_DIR/xray-panel-init.saved" "$RUN_DIR/xray-panel-config.saved"
}

# До обновления сайты через туннель открывались. Открываются ли с новым ядром?
# Одна неудача ничего не значит (соединение с сервером ещё поднимается), а если
# интернета нет у самого роутера или не работает curl — ядро ни при чём.
core_tunnel_ok() {
    xp_log "Проверяю, что через туннель открываются сайты…" "Checking that sites open through the tunnel…"
    for _ct_n in 1 2 3; do
        xp_probe_socks
        case $? in
            0)
                xp_log "Сайты через туннель открываются" "Sites open through the tunnel"
                return 0
                ;;
            2) return 0 ;;
        esac
        [ "$_ct_n" = 3 ] || sleep 3
    done
    if xp_probe_direct; then return 1; fi
    xp_log "Сайты не открываются и напрямую: у роутера сейчас нет интернета, ядро ни при чём" \
        "Sites do not open directly either: the router has no internet now, the core is not the cause"
    return 0
}

job_core_upgrade() {
    xp_steps "prepare install check restart verify"
    if [ ! -f "$XRAY_BIN" ]; then
        xp_finish failed prepare "Ядро Xray не установлено ($XRAY_BIN нет) — установите его кнопкой «Установить ядро»." \
            "The Xray core is not installed ($XRAY_BIN is missing): install it with the “Install the core” button."
        return 1
    fi
    xp_running prepare "Проверяю наличие обновления (opkg update)…" \
        "Checking for an update (opkg update)…"
    if ! xp_opkg_update; then
        xp_finish failed prepare "opkg update завершился с ошибкой. Проверьте интернет на самом роутере." \
            "opkg update failed. Check the internet connection on the router itself."
        return 1
    fi
    _old=$(xp_opkg_installed)
    _new=$(xp_opkg_available)
    if [ -z "$_old" ] && ! xp_pkg_listed xray-core; then
        xp_finish failed prepare "Пакета xray-core нет в opkg: ядро $XRAY_BIN поставлено другим способом, и обновить его через opkg нельзя. Обновляйте его тем же способом, каким ставили." \
            "There is no xray-core package in opkg: the core $XRAY_BIN was installed another way and cannot be updated through opkg. Update it the same way you installed it."
        return 1
    fi
    if [ -z "$_new" ]; then
        xp_write_core_check "$_old" ""
        xp_finish ok prepare "Установлена последняя версия xray-core (${_old:-неизвестно}) — обновлять нечего." \
            "The latest xray-core version is installed (${_old:-unknown}); there is nothing to update."
        return 0
    fi

    # Открываются ли сайты через нынешнее ядро: если да, новое обязано уметь то же.
    _tunnel=0
    xp_probe_socks && _tunnel=1

    _size_kb=$(($(wc -c <"$XRAY_BIN") / 1024))
    _need_kb=$((UPGRADE_MIN_FREE_MB * 1024))
    [ "$_need_kb" -lt $((_size_kb * 3)) ] && _need_kb=$((_size_kb * 3))
    _free_kb=$(xp_free_kb "${XRAY_BIN%/*}")
    case $_free_kb in '' | *[!0-9]*) _free_kb=0 ;; esac
    if [ "$_free_kb" -lt "$_need_kb" ]; then
        xp_finish failed prepare "Недостаточно места на накопителе: свободно $((_free_kb / 1024)) МБ, нужно $((_need_kb / 1024)) МБ." \
            "Not enough space on the drive: $((_free_kb / 1024)) MB free, $((_need_kb / 1024)) MB needed."
        return 1
    fi

    xp_running prepare "Сохраняю копию текущего ядра (xray.bak)…" \
        "Saving a copy of the current core (xray.bak)…"
    _init_sum=$(xp_md5 "$XRAY_INIT")
    _cfg_sum=$(xp_md5 "$XRAY_CONFIG")
    [ -f "$XRAY_INIT" ] && cp -p "$XRAY_INIT" "$RUN_DIR/xray-panel-init.saved"
    [ -f "$XRAY_CONFIG" ] && cp "$XRAY_CONFIG" "$RUN_DIR/xray-panel-config.saved"
    if ! xp_copy_bin "$XRAY_BIN" "$XRAY_BIN.bak"; then
        core_cleanup
        xp_finish failed prepare "Не удалось сохранить копию ядра — обновление отменено, ничего не изменено." \
            "Could not save a copy of the core; the upgrade is cancelled and nothing was changed."
        return 1
    fi
    _old_sum=$(xp_md5 "$XRAY_BIN")

    xp_running install "Скачиваю и устанавливаю xray-core $_new (только этот пакет)…" \
        "Downloading and installing xray-core $_new (only this package)…"
    mkdir -p "$OPKG_TMP_DIR" 2>/dev/null
    if ! xp_run xp_opkg --tmp-dir "$OPKG_TMP_DIR" upgrade xray-core; then
        if tail -n 20 "$JOB_LOG" | grep -qi 'lock'; then
            core_rollback "opkg занят другим процессом" "opkg is busy with another process"
        else
            core_rollback "opkg не смог установить пакет" "opkg could not install the package"
        fi
        core_cleanup
        return 1
    fi
    core_restore_files
    xp_forget_versions
    if [ "$(xp_md5 "$XRAY_BIN")" = "$_old_sum" ]; then
        core_cleanup
        xp_finish failed install "opkg завершился без ошибок, но бинарник не изменился. Обновление не установлено; резервная копия совпадает с текущим ядром." \
            "opkg finished without errors, but the binary did not change. The upgrade was not installed; the backup is the same as the current core."
        return 1
    fi

    xp_running check "Проверяю новое ядро (xray version и xray run -test)…" \
        "Checking the new core (xray version and xray run -test)…"
    if ! xp_core_runs "$XRAY_BIN"; then
        core_rollback "новое ядро не запускается на этом роутере" "the new core does not start on this router"
        core_cleanup
        return 1
    fi
    if ! xp_xray_test_migrate "$XRAY_CONFIG"; then
        core_rollback "новое ядро не принимает текущий конфиг — сначала обновите панель: новая версия может уже уметь работать с этим ядром" \
            "the new core does not accept the current config; update the panel first, a newer version may already support this core"
        core_cleanup
        return 1
    fi

    xp_running restart "Перезапускаю Xray с новым ядром…" \
        "Restarting Xray with the new core…"
    xp_service restart

    xp_running verify "Проверяю работу нового ядра (запуск до $UPGRADE_TIMEOUT с, наблюдение $UPGRADE_SOAK с)…" \
        "Checking the new core (start within $UPGRADE_TIMEOUT s, observation for $UPGRADE_SOAK s)…"
    if ! xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        core_rollback "Xray с новым ядром не запустился" "Xray did not start with the new core"
        core_cleanup
        return 1
    fi
    if ! xp_soak "$UPGRADE_SOAK"; then
        core_rollback "Xray с новым ядром упал в первые секунды работы" "Xray crashed within the first seconds with the new core"
        core_cleanup
        return 1
    fi
    if [ "$_tunnel" = 1 ] && ! core_tunnel_ok; then
        core_rollback "с новым ядром через туннель не открываются сайты" "sites do not open through the tunnel with the new core"
        core_cleanup
        return 1
    fi
    core_cleanup
    xp_fsync "$XRAY_BIN"
    _inst=$(xp_opkg_installed)
    xp_write_core_check "${_inst:-$_new}" ""
    xp_finish ok verify "Готово: xray-core обновлён до ${_inst:-$_new}. Предыдущая версия сохранена в xray.bak." \
        "Done: xray-core is upgraded to ${_inst:-$_new}. The previous version is saved as xray.bak."
    return 0
}

job_core_rollback() {
    xp_steps "check swap restart verify"
    if [ ! -f "$XRAY_BIN.bak" ]; then
        xp_finish failed check "Резервной копии ядра (xray.bak) нет." \
            "There is no core backup (xray.bak)."
        return 1
    fi
    xp_running check "Проверяю резервное ядро…" \
        "Checking the backup core…"
    if ! xp_core_runs "$XRAY_BIN.bak"; then
        xp_finish failed check "Резервная копия ядра не запускается — текущее ядро не тронуто." \
            "The backup core does not start; the current core is untouched."
        return 1
    fi
    if ! xp_xray_test_migrate "$XRAY_CONFIG" "$XRAY_BIN.bak"; then
        xp_finish failed check "Резервное ядро не принимает текущий конфиг — текущее ядро не тронуто." \
            "The backup core does not accept the current config; the current core is untouched."
        return 1
    fi

    xp_running swap "Меняю ядро на резервную версию…" \
        "Switching to the backup core…"
    xp_service stop
    if ! mv -f "$XRAY_BIN" "$XRAY_BIN.prev"; then
        xp_service start
        xp_finish failed swap "Не удалось переименовать текущее ядро — ничего не изменено." \
            "Could not rename the current core; nothing was changed."
        return 1
    fi
    if ! mv -f "$XRAY_BIN.bak" "$XRAY_BIN"; then
        mv -f "$XRAY_BIN.prev" "$XRAY_BIN"
        xp_service start
        xp_finish failed swap "Не удалось подставить резервное ядро — ничего не изменено." \
            "Could not put the backup core in place; nothing was changed."
        return 1
    fi
    xp_forget_versions

    xp_running restart "Запускаю Xray с резервным ядром…" \
        "Starting Xray with the backup core…"
    xp_service start
    xp_running verify "Проверяю работу Xray…" \
        "Checking that Xray works…"
    if xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        mv -f "$XRAY_BIN.prev" "$XRAY_BIN.bak"
        xp_finish ok verify "Ядро переключено на резервную версию. Прежнее ядро сохранено как резервное — можно переключиться обратно." \
            "The core is switched to the backup version. The previous core is kept as the backup, so you can switch back."
        return 0
    fi

    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Резервное ядро не заработало — возвращаю прежнее…" \
        "The backup core did not work, restoring the previous one…"
    xp_service stop
    mv -f "$XRAY_BIN" "$XRAY_BIN.bak"
    mv -f "$XRAY_BIN.prev" "$XRAY_BIN"
    xp_forget_versions
    xp_service start
    if xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        xp_finish rolled_back rollback "Резервное ядро не заработало, поэтому оставлено прежнее. Xray работает." \
            "The backup core did not work, so the previous one is kept. Xray is running."
        return 1
    fi
    xp_finish critical rollback "Xray не запускается ни с одним ядром. Нужна ручная проверка." \
        "Xray does not start with either core. A manual check is needed."
    return 1
}

job_core_delete_backup() {
    xp_steps "delete"
    xp_running delete "Удаляю резервную копию ядра…" \
        "Deleting the core backup…"
    if rm -f "$XRAY_BIN.bak"; then
        xp_forget_versions
        xp_finish ok delete "Резервная копия ядра удалена." \
            "The core backup is deleted."
        return 0
    fi
    xp_finish failed delete "Не удалось удалить xray.bak." \
        "Could not delete xray.bak."
    return 1
}

###########################################################################
# Установка ядра с нуля: пакет xray-core и скрипт автозапуска
###########################################################################

# Ставится только то, чего нет. Существующий скрипт запуска не меняется.
# Если Xray уже запускается другим способом, панель ничего не ставит, чтобы
# не получилось два Xray. Откат: ядро, которое не запускается на роутере,
# удаляется (возврат к состоянию «ядра нет»).
job_core_install() {
    _need_bin=0
    _need_init=0
    [ -f "$XRAY_BIN" ] || _need_bin=1
    [ -f "$XRAY_INIT" ] || _need_init=1
    _steps=prepare
    [ "$_need_bin" = 1 ] && _steps="$_steps install check"
    [ "$_need_init" = 1 ] && _steps="$_steps init"
    [ -f "$XRAY_CONFIG" ] && _steps="$_steps test restart verify"
    xp_steps "$_steps"
    xp_running prepare "Проверяю, что уже установлено…" \
        "Checking what is already installed…"
    if [ "$_need_bin" = 0 ] && [ "$_need_init" = 0 ]; then
        xp_finish ok prepare "Ядро и скрипт автозапуска уже установлены — делать ничего не нужно." \
            "The core and the startup script are already installed; nothing to do."
        return 0
    fi
    if _pid=$(xp_xray_pid); then
        if [ "$_need_bin" = 1 ]; then
            xp_finish failed prepare "Xray уже работает (PID $_pid), но не из $XRAY_BIN. Укажите правильный путь в XRAY_BIN в panel.conf панели — второе ядро панель ставить не будет." \
                "Xray is already running (PID $_pid), but not from $XRAY_BIN. Set the right path in XRAY_BIN in the panel's panel.conf: the panel will not install a second core."
        else
            xp_finish failed prepare "Xray уже работает (PID $_pid), но скрипта $XRAY_INIT нет — значит, его запускает что-то другое. Чтобы не получилось два Xray, панель не создаёт скрипт сама: укажите ваш скрипт в XRAY_INIT в panel.conf панели." \
                "Xray is already running (PID $_pid), but there is no $XRAY_INIT script, so something else starts it. To avoid two Xray instances, the panel does not create the script itself: set your script in XRAY_INIT in the panel's panel.conf."
        fi
        return 1
    fi
    if [ "$_need_init" = 1 ]; then
        _others=$(xp_other_xray_inits)
        if [ -n "$_others" ]; then
            xp_finish failed prepare "Xray уже запускается скриптом ${_others% } в ${XRAY_INIT%/*}. Чтобы не получилось два Xray, панель не создаёт ${XRAY_INIT##*/}: укажите этот скрипт в XRAY_INIT в panel.conf панели." \
                "Xray is already started by the script ${_others% } in ${XRAY_INIT%/*}. To avoid two Xray instances, the panel does not create ${XRAY_INIT##*/}: set this script in XRAY_INIT in the panel's panel.conf."
            return 1
        fi
    fi

    if [ "$_need_bin" = 1 ]; then
        xp_running prepare "Обновляю списки пакетов (opkg update)…" \
            "Updating the package lists (opkg update)…"
        if ! xp_opkg_update; then
            xp_finish failed prepare "opkg update завершился с ошибкой. Проверьте интернет на самом роутере." \
                "opkg update failed. Check the internet connection on the router itself."
            return 1
        fi
        _free_kb=$(xp_free_kb "${XRAY_BIN%/*}")
        case $_free_kb in '' | *[!0-9]*) _free_kb=0 ;; esac
        if [ "$_free_kb" -lt $((UPGRADE_MIN_FREE_MB * 1024)) ]; then
            xp_finish failed prepare "Недостаточно места на накопителе: свободно $((_free_kb / 1024)) МБ, нужно $UPGRADE_MIN_FREE_MB МБ." \
                "Not enough space on the drive: $((_free_kb / 1024)) MB free, $UPGRADE_MIN_FREE_MB MB needed."
            return 1
        fi

        xp_running install "Скачиваю и устанавливаю xray-core (только этот пакет, около 11 МБ)…" \
            "Downloading and installing xray-core (only this package, about 11 MB)…"
        mkdir -p "$OPKG_TMP_DIR" 2>/dev/null
        if ! xp_run xp_opkg --tmp-dir "$OPKG_TMP_DIR" install xray-core; then
            if tail -n 20 "$JOB_LOG" | grep -qi 'lock'; then
                xp_finish failed install "opkg занят другим процессом — повторите через пару минут." \
                    "opkg is busy with another process: try again in a couple of minutes."
            else
                xp_finish failed install "opkg не смог установить xray-core. Причина — в журнале ниже; проверьте интернет на самом роутере." \
                    "opkg could not install xray-core. The reason is in the log below; check the internet connection on the router itself."
            fi
            return 1
        fi
        xp_forget_versions

        xp_running check "Проверяю ядро (xray version)…" \
            "Checking the core (xray version)…"
        if [ ! -f "$XRAY_BIN" ]; then
            xp_finish failed check "opkg завершился без ошибок, но $XRAY_BIN не появился. Проверьте XRAY_BIN в panel.conf панели." \
                "opkg finished without errors, but $XRAY_BIN did not appear. Check XRAY_BIN in the panel's panel.conf."
            return 1
        fi
        if ! xp_core_runs "$XRAY_BIN"; then
            XP_FAILED_STEP=$XP_CUR_STEP
            xp_steps_add rollback
            xp_running rollback "Ядро не запускается на этом роутере — удаляю пакет…" \
                "The core does not start on this router, removing the package…"
            if xp_run xp_opkg remove xray-core; then
                xp_forget_versions
                xp_finish rolled_back rollback "Установленное ядро не запускается на этом роутере, поэтому пакет удалён — всё как было. Причина — в журнале ниже." \
                    "The installed core does not start on this router, so the package was removed and everything is as before. The reason is in the log below."
            else
                xp_finish failed rollback "Установленное ядро не запускается на этом роутере, а удалить пакет не получилось. Удалите вручную: opkg remove xray-core" \
                    "The installed core does not start on this router, and the package could not be removed. Remove it manually: opkg remove xray-core"
            fi
            return 1
        fi
        xp_fsync "$XRAY_BIN"
    fi

    [ -d "${XRAY_CONFIG%/*}" ] || mkdir -p "${XRAY_CONFIG%/*}"
    if [ "$_need_init" = 1 ]; then
        xp_running init "Создаю скрипт автозапуска $XRAY_INIT (с лимитами памяти)…" \
            "Creating the startup script $XRAY_INIT (with memory limits)…"
        if ! xp_write_init; then
            xp_finish failed init "Не удалось создать скрипт автозапуска $XRAY_INIT. Причина — в журнале ниже." \
                "Could not create the startup script $XRAY_INIT. The reason is in the log below."
            return 1
        fi
        xp_log "Создан $XRAY_INIT: GOMEMLIMIT=$XRAY_GOMEMLIMIT, GOGC=$XRAY_GOGC, конфиги из ${XRAY_CONFIG%/*}" \
            "Created $XRAY_INIT: GOMEMLIMIT=$XRAY_GOMEMLIMIT, GOGC=$XRAY_GOGC, configs from ${XRAY_CONFIG%/*}"
    fi

    if [ "$_need_bin" = 1 ] && [ "$_need_init" = 1 ]; then
        xp_tr "Ядро и скрипт автозапуска установлены" "The core and the startup script are installed"
        _done=$XP_T
    elif [ "$_need_bin" = 1 ]; then
        xp_tr "Ядро установлено" "The core is installed"
        _done=$XP_T
    else
        xp_tr "Скрипт автозапуска создан" "The startup script is created"
        _done=$XP_T
    fi
    if [ ! -f "$XRAY_CONFIG" ]; then
        xp_finish ok "$XP_CUR_STEP" "$_done. Осталось вставить ссылку vless:// на вкладке «Конфиг» — панель соберёт конфиг и запустит Xray. Затем настройте Proxy0 в Keenetic (инструкция — в README)." \
            "$_done. Now paste a vless:// link on the “Config” tab: the panel will build the config and start Xray. Then set up Proxy0 in Keenetic (see the README)."
        return 0
    fi

    xp_running test "Проверяю текущий конфиг (xray run -test)…" \
        "Checking the current config (xray run -test)…"
    if ! xp_xray_test_migrate "$XRAY_CONFIG"; then
        xp_finish failed test "$_done, но текущий конфиг не проходит проверку Xray, поэтому Xray не запускался. Вставьте ссылку заново на вкладке «Конфиг» или исправьте конфиг — причина в журнале ниже." \
            "$_done, but the current config does not pass the Xray check, so Xray was not started. Paste the link again on the “Config” tab or fix the config; the reason is in the log below."
        return 1
    fi
    xp_running restart "Запускаю Xray с текущим конфигом…" \
        "Starting Xray with the current config…"
    xp_service restart
    xp_running verify "Проверяю, что Xray запустился и слушает $SOCKS_HOST:$SOCKS_PORT…" \
        "Checking that Xray has started and listens on $SOCKS_HOST:$SOCKS_PORT…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish ok verify "Готово! $_done, Xray работает с текущим конфигом." \
            "Done! $_done, Xray is running with the current config."
        return 0
    fi
    xp_service stop
    xp_finish failed verify "$_done, но Xray не заработал с текущим конфигом и остановлен. Причина — в журнале ниже и в разделе «Журнал Xray»." \
        "$_done, but Xray did not work with the current config and was stopped. The reason is in the log below and in the “Xray log” section."
    return 1
}

###########################################################################

# Вызывается только через trap — линтер 0.9 считает её недостижимой.
# shellcheck disable=SC2317
xp_on_signal() {
    xp_scout_stop
    rm -f "$CANDIDATE" "$RUN_DIR/xray-panel-check.$$.json" "$RUN_DIR/xray-panel-migrate.$$.json" \
        "$RUN_DIR/xray-panel-candidate.$JOB_ID-"*.json \
        "$RUN_DIR/xray-panel-scout.$JOB_ID".* "$RUN_DIR/xray-panel-sub-"*".$JOB_ID" \
        "$RUN_DIR/xray-panel-archive.$JOB_ID" "$RUN_DIR/xray-panel-update-out.$JOB_ID"
    rm -rf "$RUN_DIR/xray-panel-unpack.$JOB_ID"
    JOB_FINISHED=$(xp_now)
    xp_tr "Задача прервана. Проверьте состояние Xray на вкладке «Статус»." \
        "The task was interrupted. Check the Xray state on the “Status” tab."
    xp_state interrupted "$XP_CUR_STEP" "$XP_T"
    exit 1
}

JOB_STARTED=$(xp_now)

if [ "$JOB_KIND" = test-sync ]; then
    job_test_sync
    exit $?
fi

if [ "$XP_ROLE" = launch ]; then
    # Блокировка наша: записать состояние «в очереди» и передать дескриптор 9
    # фоновому воркеру. Воркер отвязан от stdin/stdout/stderr CGI-процесса
    # (иначе lighttpd ждал бы закрытия пайпа) и, если есть setsid, от его сессии.
    xp_state queued "" "$(xp_t "Задача поставлена в очередь…" "The task is queued…")"
    if command -v setsid >/dev/null 2>&1; then
        setsid "$SH_BIN" "$0" "$JOB_KIND" "$JOB_ID" worker </dev/null >/dev/null 2>&1 &
    else
        "$SH_BIN" "$0" "$JOB_KIND" "$JOB_ID" worker </dev/null >/dev/null 2>&1 &
    fi
    exit 0
fi

: >"$JOB_LOG"
chmod 600 "$JOB_LOG" 2>/dev/null
trap xp_on_signal HUP INT TERM
xp_log "Задача «$JOB_KIND» ($JOB_ID) запущена" \
    "Task “$JOB_KIND” ($JOB_ID) started"
# Журнал Xray обрезается и без фонового сторожа (LOG_GUARD_INTERVAL=0).
xp_log_trim

case $JOB_KIND in
    apply) job_apply ;;
    rollback-config) job_rollback_config ;;
    restart) job_restart ;;
    watchdog) job_watchdog ;;
    core-check) job_core_check ;;
    core-upgrade) job_core_upgrade ;;
    core-rollback) job_core_rollback ;;
    core-delete-backup) job_core_delete_backup ;;
    core-install) job_core_install ;;
    sub-set) job_sub_update staged ;;
    sub-update) job_sub_update stored ;;
    sub-delete) job_sub_delete ;;
    failover) job_failover ;;
    failback) job_failback ;;
    updates-check) job_updates_check ;;
    panel-upgrade) job_panel_upgrade ;;
    panel-rollback) job_panel_rollback ;;
    pkgs-upgrade) job_pkgs_upgrade ;;
esac
exit $?
