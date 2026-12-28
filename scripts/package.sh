#!/bin/bash
# Builds the app and packs it: a DMG for people, a zip for updates, their checksums and the
# signed update feed, all in dist/.
# The feed is signed with the key "askchats" in the login keychain (see Sparkle's generate_keys).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${ASKCHATS_VERSION:-$(cat VERSION)}"
DIST="${ASKCHATS_OUTPUT:-dist}"
# Without the key no appcast is written, and a shipped build could never update itself.
if [[ ! -f scripts/update-key.pub && -z "${ASKCHATS_PUBLIC_KEY:-}" && "${ALLOW_NO_UPDATES:-}" != 1 ]]; then
  echo "package: scripts/update-key.pub is missing. Create the update key first, or set ALLOW_NO_UPDATES=1 for a build nobody gets." >&2
  exit 1
fi
./scripts/build-app.sh
APP="$DIST/AskChats.app"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/dmg" "$STAGE/feed"
ditto "$APP" "$STAGE/dmg/AskChats.app"
ln -s /Applications "$STAGE/dmg/Applications"
cp docs/install/*.txt "$STAGE/dmg/"
DMG="AskChats-$VERSION.dmg"
ZIP="AskChats-$VERSION.zip"
rm -f "$DIST/$DMG" "$DIST/$DMG.sha256" "$DIST/$ZIP" "$DIST/$ZIP.sha256" "$DIST/appcast.xml"
hdiutil create -quiet -volname "AskChats $VERSION" -srcfolder "$STAGE/dmg" -format UDZO "$DIST/$DMG"
# ditto keeps the links inside the framework, which a plain zip would turn into copies.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$ZIP"
(cd "$DIST" && shasum -a 256 "$DMG" >"$DMG.sha256" && shasum -a 256 "$ZIP" >"$ZIP.sha256")
echo "Packed $DIST/$DMG and $DIST/$ZIP"

PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ -z "$PUBLIC_KEY" ]]; then
  echo "WARNING: no update key, so no appcast.xml was written. Installed copies will not see this build." >&2
  exit 0
fi
if [[ -n "${ASKCHATS_ED_KEY_FILE:-}" ]]; then
  KEY=(--ed-key-file "$ASKCHATS_ED_KEY_FILE")
else
  KEY=(--account askchats)
fi
PREFIX="${ASKCHATS_DOWNLOAD_PREFIX:-https://github.com/mansoub-team/SlemShadyWA/releases/download/v$VERSION/}"
cp "$DIST/$ZIP" "$STAGE/feed/"
.build/artifacts/sparkle/Sparkle/bin/generate_appcast "${KEY[@]}" \
  --download-url-prefix "$PREFIX" --maximum-deltas 0 -o "$STAGE/appcast.xml" "$STAGE/feed"

# Check the result the way an installed copy will: with the public key inside the app.
SIGNATURE="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$STAGE/appcast.xml" | head -1)"
if ! swift - "$PUBLIC_KEY" "$SIGNATURE" "$DIST/$ZIP" <<'SWIFT'
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4, let key = Data(base64Encoded: arguments[1]),
      let signature = Data(base64Encoded: arguments[2]),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
      let archive = try? Data(contentsOf: URL(fileURLWithPath: arguments[3])),
      publicKey.isValidSignature(signature, for: archive)
else { exit(1) }
SWIFT
then
  echo "The signing key does not match the app's public key. Check scripts/update-key.pub." >&2
  exit 1
fi
grep -q 'sparkle-signatures' "$STAGE/appcast.xml" || { echo "The feed itself was not signed." >&2; exit 1; }
cp "$STAGE/appcast.xml" "$DIST/appcast.xml"
echo "Wrote $DIST/appcast.xml"
