#!/bin/bash
# Compila Susurro, arma Susurro.app, la firma y (con --install) la copia a /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift Resources/AppIcon.icns

swift build -c release --arch arm64
APP=build/Susurro.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Susurro "$APP/Contents/MacOS/Susurro"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Firma estable: así macOS recuerda los permisos aunque recompiles.
IDENTITY="Susurro Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" --identifier local.susurro.app "$APP"
else
  echo "⚠️  No existe el certificado '$IDENTITY' (ver scripts/create-signing-cert.sh). Firmando ad-hoc."
  codesign --force --sign - --identifier local.susurro.app "$APP"
fi
echo "✅ $APP"

if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'tell application id "local.susurro.app" to quit' >/dev/null 2>&1 || true
  sleep 1
  rm -rf /Applications/Susurro.app
  cp -R "$APP" /Applications/Susurro.app
  echo "✅ Instalada en /Applications/Susurro.app"
fi
