import DevNotesCore
import Foundation
import Testing
@testable import DevNotesSession

/// `FileNoteStore` against a real temporary folder (Update025 audit fixes #3, #5, #7, #8).
@Suite("FileNoteStore")
struct FileStoreTests {
    private func store(_ folder: URL) -> FileNoteStore {
        FileNoteStore(directory: folder, deviceName: "Test Mac", useSystemTrash: false)
    }

    @Test("A guarded save refuses to overwrite a file that changed on disk")
    func guardedSave() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = store(folder)
        let id = NoteID("a.md")
        try await store.save(note("a.md", "Alpha"))
        // Another device's edit lands on disk.
        try "Alpha from iPad".write(to: folder.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)

        await #expect(throws: RepositoryError.changedOnDisk(id, current: "Alpha from iPad")) {
            try await store.save(note("a.md", "Alpha from Mac"), ifCurrentBodyIs: "Alpha")
        }
        #expect(try await store.load(id).body == "Alpha from iPad")

        // Against the right base it writes.
        try await store.save(note("a.md", "Merged"), ifCurrentBodyIs: "Alpha from iPad")
        #expect(try await store.load(id).body == "Merged")
    }

    @Test("A guarded save re-creates a file that's gone")
    func guardedSaveRecreates() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = store(folder)
        try await store.save(note("a.md", "Back"), ifCurrentBodyIs: "Old")
        #expect(try await store.load(NoteID("a.md")).body == "Back")
    }

    @Test("A folder that can't be listed throws instead of looking empty")
    func listingFailureThrows() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        let store = store(missing)
        await #expect(throws: RepositoryError.self) { try await store.listing() }
    }

    @Test("An iCloud placeholder is listed as pending, not dropped")
    func placeholdersArePending() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try "Here".write(to: folder.appendingPathComponent("here.md"), atomically: true, encoding: .utf8)
        try Data().write(to: folder.appendingPathComponent(".away.md.icloud"))
        try Data().write(to: folder.appendingPathComponent(".DS_Store"))

        let listing = try await store(folder).listing()
        #expect(listing.summaries.map(\.id.rawValue) == ["here.md"])
        #expect(listing.pendingIDs == ["away.md"])
        #expect(FileNoteStore.noteName(fromPlaceholder: ".away.md.icloud") == "away.md")
        #expect(FileNoteStore.noteName(fromPlaceholder: "away.md") == nil)
    }

    @Test("Delete moves the note to Recently Deleted instead of erasing it")
    func deleteIsRecoverable() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = store(folder)
        try await store.save(note("a.md", "Keep me"))
        try await store.delete(NoteID("a.md"))

        #expect(try await store.listing().summaries.isEmpty)
        let recovered = try FileManager.default.contentsOfDirectory(at: store.recoverableDirectory, includingPropertiesForKeys: nil)
        #expect(recovered.count == 1)
        #expect(try String(contentsOf: try #require(recovered.first), encoding: .utf8) == "Keep me")
        // The hidden folder is not a note.
        #expect(try await store.listing().pendingIDs.isEmpty)
    }

    @Test("Recently Deleted keeps copies for 30 days, going by the stamp in the name")
    func purgeByStamp() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = store(folder)
        let bin = store.recoverableDirectory
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let now = Date().timeIntervalSince1970
        try "old".write(to: bin.appendingPathComponent("a (deleted \(Int(now - 40 * 86_400))).md"), atomically: true, encoding: .utf8)
        try "new".write(to: bin.appendingPathComponent("b (deleted \(Int(now - 86_400))).md"), atomically: true, encoding: .utf8)
        try "mine".write(to: bin.appendingPathComponent("unstamped.md"), atomically: true, encoding: .utf8)

        await store.purgeRecoverable(olderThan: Date().addingTimeInterval(-30 * 86_400))
        let left = try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted()
        #expect(left.count == 2)
        #expect(left.contains("unstamped.md"))
        #expect(FileNoteStore.deletionDate(inRecoverableName: "x (deleted 100).md") == Date(timeIntervalSince1970: 100))
    }
}

@Suite("BackupBuilder")
struct BackupBuilderTests {
    @Test("Builds a named zip of the notes off the main actor")
    func buildsArchive() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try "# Alpha\nbody".write(to: folder.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        let notes = [NoteSummary(note("a.md", "# Alpha\nbody"))]
        let date = Date(timeIntervalSince1970: 1_764_400_000)

        let backup = try await BackupBuilder.build(directory: folder, notes: notes, date: date)
        #expect(backup.name == BackupBuilder.name(for: date))
        #expect(backup.name.hasPrefix("DevNotes-Backup-"))
        // A zip starts with the local-file-header signature "PK\u{3}\u{4}".
        #expect(Array(backup.data.prefix(4)) == [0x50, 0x4B, 0x03, 0x04])
    }

    @Test("A note that can't be copied fails the backup with a reason")
    func missingNoteFails() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = [NoteSummary(note("gone.md", "x"))]
        await #expect(throws: BackupError.self) { try await BackupBuilder.build(directory: folder, notes: notes) }
    }
}

@Suite("FileVersionSyncService")
struct FileVersionSyncServiceTests {
    private func conflict(_ token: String) -> ConflictRecord {
        let version = NoteVersion(body: token, modifiedAt: Date(timeIntervalSince1970: 0), deviceName: "iPad")
        return ConflictRecord(id: NoteID("a.md"), base: nil, mine: version, theirs: version, versionToken: token)
    }

    @Test("Each scan replaces the queue, so a conflict resolved elsewhere disappears")
    func rescanReplaces() async {
        let state = ScanState()
        let service = FileVersionSyncService(conflictProvider: { await state.current }, conflictResolver: { _, _ in })
        await state.set([conflict("v1")])
        #expect(await service.pendingConflicts().map(\.versionToken) == ["v1"])
        await state.set([])
        #expect(await service.pendingConflicts().isEmpty)
    }

    @Test("Resolving passes the exact version token through")
    func resolvePassesToken() async throws {
        let state = ScanState()
        let service = FileVersionSyncService(
            conflictProvider: { await state.current },
            conflictResolver: { id, token in await state.recordResolve(id, token) }
        )
        await state.set([conflict("v2")])
        _ = await service.pendingConflicts()
        try await service.resolve(NoteID("a.md"), mergedBody: "m")
        #expect(await state.resolved == ["a.md|v2"])
    }
}

private actor ScanState {
    var current: [ConflictRecord] = []
    var resolved: [String] = []
    func set(_ conflicts: [ConflictRecord]) { current = conflicts }
    func recordResolve(_ id: NoteID, _ token: String?) { resolved.append("\(id.rawValue)|\(token ?? "nil")") }
}
