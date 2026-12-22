# Isolate owner-only App Store release tooling and harden edition selection

## Summary

Separate public, reproducible Notchako builds from account-owned release operations. The public Store script builds and verifies the standalone sandboxed edition only; it rejects arguments, never loads private release configuration, never changes the build number, and never uploads or submits. Account-specific release operations and detailed listing/review drafts are maintained locally outside tracked source.

## Root cause

The previous build script combined public packaging with private upload automation, implicitly loading local release configuration. The Store and Direct invocations could also inherit a companion switch from another edition. SwiftPM manifest inspection reproduced an extra extension dependency in the contaminated Store graph.

## Changes

- Ignore owner-only release files and additional signing-key patterns.
- Keep public build-only packaging, explicit signing and local ad-hoc testing; verify before package creation or copy.
- Pin Store, Direct and legacy build entry points to the intended edition.
- Keep the separate Store companion candidate local-only, Browser Live Audio levels only; NotchWho and private API functionality remain Direct-only. Signed QA and App Review acceptance gate any Store promotion.
- Replace detailed public distribution instructions with build documentation. Preserve accurate review disclosures in the owner-managed process.
- Add tests for ignored private files, rejected upload arguments, config non-loading, inherited switch isolation and unchanged shipped security metadata.

## Verification

- 53 packaging/configuration tests passed; existing ad-hoc Store validation archive passed identity, signature and distribution isolation checks.
- Shell syntax, Git diff checks and independent read-only review passed.
- Ignored owner files are not tracked. No signing-key or provisioning-profile filenames were found in checked tracked history. This is not a comprehensive historical secret scan.
- No fresh production signing, notarization, App Store Connect access, upload, deployment or review submission. Owner upload wrapper is syntax-checked, not live-tested.
- Application source, bundle IDs, version/build, Store entitlements/privacy manifests and the separate extension repository are unchanged.

Git ignore rules prevent accidental tracking, not access-control bypass or history erasure. Older public workflow docs remain in Git history. Actual signing keys and Apple account permissions protect releases. If the private release command fails after incrementing the build number, the owner must review the local increment before a retry.

---

## Pass 1 — Fail closed on malformed or wrong-edition distribution artifacts

Embed edition and configuration markers in each Mach-O slice, check all signed slices, compare embedded and bundled metadata, verify exact entitlement and reviewed manifest policies, and scan for private frameworks/symbols with mandatory tool success. Distinguish local/debug verification from universal team-signed distribution. Add malicious/mismatched synthetic fixtures and fixed audited security metadata checks. Companion candidate version may evolve independently; no Store capability or permission change. **60 regression tests passed** (including synthetic signed stand-ins). Prior builds without markers require a rebuild, not a bypass. No live signing or upload.

## Pass 2 — Transactional packaging and owner-only release provenance

Validate complete signing inputs before compilation, profile team/identity/expiry and leaf certificate, installer signature and exact expanded payload; no fail-open quarantine pipeline. Use private stages, output locks and verified atomic archive/package copies; preserve previous artifacts on preparation failures. Require pinned SDK provenance for universal Developer ID release; preserve local validation variants. Ignore generated artifacts and key files. All four build graphs are dynamically tested through both Swift invocations; synthetic provisioning profile and lock tests cover rejection paths. Owner-only wrapper updated locally to parse rather than source configuration, require a clean reviewed commit, isolate build inputs, confirm exact version, journal upload uncertainty and restore a pre-upload increment only when unchanged. Private files remain ignored. **63 tracked regression tests and 5 private synthetic tests passed.** No real certificates, profiles, config, signing or Apple operations accessed.

## Pass 3 — Clear stale music state across companion connections

Direct clears its fallback display on connection, rejects old fallback callbacks and stale companion commands; the host retains shared artwork only when the actual companion artwork ID matches and clears changed artwork. The shared controller ignores callbacks from stopped sessions and clears old artwork on a track change. Scripted and legacy adapter paths also invalidate callbacks when stopped. Regression coverage includes silent connected companion, delayed prior callback, shared/changed artwork and invalid seeks. **Full four-edition Swift tests passed:** Direct 243 + 12; companion-capable Store 189 + 12; standalone Store 102 + 12; legacy 102 + 12 (684 enumerated test cases, including 22 initially disabled headless cases). Tests use local stand-ins; no real media playback, Apple upload, or release endorsement.

## Pass 4 — Close independent release race and recovery findings

Decode and validate the same immutable staged provisioning profile that is embedded and read back from the installer. Reject wrong-type or linked output artifacts and isolate universal signed Direct output from local/native/debug builds. Require secure timestamp evidence for signed distribution verification. The private runner now validates complete journals, rejects malformed/unknown state, checks file descriptors and version inode ownership, persists directory changes and refuses uncertain retry. **64 public and 8 private synthetic tests passed.** All signing/Apple paths remain deliberately unexecuted.

