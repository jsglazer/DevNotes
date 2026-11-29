import DevNotesCore
import DevNotesSession
import DevStyleKit
import Foundation
import Observation
import SwiftUI

public enum AppTheme: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Where the caret lands when a note is opened (Settings-controlled).
public enum OpenJump: String, CaseIterable, Sendable {
    case firstLine
    case lastLine
    /// Return to wherever the caret last was in that note (per-note, persisted).
    case lastPosition
}

/// UserDefaults keys for the small set of persisted UI preferences. Notes themselves are never
/// stored here — only view/editor preferences. Module-internal (not private) so the preference-sync
/// layer in `PreferenceSync.swift` reads and writes the very same keys.
enum PreferenceKey {
    static let theme = "devnotes.theme"
    static let styleInput = "devnotes.styleInput"
    static let openJump = "devnotes.openJump"
    static let openOnLaunch = "devnotes.openOnLaunchID"
    static let wrapText = "devnotes.wrapText"
    static let showLineNumbers = "devnotes.showLineNumbers"
    static let spellCheck = "devnotes.spellCheck"
    static let pinned = "devnotes.pinnedIDs"
    static let dateFormat = "devnotes.dateFormat"
    static let bottomPadding = "devnotes.bottomPadding"
    static let zoom = "devnotes.zoom"
    static let highlightCurrentLine = "devnotes.highlightCurrentLine"
    static let currentLineLight = "devnotes.currentLineLight"
    static let currentLineDark = "devnotes.currentLineDark"
    static let similarHighlightColor = "devnotes.similarHighlightColor"
    static let similarColorLight = "devnotes.similarColorLight"
    static let similarColorDark = "devnotes.similarColorDark"
    /// Set once the 1.0.32 → DevStyle colour migration has run on this device.
    static let devStyleMigrated = "devnotes.devStyleMigrated"
    static let openLinksOnLongPress = "devnotes.openLinksOnLongPress"
    static let caretPositions = "devnotes.caretPositions"

    /// When the synced preferences were last changed, and by which device. Stored in BOTH stores:
    /// the local copy says when *this* device last changed them, the iCloud copy when the winning
    /// device did. Comparing the two against `adoptedRevision` is what tells "only they changed"
    /// from "only we changed" from "both changed" (a real conflict).
    static let prefsRevision = "devnotes.prefsRevision"
    static let prefsDevice = "devnotes.prefsDevice"
    /// Local only: the iCloud revision this device last reconciled with.
    static let adoptedRevision = "devnotes.adoptedRevision"

    /// Preferences mirrored into iCloud key-value storage so they follow the user across devices:
    /// the Editor Style token sheet plus the appearance/format settings that describe how notes
    /// should *look and read* everywhere. Deliberately excludes the device-shaped preferences —
    /// zoom, wrap, line numbers, spell check, bottom padding, open-on-launch — since a Mac-sized
    /// zoom level has no business landing on a phone.
    static let synced: Set<String> = [
        styleInput, theme, openJump, dateFormat,
        highlightCurrentLine, currentLineLight, currentLineDark,
        similarColorLight, similarColorDark
    ]
}

/// Zoom bounds and step for the editor/sidebar text scale (⌘+ / ⌘- / ⌘0).
private enum Zoom {
    static let min = 0.6
    static let max = 3.0
    static let step = 0.1
    static let normal = 1.0
}

/// The composition root and app-wide state: preferences and their iCloud mirror, pins, Find/Replace,
/// zoom, backup. The note data path itself — which note is open, the debounced save, external
/// changes, conflicts — is `session` (`NoteSession`, in the testable `DevNotesSession` library);
/// this type forwards to it. SwiftUI views bind to this and never fetch through anything else.
/// Sync is started lazily, off the launch path.
@MainActor
@Observable
public final class AppModel {
    private let repository: NoteRepository
    @ObservationIgnored private let defaults: UserDefaults
    /// The note data path (open note, saves, external changes, conflicts). See `NoteSession`.
    @ObservationIgnored public let session: NoteSession

    /// Directory to watch for external file changes (iCloud downloads, edits from another device).
    /// `nil` disables watching (tests/previews that pass an in-memory repository).
    @ObservationIgnored private let watchDirectory: URL?
    @ObservationIgnored private var watcher: DirectoryWatcher?

    /// When true, an `NSMetadataQuery` monitor eagerly downloads remote iCloud changes so they
    /// land much sooner than waiting for the system to materialise them (sync speed).
    @ObservationIgnored private let watchUbiquity: Bool
    @ObservationIgnored private var ubiquityMonitor: UbiquityDownloadMonitor?

    public var summaries: [NoteSummary] { session.summaries }
    public var selectedID: NoteID? { session.selectedID }
    public var searchQuery = ""
    public var searchOptions = SearchOptions()
    public var styleInput = "" { didSet { writePreference(styleInput, forKey: PreferenceKey.styleInput) } }
    public var theme: AppTheme = .dark { didSet { writePreference(theme.rawValue, forKey: PreferenceKey.theme) } }

    /// View/editor preferences surfaced in the View menu and honoured by the editor surface.
    public var openJump: OpenJump = .firstLine { didSet { writePreference(openJump.rawValue, forKey: PreferenceKey.openJump) } }

    /// Raw file name of the note to open automatically on launch. Empty means "the note at the top
    /// of the list" (the historic behaviour); a stored ID whose file no longer exists also falls
    /// back to the top of the list, so a deleted pick never leaves the app on a blank editor.
    public var openOnLaunchID: String = "" { didSet { writePreference(openOnLaunchID, forKey: PreferenceKey.openOnLaunch) } }
    public var wrapText = true { didSet { writePreference(wrapText, forKey: PreferenceKey.wrapText) } }
    public var showLineNumbers = false { didSet { writePreference(showLineNumbers, forKey: PreferenceKey.showLineNumbers) } }

