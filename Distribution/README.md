# Notchako editions and local release procedure

Existing Mac App Store identity, sandbox entitlements and local packaging remain authoritative in `Support/AppStore/README.md` and `scripts/appstore.sh`. Public packaging has no upload path. Account-specific release and submission are owner-managed outside tracked source. Never submit any edition without release authorization.

| Entry point | Graph / identity | Output |
| --- | --- | --- |
| `swift build` / `scripts/bundle.sh` | Historical non-store build, unchanged identity and behavior | Existing development output |
| `NOTCHAKO_EDITION=appstore swift build` | `APPSTORE` + `APP_STORE`; no NotchWho target or dependency, no extension code | SwiftPM executable |
| `scripts/appstore.sh` | Forces the App Store graph, retaining original signing and sandbox; builds only, never uploads | Existing `build/AppStore` app/package |
| `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build` | App Store variant that talks to companion apps (`EXTENSION_HOST`); no audio tap of its own | SwiftPM executable |
| `scripts/appstore-companions.sh` | That variant, sandboxed, with its own privacy manifest; ad-hoc signed, or team signed with the app group; never uploads | `build/AppStore-Companions/Notchako.app` |
| `NOTCHAKO_EDITION=direct swift build` | `DIRECT_DISTRIBUTION` + `EXTENSION_HOST` + `NOTCHWHO_EXTENSION`; talks to companion apps | SwiftPM executable |
| `scripts/direct.sh` | Direct bundle, ad-hoc Hardened Runtime signature by default | Canonical `build/Direct/Notchako-Direct.zip`; convenience `.app` copy |

The two extension hosts (Direct and the App Store variant with companions) compile the shared SDK, NotchakoExtensionKit, from the canonical public repository at the exact compatible release revision `c4f044518268cef392fada0f763744e52a8ef535`, pinned in `Package.swift`. Local ad-hoc development may explicitly choose `NOTCHAKO_EXTENSIONKIT_PATH` (for example `../Notchako-Extensions/Packages/NotchakoExtensionKit`) or the canonical `NOTCHAKO_EXTENSIONKIT_URL` together with a full `NOTCHAKO_EXTENSIONKIT_REVISION`, never both. Overrides must compile and pass the host edition tests before being considered compatible; signed packaging accepts only the reviewed default revision (or the same explicit pin). `Package.resolved` is generated independently for the selected edition graph, so the committed full revision is authoritative. The legacy and App Store graphs never depend on it. Live audio bars come from the Browser Live Audio companion in both extension hosts; now playing from that companion (every app, through MediaRemote) and NotchWho are used by Direct only, and the App Store variant with companions keeps the shipped App Store now playing (Apple Music and Spotify through Apple Events). Companion apps are installed by the user separately; the extension hosts contain no audio tap, no MediaRemote adapter and no face recognition. `Notchako-Extensions/Documentation/architecture.md` describes how the two sides find and trust each other.

Direct identity is `dev.fnsh.notchako.direct`. Its camera purpose message is separate from the App Store message. Both the linked `__info_plist` section and bundle plist use the Direct configuration. Distinct identities separate preferences and login items. Only explicitly exported and validated nonsensitive preferences are candidates for import between editions; security consent, extension on/off choices, login items, and security-scoped file bookmarks must remain excluded. Companion apps keep their own preferences and data, which Notchako never reads.

## Xcode

Open `Notchako.xcodeproj` and select `Notchako-AppStore`, `Notchako-AppStore-Companions` or `Notchako-Direct`. The checked-in schemes invoke the same SwiftPM graph through `scripts/xcode-build.sh`, using `Configuration/AppStore.xcconfig`, `Configuration/AppStore-Companions.xcconfig` or `Configuration/Direct.xcconfig`. Debug and Release configurations work; the output is an executable under `build/Xcode/<edition>`. These are compilation wrappers, not duplicate native app targets. Run/debug, tests, archives, signing and packaging remain explicit commands:

