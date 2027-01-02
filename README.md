<p align="center">
  <img src="Support/AppIcon-512.png" width="160" alt="Notchako: Unbothered Notch logo">
</p>

<h1 align="center">Notchako: Unbothered Notch</h1>

> Your notch, but effortlessly cool.

**Notchako** turns the notch on your MacBook into something useful, without slowing your Mac down.

Hover over the notch and it flows open: mid-motion it takes the shape of the shades from the logo (rounded lenses and a nose-bridge arch), then settles into a clean, straight-edged panel. It flows back into the notch the same way when you leave. Plug in your charger and a compact battery notification flows out of the notch. Check yourself in the built-in camera mirror. Numbers roll into place like an odometer, and text rises through a soft fade.

## Why Notchako?

- **Lightweight:** built in native Swift and SwiftUI, with no Electron or web views. It uses about 20 MB of memory and 0% CPU when idle (about 2% while the music bars are moving).
- **Fluid motion:** one shades-shaped outline that morphs between states with a soft squash and stretch. Separate springs for opening and closing, plus staggered content fades.
- **Event-driven where possible:** uses system notifications and on-demand activity. The scripted music player also checks periodically while running.
- **Accessible:** it respects macOS Reduce Motion, and screen readers announce real values instead of the animated frames in between.
- **Reusable motion system:** includes **FluidMotion**, a separate SwiftUI module for rolling counters and text reveals that you can use in your own apps.

## Features

| State | What it shows |
|---|---|
| **Collapsed** | Blends into the hardware notch |
| **Peek** | A compact, content-sized battery notification when charging or receiving a battery alert |
| **Music (closed)** | While music plays, the notch grows small "wings": album art on the left, bouncing bars on the right; music takes priority over charging activity |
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

