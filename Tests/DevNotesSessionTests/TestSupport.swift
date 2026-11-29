import DevNotesCore
import Foundation

/// A repository wrapper whose `load` of one chosen note waits until the test opens the gate, so the
/// "a slower select finishes after a newer one" race can be reproduced deterministically.
actor GatedRepository: NoteRepository {
    let inner: InMemoryNoteRepository
    private var gatedID: NoteID?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isWaiting = false

    init(_ inner: InMemoryNoteRepository) { self.inner = inner }

    func gate(_ id: NoteID) { gatedID = id }

    func open() {
        gatedID = nil
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    func summaries() async throws -> [NoteSummary] { try await inner.summaries() }
    func listing() async throws -> NoteListing { try await inner.listing() }
    func save(_ note: Note) async throws { try await inner.save(note) }
    func save(_ note: Note, ifCurrentBodyIs expectedBody: String?) async throws {
        try await inner.save(note, ifCurrentBodyIs: expectedBody)
    }
    func delete(_ id: NoteID) async throws { try await inner.delete(id) }

    func load(_ id: NoteID) async throws -> Note {
        if id == gatedID {
            isWaiting = true
            await withCheckedContinuation { waiters.append($0) }
            isWaiting = false
        }
        return try await inner.load(id)
    }
}

/// A sync service that records what it was asked to resolve.
actor RecordingSync: SyncService {
    private var queue: [ConflictRecord]
    private(set) var resolved: [ConflictRecord] = []

    init(_ conflicts: [ConflictRecord] = []) { queue = conflicts }

    func inject(_ conflict: ConflictRecord) { queue.append(conflict) }

    func status() async -> SyncStatus { .idle }
    func start() async {}
    func stop() async {}
    func pendingConflicts() async -> [ConflictRecord] { queue }
    func resolve(_ id: NoteID, mergedBody: String) async throws {
        guard let conflict = queue.first(where: { $0.id == id }) else { throw RepositoryError.notFound(id) }
        try await resolve(conflict, mergedBody: mergedBody)
    }
    func resolve(_ conflict: ConflictRecord, mergedBody: String) async throws {
        resolved.append(conflict)
        queue.removeAll { $0.id == conflict.id }
    }
}

func note(_ id: String, _ body: String, minute: Double = 0) -> Note {
    let date = Date(timeIntervalSince1970: 1_000_000 + minute * 60)
    return Note(id: NoteID(id), body: body, createdAt: date, modifiedAt: date)
}

/// Polls `condition` (yielding between checks) until it holds or ~2 s pass.
@MainActor
func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// A fresh empty folder under the temporary directory.
func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("DevNotesTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// True when `id` is gone from `repo`. (A plain function rather than `#expect(throws:)`: the Swift 6.0
/// toolchain CI uses rejects that macro's closure inside a `@MainActor` suite.)
func isMissing(_ repo: InMemoryNoteRepository, _ id: String) async -> Bool {
    do {
        _ = try await repo.load(NoteID(id))
        return false
    } catch {
        return (error as? RepositoryError) == .notFound(NoteID(id))
    }
}
