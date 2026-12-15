#!/usr/bin/env bash
# Publish an already built, notarized and installed release: the GitHub release (with Sparkle,
# appcast.xml is one of its assets), then (with Homebrew) the cask. It commits, pushes and
# writes nothing outside dist/; the site reads the feeds from the GitHub releases when it builds.
# Run Scripts/release.sh first. The GitHub release is created as a draft, all assets are
# uploaded, and only then is it published, so no feed ever points at a missing archive.
source "$(dirname "$0")/common.sh"
read_version
[[ $# -eq 0 ]] || die "Usage: Scripts/publish.sh (it takes no arguments)"
[[ -n "$GITHUB_REPO" ]] || die "release.env has no GITHUB_REPO: this app is not published."
need gh git curl jq

ASSETS=("$ZIP" "$DIST/$CHECKSUMS_FILE")
[[ -n "$SPARKLE_ACCOUNT" ]] && ASSETS+=("$DIST/appcast.xml")
for file in "${ASSETS[@]}" "$NOTES"; do
  [[ -f "$file" ]] || die "Missing $file. Run Scripts/release.sh first."
done
if [[ -n "$SPARKLE_ACCOUNT" ]]; then
  grep -q "sparkle:version>${BUILD_NUMBER}<" "$DIST/appcast.xml" || die "The appcast is not for build $BUILD_NUMBER."
fi
[[ -z "$(git status --porcelain)" ]] || die "Commit changes before publishing."
COMMIT=$(git rev-parse HEAD)
# HEAD is main on GitHub, or in the Deploy folder of CM: CM_DEPLOY_COMMIT on main of GitHub.
check_release_commit
(cd "$DIST" && shasum -a 256 -c "$CHECKSUMS_FILE")

stage "Check published versions"
gh release view "$TAG" --repo "$GITHUB_REPO" >/dev/null 2>&1 && die "Release $TAG already exists."
check_unpublished

stage "GitHub release $TAG"
gh release create "$TAG" --repo "$GITHUB_REPO" --target "$COMMIT" --draft \
  --title "$APP_NAME $MARKETING_VERSION" --notes-file "$NOTES" "${ASSETS[@]}"
gh release edit "$TAG" --repo "$GITHUB_REPO" --draft=false --latest
echo "PUBLISHED: $TAG on GitHub Releases."

if [[ -n "$SPARKLE_ACCOUNT" ]]; then
  # Read-only: the feed of the latest release must serve this build before anything points at it.
  stage "Check $GITHUB_FEED_URL"
  WAIT=${RELEASE_FEED_WAIT:-120} INTERVAL=${RELEASE_FEED_INTERVAL:-10}
  DEADLINE=$((SECONDS + WAIT))
  until read_feed "$GITHUB_FEED_URL"; [[ "$FEED_CODE" == 200 ]] && grep -qx "$BUILD_NUMBER" <<<"$FEED_BUILDS"; do
    ((SECONDS < DEADLINE)) || die "$GITHUB_FEED_URL has no build $BUILD_NUMBER (HTTP $FEED_CODE) after ${WAIT}s."
    sleep "$INTERVAL"
  done
  echo "FEED_LIVE: $GITHUB_FEED_URL has build $BUILD_NUMBER."
fi
if [[ -n "$HOMEBREW_CASK" ]]; then
  stage "Homebrew cask"
  # The cask refers only to an already published, checksum-verified archive.
  # Retry on its own with Scripts/release/homebrew.sh --publish if this fails.
  bash "$KIT/homebrew.sh" --publish
fi
