# Notchalant

> Your notch, but effortlessly cool.

**Notchalant** turns the notch on your MacBook into something useful, without slowing your Mac down.

Hover over the notch and it springs open with fluid, bouncy motion. Plug in your charger and a battery indicator slides out from the sides. Check yourself in the built-in camera mirror. Numbers roll into place like an odometer, and text rises through a soft fade.

## Why Notchalant?

- **Lightweight:** built in native Swift and SwiftUI, with no Electron or web views. It uses about 11 MB of memory and 0% CPU when idle.
- **Fluid motion:** one shape that morphs between states, with separate springs for opening and closing and staggered content fades.
- **Event-driven:** it only does work when something actually happens, so nothing checks in the background on a timer.
- **Accessible:** it respects macOS Reduce Motion, and screen readers announce real values instead of the animated frames in between.
- **Reusable motion system:** includes **FluidMotion**, a separate SwiftUI module for rolling counters and text reveals that you can use in your own apps.

## Features

| State | What it shows |
|---|---|
| **Collapsed** | Blends into the hardware notch |
| **Peek** | Slides out sideways when you plug in your charger |
| **Expanded** (on hover) | Clock, date and battery, plus mirror, settings and quit buttons |
| **Mirror** | A live camera preview, so you can check yourself before a call |

### Notifications

Small "peek" alerts slide out of the notch when:

- the charger is connected
- the battery is fully charged
- the battery drops to your low-battery level (default 20%)

### Settings

Click the gear in the open notch to customise it:

- **General:** haptic feedback, open/close delay, camera mirror options
- **Notch:** width, height, corner roundness, bounciness, animation speed, shadow
- **Notifications:** turn each alert on or off, set the low-battery level and how long alerts stay on screen
- **About:** version and credits

All settings save automatically.

### Privacy

The camera only runs while the mirror is open, and stops the moment the notch closes. Video is shown on screen only: nothing is recorded, saved or sent anywhere.

Macs without a notch (or external displays) get a drawn notch at the top centre of the screen.

## Requirements

- macOS 15 or later
- Xcode 16 or later (or the Swift 6 toolchain)

## Build and run

### As a real Mac app (recommended)

```bash
git clone https://github.com/fnzh-i/Notchalant.git
cd Notchalant
./scripts/bundle.sh
open build/Notchalant.app
```

You can drag `build/Notchalant.app` into your Applications folder. The first time you open the mirror, macOS asks for camera permission.

### Straight from the terminal (for development)

```bash
swift build -c release
.build/release/Notchalant &
```

When run this way, macOS asks for camera permission on behalf of your terminal app instead of Notchalant.

To stop it, hover over the notch and click ⏻, or run:

```bash
pkill Notchalant
```

## Developer tools

```bash
# Interactive demo of every animation, with replay buttons
.build/release/Notchalant --motion-lab

# Render frozen animation frames as PNG files
.build/release/Notchalant --snapshot ./frames
```

## Tests

```bash
swift test
```

> **iCloud note:** if the project sits in an iCloud-synced folder (like `~/Documents`), code signing of the test bundle can fail because iCloud adds hidden file tags. Build the tests outside iCloud instead:
>
> ```bash
> swift test --scratch-path ~/Library/Caches/Notchalant-build
> ```

## Project structure

```
Sources/
├── Notchalant/            The app
│   ├── main.swift             App startup (no Dock icon)
│   ├── NotchPanel.swift       Transparent window over the notch + hover detection
│   ├── NotchShape.swift       The morphing notch outline
│   ├── NotchModel.swift       States and all spring/motion tuning
│   ├── NotchView.swift        What each state shows
│   ├── BatteryMonitor.swift   Push-based battery updates
│   ├── Camera.swift           Camera mirror (runs only while visible)
│   ├── Preferences.swift      Saved user settings
│   ├── SettingsView.swift     Settings window (General, Notch, Notifications, About)
│   ├── AppInfo.swift          App name, version and credits
│   └── MotionLab.swift        Developer-only demo and snapshot tools
└── FluidMotion/           Reusable motion module
    ├── FluidMotionConfig.swift    Central timing, easing and mask settings
    ├── RollingCounter.swift       Odometer-style numbers
    ├── ReelMath.swift             Digit and carry math (unit tested)
    ├── FluidText.swift            Character / word / line / block reveals
    ├── FluidTextTransition.swift  Animated text replacement
    └── SoftEdgeMask.swift         Soft top/bottom fade mask
Support/
└── Info.plist             App identity and camera permission message
scripts/
└── bundle.sh              Builds Notchalant.app
Tests/
├── FluidMotionTests/      Number accuracy, carries and easing tests
└── NotchalantTests/       Settings, notch sizing and battery alert tests
```

## Tuning the feel

Most of the feel can be changed in **Settings → Notch**. The default values live in `Sources/Notchalant/Preferences.swift` (`enum Defaults`), and the springs are built in `NotchModel.swift`.

Text and number timing is in `FluidMotionConfig.notch` at the top of `NotchView.swift`.

## Using FluidMotion in your own app

```swift
import FluidMotion

RollingCounter(value: 35.96, precision: 2, suffix: "%")
FluidText("Rises into place", mode: .word)
FluidTextTransition(isReady ? "Ready" : "Loading")
```

Pass `nil` to `RollingCounter` while data is loading. It shows a placeholder instead of a made-up number.

## Roadmap

- [ ] Now playing and media controls
- [ ] Volume and brightness display
- [ ] File shelf (drag files onto the notch)
- [ ] Calendar events
- [ ] Launch at login

## Credits

Created by **Evert Matthew Matias**.
Contact: [fanshi.dev@gmail.com](mailto:fanshi.dev@gmail.com)

## License

[MIT](LICENSE)
