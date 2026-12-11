# Music Triage 0.1.0 (4) Internal iOS Archive

Status: **Cernan archive qualification complete; owner smoke-test acceptance pending.** This is a personal-use Internal build. It is not an App Store or TestFlight artifact.

## Build and verification

- Category/configuration: Internal / Xcode Debug, generic iOS device archive, arm64.
- Identity: `com.sidelarklabs.musictriage`, Team `5Y9T5WZ4J3`.
- Signing: Apple Development certificate SHA-1 `9274951717B111F438F18F8ADA028F2BF4670D70`.
- Provisioning: Xcode-managed profile UUID `20eaaf13-0d19-4f3b-ab4d-3cdf1788a929`, SHA-256 `94b234166a5268c5ee38dea71dd574eb177166f982e24504e3734fee83793886`, with CarPlay Audio entitlement and six registered devices, including the owner's intended iPhone.
- Automated tests: `swift test` passed all 6 `PlaybackVerificationEngineTests` on Cernan.
- Central verification: the archive passed pre-retention and retained-path checks for iOS platform, arm64, full strict signatures and sealed resources, exact app identity and entitlements, signing certificate/team, profile UUID/hash/CMS trust, certificate membership, device provisioning, and dSYMs.
- Archive: `~/Development/Validation/Stage8.4-MusicTriage/music-triage-iOS-Internal-v0.1.0-build4.xcarchive` (6,932,884 bytes).
- Signing request: `2515abd3-7738-4a1c-b243-bbe811a38da7`; evidence is under `~/Library/Application Support/SidelarkLabs/SigningService/jobs/2515abd3-7738-4a1c-b243-bbe811a38da7/evidence.json`.
- Build 3 was consumed by an earlier attempt that stopped at Xcode signing configuration validation. No archive was produced for build 3; it was not reused.

The profile is Xcode-managed, so the archive uses the project's existing Automatic signing setting. Xcode's selected profile is accepted only when the central verifier confirms the pinned profile, certificate, team, app identity, and entitlements. No provisioning updates, App Store signing, or TestFlight authentication were configured.

## Jemison installation and owner smoke test

Use Jemison Terminal. The profile covers the owner's iPhone `00008160-000C31DC0C40000A`. Confirm it appears in `xcrun devicectl list devices` before installing. This copies the signed archive from Cernan; the original stays in Validation. The unchanged bundle identifier makes installation an in-place update that preserves the installed app's data. Do not uninstall the existing app.

```sh
set -euo pipefail
ARCHIVE="$HOME/Downloads/music-triage-iOS-Internal-v0.1.0-build4.xcarchive"
[ ! -e "$ARCHIVE" ] || { echo "Archive destination exists; choose another path." >&2; exit 1; }
rsync -a --progress \
  cernan:Development/Validation/Stage8.4-MusicTriage/music-triage-iOS-Internal-v0.1.0-build4.xcarchive \
  "$HOME/Downloads/"
APP="$ARCHIVE/Products/Applications/Music Triage.app"
[ -d "$APP" ] || { echo "Music Triage.app is missing from the archive; stop." >&2; exit 1; }
DEVICE_ID="00008160-000C31DC0C40000A"
xcrun devicectl list devices
/usr/bin/security cms -D -i "$APP/embedded.mobileprovision" | /usr/bin/python3 -c 'import plistlib,sys; p=plistlib.loads(sys.stdin.buffer.read()); ok=sys.argv[1] in p.get("ProvisionedDevices",[]); print("COVERED" if ok else "NOT COVERED"); sys.exit(0 if ok else 1)' "$DEVICE_ID" || { echo "Device is not covered by the embedded profile; stop." >&2; exit 1; }
xcrun devicectl device install app --device "$DEVICE_ID" "$APP"
xcrun devicectl device process launch --device "$DEVICE_ID" com.sidelarklabs.musictriage
```

Confirm that the app installs in place, launches, can authorize Apple Music and access the library, and performs its basic normal workflow. CarPlay Simulator and vehicle behavior are outside this migration smoke-test checkpoint.

## Preservation and remaining closeout

The authoritative Cernan repository is `~/Development/Projects/Music Triage`. The original Jemison checkout in `Documents/Coding/Projects/Music Triage` remains intact until owner acceptance, owner-managed full repository ZIP archival, and the post-archive backup. The original inventory found no required external model assets or application-specific runtime data. Ignored Swift build output and per-user Xcode state were not transferred.

The retained archive and the Xcode-managed provisioning profile are outside the current Restic source list. Keep their backup-coverage and profile-preservation questions in the Stage 9 register. Stage 9 must also remediate and qualify Cernan-to-Jemison SSH, key authentication, bidirectional transfers, remote execution, and macOS access permissions; that work is deferred and was not attempted during Stage 8.4.
