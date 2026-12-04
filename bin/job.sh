#!/bin/sh
# job.sh — фоновые задачи панели (строгий POSIX sh / BusyBox ash).
#
# Запускается только из api.lua с фиксированными аргументами:
#     job.sh <тип> <id>        — запустить фоновую задачу (состояние —
#                                 в /tmp/xray-panel-job.json);
#     job.sh test-sync <id>    — синхронная проверка /tmp/xray-panel-test.<id>.json;
#     job.sh watchdog <id>     — перезапуск упавшего Xray (вызывает сторож
#                                 log-guard.sh, а не api.lua);
#     job.sh failover <id>     — поиск работающего сервера в подписке (тоже
#                                 от сторожа). Задачу sub-update запускают и
#                                 api.lua, и сторож (автообновление).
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
    sub-set | sub-update | sub-delete | failover) ;;
    *)
        echo "job.sh: неизвестная задача: $JOB_KIND" >&2
        exit 64
        ;;
esac

case $JOB_ID in
    '' | *[!a-z0-9-]*)
        echo "job.sh: некорректный идентификатор задачи" >&2
        exit 64
        ;;
esac
case $XP_ROLE in
    launch) ;;
    worker) [ "$JOB_KIND" != test-sync ] || exit 64 ;;
    *)
        echo "job.sh: неизвестный режим: $XP_ROLE" >&2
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
        echo "job.sh: не удалось открыть $LOCK_FILE" >&2
        exit 70
    fi
    if ! "$FLOCK_BIN" -w "$XP_LOCK_WAIT" 9; then
        [ "$JOB_KIND" = test-sync ] && echo "Сейчас выполняется другая операция — дождитесь её завершения."
        exit 75
    fi
fi

###########################################################################
# Проверка конфига без изменений системы
###########################################################################

job_test_sync() {
    if [ ! -s "$TEST_FILE" ]; then
        echo "Нет файла для проверки"
        return 2
    fi
    _out=$RUN_DIR/xray-panel-test.out.$$
    env "GOMEMLIMIT=$XRAY_GOMEMLIMIT" "GOGC=$XRAY_GOGC" "$XRAY_BIN" run -test -c "$TEST_FILE" >"$_out" 2>&1 9>&-
    _rc=$?
    xp_redact <"$_out"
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
    xp_running rollback "Новый конфиг не заработал — возвращаю предыдущий…"
    if [ "$_had_config" != 1 ] || [ ! -f "$XRAY_CONFIG.bak" ]; then
        mv -f "$XRAY_CONFIG" "$XRAY_CONFIG.failed" 2>/dev/null
        xp_service stop
        xp_finish failed rollback "Xray не запустился с новым конфигом, а предыдущего конфига не было. Новый конфиг отложен в config.json.failed."
        return 1
    fi
    if ! xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
        xp_finish critical rollback "Не удалось вернуть предыдущий конфиг из config.json.bak. Нужна ручная проверка."
        return 1
    fi
    xp_service restart
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish rolled_back rollback "Новый конфиг не заработал (Xray не запустился или не открыл порт), поэтому автоматически возвращён предыдущий. Туннель работает как раньше."
        return 1
    fi
    xp_finish critical rollback "Откат не помог: Xray не запускается и с предыдущим конфигом. Посмотрите журнал ниже и проверьте ядро на вкладке «Обновление ядра»."
    return 1
}

