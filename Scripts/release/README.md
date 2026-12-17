# bobuk.io release kit

One release scheme for every native `bobuk-io` app (Ting, Splash Finish, HAScS, lowkey).
The files in `Scripts/release/` and the six entry points in `Scripts/` are identical in every
repository. The canonical copy is `BobukKit/ReleaseKit` (`release/` and `entry/`), next to the
shared Swift package. Change it there, run `ReleaseKit/release/test_kit.sh` and raise the kit's
`VERSION`; each app then takes the landed kit in its own Ticket with `Scripts/update_bobukkit.sh`,
and `Scripts/update_bobukkit.sh --check` finds drift. `.bobukkit-release` marks a managed copy.
Never edit the copy in an app repository.

## Commands

| Command | What it does |
| --- | --- |
| `Scripts/release/prepare.sh [X.Y.Z]` | In a Release Ticket: raise the version (default: the next patch), add 1 to `BUILD_NUMBER`, update `VERSION_SWIFT_FILE`. Needs the notes first; no git, no network. |
| `Scripts/release_next.sh` | The Deploy: release the version that is on `main`, below. No arguments. |
| `Scripts/release.sh` | Test, build, sign, notarize, staple, archive, sign the appcast, install and restart. Publishes nothing. |
| `Scripts/publish.sh` | GitHub release (draft, assets with `appcast.xml`, then published), the check of its feed, the Homebrew cask. |
| `Scripts/install.sh [App.app]` | Install an already notarized app in `INSTALL_DIR` and restart it. |
| `Scripts/release/homebrew.sh [--publish]` | Print or publish the cask from `Scripts/homebrew_cask.rb`. |
| `Scripts/package_app.sh [debug|release]` | Build and sign the app bundle (see Packaging). |
| `Scripts/update_bobukkit.sh [--check] [ref]` | Copy BobukKit at `ref` (default `main`) from a fresh clone into the app, or only check the copies. |
| `Scripts/release/doctor.sh` | Readiness check: configuration, tools, identity and notary profile (and where they come from), Sparkle tools and key, GitHub. Publishes nothing. |
| `Scripts/release/test_kit.sh` | Offline tests of the kit with mocks. Safe to run any time. |

`release_next.sh`, `release.sh` and `publish.sh` make a real release. Never run them to check
something; use `doctor.sh` and `test_kit.sh`.

## One release

The version is raised in a Ticket and lands through the Merge train; the Deploy only publishes.
Nothing in the kit commits, pushes or touches a landing checkout.

1. **Release Ticket** «Release <App> <version>»: write `docs/releases/v<version>.md`, run
   `Scripts/release/prepare.sh` (the next patch) or `Scripts/release/prepare.sh X.Y.Z`, and
   commit `version.env`, the Swift version file and the notes. When the release changes what
   the site says, the same Request has a Ticket in landing for the copy.
2. **Merge train**: lands the Ticket on `main` and pushes it.
3. **Deploy** («Выложить»): `Scripts/release_next.sh`. It needs no environment: the signing
   identity, the notary profile and the Sparkle tools have defaults (below);
   `Scripts/release/doctor.sh` shows what a release would use. It:
   1. checks, before the build: no arguments and `GITHUB_REPO`; `version.env` equal to
      `VERSION_SWIFT_FILE`; a clean tree and the commit (`check_release_commit` in `common.sh`,
      below: `CM_DEPLOY_COMMIT` on `main` of GitHub in the Deploy folder of CM, otherwise `HEAD`
      equal to `main` of GitHub); committed, non-empty notes; then the
      GitHub release of the version (table below); for a build, the version greater than the latest GitHub release, (with
      Sparkle) the build number greater than the published feeds, and the signing identity and
      notary profile;
   2. runs `Scripts/release.sh`: the full test suite runs in the background in
      `.build/release-tests` while the universal app builds, is checked and notarized; nothing
      is installed or published unless the tests pass;
   3. runs `Scripts/publish.sh`: first the same check of the commit, then
      the GitHub release with the archive, the checksums and (with Sparkle) `appcast.xml`; then
      a read-only check that
      `https://github.com/<repo>/releases/latest/download/appcast.xml` has the new build; then
      the Homebrew cask.
4. **Site**: for an app with `LANDING_SLUG`, `release_next.sh` ends with `RELEASE_SITE_DEPLOY`
   (default `cm deploy landing`; empty turns it off). The site reads the feeds from the GitHub
   releases when it builds. Without `cm` in `PATH` it prints the command to run and succeeds.

It prints `RELEASE_DONE` and the time of each stage. A failed run is started again with the
same command; the state of the GitHub release decides what is left:

