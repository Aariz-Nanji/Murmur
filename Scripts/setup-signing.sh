#!/usr/bin/env bash
#
# Create a free, self-signed code-signing identity for Murmur.
#
# Why this exists: macOS ties Accessibility, Input Monitoring and Microphone grants to an app's
# *code signature*. Ad-hoc signing ("codesign -s -") produces a different signature on every
# build, so every rebuild silently revokes every permission the user granted — which turns
# ordinary development into a permissions treadmill.
#
# A locally-generated certificate fixes that: the signature stays identical across rebuilds, so
# grants persist. This is still not an Apple Developer account, costs nothing, involves no
# notarization, and no certificate authority — it is a key pair in your own login keychain. The
# PRD's "ad-hoc only, no paid certificate" decision is about not paying Apple, and this honours
# that while removing its worst side effect.
#
# Distribution is unaffected: other people's Macs don't trust this certificate, so a release
# build behaves exactly like an ad-hoc one for them (right-click → Open on first launch).
#
# Run once: Scripts/setup-signing.sh

set -euo pipefail

IDENTITY="Murmur Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  echo "Signing identity '$IDENTITY' already exists — nothing to do."
  exit 0
fi

echo "==> Creating a self-signed code-signing certificate: $IDENTITY"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# LibreSSL (what macOS ships) doesn't reliably support -addext, so the extensions go in a config.
cat > "$WORK/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions    = codesign
prompt             = no

[dn]
CN = $IDENTITY

[codesign]
basicConstraints     = critical,CA:false
keyUsage             = critical,digitalSignature
extendedKeyUsage     = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$WORK/openssl.cnf" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

openssl pkcs12 -export -legacy \
  -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/identity.p12" -passout pass:murmur 2>/dev/null \
  || openssl pkcs12 -export \
       -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
       -out "$WORK/identity.p12" -passout pass:murmur

echo "==> Importing into your login keychain"
# -T grants codesign access to the private key without a prompt on every build.
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P murmur -T /usr/bin/codesign

echo "==> Trusting it for code signing"
# User trust domain only — this does not touch the system trust store, and does not require
# sudo. macOS may ask for your login password once.
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem" 2>/dev/null \
  || echo "    (trust settings not applied automatically; signing usually works regardless)"

# Stop the keychain prompting on every single codesign invocation.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null 2>&1 \
  || echo "    (you may be asked to allow codesign to use the key on first build — choose Always Allow)"

echo
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
  echo "Done. Murmur will now sign with '$IDENTITY'."
  echo "Permissions you grant will survive rebuilds."
else
  echo "Certificate created but not visible to codesign yet."
  echo "Open Keychain Access, find '$IDENTITY', and set 'Code Signing' to 'Always Trust'."
  exit 1
fi
