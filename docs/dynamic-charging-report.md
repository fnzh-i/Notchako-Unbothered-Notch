# Dynamic charging experience

Implemented in the main Notchako application. No extension, daemon, external dependency, charging control, entitlement change, upload, version bump, or submission was added.

## Architecture audit

- `BatteryMonitor.swift` already owned a single event-driven IOKit run-loop source and selected the internal battery. It exposed only percentage, charging, and AC connection; it lacked explicit unavailable/no-battery states, charged confirmation, time estimates, wake refresh, Low Power Mode observation, and lifecycle cleanup.
- `AppDelegate` owns that monitor and forwards readings into `NotchModel.updateBattery`. That remains the only production monitoring service.
- `NotchModel` owns core battery peeks and media presentation. The separate `ExtensionActivityCoordinator` arbitrates authenticated companion activities; NotchWho forwards its phase into the model, and Browser Live Audio supplies ambient media levels. Battery remains a core activity and uses NotchModel’s presentation lifecycle.
- `NotchView` previously drew fixed SF Symbol battery levels and an always-green charging peek. Full-charge notification was inferred from reaching 100%.
- Existing FluidMotion provides character identity, vertical replacement, and gradient masks. Existing notch springs, liquid shape, transitions, and dismissal work items are reused.
- Existing Alerts preferences contain charging, low-battery, completion, threshold, and duration keys. Those keys and defaults are preserved.

## Resulting behavior

The monitor decodes actual current/max capacity, AC state, charging, charged confirmation, and positive time-to-full values. It distinguishes unavailable readings from no internal battery, excludes UPS/external battery records, and rejects incomplete capacity/state data rather than inventing a percentage. It observes wake, screen sleep/wake, and Low Power Mode notifications. Identical readings are suppressed; start/stop are repeatable and remove observers and the run-loop source.

