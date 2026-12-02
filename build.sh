#!/bin/bash
# Builds Whisperer.app. No Xcode required — SPM compiles the binary and we assemble
# the bundle by hand, then ad-hoc sign it so macOS will hand out TCC permissions.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="Whisperer"
CONFIG="${CONFIG:-release}"
BUILD_DIR=".build/${CONFIG}"
# `.noindex` keeps Spotlight from listing this copy next to the one in /Applications.
APP_BUNDLE="build/app.noindex/${APP_NAME}.app"

echo "==> Компиляция (${CONFIG})"
swift build -c "${CONFIG}"

echo "==> Сборка бандла"
rm -rf "${APP_BUNDLE}"
# Builds before app.noindex/ went straight into build/. Spotlight still lists that copy.
rm -rf "build/${APP_NAME}.app"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

if [ -f "Resources/AppIcon.icns" ]; then
  cp Resources/AppIcon.icns "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

echo "==> Подпись"
# Sign with the stable self-signed certificate when it exists. It matters more than it
# looks: an ad-hoc signature makes the designated requirement `cdhash H"…"`, so every
# rebuild invalidates the Accessibility / Input Monitoring grants while System Settings
# keeps showing the checkbox. With a certificate the requirement pins to the cert
# instead and survives rebuilds. Create it with tools/make-signing-cert.sh.
IDENTITY="Whisperer Dev"
if security find-identity -p codesigning 2>/dev/null | grep -q "${IDENTITY}"; then
  SIGN_AS="${IDENTITY}"
else
  SIGN_AS="-"
  echo "    ⚠︎ сертификата «${IDENTITY}» нет — подписываю ad-hoc."
  echo "      Доступы будут слетать после каждой сборки: ./tools/make-signing-cert.sh"
fi

# --options runtime turns on the hardened runtime: no dylib injection via
# DYLD_INSERT_LIBRARIES, no debugger attach from other processes, library validation on.
# That matters here because the API key and the transcript live in this process's memory.
codesign --force --sign "${SIGN_AS}" \
  --identifier com.serp1337.whisperer \
  --options runtime \
  --entitlements Resources/Whisperer.entitlements \
  --timestamp=none \
  "${APP_BUNDLE}" >/dev/null 2>&1

codesign --verify --strict "${APP_BUNDLE}" && echo "    подпись в порядке (${SIGN_AS})"
codesign -d -r- "${APP_BUNDLE}" 2>&1 | grep designated | sed 's/^/    /'
codesign -dv --verbose=2 "${APP_BUNDLE}" 2>&1 | grep -E "^CodeDirectory" | sed 's/^/    /'

echo
echo "Готово: ${APP_BUNDLE}"
echo "Запуск:      open ${APP_BUNDLE}"
echo "В программы: cp -R ${APP_BUNDLE} /Applications/"