| GitHub release of the version | What `release_next.sh` does |
| --- | --- |
| none | build and publish |
| draft | refuses: publish or delete the draft first |
| published, cask stale | publishes only the cask (`homebrew.sh --publish`), no build |
| published, cask current or no cask | prints `NOTHING_TO_RELEASE v<version>` and exits 0: no build, publish or site deploy |

`NOTHING_TO_RELEASE` means the version on `main` is out already, with its cask: a Deploy of an
app without a new Release Ticket succeeds and changes nothing. A new version needs a Release
Ticket (`prepare.sh`). The checks of a clean tree, `HEAD` equal to `main` on GitHub and the notes
still run first, so a dirty or unlanded tree still fails. When only the site step failed, run `cm deploy landing`
again; `release_next.sh` does not deploy the site for a version that is out. Without a local `dist/`, `homebrew.sh` takes the cask's sha256 from the digest of the archive in
the published release.

## The commit: the Deploy folder of CM or a manual run

`check_release_commit` (`common.sh`) checks the commit a release is made from; `release_next.sh`,
`publish.sh` and `doctor.sh` use it. It is read-only, always wants a clean tree, never looks at the
branch name and never touches `origin`.

- **Deploy folder of CM** (`CM_DEPLOY_COMMIT` set). CM makes the folder with `git init`,
  `git fetch <app> '+refs/heads/*:refs/remotes/cm/*'` and `git checkout -f --detach <sha>`: a
  detached `HEAD` and no `origin`. `HEAD` must be `CM_DEPLOY_COMMIT` (any name of the same
  commit), and `gh api repos/<repo>/compare/<commit>...main` must say `identical` or `ahead`, so
  `main` on GitHub has the commit even when it moved on since the Deploy started. `behind`,
  `diverged` or any API error (a 404 of an unknown commit) refuses: "Commit <sha> is not on main
  of <repo> on GitHub yet; deploy only what the Merge train landed." The GitHub release targets
  `HEAD`. `doctor.sh` runs the same check and counts a failure as a problem.
- **Manual run** (no `CM_DEPLOY_COMMIT`): `HEAD` equal to the commit of `main` of `GITHUB_REPO`
  read through GitHub (`gh api repos/<repo>/commits/main`, `check_head_is_github_main`); a failed
  read stops the release. `doctor.sh` only notes a `HEAD` that is not `main`.

## Defaults: signing and Sparkle

A release needs no environment. `APP_IDENTITY` and `NOTARY_PROFILE` from the environment or
`release.env` always win; otherwise `signing_defaults` (`common.sh`, used by `release_next.sh`,
`release.sh` and `doctor.sh`) takes:

- `APP_IDENTITY`: the only `Developer ID Application` identity that
  `security find-identity -v -p codesigning` lists. Lines with the same SHA-1 (one identity in
  two keychains) count as one. With none or several it refuses with
  `found N, set APP_IDENTITY` and lists the names (never the hashes).
- `NOTARY_PROFILE`: `ting`, the notarytool Keychain profile of the team.

Nothing secret is printed or stored. `doctor.sh` prints `APP_IDENTITY: <name> (from Keychain)` or
`(set)`, and `NOTARY_PROFILE: <name> (default)` or `(set)`.

For an app with `SPARKLE_ACCOUNT`, `sparkle_tools` (`common.sh`, used by `appcast.sh`,
`release.sh` and `doctor.sh`) finds the tools of the pinned Sparkle 2.10.1, in this order:

1. `SPARKLE_BIN`, when it is set;
2. the cache `.build/sparkle-tools/bin`, when the first line of `.build/sparkle-tools/CHANGELOG`
   is `# 2.10.1`;
3. after `swift package resolve`, the SwiftPM artifact `.build/artifacts/sparkle/Sparkle/bin`,
   when its `CHANGELOG` is 2.10.1;
4. otherwise the official `Sparkle-2.10.1.tar.xz` of the GitHub release, downloaded into a
   temporary directory, checked against the sha256 pinned in `common.sh` (the asset digest of
   the release) and only then extracted into `.build/sparkle-tools`. A wrong sha256 refuses and
   leaves nothing in `.build/sparkle-tools`.

`doctor.sh` prints `Sparkle tools: <dir> (SPARKLE_BIN|cache|SwiftPM artifact|downloaded archive)`.
Without `SPARKLE_ACCOUNT` nothing is resolved or downloaded. `swift package clean` removes the
cache; the next release finds the tools again. Tests point the download elsewhere with
`RELEASE_SPARKLE_URL` and `RELEASE_SPARKLE_SHA256`.

## release.env

App facts live in `release.env` at the repository root, next to `version.env`. Only the first
two keys are required.

