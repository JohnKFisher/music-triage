# Working Changelog

Internal source material for public release notes; keep entries understandable to non-technical users.

## Unreleased

### Added
- [needs review] CarPlay support shows the current song and transport controls, with one-tap KEEP, TRIAGE, or ADD actions.
- [needs review] Separate auto-skip options: skip after tagging, or skip a currently playing song once lookup confirms it is already tagged. Both options are available on iPhone and in CarPlay Options.

### Changed
- [needs review] CarPlay uses prominent tagging and playback controls, with song details and a current-track check before each write.
- [needs review] The CarPlay screen now shows the current song's cover art and status next to colored KEEP, TRIAGE, and ADD buttons. The skip options moved to an Options screen.
- Changed the app bundle identifier to `com.sidelarklabs.musictriage`; local preferences do not migrate from the previous app identity.
- KEEP and DELETE now move songs between Keepers and Music Triage. If a song is already in both, Music Triage removes it from both and leaves it unsorted.
- A song found in both playlists is cleared from both and treated as unsorted, so the already-tagged auto-skip does not skip it.
- Tag actions pause when Apple Music cannot verify whether a resolved catalog song is already in the library.

### Fixed
- Continue to exact metadata lookup when a playback store-ID result conflicts with the currently playing song, avoiding an unnecessary identification failure.
- Bound phone and CarPlay actions to the full observed track reference, including album metadata and playback generation.
- Recheck track identity before writes and keep showing the result for the song whose write completed, even if playback has moved on.
- Verify playback store-ID matches against track metadata and scan all search and playlist pages before making uniqueness or membership claims.
- Retry transient song resolution and refresh membership when an interface becomes active.
- Clear interrupted playback candidates and preserve onboarding completion after sheet dismissal.
- Add an accessibility default action and spoken label for the hold-to-tag controls.

### Reliability / Data Safety
- Playlist moves and overlap cleanup read every playlist-entry page and preserve nonmatching entries when editing. Apple Music does not make these edits atomic.

### Internal / Maintenance
- 
