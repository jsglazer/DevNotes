import DevNotesCore
import Foundation
import Observation

/// A problem the user needs to hear about (a save that failed, a note that couldn't be opened),
/// shown by the root view as an alert. Errors used to be swallowed with `try?`, so the user
/// believed a note was saved when it wasn't.
public struct SessionAlert: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var title: String
    public var message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

/// The note data path: which note is open, the debounced save, external changes landing from
/// iCloud, and conflicts. It used to live inside `AppModel` in the app's executable target, where no
/// test could reach it; it's a library now (Foundation + Observation only), and
/// `Tests/DevNotesSessionTests` drives it against the in-memory repository.
///
/// The rules it keeps:
/// - **The editor never shows one note while saving into another.** `select` loads first and
///   swaps `selectedID` and the editor text together, in one main-actor step, only if it's still
///   the latest request; a failed load changes nothing. Every save carries the ID it was typed into.
/// - **Unsaved edits are tracked per note**, so a switch can't leave a stale "unsaved" flag on
///   the next note and block remote changes to it.
/// - **A save never overwrites a remote edit.** Each note remembers the body it was loaded or
///   last saved with; a save that finds something else on disk raises a conflict instead.
/// - **A conflict is cleared only after the merged body is saved.**
/// - **Emptying a note never deletes it mid-edit.** It's deleted (recoverably) only when the user
///   leaves it empty.
@MainActor
@Observable
public final class NoteSession {
    private let repository: NoteRepository
    private let sync: SyncService
    private let deviceName: String
    private let saveDelay: Duration

    public private(set) var summaries: [NoteSummary] = [] {
        didSet { summariesRevision &+= 1 }
    }
    /// Bumped whenever `summaries` is replaced, so a cache keyed on it knows when to rebuild.
    @ObservationIgnored public private(set) var summariesRevision = 0
    public private(set) var selectedID: NoteID?
    public let editor = EditorViewModel()
    /// Conflicts waiting for the user, oldest first: ones DevNotes detected itself (a save that
    /// found the file changed on disk) and the versions iCloud recorded.
    public private(set) var conflicts: [ConflictRecord] = []
    public var alert: SessionAlert?

    // MARK: Hooks the app shell fills in (caret memory, pins, open position)

    /// Called with each new listing, or `nil` when the folder couldn't be listed.
    @ObservationIgnored public var onListing: ((NoteListing?) -> Void)?
    /// Called just before the editor switches away from a note (the editor still holds it).
    @ObservationIgnored public var onLeavingNote: ((NoteID) -> Void)?
    /// Called after a note was deleted.
    @ObservationIgnored public var onDeleted: ((NoteID) -> Void)?
    /// Where the caret lands in a freshly opened note.
    @ObservationIgnored public var openSelection: ((NoteID, String) -> TextSelection)?

    // MARK: Private state

    /// The latest body typed into each note that isn't on disk yet. Absent = in step with disk.
    @ObservationIgnored private var unsavedBodies: [NoteID: String] = [:]
    /// The body each note had on disk when it was loaded or last saved — the "base" a save checks
    /// the file against.
    @ObservationIgnored private var baseBodies: [NoteID: String] = [:]
    @ObservationIgnored private var localConflicts = ConflictQueue()
    @ObservationIgnored private var fileConflicts: [ConflictRecord] = []
    @ObservationIgnored private var pendingSave: (id: NoteID, body: String)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Bumped by every `select`; a select that finds it moved on after an `await` gives way.
    @ObservationIgnored private var selectGeneration = 0
    @ObservationIgnored private var syncStarted = false

    public init(
        repository: NoteRepository,
        sync: SyncService,
        deviceName: String,
        saveDelay: Duration = .milliseconds(400)
    ) {
        self.repository = repository
        self.sync = sync
        self.deviceName = deviceName
        self.saveDelay = saveDelay
        editor.setOnChange { [weak self] text in self?.editorDidChange(text) }
    }

    /// Whether `id` has edits that aren't on disk yet.
    public func hasUnsavedEdits(_ id: NoteID) -> Bool {
        unsavedBodies[id] != nil
    }

    // MARK: - Listing

    /// Re-reads the list. A failed listing keeps the list already shown (it used to become `[]`)
    /// and tells `onListing` it failed, so nothing is pruned from a list that isn't real.
    public func refresh() async {
        do {
            let listing = try await repository.listing()
            summaries = listing.summaries
            onListing?(listing)
        } catch {
            onListing?(nil)
        }
    }