| Key | Meaning | Default |
| --- | --- | --- |
| `APP_NAME` | Bundle name without `.app`, also used in titles | required |
| `BUNDLE_ID` | `CFBundleIdentifier` | required |
| `APP_EXECUTABLE` | `Contents/MacOS` executable | `APP_NAME` |
| `LEGACY_BUNDLE_IDS` | Older identifiers that an installed copy may have | none |
| `ARCHIVE_PREFIX` | `dist/<prefix>-<version>-universal.zip` | `APP_NAME` without spaces |
| `CHECKSUMS_FILE` | Checksum manifest in `dist/` and on GitHub | `SHA256SUMS.txt` |
| `INSTALL_DIR` | Where releases are installed | `/Applications` |
| `GITHUB_REPO` | `owner/name`; empty means local signed builds only | none |
| `LANDING_SLUG` | Page `bobuk.io/apps/<slug>/` and the site feed; empty skips the site deploy | none |
| `RELEASE_SITE_DEPLOY` | The command that publishes the site after a release (environment or `release.env`); empty turns it off | `cm deploy landing` |
| `SPARKLE_ACCOUNT`, `SPARKLE_PUBLIC_KEY` | Keychain account and public EdDSA key; empty means no Sparkle | none |
| `APP_IDENTITY`, `NOTARY_PROFILE` | Signing identity and notarytool profile (environment or `release.env`) | see Defaults |
| `HOMEBREW_CASK` | Cask name in `bobuk-io/homebrew-tap`; needs `Scripts/homebrew_cask.rb` | none |
| `TEST_ARGS` | Extra `swift test` arguments | none |
| `EXTRA_TESTS` | Other suites after `swift test`, run with `bash -c` | none |
| `VERSION_SWIFT_FILE`, `VERSION_SWIFT_PREFIX` | A source file that repeats the version after the prefix | none |
| `BUNDLE_CHECK` | App-specific check of the built bundle (`.swift`, `.py` or an executable), given the app path | none |

## What every app provides

- `version.env` with `MARKETING_VERSION=X.Y.Z` and `BUILD_NUMBER=N`.
- `docs/releases/v<version>.md` for every published release.
- `Scripts/homebrew_cask.rb` with `@VERSION@` and `@SHA256@` when `HOMEBREW_CASK` is set.
- `Assets/AppIcon.png` (1024×1024), or its own renderer in `PACKAGE_ICON`.
- Optional `Scripts/Info.extra.plist` (more Info.plist entries; `@BUNDLE_ID@` is replaced) and
  `Scripts/App.entitlements`.

## Packaging

`Scripts/package_app.sh [debug|release]` is a kit entry point that runs `package.sh`. It honours
`ARCHES` (space separated), `APP_OUTPUT_DIR` (default `build/`), `SIGNING_MODE=adhoc|developer-id`
and `APP_IDENTITY`, writes `$APP_OUTPUT_DIR/$APP_NAME.app`, builds each architecture with
`--build-system native`, strips debug maps (`strip -S`) in release builds, embeds SwiftPM
frameworks (Sparkle) and resource bundles, and signs inside out with the Hardened Runtime and a
secure timestamp for Developer ID. Release builds of apps with `SPARKLE_PUBLIC_KEY` and
`LANDING_SLUG` get `SUFeedURL` (`https://bobuk.io/apps/<slug>/appcast.xml`) and `SUPublicEDKey`.

| release.env key | Meaning | Default |
| --- | --- | --- |
| `PACKAGE_ARCHES` | Architectures when `ARCHES` is unset | this Mac's |
| `PACKAGE_MENU_BAR` | `1` sets `LSUIElement` (menu-bar app without a Dock icon) | `1` |
| `PACKAGE_CATEGORY` | `LSApplicationCategoryType` | `public.app-category.utilities` |
| `PACKAGE_HELPERS` | More executables: `product:folder[:codesign-identifier]`, space separated; folder under `Contents` | none |
| `PACKAGE_RESOURCES` | Files copied into `Contents/Resources`; empty for none | `LICENSE THIRD_PARTY_NOTICES.md` |
| `PACKAGE_ICON` | Own icon renderer: a `.swift` script gets the output folder, another executable the output file | `Scripts/release/icon.sh Assets/AppIcon.png` |
| `PACKAGE_REFUSE_RUNNING` | `1` refuses to replace a running build | `0` |
| `PACKAGE_SPARKLE_IN_DEBUG` | `1` also gives debug builds the update feed | `0` |
| `MACOS_MIN_VERSION` | `LSMinimumSystemVersion` | `14.0` |

## Rules

- Never modify a ZIP after the appcast signed it. Never edit a published `appcast.xml`.
- The Sparkle private key stays in the login Keychain; the kit only reads the public key.
- `check_privacy.swift` refuses home, build and temporary paths and key files in the bundle.
- The kit has no hosted CI. Run tests and releases locally.