    /// Continuous spell checking (red squiggles) in the editor. Defaults ON; toggled from the View
    /// menu and Settings. A basic checker only — no autocorrect/substitutions are enabled.
    public var spellCheck = true { didSet { writePreference(spellCheck, forKey: PreferenceKey.spellCheck) } }

    /// `DateFormatter` pattern used by the Insert Date & Time action (⌃⌥D). Default produces e.g.
    /// `20260707-143022`. Any Unicode date pattern the user types in Settings is honoured verbatim.
    public var dateFormat = "yyyyMMdd-HHmmss" { didSet { writePreference(dateFormat, forKey: PreferenceKey.dateFormat) } }

    /// Extra empty space below the last line of the editor (points), so the caret can sit clear of
    /// the window's bottom edge and the last lines are scrollable up into view. Configured in Settings.
    public var bottomPadding: Double = 120 { didSet { writePreference(bottomPadding, forKey: PreferenceKey.bottomPadding) } }

    /// Text-zoom multiplier applied to the editor content area only (the note text). The sidebar
    /// file list and window chrome/toolbars stay at native size. Driven by ⌘+ / ⌘- / ⌘0. Persisted
    /// so the last zoom survives relaunch.
    public var zoom: Double = Zoom.normal { didSet { writePreference(zoom, forKey: PreferenceKey.zoom) } }

    /// Whether the editor paints a background band behind the caret's line. The band colour comes
    /// from the DevStyle profile (`active-line`) unless the user picked one per theme
    /// (`currentLineColorLight` / `currentLineColorDark`, `#rrggbb(aa)` hex; empty = the profile's).
    public var highlightCurrentLine = false { didSet { writePreference(highlightCurrentLine, forKey: PreferenceKey.highlightCurrentLine) } }
    public var currentLineColorLight = "" { didSet { writePreference(currentLineColorLight, forKey: PreferenceKey.currentLineLight) } }
    public var currentLineColorDark = "" { didSet { writePreference(currentLineColorDark, forKey: PreferenceKey.currentLineDark) } }

    /// Whether the "Highlight Similar" toolbar button is active. While true, every occurrence of
    /// the currently selected text is highlighted across the open note. Session-only (like Find's
    /// `isPresented`) — it always starts off on launch.
    public var highlightSimilarActive = false
    /// Whether the heading-outline panel is shown below the sidebar's file list. Lives on the model
    /// (rather than local `@State` on `SidebarView`) because it's toggled from `EditorToolbar`, which
    /// sits in a different branch of the view tree.
    public var isOutlineVisible = false
    /// Background colours painted over occurrences the "Highlight Similar" button finds. They come
    /// from the DevStyle profile (`selection-match`) unless the user picked one per theme. Persisted
    /// as `#rrggbb` hex, same as the current-line colours; empty = the profile's.
    public var similarColorLight = "" { didSet { writePreference(similarColorLight, forKey: PreferenceKey.similarColorLight) } }
    public var similarColorDark = "" { didSet { writePreference(similarColorDark, forKey: PreferenceKey.similarColorDark) } }

    /// When true (default), a long press on a URL in the note opens it in the browser (iOS — the
    /// text view is editable, so links aren't tappable any other way).
    public var openLinksOnLongPress = true { didSet { writePreference(openLinksOnLongPress, forKey: PreferenceKey.openLinksOnLongPress) } }

    /// Per-note last caret offset (keyed by raw file name), backing the "Where I left off" On-Open
    /// jump. Recorded when switching notes and when the app resigns active.
    @ObservationIgnored private var caretPositions: [String: Int] = [:]

    /// User-configurable keyboard shortcuts, loaded once at launch from `KeymapStore.fileURL` — on
    /// the sandboxed Mac app that's inside the app's container, not the real `~/.config` (seeded with
    /// the defaults on first run). The View menu, editor key handling, and the Settings
    /// shortcut list all read from this single table.
    public private(set) var keymap: Keymap = .defaults
    /// Non-fatal problems found while loading the keymap file (unknown actions, bad/duplicate
    /// chords), surfaced read-only in Settings.
    public private(set) var keymapWarnings: [String] = []

    /// Sidebar collapse state, owned here so both the ⌘B toolbar button and the View menu drive
    /// the same source of truth.
    public var columnVisibility: NavigationSplitViewVisibility = .all

    /// Notes the user pinned to the top of the list, in the user's chosen display order (drag to
    /// re-order). Stored as raw file names. Mirrored to iCloud key-value storage so pins set on one
    /// device appear on the others.
    public private(set) var pinnedIDs: [String] = []

    /// iCloud key-value store backing the pinned list and the synced preferences (`PreferenceKey
    /// .synced`), so pins and the Editor Style / appearance settings follow the user Mac ⇄
    /// iPhone/iPad. Small, eventually-consistent; the on-disk `UserDefaults` copy is the local
    /// fallback when iCloud is unavailable.
    @ObservationIgnored private let kvStore = NSUbiquitousKeyValueStore.default

    /// True while preferences are being loaded from disk or adopted from iCloud, so the property
    /// observers don't echo a value straight back into the store it just came from (and a launch
    /// can't push this device's stale local copy over a newer one from another device).
    @ObservationIgnored private var isAdoptingPreferences = false

    /// When this device last changed a synced preference, and the iCloud revision it last
    /// reconciled with (both seconds since 1970, 0 when never). See `reconcileCloudPreferences`.
    @ObservationIgnored private var localRevision: Double = 0
    @ObservationIgnored private var adoptedRevision: Double = 0

    /// Coalesces the iCloud mirror. Every synced preference edit used to `set` + `synchronize()`
    /// immediately, which for the Editor Style box meant one key-value-store push PER KEYSTROKE —
    /// and that store throttles hard, so the pushes were delayed or coalesced away rather than
    /// delivered. Local storage is still written instantly; only the upload waits for the pause.
    @ObservationIgnored private var mirrorTask: Task<Void, Never>?
    @ObservationIgnored private static let mirrorDelay: UInt64 = 1_500_000_000

