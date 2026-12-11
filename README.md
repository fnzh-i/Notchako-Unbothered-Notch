# Notchalant

> Your notch, but effortlessly cool.

**Notchalant** turns the notch on your MacBook into something useful, without slowing your Mac down.

Hover over the notch and it springs open with fluid, bouncy motion. Plug in your charger and a battery indicator slides out from the sides. Numbers roll into place like an odometer, and text rises through a soft fade.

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
| **Expanded** (on hover) | Clock, date and battery, with a quit button |

Macs without a notch (or external displays) get a drawn notch at the top centre of the screen.

## Requirements

- macOS 15 or later
- Xcode 16 or later (or the Swift 6 toolchain)

## Build and run

```bash
git clone https://github.com/fnzh-i/Notchalant.git
cd Notchalant
swift build -c release
.build/release/Notchalant &
```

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
│   └── MotionLab.swift        Developer-only demo and snapshot tools
└── FluidMotion/           Reusable motion module
    ├── FluidMotionConfig.swift    Central timing, easing and mask settings
    ├── RollingCounter.swift       Odometer-style numbers
    ├── ReelMath.swift             Digit and carry math (unit tested)
    ├── FluidText.swift            Character / word / line / block reveals
    ├── FluidTextTransition.swift  Animated text replacement
    └── SoftEdgeMask.swift         Soft top/bottom fade mask
Tests/
└── FluidMotionTests/      Number accuracy, carries and easing tests
```

## Tuning the feel

All the spring settings for the notch are in `Sources/Notchalant/NotchModel.swift` (`enum Motion`):

- `response`: how fast it moves (smaller is faster)
- `dampingFraction`: how much it bounces (lower means more bounce)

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

## License

[MIT](LICENSE)