```sh
xcodebuild -project Notchako.xcodeproj -scheme Notchako-AppStore -configuration Release-AppStore build
xcodebuild -project Notchako.xcodeproj -scheme Notchako-AppStore-Companions -configuration Release-AppStore-Companions build
xcodebuild -project Notchako.xcodeproj -scheme Notchako-Direct -configuration Release-Direct build
NOTCHAKO_EDITION=appstore swift test --scratch-path build/Test-AppStore
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift test --scratch-path build/Test-AppStore-Companions
NOTCHAKO_EDITION=direct swift test --scratch-path build/Test-Direct
scripts/appstore.sh
scripts/appstore-companions.sh
scripts/direct.sh
```

`scripts/xcode-build.sh <edition> <configuration>` is what the schemes call, and it can be run by hand:

- `<edition>` is `appstore`, `appstore-companions` or `direct`. `appstore-companions` builds the `appstore` edition with `NOTCHAKO_APPSTORE_COMPANIONS=1`; the other two always build with that switch empty, so a value inherited from the shell cannot leak in.
- `<configuration>` starting with `Debug` builds the debug configuration, starting with `Release` the release configuration.
- Anything else exits with status 2. It builds only the `Notchako` product, with the scratch path `build/Xcode/<edition>`.

`NOTCHAKO_EDITION` must be `legacy`, `appstore`, or `direct`. Unknown values fail manifest loading. `NOTCHAKO_APPSTORE_COMPANIONS` must be `1` or unset (empty and `0` mean unset), and `1` is accepted only together with `NOTCHAKO_EDITION=appstore`. The existing App Store script overrides any inherited Direct environment. Compiler flags are outputs of edition selection, not the edition-selection interface. In particular, passing only `-DAPP_STORE` to the historical graph is unsupported; use `NOTCHAKO_EDITION=appstore`, which supplies both spellings. Do not pass contradictory manual `-D` flags. Separate scratch directories avoid edition artifact contamination.

## Output folder: `NOTCHAKO_BUILD_ROOT`

`scripts/direct.sh`, `scripts/appstore-companions.sh` and `scripts/xcode-build.sh` write everything under `NOTCHAKO_BUILD_ROOT` when it is set, and under `build/` in this repository otherwise. Paths in this document that start with `build/` move with it:

| Script | Output under the build root |
| --- | --- |
| `scripts/direct.sh` | `Direct/Notchako-Direct.zip`, `Direct/Notchako Direct.app`; SwiftPM scratch in `Direct/swiftpm` |
| `scripts/direct.sh --debug` | `Direct-Debug/Notchako-Direct-Debug.zip`, `Direct-Debug/Notchako Direct.app`; same SwiftPM scratch folder |
| `scripts/appstore-companions.sh` | `AppStore-Companions/Notchako.app`; SwiftPM scratch in `AppStore-Companions/swiftpm` |
| `scripts/xcode-build.sh` | SwiftPM scratch and executable in `Xcode/<edition>` |

`scripts/appstore.sh` also reads the override and otherwise uses `build/AppStore`. Signed Store packaging uses a fresh private scratch and verifies the decoded provisioning profile and packaged app. `scripts/bundle.sh` retains its existing output folder.

## Direct local packaging and signing

```sh
# Universal by default; --native reduces compilation for local testing.
scripts/direct.sh --native

# Requires an installed certificate. This signs locally, with no submission.
DIRECT_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' scripts/direct.sh --native
# Verify the canonical archive after extracting outside synced folders.
VERIFY_DIR="$(mktemp -d)"
ditto -x -k build/Direct/Notchako-Direct.zip "$VERIFY_DIR"
scripts/verify-distribution.sh direct "$VERIFY_DIR/Notchako Direct.app"
```

Options and settings of `scripts/direct.sh`:

| Setting | Effect |
| --- | --- |
| `--native` | Builds for this Mac only instead of `arm64` + `x86_64`. |
| `--debug` | Builds the debug configuration into `Direct-Debug` (see below). |
| `DIRECT_SIGN_IDENTITY` | Signs with that identity instead of ad-hoc. It must start with `Developer ID Application:`; anything else exits with status 2. |
| `TEAM_ID` | The 10-character Team ID (capital letters and digits) for the app group. Only used with `DIRECT_SIGN_IDENTITY`. When unset, it is read from the brackets at the end of the identity, for example `(TEAMID)`. A value that is not 10 capital letters or digits, or that differs from those brackets, exits with status 2. |
| `NOTCHAKO_BUILD_ROOT` | Moves all output, see above. |
| `NOTCHAKO_EXTENSIONKIT_PATH`, `NOTCHAKO_EXTENSIONKIT_URL`, `NOTCHAKO_EXTENSIONKIT_REVISION` | Defaults to the reviewed pinned SDK. Explicit local paths require a compatible `Package.swift`; explicit remote overrides require the canonical URL and full commit SHA. Only ad-hoc development may use a different revision or local path. |

