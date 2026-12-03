#!/bin/sh
# fetch-xray.sh — скачать настоящий Xray (linux x86_64) для проверки
# сгенерированных панелью конфигов командой `xray run -test`.
# Только для тестов на компьютере разработчика / в CI, не для роутера.
#
#   sh tests/tools/fetch-xray.sh        — печатает путь к бинарнику
#
# Версия закреплена, контрольная сумма записана здесь же: подмена архива
# на сервере не пройдёт незамеченной. Кэш — tests/.cache (не в git).

XRAY_TEST_VERSION=v26.10.31
XRAY_TEST_SHA256=e4bd9119f50ae7c41658b1abd0679ae06f98bd864a2907ff33f2f2cf7081b214

REPO=$(cd "$(dirname "$0")/../.." && pwd)
CACHE=$REPO/tests/.cache/xray-$XRAY_TEST_VERSION
BIN=$CACHE/xray

if [ -x "$BIN" ]; then
    echo "$BIN"
    exit 0
fi

case $(uname -m) in
    x86_64 | amd64) ;;
    *)
        echo "fetch-xray.sh: поддерживается только x86_64" >&2
        exit 77
        ;;
esac
for c in curl unzip sha256sum; do
    command -v "$c" >/dev/null 2>&1 || { echo "fetch-xray.sh: нужен $c" >&2; exit 77; }
done

URL=https://github.com/XTLS/Xray-core/releases/download/$XRAY_TEST_VERSION/Xray-linux-64.zip
TMP=$CACHE.tmp.$$
rm -rf "$TMP"
mkdir -p "$TMP" || exit 1
trap 'rm -rf "$TMP"' EXIT

if ! curl -fsSL --retry 3 --max-time 180 -o "$TMP/xray.zip" "$URL"; then
    echo "fetch-xray.sh: не удалось скачать $URL" >&2
    exit 77
fi
SUM=$(sha256sum "$TMP/xray.zip" | cut -d' ' -f1)
if [ "$SUM" != "$XRAY_TEST_SHA256" ]; then
    echo "fetch-xray.sh: контрольная сумма не совпала (получено $SUM)" >&2
    exit 1
fi
mkdir -p "$TMP/x" && unzip -q -o "$TMP/xray.zip" xray -d "$TMP/x" || exit 1
chmod 755 "$TMP/x/xray"
rm -rf "$CACHE"
mkdir -p "$(dirname "$CACHE")"
mv "$TMP/x" "$CACHE" || exit 1
echo "$BIN"
