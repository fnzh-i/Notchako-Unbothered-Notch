# Notchako Direct: startup crash and inaccessible panel

Incident date: 14 December 2026, Asia/Manila  
Repository: Notchako  
Work branch: `feat/companion-extension-integration`  
Installed application: `/Applications/Notchako Direct.app`  
Bundle identifier: `dev.fnsh.notchako.direct`

## 1. Outcome and scope

Two separate startup defects were found and fixed:

| Defect | User-visible behavior | Cause | Change |
| --- | --- | --- | --- |
| Preferences initialization crash | App immediately exited before showing its panel | Direct opened its own bundle identifier as a UserDefaults suite and force-unwrapped the result | Use the application's standard preferences domain |
| Blocking music-permission preflight | Process stayed alive, but the notch was inaccessible | A synchronous Apple Events permission check blocked the main UI thread | Run both preflight and consent checks on a background queue |

The fixed Direct build was installed in Applications and launched. Signature verification passed. The final test run passed 222 application tests and 12 FluidMotion tests, for 234 total. A live thread sample confirmed that the main thread returned to the normal AppKit event loop. Computer-use inspection returned the panel immediately and showed the collapsed notch.

Expanded hover interaction was not successfully automated and still needs manual confirmation. Spotify permission completion and actual playback/control were not established by these checks. The background permission call was still waiting in the final sample; the fix prevents that wait from freezing the UI.

Changes remain local and uncommitted. No push, pull request, notarization submission, or public release was performed.

## 2. Environment and incident context

The affected machine was a MacBook Air M4, reported as `Mac16,12`, running macOS 27.2.1 (`26B131`). The installed app's Info.plist identified version 1.0.0, build 5. The process-sampling tool displayed version 1.0.0 (0), so its build-number display should not be used as the authoritative artifact identifier.

The user had built Direct using:

```bash
./scripts/direct.sh --native
```

Compilation, packaging, and signature/distribution checks succeeded. Those checks established that the app could be built and packaged; they did not establish that startup completed or that the notch responded to input.

The initial installation used the canonical ZIP extracted outside the synced checkout. The old standard app and build-folder app copy were moved to Trash to leave one installed application. The source repository and settings were retained.

## 3. Bug A: immediate crash during preferences initialization

### Observed behavior and evidence

Launching the installed executable exited with signal 5. The crash report recorded `EXC_BREAKPOINT` / `SIGTRAP`, with the fault on the main thread. Symbolication using the release dSYM placed the failure in `AppDelegate.init()` at model creation in `main.swift`.

Startup also logged:

> Using your own bundle identifier as an NSUserDefaults suite name does not make sense and will not work.

The original crash report remains at:

```text
~/Library/Logs/DiagnosticReports/Notchako-2026-12-14-032711.ips
```

This report deliberately does not copy the crash report's device identifiers or unrelated system-image inventory.

### Faulty code

In `Sources/Notchako/EditionStorage.swift`:

```swift
#if DIRECT_DISTRIBUTION
UserDefaults(suiteName: "dev.fnsh.notchako.direct")!
#else
.standard
#endif
```

`Preferences()` uses `EditionStorage.preferences` by default. AppDelegate constructs its model before the application finishes launching, so an invalid preferences store prevents startup entirely.

The suite name matched Direct's own bundle identifier. The startup warning, force unwrap, crash location, and disappearance of the crash after this change support the diagnosis that the suite initializer returned nil and the force unwrap trapped. A debugger did not separately capture that return value.

### Fix and rationale

`EditionStorage.preferences` now returns:

```swift
.standard
```

The app's bundle identifier already determines its standard preferences domain. Direct's identifier remains `dev.fnsh.notchako.direct`; other editions retain their own identifiers. Opening a second suite with the same name is unnecessary.

No preferences migration, deletion, reset, or import from another edition was performed. Persistent settings continuity and isolation across every packaging/test-host arrangement were not separately integration-tested; the installed Direct identity was verified.

### Regression test

`EditionTests.startupPreferencesUseApplicationDomain()` checks that the selected store is `UserDefaults.standard`, constructs `Preferences()`, and checks that its expanded width is finite. This guards the selected startup path. It does not emulate every macOS preferences failure or prove persistence across upgrades.

## 4. Bug B: application alive, but panel inaccessible

### Observed behavior

After the preferences fix, the process remained alive for 12 seconds and appeared in process listings. That was initially reported as successful startup. The user then reported that the app could not be accessed.

A live sample showed that the process was still inside `applicationDidFinishLaunching`, blocked on a music-permission check. This was a hang rather than another crash.

### Blocking call chain

Symbolication and the thread sample identified this path:

