# Publishing Notchako on the Mac App Store

Everything here is for the **Mac App Store version**. The GitHub version
(`scripts/bundle.sh`) is unchanged.

## How the App Store version differs

| | GitHub version | Mac App Store version |
| --- | --- | --- |
| Build | `scripts/bundle.sh` | `scripts/appstore.sh` |
| App Sandbox | Off | On (`Notchako.entitlements`) |
| Now Playing | Any app, including browsers (MediaRemote helper) | Apple Music and Spotify (Apple Events, public API) |
| Privacy manifest | — | `PrivacyInfo.xcprivacy` |
| Chips | Apple silicon | Apple silicon + Intel |

Apple rejects apps that use private frameworks, so the App Store version
leaves out the MediaRemote helper. The "Live audio" bars still work in both
versions, because they use the public system audio tap.

## Files

- `Notchako.entitlements`: what the sandboxed app may use, with a reason for each.
- `PrivacyInfo.xcprivacy`: Apple's privacy manifest (no tracking, no data collected).
- `../Info.plist`: shared by both versions. It holds the version, the category, the export
  compliance answer and the permission messages.
- `../../scripts/appstore.sh`: builds, signs and packages the App Store version.
- `../../scripts/appstore-screenshots.swift`: converts Mac screenshots to the 2880×1800 size
  Apple accepts.

## Steps

### 1. Join the Apple Developer Program
Go to <https://developer.apple.com/programs/enroll/> (US$99 a year). Approval can take a day
or two. Your **Team ID** (10 characters) is on <https://developer.apple.com/account> under
Membership details.

### 2. Create the certificates (once)
In Xcode, go to **Settings → Accounts**, choose your Apple ID, then **Manage Certificates → +**:
- **Apple Distribution** (signs the app)
- **Mac Installer Distribution** (signs the upload package)

To check them, run `security find-identity -v`. You should see both names.

### 3. Register the bundle ID (once)
Go to <https://developer.apple.com/account/resources/identifiers> and choose **+ → App IDs →
App**.
- **Bundle ID (explicit):** `dev.fnsh.notchako`. This must match `Support/Info.plist`
  and can never change after the app is created.
- No extra capabilities are needed.

### 4. Create the provisioning profile (once)
Go to <https://developer.apple.com/account/resources/profiles> and choose **+ → Mac App Store
Connect**. Pick the App ID and your Apple Distribution certificate, then download the
`.provisionprofile` file.

### 5. Create the app in App Store Connect (once)
Go to <https://appstoreconnect.apple.com> and choose **Apps → + → New App**.
- **Platform:** macOS
- **Name:** Notchako: Unbothered Notch
- **Primary language:** English (U.S.)
- **Bundle ID:** `dev.fnsh.notchako`
- **SKU:** `notchako-mac`
- **User access:** Full access

### 6. Build and upload
```bash
TEAM_ID=ABCDE12345 \
APP_IDENTITY="Apple Distribution: Your Name (ABCDE12345)" \
INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Your Name (ABCDE12345)" \
PROFILE=~/Downloads/Notchako_Mac_App_Store.provisionprofile \
scripts/appstore.sh
```
Then open Apple's free **Transporter** app (Mac App Store), sign in, and drag in
`build/AppStore/Notchako.pkg`. Wait for the "processing" email (about 10 to 30 minutes).

#### Faster: one command for every release
1. In App Store Connect, go to **Users and Access → Integrations → App Store Connect API**
   and choose **+**. Give the key the **App Manager** role, then download `AuthKey_XXXXXXXXXX.p8`
   (you can only download it once).
2. Move it to `~/.appstoreconnect/private_keys/`, outside the repo.
3. Create `~/.appstoreconnect/notchako.env`:
   ```bash
   TEAM_ID=ABCDE12345
   APP_IDENTITY="Apple Distribution: Your Name (ABCDE12345)"
   INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Your Name (ABCDE12345)"
   PROFILE="$HOME/.appstoreconnect/Notchako_Mac_App_Store.provisionprofile"
   API_KEY=XXXXXXXXXX
   API_ISSUER=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
   ```
4. From now on, every release is:
   ```bash
   scripts/appstore.sh --upload
   ```
   It raises the build number, builds, signs, checks the package with Apple, uploads it, and
   waits until processing is done. There's no Transporter and no waiting for the email. Commit
   `Support/Info.plist` afterwards so the new build number is saved.

Done by hand instead, for every new upload, raise `CFBundleVersion` in `Support/Info.plist` (1 → 2 → 3…).
For a new public version, also raise `CFBundleShortVersionString` (1.0.0 → 1.1.0).

