# Direct release updater (owner-managed, opt-in until configured)

This is exclusively for the Developer ID signed universal **Notchako Direct**
(`dev.fnsh.notchako.direct`). It is intentionally absent from the App Store,
App Store companions, and historical non-store graphs. Their identity, privacy
manifest and distribution are not modified. The historical GitHub v1.0.0
requires a manual migration to the first signed Direct bootstrap because it has
a different bundle identity and no built-in updater.

Sparkle 2.11.0 is pinned to its upstream SwiftPM binary archive with SHA-256
`f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15`.
The package manifest and standalone bundler both verify the archive; the
verifier tightly scopes the exact upstream framework inventory, symlinks,
resource hashes and three universal signed Mach-O payloads. The optional XPC
services are not used in unsandboxed Direct and are trimmed per upstream docs.
No library-validation exception is added. Editions built without valid update
configuration have no Sparkle dependency and do not poll a feed.

## One-time provisioning (owner approval required)

1. Choose a stable HTTPS appcast endpoint for Direct only. Allowed endpoints
   are the project's `direct-updates/appcast.xml` branch, the project's latest
   GitHub release `appcast.xml`, or the project's GitHub Pages appcast.
   Provision the endpoint intentionally before shipping; no fake feed is allowed.
2. On the trusted Mac, download the **official pinned** SwiftPM binary ZIP
   from `https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip`.
   Verify the SHA above before unpacking or executing its tools.
3. With specific owner approval, run its `bin/generate_keys --account dev.fnsh.notchako.direct`
   **once**. Sparkle saves the private signing key in the login Keychain. Only
   the displayed public key is copied into release configuration. Keep the
   private key in Keychain; never export it, log it, include it in any plist,
   GitHub secret, source repo, archive, or appcast. Future release signing uses
   the same named Keychain account. Have an owner-approved recovery plan before
   distribution: a permanently strict signed feed cannot automatically recover
   after losing the EdDSA private key.
4. For a signed universal Direct release, set the two public variables
   `NOTCHAKO_UPDATE_PUBLIC_KEY` and `NOTCHAKO_UPDATE_FEED_URL` along with the
   existing Developer ID identity, Team ID, and pinned extension SDK revision.
   Run `scripts/direct.sh` as usual. Missing both values produces the prior
   updater-free package. A partially specified/malformed configuration or an
   ad-hoc/native/debug updater build fails closed. Source Info.plists and Store
   packaging are not modified; the generated Direct plist is embedded identically
   in both executable and app.

## Owner-only release and appcast preparation

Release numbering: next public feature release is a new minor version, build
number and display SemVer must both strictly increase; e.g. 1.2.0 with the next unused build number. Use
a clean, deliberate commit and the established Direct release verifier. Do not
publish an ad-hoc or development build.

After building and signing, notarize the new app with the owner's established
Apple workflow. Staple its accepted ticket, verify codesign, Gatekeeper, and
the stapled ticket, then produce a fresh ZIP containing only
`Notchako Direct.app`, preserving its internal framework links. Keep the exact
archive bytes; do not re-zip or modify after signing the update.

Use a fresh private owner staging directory with the **final** ZIP renamed
`Notchako-Direct-<VERSION>.zip` and optional release notes with matching base
name, e.g. `Notchako-Direct-1.2.0.md`. Do not include companions, packages,
other apps or delta archives. Read the existing public key with
`bin/generate_keys --account dev.fnsh.notchako.direct -p` and compare it to the
signed app's `SUPublicEDKey` (never invoke automatic key creation as a release
step). Confirm the new ZIP hash matches the readback-verified archive.

From the official checksum-verified Sparkle distribution, run this manually
after release authorization (VERSION and BUILD are placeholders for the actual
signed app, not instructions to generate a new release now):

```sh
bin/generate_appcast --account dev.fnsh.notchako.direct \\
  --maximum-versions 1 --maximum-deltas 0 --embed-release-notes \\
  --download-url-prefix "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v${VERSION}/" \\
  /absolute/path/to/private-owner-staging
```

The tool signs the archive and the appcast using the existing Keychain key. The feed must contain exactly one `sparkle:bundleIdentifier` at the channel level with `dev.fnsh.notchako.direct`; the host enforces this through Sparkle’s signed-feed policy.
Validate the exact generated appcast scope with
`python3 Distribution/validate_direct_appcast.py "$STAGE/appcast.xml" "$STAGE/Notchako-Direct-$VERSION.zip" "$VERSION" "$BUILD"`.
This prints only an **archive signature**, not a key. Separately verify both
files: use `bin/sign_update --account dev.fnsh.notchako.direct --verify "$STAGE/appcast.xml"`
and `bin/sign_update --account dev.fnsh.notchako.direct --verify "$ZIP" "$ARCHIVE_SIGNATURE"`
using the same pinned tools. Do not modify generated XML or ZIP after signing.

Once the owner authorizes publication, place the ZIP under its exact immutable
version-tagged GitHub release URL (enable GitHub immutable releases policy
where appropriate). Check the downloaded bytes match. Publish the signed appcast
to the configured stable feed only once the archive is retrievable; never serve
an unsigned or incomplete feed. If that endpoint is latest-release appcast,
stage both assets on a GitHub draft release and publish atomically; ensure no
subsequent "latest" release omits a signed feed. No publication is performed by
Notchako or the packaging script. For rollback publish a new higher build;
never bypass verification or downgrade.

## App behavior and tests

- Sparkle never runs in developer mode, unconfigured packages, or other editions.
- Automatic checks are opt-in via About. Manual Check for Updates always works
  when configured and Sparkle can check. Automatic downloading and installation
  are disabled by the signed plist policy.
- Only a validated signed feed and newer numeric build, strictly newer stable display version,
  exact version-tagged HTTPS ZIP URL, regular application installation type, and
  reasonable archive size are accepted. The small black nonactivating reminder
  appears after Sparkle selects a valid update; Update opens Sparkle's trusted UI
  for user consent, download, progress, install and relaunch. Later leaves the
  About update action available. No app-owned shell installer or archive extractor.
- No profiles, account IDs, credentials, user files or extension data are uploaded.
  Standard update requests contact the selected project GitHub endpoint; no
  system profiling is enabled.
- Companions have independent app identities, versions and lifecycle. A host
  update never installs/removes NotchWho or Browser Live Audio. Each eventual
  companion updater must use its own app-specific key and appcast and be
  independently notarized; enforce SDK/manifest compatibility on reconnect.

Before production activation, verify two successive signed/notarized builds
with a carefully controlled test feed/approved test config: no update, newer
build, canceled install, expired/modified/unsigned feed, invalid archive hash
or Ed signature, wrong identity, older build, package masquerading as update,
network unavailable, nonwritable or translocated installation, and normal
replacement/relaunch/reconnect. Confirm old app remains untouched on failure
and no Sparkle code appears in either Store build. Test on Intel and Apple
Silicon as available. No signed test rollout is claimed by source-only QA.

Upstream: [basic setup](https://sparkle-project.org/documentation/),
[scheduled reminders](https://sparkle-project.org/documentation/gentle-reminders/),
[customization](https://sparkle-project.org/documentation/customization/),
[manual nested signing](https://sparkle-project.org/documentation/sandboxing/),
[publishing](https://sparkle-project.org/documentation/publishing/).
