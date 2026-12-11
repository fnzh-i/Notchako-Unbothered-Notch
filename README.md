<p align="center">
  <img src="Support/AppIcon-512.png" width="160" alt="Notchako: Unbothered Notch logo">
</p>

<h1 align="center">Notchako: Unbothered Notch</h1>

> Your notch, but effortlessly cool.

**Notchako** turns the notch on your MacBook into something useful, without slowing your Mac down.

Hover over the notch and it flows open: mid-motion it takes the shape of the shades from the logo (rounded lenses and a nose-bridge arch), then settles into a clean, straight-edged panel. It flows back into the notch the same way when you leave. Plug in your charger and a battery indicator slides out from the sides. Check yourself in the built-in camera mirror. Numbers roll into place like an odometer, and text rises through a soft fade.

## Why Notchako?

- **Lightweight:** built in native Swift and SwiftUI, with no Electron or web views. It uses about 20 MB of memory and 0% CPU when idle (about 2% while the music bars are moving).
- **Fluid motion:** one shades-shaped outline that morphs between states with a soft squash and stretch. Separate springs for opening and closing, plus staggered content fades.
- **Event-driven:** it only does work when something actually happens, so nothing checks in the background on a timer.
- **Accessible:** it respects macOS Reduce Motion, and screen readers announce real values instead of the animated frames in between.
- **Reusable motion system:** includes **FluidMotion**, a separate SwiftUI module for rolling counters and text reveals that you can use in your own apps.

## Features

| State | What it shows |
|---|---|
| **Collapsed** | Blends into the hardware notch |
| **Peek** | Slides out sideways when you plug in your charger |
| **Music (closed)** | While music plays, the notch grows small "wings": album art on the left, bouncing bars on the right |
| **Expanded** (on hover) | Your widgets (clock, now playing, calendar, notes, app shortcuts) and battery, plus Home, Shelf, Customize, Mirror and Settings buttons along the top (the one you are on shows a filled icon) |
| **Mirror** | A live camera preview, so you can check yourself before a call. By default a camera icon sits next to the gear; click it and the notch grows while the button pours down into a live mirror tile (press the slashed camera next to the gear to turn it off); you can switch to a full-size mirror instead |

### Widgets and layouts

The home page is made of widgets you arrange yourself. The notch flows to fit whatever you put in it.

