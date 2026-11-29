#!/usr/bin/env bash
#
# Build a Developer ID signed, notarized, stapled DMG of Murmur for the Mac.
#
#   MURMUR_SIGN_IDENTITY="Developer ID Application: <Name> (8G3H3PA9XJ)" Scripts/release-mac.sh
#
# Environment:
#   MURMUR_SIGN_IDENTITY   Developer ID Application identity (required). List them with
#                          `security find-identity -v -p codesigning`.
#   MURMUR_NOTARY_PROFILE  notarytool keychain profile (default: murmur-notary). Create it once
#                          with `xcrun notarytool store-credentials murmur-notary ...`.
#   MURMUR_UNIVERSAL       1 (default) builds arm64 + x86_64; 0 builds the host arch only.
#   MURMUR_RELEASE_DIR     where the DMG and logs go (default: build/release).
#   MURMUR_VERSION         marketing version, e.g. 0.1.2 (default: Resources/Info.plist's).
#   MURMUR_BUILD           build number; must go up every release, because it is what Sparkle
#                          compares (default: Resources/Info.plist's).
#   MURMUR_RELEASES_REPO   the public releases-only repo that hosts the DMGs and appcast.xml
#                          (default: Aariz-Nanji/murmur-releases). The source repo stays private.
#   MURMUR_APPCAST_URL     the update feed baked into the app (default: that repo's
#                          releases/latest/download/appcast.xml; see Scripts/bundle.sh).
#   MURMUR_SPARKLE_BIN     directory with Sparkle's sign_update (default: .build/artifacts, then
#                          ~/Developer/SparkleTools; see Scripts/sparkle-bin.sh).
#   MURMUR_SPARKLE_PUBLIC_KEY  or Resources/SparklePublicKey.txt: the EdDSA public key. Required.
#   Appcast settings (MURMUR_SPARKLE_ACCOUNT, MURMUR_SPARKLE_KEY_FILE, MURMUR_DOWNLOAD_URL,
#   MURMUR_RELEASE_NOTES_URL) pass through to Scripts/make-appcast.sh.
#
# Flags:
#   --skip-notarize        sign and package only (no notarytool, no stapler, no Gatekeeper
#                          assessment, which would fail on an un-notarized build anyway).
#   --no-appcast           do not sign the DMG for Sparkle or write appcast.xml.
#
# Steps: build universal -> sign app (Sparkle's helpers, then the framework, then the app) ->
# notarize + staple the app -> DMG with the app and an Applications link -> sign, notarize,
# staple the DMG -> verify (stapler, spctl on the DMG and on the app inside the mounted DMG) ->
# SHA-256 -> EdDSA-sign the final DMG and write appcast.xml beside it.

set -euo pipefail

SKIP_NOTARIZE=0
APPCAST=1
for arg in "$@"; do
  case "$arg" in
    --skip-notarize) SKIP_NOTARIZE=1 ;;
    --no-appcast) APPCAST=0 ;;
    -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Murmur"
APP="build/${APP_NAME}.app"
ENTITLEMENTS="Resources/Murmur.entitlements"
BUNDLE_ID="com.aariznanji.murmur"

: "${MURMUR_SIGN_IDENTITY:?set MURMUR_SIGN_IDENTITY to a Developer ID Application identity}"
export MURMUR_SIGN_IDENTITY
export MURMUR_UNIVERSAL="${MURMUR_UNIVERSAL:-1}"
NOTARY_PROFILE="${MURMUR_NOTARY_PROFILE:-murmur-notary}"
OUT="${MURMUR_RELEASE_DIR:-build/release}"
export MURMUR_RELEASES_REPO="${MURMUR_RELEASES_REPO:-Aariz-Nanji/murmur-releases}"
export MURMUR_APPCAST_URL="${MURMUR_APPCAST_URL:-https://github.com/${MURMUR_RELEASES_REPO}/releases/latest/download/appcast.xml}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

