# Notchako editions and local release procedure

Existing Mac App Store identity, sandbox entitlements and upload workflow remain authoritative in `Support/AppStore/README.md` and `scripts/appstore.sh`. Never submit either edition without release authorization.

| Entry point | Graph / identity | Output |
| --- | --- | --- |
| `swift build` / `scripts/bundle.sh` | Historical non-store build, unchanged identity and behavior | Existing development output |
| `NOTCHAKO_EDITION=appstore swift build` | `APPSTORE` + `APP_STORE`; no NotchWho target or dependency | SwiftPM executable |
| `scripts/appstore.sh` | Forces the App Store graph, retaining original signing, sandbox and upload options | Existing `build/AppStore` app/package |
| `NOTCHAKO_EDITION=direct swift build` | `DIRECT_DISTRIBUTION`; adds NotchWho target and tests | SwiftPM executable |
| `scripts/direct.sh` | Direct bundle, ad-hoc Hardened Runtime signature by default | Canonical `build/Direct/Notchako-Direct.zip`; convenience `.app` copy |

Direct identity is `dev.fnsh.notchako.direct`. Its camera purpose message is separate from the App Store message. Both the linked `__info_plist` section and bundle plist use the Direct configuration. Distinct identities separate preferences and login items. Direct biometrics must never migrate automatically between editions. Only explicitly exported and validated nonsensitive preferences are candidates for import; security consent, enablement, templates, login items, and security-scoped file bookmarks must remain excluded.

## Xcode

Open `Notchako.xcodeproj` and select `Notchako-AppStore` or `Notchako-Direct`. The checked-in schemes invoke the same SwiftPM graph using `Configuration/AppStore.xcconfig` or `Configuration/Direct.xcconfig`. Debug/Release configurations work; the output is an executable under `build/Xcode/<edition>`. These are compilation wrappers, not duplicate native app targets. Run/debug, tests, archives, signing and packaging remain explicit commands:

```sh
xcodebuild -project Notchako.xcodeproj -scheme Notchako-AppStore -configuration Release-AppStore build
xcodebuild -project Notchako.xcodeproj -scheme Notchako-Direct -configuration Release-Direct build
NOTCHAKO_EDITION=appstore swift test --scratch-path build/Test-AppStore
NOTCHAKO_EDITION=direct swift test --scratch-path build/Test-Direct
scripts/appstore.sh
scripts/direct.sh
```

`NOTCHAKO_EDITION` must be `legacy`, `appstore`, or `direct`. Unknown values fail manifest loading. The existing App Store script overrides any inherited Direct environment. Compiler flags are outputs of edition selection, not the edition-selection interface. In particular, passing only `-DAPP_STORE` to the historical graph is unsupported; use `NOTCHAKO_EDITION=appstore`, which supplies both spellings. Do not pass contradictory manual `-D` flags. Separate scratch directories avoid edition artifact contamination.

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

The Direct script assembles and signs in a temporary directory outside synced folders, creates the canonical ZIP from that verified stage, then verifies a fresh extraction of the ZIP stored in `build/Direct`. The `.app` copied into the checkout is only a convenience copy. This checkout's file provider can attach `com.apple.FinderInfo` and `com.apple.fileprovider.fpfs#P` to app/framework directories after a successful check, causing later signature verification to fail with “resource fork, Finder information, or similar detritus not allowed.” The inspector must keep rejecting that copy. ZIP contents remain stable when attributes are added to the ZIP file itself. Extract the canonical archive directly into `/Applications` or another nonsynced location, then inspect that extraction before using it. Do not re-archive the convenience app or weaken signature checks. It preserves the existing MediaRemote music helper, signs nested code with the same identity, then signs the outer app with Hardened Runtime and only its camera, audio-input and Apple Events entitlements. It does not add library-validation exceptions, store secrets, change the App Store entitlements, submit for notarization, or publish a build. Actual helper operation under Developer ID/Hardened Runtime must be validated on a clean Mac before release. Existing private MediaRemote integration remains an inherited compatibility risk, independent of NotchWho.

