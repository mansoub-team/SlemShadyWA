#!/bin/bash
# Builds dist/AskChats.app for Apple silicon and Intel and signs it with the identity of
# scripts/signing-identity.sh, or ad hoc when there is none.
# For a quicker build for this Mac only: ARCHS="$(uname -m)" scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

RELEASED_ID="com.elbedwehy.askchats"
BUNDLE_ID="${ASKCHATS_BUNDLE_ID:-$RELEASED_ID}"
# The overrides serve scripts/test-update.sh. The released app can never be built to look elsewhere.
if [[ -n "${ASKCHATS_FEED_URL:-}${ASKCHATS_PUBLIC_KEY:-}${ASKCHATS_UPDATE_TEST:-}" && "$BUNDLE_ID" == "$RELEASED_ID" ]]; then
  echo "A test feed, key or mark needs a throwaway ASKCHATS_BUNDLE_ID." >&2
  exit 1
fi
FEED_URL="${ASKCHATS_FEED_URL:-https://github.com/mansoub-team/SlemShadyWA/releases/latest/download/appcast.xml}"
PUBLIC_KEY="${ASKCHATS_PUBLIC_KEY:-$(cat scripts/update-key.pub 2>/dev/null || true)}"

VERSION="${ASKCHATS_VERSION:-$(cat VERSION)}"
# Sparkle and macOS compare these number by number, so VERSION is also the build number.
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "VERSION must be up to three numbers, such as 1.4.2, not '$VERSION'." >&2
  exit 1
fi
ARCHS="${ARCHS:-arm64 x86_64}"
APP="${ASKCHATS_OUTPUT:-dist}/AskChats.app"
SLICES=()
TOOL_SLICES=()
for arch in $ARCHS; do
  swift build -c release --product AskChats --triple "$arch-apple-macosx14.0"
  swift build -c release --product AskChatsTool --triple "$arch-apple-macosx14.0"
  BIN="$(swift build -c release --triple "$arch-apple-macosx14.0" --show-bin-path)"
  SLICES+=("$BIN/AskChats")
  TOOL_SLICES+=("$BIN/AskChatsTool")
done
ICONSET=".build/AskChats.iconset"