job_apply() {
    xp_steps "test backup replace restart verify"
    xp_running test "Проверяю новый конфиг (xray run -test)…"
    if [ ! -s "$CANDIDATE" ]; then
        xp_finish failed test "Не найден подготовленный конфиг. Повторите применение."
        return 1
    fi
    chmod 600 "$CANDIDATE"
    if ! xp_xray_test "$CANDIDATE"; then
        rm -f "$CANDIDATE"
        xp_finish failed test "Xray отклонил новый конфиг — рабочий конфиг не тронут. Причина — в журнале ниже."
        return 1
    fi

    xp_running backup "Сохраняю резервную копию текущего конфига…"
    _had=0
    if [ -f "$XRAY_CONFIG" ]; then
        _had=1
        if ! xp_copy_secure "$XRAY_CONFIG" "$XRAY_CONFIG.bak"; then
            rm -f "$CANDIDATE"
            xp_finish failed backup "Не удалось сохранить резервную копию — ничего не изменено."
            return 1
        fi
    fi

    xp_running replace "Записываю новый конфиг…"
    if ! xp_install_config "$CANDIDATE" "$XRAY_CONFIG"; then
        rm -f "$CANDIDATE"
        xp_finish failed replace "Не удалось записать конфиг — ничего не изменено."
        return 1
    fi
    rm -f "$CANDIDATE"

    xp_running restart "Перезапускаю Xray…"
    xp_service restart

    xp_running verify "Проверяю, что Xray запустился и слушает $SOCKS_HOST:$SOCKS_PORT…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish ok verify "Готово: новый конфиг применён, Xray работает."
        return 0
    fi
    apply_rollback "$_had"
}

job_rollback_config() {
    xp_steps "test swap restart verify"
    if [ ! -f "$XRAY_CONFIG.bak" ]; then
        xp_finish failed test "Резервной копии конфига нет."
        return 1
    fi
    xp_running test "Проверяю резервную копию конфига (xray run -test)…"
    if ! xp_xray_test "$XRAY_CONFIG.bak"; then
        xp_finish failed test "Резервная копия не проходит проверку Xray — текущий конфиг не тронут."
        return 1
    fi

    xp_running swap "Меняю местами текущий и предыдущий конфиг…"
    _prev=$RUN_DIR/xray-panel-prev.json
    _had=0
    if [ -f "$XRAY_CONFIG" ]; then
        _had=1
        if ! cp "$XRAY_CONFIG" "$_prev"; then
            xp_finish failed swap "Не удалось сохранить текущий конфиг — ничего не изменено."
            return 1
        fi
        chmod 600 "$_prev"
    fi
    if ! xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
        rm -f "$_prev"
        xp_finish failed swap "Не удалось записать конфиг — ничего не изменено."
        return 1
    fi

    xp_running restart "Перезапускаю Xray…"
    xp_service restart
    xp_running verify "Проверяю работу Xray…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        if [ "$_had" = 1 ]; then
            xp_copy_secure "$_prev" "$XRAY_CONFIG.bak"
        fi
        rm -f "$_prev"
        xp_finish ok verify "Предыдущий конфиг возвращён и работает. Тот, что был до него, сохранён как резервная копия — можно переключиться обратно."
        return 0
    fi

    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Предыдущий конфиг не заработал — возвращаю текущий…"
    if [ "$_had" = 1 ] && xp_install_config "$_prev" "$XRAY_CONFIG"; then
        rm -f "$_prev"
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            xp_finish rolled_back rollback "Предыдущий конфиг не заработал, поэтому оставлен текущий. Туннель работает как раньше."
            return 1
        fi
    fi
    rm -f "$_prev"
    xp_finish critical rollback "Xray не запускается ни с одним из конфигов. Посмотрите журнал ниже."
    return 1
}

job_restart() {
    xp_steps "restart verify"
    xp_running restart "Перезапускаю Xray…"
    xp_service restart
    xp_running verify "Проверяю работу Xray…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish ok verify "Xray перезапущен и работает."
        return 0
    fi
    xp_finish failed verify "Xray не запустился после перезапуска. Посмотрите журнал ниже и раздел «Логи Xray»."
    return 1
}

# Перезапуск от сторожа (log-guard.sh): Xray упал или не слушает порт.
job_watchdog() {
    xp_steps "restart verify"
    xp_running restart "Сторож: Xray не работал — перезапускаю…"
    xp_service restart
    xp_running verify "Проверяю работу Xray…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish ok verify "Сторож перезапустил Xray — он снова работает."
        return 0
    fi
    xp_finish failed verify "Сторож перезапустил Xray, но он не заработал. Причина — в журнале ниже и в разделе «Журнал Xray»."
    return 1
}

