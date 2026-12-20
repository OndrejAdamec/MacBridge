#!/bin/bash
# Sestaví univerzální (arm64 + x86_64) MacBridge.app do složky dist/.
# Použití:  scripts/build-app.sh            # testy + sestavení + lokálně nastavený podpis
#           SKIP_TESTS=1 scripts/build-app.sh
#           SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh   # ruční volba identity
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.2}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
# Explicitní volba má přednost. Bez místní konfigurace použij ad hoc.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(git config --local --get macbridge.signIdentity 2>/dev/null || true)"
    SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi
APP="dist/MacBridge.app"
# Připnutý veřejný klíč Sparkle (musí odpovídat Resources/Info.plist i klíči v Klíčence vydavatele).
PINNED_ED_KEY="HK6ubWDALQip7VChzHsT4G4gCm2MHnoDdWgFNkqbfZs="
FEED_URL="https://github.com/OndrejAdamec/MacBridge/releases/latest/download/appcast.xml"

if [[ "${SKIP_TESTS:-0}" != "1" ]]; then
    echo "▶ Testy logiky (swift test)…"
    swift test
fi

echo "▶ Univerzální release build (arm64 + x86_64)…"
swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
BIN="$BIN_DIR/MacBridge"
[[ -x "$BIN" ]] || { echo "Binárka nenalezena: $BIN" >&2; exit 1; }

# Sparkle.framework z připnutého artefaktu SwiftPM (2.10.1, ověřený kontrolním součtem).
SPARKLE_FW="$(find .build/artifacts -path '*Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework' -maxdepth 6 -type d | head -1)"
[[ -n "$SPARKLE_FW" && -d "$SPARKLE_FW" ]] || { echo "Sparkle.framework nenalezen (spusťte swift package resolve)." >&2; exit 1; }
FW_ARCHS="$(lipo -archs "$SPARKLE_FW/Versions/B/Sparkle")"
[[ "$FW_ARCHS" == *x86_64* && "$FW_ARCHS" == *arm64* ]] || { echo "Sparkle.framework není univerzální!" >&2; exit 1; }
codesign --verify --deep --strict "$SPARKLE_FW" || { echo "Podpis Sparkle.framework je neplatný!" >&2; exit 1; }

ARCHS="$(lipo -archs "$BIN")"
echo "  architektury: $ARCHS"
[[ "$ARCHS" == *x86_64* && "$ARCHS" == *arm64* ]] || { echo "Binárka není univerzální!" >&2; exit 1; }

echo "▶ Skládám ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacBridge"
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"   # zachová symlinky i původní podpis
# rpath: framework z bundlu; odstranit absolutní cesty z build stroje.
EXE="$APP/Contents/MacOS/MacBridge"
while read -r rp; do
    case "$rp" in /usr/lib/swift|@loader_path|@executable_path/../Frameworks) ;; *) install_name_tool -delete_rpath "$rp" "$EXE" ;; esac
done < <(otool -l "$EXE" | awk '/LC_RPATH/{getline; getline; print $2}' | sort -u)
otool -l "$EXE" | grep -q "@executable_path/../Frameworks" || install_name_tool -add_rpath "@executable_path/../Frameworks" "$EXE"
strip -S "$EXE"
cmp "$SPARKLE_FW/../../../LICENSE" Resources/Sparkle-LICENSE.txt
install -m 644 Resources/Sparkle-LICENSE.txt "$APP/Contents/Resources/"
install -m 644 LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp Resources/MacBridge.icns "$APP/Contents/Resources/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# Fail closed: bez správně připnutého klíče a kanálu se aplikace nesestaví.
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")" == "$PINNED_ED_KEY" ]] || { echo "SUPublicEDKey neodpovídá připnutému klíči!" >&2; exit 1; }
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$APP/Contents/Info.plist")" == "$FEED_URL" ]] || { echo "SUFeedURL neodpovídá!" >&2; exit 1; }
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SURequireSignedFeed' "$APP/Contents/Info.plist")" == "true" ]] || { echo "SURequireSignedFeed musí být true!" >&2; exit 1; }
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUAutomaticallyUpdate' "$APP/Contents/Info.plist")" == "false" ]] || { echo "Automatická instalace musí být ve výchozím stavu vypnutá!" >&2; exit 1; }
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▶ Podepisuji (identita: ${SIGN_IDENTITY})…"
codesign --force --sign "$SIGN_IDENTITY" --identifier local.macbridge.MacBridge --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
[[ "$(lipo -archs "$EXE")" == "$ARCHS" ]] || { echo "Architektury se po úpravě změnily!" >&2; exit 1; }

echo "▶ Balím dist/MacBridge.zip (pro přenos na druhý Mac)…"
rm -f dist/MacBridge.zip
ditto -c -k --keepParent "$APP" dist/MacBridge.zip

python3 scripts/check-release.py dist/MacBridge.zip

echo "✔ Hotovo: $APP ($ARCHS), verze $VERSION ($BUILD)"
