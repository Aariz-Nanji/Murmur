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
#
# Build-time settings (all optional):
#   MURMUR_VERSION             CFBundleShortVersionString (default: Resources/Info.plist's).
#   MURMUR_BUILD               CFBundleVersion, the number Sparkle compares (default: Info.plist's).
#   MURMUR_APPCAST_URL         SUFeedURL, where Sparkle looks for updates. Defaults to the latest
#                              release asset of the public releases-only repo (README → Updates).
#   MURMUR_RELEASES_REPO       that repo (default: Aariz-Nanji/murmur-releases).
#   MURMUR_SPARKLE_PUBLIC_KEY  SUPublicEDKey, the EdDSA public key updates must be signed with.
#                              Falls back to Resources/SparklePublicKey.txt. With neither, the
#                              build has no updater (Check for Updates is disabled).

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

# Versions and the update feed are injected here rather than edited into Info.plist by hand, so
# a release is one command line and a test build can point at a local feed.
PLIST="${APP}/Contents/Info.plist"
plist_set() {  # key, type, value: set it whether or not Info.plist already has it
  /usr/libexec/PlistBuddy -c "Set :$1 $3" "$PLIST" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$PLIST"
}
[[ -n "${MURMUR_VERSION:-}" ]] && plist_set CFBundleShortVersionString string "${MURMUR_VERSION}"
[[ -n "${MURMUR_BUILD:-}" ]] && plist_set CFBundleVersion string "${MURMUR_BUILD}"
APPCAST_URL="${MURMUR_APPCAST_URL:-https://github.com/${MURMUR_RELEASES_REPO:-Aariz-Nanji/murmur-releases}/releases/latest/download/appcast.xml}"
plist_set SUFeedURL string "${APPCAST_URL}"
SPARKLE_PUBLIC_KEY="${MURMUR_SPARKLE_PUBLIC_KEY:-}"
if [[ -z "$SPARKLE_PUBLIC_KEY" && -f Resources/SparklePublicKey.txt ]]; then
  SPARKLE_PUBLIC_KEY="$(tr -d '[:space:]' < Resources/SparklePublicKey.txt)"
fi
if [[ -n "$SPARKLE_PUBLIC_KEY" ]]; then
  plist_set SUPublicEDKey string "${SPARKLE_PUBLIC_KEY}"
else
  /usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$PLIST" 2>/dev/null || true
fi
echo "    version: $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST") ($(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$PLIST"))"
echo "    update feed: ${APPCAST_URL}${SPARKLE_PUBLIC_KEY:+ (EdDSA public key set)}"
if [[ -z "$SPARKLE_PUBLIC_KEY" ]]; then
  echo "    no SUPublicEDKey: this build will not update itself"
fi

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

# Sparkle's XPC services (Installer.xpc, Downloader.xpc) exist for sandboxed apps, which cannot
# download or launch an installer themselves. Murmur is not sandboxed (see the entitlements note
# below), and Sparkle's guidance for that case is that the services are not needed and may be
# removed: less code to sign and ship. The updater then downloads in process and installs with
# the framework's own Autoupdate tool.
SPARKLE="${APP}/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE" ]] \
   && [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' Resources/Murmur.entitlements 2>/dev/null)" == "false" ]]; then
  rm -rf "${SPARKLE}/Versions/B/XPCServices" "${SPARKLE}/XPCServices"
  echo "    Sparkle: XPC services left out (the app is not sandboxed)"
fi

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

# Nested code first, inside out, with the same identity, the hardened runtime and (for a
# Developer ID) a secure timestamp. Never --deep for signing. A failure here must stop the
# build: an unsigned or ad-hoc helper inside a Developer ID app is rejected by notarization, and
# with ad-hoc it fails at launch under the Hardened Runtime.
sign_nested() {
  echo "    nested: ${1#"${APP}/"}"
  codesign --force --sign "${SIGN_IDENTITY}" "${TIMESTAMP_FLAG[@]}" --options runtime "$@"
}

# Sparkle first, in the order its documentation gives: the XPC services (when kept), Autoupdate,
# Updater.app, then the framework itself. Downloader.xpc keeps the entitlements it ships with.
if [[ -d "$SPARKLE" ]]; then
  SPARKLE_B="${SPARKLE}/Versions/B"
  if [[ -d "${SPARKLE_B}/XPCServices/Installer.xpc" ]]; then
    sign_nested "${SPARKLE_B}/XPCServices/Installer.xpc"
  fi
  if [[ -d "${SPARKLE_B}/XPCServices/Downloader.xpc" ]]; then
    sign_nested "${SPARKLE_B}/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
  fi
  sign_nested "${SPARKLE_B}/Autoupdate"
  sign_nested "${SPARKLE_B}/Updater.app"
  sign_nested "$SPARKLE"
fi

# Everything else, deepest first: helper bundles (.xpc, .app) and loose dylibs and executables
# before the framework that holds them. A file inside a helper bundle is sealed by that bundle's
# own signature, so it is not signed on its own.
if [[ -d "${APP}/Contents/Frameworks" ]]; then
  while IFS= read -r -d '' item; do
    sign_nested "$item"
  done < <(find "${APP}/Contents/Frameworks" -depth \
             -not -path "${SPARKLE}" -not -path "${SPARKLE}/*" \( \
             \( -type d \( -name '*.xpc' -o -name '*.app' -o -name '*.framework' \) \) -o \
             \( -type f \( -name '*.dylib' -o -perm +111 \) -not -path '*.app/*' -not -path '*.xpc/*' \) \
           \) -print0)
fi

# Library validation, part of the Hardened Runtime, only loads code signed by Apple or by the
# app's own Team ID. An ad-hoc or local signature has no Team ID, so the bundled
# Sparkle.framework is refused and the app dies in dyld before main ("mapping process and
# mapped file (non-platform) have different Team IDs"). For those development signatures only,
# the app is signed with a copy of the entitlements that turns library validation off. A
# Developer ID build (MURMUR_SIGN_IDENTITY) signs with Resources/Murmur.entitlements untouched.
ENTITLEMENTS="Resources/Murmur.entitlements"
if [[ -z "${MURMUR_SIGN_IDENTITY:-}" ]]; then
  ENTITLEMENTS="build/Murmur-development.entitlements"
  cp Resources/Murmur.entitlements "${ENTITLEMENTS}"
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "${ENTITLEMENTS}"
  echo "    development signature: library validation off, so the bundled Sparkle loads"
fi

codesign --force --sign "${SIGN_IDENTITY}" \
  --identifier "${BUNDLE_ID}" \
  --entitlements "${ENTITLEMENTS}" \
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