if [[ "$MURMUR_SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
  echo "error: MURMUR_SIGN_IDENTITY must be a 'Developer ID Application: …' identity" >&2
  exit 1
fi
if ! security find-identity -v -p codesigning | grep -qF "\"${MURMUR_SIGN_IDENTITY}\""; then
  echo "error: identity not found in the keychain: ${MURMUR_SIGN_IDENTITY}" >&2
  exit 1
fi

# Find Sparkle's tools now rather than after a long notarized build.
if [[ $APPCAST -eq 1 ]]; then
  Scripts/sparkle-bin.sh >/dev/null
fi

VERSION="${MURMUR_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)}"
BUILD="${MURMUR_BUILD:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)}"
export MURMUR_VERSION="$VERSION" MURMUR_BUILD="$BUILD"
SUFFIX="$([[ "$MURMUR_UNIVERSAL" == "1" ]] && echo universal || uname -m)"
DMG="${OUT}/${APP_NAME}-${VERSION}-${SUFFIX}.dmg"

step() { printf '\n==> %s\n' "$*"; }

# Submit a file to the notary service and wait. Saves the JSON result and the notary log; fails
# (after printing the log) unless the status is Accepted.
notarize() {
  local file="$1" tag="$2"
  local result="${OUT}/notary-${tag}.json"
  xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait \
    --output-format json > "$result" || true
  local id status
  id="$(plutil -extract id raw -o - "$result" 2>/dev/null || true)"
  status="$(plutil -extract status raw -o - "$result" 2>/dev/null || true)"
  echo "    submission ${id:-?}: ${status:-unknown}"
  if [[ -n "$id" ]]; then
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" "${OUT}/notary-${tag}-log.json" \
      >/dev/null 2>&1 || true
  fi
  if [[ "$status" != "Accepted" ]]; then
    echo "error: notarization of $(basename "$file") was not accepted" >&2
    cat "$result" >&2
    [[ -f "${OUT}/notary-${tag}-log.json" ]] && cat "${OUT}/notary-${tag}-log.json" >&2
    exit 1
  fi
}

step "Building ${APP_NAME} ${VERSION} (${BUILD}) (universal=${MURMUR_UNIVERSAL}), signed by ${MURMUR_SIGN_IDENTITY}"
make bundle

EXE="${APP}/Contents/MacOS/${APP_NAME}"
ARCHS="$(lipo -archs "$EXE")"
echo "    archs: ${ARCHS}"
if [[ "$MURMUR_UNIVERSAL" == "1" && ( "$ARCHS" != *x86_64* || "$ARCHS" != *arm64* ) ]]; then
  echo "error: expected a universal (x86_64 arm64) executable, got: ${ARCHS}" >&2
  exit 1
fi
BUILT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
[[ "$BUILT_VERSION" == "$VERSION" ]] || { echo "error: bundle version ${BUILT_VERSION} != ${VERSION}" >&2; exit 1; }
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "${APP}/Contents/Info.plist")"
[[ "$BUILT_BUILD" == "$BUILD" ]] || { echo "error: bundle build ${BUILT_BUILD} != ${BUILD}" >&2; exit 1; }

# A release without the updater's trust root can never be updated by Sparkle, so refuse to ship
# one rather than strand everyone who installs it.
FEED="$(/usr/libexec/PlistBuddy -c 'Print SUFeedURL' "${APP}/Contents/Info.plist" 2>/dev/null || true)"
if ! /usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "${APP}/Contents/Info.plist" >/dev/null 2>&1; then
  echo "error: no SUPublicEDKey. Set MURMUR_SPARKLE_PUBLIC_KEY or write Resources/SparklePublicKey.txt" >&2
  echo "       (README -> Updates)." >&2
  exit 1
fi
[[ -d "${APP}/Contents/Frameworks/Sparkle.framework" ]] \
  || { echo "error: Sparkle.framework is not embedded" >&2; exit 1; }
echo "    update feed: ${FEED}"
[[ "$FEED" == "$MURMUR_APPCAST_URL" ]] \
  || { echo "error: SUFeedURL ${FEED} != ${MURMUR_APPCAST_URL}" >&2; exit 1; }

# bundle.sh already signed with the identity; re-sign the outer app explicitly so this script
# alone defines the release signature, then check it.
step "Signing the app"
codesign --force --timestamp --options runtime --entitlements "$ENTITLEMENTS" \
  --identifier "$BUNDLE_ID" --sign "$MURMUR_SIGN_IDENTITY" "$APP"
codesign --verify --strict --deep -vvv "$APP"
codesign -dvvv "$APP" 2>&1 | tee "${OUT}/codesign-app.txt" \
  | grep -E '^(Identifier|Authority|TeamIdentifier|Timestamp|CodeDirectory)' || true
grep -q 'flags=0x10000(runtime)' "${OUT}/codesign-app.txt" \
  || { echo "error: hardened runtime flag missing" >&2; exit 1; }
grep -q '^Timestamp=' "${OUT}/codesign-app.txt" \
  || { echo "error: no secure timestamp" >&2; exit 1; }
grep -qF "Authority=${MURMUR_SIGN_IDENTITY}" "${OUT}/codesign-app.txt" \
  || { echo "error: unexpected signing authority" >&2; exit 1; }

# bundle.sh signed the nested code inside out. Check that each piece of Sparkle carries the same
# Developer ID, the hardened runtime and a secure timestamp: notarization requires them of every
# executable in the bundle, not just the outer one.
SPARKLE_B="${APP}/Contents/Frameworks/Sparkle.framework/Versions/B"
for nested in "${SPARKLE_B}/XPCServices/Installer.xpc" "${SPARKLE_B}/XPCServices/Downloader.xpc" \
              "${SPARKLE_B}/Autoupdate" "${SPARKLE_B}/Updater.app" \
              "${APP}/Contents/Frameworks/Sparkle.framework"; do
  [[ -e "$nested" ]] || continue
  info="$(codesign -dvvv "$nested" 2>&1)"
  if ! grep -qF "Authority=${MURMUR_SIGN_IDENTITY}" <<<"$info" \
     || ! grep -q 'flags=0x10000(runtime)' <<<"$info" \
     || ! grep -q '^Timestamp=' <<<"$info"; then
    echo "error: ${nested#"${APP}/"} is not Developer ID signed with the hardened runtime and a timestamp" >&2
    echo "$info" >&2
    exit 1
  fi
  echo "    ok: ${nested#"${APP}/"}"
done

if [[ $SKIP_NOTARIZE -eq 0 ]]; then
  step "Notarizing the app"
  ZIP="${OUT}/${APP_NAME}-notarize.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP" app
  rm -f "$ZIP"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
fi

step "Building ${DMG}"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/murmur-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "${STAGE}/${APP_NAME}.app"
ln -s /Applications "${STAGE}/Applications"
rm -f "$DMG"
hdiutil create -volname "${APP_NAME} ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$MURMUR_SIGN_IDENTITY" "$DMG"
codesign --verify -vvv "$DMG"

if [[ $SKIP_NOTARIZE -eq 0 ]]; then
  step "Notarizing the DMG"
  notarize "$DMG" dmg
  xcrun stapler staple "$DMG"

  step "Verifying"
  xcrun stapler validate "$APP"
  xcrun stapler validate "$DMG"
  spctl -a -vvv -t open --context context:primary-signature "$DMG" 2>&1 | tee "${OUT}/spctl-dmg.txt"
  grep -q 'accepted' "${OUT}/spctl-dmg.txt" && grep -q 'source=Notarized Developer ID' "${OUT}/spctl-dmg.txt" \
    || { echo "error: Gatekeeper did not accept the DMG as Notarized Developer ID" >&2; exit 1; }

  MNT="$(mktemp -d "${TMPDIR:-/tmp}/murmur-mnt.XXXXXX")"
  hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null
  trap 'hdiutil detach "$MNT" -quiet 2>/dev/null || true; rm -rf "$STAGE"' EXIT
  spctl -a -vvv -t exec "${MNT}/${APP_NAME}.app" 2>&1 | tee "${OUT}/spctl-app.txt"
  lipo -archs "${MNT}/${APP_NAME}.app/Contents/MacOS/${APP_NAME}"
  grep -q 'source=Notarized Developer ID' "${OUT}/spctl-app.txt" \
    || { echo "error: Gatekeeper did not accept the app inside the DMG" >&2; exit 1; }
  hdiutil detach "$MNT" -quiet
fi

shasum -a 256 "$DMG" | tee "${DMG}.sha256"

# Last, because stapling rewrites the DMG and the EdDSA signature covers its exact bytes.
if [[ $APPCAST -eq 1 ]]; then
  step "Signing for Sparkle and writing the appcast"
  Scripts/make-appcast.sh "$DMG" "${OUT}/appcast.xml"
fi

echo
echo "Built ${DMG}"
[[ $APPCAST -eq 1 ]] && echo "Appcast ${OUT}/appcast.xml"
[[ $SKIP_NOTARIZE -eq 1 ]] && echo "(not notarized: --skip-notarize)"
exit 0
