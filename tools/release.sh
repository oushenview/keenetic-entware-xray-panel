#!/bin/sh
# release.sh — собрать выпуск панели: архив и его описание для обновления кнопкой.
#
#   sh tools/release.sh [КАТАЛОГ]   — по умолчанию dist/ (он не попадает в git)
#
# Получается два файла: xray-panel-X.Y.Z.tar.gz и update.txt (формат — в lib/update.lua).
# Одинаковые исходники дают одинаковый архив. Опубликовать (после проверок и коммита):
#   gh release create vX.Y.Z dist/xray-panel-X.Y.Z.tar.gz dist/update.txt
# Панель на роутере берёт файлы из последнего выпуска (UPDATE_URL в panel.conf), поэтому
# в каждом выпуске должны быть оба.
#
# Запускается на компьютере разработчика, а не на роутере: нужны git, GNU tar и lua5.4.

set -eu
cd "$(dirname "$0")/.."
OUT=${1:-dist}
LUA=${LUA:-lua5.4}
NAME=keenetic-entware-xray-panel

fail() {
    echo "release: $*" >&2
    exit 1
}

VERSION=$(head -n 1 VERSION)
case $VERSION in
    '' | *[!0-9.]* | *.*.*.*) fail "в VERSION не X.Y.Z: $VERSION" ;;
    *.*.*) ;;
    *) fail "в VERSION не X.Y.Z: $VERSION" ;;
esac
grep -qx "M.VERSION = \"$VERSION\"" lib/app.lua || fail "M.VERSION в lib/app.lua не совпадает с VERSION ($VERSION)"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
"$LUA" tools/release-notes.lua CHANGELOG.md "$VERSION" >"$TMP/ru" || fail "нет описания версии в CHANGELOG.md"
"$LUA" tools/release-notes.lua CHANGELOG.en.md "$VERSION" >"$TMP/en" || fail "нет описания версии в CHANGELOG.en.md"
DATE=$(head -n 1 "$TMP/ru")
[ "$DATE" = "$(head -n 1 "$TMP/en")" ] || fail "даты версии в CHANGELOG.md и CHANGELOG.en.md разные"
[ "$(wc -l <"$TMP/ru")" = "$(wc -l <"$TMP/en")" ] || fail "в CHANGELOG.md и CHANGELOG.en.md разное число пунктов"

# Только то, что нужно установщику, и описание; тесты и документация остаются в git.
git ls-files -co --exclude-standard -- bin etc lib scripts www install.sh uninstall.sh VERSION \
    LICENSE README.md README.en.md CHANGELOG.md CHANGELOG.en.md >"$TMP/all" ||
    fail "список файлов берётся из git, а здесь его нет"
LC_ALL=C sort "$TMP/all" >"$TMP/files"
for f in install.sh VERSION lib/app.lua bin/job.sh www/index.html etc/S85xray-panel.in; do
    grep -qx "$f" "$TMP/files" || fail "в архив не попал $f"
done
mkdir -p "$OUT"
ARCHIVE=xray-panel-$VERSION.tar.gz
tar --format=ustar --owner=0 --group=0 --numeric-owner --mode='u=rwX,go=rX' --mtime="$DATE 00:00:00Z" \
    --transform "s,^,$NAME-$VERSION/," -cf "$TMP/a.tar" -T "$TMP/files"
gzip -n9 <"$TMP/a.tar" >"$OUT/$ARCHIVE"

{
    echo "version=$VERSION"
    echo "date=$DATE"
    echo "file=$ARCHIVE"
    echo "size=$(wc -c <"$OUT/$ARCHIVE" | tr -d ' ')"
    echo "sha256=$(sha256sum "$OUT/$ARCHIVE" | cut -d' ' -f1)"
    sed -e 1d -e 's/^/ru=/' "$TMP/ru"
    sed -e 1d -e 's/^/en=/' "$TMP/en"
} >"$OUT/update.txt"

# Свежая панель должна понять это описание.
MANIFEST=$OUT/update.txt "$LUA" -e '
    package.path = "lib/?.lua"
    local f = assert(io.open(os.getenv("MANIFEST"), "rb"))
    local m, err = require("update").parse_manifest(f:read("a"))
    if not m then io.stderr:write(err, "\n") os.exit(1) end' ||
    fail "панель не понимает $OUT/update.txt"

[ -z "$(git status --porcelain)" ] || echo "ВНИМАНИЕ: есть незакоммиченные изменения — для проверки годится, публиковать нельзя" >&2
echo "Собрано: $OUT/$ARCHIVE и $OUT/update.txt"