```text
AppDelegate.applicationDidFinishLaunching
  → NotchModel.startMusic
  → NowPlayingController.start
  → CompanionNowPlaying.startFallback
  → ScriptedNowPlaying.start
  → ScriptedNowPlaying.refresh
  → ScriptedNowPlaying.canAsk
  → permission(for:ask: false)
  → AEDeterminePermissionToAutomateTarget
  → dispatch semaphore wait
```

Spotify was running. The call occurred on `com.apple.main-thread`, preventing normal UI event handling.

### Faulty assumption

The original implementation moved the consent request (`ask: true`) to a background queue, but performed the initial permission preflight (`ask: false`) synchronously on the main actor.

The implementation assumed that a permission check without a prompt would return promptly. On this machine, it waited inside Apple Events. Setting `ask` to false controls consent prompting; it does not make the call asynchronous.

The exact reason the operating-system permission service kept waiting was not determined. No claim is made that Spotify itself caused a deadlock or that a particular macOS release universally exhibits this behavior.

### Fix and state transitions

Both permission calls now execute on a global queue with user-initiated quality of service. The UI-facing `canAsk` method returns false while permission is unresolved, allowing the rest of startup to proceed.

| State/result | Behavior |
| --- | --- |
| Already allowed | Return true immediately |
| Denied or already in flight | Return false immediately |
| First check | Mark the player in flight on the main actor and start background preflight |
| Consent required | Request consent from the background worker |
| Permission granted | Remove in-flight state, cache allowed state, refresh music on the main actor |
| Explicit denial or unsuccessful consent request | Remove in-flight state and cache denied state |
| Other preflight error | Remove in-flight state without caching denial; a later refresh can retry |

The system permission API is injected as a `@Sendable` closure so tests can simulate a blocked call without opening a real permission prompt. `canAsk` changed from private to internal for test access; it is not a public API.

No Automation permission was granted, revoked, reset, or bypassed. Pending checks are deduplicated by the `asking` set. This change does not add a timeout or cancellation mechanism for a system call that never returns.

### Regression test

`AppStoreMusicTests.permissionPreflightDoesNotBlockTheUI()` injects a permission checker that waits on a semaphore. It verifies that:

- The permission checker runs off the main thread.
- The first request uses preflight rather than immediately requesting consent.
- The UI-facing call returns in under one second while the worker remains blocked.
- The worker actually started.
- A second call while the request is pending still returns false.

The injected checker returns denial after release. The test does not count permission invocations explicitly, exercise the entire consent-granted branch, or demonstrate that a real macOS prompt completes. The one-second timing assertion may be sensitive to an exceptionally overloaded test host.

### Live result

Before the fix, the main thread waited in `AEDeterminePermissionToAutomateTarget`. After the fix, the main thread was in the normal AppKit event loop, while a background worker waited in the permission API. The panel could then be inspected immediately through computer-use tooling.

This establishes that permission preflight no longer blocks the UI thread. It does not establish that permission had been granted or that music integration was fully functional.

## 5. Validation and build findings

| Check | Result | What it establishes |
| --- | --- | --- |
| App tests after preferences fix | 221 passed | First fix and existing Direct tests passed |
| FluidMotion tests after first fix | 12 passed | Motion-library regressions passed |
| Final application tests | 222 passed in 25 suites | Includes both new regression tests |
| Final FluidMotion tests | 12 passed in 2 suites | Final combined total: 234 tests |
| Direct native release build | Passed | Source compiled and packaged |
| Distribution verifier | Passed | Configured identity, signature, and distribution-isolation checks passed |
| Installed strict signature check | Passed | Applications copy retained a valid local signature |
| Installed executable hash | Matched verified build | Installed binary matches the rebuilt executable |
| Process survival | Confirmed | App did not immediately crash |
| Live main-thread sample | Normal event loop | Permission preflight no longer blocks main thread |
| Panel inspection | Collapsed panel visible | Panel exists and inspection responds |
| Expanded hover interaction | Not confirmed | Manual follow-up required |

### Synced-folder signing failure

An initial test attempt inside `build/Direct/swiftpm` failed during signing of `FluidMotionTests.xctest` with:

```text
resource fork, Finder information, or similar detritus not allowed
```

That was a build-artifact metadata issue, separate from both runtime defects. Tests and release packaging were moved outside the synced checkout. No product code was changed to address signing metadata.

### Existing warning

The compiler still reports a capture-ownership warning in `NowPlayingScripted.swift` around the artwork URLSession callback: the outer closure captures self strongly while the nested main-queue closure uses weak self. It did not block compilation and was not the sampled startup blocker. It remains unchanged.

### Test scope

The final test run used `NOTCHAKO_EDITION=direct`. A separate final App Store or legacy edition test run was not performed. The shared music source also serves the App Store edition, so that edition should be tested before a distribution release.

## 6. Files changed

