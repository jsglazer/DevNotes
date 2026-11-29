import DevNotesCore
import Foundation

/// The source of truth: one Markdown (`.md`) file per note. Implements the Core `NoteRepository`
/// boundary over a directory (the app's iCloud ubiquity container in production, or any local
/// directory in tests/previews). Conflict capture uses `NSFileVersion`.
///
/// Every read and write of a note goes through `NSFileCoordinator`, as Apple requires for files in
/// an iCloud ubiquity container: an uncoordinated write races the iCloud daemon, and a remote edit
/// landing in that window was overwritten without iCloud ever recording a conflict. A guarded save
/// (`save(_:ifCurrentBodyIs:)`) does its check and its write inside one coordinated write, so
/// nothing can slip in between them.
///
/// This is an OS-service adapter: it does file I/O and nothing else, and it holds no CloudKit types.
public actor FileNoteStore: NoteRepository {
    /// The notes directory (iCloud ubiquity container in production, a local dir in tests). Exposed
    /// as `nonisolated` so the composition root can hand it to a `DirectoryWatcher` without awaiting
    /// the actor; it is an immutable `Sendable` value, so this is safe.
    public nonisolated let directory: URL

    /// True when `directory` lives in the iCloud ubiquity container, so the composition root can
    /// decide whether ubiquity-specific machinery (metadata-query download triggering) applies.
    public nonisolated let isUbiquitous: Bool

    /// The name recorded as "mine" in a captured conflict.
    private let deviceName: String

    /// Whether `delete` may use the system Trash. Off in tests, so a test never touches the user's
    /// Trash; deletes then go to the recoverable folder inside the notes directory.
    private let useSystemTrash: Bool

    /// Where a deleted note goes when there's no system Trash (iOS, sandbox refusals): a hidden
    /// folder inside the notes directory, so it syncs with the notes and can be recovered from the
    /// Files app on any device. Entries older than `recoverableDays` are purged on the next delete.
    public nonisolated var recoverableDirectory: URL {
        directory.appendingPathComponent(".Recently Deleted", isDirectory: true)
    }
    public static let recoverableDays = 30

    // Each access resolves the process-wide `FileManager.default` inside the actor's isolation,
    // so no non-Sendable instance ever crosses an isolation boundary.
    private var fileManager: FileManager { .default }

    /// Summaries already built for files whose modification date hasn't changed since, keyed by
    /// file name. `listing()` runs after every debounced save and every directory event, so
    /// without this every keystroke-pause re-read the full body of *every* note in the folder.
    private var summaryCache: [String: (modified: Date, summary: NoteSummary)] = [:]

    public init(directory: URL, isUbiquitous: Bool = false, deviceName: String = "This device", useSystemTrash: Bool = true) {
        self.directory = directory
        self.isUbiquitous = isUbiquitous
        self.deviceName = deviceName
        self.useSystemTrash = useSystemTrash
    }

    /// Resolves the iCloud ubiquity container's Documents directory, falling back to a local
    /// Application Support directory when iCloud is unavailable (offline-first).
    public static func makeDefault(deviceName: String) -> FileNoteStore {
        let fileManager = FileManager.default
        let directory: URL
        let isUbiquitous: Bool
        if let ubiquity = fileManager.url(forUbiquityContainerIdentifier: nil) {
            directory = ubiquity.appendingPathComponent("Documents", isDirectory: true)
            isUbiquitous = true
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            directory = support.appendingPathComponent("DevNotes", isDirectory: true)
            isUbiquitous = false
        }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return FileNoteStore(directory: directory, isUbiquitous: isUbiquitous, deviceName: deviceName)
    }

    private func url(for id: NoteID) -> URL {
        // IDs originate from file names, but harden anyway: keeping only the last path component
        // means an ID containing separators or `..` can never address a file outside `directory`.
        directory.appendingPathComponent((id.rawValue as NSString).lastPathComponent)
    }

    // MARK: - Listing

    public func summaries() async throws -> [NoteSummary] {
        try await listing().summaries
    }

    /// Lists the folder. A folder that can't be read throws (it used to come back as an empty
    /// list, which then pruned every pin). Notes that exist but can't be read yet — an iCloud
    /// placeholder (`.Name.md.icloud`), a file not downloaded, a file mid-write — are reported in
    /// `pendingIDs` instead of silently vanishing.
    public func listing() async throws -> NoteListing {
        var keys: Set<URLResourceKey> = [.contentModificationDateKey]
        if isUbiquitous { keys.insert(.ubiquitousItemDownloadingStatusKey) }
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [])
        } catch {
            throw RepositoryError.listingFailed(error.localizedDescription)
        }
        var summaries: [NoteSummary] = []
        var pending: Set<String> = []
        var seen: Set<String> = []
        for fileURL in contents {
            let name = fileURL.lastPathComponent
            if let placeholder = Self.noteName(fromPlaceholder: name) {
                pending.insert(placeholder)
                continue
            }
            guard name.hasPrefix(".") == false, fileURL.pathExtension == "md" else { continue }
            let values = try? fileURL.resourceValues(forKeys: keys)
            if values?.ubiquitousItemDownloadingStatus == .notDownloaded {
                pending.insert(name)
                continue
            }
            let modified = values?.contentModificationDate ?? .distantPast
            seen.insert(name)
            if let cached = summaryCache[name], cached.modified == modified {
                summaries.append(cached.summary)
                continue
            }
            guard let body = try? coordinatedRead(fileURL) else {
                pending.insert(name)
                continue
            }
            let note = Note(id: NoteID(name), body: body, createdAt: modified, modifiedAt: modified)
            let summary = NoteSummary(note)
            summaryCache[name] = (modified, summary)
            summaries.append(summary)
        }
        // Drop cache entries for files that no longer exist so the cache can't grow stale.
        summaryCache = summaryCache.filter { seen.contains($0.key) }
        return NoteListing(summaries: NoteSummary.sortedByModified(summaries), pendingIDs: pending.subtracting(seen))
    }

    /// `.Name.md.icloud` → `Name.md`: the placeholder iCloud keeps for a file not downloaded yet.
    static func noteName(fromPlaceholder name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".md.icloud") else { return nil }
        let inner = String(name.dropFirst().dropLast(".icloud".count))
        return inner.isEmpty ? nil : inner
    }

    // MARK: - Reading and writing

    public func load(_ id: NoteID) async throws -> Note {
        let fileURL = url(for: id)
        guard fileManager.fileExists(atPath: fileURL.path), let body = try? coordinatedRead(fileURL) else {
            throw RepositoryError.notFound(id)
        }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        let values = try? fileURL.resourceValues(forKeys: keys)
        return Note(
            id: id,
            body: body,
            createdAt: values?.creationDate ?? .distantPast,
            modifiedAt: values?.contentModificationDate ?? .distantPast
        )
    }

    public func save(_ note: Note) async throws {
        try await save(note, ifCurrentBodyIs: nil)
    }

    /// The check and the write happen inside ONE coordinated write, so a remote edit can't land
    /// between them. A mismatch throws `RepositoryError.changedOnDisk` with what's there now.
    public func save(_ note: Note, ifCurrentBodyIs expectedBody: String?) async throws {
        let fileURL = url(for: note.id)
        let data = Data(note.body.utf8)
        let id = note.id
        var outcome: Error?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: fileURL,
            options: .forMerging,
            error: &coordinationError
        ) { url in
            do {
                if let expectedBody, FileManager.default.fileExists(atPath: url.path) {
                    let current = try String(contentsOf: url, encoding: .utf8)
                    if current != expectedBody {
                        outcome = RepositoryError.changedOnDisk(id, current: current)
                        return
                    }
                }
                try data.write(to: url, options: [.atomic])
            } catch {
                outcome = RepositoryError.writeFailed(error.localizedDescription)
            }
        }
        if let coordinationError { throw RepositoryError.writeFailed(coordinationError.localizedDescription) }
        if let outcome { throw outcome }
    }

    /// Deletes a note recoverably: to the system Trash where there is one (macOS), otherwise into
    /// `recoverableDirectory` inside the notes folder (iOS, where it used to be a hard `removeItem`
    /// that iCloud then propagated to every device). Never erases outright.
    public func delete(_ id: NoteID) async throws {
        let fileURL = url(for: id)
        guard fileManager.fileExists(atPath: fileURL.path) else { throw RepositoryError.notFound(id) }
        let recoverable = recoverableDirectory
        let trash = useSystemTrash
        var outcome: Error?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: fileURL,
            options: .forDeleting,
            error: &coordinationError
        ) { url in
            let manager = FileManager.default
            if trash, (try? manager.trashItem(at: url, resultingItemURL: nil)) != nil { return }
            do {
                try manager.createDirectory(at: recoverable, withIntermediateDirectories: true)
                let stamp = Int(Date().timeIntervalSince1970)
                let base = (url.lastPathComponent as NSString).deletingPathExtension
                let destination = recoverable.appendingPathComponent("\(base) (deleted \(stamp)).md")
                try manager.moveItem(at: url, to: destination)
            } catch {
                outcome = RepositoryError.writeFailed(error.localizedDescription)
            }
        }
        if let coordinationError { throw RepositoryError.writeFailed(coordinationError.localizedDescription) }
        if let outcome { throw outcome }
        purgeRecoverable(olderThan: Date().addingTimeInterval(-Double(Self.recoverableDays) * 86_400))
    }

    /// Removes recoverable copies deleted before `cutoff`, going by the `(deleted <stamp>)` the
    /// move wrote into each name. Anything without a stamp is left alone.
    func purgeRecoverable(olderThan cutoff: Date) {
        guard let entries = try? fileManager.contentsOfDirectory(at: recoverableDirectory, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            guard let deletedAt = Self.deletionDate(inRecoverableName: entry.lastPathComponent), deletedAt < cutoff else { continue }
            try? fileManager.removeItem(at: entry)
        }
    }

    /// `Name (deleted 1764400000).md` → that date.
    static func deletionDate(inRecoverableName name: String) -> Date? {
        guard let open = name.range(of: "(deleted ", options: .backwards),
              let close = name.range(of: ")", range: open.upperBound..<name.endIndex),
              let seconds = TimeInterval(name[open.upperBound..<close.lowerBound]) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private func coordinatedRead(_ fileURL: URL) throws -> String {
        var result: Result<String, Error> = .failure(CocoaError(.fileReadUnknown))
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: fileURL, options: [], error: &coordinationError) { url in
            result = Result { try String(contentsOf: url, encoding: .utf8) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    // MARK: - Conflict capture

    /// Every note iCloud has recorded conflict versions for, each as one `ConflictRecord` holding
    /// the OLDEST waiting version (`remainingVersions` says how many more follow). Resolving it
    /// marks only that version resolved, so the next scan surfaces the next one, merged onto the
    /// result — a third device's edit is no longer deleted unseen.
    public func captureConflicts() -> [ConflictRecord] {
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
        guard let contents = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: options) else {
            return []
        }
        return contents.filter { $0.pathExtension == "md" }.compactMap { captureConflict(for: NoteID($0.lastPathComponent)) }
    }

    /// The next conflict version waiting for `id`, or `nil` when there is none.
    public func captureConflict(for id: NoteID) -> ConflictRecord? {
        let fileURL = url(for: id)
        let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) ?? []
        guard let plan = ConflictVersionPlan.next(of: versions.map(Self.info)),
              let theirsVersion = versions.first(where: { Self.token(for: $0) == plan.version.token }),
              let currentBody = try? coordinatedRead(fileURL),
              let theirsBody = try? String(contentsOf: theirsVersion.url, encoding: .utf8)
        else { return nil }

        let mine = NoteVersion(body: currentBody, modifiedAt: Date(), deviceName: deviceName)
        let theirs = NoteVersion(
            body: theirsBody,
            modifiedAt: theirsVersion.modificationDate ?? Date(),
            deviceName: theirsVersion.localizedNameOfSavingComputer ?? "Other device"
        )
        return ConflictRecord(
            id: id,
            base: nil,
            mine: mine,
            theirs: theirs,
            versionToken: plan.version.token,
            remainingVersions: plan.remaining
        )
    }

    /// Marks the one conflict version the user just merged (`token`) as resolved. The stored old
    /// versions are removed only once no unresolved version is left, so versions still waiting
    /// their turn are never deleted. The caller saves the merged body BEFORE calling this.
    public func resolveFileVersionConflict(for id: NoteID, token: String?) {
        let fileURL = url(for: id)
        let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) ?? []
        let resolving = ConflictVersionPlan.tokensToResolve(after: token, among: versions.map(Self.info))
        for version in versions where resolving.contains(Self.token(for: version)) {
            version.isResolved = true
        }
        let remaining = NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL)?.count ?? 0
        guard ConflictVersionPlan.mayRemoveStoredVersions(unresolvedRemaining: remaining) else { return }
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: fileURL, options: [], error: &coordinationError) { url in
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }

    private static func token(for version: NSFileVersion) -> String {
        let stamp = version.modificationDate?.timeIntervalSince1970 ?? 0
        return "\(stamp)|\(version.localizedNameOfSavingComputer ?? "")|\(version.url.lastPathComponent)"
    }

    private static func info(_ version: NSFileVersion) -> ConflictVersionInfo {
        ConflictVersionInfo(token: token(for: version), modifiedAt: version.modificationDate ?? .distantPast)
    }
}
