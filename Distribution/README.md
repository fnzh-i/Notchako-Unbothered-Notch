# Notchako editions and local release procedure

Existing Mac App Store identity, sandbox entitlements and upload workflow remain authoritative in `Support/AppStore/README.md` and `scripts/appstore.sh`. Never submit any edition without release authorization.

| Entry point | Graph / identity | Output |
| --- | --- | --- |
| `swift build` / `scripts/bundle.sh` | Historical non-store build, unchanged identity and behavior | Existing development output |
| `NOTCHAKO_EDITION=appstore swift build` | `APPSTORE` + `APP_STORE`; no NotchWho target or dependency, no extension code | SwiftPM executable |
| `scripts/appstore.sh` | Forces the App Store graph, retaining original signing, sandbox and upload options | Existing `build/AppStore` app/package |
| `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build` | App Store variant that talks to companion apps (`EXTENSION_HOST`); no audio tap of its own | SwiftPM executable |
| `scripts/appstore-companions.sh` | That variant, sandboxed and ad-hoc signed for local validation; never uploads | `build/AppStore-Companions/Notchako.app` |
| `NOTCHAKO_EDITION=direct swift build` | `DIRECT_DISTRIBUTION` + `EXTENSION_HOST` + `NOTCHWHO_EXTENSION`; talks to companion apps | SwiftPM executable |
| `scripts/direct.sh` | Direct bundle, ad-hoc Hardened Runtime signature by default | Canonical `build/Direct/Notchako-Direct.zip`; convenience `.app` copy |

The two extension hosts (Direct and the App Store variant with companions) compile the shared SDK, NotchakoExtensionKit, from the sibling checkout `../Notchako-Extensions/Packages/NotchakoExtensionKit`, from `NOTCHAKO_EXTENSIONKIT_PATH`, or from one pinned commit given by `NOTCHAKO_EXTENSIONKIT_URL` together with `NOTCHAKO_EXTENSIONKIT_REVISION`. The legacy and App Store graphs never depend on it. Live audio bars, browser now playing and NotchWho come from companion apps that the user installs separately; the extension hosts contain no audio tap, no MediaRemote adapter and no face recognition. `Notchako-Extensions/Documentation/architecture.md` describes how the two sides find and trust each other.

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

`scripts/appstore.sh` and `scripts/bundle.sh` do not read it; they keep their existing output folders.

## Direct local packaging and signing

```sh
# Universal by default; --native reduces compilation for local testing.
scripts/direct.sh --native

# Requires an installed certificate. This signs locally, with no submission.
DIRECT_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' scripts/direct.sh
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
| `NOTCHAKO_EXTENSIONKIT_PATH`, `NOTCHAKO_EXTENSIONKIT_URL`, `NOTCHAKO_EXTENSIONKIT_REVISION` | Where the SDK comes from. Without a URL, the script stops before building when there is no `Package.swift` at the SDK path. |

**App group.** Companions and Notchako meet through a socket in the shared App Group container `<Team ID>.dev.fnsh.notchako`. With `DIRECT_SIGN_IDENTITY` the script copies `Configuration/Direct.entitlements` into its temporary folder and adds `com.apple.security.application-groups` with exactly that group to the copy; the file in the repository never changes. Ad-hoc builds get no app group, so a release ad-hoc build cannot reach any companion (it has no Team ID to trust them by). The verifier requires the group on a team-signed Direct build and refuses any other group.

The Direct script assembles and signs in a temporary directory outside synced folders, creates the canonical ZIP from that verified stage, then verifies a fresh extraction of the ZIP stored in `build/Direct`. The `.app` copied into the checkout is only a convenience copy. This checkout's file provider can attach `com.apple.FinderInfo` and `com.apple.fileprovider.fpfs#P` to app/framework directories after a successful check, causing later signature verification to fail with “resource fork, Finder information, or similar detritus not allowed.” The inspector must keep rejecting that copy. ZIP contents remain stable when attributes are added to the ZIP file itself. Extract the canonical archive directly into `/Applications` or another nonsynced location, then inspect that extraction before using it. Do not re-archive the convenience app or weaken signature checks.

The bundle holds the executable, the Direct `Info.plist`, the app icon and the privacy manifest. It has no MediaRemote helper and no nested code. The script signs the app with Hardened Runtime and only the camera (the Mirror) and Apple Events (Apple Music and Spotify) entitlements, plus the app group described above when team-signed; a Developer ID signature also gets a secure timestamp. It does not add library-validation exceptions, store secrets, change the App Store entitlements, submit for notarization, or publish a build.

The Direct plist has independent version/build fields. Update them explicitly when preparing a Direct release; App Store upload build increments must not silently alter the Direct version. Use the same selected Direct plist when linking and packaging.

In the release configuration `scripts/direct.sh` runs `strip -x` on the executable before signing. This removes local symbols only, and the global symbols stay for crash logs.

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

`scripts/appstore-companions.sh [--native]` builds `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1` in the release configuration (universal unless `--native`), with `Configuration/AppStore-Companions-Info.plist` (bundle identifier `dev.fnsh.notchako`). It assembles the app outside synced folders, signs it ad-hoc with Hardened Runtime and `Configuration/AppStore-Companions.entitlements` (sandbox on, no audio input), runs `verify-distribution.sh appstore-companions`, and copies the app to `build/AppStore-Companions/Notchako.app`. It stops before building when the SDK is missing, like `scripts/direct.sh`.

