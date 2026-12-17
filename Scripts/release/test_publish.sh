#!/usr/bin/env bash
# Offline tests of Scripts/release/publish.sh and homebrew.sh with mock git, gh and curl.
# Run by test_kit.sh; never touches GitHub, the tap or the landing site. publish.sh needs no
# landing checkout: ../landing of the test app never exists, and LANDING points nowhere.
set -euo pipefail
KIT_SOURCE=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
APP="$TMP/app"
mkdir -p "$APP/Scripts/release" "$APP/dist" "$APP/docs/releases" "$TMP/bin"
cp "$KIT_SOURCE"/*.sh "$KIT_SOURCE"/*.swift "$APP/Scripts/release/"
cat > "$APP/release.env" <<'ENV'
APP_NAME="Demo App"
BUNDLE_ID=io.bobuk.demo
ARCHIVE_PREFIX=Demo
CHECKSUMS_FILE=SHA256SUMS
GITHUB_REPO=test-org/demo
LANDING_SLUG=demo
SPARKLE_ACCOUNT=io.bobuk.demo
SPARKLE_PUBLIC_KEY=test-key
HOMEBREW_CASK=demo
ENV
cat > "$APP/Scripts/homebrew_cask.rb" <<'CASK'
cask "demo" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/test-org/demo/releases/download/v#{version}/Demo-#{version}-universal.zip"
  app "Demo App.app"
end
CASK
printf 'MARKETING_VERSION=1.2.3\nBUILD_NUMBER=19\n' > "$APP/version.env"
printf 'archive\n' > "$APP/dist/Demo-1.2.3-universal.zip"
(cd "$APP/dist" && shasum -a 256 Demo-1.2.3-universal.zip > SHA256SUMS)
printf '<sparkle:version>19</sparkle:version>\n' > "$APP/dist/appcast.xml"
printf 'Release notes\n' > "$APP/docs/releases/v1.2.3.md"
export EVENTS="$TMP/events" LANDING="$TMP/no-landing" TEST_TMP="$TMP" RELEASE_SITE_URL=https://site.invalid
export RELEASE_FEED_WAIT=0 RELEASE_FEED_INTERVAL=0
export TEST_SHA=$(shasum -a 256 "$APP/dist/Demo-1.2.3-universal.zip" | cut -d ' ' -f1)
# HEAD of the checkout (a detached HEAD with no remote: git knows no branch or origin).
export TEST_HEAD=$(printf '%040d' 1)
unset RELEASE_T0 RELEASE_TIMING CM_DEPLOY_COMMIT
cat > "$TMP/bin/git" <<'MOCK'
#!/bin/sh
echo "git $*" >> "$TEST_TMP/git.log"
case "$1" in
  status) exit 0 ;;
  rev-parse) echo "$TEST_HEAD" ;;
  *) exit 1 ;;
esac
MOCK
cat > "$TMP/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  'release view v1.2.3 --repo test-org/demo') exit 1 ;;
  "api repos/test-org/demo/compare/$TEST_HEAD...main --jq .status") echo "${COMPARE:-identical}" ;;
  'api repos/test-org/demo/commits/main --jq .sha')
    [[ -z "${MAIN_FAIL:-}" ]] || { echo 'gh: HTTP 502' >&2; exit 1; }
    echo "${MAIN_SHA:-$TEST_HEAD}" ;;
  'api repos/test-org/demo/releases/latest')
    if [[ -n "${LATEST:-v1.2.2}" && "${LATEST:-v1.2.2}" != none ]]; then jq -n --arg t "${LATEST:-v1.2.2}" '{tag_name:$t}'
    else echo '{"status":"404"}'; exit 1; fi ;;
  release\ create*) echo draft >> "$EVENTS"; echo "$*" > "$TEST_TMP/create.args" ;;
  release\ edit*) echo publish >> "$EVENTS"; exit "${FAIL_EDIT:-0}" ;;
  'api repos/test-org/demo/releases/tags/v1.2.3')
    jq -n --arg digest "sha256:${TEST_DIGEST:-$TEST_SHA}" --argjson draft "${TEST_DRAFT:-false}" \
      '{draft:$draft,prerelease:false,assets:[{name:"Demo-1.2.3-universal.zip",digest:$digest}]}' ;;
  'api repos/bobuk-io/homebrew-tap/contents/Casks/demo.rb')
    if [[ -n "${TEST_STATUS:-}" ]]; then printf '{"status":"%s"}\n' "$TEST_STATUS"; exit 1; fi
    jq -n --arg content "${TEST_CONTENT:-}" '{sha:"test-sha",content:$content}' ;;
  'api --method PUT repos/bobuk-io/homebrew-tap/contents/Casks/demo.rb --input -')
    tee "$TEST_TMP/request.json" >/dev/null; echo cask >> "$EVENTS" ;;
  *) echo "Unexpected gh call: $*" >&2; exit 1 ;;
esac
MOCK
# The site feed has SITE_BUILD; the feed of the latest GitHub release has 18 until the release
# is published, then GITHUB_AFTER (default: the new build 19).
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
echo "curl ${*: -1}" >> "$TEST_TMP/curl.log"
while [[ "$1" != -o ]]; do shift; done
case "${*: -1}" in
  https://site.invalid/apps/demo/appcast.xml\?v=*)
    printf '<sparkle:version>%s</sparkle:version>\n' "${SITE_BUILD:-18}" > "$2"; printf '%s' "${SITE_STATUS:-200}" ;;
  https://github.com/test-org/demo/releases/latest/download/appcast.xml\?v=*)
    BUILD=18; grep -qx publish "$EVENTS" 2>/dev/null && BUILD=${GITHUB_AFTER:-19}
    printf '<sparkle:version>%s</sparkle:version>\n' "$BUILD" > "$2"; printf '%s' "${GITHUB_STATUS:-200}" ;;
  *) echo "Unexpected curl call: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH"
publish() { (cd "$APP" && bash Scripts/release/publish.sh) >"$TMP/out" 2>&1; }
fail() { echo "FAIL: $*" >&2; cat "$TMP/out" >&2; exit 1; }

# Good runs: draft, publish, the feed check, cask, in this order. A missing site feed (404) is
# allowed. appcast.xml always goes into the release (GITHUB_APPCAST is not read).
publish || fail 'good publish'
[[ "$(cat "$EVENTS")" == $'draft\npublish\ncask' ]] || fail "order: $(cat "$EVENTS")"
grep -q ' dist/appcast.xml\( \|$\)\|/dist/appcast.xml\( \|$\)' "$TMP/create.args" || fail "appcast.xml not uploaded: $(cat "$TMP/create.args")"
grep -q 'FEED_LIVE: https://github.com/test-org/demo/releases/latest/download/appcast.xml has build 19' "$TMP/out" \
  || fail 'no check of the latest GitHub feed'
rm -f "$EVENTS" "$TMP/request.json"
GITHUB_APPCAST=0 SITE_STATUS=404 LATEST=none publish || fail 'first release with no site feed'
grep -q '/dist/appcast.xml' "$TMP/create.args" || fail 'GITHUB_APPCAST=0 dropped appcast.xml'
rm -f "$EVENTS" "$TMP/request.json"

# The Deploy folder of CM: no origin (git fetch and ls-remote fail in the mock), and main on
# GitHub already moved on (MAIN_SHA differs): CM_DEPLOY_COMMIT on main (compare identical or
# ahead) publishes with --target HEAD; behind refuses before anything is created.
: > "$TMP/git.log"
for compare in identical ahead; do
  rm -f "$EVENTS" "$TMP/request.json"
  MAIN_SHA=$(printf '%040d' 2) CM_DEPLOY_COMMIT=$TEST_HEAD COMPARE=$compare publish || fail "CM Deploy publish on $compare"
  [[ "$(cat "$EVENTS")" == $'draft\npublish\ncask' ]] || fail "CM order: $(cat "$EVENTS")"
  grep -q -- "--target $TEST_HEAD " "$TMP/create.args" || fail "CM target: $(cat "$TMP/create.args")"
done
! grep -Eq '^git (symbolic-ref|fetch|ls-remote|remote)( |$)' "$TMP/git.log" || fail "CM used the branch or origin: $(cat "$TMP/git.log")"
rm -f "$EVENTS" "$TMP/request.json"
for compare in behind diverged; do
  if CM_DEPLOY_COMMIT=$TEST_HEAD COMPARE=$compare publish; then fail "CM Deploy accepted $compare"; fi
  grep -q "Commit ${TEST_HEAD:0:7} is not on main of test-org/demo on GitHub yet" "$TMP/out" || fail "CM $compare message"
  [[ ! -e "$EVENTS" ]] || fail "CM $compare created a release: $(cat "$EVENTS")"
done

# Refusals never update the cask. GITHUB_AFTER=18: the published release does not serve the new
# build at releases/latest/download/appcast.xml, so the check after publishing fails.
for scenario in 'SITE_BUILD=20' 'SITE_STATUS=503' 'GITHUB_STATUS=500' 'FAIL_EDIT=1' 'LATEST=v1.2.3' 'LATEST=v1.10.0' 'GITHUB_AFTER=18'; do
  if env "$scenario" bash -c "cd '$APP' && bash Scripts/release/publish.sh" >"$TMP/out" 2>&1; then fail "accepted $scenario"; fi
  if [[ -f "$EVENTS" ]]; then ! grep -q cask "$EVENTS" || fail "cask updated: $scenario"; rm "$EVENTS"; fi
done
# HEAD must be main of GITHUB_REPO read through GitHub; a failed read stops too. Neither publishes.
for scenario in "MAIN_SHA=$(printf '%040d' 2)" MAIN_FAIL=1; do
  if env "$scenario" bash -c "cd '$APP' && bash Scripts/release/publish.sh" >"$TMP/out" 2>&1; then fail "accepted $scenario"; fi
  [[ ! -e "$EVENTS" ]] || fail "published with $scenario: $(cat "$EVENTS")"
done
env MAIN_SHA="$(printf '%040d' 2)" bash -c "cd '$APP' && bash Scripts/release/publish.sh" >"$TMP/out" 2>&1 && fail 'other main accepted'
grep -q 'is not main of test-org/demo on GitHub' "$TMP/out" || fail 'main check message'
env MAIN_FAIL=1 bash -c "cd '$APP' && bash Scripts/release/publish.sh" >"$TMP/out" 2>&1 && fail 'failed read accepted'
grep -q 'Cannot read the main commit of test-org/demo on GitHub' "$TMP/out" || fail 'failed read message'
env GITHUB_AFTER=18 bash -c "cd '$APP' && bash Scripts/release/publish.sh" >"$TMP/out" 2>&1 && fail 'feed check passed without the build'
grep -q 'latest/download/appcast.xml has no build 19' "$TMP/out" || fail 'feed check message'
rm -f "$EVENTS"

# The cask: rendered from the template, published only for a matching, published archive.
HB() { (cd "$APP" && bash Scripts/release/homebrew.sh "$@"); }
HB > "$TMP/cask.rb"
grep -q 'version "1.2.3"' "$TMP/cask.rb" && grep -q "sha256 \"$TEST_SHA\"" "$TMP/cask.rb" || fail 'cask render'
HB --publish >/dev/null
jq -e '.sha == "test-sha" and .message == "chore(demo): update cask to 1.2.3"' "$TMP/request.json" >/dev/null || fail 'cask request'
jq -r '.content' "$TMP/request.json" | base64 --decode | cmp -s - "$TMP/cask.rb" || fail 'cask content'
rm "$TMP/request.json"
TEST_CONTENT=$(base64 < "$TMP/cask.rb" | tr -d '\n') HB --publish >/dev/null
[[ ! -e "$TMP/request.json" ]] || fail 'unchanged cask uploaded'
TEST_STATUS=404 HB --publish >/dev/null
jq -e 'has("sha") == false and has("content")' "$TMP/request.json" >/dev/null || fail 'new cask request'
rm "$TMP/request.json"
for scenario in TEST_STATUS=500 TEST_DIGEST=wrong TEST_DRAFT=true; do
  if env "$scenario" bash -c "cd '$APP' && bash Scripts/release/homebrew.sh --publish" >/dev/null 2>&1; then fail "cask accepted $scenario"; fi
done
if HB --invalid >/dev/null 2>&1; then fail 'cask accepted an invalid argument'; fi
[[ ! -e "$TMP/request.json" ]] || fail 'a refused cask was uploaded'

# Without a local dist/, the cask takes the sha256 from the digest of the published archive.
mv "$APP/dist" "$TMP/dist.away"
DIGEST=$(printf 'published' | shasum -a 256 | cut -d ' ' -f1)
TEST_DIGEST=$DIGEST HB --publish >/dev/null || fail 'cask without dist/'
jq -r '.content' "$TMP/request.json" | base64 --decode | grep -q "sha256 \"$DIGEST\"" || fail 'cask sha256 from the digest'
rm "$TMP/request.json"
TEST_DIGEST=$DIGEST HB | grep -q "sha256 \"$DIGEST\"" || fail 'printed cask without dist/'
if TEST_DIGEST=not-a-digest HB --publish >/dev/null 2>&1; then fail 'cask accepted a release without a digest'; fi
[[ ! -e "$TMP/request.json" ]] || fail 'a cask without a digest was uploaded'
mv "$TMP/dist.away" "$APP/dist"

# Nothing was committed or pushed, and no landing checkout was needed or made.
! grep -Eq '^git (add|commit|push)' "$TMP/git.log" || fail "git wrote: $(cat "$TMP/git.log")"
! grep -Eq '^git (fetch|ls-remote|symbolic-ref|remote)( |$)' "$TMP/git.log" || fail "git needed a branch or a remote: $(cat "$TMP/git.log")"
[[ ! -e "$TMP/landing" && ! -e "$TMP/no-landing" ]] || fail 'a landing checkout was made'
echo 'publish and Homebrew tests passed.'