Completion requires the system's charged flag while connected and not actively charging. It may therefore say “Fully charged” at 97% while still displaying **97%**. This follows [Apple's documented charged-key semantics](https://developer.apple.com/documentation/iokit/kiopsischargedkey). No charging-limit or optimization reason is inferred. Connected-but-not-charging says “Plugged in”; unknown or zero time estimates are omitted. Power changes continue to use [IOKit notifications](https://developer.apple.com/documentation/iokit/1523868-iopsnotificationcreaterunloopsou).

`DynamicBatteryView` draws a rounded vector outline, terminal, and a continuous fill using the real percentage. Six RGB color anchors interpolate through red, orange, yellow, lime, and green. Fill transitions use 650 ms; color transitions use 600 ms; symbol replacement uses 250 ms. A checkmark replaces the bolt on completion, with a restrained 600 ms pulse. There is no artificial percentage progression or entrance count from zero.

Percentage text reuses `FluidDigits`, with stable monospaced width, right-aligned character identities, vertical replacement, soft masks, and a 350 ms replacement duration. Unchanged characters remain in place.

The energy stripe is clipped to the fill and scheduled at up to 20 frames per second only while the charging component is mounted and visible, Dynamic Charging is enabled, the screen is awake, charging is active, and neither Low Power Mode nor Reduce Motion suppresses it. Idle states have no battery animation timeline. Screen-sleep notifications suspend live and settings-preview decoration. Offscreen settings previews also suspend their timeline.

Compact peeks place the battery and symbol in the left wing and percentage in the right wing, leaving the existing hardware cutout clear. Expanded peeks place status and optional time-to-full below the physical camera strip. The existing shape, fixed panel canvas, display selection, and external-display fallback remain in use.

Percentage changes update an existing presentation without restarting expansion or its timer. Disconnect dismisses only a battery-owned peek. A retained charging peek ends on pause, unavailable data, disconnection, completion, or disabling retention. Media state and expanded utility pages are preserved; media wings return after a temporary peek ends. NotchWho retains ownership during its activity, with one bounded deferred battery event replayed afterward if still relevant. Browser Live Audio's activity ownership is unchanged.

Milestones at 25, 50, 75, 80, 90, and 100 are optional and off by default. Crossings are consumed once per physical connection, including while notifications are disabled. Fluctuating values do not repeat them. Completion is separately configurable and limited to once per connection. A large percentage jump presents only the latest crossed milestone.

## Settings and preview

The existing Alerts pane now scrolls and includes Dynamic Charging, animated fill, dynamic colors, rolling percentage, energy effect, estimated time, milestone alerts, full-battery alert, playful messages, expanded presentation, duration, and retention. Compact is the default. Existing `peekDuration` is reused for the presentation duration; existing notification preference values remain intact. Reset restores the new defaults as well.

The labeled **Battery preview · Simulated** has a 0–100 slider and on-battery, charging, plugged-in, and full controls. It constructs local values only; it never writes to macOS power settings or the live monitor. A full preview may intentionally retain a percentage below 100%.

A separate explicit developer window is available with `Notchako --charging-lab`. It is labeled as simulated and returns before production monitoring starts. It is useful for observing rolling digits and profiling visible energy animation; ordinary launches never use its fixtures.

Preview artifacts:

- [Charging at 45%](previews/charging/charging-45.png)
- [Plugged in at 80%](previews/charging/paused-80.png)
- [Confirmed full at 97%](previews/charging/full-97.png)
- [Low battery at 10%](previews/charging/low-10.png)

## Validation

| Check | Result |
|---|---|
| Baseline App Store tests | 83 app tests + 12 FluidMotion tests passed |
| Enhanced App Store tests | 100 app tests + 12 FluidMotion tests passed |
| Enhanced Direct tests | 240 app/companion tests + 12 FluidMotion tests passed |
| App Store with companions | 187 app/companion tests + 12 FluidMotion tests passed |
| Actual Xcode `Release-AppStore` scheme | Build passed |
| App Store release, arm64 + x86_64 | Universal build passed; both slices retain macOS 15.0 minimum |
| Sandbox signing | Ad hoc test bundle verified using unchanged App Store entitlements |
| Sandbox smoke launch | Test bundle remained running after launch; test process then terminated |
| Source whitespace/readback | `git diff --check` passed; changed files and rendered previews read back |

`ChargingTests` includes all 101 integer percentages; increasing/decreasing updates; external source filtering; absent and invalid data; active, paused, and confirmed-full states; completion below 100%; charging-limit-like fixtures; unknown time; notification deduplication; repeated monitor lifecycle; simulated workspace sleep/wake; preference persistence and reset; milestone fluctuations; retained presentation termination; expanded utility protection; NotchWho deferral; 10,000 rapid simulated updates; color continuity; light/dark offscreen rendering; and compact/expanded layouts with different notch dimensions.

Simulation never replaces production readings. The 10,000-update test exercises bounded state and interruption logic; it is not a claim of a multi-hour hardware soak. Reduce Motion is implemented using the native SwiftUI environment and AppKit accessibility setting; a real accessibility-setting toggle was not automated.

Reproduction commands (use separate scratch paths for each edition):

```sh
NOTCHAKO_EDITION=appstore swift test --scratch-path /tmp/notchako-charging-after
NOTCHAKO_EDITION=direct swift test --scratch-path /tmp/notchako-charging-direct
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift test --scratch-path /tmp/notchako-charging-companions
NOTCHAKO_EDITION=appstore swift build -c release --arch arm64 --arch x86_64 --scratch-path /tmp/notchako-charging-universal
xcodebuild -project Notchako.xcodeproj -scheme Notchako-AppStore -configuration Release-AppStore -derivedDataPath /tmp/notchako-charging-xcode NOTCHAKO_BUILD_ROOT=/tmp/notchako-charging-release build
```

## Performance measurements

MacBook Air M4, 16 GiB RAM. App Store debug binaries; four-second warmup followed by twelve one-second `ps` samples. Measurements used separately launched test processes; installed apps were preserved. Existing applications and system activity were not controlled. [Machine-readable samples and limitations](benchmarks/dynamic-charging.json).

| Mode | Mean reported CPU | Mean resident memory |
|---|---:|---:|
| Baseline idle | 0.008% | 67.8 MiB |
| Enhanced idle | 0.000% | 63.7 MiB |
| Enhanced, visible simulated charging | 2.42% | 80.6 MiB |

These short samples are consistent with negligible idle battery overhead. RSS varies with compression, caching, and reclaim; they do not establish a memory improvement or guarantee long-term performance.

Eight-second Metal System Traces were captured before, after idle, and with the charging preview. Baseline had 186 intervals attributed to the measured app, summing to 16.47 ms; enhanced idle and preview had no intervals attributed directly to the app. SwiftUI can render through the system compositor, so **zero attributed intervals does not mean zero GPU usage**. These traces do not establish a comparable per-app GPU utilization figure or prove a GPU regression is absent. Local traces are `/tmp/notchako-before-metal.trace`, `/tmp/notchako-after-metal.trace`, and `/tmp/notchako-active-metal.trace`.

Power Profiler was attempted and explicitly rejected the platform: “The Power Profiler instrument is not supported on macOS.” Energy Impact, watts, and joules remain unmeasured. CPU/RSS are not presented as a substitute for energy measurements.

## Changed files

| File | Change |
|---|---|
| `Sources/Notchako/BatteryMonitor.swift` | Rich battery states, public IOKit decoding, notification lifecycle, milestone tracking |
| `Sources/Notchako/DynamicBatteryView.swift` | Vector battery, palette, clipped energy stripe, completion, percentage and presentation components |
| `Sources/Notchako/ChargingLab.swift` | Explicitly simulated developer preview window |
| `Sources/Notchako/MotionLab.swift` | Route the explicit charging-lab flag |
| `Sources/Notchako/NotchModel.swift` | Core event decisions, completion/milestone deduplication, retention, NotchWho deferral, geometry and reduced-motion morphs |
| `Sources/Notchako/NotchView.swift` | Compact/expanded battery peeks and shared battery badge |
| `Sources/Notchako/NotchPanel.swift` | Suspend battery decoration on Direct edition window handoff |
| `Sources/Notchako/Preferences.swift` | Persist, load and reset charging preferences |
| `Sources/Notchako/SettingsView.swift` | Charging controls and isolated interactive preview |
| `Sources/Notchako/main.swift` | Forward display-sleep state and stop the existing monitor on termination |
| `Tests/NotchakoTests/ChargingTests.swift` | Battery decoding, event, lifecycle, layout, preview, persistence and coexistence coverage |
| `docs/dynamic-charging-report.md` | Audit, behavior, validation, benchmarks, limitations and file summary |
| `docs/benchmarks/dynamic-charging.json` | Actual short-run measurements and caveats |
| `docs/previews/charging/*.png` | Four offscreen native preview renders |

Untouched: extension implementation and SDK, companion coordinator ownership policies, NotchWho authentication, media backends, camera implementation, shelf/layout data, shared FluidMotion implementation, package dependencies, sandbox entitlements, signing/release scripts, app metadata and version numbers. Existing unrelated startup fixes and their report were preserved.

## Remaining validation and limitations

- Physical charger connect/disconnect, actual battery-limit behavior, a real full-charge cycle, physical sleep/wake, Low Power Mode and Reduce Motion toggles, attached external displays, and multiple-hour uptime still require hardware acceptance testing. Simulated state coverage does not establish those outcomes.
- Per-app GPU utilization and energy consumption remain inconclusive/unmeasured as described above. No claim of complete performance acceptance is made.
- IOKit does not supply a reliable optimization/pause reason through the fields used here. The app deliberately reports “Plugged in.” Time estimates can be absent or change substantially.
- Battery milestones and completion are notch notifications, not Notification Center delivery or a new authorization request.
- NotchWho deferral is bounded to the latest relevant event for 15 seconds. Longer busy sessions discard stale alerts rather than replaying an old power event.
- User-started expanded utility pages retain ownership and are not forcibly replaced by battery events. The existing single-display selection policy is preserved.
- Existing compiler warnings in `NowPlayingScripted.swift` and an SDK warning about Intel deprecation were observed. Both release slices still report a macOS 15.0 minimum; these unrelated warnings were not changed.
- The test bundle is ad hoc signed. This validates local sandbox compatibility, not App Review acceptance or distribution signing.

No commit, push, pull request, App Store upload, or submission was performed.
