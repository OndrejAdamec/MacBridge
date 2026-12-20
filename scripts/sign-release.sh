#!/bin/bash
# Připraví podepsané soubory vydání pro Sparkle – NIC nepublikuje.
#
#   scripts/build-app.sh            # nejdřív sestavit dist/MacBridge.app
#   scripts/sign-release.sh         # pak podepsat ZIP a vytvořit podepsaný appcast.xml
#
# Výstup: dist/release/MacBridge-v<verze>.zip a dist/release/appcast.xml
# Oba soubory se pak ručně nahrají jako assety GitHub Release s tagem v<verze>
# (appcast.xml musí být v každém novém vydání – kanál je .../releases/latest/download/appcast.xml).
#
# Soukromý klíč EdDSA zůstává v Klíčence macOS (účet níže); skript ho nikdy nečte do souboru,
# nevypisuje ani neexportuje. Když Klíčenka nebo klíč chybí, skript skončí chybou (fail closed).
set -euo pipefail
cd "$(dirname "$0")/.."

ACCOUNT="${SPARKLE_KEY_ACCOUNT:-MacBridge-OndrejAdamec-updates}"
REPO="OndrejAdamec/MacBridge"
APP="dist/MacBridge.app"
OUT="dist/release"
PINNED_ED_KEY="HK6ubWDALQip7VChzHsT4G4gCm2MHnoDdWgFNkqbfZs="

die() { echo "✘ $*" >&2; exit 1; }

BIN_DIR="$(find .build/artifacts -path '*Sparkle/bin' -maxdepth 4 -type d | head -1)"
[[ -x "$BIN_DIR/sign_update" && -x "$BIN_DIR/generate_keys" ]] || die "Nástroje Sparkle nenalezeny (spusťte swift package resolve)."
[[ -d "$APP" ]] || die "Chybí $APP – nejdřív spusťte scripts/build-app.sh."

INFO="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")"
MINOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO")"
APP_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$INFO")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Neplatná verze '$VERSION' (očekáváno X.Y.Z)."
[[ "$BUILD" =~ ^[0-9]+$ ]] || die "Neplatné číslo sestavení '$BUILD'."
[[ "$APP_KEY" == "$PINNED_ED_KEY" ]] || die "Aplikace nemá připnutý veřejný klíč."
codesign --verify --deep --strict "$APP" || die "Podpis aplikace je neplatný."
ARCHS="$(lipo -archs "$APP/Contents/MacOS/MacBridge")"
[[ "$ARCHS" == *x86_64* && "$ARCHS" == *arm64* ]] || die "Aplikace není univerzální."

# Veřejný klíč z Klíčenky (jen -p = výpis veřejného klíče) musí odpovídat připnutému.
KEYCHAIN_KEY="$("$BIN_DIR/generate_keys" --account "$ACCOUNT" -p 2>/dev/null)" \
    || die "Klíč '$ACCOUNT' v Klíčence není dostupný (zamčená Klíčenka / jiný Mac?). Nic nebylo podepsáno."
[[ "$KEYCHAIN_KEY" == "$PINNED_ED_KEY" ]] || die "Klíč v Klíčence neodpovídá připnutému veřejnému klíči."

TAG="v$VERSION"
ZIP_NAME="MacBridge-$TAG.zip"
rm -rf "$OUT"; mkdir -p "$OUT"
ditto -c -k --keepParent "$APP" "$OUT/$ZIP_NAME"

python3 scripts/check-release.py "$OUT/$ZIP_NAME"

echo "▶ Podepisuji $ZIP_NAME (EdDSA, klíč z Klíčenky)…"
ATTRS="$("$BIN_DIR/sign_update" --account "$ACCOUNT" "$OUT/$ZIP_NAME")"
SIG="$(sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p' <<<"$ATTRS")"
LEN="$(sed -nE 's/.*length="([0-9]+)".*/\1/p' <<<"$ATTRS")"
[[ -n "$SIG" && "$LEN" == "$(stat -f%z "$OUT/$ZIP_NAME")" ]] || die "Neočekávaný výstup sign_update."
"$BIN_DIR/sign_update" --account "$ACCOUNT" --verify "$OUT/$ZIP_NAME" "$SIG" >/dev/null || die "Ověření podpisu ZIP selhalo."

PUBDATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
cat > "$OUT/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>MacBridge</title>
    <link>https://github.com/$REPO/releases</link>
    <description>Aktualizace MacBridge</description>
    <language>cs</language>
    <item>
      <title>MacBridge $VERSION</title>
      <pubDate>$PUBDATE</pubDate>
      <link>https://github.com/$REPO/releases/tag/$TAG</link>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MINOS</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/$REPO/releases/download/$TAG/$ZIP_NAME"
                 length="$LEN"
                 type="application/octet-stream"
                 sparkle:edSignature="$SIG"/>
    </item>
  </channel>
</rss>
XML

echo "▶ Podepisuji appcast.xml (podpis se vloží do souboru)…"
"$BIN_DIR/sign_update" --account "$ACCOUNT" "$OUT/appcast.xml" >/dev/null
"$BIN_DIR/sign_update" --account "$ACCOUNT" --verify "$OUT/appcast.xml" >/dev/null || die "Ověření podpisu appcastu selhalo."
xmllint --noout "$OUT/appcast.xml" 2>/dev/null || die "appcast.xml není platné XML."

echo "✔ Připraveno v $OUT (nic nebylo publikováno):"
shasum -a 256 "$OUT/$ZIP_NAME" "$OUT/appcast.xml"
echo "  Nahrajte oba soubory do GitHub Release $TAG (repozitář $REPO)."