###########################################################################
# Подписка (данные разбирает и хранит bin/sub.lua — lib/sub.lua)
###########################################################################

# Скачать подписку и сохранить список серверов. $1: stored — по сохранённому
# адресу, staged — по новому адресу из файла задачи ($CANDIDATE, его пишет
# api.lua). Строки вывода sub.lua — в журнал, последняя — итог.
job_sub_update() {
    xp_steps "download save"
    xp_running download "Скачиваю подписку…"
    _su_out=$RUN_DIR/xray-panel-sub-out.$JOB_ID
    "$LUA_BIN" "$XP_SELF_DIR/sub.lua" update "$JOB_ID" "$1" </dev/null >"$_su_out" 2>&1 9>&-
    _su_rc=$?
    rm -f "$CANDIDATE"
    # Строки журнала (кроме последней — это итог) — с отметкой времени, как остальные.
    sed '$d' "$_su_out" | xp_redact | while IFS= read -r _su_line; do xp_log "$_su_line"; done
    _su_msg=$(tail -n 1 "$_su_out" | xp_redact)
    rm -f "$_su_out"
    if [ "$_su_rc" -eq 0 ]; then
        xp_running save "Список серверов сохранён"
        chmod 600 "$SUB_FILE" 2>/dev/null
        xp_finish ok save "$_su_msg"
        return 0
    fi
    xp_finish failed download "${_su_msg:-Не удалось обновить подписку.}"
    return 1
}

job_sub_delete() {
    xp_steps "delete"
    xp_running delete "Удаляю подписку…"
    rm -f "$SUB_FILE" "$SUB_PREFS" "$SUB_ACTIVE" "$SUB_STATE" "$FAILOVER_STATE"
    if [ -f "$SUB_FILE" ]; then
        xp_finish failed delete "Не удалось удалить файл подписки $SUB_FILE."
        return 1
    fi
    xp_finish ok delete "Подписка удалена. Текущий сервер продолжает работать."
}

fo_cleanup() {
    rm -f "$RUN_DIR/xray-panel-candidate.$JOB_ID-"*.json "$RUN_DIR/xray-panel-failover.$JOB_ID"
}

