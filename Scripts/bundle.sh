#!/usr/bin/env bash
#
# Build Murmur.app — a real, double-clickable macOS application bundle.
#
# Why this script exists: SwiftPM knows how to build a Mach-O executable, but it does not know
# how to build a .app. macOS only grants Microphone / Accessibility / Input Monitoring to a
# *bundled, signed* application, so a bare executable can never work. This assembles the bundle
# by hand and signs it: ad-hoc or with a local identity for development, or with a Developer ID
# when MURMUR_SIGN_IDENTITY is set (Scripts/release-mac.sh, which also notarizes).
#
# Usage: Scripts/bundle.sh [debug|release]   (default: release)

set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Murmur"
BUNDLE_ID="com.aariznanji.murmur"
APP="build/${APP_NAME}.app"

# build.sh picks SwiftPM or raw swiftc depending on what works, and prints the binary path.
BINARY="$(Scripts/build.sh "${CONFIG}" | tail -1)"
BUILD_DIR="$(dirname "${BINARY}")"

if [[ ! -f "${BINARY}" ]]; then
  echo "error: expected a binary at ${BINARY}" >&2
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

# The two typefaces the Library window is drawn in, registered at launch by
# ATSApplicationFontsPath in Info.plist. Copied by hand rather than through SwiftPM resources
# because build.sh has a raw-swiftc fallback that produces no .bundle at all — a font that only
# exists on the SwiftPM path is a window that renders in San Francisco on the other one.
if [[ -d Resources/Fonts ]]; then
  echo "    fonts: $(ls -1 Resources/Fonts/*.ttf | wc -l | tr -d ' ') faces"
  cp -R Resources/Fonts "${APP}/Contents/Resources/"
fi

# About Resources/Murmur.entitlements — it deliberately carries no XML comments, because the
# entitlement parser codesign hands the plist to (AMFI) rejects them outright with an unhelpful
# "syntax error". What the two keys mean:
#   app-sandbox = false      The sandbox forbids both the CGEventTap that reads the hotkey
#                            globally and the synthetic Cmd-V that inserts text into other
#                            apps. This is why the Mac App Store is a non-goal.
#   device.audio-input       Under the Hardened Runtime (enabled below via --options runtime)
#                            microphone access needs this even in an unsandboxed app.
# Identity, in order of preference:
#   1. MURMUR_SIGN_IDENTITY — a real certificate (e.g. "Developer ID Application: … (8G3H3PA9XJ)").
#      Signs with a secure Apple timestamp, which notarization requires. Used by
#      Scripts/release-mac.sh.
#   2. "Murmur Local Signing" (Scripts/setup-signing.sh). Ad-hoc signing produces a new
#      signature on every build, and macOS revokes every TCC permission when the signature
#      changes, so on a development machine a stable local identity saves re-granting
#      Accessibility and Input Monitoring after every build.
#   3. Ad-hoc ("-"), which is what a fresh clone or a CI machine gets.
TIMESTAMP_FLAG=(--timestamp=none)
if [[ -n "${MURMUR_SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="${MURMUR_SIGN_IDENTITY}"
  TIMESTAMP_FLAG=(--timestamp)
  echo "==> Signing (${SIGN_IDENTITY}, hardened runtime, secure timestamp)"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q "Murmur Local Signing"; then
  SIGN_IDENTITY="Murmur Local Signing"
  echo "==> Signing (${SIGN_IDENTITY}, hardened runtime; permissions survive rebuilds)"
else
  SIGN_IDENTITY="-"
  echo "==> Signing (ad-hoc, hardened runtime; run Scripts/setup-signing.sh to keep permissions across rebuilds)"
fi

# Nested code first, deepest first, with the same identity. Never --deep for signing. A failure
# here must stop the build: an unsigned or ad-hoc dylib inside a Developer ID app is rejected by
# notarization, and with ad-hoc it fails at launch under the Hardened Runtime.
if [[ -d "${APP}/Contents/Frameworks" ]]; then
  while IFS= read -r -d '' item; do
    echo "    nested: ${item#"${APP}/"}"
    codesign --force --sign "${SIGN_IDENTITY}" "${TIMESTAMP_FLAG[@]}" --options runtime "$item"
  done < <(find "${APP}/Contents/Frameworks" -depth \( \( -type f \( -name '*.dylib' -o -perm +111 \) \) -o -name '*.framework' \) -print0)
fi

codesign --force --sign "${SIGN_IDENTITY}" \
  --identifier "${BUNDLE_ID}" \
  --entitlements Resources/Murmur.entitlements \
  --options runtime \
  "${TIMESTAMP_FLAG[@]}" \
  "${APP}"

echo "==> Verifying"
codesign --verify --verbose=2 "${APP}"
codesign --display --entitlements - "${APP}" 2>&1 | sed -n '1,20p'

echo
echo "Built ${APP}"
echo "Run it with:  open ${APP}"
if [[ -z "${MURMUR_SIGN_IDENTITY:-}" ]]; then
  echo
  echo "Note: this build is not notarized, so the first launch needs right-click -> Open."
fi
