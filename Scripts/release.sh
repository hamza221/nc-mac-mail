#!/usr/bin/env bash
# SPDX-FileCopyrightText: Hamza Mahjoubi
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Cut a release: build, sign, notarize and staple the DMG, publish it as a GitHub release,
# and add it to the in-app update feed (appcast.xml, ADR-0108).
#
#   NOTARY_PROFILE=<notarytool keychain profile> Scripts/release.sh
#
# Stable versions (1.0.1) are released from prod, pre-releases (1.1.0-beta) from main
# (ADR-0150). Run on a clean, pushed checkout of that branch, with MARKETING_VERSION and
# CURRENT_PROJECT_VERSION bumped for this release. A pre-release is published as a GitHub
# pre-release and only offered on the beta update channel.
#
# The update feed lives on main whichever branch is released: installed apps read it there.
# It is edited in a temporary worktree of origin/main, so this checkout never changes.
#
# Safe to run again after a failure. Everything that can fail locally (build, notarization,
# signing, writing and validating the feed) happens before anything is published. If the
# tag or the GitHub release already exist from an earlier attempt on this same commit, they
# are reused and the DMG asset is replaced; the feed item always signs the DMG uploaded by
# the run that pushes it.
#
# Environment:
#   NOTARY_PROFILE       required; see `xcrun notarytool store-credentials`.
#   CODE_SIGN_IDENTITY   default "Developer ID Application".
#   DEVELOPMENT_TEAM     default 5L5C5L86RV.
#   SPARKLE_KEY_ACCOUNT  Keychain account of the EdDSA update key; default nc-mac-mail.
#   DERIVED_DATA         passed through to make-dmg.sh.
#   NOTES_FILE           Markdown release notes; default: GitHub's generated PR list.
#
# This runs locally rather than on CI because the EdDSA private key lives in the release
# manager's Keychain, and each appcast item signs the exact bytes of the DMG it names: an
# asset uploaded by anything else breaks every update to that version.

set -euo pipefail

cd "$(dirname "$0")/.."

die() { echo "error: $*" >&2; exit 1; }

: "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"
export CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:-Developer ID Application}"
export DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-5L5C5L86RV}"
export DERIVED_DATA="${DERIVED_DATA:-$(mktemp -d /tmp/nextcloudmail-release.XXXXXX)}"
KEY_ACCOUNT="${SPARKLE_KEY_ACCOUNT:-nc-mac-mail}"
REPO="hamza221/nc-mac-mail"
APPCAST="appcast.xml"
MARKER="<!-- items: newest first -->"

# --- Preflight ---------------------------------------------------------------
# Everything that can be known before a build is checked before one.

command -v gh >/dev/null || die "gh not found"
command -v xmllint >/dev/null || die "xmllint not found"
[[ -z "$(git status --porcelain)" ]] || die "working tree is not clean"
[[ -z "${NOTES_FILE:-}" || -s "$NOTES_FILE" ]] || die "NOTES_FILE $NOTES_FILE is missing or empty"

SETTINGS="$(xcodebuild -project NextcloudMail.xcodeproj -target NextcloudMail \
  -configuration Release -showBuildSettings 2>/dev/null)"
setting() { awk -v key="$1" '$1 == key && $2 == "=" { print $3; exit }' <<<"$SETTINGS"; }
VERSION="$(setting MARKETING_VERSION)"
BUILD="$(setting CURRENT_PROJECT_VERSION)"
[[ -n "$VERSION" ]] || die "no MARKETING_VERSION in the build settings"
[[ -n "$BUILD" ]] || die "no CURRENT_PROJECT_VERSION in the build settings"
TAG="v$VERSION"
DMG="build/NextcloudMail-$VERSION.dmg"

# The version decides the branch, so a stable release cannot leave main by mistake.
if [[ "$VERSION" == *-* ]]; then BRANCH=main; else BRANCH=prod; fi
[[ "$(git branch --show-current)" == "$BRANCH" ]] || die "$VERSION is released from $BRANCH"
git fetch -q --tags origin main prod
COMMIT="$(git rev-parse HEAD)"
[[ "$COMMIT" == "$(git rev-parse "origin/$BRANCH")" ]] || die "$BRANCH is not the same as origin/$BRANCH"

