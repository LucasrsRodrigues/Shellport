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
BUILD_DIR=build/release
STAGE=build/dmg
DMG="dist/Shellport-$VERSION.dmg"

echo "› Shellport $VERSION"
xcodegen generate --quiet
xcodebuild -project Shellport.xcodeproj -scheme Shellport -configuration Release \
  -derivedDataPath "$BUILD_DIR" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build -quiet

APP="$BUILD_DIR/Build/Products/Release/Shellport.app"
codesign --verify --deep --strict "$APP"
echo "› arquiteturas: $(lipo -archs "$APP/Contents/MacOS/Shellport")"

rm -rf "$STAGE" && mkdir -p "$STAGE" dist
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Shellport $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "› $DMG ($(du -h "$DMG" | cut -f1))"
cat "$DMG.sha256"
