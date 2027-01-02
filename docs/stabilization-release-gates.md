# Notchako stabilization: release gates

**Disposition: engineering candidate, not release authorization.** The stabilization addresses the audited problems in separate reviewed changes. Do not describe the app as fully audited, published, notarized, approved by Apple, installed, or proven safe in every environment from source and synthetic testing alone.

## Integrated work and evidence

The completed local-source stabilization sequence on main comprises [PR #16](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/16) (release foundation, `9848edb`), [#17](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/17) (shelf custody, `2f83cd4`), [#18](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/18) (capture and privacy, `4340f97`), [#19](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/19) (note recovery, `5f0226e`) and [#20](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/20) (responsive runtime, `3b40227`). [PR #21](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/21) (accessibility and final engineering source, `e196196`) completed the sequence. The earlier [#15](https://github.com/fnzh-i/Notchako-Unbothered-Notch/pull/15) changed Launch at Login to reconcile native service status without silent registration.

| Area | What the source or existing tests establish | What they do not establish |
| --- | --- | --- |
| Release foundation | Edition-specific package inventory and third-party notices; exact reviewed SDK pin; developer-only commands excluded from public Release graphs; distribution fixtures and fail-closed package verifier | Notarization, Apple approval, or permission to ship; local signing evidence is below |
| Shelf custody | Explicit app-owned copies versus original references, transactional persistence and deletion safeguards; synthetic isolated tests | Every real file-provider/bookmark lifecycle or recovery of data lost before the fix |
| Capture, privacy | Host capture eligibility, session invalidation and revised edition disclosures; privacy link and proposed website copy | Actual TCC transitions on a user's Mac, physical capture-indicator timing, or published website/ASC declarations |
| Notes recovery | Versioned state; exact text captured on clear/remove/profile deletion; restore into new widget without overwrite; permanent deletion confirmation; bounded archive and fail-closed malformed/stale/write scenarios | Automatic downgrade migration, full edit history, secure erasure, power-loss guarantee, or interactive accessibility verification |
| Responsive runtime | Bounded scripted artwork, process/track confirmation, truthful playback and command state; visibility/cancellation policies | Real Spotify/Music/Direct companion interoperability under process races and actual OS permission/media changes |
| Accessibility | Native controls/labels, keyboard entry and Escape paths, menu reorder, keyboard-accessible shortcut overflow and per-card Calendar ownership | Real VoiceOver focus/announcement/activation, keyboard and physical pointer behavior on all screen configurations |

The Notes recovery integration was tested separately in an isolated synthetic environment: Direct 334 host + 13 FluidMotion executed passes (13 external-harness skips), standalone Store 204 host + 13 FluidMotion executed passes, and 16 focused Python distribution tests. These are historical receipts, not final candidate totals.

### Final integrated engineering QA (2027-01-02)

The package source commit is `e196196f524df28648ae1ecd55109216420fb133`, tree `7043d32897fd5f78e45e8abd07695badef28d07f`. Final native and policy gates:

| Edition/gate | Executed passes | Intentional external harness skips |
| --- | ---: | ---: |
| Direct | 378 | 13 |
| Standalone App Store | 247 | 0 |
| Experimental companion Store | 319 | 9 |
| Distribution/privacy policy | 90 | 0 |
| **Total** | **1,034** | **22** |

Direct was verified on the code-identical revision preceding the two documentation-file changes; standalone Store, companion Store and policy checks passed on the final source. All three editions verified actual offscreen native compact scroll and top-strip rendering at 400/520/570pt. Tests used synthetic data, not real captures, devices, permissions, actual VoiceOver or user files.

### Final local universal archive verification

All three canonical packaging scripts built and their independently extracted archives passed distribution checks. Both arm64 and x86_64 Mach-O slices declare macOS 15.0 minimum; actual older-OS execution remains untested. Edition-specific notice inventory, privacy manifests, no developer command flags and package signatures were checked.

| Local artifact | Version | Signing | Bytes | SHA-256 |
| --- | --- | --- | ---: | --- |
| Direct ZIP | 1.2.2 (11) | Developer ID, timestamped, hardened runtime | 5,266,193 | `901a661754c980d28327dc713988a5d2c21dbec3bc182c13db15d7ac5d47de3e` |
| Standalone Store validation ZIP | 1.2.1 (10) | Ad-hoc, local validation only | 4,468,464 | `88ce2a5b1b8f7a6158ad718fd06ecf546d744d10ace47663fd663acf2fcdb14f` |
| Experimental companion Store validation ZIP | 1.2.1 (10) | Ad-hoc, local experimental only | 4,113,926 | `c4938145e93860e1d8c5c40b1d875126a89446c6a33f951eb94353136aada6b5` |

The Direct candidate retains its existing verified public Sparkle settings and exact third-party notices. The current public appcast and old release archive signatures independently verified; no new feed or version was published. The candidate is signed, **not notarized**, and has the same version/build as the existing public release, not a new update. No matching Notchako Store provisioning profile was available, so neither Store package is distribution-signed; companion validation cannot reach release companions. No package was installed, submitted, uploaded or published. These hashes identify local artifacts, not publicly available downloads. This documentation update does not change build inputs or claim subsequent binary re-signing.

The Calendar owner helper has deterministic tests for duplicate and multiple mounts and last-card teardown; the actual feed removes its observer and clears displayed events when the last owner leaves. Shortcut layout tests cover exact partition into visible paths plus overflow at compact and larger widths, including empty/full cards. A reserved More Apps cell provides access to hidden paths rather than discarding them. Real EventKit and app-launch behavior remain manual gates.

## Remaining P2 and manual product checks

- **Companion artwork:** the scripted/legacy artwork paths have bounded decode/thumbnail policy. Do not infer this guarantee for all companion-origin artwork: encoded byte limits alone do not bound decoded dimensions. Apply an explicit pixel/thumbnail bound before decoding companion images, with hostile small-byte/huge-dimension fixtures and valid cover regression tests.
- **Spotify and Direct media races:** permission probes and selected tracks now carry process identity and command checks; these reduce stale work but cannot make a native process switch, permission change, or track transition atomic with the external operation. Exercise real relaunch/quit, rapid source switching, permission denial/grant/revoke, hide/disable, delayed artwork, and command confirmation; verify no stale UI success or wrong-target command. Do not claim deterministic external process behavior from stub tests.
- **Accessibility:** exercise native VoiceOver and full keyboard access for notch entry, panel changes, focus restoration/Escape, notes editing and Recently Deleted Notes, reordering, menus and overflowing shortcuts. Verify readable labels/values, selection states, no trapped focus and reachable actions under Reduce Motion, compact spaces and large text. Synthetic layout/unit tests are not a substitute.
- **System permission and lifecycle:** use an authorized/disposable test setup for actual TCC grant/deny/revoke and capture indicators; test camera/microphone/audio only in their applicable edition/companion, no capture triggered by preview or settings alone; exercise sleep/wake, screen lock/unlock, app hide/unhide, display changes, Low Power Mode and actual login registration/revocation/restart. No real permission grant or login change is implicit in QA.
- **Installation/upgrade:** test the exact signed candidate in a disposable environment, including preexisting valid and malformed legacy layout pairs, failed writes, recovery actions and rollback as below. Verify shelf file ownership/security-scoped access and settings survive the upgrade. Do not use the owner's live notes/shelf as test fixtures.

## Notes upgrade and rollback (owner-operated, before installation)

The old released layout store reads only the two preference keys `layoutProfiles` (encoded profiles) and `activeLayout` (UUID string). The new store reads `LayoutState-v1.json` first (no fallback to stale preferences if it is malformed); without that file it validates the pair and presents the legacy state. Reading alone does not retire keys. The first successful mutation commits a single versioned file, reads back exact bytes, then removes the matching legacy pair. If retirement fails or the pair changed, the old data is retained and a warning is shown. Invalid or partly present legacy data is preserved with editing paused. Production uses edition-scoped Application Support; Direct's folder is `Notchako Direct/Layouts`, other editions use `Notchako/Layouts` within their actual app environment.

**Rollback is not automatic.** After migration the older executable cannot read the JSON or Recently Deleted Notes. It may show factory defaults if the pair was retired, or stale data if old preferences remain. It does not mean the newer data was erased.

1. With the correct edition identified, quit Notchako before installing or first launching the upgrade; do not run old and new executables simultaneously. Retain the previous verified installer/application and record its version and bundle identifier.
2. Make a private, secured backup of that edition's preferences (including the exact two legacy keys and their types), edition Application Support/container data (including any existing Layouts state and shelf state/custody), and any other required local data. Use the actual sandbox/container location, not a guessed path. Verify readable backup, file hashes where appropriate, and the legacy data in an isolated copy. No need to expose note text or copy unrelated preferences to anyone.
3. Upgrade only after the backup is verified and explicitly approved. Confirm saved profiles and a sample of notes in the new edition before making edits. A successful mutation can retire legacy keys; keep the pre-upgrade backup.
4. To downgrade, quit the app and preserve a **separate post-upgrade backup** of the newer state. Restore the original legacy preferences pair using the correct edition and pre-upgrade backup before starting the prior executable. Keep the newer JSON/archive and copied shelf data safely backed up; do not delete it to try to force a migration. Restore any other edition data only from the matching backup, with explicit understanding of the effects.
5. Post-upgrade edits and recovered notes will not appear in the old version automatically. Restore selected recovered notes in the newer app and manually copy/export required content before a planned downgrade if needed. The old version has no archive schema. A later re-upgrade will prefer a valid newer JSON over old preferences: preserve both versions, choose which state to keep explicitly, and reconcile edits manually. No automatic merge, cross-edition import or supported downgrade converter is promised.

Direct is `dev.fnsh.notchako.direct`; standalone Store is `dev.fnsh.notchako`. The separate Store companion candidate has the Store identifier and is local validation only, not an alternative installer over the user's Store app. The historical non-store `scripts/bundle.sh` produces an ad-hoc, non-sandboxed legacy developer/test bundle with the old identity and MediaRemote adapter; it is not the public Direct or Store channel. Never use it as a cross-edition rollback or transfer consent, login registration, bookmarks or TCC state. The previous-version rollback behavior follows the old/new source contracts and synthetic migration tests; it has not been verified by installing/downgrading a live app.

## Public distribution prerequisites

The [privacy/help draft](privacy-disclosure-draft.md) is not published. Approve and deploy the truthful text to the existing HTTPS privacy link, verify live contents/link and effective date, make related Help/Terms/home metadata consistent, and independently review App Store Connect privacy declarations, permissions and submission metadata. Website deployment and ASC actions require separate authorization. No release may infer Apple's approval from the presence of a privacy URL.

Keep public Direct and standalone Store channel gates separate: exact final candidate tests, inspected edition manifests/entitlements and notices, official signing inputs and artifacts, appropriate notarization/Gatekeeper or Store validation, owner permission, and independent confirmation of delivery. Store+companions is experimental/local only; legacy bundle is local only. Companion releases/permissions are separate. NotchWho recognition remains experimental and blocked on separately validated licensed models, calibration and release review; neither host readiness nor a face diagnostic proves identity accuracy or licensing rights.

The release decision is **hold public distribution and installation** until the applicable pending gates and explicit owner authorization are satisfied. A locally verified candidate can still be delivered as engineering source without claiming public release.
