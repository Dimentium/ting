#!/usr/bin/env bash
# Offline tests of the release kit: a temporary app tree in a detached HEAD with no remote (like
# the checkout of a CM Deploy), main on "GitHub" in $STATE/main_sha, a stub build,
# publish and cask, and mock gh, curl, cm, security, swift and a tar archive of Sparkle. PATH holds only the mocks and the system folders,
# so a real cm, npm or gh never runs. They never touch the real repository, GitHub, the tap,
# the landing site, Keychain or the installed apps.
#   Scripts/release/test_kit.sh
set -euo pipefail
KIT_SOURCE=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
REAL_GIT=$(command -v git)
export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
mkdir -p "$HOME" "$TMP/bin" "$TMP/cmbin" "$TMP/docbin" "$TMP/sparkle"
printf '[init]\n\tdefaultBranch = main\n[commit]\n\tgpgsign = false\n' > "$GIT_CONFIG_GLOBAL"
export STATE="$TMP/state" RELEASE_SITE_URL=https://site.invalid RELEASE_FEED_WAIT=0 RELEASE_FEED_INTERVAL=0
export REAL_GIT
unset $("$REAL_GIT" rev-parse --local-env-vars) GIT_CONFIG_SYSTEM RELEASE_T0 RELEASE_TIMING SPARKLE_BIN \
  RELEASE_SITE_DEPLOY RELEASE_FEED_URL APP_IDENTITY NOTARY_PROFILE RELEASE_SERIAL_TESTS CM_DEPLOY_COMMIT
# An inherited LANDING must never be used: it points at a sentinel checkout.
SENTINEL="$TMP/sentinel"
"$REAL_GIT" init -q "$SENTINEL" && "$REAL_GIT" -C "$SENTINEL" commit -q --allow-empty -m sentinel
SENTINEL_HEAD=$("$REAL_GIT" -C "$SENTINEL" rev-parse HEAD)
export LANDING="$SENTINEL"
fail() { echo "FAIL: $*" >&2; for f in out err calls.log; do echo "--- $f" >&2; cat "$STATE/$f" >&2 2>/dev/null || true; done; exit 1; }

# Mocks record their calls in $STATE/calls.log.
cat > "$TMP/bin/git" <<'MOCK'
#!/usr/bin/env bash
echo "git[$(basename "$PWD")] $*" >> "$STATE/calls.log"
exec "$REAL_GIT" "$@"
MOCK
cat > "$TMP/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >> "$STATE/calls.log"
# The commit of main on GitHub: $STATE/main_sha; gh_main_fail makes the read fail.
if [[ "$*" == 'api repos/test-org/demo/commits/main --jq .sha' ]]; then
  [[ ! -e "$STATE/gh_main_fail" ]] || { echo 'gh: HTTP 502' >&2; exit 1; }
  cat "$STATE/main_sha"; exit 0
