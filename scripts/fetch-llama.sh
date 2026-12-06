#!/bin/bash
# Descarga (una vez) el motor llama.cpp para Mac, verificado por sha256, en Vendor/llama.xcframework.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="b13032"
SHA256="c42a9588bbcd2565f95d0f5c5c832f327396ffe40baa75e3316047d895bbb942"
[ -d Vendor/llama.xcframework ] && exit 0
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "Descargando llama.cpp $VERSION…"
curl -fL --progress-bar -o "$TMP/llama.zip" \
  "https://github.com/ggml-org/llama.cpp/releases/download/$VERSION/llama-$VERSION-xcframework.zip"
echo "$SHA256  $TMP/llama.zip" | shasum -a 256 -c - >/dev/null || { echo "❌ El archivo no coincide (sha256)"; exit 1; }
mkdir -p "$TMP/x" Vendor
ditto -x -k "$TMP/llama.zip" "$TMP/x"
FW=$(find "$TMP/x" -maxdepth 3 -name "llama.xcframework" -type d | head -1)
[ -n "$FW" ] || { echo "❌ No encontré llama.xcframework en el zip"; exit 1; }
mv "$FW" Vendor/llama.xcframework
echo "✅ Vendor/llama.xcframework ($VERSION)"