### 7. Screenshots
Make the six 2880×1800 screenshots (00-main is the title image) from the real notch views (demo content only, nothing personal):
```bash
swift build && .build/debug/Notchako --store-screenshots build/AppStore/Screenshots
```
Drag the files from `build/AppStore/Screenshots/` into the Mac box in App Store Connect, in order.
You can also use your own Cmd+Shift+3 screenshots:
`swift scripts/appstore-screenshots.swift ~/Desktop/Screenshot*.png`

### 8. Fill in the listing, then submit
Use the text below. Then go to **App Review → Add for Review → Submit**.

---

## Listing text (copy and paste)

**Name** (30 max)
```
Notchako: Unbothered Notch
```

**Subtitle** (30 max)
```
Your notch, effortlessly cool
```
(The app was renamed from "Notchalant" to Notchako because another Mac notch app already uses that
name. The bundle ID moved to `dev.fnsh.notchako` too.)

**Promotional text** (170 max)
```
Widgets, music, a file shelf and AirDrop, right in your Mac's notch. Fluid, customizable and private: nothing leaves your Mac.
```

**Description**
```
Notchako turns the notch on your MacBook into a fluid, customizable home for the things you use all day. Hover over the notch and it opens. Move away and it melts back into the hardware.

WIDGETS YOU ARRANGE
• Clock, now playing, calendar, notes and app shortcuts
• Drag them around, resize them, and the notch flows to fit
• Choose how the time and date look

LAYOUT PROFILES
• Save different layouts, like Default and Focus
• Switch between them in a click

FILE SHELF
• Drop files, images, links or text on the notch
• Drag them back out whole, or click to open
• They stay after a restart

AIRDROP ZONE
• Drop anything on the AirDrop box and send it to your iPhone or a friend

MUSIC THAT DANCES
• See what's playing in Apple Music or Spotify
• Play, pause, skip, seek, shuffle and repeat from the notch
• Bars that bounce to the real beat

MIRROR
• A camera button that opens a live mirror, so you can check yourself before a call

FLUID MOTION
• One liquid shape with squash and stretch, continuous corners and springs you can tune
• Soft bubble pops when you hover and click, or turn them off

LOCAL FIRST AND PRIVATE
• No accounts, no analytics, no ads
• Your layouts, notes and shelf stay on your Mac
• Camera, calendar and music access are only used on your Mac, and only for the features you turn on

FEATHERWEIGHT
• Native Swift, no web views
• Uses very little memory, and almost no CPU when idle

Works on Macs with a notch. On other displays, Notchako appears at the top center of the screen.
```

**Keywords** (100 max, no spaces after commas)
```
notch,menu bar,widgets,music,now playing,shelf,airdrop,calendar,clock,mirror,island,productivity
```

**URLs**
- **Support URL:** `https://notchako-website.vercel.app/support`
- **Marketing URL:** `https://notchako-website.vercel.app`
- **Privacy Policy URL:** `https://notchako-website.vercel.app/privacy`

**Category:** Primary **Utilities**, secondary **Productivity**

**Copyright:** `2026 Evert Matthew Matias`

**Price:** Free (Pricing and Availability)

**Age rating:** answer **None / No** to every question. The result is **4+**.

**App Privacy:** choose **"No, we do not collect data from this app."** The result is
**Data Not Collected**. Everything stays on the Mac, and there are no analytics or accounts.
(Spotify album art is downloaded straight from Spotify's servers and is not sent to us.)

**Export compliance:** handled by `ITSAppUsesNonExemptEncryption = NO` in Info.plist, so App
Store Connect won't ask.

**App Review: sign-in required:** No.

**App Review notes**
```
Notchako is a menu-bar-style utility that lives in the MacBook notch (no Dock icon). To use it, move the pointer to the notch at the top center of the screen and it opens. On displays without a notch it appears at the top center of the main screen. Settings and "Quit Notchako" are under the gear icon in the open notch.

Permissions, each only requested when the user uses that feature:
• Camera: the Mirror button shows a live preview in the notch. Nothing is recorded or saved.
• Calendars: the optional Calendar widget shows upcoming events.
• Apple Events (com.apple.Music, com.spotify.client): shows the current song and lets the user play/pause, skip, seek, shuffle and repeat from the notch. We use a temporary exception for Spotify because it does not publish scripting access groups. Notchako only sends events to these apps while they are already running and never launches them.
• Audio capture: the optional "Live audio" mode makes the music bars follow the beat. Audio is analysed in memory and never recorded or saved.
• Network (client): only used to download Spotify album artwork for the song currently playing.

No account is needed. No data is collected or sent to us.
```