# Сервер не отвечает (так решил сторож): перебрать серверы подписки по порядку
# (кандидатов и их конфиги готовит sub.lua candidates). Каждый — проверка
# Xray, запуск и проверка, что через сервер открываются сайты. Ни один
# не заработал — вернуть прежний конфиг.
job_failover() {
    xp_steps "select switch probe"
    xp_running select "Выбираю сервер из подписки…"
    _fo_list=$RUN_DIR/xray-panel-failover.$JOB_ID
    if ! "$LUA_BIN" "$XP_SELF_DIR/sub.lua" candidates "$JOB_ID" </dev/null >"$_fo_list" 2>>"$JOB_LOG" 9>&-; then
        _fo_msg=$(head -n 1 "$_fo_list")
        fo_cleanup
        xp_finish failed select "Переключить сервер нельзя: ${_fo_msg:-нет данных о подписке}."
        return 1
    fi
    _fo_total=$(grep -c . "$_fo_list")
    _fo_i=0
    _fo_backed=0
    while [ "$_fo_i" -lt "$_fo_total" ]; do
        _fo_i=$((_fo_i + 1))
        # Строка: номер<TAB>ключ<TAB>название (без управляющих символов).
        _fo_line=$(sed -n "${_fo_i}p" "$_fo_list")
        _fo_n=${_fo_line%%"$XP_TAB"*}
        _fo_rest=${_fo_line#*"$XP_TAB"}
        _fo_key=${_fo_rest%%"$XP_TAB"*}
        _fo_name=${_fo_rest#*"$XP_TAB"}
        case $_fo_n in '' | *[!0-9]*) continue ;; esac
        _fo_cand=$RUN_DIR/xray-panel-candidate.$JOB_ID-$_fo_n.json
        xp_running switch "Пробую сервер «$_fo_name» ($_fo_i из $_fo_total)…"
        if ! xp_xray_test "$_fo_cand"; then
            xp_log "Xray отклонил конфиг сервера «$_fo_name» — пропускаю"
            continue
        fi
        if [ "$_fo_backed" = 0 ]; then
            if [ -f "$XRAY_CONFIG" ] && ! xp_copy_secure "$XRAY_CONFIG" "$XRAY_CONFIG.bak"; then
                fo_cleanup
                xp_finish failed switch "Не удалось сохранить резервную копию конфига — ничего не изменено."
                return 1
            fi
            _fo_backed=1
        fi
        if ! xp_install_config "$_fo_cand" "$XRAY_CONFIG"; then
            xp_log "Не удалось записать конфиг сервера «$_fo_name»"
            break
        fi
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            xp_running probe "Проверяю, что через сервер «$_fo_name» открываются сайты…"
            if xp_probe_socks; then
                "$LUA_BIN" "$XP_SELF_DIR/sub.lua" activate "$_fo_key" </dev/null >/dev/null 2>>"$JOB_LOG" 9>&-
                fo_cleanup
                xp_guard_event "автопереключение: переключился на сервер «$_fo_name» — сайты открываются"
                xp_finish ok probe "Переключился на сервер «$_fo_name»: через него открываются сайты. Прежний конфиг сохранён как резервная копия."
                return 0
            fi
        fi
        xp_log "Сервер «$_fo_name» не заработал"
    done
    fo_cleanup
    if [ "$_fo_backed" = 0 ]; then
        xp_finish failed switch "Xray не принял конфиг ни одного сервера подписки — текущий конфиг не тронут."
        return 1
    fi
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Ни один сервер не заработал — возвращаю прежний…"
    if [ -f "$XRAY_CONFIG.bak" ] && xp_install_config "$XRAY_CONFIG.bak" "$XRAY_CONFIG"; then
        xp_service restart
        if xp_wait_healthy "$APPLY_TIMEOUT"; then
            xp_guard_event "автопереключение: ни один сервер подписки не заработал — оставлен прежний"
            xp_finish rolled_back rollback "Ни один сервер подписки не заработал, поэтому оставлен прежний. Возможно, дело не в серверах: проверьте подписку у провайдера."
            return 1
        fi
    fi
    xp_guard_event "автопереключение: не удалось вернуть прежний конфиг — нужна ручная проверка"
    xp_finish critical rollback "Не удалось вернуть прежний конфиг: Xray с ним не запускается. Посмотрите журнал ниже."
    return 1
}

###########################################################################
# Ядро xray-core
###########################################################################

job_core_check() {
    xp_steps "update compare"
    xp_running update "Обновляю списки пакетов (opkg update)…"
    if ! xp_run "$OPKG_BIN" update; then
        xp_finish failed update "opkg update завершился с ошибкой. Проверьте интернет на самом роутере."
        return 1
    fi
    xp_running compare "Сравниваю версии…"
    _inst=$(xp_opkg_installed)
    _avail=$(xp_opkg_available)
    if [ -z "$_inst" ] && ! xp_pkg_listed xray-core; then
        _cand=$(xp_opkg_candidate)
        xp_write_core_check "" "$_cand" missing
        if [ -f "$XRAY_BIN" ]; then
            xp_finish ok compare "Пакета xray-core нет в opkg: ядро $XRAY_BIN поставлено другим способом. Панель обновляет только пакет xray-core${_cand:+ (в Entware сейчас версия $_cand)}."
        else
            xp_finish ok compare "Ядро Xray не установлено${_cand:+ — в Entware доступна версия $_cand}. Установите его кнопкой «Установить ядро»."
        fi
        return 0
    fi
    xp_write_core_check "$_inst" "$_avail"
    if [ -n "$_avail" ]; then
        xp_finish ok compare "Доступна новая версия xray-core: $_avail (установлена ${_inst:-неизвестно})."
    else
        xp_finish ok compare "Установлена последняя версия xray-core (${_inst:-неизвестно})."
    fi
    return 0
}

# Откат ядра после неудачного обновления.
core_rollback() {
    _reason=$1
    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Откатываю ядро: $_reason…"
    xp_service stop
    if ! mv -f "$XRAY_BIN.bak" "$XRAY_BIN"; then
        xp_finish critical rollback "Обновление не удалось ($_reason), и не получилось вернуть xray.bak. Нужна ручная проверка."
        return 1
    fi
    core_restore_files
    xp_forget_versions
    xp_service start
    if xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        xp_finish rolled_back rollback "Обновление не удалось ($_reason). Возвращена предыдущая версия ядра — Xray работает. opkg может показывать новую версию как установленную, хотя работает прежняя."
        return 1
    fi
    xp_finish critical rollback "Обновление не удалось ($_reason), и предыдущая версия ядра тоже не запустилась. Нужна ручная проверка."
    return 1
}

# Вернуть S24xray и config.json, если opkg их изменил.
core_restore_files() {
    if [ -f "$RUN_DIR/xray-panel-init.saved" ] && [ "$(xp_md5 "$XRAY_INIT")" != "$_init_sum" ]; then
        cp -p "$RUN_DIR/xray-panel-init.saved" "$XRAY_INIT"
        xp_log "opkg изменил $XRAY_INIT — восстановлена ваша версия (с лимитами памяти)"
    fi
    if [ -f "$RUN_DIR/xray-panel-config.saved" ] && [ "$(xp_md5 "$XRAY_CONFIG")" != "$_cfg_sum" ]; then
        xp_install_config "$RUN_DIR/xray-panel-config.saved" "$XRAY_CONFIG"
        xp_log "opkg изменил $XRAY_CONFIG — восстановлен рабочий конфиг"
    fi
}

core_cleanup() {
    rm -f "$RUN_DIR/xray-panel-init.saved" "$RUN_DIR/xray-panel-config.saved"
}

job_core_upgrade() {
    xp_steps "prepare install check restart verify"
    if [ ! -f "$XRAY_BIN" ]; then
        xp_finish failed prepare "Ядро Xray не установлено ($XRAY_BIN нет) — установите его кнопкой «Установить ядро»."
        return 1
    fi
    xp_running prepare "Проверяю наличие обновления (opkg update)…"
    if ! xp_run "$OPKG_BIN" update; then
        xp_finish failed prepare "opkg update завершился с ошибкой. Проверьте интернет на самом роутере."
        return 1
    fi
    _old=$(xp_opkg_installed)
    _new=$(xp_opkg_available)
    if [ -z "$_old" ] && ! xp_pkg_listed xray-core; then
        xp_finish failed prepare "Пакета xray-core нет в opkg: ядро $XRAY_BIN поставлено другим способом, и обновить его через opkg нельзя. Обновляйте его тем же способом, каким ставили."
        return 1
    fi
    if [ -z "$_new" ]; then
        xp_write_core_check "$_old" ""
        xp_finish ok prepare "Установлена последняя версия xray-core (${_old:-неизвестно}) — обновлять нечего."
        return 0
    fi

    _size_kb=$(($(wc -c <"$XRAY_BIN") / 1024))
    _need_kb=$((UPGRADE_MIN_FREE_MB * 1024))
    [ "$_need_kb" -lt $((_size_kb * 3)) ] && _need_kb=$((_size_kb * 3))
    _free_kb=$(xp_free_kb "${XRAY_BIN%/*}")
    case $_free_kb in '' | *[!0-9]*) _free_kb=0 ;; esac
    if [ "$_free_kb" -lt "$_need_kb" ]; then
        xp_finish failed prepare "Недостаточно места на накопителе: свободно $((_free_kb / 1024)) МБ, нужно $((_need_kb / 1024)) МБ."
        return 1
    fi

    xp_running prepare "Сохраняю копию текущего ядра (xray.bak)…"
    _init_sum=$(xp_md5 "$XRAY_INIT")
    _cfg_sum=$(xp_md5 "$XRAY_CONFIG")
    [ -f "$XRAY_INIT" ] && cp -p "$XRAY_INIT" "$RUN_DIR/xray-panel-init.saved"
    [ -f "$XRAY_CONFIG" ] && cp "$XRAY_CONFIG" "$RUN_DIR/xray-panel-config.saved"
    if ! xp_copy_bin "$XRAY_BIN" "$XRAY_BIN.bak"; then
        core_cleanup
        xp_finish failed prepare "Не удалось сохранить копию ядра — обновление отменено, ничего не изменено."
        return 1
    fi
    _old_sum=$(xp_md5 "$XRAY_BIN")

    xp_running install "Скачиваю и устанавливаю xray-core $_new (только этот пакет)…"
    mkdir -p "$OPKG_TMP_DIR" 2>/dev/null
    if ! xp_run "$OPKG_BIN" --tmp-dir "$OPKG_TMP_DIR" upgrade xray-core; then
        if tail -n 20 "$JOB_LOG" | grep -qi 'lock'; then
            core_rollback "opkg занят другим процессом"
        else
            core_rollback "opkg не смог установить пакет"
        fi
        core_cleanup
        return 1
    fi
    core_restore_files
    xp_forget_versions
    if [ "$(xp_md5 "$XRAY_BIN")" = "$_old_sum" ]; then
        core_cleanup
        xp_finish failed install "opkg завершился без ошибок, но бинарник не изменился. Обновление не установлено; резервная копия совпадает с текущим ядром."
        return 1
    fi

    xp_running check "Проверяю новое ядро (xray version и xray run -test)…"
    if ! xp_run "$XRAY_BIN" version; then
        core_rollback "новое ядро не запускается на этом роутере"
        core_cleanup
        return 1
    fi
    if ! xp_xray_test "$XRAY_CONFIG"; then
        core_rollback "новое ядро не принимает текущий конфиг"
        core_cleanup
        return 1
    fi

    xp_running restart "Перезапускаю Xray с новым ядром…"
    xp_service restart

    xp_running verify "Проверяю работу нового ядра (запуск до $UPGRADE_TIMEOUT с, наблюдение $UPGRADE_SOAK с)…"
    if ! xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        core_rollback "Xray с новым ядром не запустился"
        core_cleanup
        return 1
    fi
    if ! xp_soak "$UPGRADE_SOAK"; then
        core_rollback "Xray с новым ядром упал в первые секунды работы"
        core_cleanup
        return 1
    fi
    core_cleanup
    _inst=$(xp_opkg_installed)
    xp_write_core_check "${_inst:-$_new}" ""
    xp_finish ok verify "Готово: xray-core обновлён до ${_inst:-$_new}. Предыдущая версия сохранена в xray.bak."
    return 0
}

