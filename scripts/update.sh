#!/bin/sh
# update.sh — обновление по SSH: те же задачи, что у кнопок на вкладке «Обновления»
# (bin/job.sh), с журналом в терминале.
#
#   sh /opt/share/xray-panel/scripts/update.sh        — обновить панель
#   … update.sh --file АРХИВ   — поставить версию из файла xray-panel-X.Y.Z.tar.gz
#                                (если у роутера нет доступа к сайту с выпусками)
#   … update.sh --rollback     — вернуть прежнюю версию панели
#   … update.sh --packages     — обновить пакеты панели (lighttpd, lua5.4, curl…)
#   … update.sh --check        — только узнать, что можно обновить
#
# Коды выхода: 0 — готово (или обновлять нечего), 1 — не удалось, 75 — идёт другая
# операция панели.
# shellcheck disable=SC1111

case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}/../bin" 2>/dev/null && pwd) || exit 1 ;;
    *) XP_SELF_DIR=$(cd ../bin 2>/dev/null && pwd) || exit 1 ;;
esac
# Настройки — той панели, в каталоге которой лежит этот файл (install.sh --root).
case $XP_SELF_DIR in
    */share/xray-panel/bin)
        : "${XRAY_PANEL_CONF:=${XP_SELF_DIR%/share/xray-panel/bin}/etc/xray-panel/panel.conf}"
        export XRAY_PANEL_CONF
        ;;
esac
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../bin/common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

usage() {
    if [ "$XP_LANG" = en ]; then
        cat <<'EOT'
Usage: sh update.sh [option]

  (no option)      update the panel to the latest release
  --file ARCHIVE   install the version from the file xray-panel-X.Y.Z.tar.gz
  --rollback       go back to the previous panel version
  --packages       upgrade the panel packages (lighttpd, lua5.4, curl and others)
  --check          only find out what can be updated
EOT
        return 0
    fi
    cat <<'EOT'
Использование: sh update.sh [параметр]

  (без параметра)  обновить панель до последней версии
  --file АРХИВ     поставить версию из файла xray-panel-X.Y.Z.tar.gz
  --rollback       вернуть прежнюю версию панели
  --packages       обновить пакеты панели (lighttpd, lua5.4, curl и другие)
  --check          только узнать, что можно обновить
EOT
}

fail() {
    echo "update: $(xp_t "$@")" >&2
    exit 1
}

KIND=panel-upgrade
FILE=""
case ${1:-} in
    '') ;;
    --file)
        FILE=${2:-}
        [ -f "$FILE" ] || fail "нет файла с архивом: ${FILE:-не указан}" "no archive file: ${FILE:-not given}"
        ;;
    --rollback) KIND=panel-rollback ;;
    --packages) KIND=pkgs-upgrade ;;
    --check) KIND=updates-check ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        usage >&2
        exit 1
        ;;
esac

ID=ssh-$(xp_now)
ARCHIVE=$RUN_DIR/xray-panel-archive.$ID
[ -z "$FILE" ] || cp "$FILE" "$ARCHIVE" || fail "не удалось скопировать архив в $RUN_DIR" "could not copy the archive to $RUN_DIR"

"$SH_BIN" "$XP_SELF_DIR/job.sh" "$KIND" "$ID"
rc=$?
if [ "$rc" != 0 ]; then
    rm -f "$ARCHIVE"
    if [ "$rc" = 75 ]; then
        xp_t "Сейчас выполняется другая операция панели — повторите, когда она закончится." \
            "Another panel operation is in progress: try again when it finishes."
        echo
    fi
    exit "$rc"
fi

# Показывать журнал, пока задача держит блокировку. В журнале может ещё лежать прошлая
# задача: своя начинается со строки со своим номером.
shown=0
show_log() {
    grep -q "($ID)" "$JOB_LOG" 2>/dev/null || return 0
    _total=$(wc -l <"$JOB_LOG" | tr -d ' ')
    [ "$_total" -gt "$shown" ] || return 0
    sed -n "$((shown + 1)),${_total}p" "$JOB_LOG"
    shown=$_total
}
while ! "$FLOCK_BIN" -n -s "$LOCK_FILE" true 2>/dev/null; do
    show_log
    sleep 1
done
show_log
grep -q '"status":"ok"' "$JOB_STATE" 2>/dev/null
