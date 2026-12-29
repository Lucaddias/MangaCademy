#!/usr/bin/env bash
# Mede um .app Release (do `build` ou de dentro do .xcarchive) e acusa regressões de tamanho.
#
# Uso: tools/app_size.sh <MihonReader.app> [limite da fatia arm64 em bytes]
# Com o limite, sai com erro se a fatia passar dele ou se sobrar cobertura/símbolos de depuração no binário.
set -euo pipefail

APP="${1:?uso: tools/app_size.sh <MihonReader.app> [limite arm64]}"
LIMIT="${2:-}"
BIN="$APP/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"
[ -f "$BIN" ] || BIN="$APP/MihonReader"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ARCHS="$(lipo -archs "$BIN")"
if [ "$ARCHS" = arm64 ]; then cp "$BIN" "$TMP/arm64"; else lipo "$BIN" -thin arm64 -output "$TMP/arm64"; fi

SLICE=$(stat -f %z "$TMP/arm64")
LOAD="$(otool -l "$TMP/arm64")"
field() { awk -v key="$1" '$1 == key { print $2; exit }' <<<"$LOAD"; }
segment() { awk -v name="$1" '$1 == "segname" { seg = $2 } $1 == "filesize" && seg == name { print $2; exit }' <<<"$LOAD"; }
section() { awk -v name="$1" '$1 == "sectname" { sec = $2 } $1 == "size" && sec == name { print $2; exit }' <<<"$LOAD"; }
SYMBOLS=$(field nsyms)
COVERAGE=$(grep -cE 'sectname __llvm_(prf|cov)' <<<"$LOAD" || true)

echo "arquiteturas        $ARCHS"
echo "binário             $(stat -f %z "$BIN") B"
echo "fatia arm64         $SLICE B"
echo "  __TEXT            $(segment __TEXT) B"
echo "  __text            $(($(section __text))) B"
echo "  __LINKEDIT        $(segment __LINKEDIT) B"
echo "  símbolos          $SYMBOLS (strings: $(field strsize) B)"
echo "  seções cobertura  $COVERAGE"
echo ".app (bytes)        $(find "$APP" -type f -exec stat -f %z {} + | awk '{ s += $1 } END { print s }') B"
echo ".app (du)           $(du -sk "$APP" | cut -f1) KB"
find "$APP" -type f -size +8k -exec stat -f '  %z %N' {} + | sed "s|$APP/||" | sort -rn

if [ -n "$LIMIT" ]; then
  status=0
  [ "$SLICE" -le "$LIMIT" ] || { echo "ERRO: fatia arm64 com $SLICE B passa do limite de $LIMIT B" >&2; status=1; }
  [ "$COVERAGE" -eq 0 ] || { echo "ERRO: binário instrumentado para cobertura" >&2; status=1; }
  [ "$SYMBOLS" -lt 10000 ] || { echo "ERRO: $SYMBOLS símbolos no binário (faltou strip)" >&2; status=1; }
  exit $status
fi
