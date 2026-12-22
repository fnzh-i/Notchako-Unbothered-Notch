# Mac App Store build

The public repository supports local sandboxed builds. It does not contain the maintainer's private signing setup, upload workflow, App Store Connect account configuration, or submission instructions.

```sh
scripts/appstore.sh
```

The default build is ad-hoc signed for local testing; a distribution package requires authorized Apple signing and provisioning. The public script never reads a private release configuration, changes the version or uploads to Apple. Every package is checked for the expected app identity, signature, sandbox and restricted code.

## Distribution boundaries

- The existing App Store edition remains standalone, with the public Apple APIs for Apple Music and Spotify, the built-in audio visualization and its existing privacy manifest.
- The separately validated App Store companion edition is **not** the upload target. It excludes NotchWho, models, MediaRemote, companion now-playing data and standalone audio capture; Browser Live Audio supplies only band levels. It needs real signed QA and App Review acceptance before any change in distribution.
- NotchWho stays a separate experimental companion for the Direct edition only.
- See [edition matrix](../../Distribution/README.md) for local build commands. Maintain accurate privacy descriptions, permissions and reviewer-visible features for the exact binary. The owner handles release and review separately.

See Apple's [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [privacy manifest documentation](https://developer.apple.com/documentation/bundleresources/privacy_manifest_files).
