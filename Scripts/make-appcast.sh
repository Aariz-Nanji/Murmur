#!/usr/bin/env bash
#
# Sign a finished (notarized, stapled) Murmur DMG for Sparkle and write the appcast that offers it.
#
#   Scripts/make-appcast.sh build/release/Murmur-0.1.2-universal.dmg [build/release/appcast.xml]
#
# Run by Scripts/release-mac.sh as its last step; runnable on its own to re-sign a DMG.
#
# The versions and the minimum macOS are read from the app inside the DMG, not passed in, so the
# appcast cannot disagree with what it points at. The feed holds only the newest release: every
# Murmur build has the same minimum macOS, so an older entry would never be chosen.
#
# Environment:
#   MURMUR_SPARKLE_KEY_FILE   file holding the base64 EdDSA private key (the format
#                             `generate_keys -x` writes). When unset, the key is read from the
#                             login keychain, which is Sparkle's default and the recommended place.
#   MURMUR_SPARKLE_ACCOUNT    keychain account the key was generated under (default: murmur).
#   MURMUR_RELEASES_REPO      the public releases-only repo (default: Aariz-Nanji/murmur-releases).
#   MURMUR_DOWNLOAD_URL       the DMG's public URL (default: that repo's release asset,
#                             https://github.com/<repo>/releases/download/v<version>/<dmg>).
#   MURMUR_RELEASE_NOTES_URL  shown in Sparkle's update window (default: that repo's release page).
#   MURMUR_SPARKLE_BIN        directory with sign_update (default: SwiftPM's Sparkle artifact,
#                             then ~/Developer/SparkleTools; see Scripts/sparkle-bin.sh).
#
# The private key is never printed, logged or copied: sign_update reads it itself.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DMG="${1:?usage: Scripts/make-appcast.sh <dmg> [appcast.xml]}"
[[ -f "$DMG" ]] || { echo "error: no such file: $DMG" >&2; exit 1; }
DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
APPCAST="${2:-$(dirname "$DMG")/appcast.xml}"
# Releases live in a separate public repo; the source repo stays private (README -> Updates).
REPO_URL="https://github.com/${MURMUR_RELEASES_REPO:-Aariz-Nanji/murmur-releases}"

BIN="$(Scripts/sparkle-bin.sh)"
SIGN_UPDATE="${BIN}/sign_update"

# Read the bundle inside the image.
MNT="$(mktemp -d "${TMPDIR:-/tmp}/murmur-appcast.XXXXXX")"
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null
trap 'hdiutil detach "$MNT" -quiet 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true' EXIT
PLIST="${MNT}/Murmur.app/Contents/Info.plist"
[[ -f "$PLIST" ]] || { echo "error: no Murmur.app in $DMG" >&2; exit 1; }
read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
VERSION="$(read_key CFBundleShortVersionString)"
BUILD="$(read_key CFBundleVersion)"
MIN_OS="$(read_key LSMinimumSystemVersion)"
PUBLIC_KEY="$(read_key SUPublicEDKey)"
hdiutil detach "$MNT" -quiet
trap - EXIT
rmdir "$MNT" 2>/dev/null || true
[[ -n "$VERSION" && -n "$BUILD" && -n "$MIN_OS" ]] || { echo "error: version keys missing from the app's Info.plist" >&2; exit 1; }
[[ -n "$PUBLIC_KEY" ]] || { echo "error: the app has no SUPublicEDKey, so nothing signed here could update it" >&2; exit 1; }

DOWNLOAD_URL="${MURMUR_DOWNLOAD_URL:-${REPO_URL}/releases/download/v${VERSION}/$(basename "$DMG")}"
NOTES_URL="${MURMUR_RELEASE_NOTES_URL:-${REPO_URL}/releases/tag/v${VERSION}}"

KEY_ARGS=()
if [[ -n "${MURMUR_SPARKLE_KEY_FILE:-}" ]]; then
  KEY_ARGS=(--ed-key-file "$MURMUR_SPARKLE_KEY_FILE")
