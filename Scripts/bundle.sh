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
echo "==> Signing (ad-hoc, hardened runtime)"
# --options runtime enables the Hardened Runtime, which the microphone entitlement requires.
# --force replaces any existing signature. Deep-sign nested code first, then the bundle.
if [[ -d "${APP}/Contents/Frameworks" ]]; then
  find "${APP}/Contents/Frameworks" -type f \( -name "*.dylib" -o -perm +111 \) -print0 \
    | xargs -0 -I{} codesign --force --sign - --timestamp=none --options runtime {} 2>/dev/null || true
fi

# Prefer a stable local identity when one exists (Scripts/setup-signing.sh). Ad-hoc signing
# produces a new signature on every build, and macOS revokes every TCC permission when the
# signature changes — so on a development machine, ad-hoc means re-granting Accessibility and
# Input Monitoring after every single build. Falls back to ad-hoc when the identity is absent,
# which is what a fresh clone or a CI machine will do.
SIGN_IDENTITY="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "Murmur Local Signing"; then
  SIGN_IDENTITY="Murmur Local Signing"
  echo "    identity: ${SIGN_IDENTITY} (permissions survive rebuilds)"
else
  echo "    identity: ad-hoc (run Scripts/setup-signing.sh to keep permissions across rebuilds)"
fi

codesign --force --sign "${SIGN_IDENTITY}" \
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