**App group.** Companions and Notchako meet through a socket in the shared App Group container `<Team ID>.dev.fnsh.notchako`. With `DIRECT_SIGN_IDENTITY` the script copies `Configuration/Direct.entitlements` into its temporary folder and adds `com.apple.security.application-groups` with exactly that group to the copy; the file in the repository never changes. Ad-hoc builds get no app group, so a release ad-hoc build cannot reach any companion (it has no Team ID to trust them by). The verifier requires the group on a team-signed Direct build and refuses any other group.

The Direct script assembles and signs in a temporary directory outside synced folders, creates the canonical ZIP from that verified stage, then verifies a fresh extraction of the ZIP stored in `build/Direct`. The `.app` copied into the checkout is only a convenience copy. This checkout's file provider can attach `com.apple.FinderInfo` and `com.apple.fileprovider.fpfs#P` to app/framework directories after a successful check, causing later signature verification to fail with “resource fork, Finder information, or similar detritus not allowed.” The inspector must keep rejecting that copy. ZIP contents remain stable when attributes are added to the ZIP file itself. Extract the canonical archive directly into `/Applications` or another nonsynced location, then inspect that extraction before using it. Do not re-archive the convenience app or weaken signature checks.

The bundle holds the executable, the Direct `Info.plist`, the app icon and the privacy manifest. It has no MediaRemote helper and no nested code. The script signs the app with Hardened Runtime and only the camera (the Mirror) and Apple Events (Apple Music and Spotify) entitlements, plus the app group described above when team-signed; a Developer ID signature also gets a secure timestamp. It does not add library-validation exceptions, store secrets, change the App Store entitlements, submit for notarization, or publish a build.

The Direct plist has independent version/build fields. Update them explicitly when preparing a Direct release; App Store upload build increments must not silently alter the Direct version. Use the same selected Direct plist when linking and packaging.

In the release configuration `scripts/direct.sh` runs `strip -x` on the executable before signing. This removes local symbols only, and the global symbols stay for crash logs.

The Direct bundle carries the shipped App Store privacy manifest (`Support/AppStore/PrivacyInfo.xcprivacy`). Direct is not distributed through the App Store, so Apple does not review that file for it.