else
  KEY_ARGS=(--account "${MURMUR_SPARKLE_ACCOUNT:-murmur}")
fi

# Prints: sparkle:edSignature="…" length="…"
ATTRS="$("$SIGN_UPDATE" "${KEY_ARGS[@]}" "$DMG")"
SIGNATURE="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$ATTRS")"
LENGTH="$(sed -n 's/.*length="\([0-9]*\)".*/\1/p' <<<"$ATTRS")"
[[ -n "$SIGNATURE" && -n "$LENGTH" ]] || { echo "error: sign_update gave no signature" >&2; exit 1; }
[[ "$LENGTH" == "$(stat -f %z "$DMG")" ]] || { echo "error: signed length does not match the file" >&2; exit 1; }

# The check that matters: does the key this was signed with match the public key inside the app
# it will update? A mismatch here is an update every installed copy would refuse.
#
# Verified with the public key alone, through OpenSSL when it supports Ed25519 (Homebrew's does;
# the system LibreSSL does not). Skipped rather than failed without it: Sparkle verifies again on
# every Mac before it installs anything.
if ! python3 -I - "$DMG" "$SIGNATURE" "$PUBLIC_KEY" <<'PY'
import base64, os, subprocess, sys, tempfile
dmg, sig, pub = sys.argv[1:4]
raw_pub = base64.b64decode(pub)
if len(raw_pub) != 32:
    sys.exit("SUPublicEDKey is not a 32-byte Ed25519 key")
der = bytes.fromhex("302a300506032b6570032100") + raw_pub  # SubjectPublicKeyInfo for Ed25519
for openssl in ("/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "openssl"):
    try:
        out = subprocess.run([openssl, "version"], capture_output=True, text=True)
    except FileNotFoundError:
        continue
    words = out.stdout.split()
    if len(words) < 2 or words[0] != "OpenSSL" or int(words[1].split(".")[0]) < 3:
        continue  # LibreSSL, or an OpenSSL too old for Ed25519 over a whole file
    with tempfile.TemporaryDirectory() as d:
        pem = os.path.join(d, "pub.der"); s = os.path.join(d, "sig")
        open(pem, "wb").write(der); open(s, "wb").write(base64.b64decode(sig))
        r = subprocess.run([openssl, "pkeyutl", "-verify", "-pubin", "-inkey", pem, "-keyform", "DER",
                            "-rawin", "-in", dmg, "-sigfile", s], capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit("EdDSA signature does not verify against the app's SUPublicEDKey")
        print("    signature verifies against the app's SUPublicEDKey")
        sys.exit(0)
print("    (no OpenSSL 3 or later here; signature not cross-checked against SUPublicEDKey)")
PY
then
  echo "error: the DMG was signed with a key that does not match the app's SUPublicEDKey" >&2
  exit 1
fi

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<<"$1"; }
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

mkdir -p "$(dirname "$APPCAST")"
cat > "$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Murmur</title>
    <link>$(xml_escape "$REPO_URL")</link>
    <description>Updates to Murmur for the Mac.</description>
    <language>en</language>
    <item>
      <title>Murmur ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>$(xml_escape "$BUILD")</sparkle:version>
      <sparkle:shortVersionString>$(xml_escape "$VERSION")</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(xml_escape "$MIN_OS")</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>$(xml_escape "$NOTES_URL")</sparkle:releaseNotesLink>
      <enclosure url="$(xml_escape "$DOWNLOAD_URL")" length="${LENGTH}" type="application/x-apple-diskimage" sparkle:edSignature="${SIGNATURE}"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "$APPCAST"

echo "    ${VERSION} (${BUILD}), macOS ${MIN_OS}+, ${LENGTH} bytes"
echo "    enclosure: ${DOWNLOAD_URL}"
echo "    wrote ${APPCAST}"
