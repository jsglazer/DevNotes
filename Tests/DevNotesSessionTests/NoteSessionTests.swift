import DevNotesCore
import Foundation
import Testing
@testable import DevNotesSession

/// Regression tests for the Update025 audit fixes in the note data path (audit 20261111, v1.0.32).
@MainActor
@Suite("NoteSession")
struct NoteSessionTests {
    private func makeSession(
        _ notes: [Note],
        sync: SyncService? = nil,
        saveDelay: Duration = .seconds(60)
    ) -> (NoteSession, InMemoryNoteRepository) {
        let repo = InMemoryNoteRepository(notes: notes)
        let session = NoteSession(repository: repo, sync: sync ?? RecordingSync(), deviceName: "Test Mac", saveDelay: saveDelay)
        return (session, repo)
    }

    // MARK: Audit #1 — select loads first; a failed or superseded load changes nothing

    @Test("A note that can't be loaded leaves the open note and its saves untouched")
    func failedLoadKeepsSelection() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha"), note("b.md", "Bravo")])
        await session.refresh()
        await session.select(NoteID("a.md"))
        // b is deleted on another device while the sidebar still lists it.
        try await repo.delete(NoteID("b.md"))
        await session.select(NoteID("b.md"))

        #expect(session.selectedID == NoteID("a.md"))
        #expect(session.editor.text == "Alpha")
        #expect(session.alert != nil)

