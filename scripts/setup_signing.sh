#!/bin/bash
# One-time: creates a local self-signed code-signing certificate "Tunluk Dev"
# in your login keychain. Builds signed with it keep the same identity, so
# macOS remembers the Accessibility permission across rebuilds.
# macOS will ask for your password once to trust the certificate for code signing.
set -euo pipefail
NAME="Tunluk Dev"
if security find-identity -v -p codesigning | grep -q "$NAME"; then
  echo "Certificate already exists: $NAME"; exit 0
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg" <<CFG
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
CFG
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout pass:Tunluk
KC="$HOME/Library/Keychains/login.keychain-db"
security import "$TMP/id.p12" -k "$KC" -P Tunluk -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k "$KC" "$TMP/cert.pem"
security find-identity -v -p codesigning | grep "$NAME" && echo "Ready: $NAME"
