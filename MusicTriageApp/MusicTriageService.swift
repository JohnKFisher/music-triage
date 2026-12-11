import Foundation
import MusicKit

enum MusicTriageServiceError: LocalizedError {
    case permissionDenied
    case unresolvedTrack
    case incompletePagination
    case playlistOperationFailed(String)
    case primaryWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Apple Music permission is required."
        case .unresolvedTrack:
            "The current song could not be resolved safely enough to write."
        case .incompletePagination:
            "Apple Music returned incomplete search results."
        case .playlistOperationFailed(let message):
            message
        case .primaryWriteFailed(let message):
            message
        }
    }
}

actor MusicTriageService {
    private let playlistResolver: PlaylistResolver

    init() {
        self.playlistResolver = PlaylistResolver()
    }

    func requestAuthorization() async -> MusicAuthorization.Status {
        await MusicAuthorization.request()
    }

    func resolveContext(
        for verifiedTrack: VerifiedTrack,
        reference: TrackReference,
        authorizationStatus: MusicAuthorization.Status
    ) async throws -> ResolvedTrackContext {
        try Task.checkCancellation()
        guard authorizationStatus == .authorized else {
            return ResolvedTrackContext(
                reference: reference,
                verifiedTrack: verifiedTrack,
                song: nil,
                membership: .unknown,
                isInLibrary: false,
                libraryMembershipKnown: false,
                songIdentifierAliases: [],
                songIdentifierAliasesComplete: false,
                wasDoubleTagged: false,
                resolutionNote: "Authorize Apple Music when you are ready to tag songs.",
                resolutionDiagnostics: ["Apple Music authorization is not granted."]
            )
        }

        let outcome = try await safelyResolveSong(for: verifiedTrack)
        guard let resolution = outcome.resolution else {
            return ResolvedTrackContext(
                reference: reference,
                verifiedTrack: verifiedTrack,
                song: nil,
                membership: .unknown,
                isInLibrary: false,
                libraryMembershipKnown: false,
                songIdentifierAliases: [],
                songIdentifierAliasesComplete: false,
                wasDoubleTagged: false,
                resolutionNote: outcome.actionableFailure
                    ?? "This song is visible, but Music Triage cannot identify it safely enough to write yet.",
                resolutionDiagnostics: outcome.diagnostics
            )
        }

        try Task.checkCancellation()
        var membership = await safeMembershipState(
            for: resolution.identifierAliases,
            matching: resolution.song,
            aliasesComplete: resolution.identifierAliasesComplete
        )
        try Task.checkCancellation()

        var statusNote = resolution.isInLibrary == nil
            ? "Library status could not be verified. Actions are paused until Apple Music can confirm whether this song is in your library."
            : nil
        var resolutionDiagnostics = outcome.diagnostics
        var wasDoubleTagged = false

        if membership.isKeeper == true && membership.isTriaged == true {
            wasDoubleTagged = true
            let cleanup = try await removeDetectedOverlap(
                matching: resolution.identifierAliases.union([resolution.song.id.rawValue]),
                song: resolution.song,
                aliasesComplete: resolution.identifierAliasesComplete
            )
            membership = cleanup.membership
            statusNote = cleanup.note ?? statusNote
            resolutionDiagnostics.append(contentsOf: cleanup.diagnostics)
        }

        return ResolvedTrackContext(
            reference: reference,
            verifiedTrack: verifiedTrack,
            song: resolution.song,
            membership: membership,
            isInLibrary: resolution.isInLibrary ?? false,
            libraryMembershipKnown: resolution.isInLibrary != nil,
            songIdentifierAliases: resolution.identifierAliases,
            songIdentifierAliasesComplete: resolution.identifierAliasesComplete,
            wasDoubleTagged: wasDoubleTagged,
            resolutionNote: statusNote,
            resolutionDiagnostics: resolutionDiagnostics
        )
    }

    func perform(_ action: TrackActionKind, on context: ResolvedTrackContext) async throws -> ActionOutcome {
        guard let song = context.song, context.libraryMembershipKnown else {
            throw MusicTriageServiceError.unresolvedTrack
        }

        switch action {
        case .add:
            guard !context.isInLibrary else {
                throw MusicTriageServiceError.unresolvedTrack
            }
            let libraryAdded = try await addToLibrary(song: song)
            return ActionOutcome(
                action: .add,
                primaryPlaylist: nil,
                membershipState: context.membership,
                libraryAdded: libraryAdded,
                cleanupRemoved: false,
                warnings: []
            )

        case .keep:
            guard context.isInLibrary else {
                throw MusicTriageServiceError.unresolvedTrack
            }
            let cleanupRemoved = try await move(
                song,
                matching: context.songIdentifierAliases.union([song.id.rawValue]),
                aliasesComplete: context.songIdentifierAliasesComplete,
                to: .keepers,
                removingFrom: .triage
            )
            return ActionOutcome(
                action: .keep,
                primaryPlaylist: .keepers,
                membershipState: MembershipState(isKeeper: true, isTriaged: false),
                libraryAdded: false,
                cleanupRemoved: cleanupRemoved,
                warnings: []
            )

        case .delete:
            guard context.isInLibrary else {
                throw MusicTriageServiceError.unresolvedTrack
            }
            let cleanupRemoved = try await move(
                song,
                matching: context.songIdentifierAliases.union([song.id.rawValue]),
                aliasesComplete: context.songIdentifierAliasesComplete,
                to: .triage,
                removingFrom: .keepers
            )
            return ActionOutcome(
                action: .delete,
                primaryPlaylist: .triage,
                membershipState: MembershipState(isKeeper: false, isTriaged: true),
                libraryAdded: false,
                cleanupRemoved: cleanupRemoved,
                warnings: []
            )
        }
    }

    private struct PlaylistEntrySnapshot {
        let playlist: Playlist
        let entries: [Playlist.Entry]
    }

    private struct OverlapCleanupResult {
        let membership: MembershipState
        let note: String?
        let diagnostics: [String]
    }

    private func move(
        _ song: Song,
        matching identifiers: Set<String>,
        aliasesComplete: Bool,
        to destination: LogicalPlaylist,
        removingFrom source: LogicalPlaylist
    ) async throws -> Bool {
        let sourceSnapshot = try await playlistEntrySnapshot(for: source)
        if let sourceSnapshot, hasUnresolvedEntries(in: sourceSnapshot, matching: song) {
            throw MusicTriageServiceError.playlistOperationFailed(
                "Could not verify every entry in \(source.displayName); no playlist changes were made."
            )
        }
        let matchingEntries = sourceSnapshot?.entries.filter {
            matchesSong($0, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
        } ?? []
        let destinationPlaylist = try await playlistResolver.resolveWritablePlaylist(for: destination)

        var sourceWasRemoved = false
        if let sourceSnapshot, !matchingEntries.isEmpty {
            let remainingEntries = sourceSnapshot.entries.filter { entry in
                !matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
            }
            do {
                _ = try await MusicLibrary.shared.edit(sourceSnapshot.playlist, items: remainingEntries)
                sourceWasRemoved = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let refreshedSource = try? await playlistEntrySnapshot(for: source),
                   !hasUnresolvedEntries(in: refreshedSource, matching: song),
                   !containsMatchingEntry(identifiers, song: song, aliasesComplete: aliasesComplete, in: refreshedSource) {
                    sourceWasRemoved = true
                } else {
                    throw MusicTriageServiceError.primaryWriteFailed(
                        "Could not remove the song from \(source.displayName); it was not added to \(destination.displayName)."
                    )
                }
            }
        }

        do {
            _ = try await MusicLibrary.shared.add(song, to: destinationPlaylist)
        } catch let error as MusicLibrary.Error where error == .itemAlreadyAdded {
            // Treat a repeated add as success after cleaning the opposite playlist.
        } catch {
            let refreshedDestination = try? await playlistEntrySnapshot(for: destination)
            if let refreshedDestination,
               !hasUnresolvedEntries(in: refreshedDestination, matching: song),
               containsMatchingEntry(identifiers, song: song, aliasesComplete: aliasesComplete, in: refreshedDestination) {
                return sourceWasRemoved
            }

            if sourceWasRemoved, let sourceSnapshot,
               let refreshedDestination,
               !hasUnresolvedEntries(in: refreshedDestination, matching: song),
               !containsMatchingEntry(identifiers, song: song, aliasesComplete: aliasesComplete, in: refreshedDestination) {
                do {
                    _ = try await MusicLibrary.shared.add(song, to: sourceSnapshot.playlist)
                } catch let error as MusicLibrary.Error where error == .itemAlreadyAdded {
                    // A concurrent edit restored the source entry already.
                } catch {
                    throw MusicTriageServiceError.primaryWriteFailed(
                        "Could not add the song to \(destination.displayName), and Apple Music could not restore it to \(source.displayName)."
                    )
                }
                throw MusicTriageServiceError.primaryWriteFailed(
                    "Could not add the song to \(destination.displayName). The previous playlist entry was restored."
                )
            }
            throw MusicTriageServiceError.primaryWriteFailed(
                sourceWasRemoved
                    ? "Could not confirm the add to \(destination.displayName); the song was removed from \(source.displayName) to avoid leaving it in both playlists. Check its playlist status in Apple Music."
                    : "Could not add the song to \(destination.displayName). Check its playlist status in Apple Music."
            )
        }

        return !matchingEntries.isEmpty
    }

    private func playlistEntrySnapshot(for logicalPlaylist: LogicalPlaylist) async throws -> PlaylistEntrySnapshot? {
        guard let playlist = try await playlistResolver.locateExistingPlaylist(for: logicalPlaylist) else {
            return nil
        }

        let hydrated = try await playlist.with([.entries])
        guard var page = hydrated.entries else {
            throw MusicTriageServiceError.playlistOperationFailed(
                "Could not read every entry in \(logicalPlaylist.displayName); no playlist changes were made."
            )
        }

        var allEntries = Array(page)
        while page.hasNextBatch {
            try Task.checkCancellation()
            guard let nextPage = try await page.nextBatch() else {
                throw MusicTriageServiceError.playlistOperationFailed(
                    "Could not read every entry in \(logicalPlaylist.displayName); no playlist changes were made."
                )
            }
            allEntries.append(contentsOf: nextPage)
            page = nextPage
        }

        return PlaylistEntrySnapshot(playlist: hydrated, entries: allEntries)
    }

    private func containsMatchingEntry(
        _ identifiers: Set<String>,
        song: Song,
        aliasesComplete: Bool,
        in snapshot: PlaylistEntrySnapshot
    ) -> Bool {
        snapshot.entries.contains { entry in
            matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
        }
    }

    private func matchesSong(
        _ entry: Playlist.Entry,
        song: Song,
        identifiers: Set<String>,
        aliasesComplete: Bool
    ) -> Bool {
        if let itemID = entry.item?.id.rawValue {
            if identifiers.contains(itemID) { return true }
            if aliasesComplete { return false }
        }

        let entryTitle = normalize(entry.title)
        let entryArtist = normalize(entry.artistName)
        let entryAlbum = normalize(entry.albumTitle ?? "")
        let songAlbum = normalize(song.albumTitle ?? "")
        return hasComparableMetadata(entry, song: song)
            && entryTitle == normalize(song.title)
            && entryArtist == normalize(song.artistName)
            && entryAlbum == songAlbum
    }

    private func hasComparableMetadata(_ entry: Playlist.Entry, song: Song) -> Bool {
        !normalize(entry.title).isEmpty
            && !normalize(entry.artistName).isEmpty
            && !normalize(entry.albumTitle ?? "").isEmpty
            && !normalize(song.title).isEmpty
            && !normalize(song.artistName).isEmpty
            && !normalize(song.albumTitle ?? "").isEmpty
    }

    private func hasUnresolvedEntries(in snapshot: PlaylistEntrySnapshot, matching song: Song) -> Bool {
        snapshot.entries.contains { entry in
            guard case nil = entry.item else { return false }
            let entryTitle = normalize(entry.title)
            let entryArtist = normalize(entry.artistName)
            let entryAlbum = normalize(entry.albumTitle ?? "")
            let songTitle = normalize(song.title)
            let songArtist = normalize(song.artistName)

            if entryTitle.isEmpty || entryArtist.isEmpty {
                return true
            }
            return entryTitle == songTitle && entryArtist == songArtist && entryAlbum.isEmpty
        }
    }

    private func removeDetectedOverlap(
        matching identifiers: Set<String>,
        song: Song,
        aliasesComplete: Bool
    ) async throws -> OverlapCleanupResult {
        do {
            guard let keepers = try await playlistEntrySnapshot(for: .keepers),
                  let triage = try await playlistEntrySnapshot(for: .triage) else {
                return OverlapCleanupResult(
                    membership: await safeMembershipState(for: identifiers, matching: song, aliasesComplete: aliasesComplete),
                    note: "This song appeared in both playlists, but Music Triage could not read both lists to clear the overlap.",
                    diagnostics: ["Playlist overlap detected; one or both playlists could not be read for cleanup."]
                )
            }

            guard !hasUnresolvedEntries(in: keepers, matching: song),
                  !hasUnresolvedEntries(in: triage, matching: song) else {
                return OverlapCleanupResult(
                    membership: await safeMembershipState(for: identifiers, matching: song, aliasesComplete: aliasesComplete),
                    note: "This song appeared in both playlists, but Music Triage could not verify every entry, so it left both lists unchanged.",
                    diagnostics: ["Playlist overlap detected, but unresolved entries prevented safe cleanup."]
                )
            }

            let keeperMatches = keepers.entries.filter { entry in
                matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
            }
            let triageMatches = triage.entries.filter { entry in
                matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
            }

            guard !keeperMatches.isEmpty, !triageMatches.isEmpty else {
                return OverlapCleanupResult(
                    membership: await safeMembershipState(for: identifiers, matching: song, aliasesComplete: aliasesComplete),
                    note: nil,
                    diagnostics: ["The earlier playlist-overlap result changed before cleanup; membership was refreshed."]
                )
            }

            var keeperRemoved = false
            var triageRemoved = false
            var failures: [String] = []

            do {
                let remaining = keepers.entries.filter { entry in
                    !matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
                }
                _ = try await MusicLibrary.shared.edit(keepers.playlist, items: remaining)
                keeperRemoved = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append("Keepers")
            }

            do {
                let remaining = triage.entries.filter { entry in
                    !matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
                }
                _ = try await MusicLibrary.shared.edit(triage.playlist, items: remaining)
                triageRemoved = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append("Music Triage")
            }

            if keeperRemoved && triageRemoved {
                return OverlapCleanupResult(
                    membership: .unsorted,
                    note: "This song was in both playlists, so Music Triage removed it from both and left it unsorted.",
                    diagnostics: ["Playlist overlap detected and removed from both playlists."]
                )
            }

            return OverlapCleanupResult(
                membership: await safeMembershipState(for: identifiers, matching: song, aliasesComplete: aliasesComplete),
                note: "This song was in both playlists, but Apple Music could not finish removing it from \(failures.joined(separator: " and ")).",
                diagnostics: ["Playlist overlap cleanup was partial; failed edits: \(failures.joined(separator: ", "))."]
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return OverlapCleanupResult(
                membership: await safeMembershipState(for: identifiers, matching: song, aliasesComplete: aliasesComplete),
                note: "This song appeared in both playlists, but Music Triage could not clear the overlap.",
                diagnostics: ["Playlist overlap cleanup failed: \(error.localizedDescription)"]
            )
        }
    }

    private struct SongResolution {
        let song: Song
        let isInLibrary: Bool?
        let identifierAliases: Set<String>
        let identifierAliasesComplete: Bool
    }

    private struct SongResolutionOutcome {
        let resolution: SongResolution?
        let diagnostics: [String]
        let actionableFailure: String?
    }

    private struct ExactSongMatchResult {
        let song: Song?
        let exactMatchCount: Int
        let candidateCount: Int
        let mismatchCounts: [String: Int]
        let missingAlbumCount: Int
    }

    private struct CatalogAliasResolution {
        let identifiers: Set<String>
        let isComplete: Bool
    }

    private enum LibraryRelationshipResult {
        case present(Set<String>)
        case absent
        case unknown
    }

    private func safelyResolveSong(for verifiedTrack: VerifiedTrack) async throws -> SongResolutionOutcome {
        let observation = verifiedTrack.observation
        var diagnostics: [String] = []
        var actionableFailure: String?

        if let playbackStoreID = observation.playbackStoreID {
            do {
                if let song = try await catalogSong(with: playbackStoreID) {
                    try Task.checkCancellation()
                    let mismatches = metadataMismatchReasons(
                        song,
                        observation: observation,
                        allowMissingAlbum: true
                    )
                    if mismatches.isEmpty {
                        diagnostics.append(storeIDMatchDiagnostic("Store-ID catalog lookup", song, observation))
                        return SongResolutionOutcome(
                            resolution: try await resolution(forCatalogSong: song, observation: observation),
                            diagnostics: diagnostics,
                            actionableFailure: nil
                        )
                    }
                    diagnostics.append(
                        "Store-ID candidate rejected (\(mismatches.joined(separator: ", "))): \(metadataSummary(song)). Trying exact metadata search."
                    )
                } else {
                    diagnostics.append("Store-ID catalog lookup: no result.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                diagnostics.append("Store-ID catalog lookup failed: \(errorSummary(error)).")
                actionableFailure = actionableFailure ?? actionableResolutionFailure(for: error)
            }

            do {
                if let song = try await catalogSongFromDataRequest(with: playbackStoreID) {
                    try Task.checkCancellation()
                    let mismatches = metadataMismatchReasons(
                        song,
                        observation: observation,
                        allowMissingAlbum: true
                    )
                    if mismatches.isEmpty {
                        diagnostics.append(storeIDMatchDiagnostic("Store-ID API lookup", song, observation))
                        return SongResolutionOutcome(
                            resolution: try await resolution(forCatalogSong: song, observation: observation),
                            diagnostics: diagnostics,
                            actionableFailure: nil
                        )
                    }
                    diagnostics.append(
                        "Store-ID API candidate rejected (\(mismatches.joined(separator: ", "))): \(metadataSummary(song)). Trying exact metadata search."
                    )
                } else {
                    diagnostics.append("Store-ID API lookup: no result.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                diagnostics.append("Store-ID API lookup failed: \(errorSummary(error)).")
                actionableFailure = actionableFailure ?? actionableResolutionFailure(for: error)
            }
        } else {
            diagnostics.append("Playback metadata has no store ID.")
        }

        // A playback store-ID lookup can return a stale or mismatched catalog
        // record. The rejected record is never written; continue only through
        // the exact, unique metadata searches below.
        do {
            let result = try await uniqueCatalogSong(for: observation)
            if let catalogSong = result.song {
                try Task.checkCancellation()
                diagnostics.append(searchDiagnostic("Catalog search", result))
                return SongResolutionOutcome(
                    resolution: try await resolution(forCatalogSong: catalogSong, observation: observation),
                    diagnostics: diagnostics,
                    actionableFailure: nil
                )
            }
            diagnostics.append(searchDiagnostic("Catalog search", result))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            diagnostics.append("Catalog search failed: \(errorSummary(error)).")
            actionableFailure = actionableFailure ?? actionableResolutionFailure(for: error)
        }

        do {
            let result = try await uniqueLibrarySong(for: observation)
            guard let librarySong = result.song else {
                diagnostics.append(searchDiagnostic("Library search", result))
                return SongResolutionOutcome(
                    resolution: nil,
                    diagnostics: diagnostics,
                    actionableFailure: actionableFailure
                )
            }
            try Task.checkCancellation()
            let aliases = await catalogAliases(forLibrarySongID: librarySong.id.rawValue)
            diagnostics.append(searchDiagnostic("Library search", result))
            return SongResolutionOutcome(
                resolution: SongResolution(
                    song: librarySong,
                    isInLibrary: true,
                    identifierAliases: aliases.identifiers.union([librarySong.id.rawValue]),
                    identifierAliasesComplete: aliases.isComplete
                ),
                diagnostics: diagnostics,
                actionableFailure: nil
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            diagnostics.append("Library search failed: \(errorSummary(error)).")
            actionableFailure = actionableFailure ?? actionableResolutionFailure(for: error)
            return SongResolutionOutcome(
                resolution: nil,
                diagnostics: diagnostics,
                actionableFailure: actionableFailure
            )
        }
    }

    private func actionableResolutionFailure(for error: Error) -> String? {
        guard let tokenError = error as? MusicTokenRequestError else { return nil }
        switch tokenError {
        case .developerTokenRequestFailed:
            let bundleIdentifier = Bundle.main.bundleIdentifier ?? "this app"
            return "MusicKit couldn't get a developer token. Check MusicKit setup for App ID \(bundleIdentifier)."
        case .userNotSignedIn:
            return "Sign in to Apple Music in the Music app, then reopen Music Triage."
        case .privacyAcknowledgementRequired:
            return "Open the Music app and accept Apple Music’s latest privacy terms, then retry."
        case .permissionDenied:
            return "Allow Music Triage to access Apple Music in Settings."
        case .userTokenRequestFailed, .userTokenRevoked, .unknown:
            return nil
        @unknown default:
            return nil
        }
    }

    private func resolution(
        forCatalogSong song: Song,
        observation: ObservedTrack
    ) async throws -> SongResolution {
        let relationship = await libraryRelationship(for: song.id.rawValue)
        try Task.checkCancellation()

        switch relationship {
        case .present(let libraryIDs):
            return SongResolution(
                song: song,
                isInLibrary: true,
                identifierAliases: libraryIDs.union([song.id.rawValue]),
                identifierAliasesComplete: true
            )
        case .absent:
            return SongResolution(
                song: song,
                isInLibrary: false,
                identifierAliases: [song.id.rawValue],
                identifierAliasesComplete: true
            )
        case .unknown:
            // This is the safe fallback when the catalog relationship cannot be
            // read: an exact, fully paginated library search can still prove
            // membership without equating catalog and library IDs.
            do {
                let result = try await uniqueLibrarySong(for: observation)
                if let librarySong = result.song {
                    let aliases = await catalogAliases(forLibrarySongID: librarySong.id.rawValue)
                    let uniqueExactMetadataMatch = result.exactMatchCount == 1
                    let catalogIDConfirmedByAliases = aliases.isComplete
                        && aliases.identifiers.contains(song.id.rawValue)
                    let aliasLookupUnavailable = !aliases.isComplete

                    // Music Triage accepts one fully paginated, exact metadata match
                    // as the fallback identity when alias lookup is incomplete. A
                    // complete alias result that excludes the catalog ID remains a
                    // contradiction and is rejected.
                    if catalogIDConfirmedByAliases || (aliasLookupUnavailable && uniqueExactMetadataMatch) {
                        return SongResolution(
                            song: librarySong,
                            isInLibrary: true,
                            identifierAliases: aliases.identifiers.union([
                                song.id.rawValue,
                                librarySong.id.rawValue
                            ]),
                            identifierAliasesComplete: aliases.isComplete
                        )
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
            return SongResolution(
                song: song,
                isInLibrary: nil,
                identifierAliases: [song.id.rawValue],
                identifierAliasesComplete: false
            )
        }
    }

    private func catalogSong(with storeID: String) async throws -> Song? {
        var request = MusicCatalogResourceRequest<Song>(
            matching: \.id,
            equalTo: MusicItemID(storeID)
        )
        request.limit = 1
        return try await request.response().items.first
    }

    private func catalogSongFromDataRequest(with storeID: String) async throws -> Song? {
        guard isValidStoreID(storeID) else { return nil }
        let countryCode = try await MusicDataRequest.currentCountryCode

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.music.apple.com"
        components.path = "/v1/catalog/\(countryCode.lowercased())/songs/\(storeID)"

        guard let url = components.url else { return nil }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        let payload = try JSONDecoder().decode(CatalogSongsPayload.self, from: response.data)
        return payload.data.first
    }

    private func libraryRelationship(for catalogID: String) async -> LibraryRelationshipResult {
        guard isValidStoreID(catalogID),
              let countryCode = try? await MusicDataRequest.currentCountryCode else {
            return .unknown
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.music.apple.com"
        components.path = "/v1/catalog/\(countryCode.lowercased())/songs/\(catalogID)"
        components.queryItems = [URLQueryItem(name: "relate", value: "library")]
        guard let url = components.url else { return .unknown }

        do {
            let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
            let payload = try JSONDecoder().decode(CatalogSongPayload.self, from: response.data)
            guard let resource = payload.data.first,
                  resource.type == "songs",
                  resource.id == catalogID,
                  let relationship = resource.relationships?.library,
                  let firstPage = relationship.data else {
                return .unknown
            }
            guard firstPage.allSatisfy({ $0.type == "library-songs" }) else { return .unknown }

            var identifiers = Set(firstPage.map(\.id))
            var next = relationship.next
            var currentURL = url
            while let nextURLString = next {
                guard let nextURL = validatedNextURL(nextURLString, relativeTo: currentURL) else {
                    return .unknown
                }
                let nextResponse = try await MusicDataRequest(urlRequest: URLRequest(url: nextURL)).response()
                let nextPayload = try JSONDecoder().decode(LibrarySongsPayload.self, from: nextResponse.data)
                guard let pageData = nextPayload.data else {
                    return .unknown
                }
                guard pageData.allSatisfy({ $0.type == "library-songs" }) else { return .unknown }
                identifiers.formUnion(pageData.map(\.id))
                next = nextPayload.next
                currentURL = nextURL
            }

            return identifiers.isEmpty ? .absent : .present(identifiers)
        } catch {
            return .unknown
        }
    }

    private func uniqueLibrarySong(for observation: ObservedTrack) async throws -> ExactSongMatchResult {
        var request = MusicLibrarySearchRequest(
            term: "\(observation.title) \(observation.artist)",
            types: [Song.self]
        )
        request.limit = 10
        let response = try await request.response()
        let songs = try await allSongs(from: response.songs)
        return uniqueExactMatch(from: songs, observation: observation)
    }

    private func uniqueCatalogSong(for observation: ObservedTrack) async throws -> ExactSongMatchResult {
        var request = MusicCatalogSearchRequest(
            term: "\(observation.title) \(observation.artist)",
            types: [Song.self]
        )
        request.limit = 10
        let response = try await request.response()
        let songs = try await allSongs(from: response.songs)
        return uniqueExactMatch(from: songs, observation: observation)
    }

    private func allSongs(from initialPage: MusicItemCollection<Song>) async throws -> [Song] {
        var page = initialPage
        var songs = Array(page)
        while page.hasNextBatch {
            try Task.checkCancellation()
            guard let nextPage = try await page.nextBatch() else {
                throw MusicTriageServiceError.incompletePagination
            }
            page = nextPage
            songs.append(contentsOf: page)
        }
        return songs
    }

    private func uniqueExactMatch(
        from songs: [Song],
        observation: ObservedTrack
    ) -> ExactSongMatchResult {
        var exactMatches: [Song] = []
        var mismatchCounts: [String: Int] = [:]
        let observedAlbum = normalize(observation.albumTitle ?? "")
        var missingAlbumCount = 0

        for song in songs {
            let candidateAlbum = normalize(song.albumTitle ?? "")
            if !observedAlbum.isEmpty && candidateAlbum.isEmpty {
                missingAlbumCount += 1
            }

            let mismatches = metadataMismatchReasons(song, observation: observation)
            if mismatches.isEmpty {
                exactMatches.append(song)
            } else {
                for mismatch in mismatches {
                    mismatchCounts[mismatch, default: 0] += 1
                }
            }
        }

        return ExactSongMatchResult(
            song: exactMatches.count == 1 ? exactMatches.first : nil,
            exactMatchCount: exactMatches.count,
            candidateCount: songs.count,
            mismatchCounts: mismatchCounts,
            missingAlbumCount: missingAlbumCount
        )
    }

    private func metadataMismatchReasons(
        _ song: Song,
        observation: ObservedTrack,
        allowMissingAlbum: Bool = false
    ) -> [String] {
        var mismatches: [String] = []
        if normalize(song.title) != observation.normalizedTitle {
            mismatches.append("title")
        }
        if normalize(song.artistName) != observation.normalizedArtist {
            mismatches.append("artist")
        }
        let observedAlbum = normalize(observation.albumTitle ?? "")
        let catalogAlbum = normalize(song.albumTitle ?? "")
        if !observedAlbum.isEmpty,
           observedAlbum != catalogAlbum,
           !(allowMissingAlbum && catalogAlbum.isEmpty) {
            mismatches.append("album")
        }
        return mismatches
    }

    private func metadataSummary(_ song: Song) -> String {
        "title=\(song.title), artist=\(song.artistName), album=\(song.albumTitle ?? "none")"
    }

    private func storeIDMatchDiagnostic(
        _ label: String,
        _ song: Song,
        _ observation: ObservedTrack
    ) -> String {
        let observedAlbum = normalize(observation.albumTitle ?? "")
        let candidateAlbum = normalize(song.albumTitle ?? "")
        let albumNote = !observedAlbum.isEmpty && candidateAlbum.isEmpty
            ? " Catalog album unavailable; title and artist matched."
            : " Metadata matched."
        return "\(label):\(albumNote) \(metadataSummary(song))."
    }

    private func searchDiagnostic(_ label: String, _ result: ExactSongMatchResult) -> String {
        var details: [String] = []
        if result.exactMatchCount > 1 {
            details.append("\(result.exactMatchCount) exact matches")
        } else if result.exactMatchCount == 1 {
            details.append("one exact match")
        } else {
            details.append("no exact matches")
        }

        details.append("\(result.candidateCount) candidates")
        for field in ["title", "artist", "album"] {
            if let count = result.mismatchCounts[field], count > 0 {
                details.append("\(count) \(field) mismatches")
            }
        }
        if result.missingAlbumCount > 0 {
            details.append("album missing on \(result.missingAlbumCount)")
        }

        return "\(label): \(details.joined(separator: ", ")); expected one exact match."
    }

    private func errorSummary(_ error: Error) -> String {
        if let tokenError = error as? MusicTokenRequestError {
            switch tokenError {
            case .developerTokenRequestFailed:
                let bundleIdentifier = Bundle.main.bundleIdentifier ?? "the current app"
                return "MusicKit couldn't get a developer token. Check MusicKit setup for App ID \(bundleIdentifier)."
            case .permissionDenied:
                return "MusicKit access was denied for this app."
            case .privacyAcknowledgementRequired:
                return "Apple Music requires a privacy acknowledgement in the Music app."
            case .userNotSignedIn:
                return "The device isn't signed in to Apple Music."
            case .userTokenRequestFailed:
                return "MusicKit couldn't get a user token for Apple Music requests."
            case .userTokenRevoked:
                return "Apple Music access was revoked. Reauthorize Music Triage in Settings."
            case .unknown:
                return "MusicKit returned an unknown token error: \(shortErrorText(tokenError.localizedDescription))."
            @unknown default:
                return "MusicKit returned an unrecognized token error: \(shortErrorText(tokenError.localizedDescription))."
            }
        }

        if let requestError = error as? MusicDataRequest.Error {
            let details = shortErrorText(requestError.detailText)
            return "Apple Music API HTTP \(requestError.status), code \(requestError.code), \(requestError.title): \(details)"
        }

        let nsError = error as NSError
        let details = shortErrorText(nsError.localizedDescription)
        return "\(nsError.domain) (\(nsError.code)): \(details)"
    }

    private func shortErrorText(_ text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > 240 else { return cleaned }
        return String(cleaned.prefix(240)) + "…"
    }

    private func catalogAliases(forLibrarySongID librarySongID: String) async -> CatalogAliasResolution {
        guard isValidResourceID(librarySongID) else {
            return CatalogAliasResolution(identifiers: [], isComplete: false)
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.music.apple.com"
        components.path = "/v1/me/library/songs/\(librarySongID)/catalog"
        guard let url = components.url else {
            return CatalogAliasResolution(identifiers: [], isComplete: false)
        }

        do {
            let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
            var payload = try JSONDecoder().decode(CatalogRelationshipPayload.self, from: response.data)
            guard let firstPage = payload.data else {
                return CatalogAliasResolution(identifiers: [], isComplete: false)
            }
            guard firstPage.allSatisfy({ $0.type == "songs" }) else {
                return CatalogAliasResolution(identifiers: [], isComplete: false)
            }

            var identifiers = Set(firstPage.map(\.id))
            var currentURL = url
            while let nextURLString = payload.next {
                guard let nextURL = validatedNextURL(nextURLString, relativeTo: currentURL) else {
                    return CatalogAliasResolution(identifiers: identifiers, isComplete: false)
                }
                let nextResponse = try await MusicDataRequest(urlRequest: URLRequest(url: nextURL)).response()
                payload = try JSONDecoder().decode(CatalogRelationshipPayload.self, from: nextResponse.data)
                guard let pageData = payload.data else {
                    return CatalogAliasResolution(identifiers: identifiers, isComplete: false)
                }
                guard pageData.allSatisfy({ $0.type == "songs" }) else {
                    return CatalogAliasResolution(identifiers: identifiers, isComplete: false)
                }
                identifiers.formUnion(pageData.map(\.id))
                currentURL = nextURL
            }

            return CatalogAliasResolution(identifiers: identifiers, isComplete: true)
        } catch {
            return CatalogAliasResolution(identifiers: [], isComplete: false)
        }
    }

    private func safeMembershipState(
        for identifierAliases: Set<String>,
        matching song: Song,
        aliasesComplete: Bool
    ) async -> MembershipState {
        MembershipState(
            isKeeper: await safePlaylistMembership(
                for: .keepers,
                identifiers: identifierAliases,
                matching: song,
                aliasesComplete: aliasesComplete
            ),
            isTriaged: await safePlaylistMembership(
                for: .triage,
                identifiers: identifierAliases,
                matching: song,
                aliasesComplete: aliasesComplete
            )
        )
    }

    private func safePlaylistMembership(
        for logicalPlaylist: LogicalPlaylist,
        identifiers: Set<String>,
        matching song: Song,
        aliasesComplete: Bool
    ) async -> Bool? {
        do {
            guard let playlist = try await playlistResolver.locateExistingPlaylist(for: logicalPlaylist) else {
                return false
            }
            let hydrated = try await playlist.with([.entries])
            guard var entries = hydrated.entries else { return nil }
            var hasUnresolvedEntry = false
            var everyEntryHasComparableMetadata = true

            while true {
                if entries.contains(where: { entry in
                    if let itemID = entry.item?.id.rawValue, identifiers.contains(itemID) {
                        return true
                    }
                    let metadataComplete = hasComparableMetadata(entry, song: song)
                    if !metadataComplete {
                        everyEntryHasComparableMetadata = false
                    }
                    let itemIsUnresolved: Bool
                    if case nil = entry.item {
                        itemIsUnresolved = true
                    } else {
                        itemIsUnresolved = false
                    }
                    if (!aliasesComplete || itemIsUnresolved) && !metadataComplete {
                        hasUnresolvedEntry = true
                    }
                    return matchesSong(entry, song: song, identifiers: identifiers, aliasesComplete: aliasesComplete)
                }) {
                    return true
                }

                guard entries.hasNextBatch else {
                    let absenceIsKnown = aliasesComplete || everyEntryHasComparableMetadata
                    return absenceIsKnown && !hasUnresolvedEntry ? false : nil
                }
                try Task.checkCancellation()
                guard let nextBatch = try await entries.nextBatch() else { return nil }
                entries = nextBatch
            }
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
    }

    private func addToLibrary(song: Song) async throws -> Bool {
        do {
            try await MusicLibrary.shared.add(song)
            return true
        } catch let error as MusicLibrary.Error where error == .itemAlreadyAdded {
            // A concurrent add still proves the song is now in the library.
            return true
        }
    }

    private func isValidStoreID(_ value: String) -> Bool {
        value.range(of: "^[0-9]+$", options: .regularExpression) != nil
    }

    private func isValidResourceID(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }

    private func validatedNextURL(_ value: String, relativeTo baseURL: URL) -> URL? {
        guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              url.scheme == "https",
              url.host == "api.music.apple.com" else {
            return nil
        }
        return url
    }

    private func normalize(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}

private struct CatalogSongPayload: Decodable {
    let data: [CatalogSongResource]
}

private struct CatalogRelationshipPayload: Decodable {
    let data: [CatalogRelationshipResource]?
    let next: String?
}

private struct CatalogRelationshipResource: Decodable {
    let id: String
    let type: String
}

private struct CatalogSongsPayload: Decodable {
    let data: MusicItemCollection<Song>
}

private struct CatalogSongResource: Decodable {
    let id: String
    let type: String?
    let attributes: CatalogSongAttributes?
    let relationships: CatalogSongRelationships?
}

private struct CatalogSongAttributes: Decodable {
    let name: String
    let artistName: String
    let albumName: String?
}

private struct CatalogSongRelationships: Decodable {
    let library: LibrarySongsRelationship?
}

private struct LibrarySongsRelationship: Decodable {
    let data: [LibrarySongResource]?
    let next: String?
}

private struct LibrarySongResource: Decodable {
    let id: String
    let type: String
}

private struct LibrarySongsPayload: Decodable {
    let data: [LibrarySongResource]?
    let next: String?
}