The Direct plist has independent version/build fields. Update them explicitly when preparing a Direct release; App Store upload build increments must not silently alter the Direct version. Use the same selected Direct plist when linking and packaging.

`scripts/direct.sh` runs `strip -x` on the executable before signing. This removes local symbols only, and the global symbols stay for crash logs.

## NotchWho models (Direct only, drop-in)

No model ships with either edition, and the app never downloads one. With no model installed, NotchWho fails closed: Set Up and Test stay disabled and native authentication is used. The App Store edition has no NotchWho code and ignores this folder completely.

To enable recognition on a Direct build for evaluation:

1. Obtain an embedding model and a liveness (anti-spoofing) model whose licenses allow this use. Get legal sign-off first (see `docs/notchwho-model-selection.md`).
2. Convert them to Core ML (`.mlmodelc`, `.mlpackage` or `.mlmodel`).
3. Measure a calibration for exactly that pair on consented subjects who were not used for training or tuning. The calibration gives the match and liveness thresholds plus FAR/FRR at the chosen operating point.
4. Put the models and a `manifest.json` in `~/Library/Application Support/Notchako Direct/NotchWho/Models/`. Use the format, the checksum rules and `redistributionConfirmed: true` described in `docs/notchwho-model-format.md`.
5. Open NotchWho Settings. It re-reads the manifest and shows why a model is not ready, if it is not. Any change to a model or the calibration invalidates enrolled profiles, so set up again.

Do not bundle model files in the app or put them in the repository unless the license and release authorization explicitly allow it.

**Keychain under Developer ID.** The vault key prefers the Data Protection Keychain. That keychain needs a provisioning-profile-backed `keychain-access-groups` / application-identifier entitlement, which `Configuration/Direct.entitlements` does not have. Without it, the key falls back to the login keychain, whose ACL trusts the app's signature. Either path must be checked with a real save/load/delete round trip on a Developer ID-signed build. Ad-hoc rebuilds change the signature, so the login keychain may ask to allow access to an older key.

## Notarization: authorized release preparation only

After regression/security review and release authorization, use an existing Keychain-stored notarytool profile. Do not put credentials or certificates in the repository.

```sh
# Use a ZIP built with DIRECT_SIGN_IDENTITY set to Developer ID, never the ad-hoc build.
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

No notarization or Developer ID acceptance is established by local ad-hoc checks. Preserve and review the notary submission log, certificate team, runtime flags, absence of debugging entitlements, nested signatures, and Gatekeeper results.

## App Store exclusion verification

```sh
NOTCHAKO_EDITION=appstore swift package dump-package
scripts/verify-distribution.sh appstore build/AppStore/Notchako.app
python3 Distribution/test_configuration.py
```

For the local validation artifact produced during this task, use `build/AppStore-Validation/Notchako-AppStore-Validation.zip`, extract it into a fresh nonsynced temporary directory with `ditto -x -k`, and run the same inspector against the extracted `Notchako.app`. The validation ZIP is ad-hoc signed and is not an App Store submission package. The existing release script remains unchanged except for selecting the App Store graph.

The graph must not declare NotchWho. The built bundle inspection validates signature, sandbox, bundle identity, every architecture's embedded identity, absence of model/helper resources, and absence of NotchWho/model/private-helper symbols and strings. Camera entitlement remains necessary for the pre-existing Mirror feature. Inspection is a local regression check and does not replace App Review.

## Updates

App Store updates remain managed by Apple. Direct currently uses manual replacement from the official website after checking release notes and signature. There is no automatic updater, appcast or update-signing key configured. Add Sparkle or an equivalent only after a separately reviewed signed-update workflow is available; no updater dependency is introduced here.

## Release gates

Both editions must pass existing regressions and hardware/manual camera tests. Before any facial authentication claim, validate recognition/liveness model licensing, weights, calibration, false acceptance/rejection and replay spoof resistance. No model is approved merely by adding the distribution plumbing. No macOS password storage, replay, authentication database changes, private login APIs or lock-screen overlays are permitted.
