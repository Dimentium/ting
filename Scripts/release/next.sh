#!/usr/bin/env bash
# Release the version that is on main, with one command, no arguments and no environment: the
# release command of an app's Deploy. It never raises the version and never commits or pushes:
# a Release Ticket raises it with Scripts/release/prepare.sh and the Merge train lands it on main.
# First it checks a clean tree and the commit (check_release_commit in common.sh; no branch name
# and no origin remote needed) and the release notes:
#   - in the Deploy folder of CM (CM_DEPLOY_COMMIT set; a detached HEAD, no origin): HEAD is
#     CM_DEPLOY_COMMIT and main on GitHub has it (the compare API says identical or ahead);
#   - otherwise: HEAD equal to the commit of main of GITHUB_REPO read through GitHub.
# Then the GitHub release of the version decides:
#   - none: build, sign, notarize and install it (Scripts/release.sh), then publish it
#     (Scripts/publish.sh). APP_IDENTITY and NOTARY_PROFILE are optional: signing_defaults
#     (common.sh) takes the one Developer ID Application identity of the Keychain and `ting`;
#   - published, but the Homebrew cask is stale: publish only the cask;
#   - published, and the cask is current (or there is none): print NOTHING_TO_RELEASE v<version>
#     and exit 0, with no build, publish or site deploy;
#   - a draft release: refuse.
# After a build or a cask, for an app with LANDING_SLUG, it runs RELEASE_SITE_DEPLOY (default
# `cm deploy landing`). All checks run before the build. A failed run is started again with the
# same command.
source "$(dirname "$0")/common.sh"

if [[ $# -gt 0 ]]; then
  echo "Usage: Scripts/release_next.sh (it takes no arguments)" >&2
  exit 2
fi
[[ -n "$GITHUB_REPO" ]] || die "release.env has no GITHUB_REPO: run Scripts/release.sh for a local signed build."
need gh git curl jq

export RELEASE_TIMING=${RELEASE_TIMING:-$(mktemp "${TMPDIR:-/tmp}/release-timing.XXXXXX")}
trap 'timing_summary' EXIT
stage "Check the state of $APP_NAME"

read_version
if [[ -n "$VERSION_SWIFT_FILE" ]]; then
  grep -qF "${VERSION_SWIFT_PREFIX}${MARKETING_VERSION}\"" "$VERSION_SWIFT_FILE" \
    || die "$VERSION_SWIFT_FILE does not hold version $MARKETING_VERSION of version.env."
fi

check_release_commit
git ls-files --error-unmatch -- "$NOTES" >/dev/null 2>&1 || die "Write and commit the release notes $NOTES first."
grep -q '[^[:space:]]' "$NOTES" || die "The release notes $NOTES are empty."

# The GitHub release state of vV: empty (none), true (draft) or false (published). All pages
# are read (drafts are listed only here); a failed page fails the whole query.
RELEASE_STATE=$(gh api --paginate "repos/$GITHUB_REPO/releases?per_page=100" \
  --jq ".[] | select(.tag_name == \"$TAG\") | .draft") || die "Cannot read the GitHub releases of $GITHUB_REPO."
[[ "$RELEASE_STATE" != *$'\n'* ]] || die "More than one GitHub release has the tag $TAG."

# The cask in the tap names this version (read-only). A missing cask is stale.
cask_is_current() {
  local json
  if ! json=$(gh api "repos/$HOMEBREW_TAP_REPO/contents/Casks/$HOMEBREW_CASK.rb"); then
    jq -e '.status == "404"' >/dev/null 2>&1 <<<"$json" || die "Cannot read the Homebrew cask $HOMEBREW_CASK."
    return 1
  fi
  jq -r '.content // ""' <<<"$json" | tr -d '\n' | base64 --decode | grep -qF "version \"$MARKETING_VERSION\""
}

case "$RELEASE_STATE" in
  true) die "A draft release $TAG exists; publish or delete it first." ;;
  false)
    if [[ -z "$HOMEBREW_CASK" ]] || cask_is_current; then
      echo "release_next: $TAG of $APP_NAME is published and its cask is current; a new version needs a Release Ticket (prepare.sh)."
      echo "NOTHING_TO_RELEASE $TAG"
      exit 0
    fi
    MODE=cask ;;
  '')
    MODE=build
    check_unpublished
    # Only a build signs: the identity and the notary profile, set or the defaults.
    signing_defaults
    signing_summary ;;
  *) die "Unexpected GitHub release state of $TAG: $RELEASE_STATE" ;;
esac
echo "release_next: mode $MODE, $APP_NAME $MARKETING_VERSION (build $BUILD_NUMBER)."

# The checks are done.
if [[ "$MODE" == cask ]]; then
  stage "Homebrew cask"
  bash "$KIT/homebrew.sh" --publish
else
  bash "$KIT/build.sh"
  bash "$KIT/publish.sh"
fi

if [[ -n "$LANDING_SLUG" && -n "$SITE_DEPLOY" ]]; then
  stage "Site: $SITE_DEPLOY"
  if command -v "${SITE_DEPLOY%% *}" >/dev/null; then
    bash -c "$SITE_DEPLOY" || die "The site deploy failed; run '$SITE_DEPLOY' again."
  else
    echo "SITE_DEPLOY: ${SITE_DEPLOY%% *} is not in PATH; publish the site with: $SITE_DEPLOY"
  fi
fi
stage "Done"
echo "RELEASE_DONE: $APP_NAME $MARKETING_VERSION (build $BUILD_NUMBER)"
