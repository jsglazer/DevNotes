import DevNotesCore
import DevStyleKit
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Settings: theme toggle, open-jump behaviour, and the bounded "custom CSS" token editor. Input
/// is sanitised live by `StyleSanitizer`; rejected declarations are shown so the user sees exactly
/// what was ignored.
struct SettingsView: View {
    @Bindable var model: AppModel

    /// Backup export state: on iOS the zip built when the button was pressed, handed to
    /// `fileExporter` so the user picks where it lands. macOS runs an `NSSavePanel` instead (see
    /// `createBackup`). `backupError` carries the reason a backup failed, so the button can never
    /// silently do nothing.
    @State private var backupDocument: BackupDocument?
    @State private var isExportingBackup = false
    @State private var backupError: String?
    /// Name the archive was stamped with when it was built, so the save panel / exporter offers the
    /// same `DevNotes-Backup-<DTG>` the folder inside the zip carries (re-reading the clock here
    /// could hand out a name a second later than the one baked into the archive).
    @State private var backupName = ""

    /// The project's GitHub page — the README there is the full token catalog the Editor Style box
    /// is a summary of.
    private static let gitHubURL = URL(string: "https://github.com/jsglazer/DevNotes")!

    /// How the long-press-to-open-a-link gesture is described on this platform (a click-and-hold on
    /// the Mac, a long press on iOS — the same recogniser either way).
    private static var longPressHelp: String {
        #if os(macOS)
        return "Click and hold on a URL in a note to open it in your browser."
        #else
        return "Long-press a URL in a note to open it in the browser."
        #endif
    }

    /// A short, copy-pasteable stylesheet shown in the panel and inserted by the button.
    private static let exampleStyle = """
    font-family: Menlo
    font-size: 15
    text-color: #e0e0e0
    line-spacing: 4
    heading-color: #3b82f6
    """

