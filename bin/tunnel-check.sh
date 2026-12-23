#!/bin/sh
# tunnel-check.sh — проверка туннеля по кнопке «Проверить туннель».
#
# Три пробы параллельно. У первых двух — внешний IP и доступность контрольного URL:
#   iface — curl через интерфейс Proxy0 (t2s0): вся цепочка, как у клиентов;
#   socks — curl напрямую через SOCKS5 Xray: только Xray и сервер;
#   data  — проходит ли через SOCKS5 объём, а не только короткий ответ (xp_probe_data).
# Сравнение проб показывает, где обрыв. Никакого ICMP ping: SOCKS5 его не
# проксирует. Вывод — строки key=value, их разбирает app.lua.

# «sh job.sh» из каталога скрипта: в $0 нет «/».
case $0 in
    */*) XP_SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd) || XP_SELF_DIR=. ;;
    *) XP_SELF_DIR=$(pwd) ;;
esac
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$XP_SELF_DIR/common.sh"
xp_init

tc_probe() {
    _pfx=$1
    shift
    _ip=$("$CURL_BIN" -sS --max-time "$CHECK_TIMEOUT" "$@" "$CHECK_IP_URL" 2>/dev/null)
    _rc=$?
    printf '%s_ip_rc=%s\n' "$_pfx" "$_rc"
    _ip=$(printf '%s' "$_ip" | tr -d '\r\n ' | cut -c1-64)
    case $_ip in
        '' | *[!0-9A-Fa-f.:]*) ;;
        *) printf '%s_ip=%s\n' "$_pfx" "$_ip" ;;
    esac
    _res=$("$CURL_BIN" -sS --max-time "$CHECK_TIMEOUT" -o /dev/null -w '%{http_code} %{time_total}' "$@" "$CHECK_URL" 2>/dev/null)
    _rc=$?
    printf '%s_url_rc=%s\n' "$_pfx" "$_rc"
    _code=${_res%% *}
    _time=${_res#* }
    case $_code in '' | *[!0-9]*) _code=0 ;; esac
    case $_time in '' | *[!0-9.]*) _time= ;; esac
    printf '%s_http_code=%s\n' "$_pfx" "$_code"
    if [ -n "$_time" ]; then printf '%s_time=%s\n' "$_pfx" "$_time"; fi
}

_out_iface=$RUN_DIR/xray-panel-tc-iface.$$
_out_socks=$RUN_DIR/xray-panel-tc-socks.$$
_out_data=$RUN_DIR/xray-panel-tc-data.$$

tc_probe iface --interface "$PROXY_TUN_DEV" >"$_out_iface" &
_pid_iface=$!
tc_probe socks --socks5-hostname "$SOCKS_HOST:$SOCKS_PORT" >"$_out_socks" &
_pid_socks=$!
{
    xp_probe_data
    echo "data_rc=$?"
} >"$_out_data" &
_pid_data=$!
wait "$_pid_iface"
wait "$_pid_socks"
wait "$_pid_data"

cat "$_out_iface" "$_out_socks" "$_out_data"
rm -f "$_out_iface" "$_out_socks" "$_out_data"
