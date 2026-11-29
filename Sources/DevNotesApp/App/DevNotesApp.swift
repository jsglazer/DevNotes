import DevNotesCore
import DevNotesSession
import DevStyleKit
import SwiftUI

#if os(macOS)
import AppKit

/// Holds the quit until the last edit is on disk: ⌘Q within the 400 ms save debounce used to lose
/// those keystrokes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        Task { @MainActor in
            await model.flushPendingSave()
            model.flushPendingCloudWrites()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
#endif

/// App entry point. It wires the composition root: a file-backed `NoteRepository` (source of
/// truth, iCloud Drive) and the conflict-version `SyncService`, injected into `AppModel`. No
/// singletons; sync starts only after first paint, protecting the < 1s launch budget.
@main
struct DevNotesApp: App {
    @State private var model: AppModel
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        let store = FileNoteStore.makeDefault(deviceName: Platform.deviceName)
        let sync = FileVersionSyncService(
            conflictProvider: { [store] in await store.captureConflicts() },
            conflictResolver: { [store] id, token in await store.resolveFileVersionConflict(for: id, token: token) }
        )
        // DevStyle: the App Group folder on macOS (sandboxed, so the entitlement is required); on
        // iOS there is no shared folder (an iOS App Group id must start with `group.`), so the
        // store falls back to DevStyle's built-in profiles and this app's own choice.
        let model = AppModel(
            repository: store,
            sync: sync,
            style: DevStyleStore(),
            watchDirectory: store.directory,
            watchUbiquity: store.isUbiquitous
        )
        _model = State(initialValue: model)
        #if os(macOS)
        AppDelegate.model = model
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .devStyle(model.style, requested: model.theme.dsAppearance)
                .environment(model.style)
        }
        #if os(macOS)
        .commands {
            AppCommands(model: model)
        }
        #endif

        #if os(macOS)
        Settings {
            SettingsView(model: model)
                .devStyle(model.style, requested: model.theme.dsAppearance)
                .environment(model.style)
        }
        #endif
    }
}
