# Add isolated Direct Edition and experimental NotchWho foundation

Notchako now has independent App Store and Direct build graphs, real Xcode compilation schemes, Direct packaging/inspection tooling, and a disabled-by-default NotchWho camera-quality experiment. Existing App Store identity, sandbox entitlements, permission messages and signing/upload flow are preserved.

**This is not a completed facial-authentication product.** Facial enrollment, identity verification, anti-spoofing inference, automatic locking and macOS unlocking are unavailable. No approved commercial recognition/liveness artifacts or measured biometric validation are present. The app does not fabricate facial profiles, store/replay passwords, change authentication policy or claim that face detection proves identity.

## Working implementation

- Direct-only modular AVFoundation/Vision capture quality check, explicit consent, built-in camera, bounded processing, stale-frame dropping, cancellation, low-power/thermal behavior and camera handoff with the existing Mirror.
- Native settings tab and a readable system-appearance privacy window; existing notch feedback/Reduce Motion rendering reused, with text kept clear of the hardware cutout and idle feedback removed.
- Independent native authentication, cancelable request-bound contexts, and dormant authenticated device-only Keychain template storage with strict schema/model/calibration/numerical validation.
- Fail-closed unavailable recognition/liveness providers plus a tested future policy requiring multiple live, fresh observations bound to the model/calibration/session.
- Distinct Direct bundle/defaults/support/cache/Keychain identity, startup conflict handling and later edition handoff. No automatic preference or biometric migration.
- Functional AppStore/Direct Xcode compilation wrappers, universal builds, Hardened Runtime local packaging and read-only binary-isolation inspection. Direct updates remain manual; no automatic updater is configured.

## Deliverables

1. [Existing codebase audit and architecture](docs/notchwho-audit.md).
2. [Authentication feasibility, model evaluation and security/privacy assessment](docs/notchwho-security.md).
3. [Performance baseline, measured test results and outstanding manual matrix](docs/notchwho-validation.md).
4. [Distribution, signing, notarization, updates and release instructions](Distribution/README.md).
5. Implementation and meaningful regression/security/presentation tests in the source paths below.

## Validation

Pre-change tests: 88 passed. Final App Store: 92 passed. Final Direct: 123 passed. Distribution configuration: five passed. Both universal release builds and both Xcode wrapper schemes compiled; fresh local App Store and Direct bundles passed identity/signature/isolation checks. The store artifact excludes NotchWho code, models, strings and private music helper; its camera entitlement remains required for Mirror. Light/dark/minimum-size native-window and notch snapshots passed and were inspected.

The original running app briefly sampled at 0.0% CPU/about 39 MB memory; this is an uncontrolled preliminary observation. Final app-level CPU/memory/energy, live camera behavior, native prompts, signed Keychain behavior, recognition metrics, spoof resistance, long uptime and leaks are **not measured**. The performance targets are not claimed achieved. Detailed limits and exact checks are in the validation report.

Final readback also found that this synced checkout re-adds Finder metadata to copied `.app` directories, invalidating their strict signature checks. Canonical local artifacts use clean staged ZIPs and verification after extraction outside the synced checkout; convenience `.app` copies are not stable release artifacts.

## Changed files

| Files | Purpose |
| --- | --- |
| `Package.swift` | Explicit edition selection, source graph membership, compiler conditions, embedded edition identity and tests |
| `Configuration/*`, `Notchako.xcodeproj/*`, `scripts/xcode-build.sh` | Independent Direct identity/entitlements and functioning Xcode edition configurations/schemes |
| `scripts/appstore.sh` | Two build invocation prefixes force the original store graph; signing/upload behavior retained |
| `scripts/direct.sh`, `scripts/verify-distribution.sh`, `Distribution/*` | Local packaging, nested signatures, Hardened Runtime, binary inspection, graph checks and release guide |
| `Sources/NotchWho/*` | Controller/lifecycle, camera-quality worker, unavailable provider interfaces, future verification policy, native auth, template format and dormant secure storage |
| `Sources/Notchako/NotchWhoSettings.swift` | Direct-only settings and native consent/privacy interface |
| `Sources/Notchako/EditionStorage.swift`, `DirectEditionLaunch.swift` | Separate defaults/folders and explicit application handoff |
| `Preferences.swift`, `Layouts.swift`, `Shelf.swift`, `AirDrop.swift` | Reuse edition storage defaults while preserving current edition paths |
| `Camera.swift` | Generation-safe permission/start callbacks, testable worker, awaitable camera release |
| `main.swift`, `NotchModel.swift`, `NotchPanel.swift`, `NotchView.swift`, `SettingsView.swift` | Small conditional lifecycle/settings/presentation integration and camera ownership |
| `Tests/NotchWhoTests/*`, `Tests/NotchakoTests/{CameraLifecycleTests,EditionTests,NotchWhoPresentationTests}.swift` | Cancellation, consent, policy, validation, isolation and real offscreen native rendering checks |
| `docs/notchwho-*.md`, `report.md` | Audit, feasibility, performance/testing, limitations and change summary |

## Preserved files and behavior

No changes to the original App Store Info.plist, sandbox entitlements, privacy manifest, release signing credentials, build/version fields, legacy bundle script, vendor helper code, FluidMotion library, music/audio/widget algorithms, existing tests, sound assets or App Store screenshots. Existing features pass their automated regressions. The mirror permission race was fixed because camera ownership integration touches that path; no unrelated feature redesign was undertaken.

## Outstanding release gates

Licensed model/weight provenance, real alignment/inference/enrollment/PAD integration and measured calibration remain necessary before facial identity functionality can be enabled. Secure macOS session unlocking has no established implementation meeting this project's restrictions and is not exposed. The eight-second camera processing budget cannot preempt a blocked AVFoundation driver or synchronous Vision call. Physical hardware/manual validation, Developer ID signing, notarization, clean installation/upgrade, updater infrastructure and performance profiling remain unresolved. Floating keyboard/keystroke overlay are absent from this checkout.

Work is local and uncommitted on `feat/notchwho-dual-distribution`, based on `origin/staging`. No push, pull request, notarization submission, publication or release was performed.