    /// Set when this device and iCloud have both changed the synced preferences since they were
    /// last reconciled. The root view presents it as an alert; `resolvePreferenceConflict` clears it.
    var preferenceConflict: PreferenceConflict?

    public var conflicts: [ConflictRecord] { session.conflicts }
    public var editor: EditorViewModel { session.editor }
    /// A save, delete, export or open that failed, shown by the root view as an alert.
    public var alert: SessionAlert? {
        get { session.alert }
        set { session.alert = newValue }
    }

    /// In-editor Find/Replace state (macOS). The bar binds to this; the action methods below read
    /// it plus the live editor text. `var` (though never reassigned) so `@Bindable` can form
    /// writable key paths through it for the bar's `$model.find.query` bindings.
    public var find = FindState()

    /// The filtered list behind `visibleSummaries`, rebuilt only when the notes, the query or the
    /// options change (it used to be recomputed, regex and all, on every sidebar redraw).
    @ObservationIgnored private var filterCache: FilterCache?
    private struct FilterKey: Equatable {
        var revision: Int
        var query: String
        var options: SearchOptions
    }
    private struct FilterCache {
        var key: FilterKey
        var compiled: CompiledQuery?
        var result: [NoteSummary]
    }

    /// DevStyle (https://github.com/jsglazer/devstyle): the shared style profiles every app reads.
    /// One store per app; it watches the shared folder (macOS) and holds this app's "follow shared
    /// style / use my own" choice. Views read the current theme via `@Environment(\.dsTheme)`.
    @ObservationIgnored public let style: DevStyleStore