job_core_rollback() {
    xp_steps "check swap restart verify"
    if [ ! -f "$XRAY_BIN.bak" ]; then
        xp_finish failed check "Резервной копии ядра (xray.bak) нет."
        return 1
    fi
    xp_running check "Проверяю резервное ядро…"
    if ! xp_run "$XRAY_BIN.bak" version; then
        xp_finish failed check "Резервная копия ядра не запускается — текущее ядро не тронуто."
        return 1
    fi
    if ! xp_xray_test "$XRAY_CONFIG" "$XRAY_BIN.bak"; then
        xp_finish failed check "Резервное ядро не принимает текущий конфиг — текущее ядро не тронуто."
        return 1
    fi

    xp_running swap "Меняю ядро на резервную версию…"
    xp_service stop
    if ! mv -f "$XRAY_BIN" "$XRAY_BIN.prev"; then
        xp_service start
        xp_finish failed swap "Не удалось переименовать текущее ядро — ничего не изменено."
        return 1
    fi
    if ! mv -f "$XRAY_BIN.bak" "$XRAY_BIN"; then
        mv -f "$XRAY_BIN.prev" "$XRAY_BIN"
        xp_service start
        xp_finish failed swap "Не удалось подставить резервное ядро — ничего не изменено."
        return 1
    fi
    xp_forget_versions

    xp_running restart "Запускаю Xray с резервным ядром…"
    xp_service start
    xp_running verify "Проверяю работу Xray…"
    if xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        mv -f "$XRAY_BIN.prev" "$XRAY_BIN.bak"
        xp_finish ok verify "Ядро переключено на резервную версию. Прежнее ядро сохранено как резервное — можно переключиться обратно."
        return 0
    fi

    XP_FAILED_STEP=$XP_CUR_STEP
    xp_steps_add rollback
    xp_running rollback "Резервное ядро не заработало — возвращаю прежнее…"
    xp_service stop
    mv -f "$XRAY_BIN" "$XRAY_BIN.bak"
    mv -f "$XRAY_BIN.prev" "$XRAY_BIN"
    xp_forget_versions
    xp_service start
    if xp_wait_healthy "$UPGRADE_TIMEOUT"; then
        xp_finish rolled_back rollback "Резервное ядро не заработало, поэтому оставлено прежнее. Xray работает."
        return 1
    fi
    xp_finish critical rollback "Xray не запускается ни с одним ядром. Нужна ручная проверка."
    return 1
}

