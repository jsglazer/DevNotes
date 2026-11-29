import Foundation

public enum RepositoryError: Error, Equatable, Sendable {
    case notFound(NoteID)
    /// A guarded save found the file no longer holds the body the editor started from: another
    /// device (or app) changed it in between. Carries what is on disk now, so the caller can offer
    /// a merge instead of overwriting it.
    case changedOnDisk(NoteID, current: String)
    /// The notes folder itself couldn't be listed (as opposed to "it is empty").
    case listingFailed(String)
    /// A write failed (disk full, iCloud quota, sandbox denial); carries the system's reason.
    case writeFailed(String)
}

/// A listing of the notes folder. `pendingIDs` are notes known to exist that aren't readable yet
/// (an iCloud placeholder not downloaded, a file mid-write): they're missing from `summaries`, but
/// they are NOT gone, so nothing keyed by them (pins, caret positions) may be pruned.
public struct NoteListing: Equatable, Sendable {
    public var summaries: [NoteSummary]
    public var pendingIDs: Set<String>

    public init(summaries: [NoteSummary], pendingIDs: Set<String> = []) {
        self.summaries = summaries
        self.pendingIDs = pendingIDs
    }
}

/// The storage boundary. The file-backed iCloud store and the in-memory test fake both
/// implement this; **no SwiftUI view ever fetches through anything but this protocol**, and
/// no CloudKit type appears in its signatures. Injected into the shell — never a singleton.
public protocol NoteRepository: Sendable {
    /// All notes as summaries, sorted most-recently-modified first.
    func summaries() async throws -> [NoteSummary]
    func load(_ id: NoteID) async throws -> Note
    func save(_ note: Note) async throws
    /// Writes `note` only when the file still holds `expectedBody` (the body the caller loaded or
    /// last saved). Throws `RepositoryError.changedOnDisk` when it doesn't, so a remote edit that
    /// landed in between becomes a conflict instead of being overwritten. A missing file is
    /// written (re-created), and `expectedBody == nil` means "no expectation".
    func save(_ note: Note, ifCurrentBodyIs expectedBody: String?) async throws
    func delete(_ id: NoteID) async throws
    /// The full listing, including notes that exist but can't be read yet. Throws when the folder
    /// itself can't be listed — never reports an error as an empty folder.
    func listing() async throws -> NoteListing
}

public extension NoteRepository {
    /// Default: load, compare, write. Implementations that can do it atomically (the file store,
    /// under one coordinated write) override this.
    func save(_ note: Note, ifCurrentBodyIs expectedBody: String?) async throws {
        if let expectedBody, let current = try? await load(note.id), current.body != expectedBody {
            throw RepositoryError.changedOnDisk(note.id, current: current.body)
        }
        try await save(note)
    }

    func listing() async throws -> NoteListing {
        NoteListing(summaries: try await summaries())
    }
}

/// Which pins survive a refresh of the notes list. A pin is dropped only when its note is truly
/// gone: absent from a listing that succeeded, isn't still downloading, and was taken once the
/// iCloud metadata query had finished gathering. A failed or partial listing prunes nothing —
/// otherwise a first launch on a new device (before iCloud Documents arrive) wiped every pin on
/// every device.
public enum PinPruning {
    public static func surviving(
        pins: [String],
        listing: NoteListing?,
        listingIsAuthoritative: Bool
    ) -> [String] {
        guard let listing, listingIsAuthoritative else { return pins }
        let known = Set(listing.summaries.map(\.id.rawValue)).union(listing.pendingIDs)
        return pins.filter { known.contains($0) }
    }
}

public enum SyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case offline
    case failed(String)
}

/// The sync boundary. Notes sync through iCloud Drive; what sits behind this protocol is the part the
/// app handles itself — finding the conflict versions iCloud recorded and clearing each once it's
/// merged — so the headless suite runs against an in-memory fake. Started lazily, off the launch
/// path.
public protocol SyncService: Sendable {
    func status() async -> SyncStatus
    func start() async
    func stop() async
    /// Conflicts captured since the last resolution, oldest first.
    func pendingConflicts() async -> [ConflictRecord]
    /// Records the user's merged result for a conflicted note and clears it from the queue.
    func resolve(_ id: NoteID, mergedBody: String) async throws
    /// Clears exactly the conflict version `conflict` was captured from (by its `versionToken`).
    /// The caller has already saved `mergedBody`; this only marks the version resolved.
    func resolve(_ conflict: ConflictRecord, mergedBody: String) async throws
}

public extension SyncService {
    func resolve(_ conflict: ConflictRecord, mergedBody: String) async throws {
        try await resolve(conflict.id, mergedBody: mergedBody)
    }
}

extension RepositoryError: LocalizedError {
    /// What the user reads in the alert: the system's own reason where there is one.
    public var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "\(id.displayFileName ?? "The note") couldn't be found."
        case .changedOnDisk:
            return "The note changed on another device."
        case .listingFailed(let reason):
            return "The notes folder couldn't be read: \(reason)"
        case .writeFailed(let reason):
            return reason
        }
    }
}