Every edition records the same SDK version in the executable; see [SDK version in the executable](#sdk-version-in-the-executable).

### Debug builds (`--debug`)

```sh
scripts/direct.sh --native --debug
```

A debug build is for trying Notchako with debug builds of companion apps on your own Mac, without a certificate. Debug builds of both sides accept unsigned peers that run as the same user. Without a Team ID they meet in a private folder (`~/Library/Caches/dev.fnsh.notchako.extensions-dev/ipc`, or `NOTCHAKO_EXTENSION_IPC_DIR` when set) instead of the App Group container. Release builds contain none of this.

- The script refuses `--debug` together with `DIRECT_SIGN_IDENTITY` (status 2): a debug build is only ever signed ad-hoc and gets no app group.
- It is not stripped, and its ZIP and app are named `Notchako-Direct-Debug.zip` and `Direct-Debug/Notchako Direct.app` so they cannot be mistaken for the release build.
- It still passes the same `verify-distribution.sh direct` checks as a release build.
- Never distribute, notarize or hand on a debug build, and do not use it to judge release behavior: it trusts companions a release build would refuse.

`Notchako-Extensions/Documentation/development.md` has the steps for the companion side.

## App Store variant with companions

```sh
scripts/appstore-companions.sh --native
scripts/verify-distribution.sh appstore-companions build/AppStore-Companions/Notchako.app
```

`scripts/appstore-companions.sh [--native]` builds `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1` in the release configuration (universal unless `--native`), with `Configuration/AppStore-Companions-Info.plist` (bundle identifier `dev.fnsh.notchako`). It assembles the app outside synced folders, runs `strip -x` on the executable (local symbols only, as `scripts/direct.sh` does), copies the variant's own privacy manifest, signs the app with Hardened Runtime and `Configuration/AppStore-Companions.entitlements` (sandbox on, no audio input), runs `verify-distribution.sh appstore-companions`, and copies the app to `build/AppStore-Companions/Notchako.app`. An explicit local SDK path without `Package.swift` is refused before building, like `scripts/direct.sh`; otherwise the reviewed pinned default is resolved automatically.

It never uploads anything and has no upload option. It embeds no provisioning profile, makes no installer package and asks for no secure timestamp. Submitting this variant needs App Review to accept the companion integration first; until then the existing standalone App Store package continues to be built by `scripts/appstore.sh`; upload is owner-managed.

Options and settings of `scripts/appstore-companions.sh`:

| Setting | Effect |
| --- | --- |
| `--native` | Builds for this Mac only instead of `arm64` + `x86_64`. |
| `APPSTORE_COMPANIONS_SIGN_IDENTITY` | Signs with that certificate instead of ad-hoc. It must start with `Apple Distribution:`, `3rd Party Mac Developer Application:` or `Apple Development:`; anything else exits with status 2. |
| `TEAM_ID` | The 10-character Team ID (capital letters and digits) for the app group. Only used with `APPSTORE_COMPANIONS_SIGN_IDENTITY`. When unset, it is read from the brackets at the end of an `Apple Distribution:` or `3rd Party Mac Developer Application:` identity. An `Apple Development:` identity has a personal ID in its brackets, so it needs `TEAM_ID`. A value that is not 10 capital letters or digits, or that differs from the brackets of a distribution identity, exits with status 2. |
| `NOTCHAKO_BUILD_ROOT` | Moves all output, see above. |
| `NOTCHAKO_EXTENSIONKIT_PATH`, `NOTCHAKO_EXTENSIONKIT_URL`, `NOTCHAKO_EXTENSIONKIT_REVISION` | Where the SDK comes from, as for `scripts/direct.sh`. |

```sh
# Ad-hoc, no app group: local checks only.
scripts/appstore-companions.sh --native
# Team signed with the app group. Needs an installed certificate; signs locally, submits nothing.
APPSTORE_COMPANIONS_SIGN_IDENTITY='Apple Distribution: Your Name (ABCDE12345)' scripts/appstore-companions.sh
TEAM_ID=ABCDE12345 APPSTORE_COMPANIONS_SIGN_IDENTITY='Apple Development: Your Name (PERSONALID)' scripts/appstore-companions.sh --native
```

**App group.** With `APPSTORE_COMPANIONS_SIGN_IDENTITY` the script copies `Configuration/AppStore-Companions.entitlements` into its temporary folder and adds `com.apple.security.application-groups` with exactly `<TEAM_ID>.dev.fnsh.notchako` to the copy; the file in the repository never changes. After signing it reads the Team ID from the signature and stops (status 1) when the certificate belongs to another team, so the group always matches the team that signed. Ad-hoc builds get no app group and the script says so: such a build cannot reach release companions and is for local checks only.

**Privacy manifest.** This variant links the extension SDK, whose uses of Apple's required-reason APIs (the companion socket checks in the app group container) the shipped manifest does not describe, so it carries `Support/AppStore-Companions/PrivacyInfo.xcprivacy` instead of the shipped `Support/AppStore/PrivacyInfo.xcprivacy`. The shipped manifest and everything else in `Support/AppStore/` stay as they are. See [Privacy manifests](#privacy-manifests).

## Privacy manifests

| Edition | Manifest in the bundle | Declares |
| --- | --- | --- |
| App Store as shipped (`scripts/appstore.sh`) | `Support/AppStore/PrivacyInfo.xcprivacy` | no tracking, no collected data; UserDefaults `CA92.1`; file timestamps `C617.1` |
| App Store with companions (`scripts/appstore-companions.sh`) | `Support/AppStore-Companions/PrivacyInfo.xcprivacy` | the same categories and reasons as the shipped manifest; `C617.1` also covers the checks of the companion socket in the app group container. The comment at the top of the file lists each use |
| Direct (`scripts/direct.sh`) | `Support/AppStore/PrivacyInfo.xcprivacy` | not reviewed by Apple outside the App Store |

`scripts/verify-distribution.sh` checks the App Store manifests against the executable, see below. Which reason fits each use is decided by reading the code, not by the verifier; open questions are listed in `Notchako-Extensions/Documentation/app-store-and-ipc-feasibility.md`.

## SDK version in the executable

Swift Package Manager passes the SDK to the linker as `--sysroot`. With that spelling the linker does not read the SDK's version and writes the deployment target instead, so `vtool -show-build` reports `minos 15.0` and `sdk 15.0` for every edition, including the commit before this work, although the SDK in use is newer.

All scripts keep it that way on purpose. The SDK version an app records decides which newer system behaviours macOS applies to it, so recording a newer SDK can change how the app looks and behaves. Passing the SDK once more as `-isysroot` to the link step would record the real version without changing the minimum macOS version:

```sh
SDK="$(xcrun --sdk macosx --show-sdk-path)"
swift build … -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$SDK"
```

Make that change in every script at once (`appstore.sh`, `direct.sh`, `appstore-companions.sh`), and only after comparing the app side by side with the current build.

## Verifier: `scripts/verify-distribution.sh`

```sh
scripts/verify-distribution.sh appstore|appstore-companions|direct /path/to/App.app
```

A read-only inspection of an app that is already built: it never signs, uploads or launches it. It reads every Mach-O file in the bundle (`otool -L` per architecture, `nm`, `strings -a`) and checks:

- every edition: the bundle identifier (`dev.fnsh.notchako` for both App Store variants, `dev.fnsh.notchako.direct` for Direct), `codesign --verify --deep --strict`, and the embedded `__info_plist` identity in every architecture;
- `appstore`: sandbox on; no NotchWho, model or MediaRemote files; no NotchWho, model or MediaRemote adapter symbols or strings; no SDK or extension host symbols (`NotchakoExtensionKit`, `NotchakoExtensionRuntime`, `NotchWhoContract`, `BrowserLiveAudioContract`, `ExtensionHost`, `ExtensionActivity`);
- `appstore` and `appstore-companions`: a privacy manifest in `Contents/Resources`, which declares every required-reason category the executables' imported symbols and selector names show: system boot time (`mach_absolute_time`, `systemUptime`), file timestamps (`stat`, `lstat`, `fstat`, `getattrlist` and the Foundation date keys), disk space (`statfs`, `statvfs`, the free-size keys) and UserDefaults. The reasons themselves are reviewed by hand;
- `appstore-companions`: the privacy manifest is exactly `Support/AppStore-Companions/PrivacyInfo.xcprivacy`; sandbox on; no audio input entitlement and no `NSAudioCaptureUsageDescription` in the bundle or embedded plists; the same resource, symbol and string checks as `appstore` except the SDK ones; no Vision, Core ML or LocalAuthentication linkage; no system audio tap reference; no `CompanionNowPlaying` (now playing from Browser Live Audio comes from MediaRemote, so only Direct uses it);
- `direct`: Hardened Runtime; no `get-task-allow`; no audio input entitlement and no `NSAudioCaptureUsageDescription`; no MediaRemote files or adapter symbols; no model files; no Vision, Core ML or LocalAuthentication linkage (CryptoKit is allowed: the SDK hashes companion bundle files with SHA-256 to notice when one changes); no system audio tap reference;
- both extension hosts: at most one app group, matching `<10 characters>.dev.fnsh.notchako`; with a team signature it must be that team's group, and a team-signed build of either host must have it.

All three distribution packaging scripts run it themselves. `python3 Distribution/test_scripts.py` checks the scripts' options, refusals and invariants without building Notchako. It also checks explicit edition selection, build-only public packaging, unchanged shipped entitlements and privacy manifest, and it runs the verifier on a tiny stand-in app that it compiles and signs ad-hoc in a temporary folder: with the variant's manifest it passes, and it is refused with the shipped manifest, with a wrong app group, and with an undeclared required-reason API.

## NotchWho

NotchWho is no longer part of any Notchako edition. It is its own companion app in `Notchako-Extensions/Extensions/NotchWho`, with its own bundle identifier, camera permission, models, enrollment, Keychain items and release. Its README describes where models are installed and how it is built, installed and removed. The Direct edition only shows NotchWho's mascot and status and sends it commands after a click; it holds no camera frames, models or face data, and needs no Keychain entry for NotchWho.

## Notarization: authorized release preparation only

After regression/security review and release authorization, use an existing Keychain-stored notarytool profile. Do not put credentials or certificates in the repository.

```sh
# Use a ZIP built with DIRECT_SIGN_IDENTITY set to Developer ID, never the ad-hoc or debug build.
xcrun notarytool submit build/Direct-Release/Notchako-Direct.zip --keychain-profile NOTCHAKO_NOTARY --wait
# Continue only if the returned status is Accepted. Extract outside synced folders.
RELEASE_DIR="$(mktemp -d)"
ditto -x -k build/Direct-Release/Notchako-Direct.zip "$RELEASE_DIR"
APP="$RELEASE_DIR/Notchako Direct.app"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --deep --strict "$APP"
spctl --assess --type execute --verbose=4 "$APP"
# Re-create the zip from this nonsynced, stapled app, preserving its ticket.
# Then verify a downloaded clean-Mac install.
ditto -c -k --keepParent "$APP" build/Direct-Release/Notchako-Direct.zip
```

No notarization or Developer ID acceptance is established by local ad-hoc checks. Preserve and review the notary submission log, certificate team, app group, runtime flags, absence of debugging entitlements, and Gatekeeper results.

## App Store exclusion verification

```sh
NOTCHAKO_EDITION=appstore swift package dump-package
scripts/verify-distribution.sh appstore build/AppStore/Notchako.app
python3 Distribution/test_configuration.py
```

For the local validation artifact produced during this task, use `build/AppStore-Validation/Notchako-AppStore-Validation.zip`, extract it into a fresh nonsynced temporary directory with `ditto -x -k`, and run the same inspector against the extracted `Notchako.app`. The validation ZIP is ad-hoc signed and is not an App Store submission package. The public Store builder explicitly selects the standalone graph and verifies the bundle; upload is owner-managed.

The graph must not declare NotchWho or the extension SDK. The built bundle inspection validates signature, sandbox, bundle identity, every architecture's embedded identity, absence of model/helper resources, absence of NotchWho/model/private-helper symbols and strings, and absence of extension code. Camera entitlement remains necessary for the pre-existing Mirror feature. Inspection is a local regression check and does not replace App Review.

## Updates

App Store updates remain managed by Apple. Signed Direct releases can opt into the pinned, independently verified Sparkle updater and signed appcast described in [Direct updater](Direct-Updater.md). Unconfigured builds retain manual replacement; automatic checks are opt-in and installation requires the user’s choice. Companion apps remain independently distributed and updated.

## Release gates

Every edition must pass existing regressions and hardware/manual camera tests. Before any facial authentication claim for NotchWho, validate recognition/liveness model licensing, weights, calibration, false acceptance/rejection and replay spoof resistance. No model is approved merely by adding the distribution plumbing. No macOS password storage, replay, authentication database changes, private login APIs or lock-screen overlays are permitted.


### Compiled edition verification

New packages embed edition and build-configuration markers in every executable slice. The verifier requires those markers, the exact reviewed manifest/entitlement policy, matching embedded and bundled metadata, successful inspection tools and the expected signature. Existing artifacts pre-dating the markers must be rebuilt for this verifier. Default verifies a local release-configuration artifact (including ad-hoc). For local Direct debug pass `--debug`; for universal distribution pass `--release TEAM` with the intended team identifier. The Store companion candidate is local-validation only. This gate is not notarization or App Review.


### Transactional package gates

Store and Direct packaging use private staging, output locks, and verified candidate copies before replacing canonical files. Store distribution signing requires all four explicit signing inputs, an authorized profile matching the team, app identifier, expiry and signing certificate, a signed installer and verified expanded app. Local ad-hoc output cannot replace an earlier signed package. For signed extension-host packaging the SDK is fixed to the reviewed canonical revision; local ad-hoc development overrides remain available. A failed scanner or lock acquisition never counts as a verified package.

Universal, pinned Developer ID Direct builds use `Direct-Release/` with fresh scratch; ad-hoc and signed native test builds remain in `Direct/`, and debug in `Direct-Debug/`. Local tests cannot replace the universal release archive. Output archives/packages are individually verified before publication; the convenience app is not the distribution artifact.
