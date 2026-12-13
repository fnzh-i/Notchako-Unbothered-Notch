# Extensions: the host side

Notchako talks to optional companion apps ("extensions") in two editions:
Direct, and the App Store build that works with extensions. The GitHub build and
the Mac App Store build contain none of this code. The agreed design is
`Documentation/architecture.md` in the Notchako-Extensions repository; this page
describes how this repository follows it.

## What each edition knows

| | App Store with extensions | Direct |
|---|---|---|
| Extensions on the page | Browser Live Audio | NotchWho, Browser Live Audio |
| What Browser Live Audio feeds | Band levels for the bars | Band levels, and what is playing in any app |
| Now playing | Apple Music and Spotify, exactly as in the Mac App Store build | Browser Live Audio while it is connected, Apple Music and Spotify otherwise |
| NotchWho mascot | Not compiled in | Shown below the notch while a check runs |

In the App Store build with extensions, Notchako never subscribes to Browser
Live Audio's now playing and does not even accept those messages: the topics
are left out of what the connection accepts (`ExtensionHost.eventTopics`). The
companion is wanted only while the bars want live levels.

## Code

| Path (under `Sources/Notchako`) | What it does |
|---|---|
| `ExtensionHost/ExtensionHost.swift` | The allow-list of the edition, on/off choices, routing of events to the clients, the activity coordinator. |
| `ExtensionHost/Backend/` | Finds approved apps, checks their signatures, starts them only while needed, and talks to them through the kit. |
| `ExtensionHost/ActivityCoordinator/` | Decides which companion activity the notch shows. |
| `ExtensionHost/LiveAudio/` | Browser Live Audio: levels for the bars; in Direct also now playing. |
| `ExtensionHost/NotchWho/` | NotchWho (Direct only): test, setup and permission clicks, the mascot's phases. |
| `Settings/Extensions/` | The Extensions page and the facts behind each card. |
| `UI/ExtensionActivities/NotchWho/` | The mascot (Direct only). |

## The Extensions page

Each card shows the extension's name, its description (from the installed app's
`manifest.json`, otherwise the host's own text), its version once installed, its
state, an on/off switch and a button for the companion's own window ("Settings…",
for NotchWho "Open NotchWho…" or "Set Up…"). A missing permission replaces the
state with what is missing and adds a button that lets the companion ask for it.
When something is wrong, a short line says what happened and what to do, for
example when another app answered on the extension's connection.

NotchWho's card also has "Test", which starts one check; the mascot then shows in
the notch, and the card offers "Stop" while it runs.

Every button acts only on a click. Turning an extension on never opens a
permission prompt, the camera or audio capture.

## How long a companion stays running

- Browser Live Audio: while it is turned on and the bars want live levels (in
  Direct also while now playing is shown).
- NotchWho, after "Test": until its check has begun and ended, then 10 more
  seconds. If the check has not begun 30 seconds after the click, Notchako lets
  go, so a companion that never starts cannot keep it waiting.
- NotchWho, after a window button: until it connected (so the command arrives),
  then 10 more seconds; at most 30 seconds when it never connects.
- NotchWho, after a permission button: until it reports the answer, at most
  60 seconds, then 10 more seconds. The user can take their time at the macOS
  prompt.

## Limits on what a companion can send

- Activities: at most 4 at a time per extension. NotchWho's last at most 60
  seconds between renewals, Browser Live Audio's bars at most 60 seconds (it asks
  for 30 and renews every 20).
- Messages: a known message whose body does not decode or validate is counted
  against the connection; after three, the connection ends and the card says the
  extension sent messages Notchako could not use.

## Tests

The extension tests compile only in the two editions with extensions:

```bash
NOTCHAKO_EDITION=direct swift test --scratch-path <scratch folder>
NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift test --scratch-path <scratch folder>
```

None of them starts a real companion, camera or audio capture. Setting
`NOTCHAKO_PANE_RENDER_DIR` makes the page tests also write offscreen renders of
the Extensions page as PNG files. The cross-process checks with real companion
processes run from `Distribution/e2e.sh` in the Notchako-Extensions repository.
