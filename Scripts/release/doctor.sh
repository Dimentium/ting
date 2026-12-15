#!/usr/bin/env bash
# Read-only check that this repository is ready for Scripts/release_next.sh: configuration,
# tools, signing identity, notarization profile, Sparkle tools and key and GitHub access. It
# builds, signs, uploads and publishes nothing; it may resolve the Swift package or download the
# pinned Sparkle archive into .build/sparkle-tools. APP_IDENTITY and NOTARY_PROFILE are optional
# (see signing_defaults in common.sh); it prints where each value comes from.
#   Scripts/release/doctor.sh
source "$(dirname "$0")/common.sh"
read_version
problems=0
ok() { printf '  ok    %s\n' "$*"; }
bad() { printf '  FAIL  %s\n' "$*"; problems=$((problems + 1)); }
check() { local label=$1; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi; }

echo "$APP_NAME $MARKETING_VERSION ($BUILD_NUMBER), bundle $BUNDLE_ID"
check "Scripts/package_app.sh is executable" test -x Scripts/package_app.sh
[[ -z "$BUNDLE_CHECK" ]] || check "$BUNDLE_CHECK exists" test -f "$BUNDLE_CHECK"
[[ -z "$HOMEBREW_CASK" ]] || check "Scripts/homebrew_cask.rb has @VERSION@ and @SHA256@" \
  bash -c 'grep -q @VERSION@ Scripts/homebrew_cask.rb && grep -q @SHA256@ Scripts/homebrew_cask.rb'
[[ -z "$VERSION_SWIFT_FILE" ]] || check "$VERSION_SWIFT_FILE holds $MARKETING_VERSION" \
  grep -qF "${VERSION_SWIFT_PREFIX}${MARKETING_VERSION}\"" "$VERSION_SWIFT_FILE"
for tool in swift xcrun codesign lipo ditto shasum jq; do check "tool $tool" command -v "$tool"; done

# The signing defaults (common.sh): a refusal is a problem here, not the end of the check.
if signing_error=$(signing_defaults 2>&1); then
  signing_defaults
  signing_summary
  if [[ "$APP_IDENTITY_SOURCE" == set ]]; then
    check "signing identity \"$APP_IDENTITY\" in Keychain" \
      bash -c 'security find-identity -v -p codesigning | grep -qF -e "\"$0\"" -e " $0 "' "$APP_IDENTITY"
  fi
  check "notarytool profile $NOTARY_PROFILE" xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --output-format json
else
  bad "${signing_error#release: }"
fi
if [[ -n "$SPARKLE_ACCOUNT" ]]; then
  # sparkle_tools may resolve the package or download and verify the pinned archive.
  # Run once, in a subshell, so that a refusal is a FAIL line: its output goes to a log.
  sparkle_log=$(mktemp "${TMPDIR:-/tmp}/release-doctor.XXXXXX")
  if sparkle_found=$(sparkle_tools >"$sparkle_log" 2>&1 && printf '%s\t%s' "$SPARKLE_SOURCE" "$SPARKLE_BIN"); then
    SPARKLE_SOURCE=${sparkle_found%%$'\t'*} SPARKLE_BIN=${sparkle_found#*$'\t'}
    export SPARKLE_BIN
    echo "Sparkle tools: $SPARKLE_BIN ($SPARKLE_SOURCE)"
    check "Sparkle tools and Keychain key ($SPARKLE_ACCOUNT)" bash "$KIT/appcast.sh" --check
  else
    bad "Sparkle tools: $(grep '^release: ' "$sparkle_log" | tail -1 | sed 's/^release: //')"
  fi
  rm -f "$sparkle_log"
fi

if [[ -n "$GITHUB_REPO" ]]; then
  if [[ -n "${CM_DEPLOY_COMMIT:-}" ]]; then
    # The Deploy folder of CM: the check of release_next.sh, in a subshell because it dies.
    in_subshell() { ( "$@" ); }
    check "commit ${CM_DEPLOY_COMMIT:0:7} (CM_DEPLOY_COMMIT) is on main of $GITHUB_REPO, at HEAD, clean tree" \
      in_subshell check_release_commit
  else
    # Not a failure: a Ticket branch may run the doctor; release_next.sh itself refuses a HEAD that
    # is not main of GITHUB_REPO on GitHub. No branch name or origin remote is needed.
    if ! main_sha=$(github_main_sha); then bad "Cannot read the main commit of $GITHUB_REPO on GitHub"
    elif [[ "$(git rev-parse HEAD 2>/dev/null)" == "$main_sha" ]]; then ok "HEAD is main of $GITHUB_REPO on GitHub"
    else printf '  note  HEAD is not main of %s on GitHub (%s): release_next.sh releases only main\n' "$GITHUB_REPO" "${main_sha:0:12}"; fi
  fi
  check "GitHub access to $GITHUB_REPO" gh api "repos/$GITHUB_REPO" --jq .full_name
  check "docs/releases exists" test -d docs/releases
  [[ -z "$HOMEBREW_CASK" ]] || check "GitHub access to $HOMEBREW_TAP_REPO" gh api "repos/$HOMEBREW_TAP_REPO" --jq .full_name
else
  ok "no GITHUB_REPO: local signed builds only (Scripts/release.sh)"
fi
if [[ -n "$LANDING_SLUG" && -n "$SITE_DEPLOY" ]]; then
  # Not a failure: without the tool the release prints the command to publish the site.
  if command -v "${SITE_DEPLOY%% *}" >/dev/null; then ok "site deploy: $SITE_DEPLOY"
  else printf '  note  %s is not in PATH; the release will print "%s"\n' "${SITE_DEPLOY%% *}" "$SITE_DEPLOY"; fi
fi
KIT="$ROOT/../BobukKit"
if [[ -x "$KIT/Scripts/sync.sh" ]]; then
  check "release kit and Vendor/BobukKit match ../BobukKit" bash "$KIT/Scripts/sync.sh" --check "$ROOT"
elif [[ -x "$ROOT/Scripts/update_bobukkit.sh" ]]; then
  # No sibling checkout (a CM slot, a fresh clone): check against the kit's main.
  check "release kit and Vendor/BobukKit match BobukKit main" bash "$ROOT/Scripts/update_bobukkit.sh" --check
fi
if ((problems > 0)); then echo "DOCTOR: $problems problem(s)"; exit 1; fi
echo "DOCTOR: ready"
