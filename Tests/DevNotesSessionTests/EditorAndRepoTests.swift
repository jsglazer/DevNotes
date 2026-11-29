import DevNotesCore
import Foundation
import Testing
@testable import DevNotesSession

/// The change tracking both editor coordinators now share (Update025 audit fix #10).
@Suite("EditorUpdateTracker")
struct EditorUpdateTrackerTests {
    @Test("A selection the view itself reported is never pushed back into it")
    func staleEchoIgnored() {
        var tracker = EditorUpdateTracker()
        tracker.lastReportedSelection = .caret(5)
        // The binding still says 5 while the view has moved on to 6: leave the view alone.
        #expect(tracker.selectionToApply(model: .caret(5), view: NSRange(location: 6, length: 0), textLength: 10) == nil)
        // A model-driven selection is applied.
        #expect(tracker.selectionToApply(model: .caret(2), view: NSRange(location: 6, length: 0), textLength: 10)
            == NSRange(location: 2, length: 0))
        // Out of range is ignored.
        #expect(tracker.selectionToApply(model: TextSelection(location: 8, length: 5), view: NSRange(location: 0, length: 0), textLength: 10) == nil)
        // Already there: nothing to do.
        #expect(tracker.selectionToApply(model: .caret(6), view: NSRange(location: 6, length: 0), textLength: 10) == nil)
    }

    @Test("Request counters fire once per bump, not on the first pass")
    func requestsFireOnce() {
        var tracker = EditorUpdateTracker()
        let fired = [
            tracker.focusRequestChanged(0), tracker.focusRequestChanged(1), tracker.focusRequestChanged(1),
            tracker.loadGenerationChanged(0), tracker.loadGenerationChanged(1),
            tracker.zoomChanged(1.0), tracker.zoomChanged(1.0)
        ]
        #expect(fired == [false, true, false, false, true, true, false])
    }

    @Test("The highlight cache is skipped for unchanged text and reset by invalidate")
    func highlightCache() {
        var tracker = EditorUpdateTracker()
        let style = StyleSheet()
        let first = tracker.needsHighlight(text: "a", style: style)
        tracker.didHighlight(text: "a", style: style)
        let cached = tracker.needsHighlight(text: "a", style: style)
        tracker.invalidateHighlight()
        let invalidated = tracker.needsHighlight(text: "a", style: style)
        #expect([first, cached, invalidated] == [true, false, true])
    }
}

/// Repository hygiene the audit asked for (Update025 fixes #9 and #11), checked so it can't quietly
/// come back.
@Suite("Repository hygiene")
struct RepoHygieneTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("No unused CloudKit, push or network entitlements")
    func entitlementsAreMinimal() throws {
        for file in ["DevNotes.entitlements", "DevNotes-iOS.entitlements"] {
            let plist = try read(file)
            #expect(plist.contains("CloudKit") == false, "\(file)")
            #expect(plist.contains("aps-environment") == false, "\(file)")
            #expect(plist.contains("network.client") == false, "\(file)")
            #expect(plist.contains("CloudDocuments"), "\(file) still needs iCloud Drive")
        }
    }

    @Test(".gitignore covers build output and Xcode user state")
    func gitignore() throws {
        let ignore = try read(".gitignore")
        for entry in [".build/", "DerivedData/", "*.xcuserstate"] {
            #expect(ignore.contains(entry), "\(entry)")
        }
    }

    @Test("SwiftLint gates CI")
    func lintGatesCI() throws {
        let workflow = try read(".github/workflows/ci.yml")
        #expect(workflow.contains("swiftlint lint"))
        #expect(workflow.contains("continue-on-error") == false)
    }
}

/// The pure rules behind audit fixes #4, #5 and #8, in Core.
@Suite("Audit rules (Core)")
struct CoreRuleTests {
    @Test("Pins survive a failed, partial or not-yet-gathered listing")
    func pinPruning() {
        let pins = ["a.md", "b.md", "c.md"]
        let listing = NoteListing(summaries: [NoteSummary(note("a.md", "A"))], pendingIDs: ["b.md"])
        #expect(PinPruning.surviving(pins: pins, listing: nil, listingIsAuthoritative: true) == pins)
        #expect(PinPruning.surviving(pins: pins, listing: listing, listingIsAuthoritative: false) == pins)
        #expect(PinPruning.surviving(pins: pins, listing: listing, listingIsAuthoritative: true) == ["a.md", "b.md"])
    }

    @Test("Conflict versions are merged oldest first and only the merged one is resolved")
    func conflictVersionPlan() throws {
        let versions = [
            ConflictVersionInfo(token: "ipad", modifiedAt: Date(timeIntervalSince1970: 20)),
            ConflictVersionInfo(token: "iphone", modifiedAt: Date(timeIntervalSince1970: 10))
        ]
        let next = try #require(ConflictVersionPlan.next(of: versions))
        #expect(next.version.token == "iphone")
        #expect(next.remaining == 1)
        #expect(ConflictVersionPlan.tokensToResolve(after: "iphone", among: versions) == ["iphone"])
        #expect(ConflictVersionPlan.tokensToResolve(after: nil, among: versions).isEmpty)
        #expect(ConflictVersionPlan.mayRemoveStoredVersions(unresolvedRemaining: 1) == false)
        #expect(ConflictVersionPlan.mayRemoveStoredVersions(unresolvedRemaining: 0))
        #expect(ConflictVersionPlan.next(of: []) == nil)
    }

    @Test("Filtering with a query compiled once matches the per-note result")
    func compiledFilter() {
        let notes = [note("a.md", "# Apple\npie"), note("b.md", "# Banana\nsplit"), note("c.md", "# Cherry\napple tart")]
            .map(NoteSummary.init)
        let filtered = SearchEngine.filter(notes, query: "apple", options: SearchOptions())
        #expect(filtered.map(\.id.rawValue) == ["a.md", "c.md"])
        #expect(SearchEngine.filter(notes, query: "(", options: SearchOptions(isRegex: true)).isEmpty)
        let compiled = CompiledQuery(query: "apple", options: SearchOptions())
        #expect(compiled.map { SearchEngine.occurrences(in: notes[2].body, compiled: $0).count } == 1)
        #expect(CompiledQuery(query: "", options: SearchOptions()) == nil)
    }

    @Test("The default guarded save in the in-memory repository detects a changed body")
    func inMemoryGuardedSave() async throws {
        let repo = InMemoryNoteRepository(notes: [note("a.md", "A")])
        await repo.simulateRemoteEdit(NoteID("a.md"), body: "B")
        await #expect(throws: RepositoryError.changedOnDisk(NoteID("a.md"), current: "B")) {
            try await repo.save(note("a.md", "C"), ifCurrentBodyIs: "A")
        }
    }
}