# Outside the repository, so it never shows up in this checkout's status.
FEED_DIR="$(mktemp -d /tmp/nextcloudmail-feed.XXXXXX)"
trap 'git worktree remove --force "$FEED_DIR" 2>/dev/null || true' EXIT
git worktree add -q --detach "$FEED_DIR" origin/main
grep -qF "$MARKER" "$FEED_DIR/$APPCAST" || die "$APPCAST on main has lost its insertion marker"
Scripts/check-release-order.py "$VERSION" "$BUILD" "$FEED_DIR/$APPCAST"

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  [[ "$(git rev-list -n 1 "$TAG")" == "$COMMIT" ]] || die "tag $TAG already exists on another commit"
  echo "== $TAG exists on this commit; resuming"
fi

# --- Build -------------------------------------------------------------------

Scripts/make-dmg.sh build

APP="$DERIVED_DATA/Build/Products/Release/NextcloudMail.app"
SPARKLE_BIN="$DERIVED_DATA/SourcePackages/artifacts/sparkle/Sparkle/bin"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
[[ "$(plist CFBundleShortVersionString)" == "$VERSION" && "$(plist CFBundleVersion)" == "$BUILD" ]] \
  || die "the built app is not $VERSION ($BUILD)"
MIN_OS="$(plist LSMinimumSystemVersion)"

# --- Notarize ----------------------------------------------------------------

# make-dmg.sh signed the DMG with the release certificate.
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature "$DMG" || die "Gatekeeper rejects $DMG"

# Stapling rewrites the DMG, so the update signature has to come after it.
SIGNATURE="$("$SPARKLE_BIN/sign_update" --account "$KEY_ACCOUNT" "$DMG")"

# --- Feed --------------------------------------------------------------------
# Written, validated and committed in the worktree now; pushed only once the asset is up.
# main may have moved, or gained a release, while Apple was notarizing.

git fetch -q origin main
git -C "$FEED_DIR" checkout -q --detach origin/main
Scripts/check-release-order.py "$VERSION" "$BUILD" "$FEED_DIR/$APPCAST"

PRERELEASE=()
CHANNEL=""
if [[ "$VERSION" == *-* ]]; then
  PRERELEASE=(--prerelease)
  CHANNEL="<sparkle:channel>beta</sparkle:channel>"
fi

if [[ -n "${NOTES_FILE:-}" ]]; then
  NOTES="$(<"$NOTES_FILE")"
else
  # Generated without needing the tag or the release to exist yet.
  NOTES="$(gh api -X POST "repos/$REPO/releases/generate-notes" \
    -f tag_name="$TAG" -f target_commitish="$COMMIT" --jq .body)"
fi

# Markdown release notes, because Sparkle renders HTML ones in a web view (ADR-0108).
ITEM="    <item>
      <title>$VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>${CHANNEL:+
      $CHANNEL}
      <description sparkle:format=\"markdown\"><![CDATA[${NOTES//]]>/]] >}]]></description>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/$TAG</sparkle:fullReleaseNotesLink>
      <enclosure url=\"https://github.com/$REPO/releases/download/$TAG/NextcloudMail-$VERSION.dmg\" type=\"application/octet-stream\" $SIGNATURE/>
    </item>"
ITEM="$ITEM" MARKER="$MARKER" awk '{ print } index($0, ENVIRON["MARKER"]) { print ENVIRON["ITEM"] }' \
  "$FEED_DIR/$APPCAST" >"$FEED_DIR/$APPCAST.new"
xmllint --noout "$FEED_DIR/$APPCAST.new" || die "the new $APPCAST is not valid XML"
mv "$FEED_DIR/$APPCAST.new" "$FEED_DIR/$APPCAST"
git -C "$FEED_DIR" commit -q -m "Appcast: $VERSION" -- "$APPCAST"

# --- Publish -----------------------------------------------------------------

trap 'echo "error: publishing stopped. Run this script again; it reuses the tag and the release." >&2' ERR

git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag "$TAG" "$COMMIT"
git push -q origin "refs/tags/$TAG"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  # The feed item about to go out signs this run's DMG, so this run's DMG must be the asset.
  gh release upload "$TAG" "$DMG" --repo "$REPO" --clobber
else
  gh release create "$TAG" "$DMG" --repo "$REPO" --verify-tag --notes-file - \
    --title "Nextcloud Mail for macOS $VERSION" "${PRERELEASE[@]+"${PRERELEASE[@]}"}" <<<"$NOTES"
fi

# The feed goes out last: an item must never point at an asset that is not there yet.
git -C "$FEED_DIR" push -q origin HEAD:main

echo "== released $TAG ($BUILD)"