| File | Purpose |
| --- | --- |
| `Sources/Notchako/EditionStorage.swift` | Use the application's standard preferences store |
| `Sources/Notchako/NowPlayingScripted.swift` | Move preflight and consent off the main thread; inject permission checker |
| `Tests/NotchakoTests/EditionTests.swift` | Guard preferences startup |
| `Tests/NotchakoTests/AppStoreMusicTests.swift` | Guard UI responsiveness during blocked permission preflight |
| `docs/startup-crash-fix.md` | Incident analysis and validation record |
| `docs/incidents/2026-12-14-direct-startup/` | Preserved test/build logs and selected thread samples |

Bundle identifiers, entitlements, version numbers, extension protocols, settings data, and login-item configuration were not changed. The local build ZIP and installed Applications bundle were replaced with the fixed build. Replaced installed apps were moved to Trash rather than permanently deleted.

## 7. Installed artifact identification

Final installed executable SHA-256:

```text
e3e4d65f8bfe97fb55f37a4fb7695abe2418a221121d75fc15398c48a7a020ca
```

Final ZIP SHA-256:

```text
7715764f548145d48d993ebfd9052f4108988d8b76d0796fa9519a5b84d9bca0
```

ZIP location: `build/Direct/Notchako-Direct.zip`.

These hashes identify this local artifact. Version/build numbers were not incremented, so version 1.0.0 alone cannot distinguish the crashing and fixed builds. The app is locally ad-hoc signed; these checks do not establish notarized distribution readiness.

## 8. Reproduction and diagnosis for future incidents

### First distinguish a crash from an unresponsive application

```bash
pgrep -fl '^/Applications/Notchako Direct.app/Contents/MacOS/Notchako'
```

A running process is necessary but insufficient evidence of usable UI. If the process exits, inspect its current crash report. If it stays alive but cannot be accessed, capture a thread sample:

```bash
sample "$(pgrep -x Notchako)" 1 1 -file /private/tmp/notchako-sample.txt
```

Run sampling only when one matching process exists. Use the dSYM from the exact matching build to symbolicate addresses; load addresses change between launches.

### Run regression tests outside the synced checkout

```bash
cd /Users/fnzh/Documents/Codes/Notchako
NOTCHAKO_EDITION=direct swift test --scratch-path /private/tmp/notchako-startup-fix-swiftpm
```

### Build a local native Direct artifact

```bash
NOTCHAKO_BUILD_ROOT=/private/tmp/notchako-startup-fixed-build ./scripts/direct.sh --native
```

Extract and verify the canonical ZIP outside the synced checkout before installation. Quit the existing app, retain a recoverable backup, replace the Applications copy, and verify its signature and executable hash. Launch the installed path rather than an older development copy.

### Manual acceptance checks still recommended

1. Launch from Applications and hover over the top-center hardware notch.
2. Confirm that the panel expands, closes, and opens Settings.
3. Repeat with Spotify running, stopped, and absent.
4. Exercise Automation consent allowed, denied, and unresolved states; do not reset permissions without authorization.
5. Check that the notch remains interactive while permission is pending.
6. Verify playback metadata and controls separately after permission completes.
7. Quit and relaunch; confirm Direct settings persist and other editions' settings remain separate.
8. Test the App Store build before distributing a shared-source change.

## 9. Verification gap and lessons

The initial crash fix was followed by a process-survival check. Because the process stayed alive, it was reported as running successfully. That conclusion was too broad: launch was still blocked inside a synchronous operating-system call.

Future startup acceptance should include application lifecycle completion, visible panel creation, a responsive UI event loop, and an actual interaction. Process existence, successful compilation, and valid signatures each verify only part of that chain.

Other lessons from this incident:

- Prefer the application's standard preferences domain for its own settings; reserve suites for deliberately separate domains.
- Avoid force unwraps in startup dependencies that can fail.
- Treat synchronous permission and cross-process APIs as potentially blocking, including preflight checks.
- Keep unresolved optional integrations from blocking the primary UI.
- Preserve exact build symbols, artifact hashes, logs, and thread evidence before rebuilding.
- Keep test and packaging output outside folders that attach signing-breaking metadata.

## 10. Evidence archive

The following evidence is stored beside this report for future analysis:

- [Final regression test log](incidents/2026-12-14-direct-startup/tests.log)
- [Final release-build log](incidents/2026-12-14-direct-startup/release-build.log)
- [Before: blocked main-thread sample](incidents/2026-12-14-direct-startup/blocked-main-thread.txt)
- [After: normal UI event loop and background permission wait](incidents/2026-12-14-direct-startup/fixed-main-thread.txt)

Thread samples retain their diagnostic headers and call graphs; unrelated system-image listings were omitted. These records contain local development paths and should be reviewed before external sharing.
