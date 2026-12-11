# Music Triage

Music Triage is a personal iPhone app with a native CarPlay companion for marking the currently playing Apple Music song as something to keep, triage, or add to the library without acting on the wrong track.

It is intentionally narrow: it is not a player, not a library browser, and not a general music-management app. It is a small companion for an Apple Music listening workflow where the safest action is sometimes to wait until the current track identity is trusted.

For more from Sidelark Labs, visit <https://sidelarklabs.com>.

## Current Status

Music Triage is a personal project at version `0.1.0`. Stage 8.4 migration is complete and owner-accepted: Internal iOS build 4 passed central verification, installed in place, launched, and worked normally on the physical iPhone. The original Jemison checkout was archived and the post-archive Restic backup completed.

The app is for personal use. App Store distribution and TestFlight are out of scope.

Routine development and signing run on Cernan. The shared playback-verification tests use `swift test`; the signed device archive uses the approved central Internal lane. The owner confirmed normal iPhone operation. Physical CarPlay functionality was not tested in a vehicle; this remains a product limitation and does not block the completed migration.

## What It Does

- Watches the currently playing Apple Music track.
- Keeps tagging actions disabled until the app trusts the current track identity.
- Sends trusted library tracks to the `Keepers` playlist with `KEEP`.
- Sends trusted library tracks to the `Music Triage` playlist with `DELETE`.
- Shows `ADD` for trusted Apple Music catalog tracks that are not yet in the library.
- Adds non-library catalog tracks to the library without also sending them to `Keepers`.
- Disables `DELETE` for tracks that are not already in the library.
- Prefers catalog-to-library ID mapping and accepts one exact metadata match when mapping is unavailable; actions pause if the song or library status cannot be confirmed.
- Moves a song to the selected playlist by removing its entry from the opposite playlist.
- Detects songs already present in both playlists and removes them from both, leaving them unsorted.
- Supports transport controls, auto-skip, a scrubbable progress strip, membership pills, onboarding, and a portrait-first one-screen iPhone layout.
- Adds a CarPlay action grid with the current song's cover art and status, transport controls, an Options screen, and one-tap KEEP / TRIAGE / ADD actions that recheck the current track before writing.

## Core Rule

The app is built around one rule:

> Never let the user act on the wrong song.

That rule matters during crossfades, pauses, metadata lag, and now-playing transitions. Music Triage should hesitate instead of confidently writing the wrong song to a playlist.

## Building and Installing on iPhone

Use the two saved commands in the **Music Triage** Cernan T3 project:

```sh
swift test
"$HOME/Development/Tools/sidelark-signing/bin/sidelark-sign" archive-ios music-triage internal
```

The archive lane preserves the existing bundle identifier, signing team, MusicKit service, and CarPlay Audio entitlement. The central verifier pins the accepted development profile and certificate. Do not change the bundle identifier or remove the CarPlay entitlement.

For the qualified archive and concise Jemison installation instructions, see [the build 4 qualification record](docs/BUILD_0.1.0_4_QUALIFICATION.md).

The app uses `NSAppleMusicUsageDescription` and waits to ask for Apple Music access until you try to tag a song on iPhone. Authorize access on iPhone while parked before using CarPlay; the CarPlay screen does not start permission prompts.

The current bundle identifier is `com.sidelarklabs.musictriage`. An older installation using `com.jkfisher.musictriage` was a separate app identity, so its preferences were not migrated. The playlists themselves remain in Apple Music, and Music Triage can rediscover them by name.

## Testing

The shared verification core can be tested without running the iPhone app:

```sh
swift test
```

Meaningful end-to-end validation still requires a real iPhone with Apple Music access.

## Repository Shape

- `MusicTriageApp/` contains the SwiftUI iPhone app, MusicKit integration, playlist writes, and app UI.
- `Sources/MusicTriageCore/` contains the pure Swift playback-verification and action-state logic.
- `Tests/MusicTriageCoreTests/` covers the core trust rules outside the full app runtime.
- `docs/WHERE_WE_STAND.md` is the concise project status snapshot.
- `docs/DECISIONS.md` records durable project decisions.

## Known Limitations

- Simulator is not enough to prove the core Apple Music behavior.
- `DELETE` does not remove a song from the Apple Music library in this version; it sends the song to the `Music Triage` playlist.
- Playlist moves require reading and editing the full source playlist. MusicKit only permits this edit for playlists created by Music Triage; if the playlist is unreadable or not editable, the app reports the failure and avoids adding the song to the other list.
- If Apple Music cannot verify whether a catalog song is already in your library, actions remain disabled until the status can be confirmed.
- Landscape support is intentionally disabled for now.
- App Store distribution, notarized packaging, and a public release flow are out of scope for the current personal-use phase.

## AI Assistance

This project was built with heavy AI assistance using tools like Codex. The product direction, workflow decisions, and testing priorities are John's.
