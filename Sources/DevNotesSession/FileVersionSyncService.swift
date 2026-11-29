import DevNotesCore
import Foundation

/// The production `SyncService`. DevNotes syncs through iCloud Drive (the ubiquity container the
/// notes live in) plus `NSUbiquitousKeyValueStore` for pins and settings; there is no CloudKit
/// record sync. What this service does is the part of sync the app has to handle itself: find the
/// conflict versions iCloud recorded (`NSFileVersion`) and clear each one once the user has merged
/// it. It was called `CloudKitSyncService` and created a `CKContainer` it never used; it's named for
/// what it does now, and the CloudKit and push entitlements are gone with it.
///
/// It never reads or writes notes itself: the scan and the clean-up are injected (in the app,
/// `FileNoteStore.captureConflicts` and `FileNoteStore.resolveFileVersionConflict`), and the merged
/// body is saved by the caller BEFORE `resolve` runs, so a failed save never loses a version.
public actor FileVersionSyncService: SyncService {
    private let conflictProvider: @Sendable () async -> [ConflictRecord]
    private let conflictResolver: @Sendable (NoteID, String?) async -> Void

    private var currentStatus: SyncStatus = .idle
    private var queue = ConflictQueue()
    private var didStart = false

    /// - Parameter conflictProvider: scans for the conflicts waiting now, one record per note.
    /// - Parameter conflictResolver: marks the merged version (note ID, version token) resolved on
    ///   disk, so the next scan moves on to the next waiting version, if any.
    public init(
        conflictProvider: @escaping @Sendable () async -> [ConflictRecord] = { [] },
        conflictResolver: @escaping @Sendable (NoteID, String?) async -> Void = { _, _ in }
    ) {
        self.conflictProvider = conflictProvider
        self.conflictResolver = conflictResolver
    }

    public func status() async -> SyncStatus { currentStatus }

    public func start() async {
        guard didStart == false else { return }
        didStart = true
        currentStatus = .syncing
        await rescan()
        currentStatus = .idle
    }

    public func stop() async {
        currentStatus = .idle
    }

    /// A fresh scan every time: a conflict resolved on another device, or one that has just
    /// appeared, is reflected immediately (the queue used to only ever grow until relaunch).
    public func pendingConflicts() async -> [ConflictRecord] {
        await rescan()
        return queue.pending
    }

    public func resolve(_ id: NoteID, mergedBody: String) async throws {
        guard let conflict = queue.pending.first(where: { $0.id == id }) else { throw RepositoryError.notFound(id) }
        try await resolve(conflict, mergedBody: mergedBody)
    }

    public func resolve(_ conflict: ConflictRecord, mergedBody: String) async throws {
        queue.resolve(conflict.id)
        await conflictResolver(conflict.id, conflict.versionToken)
    }

    private func rescan() async {
        queue = ConflictQueue(await conflictProvider())
    }
}
