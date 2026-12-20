#!/bin/bash
# Compila Susurro, arma Susurro.app, la firma y (con --install) la copia a /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

[ Resources/AppIcon.icns -nt scripts/make-icon.swift ] || swift scripts/make-icon.swift Resources/AppIcon.icns
./scripts/fetch-llama.sh

swift build -c release --arch arm64
APP=build.noindex/Susurro.app   # .noindex: así Spotlight no muestra una segunda Susurro
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Susurro "$APP/Contents/MacOS/Susurro"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Marca "$APP/Contents/Resources/Marca"   # la estrella y el nombre, para la interfaz
cp -R Resources/IA "$APP/Contents/Resources/IA"         # íconos de las apps de IA compatibles (Conecta tu IA)
cp -R Resources/Paisajes "$APP/Contents/Resources/Paisajes" # las fotos de cada paso de la guía

# Motor de IA dentro de la app (solo Apple Silicon, para que pese menos).
mkdir -p "$APP/Contents/Frameworks"
ditto Vendor/llama.xcframework/macos-arm64_x86_64/llama.framework "$APP/Contents/Frameworks/llama.framework"
LIB="$APP/Contents/Frameworks/llama.framework/Versions/A/llama"
lipo "$LIB" -thin arm64 -output "$LIB.arm64" && mv "$LIB.arm64" "$LIB"

# Firma estable: así macOS recuerda los permisos aunque recompiles.
IDENTITY="Susurro Local Signing"
SIGN="-"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  SIGN="$IDENTITY"
else
  echo "⚠️  No existe el certificado '$IDENTITY' (ver scripts/create-signing-cert.sh). Firmando ad-hoc."
fi
codesign --force --sign "$SIGN" "$APP/Contents/Frameworks/llama.framework"
codesign --force --sign "$SIGN" --identifier local.susurro.app "$APP"
echo "✅ $APP"

if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'tell application id "local.susurro.app" to quit' >/dev/null 2>&1 || true
  sleep 1
  rm -rf /Applications/Susurro.app
  cp -R "$APP" /Applications/Susurro.app
  echo "✅ Instalada en /Applications/Susurro.app"
fi