    // MARK: - Opening notes

    /// Opens `id`. The note is loaded FIRST; `selectedID` and the editor text change together, in
    /// one step, and only if this is still the latest request. A note that can't be loaded (deleted
    /// on another device while the list was stale) leaves the open note exactly as it was.
    public func select(_ id: NoteID) async {
        selectGeneration &+= 1
        let generation = selectGeneration
        // The outgoing note's edit is written to ITS file before anything moves.
        await flushPendingSave()
        guard generation == selectGeneration else { return }
        // Re-opening the open note while its save failed would replace the edit with the disk copy.
        if id == selectedID, unsavedBodies[id] != nil, localConflicts.pending.contains(where: { $0.id == id }) == false {
            return
        }

        let note: Note
        do {
            note = try await repository.load(id)
        } catch {
            guard generation == selectGeneration else { return }
            let name = id.displayFileName ?? "This note"
            alert(title: "Couldn't Open Note", message: "\(name) is no longer available. It may have been deleted on another device.")
            await refresh()
            return
        }
        guard generation == selectGeneration else { return }

        let previous = selectedID
        let leavingEmptied = previous.map { $0 != id && isBlank(editor.text) } ?? false
        if let previous, previous != id { onLeavingNote?(previous) }
        selectedID = id
        baseBodies[id] = note.body
        unsavedBodies[id] = nil
        // `load` (not a plain `editor.text =`) so opening a note doesn't schedule a save.
        editor.load(text: note.body, selection: openSelection?(id, note.body) ?? .caret(0))

        if leavingEmptied, let previous {
            await deleteEmptied(previous)
        }
    }

    /// Creates an empty note and opens it.
    public func newNote() async {
        await flushPendingSave()
        let id = NoteID("\(UUID().uuidString).md")
        let now = Date()
        do {
            try await repository.save(Note(id: id, body: "", createdAt: now, modifiedAt: now))
        } catch {
            alert(title: "Couldn't Create Note", message: error.localizedDescription)
            return
        }
        await refresh()
        await select(id)
        editor.requestFocus()
    }

    /// Deletes a note (recoverably — the store moves it to the Trash or the Recently Deleted folder).
    public func delete(_ id: NoteID) async {
        if pendingSave?.id == id { cancelPendingSave() }
        do {
            try await repository.delete(id)
        } catch RepositoryError.notFound {
            // Already gone (another device deleted it): just tidy up below.
        } catch {
            alert(title: "Couldn't Delete Note", message: error.localizedDescription)
            return
        }
        forget(id)
        if selectedID == id {
            selectedID = nil
            editor.load(text: "", selection: .caret(0))
        }
        onDeleted?(id)
        await refresh()
    }

    /// A note left empty is deleted when the user moves off it — never while they're still in it.
    private func deleteEmptied(_ id: NoteID) async {
        guard summaries.contains(where: { $0.id == id }) else { forget(id); return }
        await delete(id)
    }

    private func forget(_ id: NoteID) {
        unsavedBodies[id] = nil
        baseBodies[id] = nil
        localConflicts.resolve(id)
        publishConflicts()
    }

    // MARK: - Saving

