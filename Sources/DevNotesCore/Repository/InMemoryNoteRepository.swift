import Foundation

/// Deterministic, in-memory implementation of `NoteRepository` and `SyncService` used by the
/// ENTIRE headless test suite. An `actor` so it is `Sendable` and free of data races; it holds
/// no clock, no filesystem, no network — callers pass in any dates, so tests are repeatable.
public actor InMemoryNoteRepository: NoteRepository, SyncService {
    private var notes: [NoteID: Note]
    private var conflicts: ConflictQueue
    private var currentStatus: SyncStatus
    /// Merged bodies recorded via `resolve`, exposed for test assertions.
    public private(set) var resolvedBodies: [NoteID: String] = [:]

    public init(notes: [Note] = [], conflicts: [ConflictRecord] = [], status: SyncStatus = .idle) {
        self.notes = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        self.conflicts = ConflictQueue(conflicts)
        self.currentStatus = status
    }

    // MARK: NoteRepository

    public func summaries() async throws -> [NoteSummary] {
        NoteSummary.sortedByModified(notes.values.map(NoteSummary.init))
    }

    public func load(_ id: NoteID) async throws -> Note {
        guard let note = notes[id] else { throw RepositoryError.notFound(id) }
        return note
    }

    public func save(_ note: Note) async throws {
        if let saveError { throw saveError }
        notes[note.id] = note
    }

    public func save(_ note: Note, ifCurrentBodyIs expectedBody: String?) async throws {
        if let expectedBody, let current = notes[note.id], current.body != expectedBody {
            throw RepositoryError.changedOnDisk(note.id, current: current.body)
        }
        if let saveError { throw saveError }
        notes[note.id] = note
    }

    public func delete(_ id: NoteID) async throws {
        guard notes.removeValue(forKey: id) != nil else { throw RepositoryError.notFound(id) }
    }

    public func listing() async throws -> NoteListing {
        if let listingError { throw RepositoryError.listingFailed(listingError) }
        return NoteListing(summaries: try await summaries(), pendingIDs: pendingIDs)
    }

    // MARK: SyncService

    public func status() async -> SyncStatus { currentStatus }
    public func start() async { currentStatus = .syncing }
    public func stop() async { currentStatus = .idle }

    public func pendingConflicts() async -> [ConflictRecord] { conflicts.pending }

    public func resolve(_ id: NoteID, mergedBody: String) async throws {
        guard conflicts.resolve(id) else { throw RepositoryError.notFound(id) }
        resolvedBodies[id] = mergedBody
        if var note = notes[id] {
            note.body = mergedBody
            notes[id] = note
        }
    }

    // MARK: Test seams

    /// Injects a conflict, as the sync engine would on detecting a divergent record.
    public func injectConflict(_ conflict: ConflictRecord) {
        conflicts.enqueue(conflict)
    }

    public func setStatus(_ status: SyncStatus) {
        currentStatus = status
    }

    /// When set, `listing()` throws, as a folder that can't be read would.
    private var listingError: String?
    /// IDs `listing()` reports as present but not yet readable (not downloaded).
    private var pendingIDs: Set<String> = []
    /// Fails `save` with this error, as a full disk or a sandbox denial would.
    private var saveError: RepositoryError?

    public func failListing(_ message: String?) { listingError = message }
    public func setPending(_ ids: Set<String>) { pendingIDs = ids }
    public func failSaves(_ error: RepositoryError?) { saveError = error }

    /// Changes a note behind the app's back, as another device's synced edit would.
    public func simulateRemoteEdit(_ id: NoteID, body: String) {
        guard var note = notes[id] else { return }
        note.body = body
        notes[id] = note
    }
}
