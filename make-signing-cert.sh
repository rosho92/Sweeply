#!/bin/bash
# One-time setup: creates a private code-signing certificate called
# "Sweeply Local Signing" in your login keychain. build.sh signs with it when
# it exists, so macOS permissions such as Full Disk Access survive rebuilds.
# (Without it, every rebuild looks like a new app and loses its permissions.)
#
# The certificate only lives on this Mac and is only trusted for code signing.
# To undo: open Keychain Access, search "Sweeply Local Signing", delete it.
set -euo pipefail
NAME="Sweeply Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "\"$NAME\" is already set up."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

# macOS's own LibreSSL writes a .p12 that the keychain can import.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/id.p12" -passout pass:sweeply
security import "$TMP/id.p12" -k "$KEYCHAIN" -P sweeply -T /usr/bin/codesign
echo "macOS will ask for your password to trust the certificate for code signing."
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"
echo "Done. Run ./build.sh to build a signed Sweeply."
