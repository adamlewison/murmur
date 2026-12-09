#!/bin/zsh
# One-time setup: creates the self-signed "Murmur Local Signing" certificate in your login keychain.
# Signing every build with it makes macOS treat each update as the same app, so permissions stick.
set -euo pipefail
name="Murmur Local Signing"
if security find-identity -p codesigning | grep -q "$name"; then echo "Already have '$name'."; exit 0; fi
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
cat > "$d/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$name
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key.pem" -out "$d/cert.pem" -days 7300 -config "$d/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$d/key.pem" -in "$d/cert.pem" -out "$d/cert.p12" -passout pass:murmur -name "$name"
security import "$d/cert.p12" -k ~/Library/Keychains/login.keychain-db -P murmur -T /usr/bin/codesign
echo "Created '$name'."
