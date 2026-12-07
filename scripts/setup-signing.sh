#!/bin/bash
# Creates a self-signed code-signing certificate "VoiceInput Local Signing" in the login keychain.
# build.sh signs with it, so rebuilt apps keep the same identity and macOS keeps their
# Microphone / Accessibility permissions. The private key never leaves the keychain.
set -euo pipefail

NAME="VoiceInput Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "已存在：$NAME"
    exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/voiceinput-signing.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
PASS="$(openssl rand -hex 16)"

cat > "$WORK/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no

[ dn ]
CN = $NAME

[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.cnf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASS"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign

echo "已创建：$NAME（有效期 10 年）"
