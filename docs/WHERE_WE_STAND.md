# Where We Stand

Use this file as a concise project status snapshot for the current version, what works, known limitations, and next priorities.

## Music Triage

- Version/build: `0.1.0 (4)`
- Overall status: Internal iOS build 4 passed central verification and the owner confirmed it installed, launched, and worked normally on the physical iPhone. Stage 8.4 is accepted at migration smoke-test level; owner archival and the post-archive backup remain pending.
- Distribution direction: personal use for now; personal experience will determine whether to pursue a public release later.

## What works now

- Single-screen SwiftUI app shell with hold-to-tag KEEP / DELETE actions, compact transport controls, compact after-tag and already-tagged auto-skip controls, a scrubbable progress strip, membership pills, onboarding sheet, splash overlay, dismissible hidden debug overlay, and a non-letterboxed launch path on real iPhones.
- Shared playback verification core with tested strong-ID and fallback-metadata timing rules.
- MusicKit-based playlist resolution and creation. `KEEP` moves a song to Keepers; `DELETE` moves it to Music Triage. Existing overlap is automatically cleared from both playlists, leaving the song unsorted.
- Catalog-to-library ID mapping, full-page membership scans, strict metadata checks, and disabled tag actions until library status can be verified.
- Trusted Apple Music catalog tracks that are not yet in the library now switch the left action to yellow `ADD`; that path adds the song to the library only, while library tracks keep the existing green `KEEP` to Keepers behavior and `DELETE` stays disabled for non-library tracks.
- Persisted after-tag and already-tagged auto-skip preferences. The already-tagged mode skips only songs in exactly one destination and leaves overlap cleanup unsorted.
- Native CarPlay scene registration with a six-button grid (Song with verified cover art, KEEP/ADD, TRIAGE, and system-player transport), a Song details list, and an Options list holding both auto-skip preferences.
- CarPlay tagging actions start on a single tap and recheck the currently verified track immediately before writing.
- Fifteen first-round mockup concepts are checked in as a preview gallery plus a short review note.
- App icon assets and launch storyboard now compile into the iPhone target.
- The live layout now puts transport controls above the membership pill row and removes the header tagline for a tighter top section.

## Partial / not yet proven

- Archive compilation, Apple Development signing, the CarPlay entitlement, and the exact registered-device profile are verified for build 4. The owner still needs to install it in place on the physical iPhone and check Apple Music authorization, library access, and basic functionality.
- Physical CarPlay functionality was not tested in a vehicle. CarPlay cold launch, locked-phone access, and simultaneous iPhone/CarPlay lifecycle behavior remain untested; these are separate product limitations and do not block Stage 8.4 or require additional migration qualification.
- Earlier interface fixes were driven by a real iPhone report plus screenshots rather than direct device control from this machine.
- Real Apple Music playback behavior, permission prompting, playlist writes, and transition safety still need another on-device validation pass after this fix set.
- Playlist moves and overlap cleanup read every playlist-entry page before editing so all nonmatching entries can be preserved. MusicKit only allows edits to playlists created by the app, and those edits are not atomic; a failed or incomplete read prevents the move and is reported.

## Known limitations / trust warnings

- Device Hub showed its CarPlay Simulator command disabled during the latest validation attempt; the CarPlay display could not be opened.
- The retained archive uses the existing Xcode-managed development profile, which contains the approved CarPlay Audio entitlement. Future archive builds must continue to pass the central verifier's exact profile, certificate, team, bundle identifier, and entitlement checks.
- The generic build still shows one benign Swift concurrency warning around the auto-skip toggle binding; an attempted cleanup triggered a Swift 6.3.1 compiler crash, so the safer temporary state is to keep the warning.
- Landscape mode is intentionally disabled for now and should be treated as a deferred redesign area rather than a supported layout.

## Recommended next priorities

- Install build 4 on the physical iPhone and complete the migration smoke test. Treat CarPlay Simulator and vehicle validation as separate future app work.
- With the iPhone locked and Music Triage inactive, verify track refresh, authorization handling, stale-action rejection on track change, playlist writes, and scene disconnect/reconnect behavior.
- Reinstall on the iPhone and verify the live control stack: transport, both auto-skip controls, membership pill, and full KEEP/DELETE actions.
- Verify the new deliberate hold-to-tag interaction, stronger haptics, red DELETE success toast, scrubbable progress bar, and portrait-only behavior.
- Verify catalog-to-library status for catalog-only, library, unknown, and unavailable relationship responses, plus playlist membership when entries span multiple pages.
- Run the app on a real iPhone with Apple Music access enabled and validate the plan’s playback-trust scenarios across normal playback changes.
- Tighten anything Apple Music permission or MusicKit capability setup still needs in practice after that second phone pass.
