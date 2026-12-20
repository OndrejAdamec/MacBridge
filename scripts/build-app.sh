#!/bin/bash
# Sestaví univerzální (arm64 + x86_64) MacBridge.app do složky dist/.
# Použití:  scripts/build-app.sh            # testy + sestavení + ad-hoc podpis
#           SKIP_TESTS=1 scripts/build-app.sh
#           SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh   # stabilní podpis (oprávnění přežijí přestavbu)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP="dist/MacBridge.app"

if [[ "${SKIP_TESTS:-0}" != "1" ]]; then
    echo "▶ Testy logiky (swift test)…"
    swift test
fi

echo "▶ Univerzální release build (arm64 + x86_64)…"
swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
BIN="$BIN_DIR/MacBridge"
[[ -x "$BIN" ]] || { echo "Binárka nenalezena: $BIN" >&2; exit 1; }

ARCHS="$(lipo -archs "$BIN")"
echo "  architektury: $ARCHS"
[[ "$ARCHS" == *x86_64* && "$ARCHS" == *arm64* ]] || { echo "Binárka není univerzální!" >&2; exit 1; }

echo "▶ Skládám ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacBridge"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▶ Podepisuji (identita: ${SIGN_IDENTITY})…"
codesign --force --sign "$SIGN_IDENTITY" --identifier local.macbridge.MacBridge --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "▶ Balím dist/MacBridge.zip (pro přenos na druhý Mac)…"
rm -f dist/MacBridge.zip
ditto -c -k --keepParent "$APP" dist/MacBridge.zip

echo "✔ Hotovo: $APP ($ARCHS), verze $VERSION ($BUILD)"