        // The next keystroke is saved into A — never A's text into B's file.
        session.editor.text = "Alpha edited"
        await session.flushPendingSave()
        #expect(try await repo.load(NoteID("a.md")).body == "Alpha edited")
        await #expect(throws: RepositoryError.notFound(NoteID("b.md"))) { try await repo.load(NoteID("b.md")) }
    }

    @Test("A slower select that finishes after a newer one gives way")
    func supersededSelectGivesWay() async throws {
        let inner = InMemoryNoteRepository(notes: [note("a.md", "Alpha"), note("b.md", "Bravo")])
        let gated = GatedRepository(inner)
        let session = NoteSession(repository: gated, sync: RecordingSync(), deviceName: "Test", saveDelay: .seconds(60))
        await gated.gate(NoteID("a.md"))

        let slow = Task { await session.select(NoteID("a.md")) }
        let waiting = await eventually { await gated.isWaiting }
        #expect(waiting)
        await session.select(NoteID("b.md"))
        await gated.open()
        await slow.value

        #expect(session.selectedID == NoteID("b.md"))
        #expect(session.editor.text == "Bravo")
    }

    // MARK: Audit #2 — unsaved edits are tracked per note

    @Test("Switching notes mid-debounce saves the old note and leaves the new one clean")
    func unsavedFlagIsPerNote() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha"), note("b.md", "Bravo")])
        await session.refresh()
        await session.select(NoteID("a.md"))
        session.editor.text = "Alpha typed"
        #expect(session.hasUnsavedEdits(NoteID("a.md")))

        await session.select(NoteID("b.md"))
        #expect(try await repo.load(NoteID("a.md")).body == "Alpha typed")
        #expect(session.hasUnsavedEdits(NoteID("a.md")) == false)
        #expect(session.hasUnsavedEdits(NoteID("b.md")) == false)

        // A remote edit to B now shows up (it used to be suppressed by A's sticky flag).
        await repo.simulateRemoteEdit(NoteID("b.md"), body: "Bravo from iPhone")
        await session.handleExternalChange()
        #expect(session.editor.text == "Bravo from iPhone")
    }

    @Test("An external change never replaces text that hasn't been saved yet")
    func externalChangeKeepsUnsavedText() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")])
        await session.select(NoteID("a.md"))
        session.editor.text = "Alpha typing"
        await repo.simulateRemoteEdit(NoteID("a.md"), body: "Alpha remote")
        await session.handleExternalChange()
        #expect(session.editor.text == "Alpha typing")
    }

    // MARK: Audit #3 — a save never overwrites a remote edit

    @Test("A save that finds the file changed on disk raises a conflict instead of overwriting")
    func guardedSaveRaisesConflict() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")])
        await session.select(NoteID("a.md"))
        await repo.simulateRemoteEdit(NoteID("a.md"), body: "Alpha from iPad")
        session.editor.text = "Alpha from Mac"
        await session.flushPendingSave()

        #expect(try await repo.load(NoteID("a.md")).body == "Alpha from iPad")
        let conflict = try #require(session.conflicts.first)
        #expect(conflict.id == NoteID("a.md"))
        #expect(conflict.mine.body == "Alpha from Mac")
        #expect(conflict.theirs.body == "Alpha from iPad")
        #expect(conflict.base?.body == "Alpha")
    }

    @Test("Resolving a detected conflict writes the merge and reloads the open note")
    func resolveLocalConflict() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")])
        await session.select(NoteID("a.md"))
        await repo.simulateRemoteEdit(NoteID("a.md"), body: "Theirs")
        session.editor.text = "Mine"
        await session.flushPendingSave()
        let conflict = try #require(session.conflicts.first)

        await session.resolveConflict(conflict, mergedBody: "Mine")
        #expect(session.conflicts.isEmpty)
        #expect(try await repo.load(NoteID("a.md")).body == "Mine")
        #expect(session.editor.text == "Mine")
        // In step again: the next edit saves normally.
        session.editor.text = "Mine, then more"
        await session.flushPendingSave()
        #expect(try await repo.load(NoteID("a.md")).body == "Mine, then more")
    }

    // MARK: Audit #4 — the merge is saved before any version is cleared

    @Test("A merge that fails to save keeps the conflict and every version")
    func failedMergeKeepsConflict() async throws {
        let version = NoteVersion(body: "x", modifiedAt: Date(timeIntervalSince1970: 0), deviceName: "iPad")
        let fileConflict = ConflictRecord(
            id: NoteID("a.md"), base: nil,
            mine: NoteVersion(body: "Alpha", modifiedAt: Date(), deviceName: "Mac"),
            theirs: version, versionToken: "v1", remainingVersions: 1
        )
        let sync = RecordingSync([fileConflict])
        let (session, repo) = makeSession([note("a.md", "Alpha")], sync: sync)
        await session.startSync()
        #expect(session.conflicts.count == 1)

        await repo.failSaves(.writeFailed("The disk is full."))
        await session.resolveConflict(fileConflict, mergedBody: "merged")
        #expect(await sync.resolved.isEmpty)
        #expect(session.conflicts.count == 1)
        #expect(session.alert?.message.contains("The disk is full.") == true)

        session.alert = nil
        await repo.failSaves(nil)
        await session.resolveConflict(fileConflict, mergedBody: "merged")
        #expect(await sync.resolved.map(\.versionToken) == ["v1"])
        #expect(try await repo.load(NoteID("a.md")).body == "merged")
        #expect(session.conflicts.isEmpty)
    }

    @Test("Conflicts are re-scanned on an external change, not only at launch")
    func rescanOnExternalChange() async throws {
        let sync = RecordingSync()
        let (session, _) = makeSession([note("a.md", "Alpha")], sync: sync)
        await session.startSync()
        #expect(session.conflicts.isEmpty)
        await sync.inject(ConflictRecord(
            id: NoteID("a.md"), base: nil,
            mine: NoteVersion(body: "Alpha", modifiedAt: Date(), deviceName: "Mac"),
            theirs: NoteVersion(body: "Other", modifiedAt: Date(), deviceName: "iPad"),
            versionToken: "t"
        ))
        await session.handleExternalChange()
        #expect(session.conflicts.map(\.versionToken) == ["t"])
    }

    // MARK: Audit #5 — a failed listing prunes nothing and keeps the list

    @Test("A listing that fails keeps the list shown and reports nil, so nothing is pruned")
    func failedListingKeepsList() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")])
        var reported: [NoteListing?] = []
        session.onListing = { reported.append($0) }
        await session.refresh()
        await repo.failListing("Permission denied")
        await session.refresh()
        #expect(session.summaries.map(\.id) == [NoteID("a.md")])
        #expect(reported.count == 2)
        #expect(reported.last.map { $0 == nil } == true)
    }

    // MARK: Audit #6 — pending saves are flushed on demand; failures are surfaced

    @Test("flushPendingSave writes immediately instead of waiting out the debounce")
    func flushWritesNow() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")], saveDelay: .seconds(3600))
        await session.select(NoteID("a.md"))
        session.editor.text = "Alpha before quitting"
        await session.flushPendingSave()
        #expect(try await repo.load(NoteID("a.md")).body == "Alpha before quitting")
    }

    @Test("A failed save is reported, once, and the edit stays unsaved")
    func failedSaveIsReported() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")])
        await session.select(NoteID("a.md"))
        await repo.failSaves(.writeFailed("iCloud storage is full."))
        session.editor.text = "Alpha 1"
        await session.flushPendingSave()
        let first = try #require(session.alert)
        session.editor.text = "Alpha 2"
        await session.flushPendingSave()
        #expect(session.alert == first)
        #expect(first.message.contains("iCloud storage is full."))
        #expect(session.hasUnsavedEdits(NoteID("a.md")))
    }

    @Test("The debounced save still fires on its own")
    func debouncedSaveFires() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")], saveDelay: .milliseconds(20))
        await session.select(NoteID("a.md"))
        session.editor.text = "Alpha later"
        let saved = await eventually { (try? await repo.load(NoteID("a.md")).body) == "Alpha later" }
        #expect(saved)
    }

    // MARK: Audit #7 — emptying a note never deletes it mid-edit

    @Test("An emptied note keeps its file while open and is deleted only when left")
    func emptiedNoteDeletedOnLeave() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha"), note("b.md", "Bravo")])
        var deleted: [NoteID] = []
        session.onDeleted = { deleted.append($0) }
        await session.refresh()
        await session.select(NoteID("a.md"))

        session.editor.text = ""
        await session.flushPendingSave()
        #expect(try await repo.load(NoteID("a.md")).body == "Alpha")

        // Select-all, delete, pause, paste: the note is still the same note.
        session.editor.text = "Pasted back"
        await session.flushPendingSave()
        #expect(try await repo.load(NoteID("a.md")).body == "Pasted back")

        session.editor.text = "   \n"
        await session.select(NoteID("b.md"))
        await #expect(throws: RepositoryError.notFound(NoteID("a.md"))) { try await repo.load(NoteID("a.md")) }
        #expect(deleted == [NoteID("a.md")])
        #expect(session.editor.text == "Bravo")
    }

    @Test("Deleting a note with a save pending doesn't re-create it")
    func deleteCancelsPendingSave() async throws {
        let (session, repo) = makeSession([note("a.md", "Alpha")], saveDelay: .milliseconds(20))
        await session.select(NoteID("a.md"))
        session.editor.text = "Alpha edit"
        await session.delete(NoteID("a.md"))
        try? await Task.sleep(for: .milliseconds(80))
        await #expect(throws: RepositoryError.notFound(NoteID("a.md"))) { try await repo.load(NoteID("a.md")) }
        #expect(session.selectedID == nil)
    }
}
