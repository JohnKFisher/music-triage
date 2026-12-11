# Music Triage 0.1.0 (4) Internal iOS Archive

Status: **Stage 8.4 complete and owner-accepted (2026-12-11).** The owner confirmed that build 4 installed in place, launched without issue, and worked normally on the physical iPhone. The original Jemison checkout was archived and the post-archive Restic backup completed. This is a personal-use Internal build, not an App Store or TestFlight artifact.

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

The owner confirmed that the app installed in place, launched without issue, and worked normally on the physical iPhone. Physical CarPlay functionality was not tested in a vehicle. That remains a separate product limitation, is not a Stage 8.4 migration blocker, and does not require additional migration qualification.

## Preservation and remaining closeout

The authoritative Cernan repository is `~/Development/Projects/Music Triage`. The original Jemison checkout at `/Users/jkfisher/Documents/Coding/Projects/Music Triage` was archived by the owner as a full repository ZIP including `.git`; the ZIP destination was not supplied. The original inventory found no required external model assets or application-specific runtime data needing separate preservation. Ignored Swift build output and per-user Xcode state were not transferred.

The owner reports that post-archive Restic snapshot `6faf36b50dfcf7b4458cb3ec086ffee483c6ef72cc9107643633bf91f4a77c1a` completed on 2026-12-11 at 10:22:31 EST in 23 seconds; all 16 SQLite database backups passed, and Projects, Tools, and Archives were among its source roots. A later local success record shows snapshot `fc50abcadc2273b7da09804dad64311d2c7757512cca9d1948fb173812f3c1a6` completed at 12:30:51 EST; its source list included `~/Development/Projects`, `~/Development/Tools`, and `/Volumes/5TB External/Development/Archives`, with 16 databases and 67,991 files processed. These establish coverage of the authoritative repository and signing-lane configuration. No ZIP destination or independent restore verification was supplied. The retained archive in `~/Development/Validation` and Xcode-managed profile in `~/Library/Developer/Xcode/UserData/Provisioning Profiles` remain outside the current source list and in the Stage 9 coverage/preservation register. Stage 9 must also remediate and qualify Cernan-to-Jemison SSH, key authentication, bidirectional transfers, remote execution, and macOS access permissions; that work was not attempted during Stage 8.4.