job_core_delete_backup() {
    xp_steps "delete"
    xp_running delete "Удаляю резервную копию ядра…"
    if rm -f "$XRAY_BIN.bak"; then
        xp_forget_versions
        xp_finish ok delete "Резервная копия ядра удалена."
        return 0
    fi
    xp_finish failed delete "Не удалось удалить xray.bak."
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
    xp_running prepare "Проверяю, что уже установлено…"
    if [ "$_need_bin" = 0 ] && [ "$_need_init" = 0 ]; then
        xp_finish ok prepare "Ядро и скрипт автозапуска уже установлены — делать ничего не нужно."
        return 0
    fi
    if _pid=$(xp_xray_pid); then
        if [ "$_need_bin" = 1 ]; then
            xp_finish failed prepare "Xray уже работает (PID $_pid), но не из $XRAY_BIN. Укажите правильный путь в XRAY_BIN в panel.conf панели — второе ядро панель ставить не будет."
        else
            xp_finish failed prepare "Xray уже работает (PID $_pid), но скрипта $XRAY_INIT нет — значит, его запускает что-то другое. Чтобы не получилось два Xray, панель не создаёт скрипт сама: укажите ваш скрипт в XRAY_INIT в panel.conf панели."
        fi
        return 1
    fi
    if [ "$_need_init" = 1 ]; then
        _others=$(xp_other_xray_inits)
        if [ -n "$_others" ]; then
            xp_finish failed prepare "Xray уже запускается скриптом ${_others% } в ${XRAY_INIT%/*}. Чтобы не получилось два Xray, панель не создаёт ${XRAY_INIT##*/}: укажите этот скрипт в XRAY_INIT в panel.conf панели."
            return 1
        fi
    fi

    if [ "$_need_bin" = 1 ]; then
        xp_running prepare "Обновляю списки пакетов (opkg update)…"
        if ! xp_run "$OPKG_BIN" update; then
            xp_finish failed prepare "opkg update завершился с ошибкой. Проверьте интернет на самом роутере."
            return 1
        fi
        _free_kb=$(xp_free_kb "${XRAY_BIN%/*}")
        case $_free_kb in '' | *[!0-9]*) _free_kb=0 ;; esac
        if [ "$_free_kb" -lt $((UPGRADE_MIN_FREE_MB * 1024)) ]; then
            xp_finish failed prepare "Недостаточно места на накопителе: свободно $((_free_kb / 1024)) МБ, нужно $UPGRADE_MIN_FREE_MB МБ."
            return 1
        fi

        xp_running install "Скачиваю и устанавливаю xray-core (только этот пакет, около 11 МБ)…"
        mkdir -p "$OPKG_TMP_DIR" 2>/dev/null
        if ! xp_run "$OPKG_BIN" --tmp-dir "$OPKG_TMP_DIR" install xray-core; then
            if tail -n 20 "$JOB_LOG" | grep -qi 'lock'; then
                xp_finish failed install "opkg занят другим процессом — повторите через пару минут."
            else
                xp_finish failed install "opkg не смог установить xray-core. Причина — в журнале ниже; проверьте интернет на самом роутере."
            fi
            return 1
        fi
        xp_forget_versions

        xp_running check "Проверяю ядро (xray version)…"
        if [ ! -f "$XRAY_BIN" ]; then
            xp_finish failed check "opkg завершился без ошибок, но $XRAY_BIN не появился. Проверьте XRAY_BIN в panel.conf панели."
            return 1
        fi
        if ! xp_run "$XRAY_BIN" version; then
            XP_FAILED_STEP=$XP_CUR_STEP
            xp_steps_add rollback
            xp_running rollback "Ядро не запускается на этом роутере — удаляю пакет…"
            if xp_run "$OPKG_BIN" remove xray-core; then
                xp_forget_versions
                xp_finish rolled_back rollback "Установленное ядро не запускается на этом роутере, поэтому пакет удалён — всё как было. Причина — в журнале ниже."
            else
                xp_finish failed rollback "Установленное ядро не запускается на этом роутере, а удалить пакет не получилось. Удалите вручную: opkg remove xray-core"
            fi
            return 1
        fi
    fi

    [ -d "${XRAY_CONFIG%/*}" ] || mkdir -p "${XRAY_CONFIG%/*}"
    if [ "$_need_init" = 1 ]; then
        xp_running init "Создаю скрипт автозапуска $XRAY_INIT (с лимитами памяти)…"
        if ! xp_write_init; then
            xp_finish failed init "Не удалось создать скрипт автозапуска $XRAY_INIT. Причина — в журнале ниже."
            return 1
        fi
        xp_log "Создан $XRAY_INIT: GOMEMLIMIT=$XRAY_GOMEMLIMIT, GOGC=$XRAY_GOGC, конфиги из ${XRAY_CONFIG%/*}"
    fi

    if [ "$_need_bin" = 1 ] && [ "$_need_init" = 1 ]; then
        _done="Ядро и скрипт автозапуска установлены"
    elif [ "$_need_bin" = 1 ]; then
        _done="Ядро установлено"
    else
        _done="Скрипт автозапуска создан"
    fi
    if [ ! -f "$XRAY_CONFIG" ]; then
        xp_finish ok "$XP_CUR_STEP" "$_done. Осталось вставить ссылку vless:// на вкладке «Конфиг» — панель соберёт конфиг и запустит Xray. Затем настройте Proxy0 в Keenetic (инструкция — в README)."
        return 0
    fi

    xp_running test "Проверяю текущий конфиг (xray run -test)…"
    if ! xp_xray_test "$XRAY_CONFIG"; then
        xp_finish failed test "$_done, но текущий конфиг не проходит проверку Xray, поэтому Xray не запускался. Вставьте ссылку заново на вкладке «Конфиг» или исправьте конфиг — причина в журнале ниже."
        return 1
    fi
    xp_running restart "Запускаю Xray с текущим конфигом…"
    xp_service restart
    xp_running verify "Проверяю, что Xray запустился и слушает $SOCKS_HOST:$SOCKS_PORT…"
    if xp_wait_healthy "$APPLY_TIMEOUT"; then
        xp_finish ok verify "Готово! $_done, Xray работает с текущим конфигом."
        return 0
    fi
    xp_service stop
    xp_finish failed verify "$_done, но Xray не заработал с текущим конфигом и остановлен. Причина — в журнале ниже и в разделе «Логи Xray»."
    return 1
}

###########################################################################

# Вызывается только через trap — линтер 0.9 считает её недостижимой.
# shellcheck disable=SC2317
xp_on_signal() {
    rm -f "$CANDIDATE" "$RUN_DIR/xray-panel-check.$$.json" "$RUN_DIR/xray-panel-candidate.$JOB_ID-"*.json \
        "$RUN_DIR/xray-panel-failover.$JOB_ID" "$RUN_DIR/xray-panel-sub-"*".$JOB_ID"
    JOB_FINISHED=$(xp_now)
    xp_state interrupted "$XP_CUR_STEP" "Задача прервана. Проверьте состояние Xray на вкладке «Статус»."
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
    xp_state queued "" "Задача поставлена в очередь…"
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
xp_log "Задача «$JOB_KIND» ($JOB_ID) запущена"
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
esac
exit $?
