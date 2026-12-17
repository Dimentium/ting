# Shared helpers of the bobuk.io release kit. Sourced by the other kit scripts, never run.
# The kit is identical in every app repository; app facts live in release.env and version.env.
# Canonical copy: BobukKit/ReleaseKit/release. Change it there and run BobukKit/Scripts/sync.sh.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"
KIT="$ROOT/Scripts/release"

die() { echo "release: $*" >&2; exit 1; }
note() { echo "release: $*"; }

[[ -f release.env ]] || die "No release.env in $ROOT."
[[ -f version.env ]] || die "No version.env in $ROOT."
# shellcheck source=/dev/null
source ./release.env

: "${APP_NAME:?Set APP_NAME in release.env}"
: "${BUNDLE_ID:?Set BUNDLE_ID in release.env}"
APP_EXECUTABLE=${APP_EXECUTABLE:-$APP_NAME}
LEGACY_BUNDLE_IDS=${LEGACY_BUNDLE_IDS:-}
ARCHIVE_PREFIX=${ARCHIVE_PREFIX:-${APP_NAME// /}}
CHECKSUMS_FILE=${CHECKSUMS_FILE:-SHA256SUMS.txt}
INSTALL_DIR=${INSTALL_DIR:-/Applications}
GITHUB_REPO=${GITHUB_REPO:-}
LANDING_SLUG=${LANDING_SLUG:-}
SPARKLE_ACCOUNT=${SPARKLE_ACCOUNT:-}
SPARKLE_PUBLIC_KEY=${SPARKLE_PUBLIC_KEY:-}
HOMEBREW_CASK=${HOMEBREW_CASK:-}
HOMEBREW_TAP_REPO=${HOMEBREW_TAP_REPO:-bobuk-io/homebrew-tap}
TEST_ARGS=${TEST_ARGS:-}
EXTRA_TESTS=${EXTRA_TESTS:-}
VERSION_SWIFT_FILE=${VERSION_SWIFT_FILE:-}
VERSION_SWIFT_PREFIX=${VERSION_SWIFT_PREFIX:-}
BUNDLE_CHECK=${BUNDLE_CHECK:-}
ARCHES=${RELEASE_ARCHES:-arm64 x86_64}

SITE_URL=${RELEASE_SITE_URL:-https://bobuk.io}
# The command that publishes the site after a release of an app with LANDING_SLUG; empty: none.
SITE_DEPLOY=${RELEASE_SITE_DEPLOY-cm deploy landing}
DIST="$ROOT/dist"
APP_BUNDLE="$DIST/$APP_NAME.app"
# Empty: sparkle_tools finds the tools of the pinned Sparkle release below.
SPARKLE_BIN=${SPARKLE_BIN:-}
# The pinned Sparkle release; the sha256 is the asset digest of the GitHub release, checked
# against a download. Tests override both with RELEASE_SPARKLE_URL and RELEASE_SPARKLE_SHA256.
SPARKLE_VERSION=2.10.1
SPARKLE_URL=${RELEASE_SPARKLE_URL:-https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz}
SPARKLE_SHA256=${RELEASE_SPARKLE_SHA256:-1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27}
FEED_URL=""
if [[ -n "$SPARKLE_ACCOUNT" && -n "$LANDING_SLUG" ]]; then
  FEED_URL=${RELEASE_FEED_URL:-"$SITE_URL/apps/$LANDING_SLUG/appcast.xml"}
fi
# Every Sparkle release carries appcast.xml; this URL always serves the latest one.
GITHUB_FEED_URL="https://github.com/$GITHUB_REPO/releases/latest/download/appcast.xml"

# MARKETING_VERSION and BUILD_NUMBER, read without sourcing anything else from version.env.
read_version() {
  MARKETING_VERSION=$(sed -n -E 's/^MARKETING_VERSION=([^[:space:]]*)$/\1/p' version.env)
  BUILD_NUMBER=$(sed -n -E 's/^BUILD_NUMBER=([^[:space:]]*)$/\1/p' version.env)
  [[ "$MARKETING_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "MARKETING_VERSION in version.env is not X.Y.Z."
  [[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || die "BUILD_NUMBER in version.env is not a number."
  TAG="v$MARKETING_VERSION"
  NOTES="docs/releases/$TAG.md"
  ARCHIVE="$ARCHIVE_PREFIX-$MARKETING_VERSION-universal.zip"
  ZIP="$DIST/$ARCHIVE"
}

# True when version $1 is greater than version $2.
version_gt() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$1" ]]; }

# Read a Sparkle feed (read-only): FEED_CODE is the HTTP status (000 when unreachable),
# FEED_BUILDS the build numbers it lists, one per line, ascending.
read_feed() {
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/release-feed.XXXXXX")
  FEED_CODE=$(curl -sS -L --max-time 30 -o "$tmp" -w '%{http_code}' "$1?v=$(date +%s)") || FEED_CODE=000
  FEED_BUILDS=$(grep -o 'sparkle:version>[0-9]*<' "$tmp" | tr -dc '0-9\n' | sort -n || true)
  rm -f "$tmp"
}

# The commit of branch main of GITHUB_REPO, read through GitHub (read-only): it needs no branch
# and no remote, so it works in a detached checkout without origin (the checkout of a CM Deploy).
github_main_sha() {
  local sha
  sha=$(gh api "repos/$GITHUB_REPO/commits/main" --jq .sha) || return 1
  [[ "$sha" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
  printf '%s\n' "$sha"
}

# Release only what is on main: HEAD must be the commit of main of GITHUB_REPO on GitHub.
# Used by next.sh before the build and by publish.sh before the GitHub release.
check_head_is_github_main() {
  local head main
  head=$(git rev-parse HEAD) || die "Cannot read HEAD of $APP_NAME: run the release in its git checkout."
  main=$(github_main_sha) \
    || die "Cannot read the main commit of $GITHUB_REPO on GitHub (gh api repos/$GITHUB_REPO/commits/main); check gh auth status and the network."
  [[ "$head" == "$main" ]] \
    || die "HEAD ${head:0:12} is not main of $GITHUB_REPO on GitHub (${main:0:12}); release only what the Merge train landed."
}

# Refuse a version or build that is not newer than what is published: the version must be
# greater than the latest GitHub release, and (with Sparkle) the build number greater than every
# build of the site feed and of the feed of the latest GitHub release. A 404 means "nothing yet";
# any other failure stops instead of hiding a newer published release. Read-only.
check_unpublished() {
  local latest_json latest url published=0 top
  if latest_json=$(gh api "repos/$GITHUB_REPO/releases/latest" 2>/dev/null); then
    latest=$(jq -r '.tag_name' <<<"$latest_json")
  else
    jq -e '.status == "404"' >/dev/null 2>&1 <<<"$latest_json" || die "Cannot read the latest release of $GITHUB_REPO."
    latest=""
  fi
  if [[ -n "$latest" ]]; then
    version_gt "$MARKETING_VERSION" "${latest#v}" \
      || die "Version $MARKETING_VERSION must be greater than the latest release $latest."
  fi
  [[ -n "$SPARKLE_ACCOUNT" ]] || return 0
  for url in $FEED_URL $GITHUB_FEED_URL; do
    read_feed "$url"
    case "$FEED_CODE" in
      200)
        top=$(tail -1 <<<"$FEED_BUILDS")
        [[ -n "$top" ]] || die "Cannot read the build number of $url."
        ((top > published)) && published=$top ;;
      404) ;;
      *) die "Cannot check the feed $url: HTTP $FEED_CODE." ;;
    esac
  done
  ((BUILD_NUMBER > published)) || die "BUILD_NUMBER=$BUILD_NUMBER must be greater than the published $published."
}

# The commit that a release is made from (read-only; release_next.sh, publish.sh and doctor.sh).
# Always a clean tree. With CM_DEPLOY_COMMIT (the Deploy folder of CM: a detached HEAD, no origin):
# HEAD is that commit and main of GITHUB_REPO on GitHub has it (compare <commit>...main is
# identical or ahead, so main may have moved on since the Deploy started); behind, diverged or any
# API error refuses. Without it: HEAD is the main commit of GITHUB_REPO on GitHub
# (check_head_is_github_main). Neither mode looks at the branch name or touches origin.
check_release_commit() {
  local line head commit status
  if [[ -n "${CM_DEPLOY_COMMIT:-}" ]]; then
    head=$(git rev-parse HEAD) || die "Cannot read HEAD of $APP_NAME."
    commit=$(git rev-parse --verify -q "$CM_DEPLOY_COMMIT^{commit}") \
      || die "CM_DEPLOY_COMMIT $CM_DEPLOY_COMMIT is not a commit of $APP_NAME."
    [[ "$head" == "$commit" ]] || die "HEAD is $head, not CM_DEPLOY_COMMIT $commit."
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    die "Commit or remove the change of ${line:3} in $APP_NAME first."
  done < <(git status --porcelain=v1 -uall)
  if [[ -z "${CM_DEPLOY_COMMIT:-}" ]]; then check_head_is_github_main; return; fi
  status=$(gh api "repos/$GITHUB_REPO/compare/$commit...main" --jq .status 2>/dev/null) || status=""
  case "$status" in
    identical|ahead) ;;
    *) die "Commit ${commit:0:7} is not on main of $GITHUB_REPO on GitHub yet; deploy only what the Merge train landed." ;;
  esac
}

# The signing defaults of release_next.sh, release.sh and doctor.sh. APP_IDENTITY and
# NOTARY_PROFILE from the environment or release.env always win. Otherwise APP_IDENTITY is the
# only 'Developer ID Application' identity of `security find-identity -v -p codesigning` (lines
# with the same SHA-1 are one identity; none or several refuse) and NOTARY_PROFILE is `ting`, the
# notarytool profile of the team. Sets APP_IDENTITY_SOURCE and NOTARY_PROFILE_SOURCE and exports
# both values for the scripts it starts. Prints no secret and stores nothing.
signing_defaults() {
  local found count
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then NOTARY_PROFILE_SOURCE=set
  else NOTARY_PROFILE=ting NOTARY_PROFILE_SOURCE=default; fi
  export NOTARY_PROFILE
  if [[ -n "${APP_IDENTITY:-}" ]]; then
    APP_IDENTITY_SOURCE=set
  else
    # "<sha1> <name>" of each distinct identity.
    found=$({ security find-identity -v -p codesigning 2>/dev/null || true; } \
      | sed -n -E 's/^[[:space:]]*[0-9]+\)[[:space:]]+([0-9A-Fa-f]+)[[:space:]]+"(Developer ID Application: [^"]*)".*$/\1 \2/p' \
      | sort -u -k1,1)
    count=$(grep -c . <<<"$found" || true)
    if [[ "$count" != 1 ]]; then
      # Only the names: the hashes say nothing to a person.
      [[ -z "$found" ]] || found=$'\n'$(cut -d' ' -f2- <<<"$found" | sed 's/^/  /')
      die "Developer ID Application identities in Keychain: found $count, set APP_IDENTITY.$found"
    fi
    APP_IDENTITY=${found#* } APP_IDENTITY_SOURCE=Keychain
  fi
  export APP_IDENTITY
}

# The lines that say which identity and profile a release uses and where they come from.
signing_summary() {
  if [[ "$APP_IDENTITY_SOURCE" == Keychain ]]; then echo "APP_IDENTITY: $APP_IDENTITY (from Keychain)"
  else echo "APP_IDENTITY: $APP_IDENTITY (set)"; fi
  echo "NOTARY_PROFILE: $NOTARY_PROFILE ($NOTARY_PROFILE_SOURCE)"
}

# True when the directory $1 holds the CHANGELOG of the pinned Sparkle release.
sparkle_dir_is_pinned() { [[ -f "$1/CHANGELOG" && "$(head -1 "$1/CHANGELOG")" == "# $SPARKLE_VERSION" ]]; }

# Set SPARKLE_BIN to the bin directory of the Sparkle tools and SPARKLE_SOURCE to where it came
# from: SPARKLE_BIN when set; the cache .build/sparkle-tools; the SwiftPM artifact after
# `swift package resolve`; else the pinned archive, downloaded into a temporary directory,
# checked against its sha256 and only then extracted into .build/sparkle-tools.
sparkle_tools() {
  local cache="$ROOT/.build/sparkle-tools" artifact="$ROOT/.build/artifacts/sparkle/Sparkle" tmp sum
  if [[ -n "$SPARKLE_BIN" ]]; then SPARKLE_SOURCE=SPARKLE_BIN; export SPARKLE_BIN; return 0; fi
  if sparkle_dir_is_pinned "$cache" && [[ -d "$cache/bin" ]]; then
    SPARKLE_BIN="$cache/bin" SPARKLE_SOURCE=cache
  else
    if [[ -f "$ROOT/Package.swift" ]]; then
      swift package resolve >&2 || note "swift package resolve failed; Sparkle comes from its archive."
    fi
    if sparkle_dir_is_pinned "$artifact" && [[ -d "$artifact/bin" ]]; then
      SPARKLE_BIN="$artifact/bin" SPARKLE_SOURCE="SwiftPM artifact"
    else
      tmp=$(mktemp -d "${TMPDIR:-/tmp}/release-sparkle.XXXXXX")
      if ! curl -fsSL --max-time 600 -o "$tmp/Sparkle.tar.xz" "$SPARKLE_URL"; then
        rm -rf "$tmp"; die "Cannot download Sparkle $SPARKLE_VERSION from $SPARKLE_URL."
      fi
      sum=$(shasum -a 256 "$tmp/Sparkle.tar.xz" | cut -d' ' -f1)
      if [[ "$sum" != "$SPARKLE_SHA256" ]]; then
        rm -rf "$tmp"; die "The Sparkle archive $SPARKLE_URL has sha256 $sum, not the pinned $SPARKLE_SHA256; refusing it."
      fi
      mkdir "$tmp/Sparkle"
      if ! tar -xJf "$tmp/Sparkle.tar.xz" -C "$tmp/Sparkle" || ! sparkle_dir_is_pinned "$tmp/Sparkle" \
        || [[ ! -d "$tmp/Sparkle/bin" ]]; then
        rm -rf "$tmp"; die "The Sparkle archive $SPARKLE_URL does not hold Sparkle $SPARKLE_VERSION."
      fi
      mkdir -p "$ROOT/.build"
      rm -rf "$cache"
      mv "$tmp/Sparkle" "$cache"
      rm -rf "$tmp"
      SPARKLE_BIN="$cache/bin" SPARKLE_SOURCE="downloaded archive"
    fi
  fi
  export SPARKLE_BIN
}

# The app-specific check of a built bundle: a Swift or Python script, or an executable.
run_bundle_check() {
  [[ -n "$BUNDLE_CHECK" ]] || return 0
  case "$BUNDLE_CHECK" in
    *.swift) swift "$ROOT/$BUNDLE_CHECK" "$1" ;;
    *.py) python3 -I "$ROOT/$BUNDLE_CHECK" "$1" ;;
    *) "$ROOT/$BUNDLE_CHECK" "$1" ;;
  esac
}

# The bundle identifiers that an installed copy may have: this one and older ones.
known_bundle_ids() { echo "$BUNDLE_ID $LEGACY_BUNDLE_IDS"; }

# Stage lines with the time since the start of the whole release; release_next prints the totals.
stage() {
  local now
  now=$(date +%s)
  export RELEASE_T0=${RELEASE_T0:-$now}
  local elapsed=$((now - RELEASE_T0))
  printf '==> [%02d:%02d] %s\n' $((elapsed / 60)) $((elapsed % 60)) "$*"
  if [[ -n "${RELEASE_TIMING:-}" ]]; then printf '%s\t%s\n' "$now" "$*" >> "$RELEASE_TIMING"; fi
}

timing_summary() {
  [[ -s "${RELEASE_TIMING:-}" ]] || return 0
  echo "Stage times:"
  awk -F '\t' -v end="$(date +%s)" '
    { t[NR] = $1; name[NR] = $2 }
    END {
      for (i = 1; i <= NR; i++) {
        stop = (i < NR) ? t[i + 1] : end
        printf "  %4ds  %s\n", stop - t[i], name[i]
      }
      printf "  %4ds  total\n", end - t[1]
    }' "$RELEASE_TIMING"
}

need() {
  local tool
  for tool in "$@"; do command -v "$tool" >/dev/null || die "The command $tool is required."; done
}