    public init(
        repository: NoteRepository,
        sync: SyncService,
        style: DevStyleStore,
        defaults: UserDefaults = .standard,
        watchDirectory: URL? = nil,
        watchUbiquity: Bool = false
    ) {
        self.style = style
        self.repository = repository
        self.session = NoteSession(repository: repository, sync: sync, deviceName: Platform.deviceName)
        self.defaults = defaults
        self.watchDirectory = watchDirectory
        self.watchUbiquity = watchUbiquity
        // Prime the iCloud store before reading preferences, so a value another device wrote is
        // already available to `loadPreferences` rather than only landing on a later notification.
        kvStore.synchronize()
        loadPreferences()
        (keymap, keymapWarnings) = KeymapStore.load()
        session.onListing = { [weak self] listing in self?.prunePins(using: listing) }
        session.onLeavingNote = { [weak self] id in self?.rememberCaret(for: id) }
        session.onDeleted = { [weak self] id in self?.forgetNote(id) }
        session.openSelection = { [weak self] id, body in self?.openSelection(for: id, in: body) ?? .caret(0) }
        // Pull pins and synced preferences that arrive from another device. The notification fires
        // off the main thread, so hop back before touching @MainActor state.
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: kvStore,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.applyExternalCloudChange() }
        }
    }

    /// The open note's display title (first non-empty line, heading markers stripped), derived
    /// live from the editor text so it tracks edits. Empty when no note is open.
    public var activeTitle: String {
        guard selectedID != nil else { return "" }
        let now = Date()
        return Note(id: NoteID(""), body: editor.text, createdAt: now, modifiedAt: now).title
    }

    /// Persists a preference locally and, for the cross-device keys, schedules the iCloud mirror so
    /// the setting follows the user to their other devices. Suppressed while `isAdoptingPreferences`
    /// — a value that just arrived from iCloud (or from disk at launch) is only written to the local
    /// copy, never bounced back up.
    private func writePreference(_ value: Any, forKey key: String) {
        defaults.set(value, forKey: key)
        guard isAdoptingPreferences == false, PreferenceKey.synced.contains(key) else { return }
        localRevision = Date().timeIntervalSince1970
        defaults.set(localRevision, forKey: PreferenceKey.prefsRevision)
        scheduleCloudMirror()
    }

    /// Uploads this device's synced preferences once the user stops changing them. Cancelled and
    /// re-armed on each edit, so a burst of typing in the Editor Style box results in one push.
    private func scheduleCloudMirror() {
        mirrorTask?.cancel()
        mirrorTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.mirrorDelay)
            guard Task.isCancelled == false else { return }
            self?.publishPreferences()
        }
    }

    /// Pushes any mirror still waiting out its debounce. Called when the app leaves the foreground,
    /// so a setting changed a moment before switching away isn't stranded on this device.
    public func flushPendingCloudWrites() {
        guard mirrorTask != nil else { return }
        publishPreferences()
    }

    /// Publishes this device's snapshot as the winning copy and records that we're now in step with
    /// it, so the next reconcile doesn't read our own push back as a remote change.
    private func publishPreferences() {
        mirrorTask?.cancel()
        mirrorTask = nil
        if localRevision == 0 { localRevision = Date().timeIntervalSince1970 }
        kvStore.publish(localPreferences, revision: localRevision, device: Platform.deviceName)
        adoptedRevision = localRevision
        persistRevisions()
    }

    private func persistRevisions() {
        defaults.set(localRevision, forKey: PreferenceKey.prefsRevision)
        defaults.set(adoptedRevision, forKey: PreferenceKey.adoptedRevision)
    }

    /// This device's current synced-preference values.
    private var localPreferences: SyncedPreferences {
        SyncedPreferences(
            styleInput: styleInput,
            theme: theme.rawValue,
            openJump: openJump.rawValue,
            dateFormat: dateFormat,
            highlightCurrentLine: highlightCurrentLine,
            currentLineLight: currentLineColorLight,
            currentLineDark: currentLineColorDark,
            similarLight: similarColorLight,
            similarDark: similarColorDark
        )
    }

    /// Applies a snapshot to this device without mirroring it back up. Unchanged values are skipped
    /// so this never churns the editor, and a style sheet that arrived from elsewhere is pushed into
    /// `editor.style` immediately — otherwise it wouldn't take effect until the next launch.
    private func apply(_ preferences: SyncedPreferences) {
        isAdoptingPreferences = true
        defer { isAdoptingPreferences = false }

        let styleDidChange = preferences.styleInput != styleInput
        if styleDidChange { styleInput = preferences.styleInput }
        if let value = AppTheme(rawValue: preferences.theme), value != theme { theme = value }
        if let value = OpenJump(rawValue: preferences.openJump), value != openJump { openJump = value }
        if preferences.dateFormat.isEmpty == false, preferences.dateFormat != dateFormat {
            dateFormat = preferences.dateFormat
        }
        if preferences.highlightCurrentLine != highlightCurrentLine {
            highlightCurrentLine = preferences.highlightCurrentLine
        }
        // A device still on 1.0.32 sends its old default colours: those mean "the profile's".
        let currentLineLight = LegacyStyleMigration.migratedOverride(preferences.currentLineLight, for: .currentLineLight)
        if currentLineLight.isEmpty == false, currentLineLight != currentLineColorLight {
            currentLineColorLight = currentLineLight
        }
        let currentLineDark = LegacyStyleMigration.migratedOverride(preferences.currentLineDark, for: .currentLineDark)
        if currentLineDark.isEmpty == false, currentLineDark != currentLineColorDark {
            currentLineColorDark = currentLineDark
        }
        let similarLight = LegacyStyleMigration.migratedOverride(preferences.similarLight, for: .similarLight)
        if similarLight.isEmpty == false, similarLight != similarColorLight {
            similarColorLight = similarLight
        }
        let similarDark = LegacyStyleMigration.migratedOverride(preferences.similarDark, for: .similarDark)
        if similarDark.isEmpty == false, similarDark != similarColorDark {
            similarColorDark = similarDark
        }
        if styleDidChange { editor.style = styleSheet }
    }

    private func loadPreferences() {
        // Loading is not a user edit: mirror nothing while the stored values are read back in.
        isAdoptingPreferences = true
        if let raw = defaults.string(forKey: PreferenceKey.theme), let value = AppTheme(rawValue: raw) {
            theme = value
        }
        styleInput = defaults.string(forKey: PreferenceKey.styleInput) ?? ""
        if let raw = defaults.string(forKey: PreferenceKey.openJump), let value = OpenJump(rawValue: raw) {
            openJump = value
        }
        openOnLaunchID = defaults.string(forKey: PreferenceKey.openOnLaunch) ?? ""
        if defaults.object(forKey: PreferenceKey.wrapText) != nil {
            wrapText = defaults.bool(forKey: PreferenceKey.wrapText)
        }
        showLineNumbers = defaults.bool(forKey: PreferenceKey.showLineNumbers)
        // Spell check defaults ON, so only override when the user has explicitly stored a value.
        if defaults.object(forKey: PreferenceKey.spellCheck) != nil {
            spellCheck = defaults.bool(forKey: PreferenceKey.spellCheck)
        }
        if let raw = defaults.string(forKey: PreferenceKey.dateFormat), raw.isEmpty == false {
            dateFormat = raw
        }
        if defaults.object(forKey: PreferenceKey.bottomPadding) != nil {
            bottomPadding = defaults.double(forKey: PreferenceKey.bottomPadding)
        }
        if defaults.object(forKey: PreferenceKey.zoom) != nil {
            zoom = clampZoom(defaults.double(forKey: PreferenceKey.zoom))
        }
        highlightCurrentLine = defaults.bool(forKey: PreferenceKey.highlightCurrentLine)
        if let raw = defaults.string(forKey: PreferenceKey.currentLineLight), raw.isEmpty == false {
            currentLineColorLight = raw
        }
        if let raw = defaults.string(forKey: PreferenceKey.currentLineDark), raw.isEmpty == false {
            currentLineColorDark = raw
        }
        // Migration: a single similar-highlight colour stored by earlier versions seeds the
        // light-theme colour; the dark colour keeps its default until the user picks one.
        if let raw = defaults.string(forKey: PreferenceKey.similarColorLight)
            ?? defaults.string(forKey: PreferenceKey.similarHighlightColor), raw.isEmpty == false {
            similarColorLight = raw
        }
        if let raw = defaults.string(forKey: PreferenceKey.similarColorDark), raw.isEmpty == false {
            similarColorDark = raw
        }
        if defaults.object(forKey: PreferenceKey.openLinksOnLongPress) != nil {
            openLinksOnLongPress = defaults.bool(forKey: PreferenceKey.openLinksOnLongPress)
        }
        migrateLegacyStyle()
        caretPositions = (defaults.dictionary(forKey: PreferenceKey.caretPositions) as? [String: Int]) ?? [:]
        localRevision = defaults.double(forKey: PreferenceKey.prefsRevision)
        adoptedRevision = defaults.double(forKey: PreferenceKey.adoptedRevision)
        // iCloud copy wins when present (it's the cross-device source of truth); otherwise fall back
        // to the local list so a first launch offline still shows the device's own pins.
        if let cloud = kvStore.array(forKey: PreferenceKey.pinned) as? [String] {
            pinnedIDs = Self.deduped(cloud)
        } else {
            pinnedIDs = Self.deduped(defaults.stringArray(forKey: PreferenceKey.pinned) ?? [])
        }
        isAdoptingPreferences = false
        // The synced preferences need an actual decision, not a blind copy — see
        // `reconcileCloudPreferences`.
        reconcileCloudPreferences()
    }

    /// Reconciles this device's synced preferences (Editor Style tokens, theme, current-line and
    /// Highlight Similar colours, date format, On-Open jump) with the copy in iCloud.
    ///
    /// The old rule was "iCloud always wins", which is wrong in both directions: it reverted a
    /// setting changed on this device while iCloud held an older copy, and it gave no way to tell a
    /// change that genuinely arrived from another device from one that never made it up. Revision
    /// stamps replace it:
    ///
    /// - only iCloud moved since we last reconciled → adopt it;
    /// - only this device moved → publish ours;
    /// - **both** moved → a real divergence with no correct automatic answer, so ask the user
    ///   (`preferenceConflict`) rather than picking a side and losing the other.
    ///
    /// Values that match need no decision at all, and a device upgrading from a build that never
    /// stamped revisions falls into the "ask" branch — which is exactly the Mac-has-four-tokens /
    /// phone-has-one situation this was written for.
    private func reconcileCloudPreferences() {
        // Don't stack prompts: a pending conflict is already the user's to answer.
        guard preferenceConflict == nil else { return }
        let local = localPreferences
        guard let remote = kvStore.syncedPreferences(mergedOnto: local) else {
            // iCloud has never seen these settings — give the other devices something to adopt.
            publishPreferences()
            return
        }
        let cloudRevision = kvStore.preferencesRevision
        guard remote != local else {
            // Already in agreement; just record that we've seen this revision.
            adoptedRevision = max(adoptedRevision, cloudRevision)
            persistRevisions()
            return
        }

        let remoteChanged = cloudRevision > adoptedRevision
        let localChanged = localRevision > adoptedRevision
        switch (remoteChanged, localChanged) {
        case (true, true):
            raisePreferenceConflict(remote: remote, local: local)
        case (true, false):
            adopt(remote, revision: cloudRevision)
        case (false, true):
            publishPreferences()
        case (false, false):
            // Neither side has moved since the last reconcile, yet they differ — the first run after
            // upgrading from a build that didn't stamp revisions. Fall back to whichever carries the
            // later stamp, and ask when even that can't separate them.
            if cloudRevision > localRevision {
                adopt(remote, revision: cloudRevision)
            } else if localRevision > cloudRevision {
                publishPreferences()
            } else {
                raisePreferenceConflict(remote: remote, local: local)
            }
        }
    }

    private func raisePreferenceConflict(remote: SyncedPreferences, local: SyncedPreferences) {
        preferenceConflict = PreferenceConflict(
            remote: remote,
            remoteDevice: kvStore.preferencesDevice,
            differences: remote.differences(from: local)
        )
    }

    /// Takes iCloud's copy and records that we're in step with it.
    private func adopt(_ preferences: SyncedPreferences, revision: Double) {
        apply(preferences)
        localRevision = max(localRevision, revision)
        adoptedRevision = max(adoptedRevision, revision)
        persistRevisions()
    }

    /// Answers the settings-conflict alert. Either way the winning copy is republished with a fresh
    /// revision, so the *other* device sees an unambiguously newer copy and adopts it without being
    /// asked in turn — one prompt settles the divergence everywhere.
    func resolvePreferenceConflict(keepingCloud: Bool) {
        guard let conflict = preferenceConflict else { return }
        preferenceConflict = nil
        if keepingCloud { apply(conflict.remote) }
        localRevision = Date().timeIntervalSince1970
        publishPreferences()
    }

    /// Force-pulls the latest cross-device pins and preferences from iCloud and adopts them. Called
    /// when the app returns to the foreground: the live `didChangeExternallyNotification` is only
    /// delivered while the app is running, so a change made on another device while this one was
    /// backgrounded or closed would otherwise not surface until a later relaunch. `synchronize()`
    /// re-primes the store and any freshly-pulled value is adopted here (and via the notification
    /// when it lands).
    public func refreshFromCloud() {
        kvStore.synchronize()
        applyExternalCloudChange()
    }

    /// Adopts everything that can arrive from another device: the pinned list and the synced
    /// preferences.
    private func applyExternalCloudChange() {
        applyExternalPinChange()
        reconcileCloudPreferences()
    }

    /// Adopts a pinned list that landed from another device via iCloud, keeping the local defaults
    /// copy in step. No-op when it matches what we already show.
    private func applyExternalPinChange() {
        guard let cloud = kvStore.array(forKey: PreferenceKey.pinned) as? [String] else { return }
        let deduped = Self.deduped(cloud)
        guard deduped != pinnedIDs else { return }
        pinnedIDs = deduped
        defaults.set(deduped, forKey: PreferenceKey.pinned)
    }

    /// Removes duplicates while preserving first-seen order.
    private static func deduped(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private func clampZoom(_ value: Double) -> Double {
        min(Zoom.max, max(Zoom.min, value))
    }

    /// Notes to show: search-filtered, then pinned notes hoisted to the top in the user's chosen
    /// pin order (drag-to-reorder). Unpinned notes keep the modified-date order the repository
    /// produced.
    public var visibleSummaries: [NoteSummary] {
        let filtered = filteredSummaries
        let order = pinnedIndex
        let pinned = filtered
            .filter { order[$0.id.rawValue] != nil }
            .sorted { (order[$0.id.rawValue] ?? 0) < (order[$1.id.rawValue] ?? 0) }
        let rest = filtered.filter { order[$0.id.rawValue] == nil }
        return pinned + rest
    }

    /// Fast lookup of a note's position within the pinned list (nil when unpinned).
    private var pinnedIndex: [String: Int] {
        Dictionary(uniqueKeysWithValues: pinnedIDs.enumerated().map { ($1, $0) })
    }

    public func isPinned(_ id: NoteID) -> Bool { pinnedIDs.contains(id.rawValue) }

    /// Count of currently-visible pinned rows (the reorderable prefix of `visibleSummaries`).
    public var visiblePinnedCount: Int {
        let order = pinnedIndex
        return filteredSummaries.filter { order[$0.id.rawValue] != nil }.count
    }

    /// The search-filtered notes, cached per (notes, query, options). Reading `summaries`,
    /// `searchQuery` and `searchOptions` here keeps SwiftUI's observation tracking intact.
    private var filteredSummaries: [NoteSummary] {
        let all = summaries
        let key = FilterKey(revision: session.summariesRevision, query: searchQuery, options: searchOptions)
        if let filterCache, filterCache.key == key { return filterCache.result }
        let result = SearchEngine.filter(all, query: key.query, options: key.options)
        filterCache = FilterCache(key: key, compiled: CompiledQuery(query: key.query, options: key.options), result: result)
        return result
    }

    /// The sidebar query compiled once, for listing each note's occurrences.
    public var compiledSearch: CompiledQuery? {
        _ = filteredSummaries
        return filterCache?.compiled
    }

    public var styleSheet: StyleSheet {
        StyleSanitizer.sanitize(styleInput)
    }

    // MARK: - Lifecycle

    /// Fast path: only loads the file list. Sync (the conflict scan) starts after first paint.
    public func bootstrap() async {
        await session.refresh()
        editor.style = styleSheet
        await selectInitialNote()
        // Land the caret live in the opened note (top of the pin list, at the top/bottom the
        // On-Open setting chooses) so the user can type immediately without a click.
        if selectedID != nil { editor.requestFocus() }
        startWatchingIfNeeded()
    }

    /// Begins watching the notes directory for external changes so edits landing from iCloud (or
    /// another device) surface without the user having to switch notes. Idempotent.
    private func startWatchingIfNeeded() {
        guard watcher == nil, let watchDirectory else { return }
        let box = DirectoryWatcher(url: watchDirectory) { [weak self] in
            Task { @MainActor in await self?.handleExternalChange() }
        }
        box.start()
        watcher = box

        // Eagerly pull remote iCloud edits down (metadata arrives well before the daemon would
        // download on its own); the directory watcher above then sees the file land.
        if watchUbiquity, ubiquityMonitor == nil {
            let monitor = UbiquityDownloadMonitor { [weak self] in
                Task { @MainActor in await self?.handleExternalChange() }
            }
            monitor.start()
            ubiquityMonitor = monitor
        }
    }

    /// An external change on the notes directory or in the iCloud metadata: refresh the list and
    /// conflicts, and reload the open note if it changed and has no unsaved edits.
    private func handleExternalChange() async {
        await session.handleExternalChange()
    }

    /// On open, land on the note at the top of the list so the user starts editing immediately.
    public func selectFirstIfNeeded() async {
        guard selectedID == nil, let first = visibleSummaries.first else { return }
        await select(first.id)
    }

    /// On launch, open the note the user chose in Settings (`openOnLaunchID`) when it still exists,
    /// otherwise fall back to the note at the top of the list. Never overrides an already-open note.
    public func selectInitialNote() async {
        guard selectedID == nil else { return }
        if openOnLaunchID.isEmpty == false,
           summaries.contains(where: { $0.id.rawValue == openOnLaunchID }) {
            await select(NoteID(openOnLaunchID))
            return
        }
        await selectFirstIfNeeded()
    }

    /// Lazily starts sync after first paint; safe to call more than once.
    public func startSyncIfNeeded() async {
        await session.startSync()
    }

    public func refresh() async {
        await session.refresh()
    }

    /// Drops pins whose notes are really gone. Nothing is pruned from a listing that failed, from
    /// notes still downloading, or before the iCloud metadata query has finished its first gather —
    /// a new device's empty first listing used to wipe the pins on every device.
    private func prunePins(using listing: NoteListing?) {
        let authoritative = watchUbiquity == false || ubiquityMonitor?.hasFinishedGathering == true
        let pruned = PinPruning.surviving(pins: pinnedIDs, listing: listing, listingIsAuthoritative: authoritative)
        if pruned != pinnedIDs { setPinned(pruned) }
    }

    /// Writes any save still waiting out its debounce. Called when the app leaves the foreground and
    /// before the Mac app quits, so the last keystrokes aren't lost.
    public func flushPendingSave() async {
        await session.flushPendingSave()
    }

    // MARK: - Selection & editing

    /// Opens a note. `NoteSession.select` loads it first and swaps the editor over only when it's
    /// still the latest request; leaving a note the user emptied deletes it (recoverably).
    public func select(_ id: NoteID) async {
        await session.select(id)
        editor.style = styleSheet
    }

    /// The selection a freshly opened note lands on: the first sidebar-search match when a query is
    /// active (so search jumps straight to the matching line), else the Settings jump preference.
    private func openSelection(for id: NoteID, in body: String) -> DevNotesCore.TextSelection {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty == false,
           let match = SearchEngine.matchRanges(body, query: query, options: searchOptions).first {
            return match
        }
        return caretForOpen(in: body, id: id)
    }

    /// Resolves the initial caret for a freshly opened note per the Settings jump preference.
    private func caretForOpen(in body: String, id: NoteID) -> DevNotesCore.TextSelection {
        let length = (body as NSString).length
        switch openJump {
        case .firstLine:
            return .caret(0)
        case .lastLine:
            return .caret(length)
        case .lastPosition:
            return .caret(min(caretPositions[id.rawValue] ?? 0, length))
        }
    }

    /// Records the current note's caret offset (called from the shell when the app resigns active,
    /// so the position survives relaunch even without a note switch).
    public func rememberCurrentCaret() {
        guard let id = selectedID else { return }
        rememberCaret(for: id)
    }

    private func rememberCaret(for id: NoteID) {
        caretPositions[id.rawValue] = editor.selection.location
        defaults.set(caretPositions, forKey: PreferenceKey.caretPositions)
    }

    /// A note was deleted: drop its caret memory and its pin.
    private func forgetNote(_ id: NoteID) {
        caretPositions[id.rawValue] = nil
        defaults.set(caretPositions, forKey: PreferenceKey.caretPositions)
        if pinnedIDs.contains(id.rawValue) {
            setPinned(pinnedIDs.filter { $0 != id.rawValue })
        }
    }

    /// Moves selection to the note one row **up** in the visible list (Shift-⌘-↑). No-ops at the
    /// top. With nothing selected yet, lands on the first note so the shortcut always does something.
    public func selectPrevious() async {
        let list = visibleSummaries
        guard let current = selectedID,
              let index = list.firstIndex(where: { $0.id == current }) else {
            if let first = list.first { await select(first.id) }
            return
        }
        guard index > 0 else { return }
        await select(list[index - 1].id)
    }

    /// Moves selection to the note one row **down** in the visible list (Shift-⌘-↓). No-ops at the
    /// bottom. With nothing selected yet, lands on the first note.
    public func selectNext() async {
        let list = visibleSummaries
        guard let current = selectedID,
              let index = list.firstIndex(where: { $0.id == current }) else {
            if let first = list.first { await select(first.id) }
            return
        }
        guard index < list.count - 1 else { return }
        await select(list[index + 1].id)
    }

    /// Extends the selection from the document start to the current caret/anchor (Shift-⌘-↑).
    public func selectToTop() {
        editor.selection = DevNotesCore.TextSelection(location: 0, length: editor.selection.end)
    }

    /// Extends the selection from the current caret/anchor to the document end (Shift-⌘-↓).
    public func selectToBottom() {
        let length = (editor.text as NSString).length
        let start = editor.selection.location
        editor.selection = DevNotesCore.TextSelection(location: start, length: max(0, length - start))
    }

    // MARK: - Keymap dispatch

    /// Runs a keymap action, returning true when it was handled (so the caller can consume the key
    /// event). Editor-local actions route through the pure `OutlineEngine` via `editor`; navigation
    /// and view toggles mutate app state. Called on the main actor from the editor's key handling.
    @discardableResult
    public func perform(_ action: KeymapAction) -> Bool {
        switch action {
        case .indent: editor.run(.indent)
        case .unindent: editor.run(.outdent)
        case .moveLineUp: editor.run(.moveLineUp)
        case .moveLineDown: editor.run(.moveLineDown)
        case .selectToTop: selectToTop()
        case .selectToBottom: selectToBottom()
        case .wrapText: wrapText.toggle()
        case .showLineNumbers: showLineNumbers.toggle()
        case .toggleOutline: isOutlineVisible.toggle()
        case .nextNote: Task { await selectNext() }
        case .previousNote: Task { await selectPrevious() }
        case .insertDateTime: insertDateTime()
        }
        return true
    }

    /// Inserts the current date/time at the caret, formatted with the user's `dateFormat`.
    public func insertDateTime() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = dateFormat
        editor.insert(formatter.string(from: Date()))
    }

    /// Creates and opens an empty note, with keyboard focus in the editor (without it the "+" button
    /// kept first responder and the first keystrokes only beeped).
    public func newNote() async {
        await session.newNote()
        editor.style = styleSheet
    }

    public func deleteSelected() async {
        guard let id = selectedID else { return }
        await delete(id)
    }

    /// Deletes a specific note (used by the sidebar context menu). The file store moves it to the
    /// Trash (macOS) or the Recently Deleted folder (iOS) rather than erasing it.
    public func delete(_ id: NoteID) async {
        await session.delete(id)
    }

    // MARK: - Pinning

    public func togglePin(_ id: NoteID) {
        let raw = id.rawValue
        if pinnedIDs.contains(raw) {
            setPinned(pinnedIDs.filter { $0 != raw })
        } else {
            // New pins land at the end of the pinned group; the user drags to re-order.
            setPinned(pinnedIDs + [raw])
        }
    }

    /// Re-orders the pinned rows from a drag in the sidebar. `source`/`destination` are offsets into
    /// the visible list, whose reorderable prefix is the currently-visible pinned rows; moves that
    /// stray outside that prefix are ignored so a pinned note can't be dragged into the unpinned
    /// group (or vice-versa).
    public func movePinned(from source: IndexSet, to destination: Int) {
        let pinnedCount = visiblePinnedCount
        guard source.allSatisfy({ $0 < pinnedCount }), destination <= pinnedCount else { return }
        var visibleOrder = Array(visibleSummaries.prefix(pinnedCount)).map(\.id.rawValue)
        visibleOrder.move(fromOffsets: source, toOffset: destination)
        // Preserve any pinned IDs hidden by the current search filter, appended after the visible ones.
        let visibleSet = Set(visibleOrder)
        let hidden = pinnedIDs.filter { visibleSet.contains($0) == false }
        setPinned(visibleOrder + hidden)
    }

    private func setPinned(_ ids: [String]) {
        let ordered = Self.deduped(ids)
        pinnedIDs = ordered
        defaults.set(ordered, forKey: PreferenceKey.pinned)
        // Mirror to iCloud so the other devices pick the change up.
        kvStore.set(ordered, forKey: PreferenceKey.pinned)
        kvStore.synchronize()
    }

    // MARK: - Zoom

    public func zoomIn() { zoom = clampZoom(rounded2(zoom + Zoom.step)) }
    public func zoomOut() { zoom = clampZoom(rounded2(zoom - Zoom.step)) }
    public func zoomReset() { zoom = Zoom.normal }

    /// Rounds to two decimals so a run of ⌘+/⌘- keeps clean 0.1 steps (no float drift like 1.2000001).
    private func rounded2(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    // MARK: - DevStyle migration (from 1.0.32)

    /// One-time move to DevStyle colours: the colour pickers still at DevNotes 1.0.32's defaults,
    /// and a custom style box that only restates the old Menlo 14 defaults, are cleared so the
    /// DevStyle profile shows. Anything the user actually chose is kept as an override. Runs while
    /// preferences load (`isAdoptingPreferences`), so the change is stored locally but not mirrored.
    private func migrateLegacyStyle() {
        guard defaults.bool(forKey: PreferenceKey.devStyleMigrated) == false else { return }
        currentLineColorLight = LegacyStyleMigration.migratedOverride(currentLineColorLight, for: .currentLineLight)
        currentLineColorDark = LegacyStyleMigration.migratedOverride(currentLineColorDark, for: .currentLineDark)
        similarColorLight = LegacyStyleMigration.migratedOverride(similarColorLight, for: .similarLight)
        similarColorDark = LegacyStyleMigration.migratedOverride(similarColorDark, for: .similarDark)
        if styleInput.isEmpty == false, LegacyStyleMigration.isOnlyOldDefaults(styleInput: styleInput) {
            styleInput = ""
        }
        defaults.set(true, forKey: PreferenceKey.devStyleMigrated)
    }

    // MARK: - Current-line highlight

    /// The current-line band colour for `scheme`: the user's override when set, else the DevStyle
    /// profile's `active-line`. Nil when the highlight is off. The editor paints the band natively.
    func currentLineColor(for scheme: ColorScheme, palette: EditorPalette) -> PlatformColor? {
        guard highlightCurrentLine else { return nil }
        let hex = scheme == .dark ? currentLineColorDark : currentLineColorLight
        return PlatformColor(hex: hex) ?? palette[.currentLine]
    }

    // MARK: - Highlight Similar

    public func toggleHighlightSimilar() {
        highlightSimilarActive.toggle()
    }

    /// Every occurrence of the current selection's text in the open note, or empty when the
    /// highlight is off or the selection is empty/blank. Recomputed live as the selection changes
    /// while the highlight is active, so moving the caret to a new word updates what's painted.
    public var similarMatches: [DevNotesCore.TextSelection] {
        guard highlightSimilarActive, editor.selection.isCaret == false else { return [] }
        let ns = editor.text as NSString
        guard editor.selection.end <= ns.length else { return [] }
        let selected = ns.substring(with: NSRange(location: editor.selection.location, length: editor.selection.length))
        guard selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return [] }
        return SearchEngine.matchRanges(editor.text, query: selected, options: SearchOptions(caseSensitive: false))
    }

    /// The "Highlight Similar" background colour for the active theme: the user's override when
    /// set, else the DevStyle profile's `selection-match`. Nil when the highlight is off.
    func similarHighlightColor(for scheme: ColorScheme, palette: EditorPalette) -> PlatformColor? {
        guard highlightSimilarActive else { return nil }
        return PlatformColor(hex: scheme == .dark ? similarColorDark : similarColorLight) ?? palette[.similarMatch]
    }

    // MARK: - Sidebar

    public func toggleSidebar() {
        columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
    }

    // MARK: - Find & replace (macOS in-editor bar)

    /// Opens the Find bar (with the replace row when `replace` is true), seeds matches over the
    /// open note, and points the cursor at the first match at or after the caret.
    public func openFind(replace: Bool) {
        guard selectedID != nil else { return }
        find.isPresented = true
        if replace { find.showReplace = true }
        refreshFindMatches(preferredLocation: editor.selection.location)
    }

    public func closeFind() {
        find.isPresented = false
        editor.requestFocus()
    }

    /// Recomputes the match list for the current query/options over the open note.
    public func refreshFindMatches(preferredLocation: Int? = nil) {
        find.refresh(in: editor.text, preferredLocation: preferredLocation)
        selectCurrentMatch()
    }

    public func findNext() {
        guard find.matches.isEmpty == false else { return }
        find.advance(by: 1)
        selectCurrentMatch()
    }

    public func findPrevious() {
        guard find.matches.isEmpty == false else { return }
        find.advance(by: -1)
        selectCurrentMatch()
    }

    /// Replaces the current match, then advances the cursor onto the next occurrence.
    public func replaceCurrent() {
        guard find.currentIndex >= 0,
              let result = SearchEngine.replaceMatch(
                  at: find.currentIndex,
                  in: editor.text,
                  query: find.query,
                  options: find.options,
                  replacement: find.replacement
              )
        else { return }
        editor.text = result.text
        // Recompute over the rewritten text; keeping the same index lands on the following match.
        find.refresh(in: editor.text)
        find.clampIndex()
        selectCurrentMatch()
    }

    /// Replaces every match in the open note in one edit.
    public func replaceAll() {
        guard find.query.isEmpty == false else { return }
        let replaced = SearchEngine.replaceAll(
            in: editor.text,
            query: find.query,
            options: find.options,
            replacement: find.replacement
        )
        guard replaced != editor.text else { return }
        editor.text = replaced
        refreshFindMatches(preferredLocation: editor.selection.location)
    }

    /// Selects (and scrolls to) the current match in the editor without stealing focus from the
    /// find field — the editor surface honours the selection change on its next update pass.
    private func selectCurrentMatch() {
        guard let match = find.currentMatch else { return }
        editor.selection = match
    }

    // MARK: - Backup

    public typealias Backup = NoteBackup

    /// The suggested file name for a backup zip: `DevNotes-Backup-<DTG>` (date-time group).
    public var backupFileName: String { BackupBuilder.name(for: Date()) }

    /// Builds the backup archive off the main actor. Throws rather than returning nil: a backup that
    /// can't be built has to say why, or pressing the button looks like it did nothing.
    public func createBackup() async throws -> Backup {
        guard let directory = watchDirectory else { throw BackupError.noNotesDirectory }
        await session.flushPendingSave()
        let notes = (try? await repository.listing().summaries) ?? summaries
        return try await BackupBuilder.build(directory: directory, notes: notes)
    }

    // MARK: - Conflicts

    /// The full on-disk path for a note, or nil when there's no watched directory (tests/previews
    /// using an in-memory repository). Surfaced in the conflict-resolution header so it's clear
    /// exactly which file — and, since the notes directory is the iCloud ubiquity container in
    /// production, which sync location — is being reconciled.
    public func fullPath(for id: NoteID) -> String? {
        watchDirectory?.appendingPathComponent(id.rawValue).path
    }

    /// Saves the merge first and clears the conflict only once that succeeded (see `NoteSession`).
    public func resolveConflict(_ conflict: ConflictRecord, mergedBody: String) async {
        await session.resolveConflict(conflict, mergedBody: mergedBody)
    }

    /// Reports a failure the user should know about (an export that couldn't be written, …).
    public func report(_ title: String, _ error: Error) {
        session.alert(title: title, message: error.localizedDescription)
    }
}