- **Clock:** four styles (Classic, Stacked, Compact, Minimal), 12 or 24-hour time, optional seconds, and four date formats
- **Now Playing:** the music player. It hides itself when nothing is playing
- **Calendar:** today's date and your next events (and tomorrow's, if you like). Click an event to open it in Calendar
- **Notes:** styled after [Notako](https://apps.apple.com/app/id6806778468), with Tako peeking in the corner. The first line is the title and #tags become pills. Click to type straight into the notch; it saves as you type
- **App Shortcuts:** your favourite apps, one click to open. Add apps with the + tile, right-click one to remove it
- **Customize:** press the Customize button in the top strip. The widgets wiggle; drag them to reorder, use − to remove, ••• for size (Small, Medium, Large) and options, and **Add Widget** for more. Press **Done** or click anywhere else to finish
- **Profiles:** save different layouts (it starts with *Default* and *Focus*) and switch between them from the profile menu in Customize, or by right-clicking the Customize button. You can create, duplicate, rename and delete profiles. Everything is saved automatically

### Shelf

Drag anything onto the notch (files, folders, images from a web page, links or text) and it opens straight into the shelf. Things stay there, even after a restart, until you remove them.

- **Click** an item to open it in its app (images open in Preview, and so on)
- **Stays put:** items are still there after you quit the app or restart your Mac. If you rename or move a file, the shelf follows it. Things dropped from temporary places (like a screenshot preview or an email attachment) are copied somewhere safe first, since macOS clears those places out
- **Scroll** by dragging the shelf left or right (it glides a little when you flick), with the scroll bar, or by swiping on the trackpad
- **Drag it back out** (pull an item up or down out of the row) to drop the full original file anywhere: Finder, Mail, Slack, a browser upload…
- **Right-click** for Open, Show in Finder, Copy and Remove
- Hover an item and click ✕ to remove it, or use 🗑 to clear the shelf
- **AirDrop:** drop anything on the AirDrop box at the right of the shelf and the AirDrop window opens, ready to send. Click the box to AirDrop everything on the shelf at once
- Open it any time with the tray button next to Home

Files you drop stay where they are; the shelf only remembers them, and removing one never deletes your file. Images, links and text that aren't files yet are saved in `~/Library/Application Support/Notchako/Shelf` and deleted when you remove them.

### Music player

Works with any app that shows up in macOS "Now Playing": Spotify, Apple Music, YouTube or Netflix in a browser, podcasts and more.

- Album art (with the source app's icon), song title and artist
- Progress bar with elapsed and remaining time (drag it to jump around)
- Shuffle, previous, play/pause, next and repeat (off → all → one song)
- Bars that bounce to the beat. Notchako listens to your Mac's sound output and splits it into bass, low-mids, mids and highs. The first time, macOS asks for permission to record system audio. If you say no, the bars use a gentle built-in animation instead.
- The player takes its colour from the album art

### Sounds

Soft bubble pops when you hover the notch and its buttons, and when you click. In **Settings → Sounds** you can turn them off, change the volume, make the bubble bigger and deeper or smaller and higher, and choose pops for hover, clicks or both.

### Notifications

Small "peek" alerts slide out of the notch when:

- the charger is connected
- the battery is fully charged
- the battery drops to your low-battery level (default 20%)

### Settings

Click the gear in the open notch and the settings pour out of the notch itself, in the same style. Click the gear again, or anywhere outside, to pour them back in.

- **General:** open at login, haptic feedback (a little tap when the notch opens and when Notchako starts; you feel it on a Force Touch trackpad), Quit Notchako, open/close delay, and the mirror: on/off, Tiny or Full style, tile shape (Circle, Squircle, Rounded, Square) and flip
- **Notch:** width, height, corner roundness, bounciness, animation speed, shadow
- **Music:** show now playing, show the wings while closed, bars (Live audio or Animated), colour from album art, app icon
- **Sounds:** on/off, volume, bubble size, pop on hover, pop on click, with Try it buttons
- **Alerts:** turn each alert on or off, set the low-battery level and how long alerts stay on screen, and try each one
- **About:** version and credits

All settings save automatically.

### Privacy

**Local first.** Everything Notchako keeps (your shelf, notes, widget layouts and settings) is stored on your Mac only. There are no accounts, no analytics and no tracking, and Notchako never collects or sends any of your data.

The camera only runs while a mirror is showing the live preview, and stops the moment you turn it off or the notch closes. Video is shown on screen only: nothing is recorded, saved or sent anywhere.

The calendar widget asks for calendar access the first time you use it. Events are read on your Mac only and never sent anywhere.

For the music bars, sound is analysed in memory a split second at a time and thrown away. It only runs while the bars are on screen and music is playing. Nothing is recorded, saved or sent anywhere.

Macs without a notch (or external displays) get a drawn notch at the top centre of the screen.

## Requirements

- macOS 15 or later
- Xcode 16 or later (or the Swift 6 toolchain)

## Build and run

### As a real Mac app (recommended)

```bash
git clone https://github.com/fnzh-i/Notchako-Unbothered-Notch.git
cd Notchako-Unbothered-Notch
./scripts/bundle.sh
open build/Notchako.app
```

You can drag `build/Notchako.app` into your Applications folder. The first time you open the mirror, macOS asks for camera permission. The first time music plays, it asks for permission to record system audio (used only for the bouncing bars).

### Mac App Store version

```bash
./scripts/appstore.sh
open build/AppStore/Notchako.app
```

This builds the sandboxed version for the Mac App Store. It runs on Apple silicon and Intel and uses only public Apple APIs, so music comes from Apple Music and Spotify instead of every app. Run it without settings to get a test build for your own Mac. With your Apple Developer signing details, it also makes the `.pkg` to upload. See [Support/AppStore/README.md](Support/AppStore/README.md) for the full guide and the ready-to-paste App Store listing.

### Straight from the terminal (for development)

```bash
swift build -c release
.build/release/Notchako &
```

When run this way, macOS asks for camera permission on behalf of your terminal app instead of Notchako. For the music player, run `./scripts/build-adapter.sh` once first.

To stop it, open Settings in the notch and click Quit Notchako, or run:

```bash
pkill Notchako
```

## Developer tools

```bash
# Interactive demo of every animation, with replay buttons
.build/release/Notchako --motion-lab

# Render frozen animation frames as PNG files
.build/release/Notchako --snapshot ./frames
```

## Tests

```bash
swift test
```

> **iCloud note:** if the project sits in an iCloud-synced folder (like `~/Documents`), code signing of the test bundle can fail because iCloud adds hidden file tags. Build the tests outside iCloud instead:
>
> ```bash
> swift test --scratch-path ~/Library/Caches/Notchako-build
> ```

## Project structure

```
Sources/
├── Notchako/            The app
│   ├── main.swift             App startup (no Dock icon)
│   ├── NotchPanel.swift       Transparent window over the notch + hover detection
│   ├── LiquidNotch.swift      The shades-shaped notch and its squash-and-stretch
│   ├── NotchShape.swift       Plain notch outline (used when Reduce Motion is on)
│   ├── NotchModel.swift       States and all spring/motion tuning
│   ├── NotchView.swift        What each state shows
│   ├── BatteryMonitor.swift   Push-based battery updates
│   ├── Camera.swift           Camera mirror (runs only while visible)
│   ├── NowPlaying.swift       "Now Playing" model and controls (shared)
│   ├── NowPlayingAdapter.swift  GitHub version: any app, via the MediaRemote helper
│   ├── NowPlayingScripted.swift App Store version: Apple Music and Spotify, via Apple Events
│   ├── AudioVisualizer.swift  Beat-synced bars (system audio → 4 frequency bands)
│   ├── MusicViews.swift       Music player and the closed-notch "wings"
│   ├── Layouts.swift          Widget options, layout profiles and saving
│   ├── Notako.swift           Notako colours, Tako logo and note parsing
│   ├── Widgets.swift          Clock, calendar, notes and app shortcut widgets, edit mode
│   ├── Shelf.swift            Shelf storage: drops, thumbnails, open/reveal/copy
│   ├── ShelfView.swift        Shelf page, tray button and drag in/out
│   ├── LoginItem.swift        "Open at login" (macOS Login Items)
│   ├── AirDrop.swift          Sends files with AirDrop
│   ├── Sounds.swift           Hover and click pops
│   ├── Preferences.swift      Saved user settings
│   ├── SettingsView.swift     In-notch settings and custom liquid controls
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
├── Info.plist             App identity, version, category and permission messages
├── AppStore/              Mac App Store sandbox rules, privacy manifest and publishing guide
├── Sounds/                Hover and click pop sounds (built into the app)
├── Notako/                Tako logo (SVG, built into the app)
├── Logo.png               Original logo artwork
├── AppIcon.icns           App icon (generated)
├── AppIcon-512.png        README logo (generated)
└── Logo-256.png           Logo built into the app binary (generated)
Vendor/
└── mediaremote-adapter/   Now Playing helper (BSD-3 licence, see below)
scripts/
├── bundle.sh              Builds Notchako.app (GitHub version)
├── appstore.sh            Builds, signs and packages the Mac App Store version
├── appstore-screenshots.swift  Makes 2880×1800 App Store screenshots
├── build-adapter.sh       Builds the Now Playing helper framework
└── make-icon.swift        Regenerates the icon files from Logo.png
Tests/
├── FluidMotionTests/      Number accuracy, carries and easing tests
└── NotchakoTests/       Settings, notch sizing, battery alert, music and shelf tests
```

## Tuning the feel

Most of the feel can be changed in **Settings → Notch**. The default values live in `Sources/Notchako/Preferences.swift` (`enum Defaults`), and the springs are built in `NotchModel.swift`.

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

- [x] Now playing and media controls
- [ ] Volume and brightness display
- [x] File shelf (drag files onto the notch)
- [x] Calendar events
- [x] Custom widget layouts and profiles
- [x] Launch at login

## Credits

Created by **Evert Matthew Matias**.
Contact: [fanshi.dev@gmail.com](mailto:fanshi.dev@gmail.com)

The Notes widget is styled after **Notako**, a smart action tracker for iPhone and iPad. If you'd like to try it, [get Notako on the App Store](https://apps.apple.com/app/id6806778468).

## License

[MIT](LICENSE)

Notchako includes [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) by Jonas van den Berg, under the BSD 3-Clause licence (see `Vendor/mediaremote-adapter/LICENSE`). It's what lets Notchako see what's playing on macOS 15.4 and later.