    /// Live sample of the current date format, so the user sees what ⌃⌥D will insert.
    private var dateTimePreview: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = model.dateFormat
        return formatter.string(from: Date())
    }

    /// A colour override stored as hex: empty means "use the DevStyle profile's colour", which the
    /// picker then shows. Picking a colour stores it; "Use profile colour" clears it again.
    private func overrideBinding(
        _ keyPath: ReferenceWritableKeyPath<AppModel, String>,
        token: String,
        appearance: DSAppearance
    ) -> Binding<Color> {
        Binding(
            get: { Color(hexString: model[keyPath: keyPath]) ?? model.style.theme(for: appearance).color(token) },
            set: { model[keyPath: keyPath] = $0.hexString }
        )
    }

    /// A colour override row: the picker, plus a reset when the user has picked their own colour.
    @ViewBuilder
    private func overridePicker(
        _ title: String,
        _ keyPath: ReferenceWritableKeyPath<AppModel, String>,
        token: String,
        appearance: DSAppearance
    ) -> some View {
        HStack {
            ColorPicker(title, selection: overrideBinding(keyPath, token: token, appearance: appearance), supportsOpacity: false)
            if model[keyPath: keyPath].isEmpty == false {
                Button("Use profile colour") { model[keyPath: keyPath] = "" }
                    #if os(macOS)
                    .buttonStyle(.link)
                    #else
                    .buttonStyle(.borderless)
                    #endif
            }
        }
    }

    var body: some View {
        // Tabbed so each pane fits without the whole sheet needing to scroll — the tall "Editor
        // Style" input and the long shortcut list each get their own scroll space, and the style
        // input no longer grows past the pane (which used to steal focus while typing).
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            shortcutsTab
                .tabItem { Label("Keyboard Shortcuts", systemImage: "keyboard") }
            editorStyleTab
                .tabItem { Label("Editor Style", systemImage: "paintbrush") }
        }
        #if os(macOS)
        .frame(width: 500, height: 460)
        #endif
    }

    /// Link out to the project's GitHub page. Shown at the top of Settings and again above the
    /// Editor Style example, where the README's token catalog is the natural next click.
    private static func gitHubLink(_ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Link(destination: gitHubURL) {
                Label("DevNotes on GitHub", systemImage: "arrow.up.right.square")
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var generalTab: some View {
        Form {
            Section {
                Self.gitHubLink("Source, the full Editor Style token catalog, and release notes.")
            }

            Section("Appearance") {
                Picker("Theme", selection: $model.theme) {
                    ForEach(AppTheme.allCases, id: \.self) { theme in
                        Text(theme.rawValue.capitalized).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
            }

            DSStyleSettingsSection(
                store: model.style,
                appName: "DevNotes",
                systemHint:
                    "DevStyle's built-in profiles, one for light and one for dark appearance. The Theme setting above "
                    + "picks which one shows; View ▸ Style Profile (macOS) shows one profile in both."
            )

            Section("Editor") {
                Toggle("Wrap text", isOn: $model.wrapText)
                Toggle("Show line numbers", isOn: $model.showLineNumbers)
                Toggle("Check spelling while typing", isOn: $model.spellCheck)

                Stepper(
                    "Text zoom: \(Int((model.zoom * 100).rounded()))%",
                    value: $model.zoom,
                    in: 0.6 ... 3.0,
                    step: 0.1
                )
                Text("Scales the editor content area only (the note text), not the file list. On Mac you can also use ⌘+, ⌘-, and ⌘0.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Stepper(
                    "Bottom padding: \(Int(model.bottomPadding)) pt",
                    value: $model.bottomPadding,
                    in: 0 ... 600,
                    step: 20
                )
                Text("Blank space kept below the last line so the caret never sits against the window's bottom edge.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Current Line") {
                Toggle("Highlight the current line", isOn: $model.highlightCurrentLine)
                if model.highlightCurrentLine {
                    overridePicker("Light theme colour", \.currentLineColorLight, token: "active-line", appearance: .light)
                    overridePicker("Dark theme colour", \.currentLineColorDark, token: "active-line", appearance: .dark)
                }
                Text(LocalizedStringKey(
                    "Paints a background band behind the line your caret is on. The colour comes from the style "
                    + "profile unless you pick your own."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Highlight Similar") {
                overridePicker("Light theme colour", \.similarColorLight, token: "selection-match", appearance: .light)
                overridePicker("Dark theme colour", \.similarColorDark, token: "selection-match", appearance: .dark)
                Text(LocalizedStringKey(
                    "The background colour used by the toolbar's highlighter button to mark every occurrence of the "
                    + "selected text. It comes from the style profile unless you pick your own."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Both platforms: the editor is editable, so links are never plain-tappable/clickable —
            // a press-and-hold is the affordance on each.
            Section("Links") {
                Toggle("Open links on long press", isOn: $model.openLinksOnLongPress)
                Text(Self.longPressHelp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Backup") {
                Button("Create Backup…") { createBackup() }
                Text(LocalizedStringKey(
                    "Saves a zip of all notes, named with the current date and time — you choose where. It unzips to "
                    + "a folder of the same name, with each note filed under its title and a `_manifest.txt` mapping "
                    + "those back to their original file names."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Insert Date & Time") {
                TextField("Format", text: $model.dateFormat)
                    .font(.body.monospaced())
                    #if os(iOS)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    #endif
                Text("Preview: \(dateTimePreview)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(LocalizedStringKey(
                    "Inserted at the caret by the Insert Date & Time shortcut. Uses DateFormatter patterns "
                    + "(yyyy=year, MM=month, dd=day, HH=hour, mm=minute, ss=second)."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("On Open") {
                Picker("Jump to", selection: $model.openJump) {
                    Text("First line").tag(OpenJump.firstLine)
                    Text("Last line").tag(OpenJump.lastLine)
                    Text("Where I left off").tag(OpenJump.lastPosition)
                }
                .pickerStyle(.segmented)
                Text("Where the caret lands when you open a note. \"Where I left off\" returns to the line you were last on in that note.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Open on launch", selection: $model.openOnLaunchID) {
                    Text("Top of the list").tag("")
                    ForEach(model.summaries) { summary in
                        Text(summary.title).tag(summary.id.rawValue)
                    }
                }
                Text("The note DevNotes opens automatically when it launches. Falls back to the top of the list if that note is deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .fileExporter(
            isPresented: $isExportingBackup,
            document: backupDocument,
            contentType: .zip,
            defaultFilename: backupName.isEmpty ? model.backupFileName : backupName
        ) { _ in
            backupDocument = nil
        }
        #endif
        .alert(
            "Backup Failed",
            isPresented: Binding(get: { backupError != nil }, set: { if $0 == false { backupError = nil } })
        ) {
            Button("OK") { backupError = nil }
        } message: {
            Text(backupError ?? "")
        }
    }

    /// Builds the backup zip and asks the user where to put it. Any failure lands in `backupError`
    /// and is shown as an alert — the previous version silently swallowed a nil archive, so a failed
    /// backup was indistinguishable from a dead button.
    private func createBackup() {
        Task {
            do {
                let backup = try await model.createBackup()
                backupName = backup.name
                #if os(macOS)
                try saveBackupWithPanel(backup)
                #else
                backupDocument = BackupDocument(data: backup.data)
                isExportingBackup = true
                #endif
            } catch {
                backupError = error.localizedDescription
            }
        }
    }

    #if os(macOS)
    /// Saves the archive through an `NSSavePanel` run directly from the Settings window, rather than
    /// the `fileExporter` this used to hand the document to — the "nothing happens when clicking
    /// Create Backup…" report. The app is sandboxed, so writing where the user pointed also needs
    /// the `com.apple.security.files.user-selected.read-write` entitlement, added alongside this;
    /// without it the write is refused. Any failure surfaces in the alert instead of being swallowed.
    private func saveBackupWithPanel(_ backup: AppModel.Backup) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(backup.name).zip"
        panel.message = "Choose where to save the DevNotes backup."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try backup.data.write(to: url)
    }
    #endif

    private var shortcutsTab: some View {
        Form {
            Section("Keyboard Shortcuts") {
                // The real path: on the sandboxed Mac app `~` is the app's container, so the old
                // `~/.config/devnotes/keymap.json` text sent people to a file the app never reads.
                Text(
                    "Every bindable function and its current shortcut. Edit them in \(KeymapStore.displayPath) "
                        + "(created on first launch); changes take effect next launch."
                )
                    .textSelection(.enabled)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(KeymapAction.allCases, id: \.self) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        Text(model.keymap.chord(for: action)?.displaySymbols ?? "—")
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                if model.keymapWarnings.isEmpty == false {
                    ForEach(Array(model.keymapWarnings.enumerated()), id: \.offset) { _, warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var editorStyleTab: some View {
        Form {
            Section("Editor Style") {
                Text(
                    "The style profile (General ▸ Style) sets the editor's fonts and colours. To change "
                        + "something in DevNotes only, add one `token: value` per line here: each token you set "
                        + "wins over the profile. Only the tokens below are honoured — anything else is safely "
                        + "ignored (never executed as CSS). See the README for the full catalog and more examples."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Supported tokens: \(StyleTokenKey.allCases.map(\.rawValue).joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Fixed height (scrolls internally): a growing TextEditor here used to push past the
                // pane and drop first-responder mid-keystroke. A bounded box never re-lays-out the
                // ancestor, so typing stays put.
                TextEditor(text: $model.styleInput)
                    .font(.body.monospaced())
                    .frame(height: 160)
                    .scrollContentBackground(.hidden)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1)
                    )
                    .onChange(of: model.styleInput) {
                        model.editor.style = model.styleSheet
                    }

                Self.gitHubLink("The README lists every supported token with worked examples.")

                // One worked example, right below the input box, with a one-tap insert.
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Example")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Insert Example") { model.styleInput = Self.exampleStyle }
                            .font(.caption)
                            #if os(macOS)
                            .buttonStyle(.link)
                            #else
                            .buttonStyle(.borderless)
                            #endif
                    }
                    Text(Self.exampleStyle)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        .textSelection(.enabled)
                }

                let sheet = model.styleSheet
                if sheet.rejected.isEmpty == false {
                    ForEach(Array(sheet.rejected.enumerated()), id: \.offset) { _, rejected in
                        Label("\(rejected.raw) — \(rejected.reason)", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A zip archive handed to `fileExporter` so the user picks where the backup lands. Write-only in
/// practice; reading is implemented for `FileDocument` conformance.
private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private extension Color {
    /// Builds a colour from a sanitised `#rrggbb(aa)` hex, reusing the editor's parser.
    init?(hexString: String) {
        guard let platform = PlatformColor(hex: hexString) else { return nil }
        self = Color(platform)
    }

    /// The colour as an `#RRGGBB` string, so `ColorPicker` selections persist as the same hex the
    /// editor reads.
    var hexString: String {
        PlatformColor(self).hexStringValue
    }
}

private extension PlatformColor {
    /// `#RRGGBB` for this colour, resolved through sRGB so the value is stable across colour spaces.
    var hexStringValue: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        (usingColorSpace(.sRGB) ?? self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}