rm -rf "$APP" "$ICONSET"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks" "$APP/Contents/Helpers"
lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/AskChats"
lipo -create "${TOOL_SLICES[@]}" -output "$APP/Contents/Helpers/askchats"
# ditto keeps the framework's links; a plain copy would break its signature.
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/AskChats"
strip -x "$APP/Contents/MacOS/AskChats" "$APP/Contents/Helpers/askchats"
cp LICENSE THIRD_PARTY_LICENSES.txt "$APP/Contents/Resources/"
# Resource bundles of dependencies, when there are any.
for bundle in "$BIN"/*.bundle; do
  if [[ -d "$bundle" ]]; then cp -R "$bundle" "$APP/Contents/Resources/"; fi
done
bash scripts/make-extension.sh
# Release versions of Firefox only take an add-on Mozilla signed, and only the one made from today's sources ships.
if SIGNED="$(scripts/make-extension.sh --signed)"; then
  cp "$SIGNED" "$APP/Contents/Resources/askchats-firefox.xpi"
else
  cat >&2 <<'WARNING'
************************************************************************
WARNING: no signed Firefox add-on matches the current extension, so this
build ships NONE and cannot set up Firefox. Sign it with:
scripts/sign-extension.sh <file with the issuer> <file with the secret>
************************************************************************
WARNING
fi
if [[ -d AgentSkill ]]; then ditto AgentSkill "$APP/Contents/Resources/AgentSkill"; fi

swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AskChats.icns"

KEY_ENTRY=""
if [[ -n "$PUBLIC_KEY" ]]; then
  KEY_ENTRY="<key>SUPublicEDKey</key><string>$PUBLIC_KEY</string>"
else
  echo "WARNING: scripts/update-key.pub is missing, so this build will NOT update itself." >&2
fi
if [[ -n "${ASKCHATS_UPDATE_TEST:-}" ]]; then
  # Invented data only, and plain HTTP to this Mac for the local feed.
  EXTRA="<key>AskChatsUpdateTest</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>"
else
  EXTRA="<key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>com.elbedwehy.askchats.archive</string>
    <key>UTTypeDescription</key><string>AskChats Archive</string>
    <key>UTTypeConformsTo</key><array><string>com.apple.package</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>askchats</string></array></dict>
  </dict></array>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>AskChats</string>
  <key>CFBundleIconFile</key><string>AskChats</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>AskChats</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>AskChats asks your browser for the WhatsApp number that is signed in, and reads your chats only for numbers you agreed to sync. It never sends or changes anything.</string>
  <key>SUFeedURL</key><string>$FEED_URL</string>
  $KEY_ENTRY
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>10800</integer>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SURequireSignedFeed</key><true/>
  <key>SUEnableSystemProfiling</key><false/>
  $EXTRA
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# The hardened runtime keeps other programs from injecting code to borrow the app's permissions.
# A certificate without an Apple team cannot pass library validation, and Apple events need their own entry.
ENTITLEMENTS=".build/entitlements"
mkdir -p "$ENTITLEMENTS"
entitlements() {
  local file="$1" key
  shift
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<plist version="1.0"><dict>'
    for key in "$@"; do echo "<key>$key</key><true/>"; done
    echo '</dict></plist>'
  } >"$file"
}
entitlements "$ENTITLEMENTS/app.plist" com.apple.security.cs.disable-library-validation com.apple.security.automation.apple-events
entitlements "$ENTITLEMENTS/tool.plist" com.apple.security.automation.apple-events

# A requirement naming the certificate, not this build's hash, is what keeps permissions across updates.
APP_REQUIREMENT=()
TOOL_REQUIREMENT=()
if IDENTITY="$(scripts/signing-identity.sh find 2>/dev/null)"; then
  SHA1="${IDENTITY%% *}"
  APP_REQUIREMENT=(-r="designated => identifier \"$BUNDLE_ID\" and certificate leaf = H\"$SHA1\"")
  TOOL_REQUIREMENT=(-r="designated => identifier \"$BUNDLE_ID.tool\" and certificate leaf = H\"$SHA1\"")
  sign() { scripts/signing-identity.sh codesign --force --options runtime --timestamp=none "$@"; }
  # One unlock for all the signatures below, and the keychain is locked again however the build ends.
  scripts/signing-identity.sh unlock
  trap 'scripts/signing-identity.sh lock' EXIT
  export ASKCHATS_KEYCHAIN_UNLOCKED=1
else
  cat >&2 <<'WARNING'
************************************************************************
WARNING: no signing identity, so this build is signed AD HOC.
macOS will forget its permissions with every new build. Do not release it.
Create the identity once with: scripts/signing-identity.sh
************************************************************************
WARNING
  sign() { codesign --force --sign - --options runtime "$@"; }
fi

# Inside out: everything is signed before the thing that contains it.
FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
sign "$FRAMEWORK/Versions/Current/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$FRAMEWORK/Versions/Current/XPCServices/Downloader.xpc"
sign "$FRAMEWORK/Versions/Current/Autoupdate"
sign "$FRAMEWORK/Versions/Current/Updater.app"
sign "$FRAMEWORK"
sign --identifier "$BUNDLE_ID.tool" --entitlements "$ENTITLEMENTS/tool.plist" \
  ${TOOL_REQUIREMENT[@]+"${TOOL_REQUIREMENT[@]}"} "$APP/Contents/Helpers/askchats"
sign --entitlements "$ENTITLEMENTS/app.plist" ${APP_REQUIREMENT[@]+"${APP_REQUIREMENT[@]}"} "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP $VERSION"