fi
[[ ! -e "$STATE/gh_fail" ]] || { echo 'gh: network error' >&2; exit 1; }
if [[ $# -eq 5 && "$1 $2 $3 $4" == 'api --paginate repos/test-org/demo/releases?per_page=100 --jq' ]]; then
  # releases.json holds the pages of the API; --paginate applies the filter to each page.
  jq -c '.[]' "$STATE/releases.json" | while IFS= read -r page; do jq -r "$5" <<<"$page"; done
  exit 0
fi
case "$*" in
  'api repos/test-org/demo/releases/latest')
    if [[ -s "$STATE/latest" ]]; then jq -n --arg t "$(cat "$STATE/latest")" '{tag_name:$t}'
    else echo '{"status":"404"}'; exit 1; fi ;;
  'api repos/bobuk-io/homebrew-tap/contents/Casks/demo.rb')
    [[ ! -e "$STATE/cask_fail" ]] || { echo '{"status":"500"}'; exit 1; }
    if [[ -f "$STATE/cask.rb" ]]; then jq -n --arg c "$(base64 < "$STATE/cask.rb")" '{sha:"tap-sha",content:$c}'
    else echo '{"status":"404"}'; exit 1; fi ;;
  'api repos/test-org/demo --jq .full_name'|'api repos/bobuk-io/homebrew-tap --jq .full_name') echo ok ;;
  # Where main of GitHub is against a commit: $STATE/compare is identical, ahead, behind,
  # diverged or error (a 404 of the API).
  api\ repos/test-org/demo/compare/*...main\ --jq\ .status)
    compare=$(cat "$STATE/compare" 2>/dev/null || echo error)
    if [[ "$compare" == error ]]; then echo '{"message":"Not Found","status":"404"}'; exit 1; fi
    echo "$compare" ;;
  *) echo "Unexpected gh call: $*" >&2; exit 1 ;;
esac
MOCK
# The site feed is $STATE/site.xml, the feed of the latest GitHub release $STATE/github.xml.
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
echo "curl ${*: -1}" >> "$STATE/calls.log"
[[ ! -e "$STATE/curl_fail" ]] || { printf 000; exit 7; }
while [[ "$1" != -o ]]; do shift; done
case "${*: -1}" in
  https://sparkle.invalid/Sparkle-2.10.1.tar.xz) cp "$SPARKLE_ARCHIVE" "$2"; exit 0 ;;
  https://site.invalid/apps/demo/appcast.xml\?v=*) feed=site.xml ;;
  https://github.com/test-org/demo/releases/latest/download/appcast.xml\?v=*) feed=github.xml ;;
  *) echo "Unexpected curl call: $*" >&2; exit 1 ;;
esac
if [[ -f "$STATE/$feed" ]]; then cp "$STATE/$feed" "$2"; printf 200; else : > "$2"; printf 404; fi
MOCK
cat > "$TMP/cmbin/cm" <<'MOCK'
#!/usr/bin/env bash
echo "cm $*" >> "$STATE/calls.log"
[[ ! -e "$STATE/cm_fail" ]]
MOCK
# The Keychain identities are $STATE/identities, lines of `security find-identity -v`.
cat > "$TMP/bin/security" <<'MOCK'
#!/usr/bin/env bash
echo "security $*" >> "$STATE/calls.log"
[[ "$*" == 'find-identity -v -p codesigning' ]] || { echo "Unexpected security call: $*" >&2; exit 1; }
n=0
if [[ -s "$STATE/identities" ]]; then cat "$STATE/identities"; n=$(grep -c . "$STATE/identities"); fi
echo "     $n valid identities found"
MOCK
# `swift package resolve` makes the SwiftPM artifact of Sparkle $STATE/spm_version, if any.
cat > "$TMP/bin/swift" <<'MOCK'
#!/usr/bin/env bash
echo "swift $*" >> "$STATE/calls.log"
if [[ "$*" == 'package resolve' && -s "$STATE/spm_version" ]]; then
  mkdir -p .build/artifacts/sparkle/Sparkle/bin
  printf '# %s\n\n' "$(cat "$STATE/spm_version")" > .build/artifacts/sparkle/Sparkle/CHANGELOG
  cp "$SPARKLE_MOCK"/* .build/artifacts/sparkle/Sparkle/bin/
fi
exit 0
MOCK
# Only doctor.sh and build.sh get these: Xcode tools that answer "ok"; xcrun records its calls.
for tool in codesign lipo ditto; do printf '#!/bin/sh\nexit 0\n' > "$TMP/docbin/$tool"; done
printf '#!/bin/sh\necho "xcrun $*" >> "$STATE/calls.log"\n' > "$TMP/docbin/xcrun"
# Sparkle tools: the key of release.env, and an appcast with build 20 in the given folder.
printf '#!/bin/sh\necho test-key\n' > "$TMP/sparkle/generate_keys"
printf '#!/bin/sh\nfor last; do :; done\nprintf "<sparkle:version>20</sparkle:version>\\n" > "$last/appcast.xml"\n' \
  > "$TMP/sparkle/generate_appcast"
ln -s "$(command -v bash)" "$TMP/bin/bash"
ln -s "$(command -v jq)" "$TMP/bin/jq"
chmod +x "$TMP/bin/"* "$TMP/cmbin/"* "$TMP/docbin/"* "$TMP/sparkle/"*
# The Sparkle archive: CHANGELOG of 2.10.1 and the tools, behind a mock URL and its sha256.
mkdir -p "$TMP/sparkle-archive/bin"
printf '# 2.10.1\n\n* Test archive.\n' > "$TMP/sparkle-archive/CHANGELOG"
cp "$TMP/sparkle/"* "$TMP/sparkle-archive/bin/"
tar -cJf "$TMP/Sparkle.tar.xz" -C "$TMP/sparkle-archive" .
export SPARKLE_MOCK="$TMP/sparkle" SPARKLE_ARCHIVE="$TMP/Sparkle.tar.xz"
export RELEASE_SPARKLE_URL=https://sparkle.invalid/Sparkle-2.10.1.tar.xz
RELEASE_SPARKLE_SHA256=$(shasum -a 256 "$SPARKLE_ARCHIVE" | cut -d' ' -f1)
export RELEASE_SPARKLE_SHA256
SYSTEM_PATH=/usr/bin:/bin:/usr/sbin:/sbin
NO_CM_PATH="$TMP/bin:$SYSTEM_PATH"
export PATH="$TMP/bin:$TMP/cmbin:$SYSTEM_PATH"
! command -v npm >/dev/null || fail "npm is in the test PATH: $(command -v npm)"
[[ "$(command -v cm)" == "$TMP/cmbin/cm" ]] || fail 'the cm mock is not first in PATH'
! PATH="$NO_CM_PATH" command -v cm >/dev/null || fail 'a real cm is in the system PATH'

feed() { printf '<rss><item><sparkle:version>%s</sparkle:version></item></rss>\n' "$1"; }
cask() { printf 'cask "demo" do\n  version "%s"\n  sha256 "%s"\nend\n' "$1" "$(printf %064d 0)"; }

# A fresh world: Demo 0.7.5 (build 20) with its notes landed on main; the checkout is a detached
# HEAD at that commit with no remote, and $STATE/main_sha (main on GitHub) names it. GitHub has the
# published v0.7.4 (the latest), both feeds have build 19, the tap has the cask of 0.7.4. The
# sibling ../landing is a sentinel checkout that must stay as it is.
setup() {
  rm -rf "$TMP/w" "$STATE"
  mkdir -p "$TMP/w" "$STATE"
  : > "$STATE/calls.log"
  echo '[[{"tag_name":"v0.7.4","draft":false}]]' > "$STATE/releases.json"
  echo v0.7.4 > "$STATE/latest"
  feed 19 > "$STATE/site.xml"
  feed 19 > "$STATE/github.xml"
  cask 0.7.4 > "$STATE/cask.rb"
  APP="$TMP/w/demo" LAND="$TMP/w/landing"
  mkdir -p "$APP/Scripts/release" "$APP/Sources/DemoCore" "$APP/docs/releases"
  cp "$KIT_SOURCE"/* "$APP/Scripts/release/"
  cat > "$APP/release.env" <<'ENV'
APP_NAME="Demo App"
APP_EXECUTABLE=Demo
BUNDLE_ID=io.bobuk.demo
ARCHIVE_PREFIX=Demo
CHECKSUMS_FILE=SHA256SUMS.txt
GITHUB_REPO=test-org/demo
LANDING_SLUG=demo
SPARKLE_ACCOUNT=io.bobuk.demo
SPARKLE_PUBLIC_KEY=test-key
HOMEBREW_CASK=demo
VERSION_SWIFT_FILE=Sources/DemoCore/DemoVersion.swift
VERSION_SWIFT_PREFIX='marketing = "'
ENV
  cat > "$APP/Scripts/release/build.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
echo "build.sh $* identity=${APP_IDENTITY-} profile=${NOTARY_PROFILE-}" >> "$STATE/calls.log"
[[ ! -e "$STATE/build_fail" ]] || { echo 'Notarization was not accepted (Invalid).' >&2; exit 1; }
source version.env
mkdir -p dist
echo "archive $MARKETING_VERSION" > "dist/Demo-${MARKETING_VERSION}-universal.zip"
STUB
  cat > "$APP/Scripts/release/publish.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
echo "publish.sh $*" >> "$STATE/calls.log"
# The real check of publish.sh, with the helper of common.sh.
source Scripts/release/common.sh
check_release_commit
source version.env
jq --arg tag "v$MARKETING_VERSION" '[[{tag_name:$tag,draft:false}]] + .' "$STATE/releases.json" > "$STATE/releases.new"
mv "$STATE/releases.new" "$STATE/releases.json"
echo "v$MARKETING_VERSION" > "$STATE/latest"
STUB
  cat > "$APP/Scripts/release/homebrew.sh" <<'STUB'
#!/usr/bin/env bash
echo "homebrew.sh $*" >> "$STATE/calls.log"
STUB
  printf '#!/bin/sh\necho "package_app.sh $* identity=$APP_IDENTITY mode=$SIGNING_MODE" >> "$STATE/calls.log"\nexit 1\n' \
    > "$APP/Scripts/package_app.sh"
  printf '// swift-tools-version: 6.0\n' > "$APP/Package.swift"
  printf 'cask "demo" do\n  version "@VERSION@"\n  sha256 "@SHA256@"\nend\n' > "$APP/Scripts/homebrew_cask.rb"
  chmod +x "$APP/Scripts/package_app.sh"
  printf '# Version.\nMARKETING_VERSION=0.7.5\nBUILD_NUMBER=20\n' > "$APP/version.env"
  printf 'public enum DemoVersion {\n    public static let marketing = "0.7.5"\n}\n' > "$APP/Sources/DemoCore/DemoVersion.swift"
  echo 'Notes of 0.7.4.' > "$APP/docs/releases/v0.7.4.md"
  echo 'Notes of 0.7.5.' > "$APP/docs/releases/v0.7.5.md"
  printf 'dist/\n.build/\n' > "$APP/.gitignore"
  (cd "$APP" && "$REAL_GIT" init -q && "$REAL_GIT" add -A && "$REAL_GIT" commit -qm init \
    && "$REAL_GIT" checkout -q --detach && "$REAL_GIT" rev-parse HEAD > "$STATE/main_sha")
  [[ -z "$(cd "$APP" && "$REAL_GIT" remote)" ]] || fail 'the test checkout has a remote'
  "$REAL_GIT" init -q "$LAND" && echo page > "$LAND/page.txt"
  (cd "$LAND" && "$REAL_GIT" add -A && "$REAL_GIT" commit -qm landing)
  LAND_STATE=$(landing_state)
}
landing_state() {
  [[ -d "$LAND" ]] || return 0
  (cd "$LAND" && "$REAL_GIT" rev-parse HEAD && "$REAL_GIT" --no-optional-locks status --porcelain -uall --ignored && ls -A)
}
# A change landed on main by the Merge train: committed, and main on GitHub names it.
land() { (cd "$APP" && "$REAL_GIT" add -A && "$REAL_GIT" commit -qm "$1" && "$REAL_GIT" rev-parse HEAD > "$STATE/main_sha"); }
published() { jq --arg tag "$1" '[[{tag_name:$tag,draft:false}]] + .' "$STATE/releases.json" > "$STATE/r" \
  && mv "$STATE/r" "$STATE/releases.json" && echo "$1" > "$STATE/latest"; }
run() { (cd "$APP" && APP_IDENTITY="${APP_IDENTITY-Developer ID Application: Test}" \
  NOTARY_PROFILE="${NOTARY_PROFILE-test}" bash Scripts/release/next.sh "$@" >"$STATE/out" 2>"$STATE/err"); }
prep() { (cd "$APP" && bash Scripts/release/prepare.sh "$@" >"$STATE/out" 2>"$STATE/err"); }
version_is() { grep -qx "MARKETING_VERSION=$1" "$APP/version.env" && grep -qx "BUILD_NUMBER=$2" "$APP/version.env" \
  && grep -q "marketing = \"$1\"" "$APP/Sources/DemoCore/DemoVersion.swift"; }
snapshot() {
  SNAP_APP=$(cd "$APP" && "$REAL_GIT" rev-parse HEAD) SNAP_APP_ORIGIN=$(cat "$STATE/main_sha")
  SNAP_FILES=$(cat "$APP/version.env" "$APP/Sources/DemoCore/DemoVersion.swift")
}
# Nothing was committed or pushed anywhere, and ../landing is as it was.
no_writes() {
  ! grep -Eq '^git\[[^]]*\] (add|commit|push)( |$)' "$STATE/calls.log" || fail "git wrote: $1"
  [[ "$(landing_state)" == "$LAND_STATE" ]] || fail "../landing changed: $1"
  [[ "$(cd "$APP" && "$REAL_GIT" rev-parse HEAD)" == "$SNAP_APP" ]] || fail "app commit: $1"
  [[ "$(cat "$STATE/main_sha")" == "$SNAP_APP_ORIGIN" ]] || fail "app push: $1"
}
# The run stopped with a message matching $1 before the build and changed nothing.
stopped() {
  : > "$STATE/calls.log"
  if run "${@:2}"; then fail "accepted: $1"; fi
  grep -q -- "$1" "$STATE/err" || fail "no message '$1'"
  [[ "$(cat "$APP/version.env" "$APP/Sources/DemoCore/DemoVersion.swift")" == "$SNAP_FILES" ]] || fail "version changed: $1"
  ! grep -Eq '^(build\.sh|publish\.sh|homebrew|cm )' "$STATE/calls.log" || fail "a step ran: $1"
  no_writes "$1"
}
# The version is out and its cask is current (or there is none): NOTHING_TO_RELEASE, exit 0,
# after the checks of main and the notes, and no build, publish, cask or site deploy.
nothing() {
  : > "$STATE/calls.log"
  run || fail "NOTHING_TO_RELEASE did not exit 0: $1"
  grep -qx 'NOTHING_TO_RELEASE v0.7.5' "$STATE/out" || fail "no NOTHING_TO_RELEASE: $1"
  grep -q '^gh api repos/test-org/demo/commits/main' "$STATE/calls.log" || fail "no checks before NOTHING_TO_RELEASE: $1"
  ! grep -Eq '^(build\.sh|publish\.sh|homebrew|cm )' "$STATE/calls.log" || fail "a step ran: $1"
  ! grep -q 'RELEASE_DONE' "$STATE/out" || fail "RELEASE_DONE with nothing to release: $1"
  [[ "$(cat "$APP/version.env" "$APP/Sources/DemoCore/DemoVersion.swift")" == "$SNAP_FILES" ]] || fail "version changed: $1"
  no_writes "$1"
}
# The recorded calls hold these lines in this order.
in_order() {
  local pattern line=0 found
  for pattern in "$@"; do
    found=$(tail -n "+$((line + 1))" "$STATE/calls.log" | grep -n -m1 -E -- "$pattern" | cut -d: -f1) \
      || fail "missing in order: $pattern"
    line=$((line + found))
  done
}

# --- release_next.sh: refusals before the build -------------------------------------------
setup; snapshot
stopped 'Usage: Scripts/release_next.sh' --dry-run
[[ ! -s "$STATE/calls.log" ]] || fail 'argument run called a command'
sed -i '' '/^GITHUB_REPO=/d' "$APP/release.env"
stopped 'release.env has no GITHUB_REPO'
(cd "$APP" && "$REAL_GIT" checkout -q release.env)
echo x > "$APP/other.txt"
stopped 'change of other.txt'
rm "$APP/other.txt"; echo '# x' >> "$APP/version.env"; snapshot
stopped 'change of version.env'

# HEAD must be main of GITHUB_REPO on GitHub: neither ahead nor behind; no branch or remote needed.
setup; (cd "$APP" && echo local > feature.txt && "$REAL_GIT" add feature.txt && "$REAL_GIT" commit -qm local); snapshot
stopped 'is not main of test-org/demo on GitHub'
setup; (cd "$APP" && echo landed > feature.txt && land landed && "$REAL_GIT" reset -q --hard HEAD~1); snapshot
stopped 'is not main of test-org/demo on GitHub'
setup; printf '%040d\n' 7 > "$STATE/main_sha"; snapshot
stopped 'is not main of test-org/demo on GitHub'
setup; touch "$STATE/gh_main_fail"; snapshot
stopped 'Cannot read the main commit of test-org/demo on GitHub'
setup; echo 'not a sha' > "$STATE/main_sha"; snapshot
stopped 'Cannot read the main commit of test-org/demo on GitHub'
# A named branch other than main is fine when its HEAD is main on GitHub.
setup; (cd "$APP" && "$REAL_GIT" checkout -q -b deploy); snapshot
run || fail 'a branch at main on GitHub was refused'

# The notes must be committed and not empty; version.env must match the Swift file.
setup; rm "$APP/docs/releases/v0.7.5.md"; land 'no notes'; snapshot
stopped 'commit the release notes docs/releases/v0.7.5.md'
setup; : > "$APP/docs/releases/v0.7.5.md"; land 'empty notes'; snapshot
stopped 'docs/releases/v0.7.5.md are empty'
setup; sed -i '' 's/0.7.5/0.7.4/' "$APP/Sources/DemoCore/DemoVersion.swift"; land drift; snapshot
stopped 'does not hold version 0.7.5'

# The version must be greater than the latest release, the build greater than both feeds.
setup; published v0.8.0; snapshot
stopped 'Version 0.7.5 must be greater than the latest release v0.8.0'
setup; feed 20 > "$STATE/site.xml"; snapshot
stopped 'BUILD_NUMBER=20 must be greater than the published 20'
setup; feed 21 > "$STATE/github.xml"; snapshot
stopped 'BUILD_NUMBER=20 must be greater than the published 21'
setup; touch "$STATE/curl_fail"; snapshot
stopped 'Cannot check the feed'
setup; touch "$STATE/gh_fail"; snapshot
stopped 'Cannot read the GitHub releases'

# Drafts, duplicates and already published versions.
setup; jq '[[{tag_name:"v0.7.5",draft:true}]] + .' "$STATE/releases.json" > "$STATE/r" && mv "$STATE/r" "$STATE/releases.json"; snapshot
stopped 'draft release v0.7.5'
setup; published v0.7.5; jq '. + .' "$STATE/releases.json" > "$STATE/r" && mv "$STATE/r" "$STATE/releases.json"; snapshot
stopped 'More than one GitHub release has the tag v0.7.5'
setup; published v0.7.5; cask 0.7.5 > "$STATE/cask.rb"; snapshot
nothing 'cask current'
setup; published v0.7.5; sed -i '' '/^HOMEBREW_CASK=/d' "$APP/release.env"; land 'no cask'; snapshot
nothing 'no cask'
# The checks of main on GitHub and the notes run before NOTHING_TO_RELEASE.
setup; published v0.7.5; cask 0.7.5 > "$STATE/cask.rb"
(cd "$APP" && echo local > feature.txt && "$REAL_GIT" add feature.txt && "$REAL_GIT" commit -qm local); snapshot
stopped 'is not main of test-org/demo on GitHub'
setup; published v0.7.5; cask 0.7.5 > "$STATE/cask.rb"; rm "$APP/docs/releases/v0.7.5.md"; land 'no notes'; snapshot
stopped 'commit the release notes docs/releases/v0.7.5.md'
setup; published v0.7.5; touch "$STATE/cask_fail"; snapshot
stopped 'Cannot read the Homebrew cask'

# --- release_next.sh in the Deploy folder of CM: a detached HEAD at CM_DEPLOY_COMMIT, no origin -
# The folder the way CM makes it: git init, every branch of the app into refs/remotes/cm/*, a
# detached checkout of the commit, no origin.
cm_folder() {
  DEPLOY="$TMP/w/deploy"
  rm -rf "$DEPLOY"
  "$REAL_GIT" init -q "$DEPLOY"
  (cd "$DEPLOY" && "$REAL_GIT" fetch -q "$APP" '+refs/heads/*:refs/remotes/cm/*' \
    && "$REAL_GIT" checkout -q -f --detach "$1")
  ! "$REAL_GIT" -C "$DEPLOY" remote | grep -q . || fail 'the CM folder has a remote'
}
cm_run() { (cd "$DEPLOY" && CM_DEPLOY_COMMIT="$1" APP_IDENTITY='Developer ID Application: Test' NOTARY_PROFILE=test \
  bash Scripts/release/next.sh >"$STATE/out" 2>"$STATE/err"); }
# Never the branch, never origin.
cm_no_origin() {
  ! grep -Eq '^git\[deploy\] (symbolic-ref|fetch|ls-remote)' "$STATE/calls.log" || fail "branch or origin used: $1"
  ! grep -q '^gh api repos/test-org/demo/commits/main' "$STATE/calls.log" || fail "CM mode read main instead of compare: $1"
}
cm_passes() {
  : > "$STATE/calls.log"; echo "$2" > "$STATE/compare"
  cm_run "$1" || fail "CM Deploy refused on $2"
  grep -q "^gh api repos/test-org/demo/compare/$("$REAL_GIT" -C "$DEPLOY" rev-parse HEAD)...main --jq .status\$" \
    "$STATE/calls.log" || fail "no compare of the full sha: $2"
  in_order '^gh api repos/test-org/demo/compare/' '^build\.sh' '^publish\.sh'
  grep -q '^RELEASE_DONE: Demo App 0.7.5 (build 20)$' "$STATE/out" || fail "CM Deploy not done: $2"
  cm_no_origin "$2"
}
cm_stopped() {
  : > "$STATE/calls.log"; echo "$3" > "$STATE/compare"
  if cm_run "$2"; then fail "CM Deploy accepted: $1 ($3)"; fi
  grep -q -- "$1" "$STATE/err" || fail "no message '$1' ($3): $(cat "$STATE/err")"
  ! grep -Eq '^(build\.sh|publish\.sh|homebrew|cm )' "$STATE/calls.log" || fail "a step ran: $1 ($3)"
  cm_no_origin "$1"
}
cm_setup() { setup; HEAD1=$("$REAL_GIT" -C "$APP" rev-parse HEAD); cm_folder "$HEAD1"; }
cm_setup; cm_passes "$HEAD1" identical
# Main on GitHub moved on since the Deploy started: still released.
cm_setup; printf '%040d\n' 7 > "$STATE/main_sha"; cm_passes "$HEAD1" ahead
for compare in behind diverged error; do
  cm_setup; cm_stopped "Commit ${HEAD1:0:7} is not on main of test-org/demo on GitHub yet" "$HEAD1" "$compare"
done
# HEAD must be CM_DEPLOY_COMMIT; a short sha or a ref naming the same commit is fine.
setup; HEAD1=$("$REAL_GIT" -C "$APP" rev-parse HEAD); echo later > "$APP/later.txt"; land later
"$REAL_GIT" -C "$APP" branch -f main HEAD
HEAD2=$("$REAL_GIT" -C "$APP" rev-parse HEAD); cm_folder "$HEAD2"
cm_stopped "HEAD is $HEAD2, not CM_DEPLOY_COMMIT $HEAD1." "$HEAD1" identical
cm_folder "$HEAD2"; cm_passes "${HEAD2:0:12}" identical
# A dirty tree refuses.
cm_folder "$HEAD2"; echo x > "$DEPLOY/other.txt"
cm_stopped 'change of other.txt' "$HEAD2" identical
echo 'CM Deploy tests passed.'

# --- release_next.sh: a clean main is released, never raised, committed or pushed -----------
setup; snapshot
run || fail 'good run failed'
grep -q 'mode build, Demo App 0.7.5 (build 20)' "$STATE/out" || fail 'good run mode'
version_is 0.7.5 20 || fail 'the run changed the version'
in_order '^gh api repos/test-org/demo/commits/main' '^build\.sh' '^publish\.sh' '^gh api repos/test-org/demo/commits/main' '^cm deploy landing$'
! grep -Eq '^git\[[^]]*\] (fetch|ls-remote|symbolic-ref|remote)( |$)' "$STATE/calls.log" || fail 'a check needed a branch or a remote'
! grep -q '^homebrew' "$STATE/calls.log" || fail 'next.sh published the cask besides publish.sh'
grep -q '^RELEASE_DONE: Demo App 0.7.5 (build 20)$' "$STATE/out" || fail 'done line'
grep -q 'Stage times:' "$STATE/out" && grep -q ' total$' "$STATE/out" || fail 'no stage times'
no_writes 'good run'
# The same version again: it is out now, and its cask is current.
cask 0.7.5 > "$STATE/cask.rb"
nothing 'the same version again'

# A failing build publishes nothing; the next run builds the same version again.
setup; snapshot; touch "$STATE/build_fail"
if run; then fail 'accepted a failing build'; fi
grep -q 'Notarization was not accepted' "$STATE/err" || fail 'message of the build'
! grep -Eq '^(publish\.sh|homebrew|cm )' "$STATE/calls.log" || fail 'a step ran after failure'
no_writes 'failing build'
rm "$STATE/build_fail"; : > "$STATE/calls.log"
run || fail 'second run failed'
version_is 0.7.5 20 || fail 'second run changed the version'
in_order '^build\.sh' '^publish\.sh' '^cm deploy landing$'
no_writes 'second run'

# Published, but the cask is stale or missing: only the cask (and the site), no build.
others() { jq -n '[range(100) | {tag_name: "v0.0.\(.)", draft: false}]'; }
setup; published v0.7.5
jq --argjson others "$(others)" '[$others] + .' "$STATE/releases.json" > "$STATE/r" && mv "$STATE/r" "$STATE/releases.json"; snapshot
run || fail 'stale cask run failed'
grep -q 'mode cask' "$STATE/out" || fail 'release on page 2 not found or cask not stale'
in_order '^homebrew\.sh --publish$' '^cm deploy landing$'
! grep -Eq '^(build|publish)\.sh' "$STATE/calls.log" || fail 'stale cask run built or published'
grep -q '^RELEASE_DONE: Demo App 0.7.5 (build 20)$' "$STATE/out" || fail 'stale cask done line'
no_writes 'stale cask'
setup; published v0.7.5; rm "$STATE/cask.rb"; snapshot
run || fail 'missing cask run failed'
in_order '^homebrew\.sh --publish$'
! grep -Eq '^(build|publish)\.sh' "$STATE/calls.log" || fail 'missing cask run built or published'

# The site deploy: printed without cm, off when empty, a failure names the command.
setup; snapshot
PATH="$NO_CM_PATH" run || fail 'run without cm failed'
grep -q 'publish the site with: cm deploy landing' "$STATE/out" || fail 'site command not printed'
! grep -q '^cm ' "$STATE/calls.log" || fail 'cm called while missing'
grep -q '^RELEASE_DONE' "$STATE/out" || fail 'run without cm not done'
setup; snapshot
RELEASE_SITE_DEPLOY='' run || fail 'run without a site deploy failed'
! grep -q '^cm \|cm deploy' "$STATE/calls.log" "$STATE/out" || fail 'empty RELEASE_SITE_DEPLOY still deployed'
setup; snapshot; touch "$STATE/cm_fail"
if run; then fail 'accepted a failed site deploy'; fi
grep -q "The site deploy failed; run 'cm deploy landing' again" "$STATE/err" || fail 'site deploy failure message'

# An app without Sparkle, Homebrew or landing page: no feed, cask or site.
setup
sed -i '' -E '/^(SPARKLE_|HOMEBREW_|LANDING_SLUG|VERSION_SWIFT)/d' "$APP/release.env"; land plain; snapshot
touch "$STATE/curl_fail"
run || fail 'plain app run failed'
in_order '^build\.sh' '^publish\.sh'
! grep -Eq '^(curl|homebrew|cm )' "$STATE/calls.log" || fail 'plain app used a feed, the tap or the site'
no_writes 'plain app'
echo 'release_next tests passed.'

# --- signing defaults: the one Developer ID Application identity of the Keychain and `ting` ---
H1=$(printf '1%.0s' {1..40}) H2=$(printf '2%.0s' {1..40}) H3=$(printf '3%.0s' {1..40})
ID1='Developer ID Application: Test Team (ABCDE12345)' ID2='Developer ID Application: Other Team (FGHIJ67890)'
identity() { printf '  %d) %s "%s"\n' "$1" "$2" "$3" >> "$STATE/identities"; }
built_with() { grep -qxF "build.sh  identity=$1 profile=$2" "$STATE/calls.log" || fail "build.sh did not get $1 / $2"; }
# None: refused before the build, the message asks for APP_IDENTITY.
setup; snapshot
APP_IDENTITY='' stopped 'found 0, set APP_IDENTITY'
grep -q '^security find-identity -v -p codesigning$' "$STATE/calls.log" || fail 'Keychain not asked'
# One (an Apple Development identity does not count): taken, with the notary profile `ting`.
setup; identity 1 "$H1" "$ID1"; identity 2 "$H3" 'Apple Development: Test Team (ZZZZZ00000)'; snapshot
APP_IDENTITY='' NOTARY_PROFILE='' run || fail 'one identity run failed'
grep -qxF "APP_IDENTITY: $ID1 (from Keychain)" "$STATE/out" || fail 'identity from Keychain not printed'
grep -qx 'NOTARY_PROFILE: ting (default)' "$STATE/out" || fail 'default notary profile not printed'
built_with "$ID1" ting
in_order '^build\.sh' '^publish\.sh'
# Two: refused, with the names and without the hashes.
setup; identity 1 "$H1" "$ID1"; identity 2 "$H2" "$ID2"; snapshot
APP_IDENTITY='' stopped 'found 2, set APP_IDENTITY'
grep -qF "  $ID1" "$STATE/err" && grep -qF "  $ID2" "$STATE/err" || fail 'the names of the identities are not listed'
! grep -q "$H1\|$H2" "$STATE/err" "$STATE/out" || fail 'a hash was printed'
# Two lines with the same SHA-1 (two keychains) are one identity.
setup; identity 1 "$H1" "$ID1"; identity 2 "$H1" "$ID1"; snapshot
APP_IDENTITY='' NOTARY_PROFILE='' run || fail 'same hash twice run failed'
built_with "$ID1" ting
# The environment wins, even over two identities.
setup; identity 1 "$H1" "$ID1"; identity 2 "$H2" "$ID2"; snapshot
APP_IDENTITY="$ID2" NOTARY_PROFILE=other run || fail 'identity from the environment run failed'
grep -qxF "APP_IDENTITY: $ID2 (set)" "$STATE/out" && grep -qx 'NOTARY_PROFILE: other (set)' "$STATE/out" \
  || fail 'environment values not printed as set'
built_with "$ID2" other
! grep -q '^security' "$STATE/calls.log" || fail 'Keychain asked although APP_IDENTITY is set'
# release.env wins too.
setup; identity 1 "$H1" "$ID1"
printf 'APP_IDENTITY="%s"\nNOTARY_PROFILE=fromenv\n' "$ID2" >> "$APP/release.env"; land 'signing in release.env'; snapshot
APP_IDENTITY='' NOTARY_PROFILE='' run || fail 'release.env signing run failed'
grep -qxF "APP_IDENTITY: $ID2 (set)" "$STATE/out" && grep -qx 'NOTARY_PROFILE: fromenv (set)' "$STATE/out" \
  || fail 'release.env values not printed as set'
built_with "$ID2" fromenv
# build.sh with neither variable set: past its signing check with the Keychain identity and `ting`;
# the stub package_app.sh records them and stops the build.
setup; identity 1 "$H1" "$ID1"; cp "$KIT_SOURCE/build.sh" "$APP/Scripts/release/build.sh"; : > "$STATE/calls.log"
if (cd "$APP" && PATH="$TMP/docbin:$NO_CM_PATH" SPARKLE_BIN="$TMP/sparkle" RELEASE_SERIAL_TESTS=1 \
  bash Scripts/release/build.sh >"$STATE/out" 2>"$STATE/err"); then fail 'build.sh passed the stub package_app.sh'; fi
grep -qxF "APP_IDENTITY: $ID1 (from Keychain)" "$STATE/out" || fail 'build.sh did not print the identity'
in_order '^xcrun notarytool history --keychain-profile ting ' '^swift test ' \
  '^package_app\.sh release identity=Developer ID Application: Test Team \(ABCDE12345\) mode=developer-id$'
! grep -q 'Set APP_IDENTITY\|Set NOTARY_PROFILE' "$STATE/err" || fail 'build.sh still asks for the variables'
echo 'signing tests passed.'

# --- prepare.sh: no git, no network; a refusal changes nothing --------------------------------
[[ -x "$KIT_SOURCE/prepare.sh" ]] || fail 'prepare.sh is not executable'
setup; snapshot; : > "$STATE/calls.log"
if prep; then fail 'prepare accepted missing notes'; fi
grep -q 'Write the release notes docs/releases/v0.7.6.md first' "$STATE/err" || fail 'prepare notes message'
version_is 0.7.5 20 || fail 'prepare without notes changed the version'
: > "$APP/docs/releases/v0.7.6.md"
if prep; then fail 'prepare accepted empty notes'; fi
version_is 0.7.5 20 || fail 'prepare with empty notes changed the version'
for lower in 0.7.5 0.7.4 0.6.9; do
  if prep "$lower"; then fail "prepare accepted $lower"; fi
  grep -q "must be greater than the current 0.7.5" "$STATE/err" || fail "prepare message for $lower"
  version_is 0.7.5 20 || fail "prepare $lower changed the version"
done
for bad in 1.2 v0.8.0 '0.8.0 0.9.0'; do
  # shellcheck disable=SC2086
  if prep $bad; then fail "prepare accepted '$bad'"; fi
  version_is 0.7.5 20 || fail "prepare '$bad' changed the version"
done
echo 'Notes of 0.7.6.' > "$APP/docs/releases/v0.7.6.md"
sed -i '' 's/0.7.5/0.7.0/' "$APP/Sources/DemoCore/DemoVersion.swift"
if prep; then fail 'prepare accepted a drifted Swift file'; fi
grep -qx 'MARKETING_VERSION=0.7.5' "$APP/version.env" || fail 'prepare changed version.env with a drifted Swift file'
sed -i '' 's/0.7.0/0.7.5/' "$APP/Sources/DemoCore/DemoVersion.swift"
prep || fail 'prepare of the next patch failed'
version_is 0.7.6 21 || fail 'prepare did not raise to 0.7.6 (build 21)'
grep -q '^PREPARED: Demo App 0.7.6 (build 21)$' "$STATE/out" || fail 'prepare output'
grep -qx '# Version.' "$APP/version.env" || fail 'prepare lost the rest of version.env'
echo 'Notes of 0.9.0.' > "$APP/docs/releases/v0.9.0.md"
prep 0.9.0 || fail 'prepare 0.9.0 failed'
version_is 0.9.0 22 || fail 'prepare did not raise to 0.9.0 (build 22)'
! grep -Eq '^(git|gh|curl|cm)' "$STATE/calls.log" || fail "prepare used git or the network: $(cat "$STATE/calls.log")"
no_writes 'prepare'
echo 'prepare tests passed.'

# --- doctor.sh: no ../landing and no npm needed; source lines; Sparkle tools ------------------
doc() { (cd "$APP" && PATH="$TMP/docbin:$NO_CM_PATH" bash Scripts/release/doctor.sh >"$STATE/out" 2>"$STATE/err"); }
doc_ready() { doc || fail "doctor failed: $1"; grep -q '^DOCTOR: ready$' "$STATE/out" || fail "doctor not ready: $1"; }
sparkle_line() { grep -qxF "Sparkle tools: $1 ($2)" "$STATE/out" || fail "no Sparkle line '$1 ($2)'"; }
no_sparkle_fetch() {
  ! grep -q '^swift package resolve' "$STATE/calls.log" || fail "swift package resolve ran: $1"
  ! grep -q '^curl https://sparkle' "$STATE/calls.log" || fail "the Sparkle archive was downloaded: $1"
}
cache_of() { mkdir -p "$APP/.build/sparkle-tools/bin" && printf '# %s\n' "$1" > "$APP/.build/sparkle-tools/CHANGELOG" \
  && cp "$TMP/sparkle/"* "$APP/.build/sparkle-tools/bin/"; }
setup; rm -rf "$LAND"; identity 1 "$H1" "$ID1"
SPARKLE_BIN="$TMP/sparkle" doc_ready 'without ../landing and npm'
grep -q 'cm is not in PATH' "$STATE/out" || fail 'doctor did not note the missing cm'
! grep -qi 'landing checkout\|npm' "$STATE/out" || fail 'doctor still checks the landing checkout or npm'
grep -qxF "APP_IDENTITY: $ID1 (from Keychain)" "$STATE/out" || fail 'doctor identity line'
grep -qx 'NOTARY_PROFILE: ting (default)' "$STATE/out" || fail 'doctor notary line'
grep -q '^xcrun notarytool history --keychain-profile ting ' "$STATE/calls.log" || fail 'doctor did not check ting'
sparkle_line "$TMP/sparkle" SPARKLE_BIN
no_sparkle_fetch 'SPARKLE_BIN'
grep -q '  ok    HEAD is main of test-org/demo on GitHub' "$STATE/out" || fail 'doctor main line'
# Set values; a HEAD that is not main on GitHub is a note.
setup; identity 1 "$H1" "$ID1"; (cd "$APP" && "$REAL_GIT" checkout -q -b ticket && "$REAL_GIT" commit -q --allow-empty -m ticket)
APP_IDENTITY="$ID1" NOTARY_PROFILE=other SPARKLE_BIN="$TMP/sparkle" doc_ready 'set values on a branch'
grep -qxF "APP_IDENTITY: $ID1 (set)" "$STATE/out" && grep -qx 'NOTARY_PROFILE: other (set)' "$STATE/out" \
  || fail 'doctor set lines'
grep -q '^  note  HEAD is not main of test-org/demo on GitHub' "$STATE/out" || fail 'doctor did not note the branch'
! grep -q 'FAIL' "$STATE/out" || fail 'doctor failed on a branch'
# Two identities: a FAIL line with the names, and the rest of the check still runs.
setup; identity 1 "$H1" "$ID1"; identity 2 "$H2" "$ID2"
if SPARKLE_BIN="$TMP/sparkle" doc; then fail 'doctor accepted two identities'; fi
grep -q 'FAIL  Developer ID Application identities in Keychain: found 2, set APP_IDENTITY' "$STATE/out" \
  || fail 'doctor two identities line'
grep -q '^DOCTOR: 1 problem(s)$' "$STATE/out" || fail 'doctor problem count'
# Sparkle from the cache: no resolve, no download.
setup; identity 1 "$H1" "$ID1"; cache_of 2.10.1
doc_ready 'cache'
sparkle_line "$APP/.build/sparkle-tools/bin" cache
no_sparkle_fetch 'cache'
# From the SwiftPM artifact after `swift package resolve`; an old cache does not count.
setup; identity 1 "$H1" "$ID1"; cache_of 2.9.0; echo 2.10.1 > "$STATE/spm_version"
doc_ready 'SwiftPM artifact'
sparkle_line "$APP/.build/artifacts/sparkle/Sparkle/bin" 'SwiftPM artifact'
grep -q '^swift package resolve$' "$STATE/calls.log" || fail 'no swift package resolve'
! grep -q '^curl https://sparkle' "$STATE/calls.log" || fail 'downloaded although the artifact matches'
# Another version in the cache and the artifact: the archive is downloaded, checked and extracted.
setup; identity 1 "$H1" "$ID1"; cache_of 2.9.0; echo 2.9.0 > "$STATE/spm_version"
mkdir -p "$TMP/t"
TMPDIR="$TMP/t" doc_ready 'downloaded archive'
sparkle_line "$APP/.build/sparkle-tools/bin" 'downloaded archive'
grep -q '^curl https://sparkle.invalid/Sparkle-2.10.1.tar.xz$' "$STATE/calls.log" || fail 'no download'
[[ "$(head -1 "$APP/.build/sparkle-tools/CHANGELOG")" == '# 2.10.1' ]] || fail 'the cache is not 2.10.1'
[[ -z "$(ls -A "$TMP/t")" ]] || fail "temporary files left: $(ls -A "$TMP/t")"
# appcast.sh in normal mode takes the cache now and signs the archive.
: > "$STATE/calls.log"; mkdir -p "$APP/dist"; echo zip > "$APP/dist/Demo-0.7.5-universal.zip"
(cd "$APP" && PATH="$NO_CM_PATH" bash Scripts/release/appcast.sh >"$STATE/out" 2>"$STATE/err") || fail 'appcast.sh failed'
grep -q '^APPCAST_READY: ' "$STATE/out" && [[ -f "$APP/dist/appcast.xml" ]] || fail 'appcast.sh made no appcast'
no_sparkle_fetch 'appcast.sh with the cache'
# appcast.sh --check downloads too when there is nothing else.
rm -rf "$APP/.build"; rm "$STATE/spm_version"; : > "$STATE/calls.log"
(cd "$APP" && PATH="$NO_CM_PATH" bash Scripts/release/appcast.sh --check >"$STATE/out" 2>"$STATE/err") \
  || fail 'appcast.sh --check failed'
grep -q '^APPCAST_TOOLS_READY$' "$STATE/out" && grep -q '^curl https://sparkle' "$STATE/calls.log" || fail 'appcast.sh --check download'
! grep -q 'set SPARKLE_BIN' "$STATE/out" "$STATE/err" "$KIT_SOURCE/appcast.sh" || fail 'the old SPARKLE_BIN message is back'
# A wrong sha256 refuses and leaves nothing in .build/sparkle-tools or the temporary folder.
setup; identity 1 "$H1" "$ID1"
if TMPDIR="$TMP/t" RELEASE_SPARKLE_SHA256=$(printf %064d 0) doc; then fail 'doctor accepted a bad Sparkle sha256'; fi
grep -q "FAIL  Sparkle tools: The Sparkle archive .* has sha256 $RELEASE_SPARKLE_SHA256, not the pinned 0\{64\}; refusing it." \
  "$STATE/out" || fail 'doctor bad sha256 line'
[[ ! -e "$APP/.build/sparkle-tools" ]] || fail 'a bad archive left .build/sparkle-tools'
[[ -z "$(ls -A "$TMP/t")" ]] || fail "a bad archive left temporary files: $(ls -A "$TMP/t")"
if (cd "$APP" && PATH="$NO_CM_PATH" RELEASE_SPARKLE_SHA256=$(printf %064d 0) bash Scripts/release/appcast.sh --check \
  >"$STATE/out" 2>"$STATE/err"); then fail 'appcast.sh accepted a bad Sparkle sha256'; fi
grep -q 'not the pinned' "$STATE/err" && [[ ! -e "$APP/.build/sparkle-tools" ]] || fail 'appcast.sh bad sha256'
# Without SPARKLE_ACCOUNT: no Sparkle line, no resolve, no download.
setup; identity 1 "$H1" "$ID1"; sed -i '' -E '/^SPARKLE_/d' "$APP/release.env"
doc_ready 'no Sparkle'
! grep -q '^Sparkle tools' "$STATE/out" || fail 'doctor printed a Sparkle line without SPARKLE_ACCOUNT'
no_sparkle_fetch 'no SPARKLE_ACCOUNT'
# With CM_DEPLOY_COMMIT in the Deploy folder: the commit check is a check, a failure a problem.
cm_setup; identity 1 "$H1" "$ID1"
cm_doc() { (cd "$DEPLOY" && CM_DEPLOY_COMMIT="$HEAD1" SPARKLE_BIN="$TMP/sparkle" PATH="$TMP/docbin:$NO_CM_PATH" \
  bash Scripts/release/doctor.sh >"$STATE/out" 2>"$STATE/err"); }
echo identical > "$STATE/compare"; : > "$STATE/calls.log"
cm_doc || fail 'CM doctor failed on identical'
grep -q '^DOCTOR: ready$' "$STATE/out" || fail 'CM doctor not ready on identical'
grep -q "^  ok    commit ${HEAD1:0:7} (CM_DEPLOY_COMMIT) is on main of test-org/demo" "$STATE/out" || fail 'CM doctor ok line'
! grep -q 'git checkout on' "$STATE/out" || fail 'CM doctor printed the branch note'
cm_no_origin 'CM doctor'
echo behind > "$STATE/compare"
if cm_doc; then fail 'CM doctor accepted behind'; fi
grep -q "^  FAIL  commit ${HEAD1:0:7} (CM_DEPLOY_COMMIT) is on main of test-org/demo" "$STATE/out" || fail 'CM doctor FAIL line'
grep -q '^DOCTOR: 1 problem(s)$' "$STATE/out" || fail 'CM doctor problem count'
echo 'doctor tests passed.'

[[ "$("$REAL_GIT" -C "$SENTINEL" rev-parse HEAD)" == "$SENTINEL_HEAD" \
  && -z "$("$REAL_GIT" -C "$SENTINEL" status --porcelain)" ]] || fail 'the inherited LANDING checkout was touched'
bash "$KIT_SOURCE/test_publish.sh"
bash "$KIT_SOURCE/test_install.sh"
echo 'KIT_TESTS_PASSED'
