#!/bin/bash
# Checks, tests and packs the version in VERSION, then shows what would be published.
# Only `scripts/release.sh --publish` creates the GitHub release that installed copies update from.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "release: $*" >&2; exit 1; }
PUBLISH=""
case "${1:-}" in
  "") ;;
  --publish) PUBLISH=yes ;;
  *) fail "usage: scripts/release.sh [--publish]" ;;
esac
# A release is always built the standard way, whatever the shell has set.
unset ARCHS ASKCHATS_BUNDLE_ID ASKCHATS_FEED_URL ASKCHATS_PUBLIC_KEY ASKCHATS_UPDATE_TEST ASKCHATS_VERSION \
  ASKCHATS_OUTPUT ASKCHATS_ED_KEY_FILE ASKCHATS_DOWNLOAD_PREFIX ASKCHATS_SIGNING_DIR ASKCHATS_KEYCHAIN_UNLOCKED \
  ALLOW_NO_UPDATES

REPO="mansoub-team/SlemShadyWA"
VERSION="$(cat VERSION)"
TAG="v$VERSION"

[[ "$(git branch --show-current)" == main ]] || fail "switch to the main branch first."
[[ -z "$(git status --porcelain)" ]] || fail "commit or remove the changed files first (git status)."
HEAD_COMMIT="$(git rev-parse HEAD)"
[[ -f scripts/update-key.pub ]] || fail "scripts/update-key.pub is missing. Create the update key first."
[[ "${ALLOW_NO_FIREFOX:-}" == 1 ]] || scripts/make-extension.sh --signed >/dev/null ||
  fail "no signed Firefox add-on matches the extension. Run scripts/sign-extension.sh and commit Extension/signed, or set ALLOW_NO_FIREFOX=1."
[[ -f scripts/signing-certificate.sha1 ]] ||
  fail "scripts/signing-certificate.sha1 is missing. Write the SHA-1 printed by scripts/signing-identity.sh into it."
IDENTITY="$(scripts/signing-identity.sh find)" || fail "no signing identity. Restore it with scripts/signing-identity.sh import <file>."
SHA1="${IDENTITY%% *}"
trap 'scripts/signing-identity.sh lock' EXIT
[[ "$SHA1" == "$(tr -d '[:space:]' <scripts/signing-certificate.sha1)" ]] ||
  fail "this is not the certificate of earlier releases, so users would lose their permissions. Restore the backup."

RELEASED="$(gh release list --repo "$REPO" --limit 500 --json tagName --jq '.[].tagName')" ||
  fail "could not list the releases of $REPO. Check 'gh auth status' and that the repository exists."
if grep -qx "$TAG" <<<"$RELEASED"; then fail "$TAG is released already. Raise VERSION."; fi
NEWEST="$(sed 's/^v//' <<<"$RELEASED" | sort -V | tail -1)"
if [[ -n "$NEWEST" && "$(printf '%s\n%s\n' "$NEWEST" "$VERSION" | sort -V | tail -1)" != "$VERSION" ]]; then
  fail "VERSION $VERSION is older than the released $NEWEST, so nobody would update to it."
fi
REMOTE_MAIN="$(git ls-remote origin refs/heads/main | cut -f1)"
if [[ "$REMOTE_MAIN" != "$HEAD_COMMIT" ]]; then
  [[ -z "$PUBLISH" ]] || fail "main is not pushed. Push it, then run this again."
  echo "Note: main is not pushed yet; publishing will need that."
fi

./scripts/test.sh
./scripts/package.sh
codesign -d -r- dist/AskChats.app 2>/dev/null | grep -qi "certificate leaf = H\"$SHA1\"" ||
  fail "the built app is not signed with the release certificate."
[[ -f dist/appcast.xml ]] || fail "no appcast.xml was written."
[[ -z "$(git status --porcelain)" ]] || fail "building changed tracked files. Commit them and run this again."

FILES=(
  "dist/AskChats-$VERSION.dmg" "dist/AskChats-$VERSION.dmg.sha256"
  "dist/AskChats-$VERSION.zip" "dist/AskChats-$VERSION.zip.sha256"
  dist/appcast.xml scripts/download-askchats.sh
)
echo
echo "Release $TAG of $REPO from commit $HEAD_COMMIT, not a prerelease, marked latest:"
ls -l "${FILES[@]}"
cat "dist/AskChats-$VERSION.dmg.sha256" "dist/AskChats-$VERSION.zip.sha256"

if [[ -z "$PUBLISH" ]]; then
  echo "Nothing was published. Run scripts/release.sh --publish to do it."
  exit 0
fi
# Installed copies read releases/latest/download, which skips prereleases.
gh release create "$TAG" --repo "$REPO" --target "$HEAD_COMMIT" --title "AskChats $VERSION" \
  --generate-notes --latest "${FILES[@]}"