Which apps it follows depends on the edition (see [Editions](#editions)):

- **GitHub build:** any app that shows up in macOS "Now Playing": Spotify, Apple Music, YouTube or Netflix in a browser, podcasts and more.
- **Mac App Store:** Apple Music and Spotify, through Apple's public scripting. This is the same in the App Store build that works with extensions.
- **Direct:** any app while the Browser Live Audio extension is installed and turned on; Apple Music and Spotify otherwise.

What the player shows:

- Album art (with the source app's icon), song title and artist
- Progress bar with elapsed and remaining time (drag it to jump around)
- Shuffle, previous, play/pause, next and repeat (off → all → one song)
- Bars that bounce to the beat. The sound your Mac plays is split into bass, low-mids, mids and highs. In the GitHub build and the Mac App Store build, Notchako listens itself, and the first time macOS asks for permission to record system audio. In the Direct edition and the App Store build that works with extensions, the levels come from the Browser Live Audio extension, which asks for that permission in its own name. Without permission or without the extension, the bars use a gentle built-in animation instead.
- The player takes its colour from the album art

### Sounds

Soft bubble pops when you hover the notch and its buttons, and when you click. In **Settings → Sounds** you can turn them off, change the volume, make the bubble bigger and deeper or smaller and higher, and choose pops for hover, clicks or both.

### Notifications

Small "peek" alerts slide out of the notch when:

- the charger is connected
- the battery is fully charged
- the battery drops to your low-battery level (default 20%)

Charging details fit the content, with an outline and fill that share the same dynamic battery colour when that option is enabled. Estimated time until full comes from macOS; the banner shows **Calculating…** while an estimate is unavailable and gives a late estimate a brief, bounded reading window before folding away. The optional compact charging indicator returns when music pauses or stops, if charging is still active below 100%. It folds at a reported 100%, while the optional full-charge notification remains tied to the system-confirmed state.

### Settings

Click the gear in the open notch and the settings pour out of the notch itself, in the same style. Click the gear again, or anywhere outside, to pour them back in.

- **General:** Launch at Login (macOS Login Items status; opt in explicitly and approve in System Settings if required), haptic feedback (a little tap when the notch opens and when Notchako starts; you feel it on a Force Touch trackpad), Quit Notchako, open/close delay, and the mirror: on/off, Tiny or Full style, tile shape (Circle, Squircle, Rounded, Square) and flip
- **Notch:** width, height, corner roundness, bounciness, animation speed, shadow
- **Music:** show now playing, show the wings while closed, bars (Live audio or Animated), colour from album art, app icon
- **Sounds:** on/off, volume, bubble size, pop on hover, pop on click, with Try it buttons
- **Alerts:** turn alerts and charging details on or off, choose the low-battery level and presentation duration, and use **Preview Charging Animation** to simulate the charging banner and late estimate without changing the Mac’s battery or power settings
- **About:** version and credits
- **Extensions** (Direct and the App Store build that works with extensions): one card per extension with what it does, its version and state, an on/off switch, a button for its own window and, when something is wrong, what to do about it

All settings save automatically.

### Privacy

**Local first.** Shelf references and app-owned copies, notes, widget layouts and settings stay on your Mac. There are no accounts, advertisements or developer analytics. The [Privacy Policy](https://notchako-website.vercel.app/privacy) is accessible from Settings → About.

The mirror uses camera permission for a live preview; it does not save photos or video. Turning off the mirror or closing it requests capture to stop. Calendar permission allows the widget to read upcoming events locally. Selecting an event opens Calendar.

The standalone Mac App Store and legacy builds analyze system audio in memory for music bars, with system permission. No audio recording is saved. Extension builds leave capture to the separately installed Browser Live Audio companion, which requires its own consent and permission. It shares band levels locally and, in Direct, also track details and artwork, not audio recordings.

The scripted Apple Music and Spotify player (Mac App Store builds and the Direct fallback) uses Automation permission. Spotify may supply an HTTPS cover-art address, which Notchako requests from the artwork provider. The provider receives ordinary network request information, including IP address and the requested artwork address. In Direct builds with the optional updater, manual update checks and explicitly enabled automatic checks contact GitHub. System profiling and automatic installation are disabled.

Optional companions have separate permissions and storage. Notchako exchanges the activity information needed to draw their UI over local IPC. NotchWho is experimental and Direct-only; the public release includes no recognition models, is not Face ID and cannot unlock macOS. Turning on an extension alone does not authorize capture. Use feature settings or macOS Privacy & Security to change permissions. Remove notes or clear shelf items to remove app-owned content; original files outside the shelf are not deleted.

Macs without a notch (or external displays) get a drawn notch at the top centre of the screen.

## Editions

Notchako is built in four editions from the same source. The edition is chosen when it is compiled, so code an edition does not use is not in its app at all.

| Edition | How to build it | Now playing | Music bars | Extensions |
|---|---|---|---|---|
| GitHub build | `scripts/bundle.sh` | Any app, through the bundled helper | Listens itself | No |
| Mac App Store | `scripts/appstore.sh` | Apple Music and Spotify | Listens itself | No |
| App Store with extensions | `scripts/appstore-companions.sh` | Apple Music and Spotify | Browser Live Audio | Browser Live Audio only |
| Direct | `scripts/direct.sh` | Any app with Browser Live Audio, else Apple Music and Spotify | Browser Live Audio | Browser Live Audio and NotchWho (experimental) |

The App Store build with extensions is not submitted yet; the Mac App Store build stays as it is until that is decided. [Distribution/README.md](Distribution/README.md) has every build command and option.

## Extensions

Small notch. Endless possibilities. Install only what you need.

Optional, heavier features live in separate companion apps from the separate Notchako-Extensions repository. Each one is its own app with its own download, version, permissions and data. Installing one never installs or starts another, and Notchako works fully without any of them.

- **Browser Live Audio** listens to what your Mac plays and sends Notchako four band levels for the bars. In Direct it also tells Notchako what is playing in any app, browsers included.
- **NotchWho** (Direct only, experimental) is an on-device face check with a mascot that Notchako shows below the notch. It never unlocks your Mac and never replaces Touch ID or your password.

Install an extension like any Mac app, then turn it on in **Settings → Extensions**. Notchako starts it in the background only while it is needed and lets it quit afterwards. With no extension installed or turned on, Notchako starts nothing, opens no connection and runs no timer for them. More on how the host side works is in [docs/extensions.md](docs/extensions.md).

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

This builds the sandboxed version for the Mac App Store. It runs on Apple silicon and Intel and uses only public Apple APIs, so music comes from Apple Music and Spotify instead of every app. Run it without settings to get a test build for your own Mac. The public script builds and verifies locally; account-specific distribution and submission are owner-managed outside the public repository. See [Support/AppStore/README.md](Support/AppStore/README.md) for build and edition boundaries.

### Direct and App Store with extensions

```bash
scripts/direct.sh --native
scripts/appstore-companions.sh --native
```

Both expect the Notchako-Extensions repository next to this one, because they compile its shared SDK (NotchakoExtensionKit). Without a signing identity they make ad-hoc signed test builds for your own Mac. See [Distribution/README.md](Distribution/README.md) for signing, output folders and the other options.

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

Developer labs and screenshot generation are compiled only in Debug builds; release applications do not contain these commands. Fixtures use separate demo data and do not open the live shelf, extensions or capture sessions.

```bash
swift build -c debug
# Interactive demo of every animation, with replay buttons
.build/debug/Notchako --motion-lab

# Render frozen animation frames as PNG files using isolated demo data
.build/debug/Notchako --snapshot ./frames
```

## Tests

```bash
swift test                                                        # GitHub build
NOTCHAKO_EDITION=appstore swift test                              # Mac App Store
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift test   # App Store with extensions
NOTCHAKO_EDITION=direct swift test                                # Direct
python3 Distribution/test_configuration.py                        # what each edition compiles and links
```

Give each edition its own `--scratch-path` so their build files do not mix.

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
│   ├── AudioVisualizer.swift  Beat-synced bars (4 frequency bands) and their fallback motion
│   ├── AudioLevelTap.swift    GitHub and App Store versions: listens to system audio for the bars
│   ├── ExtensionHost/         Direct and App Store with extensions: finds, trusts and talks to companion apps
│   ├── Settings/Extensions/   The Extensions page and its cards
│   ├── UI/ExtensionActivities/  What companions can ask the notch to show (the NotchWho mascot)
│   ├── MusicViews.swift       Music player and the closed-notch "wings"
│   ├── Layouts.swift          Widget options, layout profiles and saving
│   ├── Notako.swift           Notako colours, Tako logo and note parsing
│   ├── Widgets.swift          Clock, calendar, notes and app shortcut widgets, edit mode
│   ├── Shelf.swift            Shelf storage: drops, thumbnails, open/reveal/copy
│   ├── ShelfView.swift        Shelf page, tray button and drag in/out
│   ├── LoginItem.swift        Launch at Login (macOS Login Items status)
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
├── Info.plist             App identity, version, category and permission messages (GitHub and App Store)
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
├── appstore.sh            Builds and verifies the Mac App Store version (no upload)
├── appstore-companions.sh Builds the App Store version that works with extensions (never uploads)
├── direct.sh              Builds and packages the Direct edition
├── appstore-screenshots.swift  Makes 2880×1800 App Store screenshots
├── build-adapter.sh       Builds the Now Playing helper framework
└── make-icon.swift        Regenerates the icon files from Logo.png
Configuration/             Identity, entitlements and build settings of Direct and App Store with extensions
Distribution/              Edition build guide and build-graph checks
docs/                      How the host side of extensions works
Tests/
├── FluidMotionTests/      Number accuracy, carries and easing tests
└── NotchakoTests/         Settings, notch sizing, battery alert, music, shelf and extension tests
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