It never uploads anything and has no upload option. The ad-hoc signature carries no app group, so this build cannot reach release companions; it is for local checks only. Submitting this variant needs a Team ID, the app group entitlement and App Review accepting the companion integration first; until then the App Store release path stays `scripts/appstore.sh`, which is unchanged.

## Verifier: `scripts/verify-distribution.sh`

```sh
scripts/verify-distribution.sh appstore|appstore-companions|direct /path/to/App.app
```

A read-only inspection of an app that is already built: it never signs, uploads or launches it. It reads every Mach-O file in the bundle (`otool -L` per architecture, `nm`, `strings -a`) and checks:

- every edition: the bundle identifier (`dev.fnsh.notchako` for both App Store variants, `dev.fnsh.notchako.direct` for Direct), `codesign --verify --deep --strict`, and the embedded `__info_plist` identity in every architecture;
- `appstore`: sandbox on; no NotchWho, model or MediaRemote files; no NotchWho, model or MediaRemote adapter symbols or strings; no SDK or extension host symbols (`NotchakoExtensionKit`, `NotchakoExtensionRuntime`, `NotchWhoContract`, `BrowserLiveAudioContract`, `ExtensionHost`, `ExtensionActivity`);
- `appstore-companions`: sandbox on; no audio input entitlement and no `NSAudioCaptureUsageDescription` in the bundle or embedded plists; the same resource, symbol and string checks as `appstore` except the SDK ones; no Vision, Core ML or LocalAuthentication linkage; no system audio tap reference;
- `direct`: Hardened Runtime; no `get-task-allow`; no audio input entitlement and no `NSAudioCaptureUsageDescription`; no MediaRemote files or adapter symbols; no model files; no Vision, Core ML, LocalAuthentication or CryptoKit linkage; no system audio tap reference;
- both extension hosts: at most one app group, matching `<10 characters>.dev.fnsh.notchako`; with a team signature it must be that team's group, and a team-signed Direct build must have it.

`scripts/direct.sh` and `scripts/appstore-companions.sh` run it themselves. `python3 Distribution/test_scripts.py` checks the scripts' options, refusals and invariants without building anything.

## NotchWho

NotchWho is no longer part of any Notchako edition. It is its own companion app in `Notchako-Extensions/Extensions/NotchWho`, with its own bundle identifier, camera permission, models, enrollment, Keychain items and release. Its README describes where models are installed and how it is built, installed and removed. The Direct edition only shows NotchWho's mascot and status and sends it commands after a click; it holds no camera frames, models or face data, and needs no Keychain entry for NotchWho.

## Notarization: authorized release preparation only

After regression/security review and release authorization, use an existing Keychain-stored notarytool profile. Do not put credentials or certificates in the repository.

```sh
# Use a ZIP built with DIRECT_SIGN_IDENTITY set to Developer ID, never the ad-hoc or debug build.
xcrun notarytool submit build/Direct/Notchako-Direct.zip --keychain-profile NOTCHAKO_NOTARY --wait
# Continue only if the returned status is Accepted. Extract outside synced folders.
RELEASE_DIR="$(mktemp -d)"
ditto -x -k build/Direct/Notchako-Direct.zip "$RELEASE_DIR"
APP="$RELEASE_DIR/Notchako Direct.app"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --deep --strict "$APP"
spctl --assess --type execute --verbose=4 "$APP"
# Re-create the zip from this nonsynced, stapled app, preserving its ticket.
# Then verify a downloaded clean-Mac install.
ditto -c -k --keepParent "$APP" build/Direct/Notchako-Direct.zip
```

No notarization or Developer ID acceptance is established by local ad-hoc checks. Preserve and review the notary submission log, certificate team, app group, runtime flags, absence of debugging entitlements, and Gatekeeper results.

## App Store exclusion verification

```sh
NOTCHAKO_EDITION=appstore swift package dump-package
scripts/verify-distribution.sh appstore build/AppStore/Notchako.app
python3 Distribution/test_configuration.py
```

For the local validation artifact produced during this task, use `build/AppStore-Validation/Notchako-AppStore-Validation.zip`, extract it into a fresh nonsynced temporary directory with `ditto -x -k`, and run the same inspector against the extracted `Notchako.app`. The validation ZIP is ad-hoc signed and is not an App Store submission package. The existing release script remains unchanged except for selecting the App Store graph.

The graph must not declare NotchWho or the extension SDK. The built bundle inspection validates signature, sandbox, bundle identity, every architecture's embedded identity, absence of model/helper resources, absence of NotchWho/model/private-helper symbols and strings, and absence of extension code. Camera entitlement remains necessary for the pre-existing Mirror feature. Inspection is a local regression check and does not replace App Review.

## Updates

App Store updates remain managed by Apple. Direct currently uses manual replacement from the official website after checking release notes and signature. There is no automatic updater, appcast or update-signing key configured. Add Sparkle or an equivalent only after a separately reviewed signed-update workflow is available; no updater dependency is introduced here. Companion apps are updated on their own; Notchako never downloads, installs or updates them.

## Release gates

Every edition must pass existing regressions and hardware/manual camera tests. Before any facial authentication claim for NotchWho, validate recognition/liveness model licensing, weights, calibration, false acceptance/rejection and replay spoof resistance. No model is approved merely by adding the distribution plumbing. No macOS password storage, replay, authentication database changes, private login APIs or lock-screen overlays are permitted.