## Pass 5 — Bound media inputs and stop stale asynchronous work

Reject invalid duration, elapsed, rate, seek and UI progress values; time formatting cannot trap on NaN, infinity or enormous finite media input. Controls require a running source and current track. Cancel stale permission preflights on generation change and avoid replaying a dead helper's cached state; legacy helper retries are bounded, and new source generation invalidates old callbacks. Added synthetic timing, stopped-control and stopped-consent tests. **Final four-edition Swift test rerun passed:** Direct 245 + 12; Store companion candidate 191 + 12; standalone Store 104 + 12; legacy 104 + 12 = 692 enumerated test cases, of which 22 headless integration cases initially skipped pending harness build. No production app was launched for live playback or permission requests.

## Pass 6 — Repeated integration and real local artifact verification

Final readback: all four host edition suites passed (692 enumerated; 670 non-skipped), then the actual headless socket harness ran twice per extension-host edition: 13 Direct tests in each run and 9 Store-companion tests in each run, **44 successful integration test executions**, including direct-only NotchWho, Store isolation, a broken-protocol peer, reconnect, sleep/wake and process cleanup. No harness process remained. The targeted permission suite passed 10 tests again after removing asynchronous semaphore warnings.

- **64** tracked distribution/configuration tests and **13** private mocked workflow tests passed. Mock cases cover preupload failure rollback, upload uncertainty, journal refusal on retry, and concurrent version edit; no live account action occurred.
- Extension layout 20; SDK 148 XCTest tests; Browser Live Audio 55 XCTest + 69 Swift Testing; NotchWho 40 + 130 enumerated Swift tests, with six synthetic benchmarks separately enabled and passed. The companion repository is unchanged.
- Three actual ad-hoc packages (standalone Store universal arm64/x86_64; Direct and Store companion native arm64) built and passed exact compiled marker, entitlement, manifest, signature and ZIP readback verification. Each binary still declares minimum macOS and SDK metadata 15.0. Toolchain emitted an Intel deprecation warning, not a build failure. Physical Intel operation is unverified.
- Independent final read-only review reported no unresolved high/critical defect in the changed local scope. This is not proof of absolute security or App Store acceptance. Developer-ID/Store certificate, provisioning profile, installer signature in a real signed release, notarization, Apple submission/review, live device permissions, and real-world biometric performance were intentionally not exercised. Store companion promotion remains blocked on those gates and App Review; NotchWho remains Direct-only.
- Verified local QA ZIPs, SHA256 sums and logs retained in the ignored build output; no private owner release material or credentials tracked, no changes to protected branches, no remote pushes.

## Pass 7 — Preserve exact battery fill while charging

The reported 15% battery was accurate; the local running Direct and legacy December 14 binaries contained the old unconditional `battery.100percent.bolt` symbol. macOS reported 16% and charging during diagnosis. The current shared battery view already replaces that symbol; this pass explicitly constrains the animated energy overlay to the actual left-aligned fill width, including zero charge.

- All 19 Direct charging tests passed, including 101 decoded percentages and six actual rendered percentage fixtures (0, 15, 16, 50, 80, 100), each in four charging/preference combinations. Pixel-level assertions reject fill beyond the measured percentage and confirm a visible left-side fill at nonzero levels. The first build inside the synced checkout hit Finder metadata code signing; the clean temporary build passed.
- Fresh native ad-hoc Direct ZIP built and passed distribution verification and archive readback. Local artifact: `build/QA-BatteryFill-2026-12-23/Notchako-Direct.zip`; SHA-256: `07f3521d9a8910d8f8aa058d180658968d12bff36706a915cbc87fd50b457e22`. Installed apps were not overwritten or relaunched; quit old copies before using the new build. Apple release signing and distribution were not attempted.

## Pass 8 — Restore original compact charging badge

Restore the original top-strip order and scale: 13-point semibold percentage at the left, 6-point spacing, 20.5-by-10-point battery at the right, green while charging. The shared exact-fill implementation is retained; expanded charging presentations retain the larger gradient icon. Four compact render fixtures (15, 21, 50, 100 percent) prove icon size, label order, green tint and proportion. All 20 charging tests passed; the 15% and 21% rendered previews were inspected.

The new native Direct archive passed distribution and readback checks. It replaces the previous local ZIP at `build/QA-BatteryFill-2026-12-23/Notchako-Direct.zip`, SHA-256 `65e52d13d57eec9d2ecb3bf3edcb19999957f9ea39fdc67eaa26e4f2d4ad045f`. Installed and verified one running Direct instance; older archive and temporary build caches removed, app data preserved. Ad-hoc local build, no Apple release or push.

## Previous report (historical)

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
