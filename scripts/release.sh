#!/usr/bin/env bash
# Gera dist/Shellport-<versão>.dmg (app universal, assinatura ad-hoc) e o .sha256.
# A versão vem de project.yml (CFBundleShortVersionString). Uso: scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# O Xcode pode estar instalado sem ser o selecionado (xcode-select aponta para as Command Line Tools).
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

VERSION=$(sed -n 's/.*CFBundleShortVersionString: "\(.*\)"/\1/p' project.yml)
[ -n "$VERSION" ] || { echo "versão não encontrada em project.yml" >&2; exit 1; }
# build.noindex: o Spotlight ignora pastas com esse sufixo (senão as cópias do app aparecem na busca).
BUILD_DIR=build.noindex/release
STAGE=build.noindex/dmg
DMG="dist/Shellport-$VERSION.dmg"

echo "› Shellport $VERSION"
xcodegen generate --quiet
xcodebuild -project Shellport.xcodeproj -scheme Shellport -configuration Release \
  -derivedDataPath "$BUILD_DIR" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build -quiet

APP="$BUILD_DIR/Build/Products/Release/Shellport.app"
codesign --verify --deep --strict "$APP"
echo "› arquiteturas: $(lipo -archs "$APP/Contents/MacOS/Shellport")"

rm -rf "$STAGE" && mkdir -p "$STAGE/.background" dist
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
# Fundo em 1x e 2x num TIFF só (o Finder escolhe pela tela). Gerado por: swift run Brand
tiffutil -cathidpicheck scripts/dmg/background.png scripts/dmg/background@2x.png -out "$STAGE/.background/background.tiff" 2>/dev/null

# 1. Imagem gravável. O volume se chama sempre "Shellport": o layout aponta para o fundo pelo caminho do volume.
RW=build.noindex/Shellport-rw.dmg
rm -f "$RW" "$DMG"
[ -d /Volumes/Shellport ] && { echo "Ejete o volume /Volumes/Shellport antes de gerar o .dmg" >&2; exit 1; }
hdiutil create -volname Shellport -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
DEV=$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_HFS/ {print $1}')
trap 'hdiutil detach "$DEV" -quiet 2>/dev/null || true' EXIT

# 2. Layout da janela (grava o .DS_Store). Na primeira vez o macOS pede permissão de Automação para o Finder.
osascript <<'APPLESCRIPT'
tell application "Finder"
  tell disk "Shellport"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "Shellport.app" of container window to {165, 190}
    set position of item "Applications" of container window to {495, 190}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
APPLESCRIPT
rm -rf /Volumes/Shellport/.fseventsd
sync
hdiutil detach "$DEV" -quiet
trap - EXIT

# 3. Versão final comprimida e só de leitura.
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW"
rm -rf "$STAGE"
(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "› $DMG ($(du -h "$DMG" | cut -f1))"
cat "$DMG.sha256"
