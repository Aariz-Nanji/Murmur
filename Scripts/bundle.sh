#!/usr/bin/env bash
#
# Build Murmur.app — a real, double-clickable macOS application bundle.
#
# Why this script exists: SwiftPM knows how to build a Mach-O executable, but it does not know
# how to build a .app. macOS only grants Microphone / Accessibility / Input Monitoring to a
# *bundled, signed* application, so a bare executable can never work. This assembles the bundle
# by hand and ad-hoc signs it.
#
# Ad-hoc signing ("-") is a locked decision: no Apple Developer account, no notarization.
# The cost is Gatekeeper friction on first launch (see README) — not a functional limitation.
#
# Usage: Scripts/bundle.sh [debug|release]   (default: release)

set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Murmur"
BUNDLE_ID="com.aariznanji.murmur"
BUILD_DIR=".build/${CONFIG}"
APP="build/${APP_NAME}.app"

echo "==> Building ${APP_NAME} (${CONFIG})"
swift build -c "${CONFIG}" --product "${APP_NAME}"

BINARY="${BUILD_DIR}/${APP_NAME}"
if [[ ! -f "${BINARY}" ]]; then
  echo "error: expected binary at ${BINARY}" >&2
  exit 1
fi

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"

cp "${BINARY}" "${APP}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP}/Contents/Info.plist"
printf 'APPL????' > "${APP}/Contents/PkgInfo"

# SwiftPM emits one .bundle per target that declares resources (FluidAudio ships model
# metadata this way). Bundle.module resolves them relative to the main bundle's Resources.
shopt -s nullglob
for res in "${BUILD_DIR}"/*.bundle; do
  echo "    resource bundle: $(basename "$res")"
  cp -R "$res" "${APP}/Contents/Resources/"
done

# Binary targets (xcframeworks) can bring dynamic libraries with them. Anything dynamic has to
# live in Contents/Frameworks with an @rpath entry pointing at it, or the app won't launch.
FRAMEWORKS_NEEDED=0
for lib in "${BUILD_DIR}"/*.dylib "${BUILD_DIR}"/*.framework; do
  if [[ $FRAMEWORKS_NEEDED -eq 0 ]]; then
    mkdir -p "${APP}/Contents/Frameworks"
    FRAMEWORKS_NEEDED=1
  fi
  echo "    framework: $(basename "$lib")"
  cp -R "$lib" "${APP}/Contents/Frameworks/"
done
if [[ $FRAMEWORKS_NEEDED -eq 1 ]]; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${APP}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true
fi
shopt -u nullglob

if [[ -f "build/${APP_NAME}.icns" ]]; then
  cp "build/${APP_NAME}.icns" "${APP}/Contents/Resources/${APP_NAME}.icns"
fi

echo "==> Signing (ad-hoc, hardened runtime)"
# --options runtime enables the Hardened Runtime, which the microphone entitlement requires.
# --force replaces any existing signature. Deep-sign nested code first, then the bundle.
if [[ -d "${APP}/Contents/Frameworks" ]]; then
  find "${APP}/Contents/Frameworks" -type f \( -name "*.dylib" -o -perm +111 \) -print0 \
    | xargs -0 -I{} codesign --force --sign - --timestamp=none --options runtime {} 2>/dev/null || true
fi

codesign --force --sign - \
  --identifier "${BUNDLE_ID}" \
  --entitlements Resources/Murmur.entitlements \
  --options runtime \
  --timestamp=none \
  "${APP}"

echo "==> Verifying"
codesign --verify --verbose=2 "${APP}"
codesign --display --entitlements - "${APP}" 2>&1 | sed -n '1,20p'

echo
echo "Built ${APP}"
echo "Run it with:  open ${APP}"
echo
echo "Note: because this is ad-hoc signed, the first launch needs right-click -> Open."