    private func editorDidChange(_ text: String) {
        guard let id = selectedID else { return }
        unsavedBodies[id] = text
        pendingSave = (id, text)
        saveTask?.cancel()
        let delay = saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard Task.isCancelled == false else { return }
            await self?.flushPendingSave()
        }
    }

    private func cancelPendingSave() {
        pendingSave = nil
        saveTask?.cancel()
        saveTask = nil
    }

    /// Writes the waiting save now instead of after the debounce. Called on a note switch, when the
    /// app goes to the background, and before the Mac app quits, so the last keystrokes are kept.
    public func flushPendingSave() async {
        guard let pending = pendingSave else { return }
        cancelPendingSave()
        await persist(id: pending.id, body: pending.body)
    }

    private func persist(id: NoteID, body: String) async {
        // An emptied note is not written and not deleted while the user is still in it: select-all,
        // delete, pause, paste used to delete the file and re-create it as a new note.
        guard isBlank(body) == false else { return }
        let base = baseBodies[id]
        guard body != base else {
            if unsavedBodies[id] == body { unsavedBodies[id] = nil }
            return
        }
        let now = Date()
        do {
            try await repository.save(Note(id: id, body: body, createdAt: now, modifiedAt: now), ifCurrentBodyIs: base)
            didSave(id, body: body)
        } catch RepositoryError.changedOnDisk(_, let current) where current == body {
            didSave(id, body: body)
        } catch RepositoryError.changedOnDisk(_, let current) {
            // Someone else changed the file since we loaded it. Keep both and let the user merge.
            raiseLocalConflict(id, mine: body, theirs: current)
        } catch {
            alert(title: "Couldn't Save Note", message: error.localizedDescription)
            return
        }
        await refresh()
    }

    private func didSave(_ id: NoteID, body: String) {
        baseBodies[id] = body
        if unsavedBodies[id] == body { unsavedBodies[id] = nil }
    }

    // MARK: - External changes

    /// A file event or iCloud metadata change: refresh the list and the conflicts, and reload the
    /// open note from disk if it changed there and has no unsaved edits.
    public func handleExternalChange() async {
        await refresh()
        if syncStarted { await rescanConflicts() }
        guard let id = selectedID, unsavedBodies[id] == nil else { return }
        let generation = selectGeneration
        guard let note = try? await repository.load(id) else { return }
        // Re-check after the await: the user may have typed or switched notes meanwhile.
        guard generation == selectGeneration, selectedID == id, unsavedBodies[id] == nil else { return }
        baseBodies[id] = note.body
        if note.body != editor.text {
            let clamped = min(editor.selection.location, (note.body as NSString).length)
            editor.load(text: note.body, selection: .caret(clamped))
        }
    }

    // MARK: - Conflicts

    /// Starts sync (once) and looks for conflicts.
    public func startSync() async {
        await sync.start()
        syncStarted = true
        await rescanConflicts()
    }

    public func rescanConflicts() async {
        fileConflicts = await sync.pendingConflicts()
        publishConflicts()
    }

    private func raiseLocalConflict(_ id: NoteID, mine: String, theirs: String) {
        let now = Date()
        localConflicts.enqueue(ConflictRecord(
            id: id,
            base: baseBodies[id].map { NoteVersion(body: $0, modifiedAt: now, deviceName: deviceName) },
            mine: NoteVersion(body: mine, modifiedAt: now, deviceName: deviceName),
            theirs: NoteVersion(body: theirs, modifiedAt: now, deviceName: "Changed on disk")
        ))
        publishConflicts()
    }

    private func publishConflicts() {
        let local = localConflicts.pending
        let localIDs = Set(local.map(\.id))
        conflicts = local + fileConflicts.filter { localIDs.contains($0.id) == false }
    }

    /// Saves the user's merge, and only once that write succeeded clears the conflict. A save that
    /// fails leaves the conflict (and every version) in place, and says why.
    public func resolveConflict(_ conflict: ConflictRecord, mergedBody: String) async {
        let id = conflict.id
        // What should be on disk now: for a conflict DevNotes raised, the other side's text; for an
        // iCloud conflict version, the current file (`mine`).
        let expected = conflict.versionToken == nil ? conflict.theirs.body : conflict.mine.body
        let now = Date()
        do {
            try await repository.save(Note(id: id, body: mergedBody, createdAt: now, modifiedAt: now), ifCurrentBodyIs: expected)
        } catch RepositoryError.changedOnDisk(_, let current) where current == mergedBody {
            // Already holds the merge.
        } catch RepositoryError.changedOnDisk(_, let current) {
            // It changed again while the sheet was up: merge against the newest version instead.
            raiseLocalConflict(id, mine: mergedBody, theirs: current)
            alert(
                title: "Note Changed Again",
                message: "This note changed on another device while you were merging. Review the newest version."
            )
            return
        } catch {
            alert(title: "Couldn't Save the Merge", message: "Nothing was discarded. \(error.localizedDescription)")
            return
        }

        localConflicts.resolve(id)
        if conflict.versionToken != nil {
            try? await sync.resolve(conflict, mergedBody: mergedBody)
        }
        if pendingSave?.id == id { cancelPendingSave() }
        didSave(id, body: mergedBody)
        unsavedBodies[id] = nil
        if selectedID == id, editor.text != mergedBody {
            let clamped = min(editor.selection.location, (mergedBody as NSString).length)
            editor.load(text: mergedBody, selection: .caret(clamped))
        }
        await rescanConflicts()
        await refresh()
    }

    // MARK: - Helpers

    /// Shows `message` unless an alert is already up (a failing disk would otherwise stack one per
    /// keystroke pause).
    public func alert(title: String, message: String) {
        guard alert == nil else { return }
        alert = SessionAlert(title: title, message: message)
    }

    private func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
