#!/bin/bash
# Crea un certificado local (solo en tu llavero) para firmar Susurro.
# Con una firma estable, macOS no vuelve a pedir permisos cada vez que recompilas.
set -euo pipefail
NAME="Susurro Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then echo "Ya existe '$NAME'"; exit 0; fi
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
cat > "$D/ext.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$D/key.pem" -out "$D/cert.pem" -days 3650 -config "$D/ext.cnf"
/usr/bin/openssl pkcs12 -export -inkey "$D/key.pem" -in "$D/cert.pem" -out "$D/id.p12" -passout pass:tmp -name "$NAME"
security import "$D/id.p12" -k ~/Library/Keychains/login.keychain-db -P tmp -T /usr/bin/codesign
echo "Listo: '$NAME'"
