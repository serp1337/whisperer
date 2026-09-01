#!/bin/bash
# Creates a self-signed code signing certificate in the login keychain.
#
# Why: an ad-hoc signature (`codesign -s -`) gets a fresh cdhash on every build, and
# TCC pins Accessibility / Input Monitoring grants to that hash. The checkbox stays
# visible in System Settings while the system quietly refuses the new binary — the
# hotkey then only sees events aimed at the app itself. Signing with a stable
# certificate makes the TCC requirement "certificate leaf = H\"…\"" instead, which
# survives rebuilds.
#
# Gatekeeper trust is NOT needed for this — TCC only cares that the requirement matches.
set -euo pipefail

NAME="Whisperer Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$NAME"; then
  echo "Сертификат «${NAME}» уже есть — ничего делать не нужно."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Homebrew's OpenSSL 3.x writes PKCS#12 with AES-256/SHA-256, which Security.framework
# rejects outright ("MAC verification failed"). The system LibreSSL writes the old
# format that `security import` understands.
OPENSSL=/usr/bin/openssl

echo "==> Генерация сертификата «${NAME}» (10 лет)"
"$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
  -subj "/CN=$NAME/O=Whisperer/C=US" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

"$OPENSSL" pkcs12 -export -out "$TMP/bundle.p12" \
  -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -passout pass:whisperer 2>/dev/null

echo "==> Импорт в связку ключей"
# -T lets codesign use the private key without a prompt on every single build.
security import "$TMP/bundle.p12" -k "$KEYCHAIN" -P whisperer \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo
if security find-identity -v -p codesigning | grep -q "$NAME"; then
  echo "Готово. Теперь ./build.sh подписывает этой личностью."
  echo
  echo "Дальше один раз сбросьте старые записи TCC и выдайте доступы заново:"
  echo "  tccutil reset Accessibility com.serp1337.whisperer"
  echo "  tccutil reset ListenEvent com.serp1337.whisperer"
else
  echo "Сертификат импортирован, но codesigning-личность не видна." >&2
  echo "Откройте «Связку ключей», найдите «${NAME}» и поставьте доверие для подписи кода." >&2
  exit 1
fi
