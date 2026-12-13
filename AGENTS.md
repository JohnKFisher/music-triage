# Music Triage — Project Instructions

Music Triage is a personal iPhone app with a native CarPlay companion. App Store, TestFlight, notarized packaging, and public release are outside the current project scope.

Core safety rule: never let the user act on the wrong song. Keep actions disabled until the current track identity and library status are verified, and recheck the track immediately before playlist writes. Preserve the established playlist actions and conservative failure behavior; see `docs/DECISIONS.md` and the current tests.

Preserve the bundle identifier `com.sidelarklabs.musictriage`, CarPlay Audio entitlement, and approved centralized Internal archive lane. Do not change signing, privacy behavior, or external distribution without owner authorization. Use `docs/WHERE_WE_STAND.md` and the current build qualification record for status; historical priority lists do not authorize new work.
