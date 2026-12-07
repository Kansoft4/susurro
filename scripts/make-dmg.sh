#!/bin/bash
# Crea dist/Susurro-<versión>.dmg listo para compartir: fondo con la marca, flecha a Aplicaciones
# e ícono propio. Uso: ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
NAME="Susurro"
DMG="dist/$NAME-$VERSION.dmg"
WORK=$(mktemp -d)
trap 'hdiutil detach "/Volumes/$NAME" -quiet >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

./scripts/build.sh

# Contenido: la app, un acceso a Aplicaciones y el fondo (oculto).
STAGE="$WORK/stage"
mkdir -p "$STAGE/.background" dist
cp -R build.noindex/Susurro.app "$STAGE/"
ln -s /Applications "$STAGE/Aplicaciones"
swift scripts/make-dmg-background.swift "$WORK" >/dev/null
tiffutil -cathidpicheck "$WORK/fondo.png" "$WORK/fondo@2x.png" -out "$STAGE/.background/fondo.tiff" >/dev/null 2>&1

hdiutil detach "/Volumes/$NAME" -quiet >/dev/null 2>&1 || true
hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$WORK/rw.dmg"

# Acomoda la ventana con Finder (macOS puede pedir permiso para que la Terminal controle Finder).
if osascript <<OSA
tell application "Finder"
  tell disk "$NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 840, 548}
    set opts to icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:fondo.tiff"
    set position of item "Susurro.app" of container window to {170, 200}
    set position of item "Aplicaciones" of container window to {470, 200}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
then
  echo "✅ Ventana del DMG acomodada"
else
  echo "⚠️  No pude acomodar la ventana con Finder (permiso de automatización). El DMG funciona igual."
fi

# Ícono propio del disco (después de Finder, que lo borra al acomodar la ventana).
cp Resources/AppIcon.icns "/Volumes/$NAME/.VolumeIcon.icns"
SetFile -a V "/Volumes/$NAME/.VolumeIcon.icns"
SetFile -a C "/Volumes/$NAME"

sync
hdiutil detach -quiet "/Volumes/$NAME"
rm -f "$DMG"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG"
echo "✅ $DMG ($(du -h "$DMG" | cut -f1))"
