import Foundation

/// One captured version of a note involved in a sync conflict. Under v1's last-writer-wins
/// record resolution, these pre-conflict versions are captured (via `NSFileVersion` in the
/// shell) and surfaced to the merge UI — never silently discarded.
public struct NoteVersion: Equatable, Sendable, Codable {
    public var body: String
    public var modifiedAt: Date
    public var deviceName: String

    public init(body: String, modifiedAt: Date, deviceName: String) {
        self.body = body
        self.modifiedAt = modifiedAt
        self.deviceName = deviceName
    }
}

/// A conflict on a single note: the local version (`mine`), the incoming version (`theirs`),
/// and the common ancestor (`base`) when one is known.
public struct ConflictRecord: Equatable, Sendable, Identifiable, Codable {
    public var id: NoteID
    public var base: NoteVersion?
    public var mine: NoteVersion
    public var theirs: NoteVersion
    /// Identifies the one on-disk conflict version `theirs` was read from (an iCloud
    /// `NSFileVersion`), so resolving marks exactly that version resolved and leaves any other
    /// unresolved versions to be merged next. `nil` for a conflict DevNotes detected itself (the
    /// file changed on disk under an unsaved edit), which has no file version behind it.
    public var versionToken: String?
    /// How many further unresolved versions of this note are waiting after this one (three or more
    /// devices edited it offline). They are merged one at a time, each onto the previous result.
    public var remainingVersions: Int?

    public init(
        id: NoteID,
        base: NoteVersion?,
        mine: NoteVersion,
        theirs: NoteVersion,
        versionToken: String? = nil,
        remainingVersions: Int? = nil
    ) {
        self.id = id
        self.base = base
        self.mine = mine
        self.theirs = theirs
        self.versionToken = versionToken
        self.remainingVersions = remainingVersions
    }
}

/// Pure FIFO queue of unresolved conflicts, so that if several arise while offline the user
/// can resolve them one at a time on reconnect. A value type / state machine — no I/O, fully
/// testable. Enqueuing a conflict for a note that is already queued updates it in place
/// (keeping its position) rather than duplicating.
public struct ConflictQueue: Equatable, Sendable {
    public private(set) var pending: [ConflictRecord]

    public init(_ pending: [ConflictRecord] = []) {
        self.pending = pending
    }

    public var isEmpty: Bool { pending.isEmpty }
    public var count: Int { pending.count }

    /// The conflict the user should resolve next.
    public var current: ConflictRecord? { pending.first }

    public mutating func enqueue(_ conflict: ConflictRecord) {
        if let index = pending.firstIndex(where: { $0.id == conflict.id }) {
            pending[index] = conflict
        } else {
            pending.append(conflict)
        }
    }

    /// Removes the conflict for `id` (e.g. once resolved). Returns whether one was removed.
    @discardableResult
    public mutating func resolve(_ id: NoteID) -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return false }
        pending.remove(at: index)
        return true
    }

    /// Removes and returns the current conflict.
    @discardableResult
    public mutating func resolveCurrent() -> ConflictRecord? {
        guard pending.isEmpty == false else { return nil }
        return pending.removeFirst()
    }
}

/// One unresolved on-disk conflict version of a note, reduced to what the merge order needs.
public struct ConflictVersionInfo: Equatable, Sendable {
    public var token: String
    public var modifiedAt: Date

    public init(token: String, modifiedAt: Date) {
        self.token = token
        self.modifiedAt = modifiedAt
    }
}

/// The order in which several conflicting versions of one note are merged. With three or more
/// devices, iCloud can record more than one conflict version; each is surfaced in turn, oldest
/// first, and merged onto the result of the previous merge, so none is discarded unseen.
public enum ConflictVersionPlan {
    /// The version to merge next and how many are still waiting after it, or nil when none are.
    public static func next(of versions: [ConflictVersionInfo]) -> (version: ConflictVersionInfo, remaining: Int)? {
        let ordered = versions.sorted { ($0.modifiedAt, $0.token) < ($1.modifiedAt, $1.token) }
        guard let first = ordered.first else { return nil }
        return (first, ordered.count - 1)
    }

    /// The tokens to mark resolved after the user merged `token`: exactly that one version. A nil
    /// token (a conflict DevNotes detected itself, with no file version behind it) resolves none.
    public static func tokensToResolve(after token: String?, among versions: [ConflictVersionInfo]) -> Set<String> {
        guard let token else { return [] }
        return Set(versions.map(\.token).filter { $0 == token })
    }

    /// Old versions may be deleted from the version store only once none is left unresolved.
    public static func mayRemoveStoredVersions(unresolvedRemaining: Int) -> Bool {
        unresolvedRemaining == 0
    }
}
